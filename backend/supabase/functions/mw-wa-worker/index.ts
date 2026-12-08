// Worker do WhatsApp (B4.2c). Lógica em worker.ts; aqui só o cliente service_role, a Evolution, o segredo do cron, o
// filtro temporário da prova real e o log. Deploy com --no-verify-jwt: quem chama é o cron mw-wa-worker com
// x-mw-cron-secret.
import { createClient } from "npm:@supabase/supabase-js@2";
import { DB_CALL_MS } from "./budget.ts";
import { createHandler } from "./worker.ts";
// B22d: a foto do grupo vem do CDN do WhatsApp pelo download sem SSRF do _shared (só leitura dele)
import { safeFetch } from "../_shared/safe-fetch.ts";

const PICTURE_BUCKET = "mw-group-pictures";
const PICTURE_TYPES = ["image/jpeg", "image/png", "image/webp"];

// B4.2a2d: toda chamada do cliente sem signal próprio (a URL assinada do Storage) tem prazo de 10 s; as RPCs e as
// leituras recebem o signal do prazo da invocação
const service = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  {
    db: { schema: "manywolf" },
    auth: { persistSession: false, autoRefreshToken: false },
    global: {
      fetch: (input, init) => fetch(input, { ...init, signal: init?.signal ?? AbortSignal.timeout(DB_CALL_MS) }),
    },
  },
);

Deno.serve(createHandler({
  cronSecret: Deno.env.get("MW_CRON_SECRET") ?? "",
  async rpc(fn, args, signal) {
    const query = service.rpc(fn, args);
    const { data, error } = await (signal ? query.abortSignal(signal) : query);
    return { data, error };
  },
  // filtradas pelo workspace do job, nunca só pelo id
  async account(id, workspaceId, signal) {
    const query = service.from("wa_accounts")
      .select("id, workspace_id, provider, status, status_reason, phone, evolution_instance, evolution_deleted_at, status_event_at, sync_released_at, sync_released_phone")
      .eq("id", id)
      .eq("workspace_id", workspaceId);
    const { data, error } = await (signal ? query.abortSignal(signal) : query).maybeSingle();
    if (error) throw error;
    return data;
  },
  async group(id, workspaceId, signal) {
    const query = service.from("wa_groups")
      .select("id, workspace_id, wa_account_id, group_jid, subject, picture_url, picture_key")
      .eq("id", id)
      .eq("workspace_id", workspaceId);
    const { data, error } = await (signal ? query.abortSignal(signal) : query).maybeSingle();
    if (error) throw error;
    return data;
  },
  evolution: {
    url: Deno.env.get("MW_EVOLUTION_URL") ?? "",
    apiKey: Deno.env.get("MW_EVOLUTION_API_KEY") ?? "",
    fetch,
  },
  // B4.2g: URL assinada da mídia do disparo (10 min); erro vira null
  async signedUrl(bucket, path, seconds) {
    const { data, error } = await service.storage.from(bucket).createSignedUrl(path, seconds);
    return error || !data?.signedUrl ? null : data.signedUrl;
  },
  // B22d: a foto do grupo (só imagem, até maxBytes, sem SSRF); grava e apaga no bucket privado das fotos
  async fetchPicture(url, maxBytes, ms) {
    const res = await safeFetch(url, { maxBytes, deadlineMs: ms });
    const type = res.ok ? (res.contentType ?? "").split(";")[0].trim().toLowerCase() : "";
    if (!res.ok || res.status !== 200 || !PICTURE_TYPES.includes(type) || res.bytes.length === 0) return null;
    return { bytes: res.bytes, type };
  },
  async storePicture(path, bytes, type) {
    const { error } = await service.storage.from(PICTURE_BUCKET).upload(path, bytes, { contentType: type, upsert: false });
    if (error) throw error;
  },
  async removePicture(path) {
    const { error } = await service.storage.from(PICTURE_BUCKET).remove([path]);
    if (error) throw error;
  },
  syncOnlyPrefix: Deno.env.get("MW_WA_SYNC_ONLY_PREFIX") ?? "",
  log: (level, entry) => console[level](JSON.stringify(entry)),
  now: Date.now,
}));
