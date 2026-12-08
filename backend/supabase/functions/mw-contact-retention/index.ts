// Retenção da importação de contatos (L.17 + L.18). Lógica em worker.ts; aqui só o cliente service_role, o bucket, o
// segredo do cron e o log. Deploy com --no-verify-jwt: quem chama é o cron mw-contact-retention com x-mw-cron-secret.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler } from "./worker.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const service = createClient(
  SUPABASE_URL,
  SERVICE_KEY,
  { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } },
);
// bucket privado, sem policy em storage.objects: só a API do Storage com service_role apaga. L.17b: o mesmo DELETE do
// bucket.remove (que não aceita sinal), com o prazo da chamada
const REMOVE_URL = `${SUPABASE_URL}/storage/v1/object/mw-contact-imports`;

Deno.serve(createHandler({
  cronSecret: Deno.env.get("MW_CRON_SECRET") ?? "",
  async rpc(fn, args, signal) {
    const { data, error } = await service.rpc(fn, args).abortSignal(signal);
    return { data, error };
  },
  async removeObject(path, signal) {
    const res = await fetch(REMOVE_URL, {
      method: "DELETE",
      headers: { Authorization: `Bearer ${SERVICE_KEY}`, apikey: SERVICE_KEY, "content-type": "application/json" },
      body: JSON.stringify({ prefixes: [path] }),
      signal,
    });
    // o corpo (lista do que saiu) não importa: cancelado sem esperar
    res.body?.cancel().catch(() => {});
    // objeto que não existe volta 200 com a lista vazia
    if (!res.ok) throw Object.assign(new Error("storage"), { status: res.status });
  },
  log: (level, entry) => console[level](JSON.stringify(entry)),
  now: Date.now,
}));
