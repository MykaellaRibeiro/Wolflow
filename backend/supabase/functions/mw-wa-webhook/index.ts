// Webhook da Evolution (B4.1): só liga o handler ao banco, ao worker e ao runtime.
// A lógica fica em handler.ts.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createWebhookHandler } from "./handler.ts";

// global do Supabase Edge Runtime
declare const EdgeRuntime: { waitUntil(promise: Promise<unknown>): void };

// service_role: a Edge não resolve workspace (ingest_wa_event, pela instância) e só grava pelo store_wa_webhook_event
// e, no filtro de prova (B4.2c4), pelo enqueue_wa_group_members_by_event
const supabase = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } },
);

// B17: cache do interruptor (erro de leitura vale desligado até a próxima leitura)
const switchCache = { on: false, until: 0 };
// L.38: cache da liberação por instância, 1 min (erro vale desligada até a próxima leitura)
const releasedCache = new Map<string, { on: boolean; until: number }>();

Deno.serve(createWebhookHandler({
  secret: Deno.env.get("MW_EVOLUTION_WEBHOOK_SECRET") ?? "",
  syncOnlyPrefix: Deno.env.get("MW_WA_SYNC_ONLY_PREFIX") ?? "",
  // L.38: a conta da instância liberada pela Wolf, lida no banco no máximo 1 vez por minuto por instância
  syncReleased: async (instance) => {
    const hit = releasedCache.get(instance);
    if (hit && Date.now() < hit.until) return hit.on;
    const { data, error } = await supabase.rpc("wa_sync_released", { p_instance: instance });
    const on = !error && data === true;
    if (releasedCache.size > 1000) releasedCache.clear();
    releasedCache.set(instance, { on, until: Date.now() + 60_000 });
    return on;
  },
  // B9v: chave do HMAC do votante; sem ela, o voto é ignorado (vote_hash_key_missing)
  voteHashKey: Deno.env.get("MW_WA_VOTE_HASH_KEY") ?? "",
  // B17: o interruptor da gravação de mensagens de grupo, lido no banco no máximo 1 vez por minuto por instância da Edge
  groupMessagesEnabled: async () => {
    if (Date.now() < switchCache.until) return switchCache.on;
    const { data, error } = await supabase.rpc("wa_group_messages_enabled");
    switchCache.on = !error && data === true;
    switchCache.until = Date.now() + 60_000;
    return switchCache.on;
  },
  // conta pela instância (nunca pelo payload), grupo dela pelo jid; o banco confere e enfileira
  enqueueMembers: async (instance, groupJid, prefix) => {
    const { data, error } = await supabase.rpc("enqueue_wa_group_members_by_event", {
      p_instance: instance,
      p_group_jid: groupJid,
      p_prefix: prefix,
    });
    return { data: typeof data === "string" ? data : null, error };
  },
  storeEvent: async (eventId, payload) => {
    const { data, error } = await supabase.rpc("store_wa_webhook_event", { p_event_id: eventId, p_payload: payload });
    return { data: typeof data === "number" ? data : null, error };
  },
  wake: () =>
    fetch(`${Deno.env.get("SUPABASE_URL") ?? ""}/functions/v1/mw-job-worker`, {
      method: "POST",
      headers: { "x-mw-cron-secret": Deno.env.get("MW_CRON_SECRET") ?? "" },
    }),
  waitUntil: (promise) => EdgeRuntime.waitUntil(promise),
}));
