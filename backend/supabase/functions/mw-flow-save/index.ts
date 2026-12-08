// Salvar rascunho do fluxo (B2.3b). Lógica em handler.ts; aqui só o cliente do usuário e o log.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler } from "./handler.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "";

Deno.serve(createHandler({
  forUser(jwt) {
    // chave anon + JWT do usuário: RLS e auth.uid() valem, nada de service_role aqui
    const client = createClient(SUPABASE_URL, ANON_KEY, {
      db: { schema: "manywolf" },
      global: { headers: { Authorization: `Bearer ${jwt}` } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    return {
      async userId() {
        const { data, error } = await client.auth.getUser(jwt);
        return error || !data.user ? null : data.user.id;
      },
      async flowWorkspace(flowId) {
        const { data, error } = await client.from("flows").select("workspace_id").eq("id", flowId).maybeSingle();
        if (error) throw error;
        return data ? String(data.workspace_id) : null;
      },
      async assets(workspaceId, ids) {
        const { data, error } = await client.from("flow_assets").select("id, kind, uploaded_at")
          .eq("workspace_id", workspaceId).in("id", ids);
        if (error) throw error;
        return data ?? [];
      },
      async saveDraft(flowId, graph, expectedRevision) {
        const { data, error } = await client.rpc("save_flow_draft", {
          p_flow_id: flowId,
          p_graph: graph,
          p_expected_revision: expectedRevision,
        });
        return { data, error };
      },
      async draftRevision(flowId) {
        const { data, error } = await client.from("flows").select("draft_revision").eq("id", flowId).maybeSingle();
        if (error) throw error;
        return data ? Number(data.draft_revision) : null;
      },
    };
  },
  log: (entry) => console.error(JSON.stringify(entry)),
}));
