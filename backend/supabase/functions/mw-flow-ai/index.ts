// Rascunho de fluxo por IA (B6). Lógica em handler.ts e anthropic.ts; aqui só os clientes (service_role em db.ts e o do
// usuário), a IA pelos secrets ANTHROPIC_API_KEY e MW_ANTHROPIC_MODEL (opcional), o segredo do cron e o log. Deploy com
// --no-verify-jwt: o cron mw-flow-ai chama com x-mw-cron-secret; a chamada direta do front traz o JWT, conferido no
// handler. Toda chamada ao banco tem o prazo que o handler passa (até DB_CALL_MS, nunca além do saldo dos 55 s).
// B18: a campanha do WhatsApp pelo mesmo modelo e a página de captura pelo safeFetch (só https, nada interno).
// B18c: a ficha da oferta do lançamento pelo mesmo modelo (o PDF lido do bucket pelo service_role, na db.ts).
import { createClient } from "npm:@supabase/supabase-js@2";
import { safeFetch } from "../_shared/safe-fetch.ts";
import {
  createCampaignGenerator,
  createFichaGenerator,
  createGenerator,
  createPhaseGenerator,
  optionsFromEnv,
} from "./anthropic.ts";
import { createServiceDb } from "./db.ts";
import { createHandler, DB_CALL_MS } from "./handler.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const withTimeout: typeof fetch = (input, init) =>
  fetch(input, { ...init, signal: init?.signal ?? AbortSignal.timeout(DB_CALL_MS) });

const service = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
  global: { fetch: withTimeout },
});

Deno.serve(createHandler({
  cronSecret: Deno.env.get("MW_CRON_SECRET") ?? "",
  service: createServiceDb(service),
  forUser(jwt) {
    // chave anon + JWT do usuário: RLS e auth.uid() valem, nada de service_role aqui. Uma chamada por vez, cada uma com
    // o prazo dela (o auth.getUser não aceita signal: o prazo vai pelo fetch)
    let callMs = DB_CALL_MS;
    const client = createClient(SUPABASE_URL, ANON_KEY, {
      db: { schema: "manywolf" },
      global: {
        headers: { Authorization: `Bearer ${jwt}` },
        fetch: (input, init) => fetch(input, { ...init, signal: AbortSignal.timeout(callMs) }),
      },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    return {
      async userId(ms) {
        callMs = ms;
        const { data, error } = await client.auth.getUser(jwt);
        return error || !data.user ? null : data.user.id;
      },
      async draftWorkspace(draftId, ms) {
        callMs = ms;
        const { data, error } = await client.from("ai_flow_drafts").select("workspace_id").eq("id", draftId)
          .maybeSingle();
        if (error) throw error;
        return data ? String(data.workspace_id) : null;
      },
      async canEdit(workspaceId, ms) {
        callMs = ms;
        const { data, error } = await client.rpc("has_role", {
          p_workspace_id: workspaceId,
          p_roles: ["admin", "editor"],
        });
        if (error) throw error;
        return data === true;
      },
    };
  },
  generate: createGenerator(optionsFromEnv((name) => Deno.env.get(name))),
  generateCampaign: createCampaignGenerator(optionsFromEnv((name) => Deno.env.get(name))),
  generateFicha: createFichaGenerator(optionsFromEnv((name) => Deno.env.get(name))),
  generatePhase: createPhaseGenerator(optionsFromEnv((name) => Deno.env.get(name))),
  fetchPage: (url, maxBytes, deadlineMs) => safeFetch(url, { maxBytes, deadlineMs }),
  log: (level, entry) => console[level](JSON.stringify(entry)),
  now: Date.now,
}));
