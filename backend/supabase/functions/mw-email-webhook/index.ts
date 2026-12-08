// Eventos do Resend (B3 do e-mail). Lógica em handler.ts (inclusive a verificação Svix sobre os bytes, B3e); aqui o
// segredo, o cliente service_role e o log. Deploy com --no-verify-jwt: quem chama é o Resend, conferido pela assinatura
// Svix (MW_RESEND_WEBHOOK_SECRET).
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler, svixVerifier } from "./handler.ts";

const secret = Deno.env.get("MW_RESEND_WEBHOOK_SECRET") ?? "";
const service = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } },
);
// segredo fora do formato vira "sem segredo" (503), sem derrubar
const verifier = secret ? svixVerifier(secret) : null;

Deno.serve(createHandler({
  secret: verifier ? secret : "",
  verify: (body, headers) => {
    if (!verifier) return Promise.reject(new Error("sem segredo"));
    return verifier(body, headers);
  },
  // B3e: o prazo (DB_CALL_MS) vem do handler pelo signal
  async ingest(args, signal) {
    const { data, error } = await service.rpc("email_event_ingest", args).abortSignal(signal);
    return { data, error };
  },
  log: (entry) => console.error(JSON.stringify(entry)),
}));
