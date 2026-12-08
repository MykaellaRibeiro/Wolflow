// Envio das vendas pagas ao Meta pela API de Conversões (B20b). Lógica em handler.ts e meta.ts; aqui o cliente
// service_role, o fetch do Meta, o segredo do cron e o log. Deploy com --no-verify-jwt: quem chama é o cron
// mw-meta-capi, com x-mw-cron-secret (MW_CRON_SECRET). O token do Meta de cada workspace vem do Vault pela
// meta_capi_prepare e só fica na memória da chamada. Versão do Graph: MW_META_GRAPH_VERSION (a mesma do ig-send) ou a
// padrão de meta.ts.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler } from "./handler.ts";
import { sendPurchase } from "./meta.ts";

const service = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } },
);
const version = Deno.env.get("MW_META_GRAPH_VERSION") ?? undefined;

Deno.serve(createHandler({
  cronSecret: Deno.env.get("MW_CRON_SECRET") ?? "",
  async rpc(fn, args, signal) {
    const { data, error } = await service.rpc(fn, args).abortSignal(signal);
    return { data, error };
  },
  send: (p, signal) => sendPurchase(p, { fetch, version, signal }),
  log: (entry) => console.error(JSON.stringify(entry)),
}));
