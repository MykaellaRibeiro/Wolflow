// Publicar fluxo (B2.3b). Lógica em handler.ts; aqui só os clientes e o log.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler } from "./handler.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const options = { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } };

// service_role só para a rpc publish_flow_version; quem publica vai no p_user_id, conferido em memberships
const service = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", options);

Deno.serve(createHandler({
  forUser(jwt) {
    // chave anon + JWT do usuário: a leitura do rascunho passa pela RLS
    const client = createClient(SUPABASE_URL, ANON_KEY, {
      ...options,
      global: { headers: { Authorization: `Bearer ${jwt}` } },
    });
    return {
      async userId() {
        const { data, error } = await client.auth.getUser(jwt);
        return error || !data.user ? null : data.user.id;
      },
      async readDraft(flowId) {
        const { data, error } = await client.from("flows").select("draft_graph, draft_revision, workspace_id")
          .eq("id", flowId).maybeSingle();
        if (error) throw error;
        return data;
      },
      async assets(workspaceId, ids) {
        const { data, error } = await client.from("flow_assets").select("id, kind, uploaded_at")
          .eq("workspace_id", workspaceId).in("id", ids);
        if (error) throw error;
        return data ?? [];
      },
    };
  },
  async publish(args) {
    const { data, error } = await service.rpc("publish_flow_version", args);
    return { data, error };
  },
  log: (entry) => console.error(JSON.stringify(entry)),
}));
