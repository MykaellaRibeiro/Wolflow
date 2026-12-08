// Envio das campanhas de e-mail (B5.4b). Lógica em sender.ts; aqui só o cliente service_role, o Resend, os secrets e o
// log. Deploy com --no-verify-jwt: quem chama é o cron mw-email-sender com x-mw-cron-secret.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createBatchSender } from "./resend-batch.ts";
import { createHandler } from "./sender.ts";

// timeout de cada chamada ao Resend, sem retry na chamada (o retry é do banco, com a mesma chave)
const RESEND_TIMEOUT_MS = 10_000;
const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const RESEND_KEY = Deno.env.get("MW_RESEND_API_KEY") ?? "";

const service = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
});

Deno.serve(createHandler({
  cronSecret: Deno.env.get("MW_CRON_SECRET") ?? "",
  frontUrl: Deno.env.get("MW_FRONT_PUBLIC_URL") ?? "",
  unsubscribeUrl: `${SUPABASE_URL}/functions/v1/mw-email-unsubscribe`,
  hasResendKey: RESEND_KEY !== "",
  async rpc(fn, args) {
    const { data, error } = await service.rpc(fn, args);
    return { data, error };
  },
  sendBatch: createBatchSender({ apiKey: RESEND_KEY, fetch, timeoutMs: RESEND_TIMEOUT_MS }),
  log: (level, entry) => console[level](JSON.stringify(entry)),
  now: Date.now,
  sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
}));
