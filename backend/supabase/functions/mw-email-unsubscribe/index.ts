// Descadastro de e-mail (B5.4c). Lógica em handler.ts; aqui só o cliente service_role e o log. Pública: deploy com
// --no-verify-jwt (o one-click do Gmail e do Outlook não manda login); o que autoriza é o token da query.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler } from "./handler.ts";

const service = createClient(Deno.env.get("SUPABASE_URL") ?? "", Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
});

Deno.serve(createHandler({
  async rpc(fn, args) {
    const { data, error } = await service.rpc(fn, args);
    return { data, error };
  },
  log: (entry) => console.error(JSON.stringify(entry)),
}));
