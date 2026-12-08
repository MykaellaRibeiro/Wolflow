// Domínio de envio de e-mail pelo Resend (B5.2 entrega 2). Lógica em handler.ts; aqui só os clientes, o Resend e o
// log. Deploy com --no-verify-jwt: o login é conferido no handler.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler } from "./handler.ts";
import { createResend } from "./resend.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const options = { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } };
// timeout de cada chamada ao Resend, sem retry
const RESEND_TIMEOUT_MS = 10_000;

// service_role só para ler a linha do workspace e chamar as RPCs de escrita (attach, begin_verify, mark_verify, delete)
const service = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", options);

Deno.serve(createHandler({
  forUser(jwt) {
    // chave anon + JWT do usuário: auth.uid() vale em email_domain_access e email_domain_reserve
    const client = createClient(SUPABASE_URL, ANON_KEY, {
      ...options,
      global: { headers: { Authorization: `Bearer ${jwt}` } },
    });
    return {
      async userId() {
        const { data, error } = await client.auth.getUser(jwt);
        return error || !data.user ? null : data.user.id;
      },
      async rpc(fn, args) {
        const { data, error } = await client.rpc(fn, args);
        return { data, error };
      },
    };
  },
  service: {
    async domain(workspaceId) {
      const { data, error } = await service.from("email_domains")
        .select("id, name, status, resend_domain_id, records, verify_requested_at")
        .eq("workspace_id", workspaceId)
        .maybeSingle();
      if (error) throw error;
      return data;
    },
    async rpc(fn, args) {
      const { data, error } = await service.rpc(fn, args);
      return { data, error };
    },
  },
  resend: createResend({ apiKey: Deno.env.get("MW_RESEND_API_KEY") ?? "", fetch, timeoutMs: RESEND_TIMEOUT_MS }),
  log: (entry) => console.error(JSON.stringify(entry)),
}));
