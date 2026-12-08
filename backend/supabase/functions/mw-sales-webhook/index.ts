// Entrada genérica de vendas (B20a). Lógica em handler.ts (assinatura sobre os bytes, formato e respostas); aqui o
// cliente service_role e o log. Deploy com --no-verify-jwt: quem chama é a plataforma de checkout, conferida pela
// assinatura HMAC com o segredo da fonte (no Vault, lido pela sales_source_secret).
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler } from "./handler.ts";

const service = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } },
);

Deno.serve(createHandler({
  async secret(sourceId, signal) {
    const { data, error } = await service.rpc("sales_source_secret", { p_source_id: sourceId }).abortSignal(signal);
    return { data, error };
  },
  async ingest(args, signal) {
    const { data, error } = await service.rpc("sales_ingest", args).abortSignal(signal);
    return { data, error };
  },
  log: (entry) => console.error(JSON.stringify(entry)),
}));
