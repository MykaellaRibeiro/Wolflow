// Moderação manual de comentários do Instagram. Lógica em handler.ts; aqui só os clientes, o fetch e o log.
// Deploy com --no-verify-jwt: a tela manda o JWT e o login é conferido no handler (o preflight OPTIONS não leva token).
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler } from "./handler.ts";

const URL = Deno.env.get("SUPABASE_URL") ?? "";
const ANON = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const options = { db: { schema: "manywolf" as const }, auth: { persistSession: false, autoRefreshToken: false } };
const service = createClient(URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", options);
// cliente do usuário: chave anon + o JWT dele, então RLS e auth.uid() valem
const asUser = (jwt: string) =>
  createClient(URL, ANON, { ...options, global: { headers: { Authorization: `Bearer ${jwt}` } } });

Deno.serve(createHandler({
  async userId(jwt) {
    const { data, error } = await service.auth.getUser(jwt);
    return error || !data.user ? null : data.user.id;
  },
  async account(jwt, igAccountId) {
    const { data, error } = await asUser(jwt).from("ig_accounts").select("workspace_id, status").eq("id", igAccountId)
      .maybeSingle();
    if (error || !data) return null;
    return { workspace_id: String(data.workspace_id), status: String(data.status) };
  },
  async hasRole(jwt, workspaceId, roles) {
    const { data, error } = await asUser(jwt).rpc("has_role", { p_workspace_id: workspaceId, p_roles: roles });
    return !error && data === true;
  },
  async token(igAccountId, workspaceId) {
    const { data, error } = await service.rpc("get_ig_token_for_sync", {
      p_ig_account_id: igAccountId,
      p_workspace_id: workspaceId,
    });
    const t = (data as { token?: unknown } | null)?.token;
    return error || typeof t !== "string" || t === "" ? null : t;
  },
  fetch,
  log: (entry) => console.error(JSON.stringify(entry)),
}));
