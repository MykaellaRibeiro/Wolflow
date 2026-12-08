// Limpeza da empresa apagada de vez (B40). Lógica em handler.ts; aqui só o cliente service_role, a Evolution, o Resend,
// o Storage, o Meta (B42c: o cancelamento da assinatura do Instagram, _shared/ig-unsubscribe.ts, o mesmo do job
// ig_unsubscribe do mw-job-worker), o e-mail de aviso, o segredo do cron e o log. Deploy com --no-verify-jwt: quem chama é o cron
// mw-workspace-purge com x-mw-cron-secret. Usa o cliente da Evolution do mw-wa-connect e o do Resend do mw-email-domain
// (mudança neles pede deploy desta também).
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler, type Mail } from "./handler.ts";
import { deleteInstance, type EvolutionConfig, logoutInstance } from "../mw-wa-connect/evolution.ts";
import { createResend } from "../mw-email-domain/resend.ts";
import { metaUnsubscribe } from "../_shared/ig-unsubscribe.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const RESEND_KEY = Deno.env.get("MW_RESEND_API_KEY") ?? "";
// teto de cada chamada externa, sem retry na chamada (a fila repete)
const CALL_TIMEOUT_MS = 15_000;
const FROM = "WolFlow <contato@news.wolfaceleradora.com>";
// teto da listagem de uma pasta: o resto sai na execução seguinte
const LIST_MAX = 5_000;
const LIST_PAGE = 1_000;
const LIST_DEPTH = 4;

const service = createClient(SUPABASE_URL, SERVICE_KEY, {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
});
const evolution: EvolutionConfig = {
  url: Deno.env.get("MW_EVOLUTION_URL") ?? "",
  apiKey: Deno.env.get("MW_EVOLUTION_API_KEY") ?? "",
  fetch,
};
const resend = createResend({ apiKey: RESEND_KEY, fetch, timeoutMs: CALL_TIMEOUT_MS });
const storageHeaders = { Authorization: `Bearer ${SERVICE_KEY}`, apikey: SERVICE_KEY, "content-type": "application/json" };

// buckets privados e o público sem policy de escrita: só a API do Storage com service_role apaga
async function removeObjects(bucket: string, paths: string[]): Promise<{ ok: boolean; status: number | null }> {
  if (paths.length === 0) return { ok: true, status: 200 };
  try {
    const res = await fetch(`${SUPABASE_URL}/storage/v1/object/${encodeURIComponent(bucket)}`, {
      method: "DELETE",
      headers: storageHeaders,
      body: JSON.stringify({ prefixes: paths }),
      signal: AbortSignal.timeout(CALL_TIMEOUT_MS),
    });
    await res.body?.cancel().catch(() => {});
    return { ok: res.ok, status: res.status };
  } catch {
    return { ok: false, status: null };
  }
}

// todos os objetos debaixo da pasta, descendo nas subpastas (item sem id é pasta)
async function listObjects(bucket: string, folder: string) {
  const paths: string[] = [];
  const queue: { folder: string; depth: number }[] = [{ folder, depth: 0 }];
  while (queue.length > 0) {
    const cur = queue.shift()!;
    for (let offset = 0;; offset += LIST_PAGE) {
      let items: unknown;
      try {
        const res = await fetch(`${SUPABASE_URL}/storage/v1/object/list/${encodeURIComponent(bucket)}`, {
          method: "POST",
          headers: storageHeaders,
          body: JSON.stringify({ prefix: cur.folder, limit: LIST_PAGE, offset, sortBy: { column: "name", order: "asc" } }),
          signal: AbortSignal.timeout(CALL_TIMEOUT_MS),
        });
        if (!res.ok) {
          await res.body?.cancel().catch(() => {});
          return { ok: false, status: res.status, paths, truncated: false };
        }
        items = await res.json();
      } catch {
        return { ok: false, status: null, paths, truncated: false };
      }
      if (!Array.isArray(items)) return { ok: false, status: 502, paths, truncated: false };
      for (const it of items as { name?: unknown; id?: unknown }[]) {
        if (typeof it?.name !== "string" || it.name === "") continue;
        const full = `${cur.folder}/${it.name}`;
        if (it.id === null || it.id === undefined) {
          if (cur.depth + 1 < LIST_DEPTH) queue.push({ folder: full, depth: cur.depth + 1 });
        } else {
          paths.push(full);
        }
        if (paths.length >= LIST_MAX) return { ok: true, status: 200, paths, truncated: true };
      }
      if (items.length < LIST_PAGE) break;
    }
  }
  return { ok: true, status: 200, paths, truncated: false };
}

async function sendMail(mail: Mail): Promise<{ ok: boolean; code: string }> {
  if (!RESEND_KEY) return { ok: false, code: "config" };
  try {
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${RESEND_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from: FROM, to: [mail.to], subject: mail.subject, text: mail.text, html: mail.html }),
      signal: AbortSignal.timeout(CALL_TIMEOUT_MS),
    });
    await res.body?.cancel().catch(() => {});
    return { ok: res.ok, code: `http_${res.status}` };
  } catch {
    return { ok: false, code: "rede" };
  }
}

Deno.serve(createHandler({
  cronSecret: Deno.env.get("MW_CRON_SECRET") ?? "",
  async rpc(fn, args) {
    const { data, error } = await service.rpc(fn, args);
    return { data, error };
  },
  evolution: {
    logout: (instance) => logoutInstance(evolution, instance, AbortSignal.timeout(CALL_TIMEOUT_MS)),
    remove: (instance) => deleteInstance(evolution, instance, AbortSignal.timeout(CALL_TIMEOUT_MS)),
  },
  resend: { list: (after) => resend.list(after), remove: (id) => resend.remove(id) },
  storage: { remove: removeObjects, list: listObjects },
  meta: { unsubscribe: (token) => metaUnsubscribe(token, AbortSignal.timeout(CALL_TIMEOUT_MS), fetch) },
  sendMail,
  log: (level, entry) => console[level](JSON.stringify(entry)),
  now: Date.now,
}));
