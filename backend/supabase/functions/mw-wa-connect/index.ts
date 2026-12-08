// Conexão de número de WhatsApp (B4.1; desconectar e remover na B4.2j). Lógica em handler.ts; aqui só o cliente, a
// Evolution e o log.
import { createClient } from "npm:@supabase/supabase-js@2";
import {
  connectInstance,
  createInstance,
  deleteInstance,
  type EvolutionConfig,
  logoutInstance,
} from "./evolution.ts";
import { ARCHIVED, type BeginResult, createHandler, type StartResult } from "./handler.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
// a criação com QR espera a Evolution gerar o código; acima disto a chamada conta como rede
const EVOLUTION_TIMEOUT_MS = 30_000;

// service_role só para validar o JWT, ler o papel pela actor_workspace_access (B42) e chamar as RPCs da conexão
const supabase = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
});
const evolution: EvolutionConfig = {
  url: Deno.env.get("MW_EVOLUTION_URL") ?? "",
  apiKey: Deno.env.get("MW_EVOLUTION_API_KEY") ?? "",
  fetch,
};
const webhook = {
  url: `${SUPABASE_URL}/functions/v1/mw-wa-webhook`,
  secret: Deno.env.get("MW_EVOLUTION_WEBHOOK_SECRET") ?? "",
};

Deno.serve(createHandler({
  async userId(jwt) {
    const { data, error } = await supabase.auth.getUser(jwt);
    return error || !data.user ? null : data.user.id;
  },
  // B42: o papel pela actor_workspace_access (barra a equipe sem verificação); não membro ou workspace inexistente é
  // null; empresa arquivada é ARCHIVED
  async role(workspaceId, userId) {
    const { data, error } = await supabase.rpc("actor_workspace_access", { p_actor: userId, p_workspace_id: workspaceId });
    if (error) throw error;
    const status = data && typeof data === "object" ? (data as Record<string, unknown>).status : null;
    if (status === "workspace_archived") return ARCHIVED;
    const role = data && typeof data === "object" ? (data as Record<string, unknown>).role : null;
    return status === "ok" && typeof role === "string" ? role : null;
  },
  async startConnection(workspaceId, waAccountId) {
    const { data, error } = await supabase.rpc("start_wa_connection", {
      p_workspace_id: workspaceId,
      p_wa_account_id: waAccountId,
    });
    if (error) throw error;
    const [row] = (Array.isArray(data) ? data : []) as StartResult[];
    if (!row) throw new Error("start_wa_connection sem linha de retorno");
    return row;
  },
  async beginAction(workspaceId, waAccountId, action) {
    const { data, error } = await supabase.rpc("begin_wa_account_action", {
      p_workspace_id: workspaceId,
      p_wa_account_id: waAccountId,
      p_action: action,
    });
    if (error) throw error;
    const row = data as BeginResult | null;
    if (!row || typeof row.result !== "string") throw new Error("begin_wa_account_action sem resultado");
    return { result: row.result, evolution_instance: typeof row.evolution_instance === "string" ? row.evolution_instance : null };
  },
  async finishAction(workspaceId, waAccountId, action, ok) {
    const { data, error } = await supabase.rpc("finish_wa_account_action", {
      p_workspace_id: workspaceId,
      p_wa_account_id: waAccountId,
      p_action: action,
      p_ok: ok,
    });
    if (error) throw error;
    if (typeof data !== "string") throw new Error("finish_wa_account_action sem resultado");
    return data;
  },
  evolution: {
    create: (instance) => createInstance(evolution, instance, webhook, AbortSignal.timeout(EVOLUTION_TIMEOUT_MS)),
    connect: (instance) => connectInstance(evolution, instance, AbortSignal.timeout(EVOLUTION_TIMEOUT_MS)),
    logout: (instance) => logoutInstance(evolution, instance, AbortSignal.timeout(EVOLUTION_TIMEOUT_MS)),
    remove: (instance) => deleteInstance(evolution, instance, AbortSignal.timeout(EVOLUTION_TIMEOUT_MS)),
  },
  log: (entry) => console.error(JSON.stringify(entry)),
}));
