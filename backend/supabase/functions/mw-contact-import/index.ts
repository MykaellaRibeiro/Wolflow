// Importação de contatos por CSV (B5.1). Lógica em handler.ts; aqui só os clientes, o bucket e o log.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler } from "./handler.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const options = { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } };

// service_role só no bucket privado (sem policy em storage.objects); o caminho vem da importação conferida pelas RPCs
const bucket = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", options)
  .storage.from("mw-contact-imports");

Deno.serve(createHandler({
  forUser(jwt) {
    // chave anon + JWT do usuário: RLS e auth.uid() valem nas leituras e nas RPCs
    const client = createClient(SUPABASE_URL, ANON_KEY, {
      ...options,
      global: { headers: { Authorization: `Bearer ${jwt}` } },
    });
    return {
      async userId() {
        const { data, error } = await client.auth.getUser(jwt);
        return error || !data.user ? null : data.user.id;
      },
      async customFields(workspaceId) {
        const { data, error } = await client.from("custom_fields").select("key, field_type")
          .eq("workspace_id", workspaceId);
        if (error) throw error;
        return data ?? [];
      },
      async rpc(fn, args) {
        const { data, error } = await client.rpc(fn, args);
        return { data, error };
      },
    };
  },
  storage: {
    async upload(path, bytes, contentType) {
      const { error } = await bucket.upload(path, bytes, { contentType, upsert: false });
      if (error) throw error;
    },
    async download(path) {
      const { data, error } = await bucket.download(path);
      return error || !data ? null : new Uint8Array(await data.arrayBuffer());
    },
  },
  commitBudgetMs: 90_000,
  now: () => Date.now(),
  log: (entry) => console.error(JSON.stringify(entry)),
}));
