// Verificação da equipe Wolf (B38). Lógica em handler.ts; aqui só o cliente service_role, o Resend, os secrets e o log.
// Deploy com --no-verify-jwt: a tela manda o JWT e o login é conferido no handler (o preflight OPTIONS não leva token).
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler, type Mail } from "./handler.ts";

// timeout da chamada ao Resend, sem retry na chamada
const RESEND_TIMEOUT_MS = 10_000;
const FROM = "WolFlow <contato@news.wolfaceleradora.com>";
const RESEND_KEY = Deno.env.get("MW_RESEND_API_KEY") ?? "";

const service = createClient(Deno.env.get("SUPABASE_URL") ?? "", Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
});

async function sendMail(mail: Mail): Promise<{ ok: boolean; code: string }> {
  try {
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${RESEND_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from: FROM, to: [mail.to], subject: mail.subject, text: mail.text, html: mail.html }),
      signal: AbortSignal.timeout(RESEND_TIMEOUT_MS),
    });
    await res.body?.cancel();
    return { ok: res.ok, code: `http_${res.status}` };
  } catch {
    return { ok: false, code: "rede" };
  }
}

Deno.serve(createHandler({
  async userId(jwt) {
    const { data, error } = await service.auth.getUser(jwt);
    return error || !data.user ? null : data.user.id;
  },
  async rpc(fn, args) {
    const { data, error } = await service.rpc(fn, args);
    return { data, error };
  },
  sendMail,
  hasResendKey: RESEND_KEY !== "",
  log: (entry) => console.error(JSON.stringify(entry)),
}));
