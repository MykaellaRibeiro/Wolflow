// Envio de teste de uma campanha (B5.4d). Lógica em handler.ts; aqui só o cliente service_role, o Resend, os secrets e o
// log. Deploy com --no-verify-jwt: a tela manda o JWT e o login é conferido no handler (o preflight OPTIONS não leva
// token), como na mw-email-domain.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createBatchSender } from "../mw-email-sender/resend-batch.ts";
import { createHandler } from "./handler.ts";

// timeout da chamada ao Resend, sem retry na chamada
const RESEND_TIMEOUT_MS = 10_000;
const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const RESEND_KEY = Deno.env.get("MW_RESEND_API_KEY") ?? "";

const service = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
});

Deno.serve(createHandler({
  async userId(jwt) {
    const { data, error } = await service.auth.getUser(jwt);
    return error || !data.user ? null : data.user.id;
  },
  async rpc(fn, args) {
    const { data, error } = await service.rpc(fn, args);
    return { data, error };
  },
  sendBatch: createBatchSender({ apiKey: RESEND_KEY, fetch, timeoutMs: RESEND_TIMEOUT_MS }),
  frontUrl: Deno.env.get("MW_FRONT_PUBLIC_URL") ?? "",
  unsubscribeUrl: `${SUPABASE_URL}/functions/v1/mw-email-unsubscribe`,
  hasResendKey: RESEND_KEY !== "",
  log: (entry) => console.error(JSON.stringify(entry)),
}));
