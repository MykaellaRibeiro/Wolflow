// Worker da fila (B1.8b): chamado pelo pg_cron a cada minuto. Varre eventos sem job e esperas vencidas (B2.7),
// pega jobs prontos dos kinds com handler e conclui cada um com o claim_token.
// O loop fica em worker.ts; aqui só autenticação do cron, cliente e log.
import { createClient } from "npm:@supabase/supabase-js@2";
import { sendMessage, sendPrivateReply, sendPublicReply } from "../_shared/ig-send.ts";
import { type EvolutionConfig, logoutInstance } from "../mw-wa-connect/evolution.ts";
import type { EnqueueJob } from "./engine.ts";
import { createHandlers, type HandlerDeps } from "./handlers.ts";
import { errorMessage, type LogFn, type Rpc, runWorker } from "./worker.ts";

const encoder = new TextEncoder();

const supabase = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } },
);

const rpc: Rpc = async (fn, args, signal) => {
  const { data, error } = await supabase.rpc(fn, args).abortSignal(signal);
  return { data, error };
};
const log: LogFn = (level, entry) => console[level](JSON.stringify(entry));
const enqueueJob: EnqueueJob = async (row, signal) => {
  const { error } = await supabase
    .from("jobs")
    .upsert(row, { onConflict: "dedupe_key", ignoreDuplicates: true })
    .select("id")
    .abortSignal(signal);
  return { error };
};
const listTriggers: HandlerDeps["listTriggers"] = async (workspaceId, igAccountId, kind, signal) => {
  const { data, error } = await supabase
    .from("flow_triggers")
    .select("id, kind, media_id, post_mode, armed_at, bound_media_id, keywords, match_mode, created_at")
    .eq("workspace_id", workspaceId)
    .eq("ig_account_id", igAccountId)
    .eq("kind", kind)
    .eq("active", true)
    .abortSignal(signal);
  return { data, error };
};
const mediaPostedAt: HandlerDeps["mediaPostedAt"] = async (workspaceId, igAccountId, mediaId, signal) => {
  const { data, error } = await supabase
    .from("ig_media")
    .select("posted_at")
    .eq("workspace_id", workspaceId)
    .eq("ig_account_id", igAccountId)
    .eq("media_id", mediaId)
    .abortSignal(signal)
    .maybeSingle();
  const postedAt = (data as { posted_at?: unknown } | null)?.posted_at;
  return { data: typeof postedAt === "string" ? postedAt : null, error };
};
// webhook_events não tem workspace: a linha vem pela chave do payload do próprio job
const eventReceivedAt: HandlerDeps["eventReceivedAt"] = async (webhookEventId, signal) => {
  const { data, error } = await supabase
    .from("webhook_events")
    .select("received_at")
    .eq("id", webhookEventId)
    .abortSignal(signal)
    .maybeSingle();
  const receivedAt = (data as { received_at?: unknown } | null)?.received_at;
  return { data: typeof receivedAt === "string" ? receivedAt : null, error };
};
// URL assinada do anexo do fluxo (B3.20d), com a service_role; o erro do Storage sobe e o motor troca por texto fixo
const signedUrls: HandlerDeps["signedUrls"] = async (paths, seconds) => {
  const { data, error } = await supabase.storage.from("mw-flow-assets").createSignedUrls(paths, seconds);
  if (error) throw error;
  return (data ?? []).flatMap((s) => (s.path && s.signedUrl ? [{ path: s.path, url: s.signedUrl }] : []));
};
const evolution: EvolutionConfig = {
  url: Deno.env.get("MW_EVOLUTION_URL") ?? "",
  apiKey: Deno.env.get("MW_EVOLUTION_API_KEY") ?? "",
  fetch,
};
const handlers = createHandlers({
  rpc,
  log,
  send: { sendPrivateReply, sendMessage, sendPublicReply },
  fetch,
  now: () => new Date(),
  enqueueJob,
  listTriggers,
  mediaPostedAt,
  eventReceivedAt,
  signedUrls,
  evolutionLogout: (instance, signal) => logoutInstance(evolution, instance, signal),
});

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
  const expected = Deno.env.get("MW_CRON_SECRET") ?? "";
  if (!expected || !timingSafeEqual(req.headers.get("x-mw-cron-secret") ?? "", expected)) {
    return new Response("unauthorized", { status: 401 });
  }

  // ?mode=fast (B3.21): cron de 10 s, só esperas vencidas e a fila; sem o parâmetro, a invocação completa de sempre
  const fast = new URL(req.url).searchParams.get("mode") === "fast";
  const { summary, error } = await runWorker(crypto.randomUUID(), { rpc, now: Date.now, handlers, log, fast });
  const modo = fast ? "rapido" : "completo";

  if (error) {
    console.error(JSON.stringify({ msg: "mw-job-worker: erro", modo, ...summary, erro: errorMessage(error) }));
    return Response.json({ ...summary, erro: "failed" }, { status: 500 });
  }
  console.log(JSON.stringify({ msg: "mw-job-worker: resumo", modo, ...summary }));
  return Response.json(summary);
});

function timingSafeEqual(a: string, b: string): boolean {
  const aBytes = encoder.encode(a);
  const bBytes = encoder.encode(b);
  if (aBytes.length !== bBytes.length) return false;
  let diff = 0;
  for (let i = 0; i < aBytes.length; i++) diff |= aBytes[i] ^ bBytes[i];
  return diff === 0;
}
