// Verificador do domínio de envio (B5.2 entrega 3). Lógica em worker.ts; aqui só o cliente service_role, o Resend, o
// segredo do cron e o log. Deploy com --no-verify-jwt: quem chama é o cron mw-email-worker com x-mw-cron-secret.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createResend } from "../mw-email-domain/resend.ts";
import { createHandler } from "./worker.ts";

// timeout de cada chamada ao Resend, sem retry na chamada (o retry é do job)
const RESEND_TIMEOUT_MS = 10_000;
// prazo de cada consulta de DNS do DMARC
const DNS_TIMEOUT_MS = 5_000;

const service = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } },
);

Deno.serve(createHandler({
  cronSecret: Deno.env.get("MW_CRON_SECRET") ?? "",
  async rpc(fn, args) {
    const { data, error } = await service.rpc(fn, args);
    return { data, error };
  },
  // filtrada pelo workspace do job, nunca só pelo id
  async domain(id, workspaceId) {
    const { data, error } = await service.from("email_domains")
      .select("id, workspace_id, name, status, resend_domain_id, verify_requested_at")
      .eq("id", id)
      .eq("workspace_id", workspaceId)
      .maybeSingle();
    if (error) throw error;
    return data;
  },
  resend: createResend({ apiKey: Deno.env.get("MW_RESEND_API_KEY") ?? "", fetch, timeoutMs: RESEND_TIMEOUT_MS }),
  // DMARC (B5.4f): TXT pelo DNS da Edge, até 5 s por consulta
  resolveTxt: (name) => Deno.resolveDns(name, "TXT", { signal: AbortSignal.timeout(DNS_TIMEOUT_MS) }),
  log: (level, entry) => console[level](JSON.stringify(entry)),
  now: Date.now,
  sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
}));
