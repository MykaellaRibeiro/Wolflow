import type { AuthError, PostgrestError, Session } from "@supabase/supabase-js";

import { SUPABASE_ANON_KEY, SUPABASE_URL } from "./config";
import { supabase } from "./supabase";
import type { Database } from "./types";

type Tables = Database["manywolf"]["Tables"];
type Views = Database["manywolf"]["Views"];

export type Workspace = Pick<Tables["workspaces"]["Row"], "id" | "name" | "timezone">;

// Textos padrão dos erros do banco (03-FLUXO). 22023 não tem texto fixo: é o motivo da validação, a frase do
// backend quando ela é conhecida (cada leitor tem a lista dele); senão, a frase genérica.
const ERROR_MESSAGES: Record<string, string> = {
  P0002: "Não encontrado.",
  "42501": "Você não tem permissão para isso.",
  "23505": "Já existe um item com esse nome.",
};

const FALLBACK_MESSAGE = "Não foi possível carregar. Tente de novo em instantes.";

// P0002 numa ação sobre um item da lista (fluxo, tag, falha) que outra pessoa apagou: o padrão mais o contexto.
export const ITEM_SUMIU = "Não encontrado. A lista foi atualizada.";

// Erro com o texto padrão do código; 22023 só passa com uma frase da lista `conhecidas`.
function erroPadrao(
  error: PostgrestError,
  fallback: string,
  conhecidas: (string | RegExp)[] = [],
): ApiError {
  const code = error.code || null;
  const conhecida = conhecidas.some((f) =>
    typeof f === "string" ? f === error.message : f.test(error.message),
  );
  if (code === "22023" && conhecida) {
    return new ApiError(code, error.message);
  }
  return new ApiError(code, (code && ERROR_MESSAGES[code]) || fallback);
}

// Erro já traduzido para a tela. `code` é o código do Postgres, para a tela decidir o estado.
export class ApiError extends Error {
  readonly code: string | null;
  /** O hint do banco, quando a tela decide por ele (B42c: arquivada_ha_pouco, limite_exclusoes); nunca vai à tela. */
  readonly hint: string | null;

  constructor(code: string | null, message: string, hint: string | null = null) {
    super(message);
    this.name = "ApiError";
    this.code = code;
    this.hint = hint;
  }
}

export function messageFor(code: string | null): string {
  return (code && ERROR_MESSAGES[code]) || FALLBACK_MESSAGE;
}

function toApiError(error: PostgrestError): ApiError {
  const code = error.code || null;
  return new ApiError(code, messageFor(code));
}

export async function listWorkspaces(): Promise<Workspace[]> {
  const { data, error } = await supabase.from("workspaces").select("id, name, timezone");
  if (error) throw toApiError(error);
  return data;
}

export type Membership = Pick<Tables["memberships"]["Row"], "workspace_id" | "role">;

export async function listMyMemberships(userId: string): Promise<Membership[]> {
  const { data, error } = await supabase
    .from("memberships")
    .select("workspace_id, role")
    .eq("user_id", userId);
  if (error) throw toApiError(error);
  return data;
}

export async function listWorkspacesByIds(ids: string[]): Promise<Workspace[]> {
  const { data, error } = await supabase
    .from("workspaces")
    .select("id, name, timezone")
    .in("id", ids);
  if (error) throw toApiError(error);
  return data;
}

// Equipe Wolf e contas de clientes (B38, Manywolf docs/recados-front.md:845-901). Os erros vêm com o texto do servidor
// como veio; sem texto (ou texto técnico do banco), a frase padrão.
export const SEM_TEXTO = "Não foi possível concluir agora. Tente de novo em instantes.";

function b38Error(error: PostgrestError): ApiError {
  const texto = error.message?.trim();
  const tecnico =
    !texto || /permission denied|violates|syntax|function .* does not exist/i.test(texto);
  return new ApiError(error.code || null, tecnico ? SEM_TEXTO : texto, error.hint?.trim() || null);
}

/** Só é equipe o login @wolfgestao.com verificado pelo código do WolFlow (stable, por GET). */
export async function isWolfStaff(): Promise<boolean> {
  const { data, error } = await supabase.rpc("is_wolf_staff", undefined, { get: true });
  if (error) throw b38Error(error);
  return data === true;
}

export type VerificacaoEquipe = { verificado: boolean; enviado: boolean; venceEm: string | null };

/** Edge mw-staff-verify: { action: "send" } manda o código; { action: "confirm", code } confere. Erro: { error } com a
 *  frase pronta (400, 401, 403, 429, 502, 500), mostrada como veio. */
export async function staffVerify(
  body: { action: "send" } | { action: "confirm"; code: string },
): Promise<VerificacaoEquipe> {
  const { data, error } = await supabase.functions.invoke<Record<string, unknown>>(
    "mw-staff-verify",
    { body },
  );
  if (error) {
    const f = await edgeFailure(error);
    const texto = f.body?.["error"];
    // B42b (Manywolf docs/recados-front.md:1105-1108): no 3º código travado, 403 com motivo "blocked".
    const bloqueado = f.status === 403 && f.body?.["motivo"] === "blocked";
    throw new ApiError(
      bloqueado ? "blocked" : f.status ? String(f.status) : null,
      typeof texto === "string" && texto.trim() ? texto : SEM_TEXTO,
    );
  }
  return {
    verificado: data?.["verificado"] === true,
    enviado: data?.["enviado"] === true,
    venceEm: typeof data?.["vence_em"] === "string" ? data["vence_em"] : null,
  };
}

// Configurações › Empresa (B38, Manywolf docs/recados-front.md:880-887): só a equipe Wolf renomeia e arquiva. Erros
// (42501, P0002, 22023, 23505) com o texto do banco como veio; sem texto, o padrão (b38Error).
export async function renameWorkspace(
  id: string,
  name: string,
): Promise<{ id: string; name: string }> {
  const { data, error } = await supabase.rpc("workspace_rename", { p_id: id, p_name: name });
  if (error) throw b38Error(error);
  const o = objeto(data);
  return { id: textoOuNulo(o?.["id"]) ?? id, name: textoOuNulo(o?.["name"]) ?? name };
}

/** Arquivar para tudo da empresa no minuto seguinte (campanhas, grupos automáticos, fluxos, e-mails) e tira o acesso. */
export async function archiveWorkspace(id: string): Promise<void> {
  const { error } = await supabase.rpc("workspace_archive", { p_id: id });
  if (error) throw b38Error(error);
}

// Seletor de empresa (B38, recados-front.md:865-890). label: "DONO" ou "EQUIPE WOLF" para a equipe; o papel (admin,
// editor, agent, viewer) para o membro comum.
export type EmpresaDaLista = {
  id: string;
  name: string;
  label: string;
  archived_at: string | null;
};

/** Ativas (padrão) ou arquivadas, por nome (stable, por GET). A busca fica na tela (sem caixa e sem acento). */
export async function listEmpresas(arquivadas = false): Promise<EmpresaDaLista[]> {
  const { data, error } = await supabase.rpc(
    "workspaces_list",
    { p_archived: arquivadas },
    { get: true },
  );
  if (error) throw b38Error(error);
  return (data ?? []).map((e) => ({
    id: e.id,
    name: e.name,
    label: e.label,
    archived_at: e.archived_at ?? null,
  }));
}

/** Equipe: entra na empresa (vira admin na 1ª vez; pode chamar sempre). */
export async function workspaceEnter(id: string): Promise<void> {
  const { error } = await supabase.rpc("workspace_enter", { p_id: id });
  if (error) throw b38Error(error);
}

/** Equipe: cria a empresa (quem cria já é admin); devolve o id. */
export async function workspaceCreate(name: string, timezone: string): Promise<string> {
  const { data, error } = await supabase.rpc("workspace_create", {
    p_name: name,
    p_timezone: timezone,
  });
  if (error) throw b38Error(error);
  const id = objeto(data)?.["id"];
  if (typeof id !== "string") throw new ApiError(null, SEM_TEXTO);
  return id;
}

/** Equipe: restaura a arquivada (tudo volta pausado). */
export async function workspaceRestore(id: string): Promise<void> {
  const { error } = await supabase.rpc("workspace_restore", { p_id: id });
  if (error) throw b38Error(error);
}

// Apagar cliente de vez (B40 e B42c, Manywolf docs/recados-front.md:965-997 e :1112-1129): só a equipe Wolf, só a
// arquivada há pelo menos 24 h, até 3 pedidos por pessoa em 24 h. Não apaga na hora: a limpeza roda em segundo plano.
// Erros com o texto como veio; o hint (arquivada_ha_pouco, limite_exclusoes) vai no ApiError para a tela decidir.
export async function workspaceDeleteRequest(id: string, nomeDigitado: string): Promise<void> {
  const { error } = await supabase.rpc("workspace_delete_request", {
    p_id: id,
    p_confirm_name: nomeDigitado,
  });
  if (error) throw b38Error(error);
}

export type ExclusaoEmpresa = {
  id: string;
  workspaceId: string;
  name: string;
  /** "apagando" ou "falhou"; a concluída não vem. */
  status: string;
  failedStep: string | null;
  requestedAt: string;
};

/** As exclusões pedidas (apagando ou falhou), a mais nova primeiro. */
export async function listExclusoes(): Promise<ExclusaoEmpresa[]> {
  const { data, error } = await supabase.rpc("workspace_deletions_list");
  if (error) throw b38Error(error);
  return (data ?? []).map((e) => ({
    id: e.id,
    workspaceId: e.workspace_id,
    name: e.name,
    status: e.status,
    failedStep: e.failed_step ?? null,
    requestedAt: e.requested_at,
  }));
}

// Tags do workspace. Leitura direta; escrita só pelas RPCs create_tag, rename_tag e delete_tag.

export type Tag = Pick<Tables["tags"]["Row"], "id" | "name" | "created_at">;

// Motivos de 22023 das RPCs de tag (create_tag, rename_tag, delete_tag, migration b1_11b; B31: a tag de campanha de
// e-mail agendada, enviando ou pausada).
const TAG_22023 = [
  "O nome da tag precisa ter de 1 a 50 caracteres.",
  /^Esta tag é usada no fluxo ".*"\. Tire a tag do fluxo antes de apagar\.$/s,
  /^Esta tag está na campanha ".*", que está agendada ou em envio\. Espere o envio terminar ou cancele a campanha antes de apagar\.$/s,
];

function toTagError(error: PostgrestError, action: "salvar" | "apagar"): ApiError {
  const fallback =
    action === "apagar"
      ? "Não foi possível apagar. Tente de novo em instantes."
      : "Não foi possível salvar. Tente de novo em instantes.";
  return erroPadrao(error, fallback, TAG_22023);
}

export async function listTags(workspaceId: string): Promise<Tag[]> {
  const { data, error } = await supabase
    .from("tags")
    .select("id, name, created_at")
    .eq("workspace_id", workspaceId)
    .order("name");
  if (error) throw toApiError(error);
  return data;
}

export async function createTag(workspaceId: string, name: string): Promise<string> {
  const { data, error } = await supabase.rpc("create_tag", {
    p_workspace_id: workspaceId,
    p_name: name,
  });
  if (error) throw toTagError(error, "salvar");
  return data;
}

export async function renameTag(tagId: string, name: string): Promise<void> {
  const { error } = await supabase.rpc("rename_tag", { p_tag_id: tagId, p_name: name });
  if (error?.code === "P0002") throw new ApiError(error.code, ITEM_SUMIU);
  if (error) throw toTagError(error, "salvar");
}

export async function deleteTag(tagId: string): Promise<void> {
  const { error } = await supabase.rpc("delete_tag", { p_tag_id: tagId });
  if (error?.code === "P0002") throw new ApiError(error.code, ITEM_SUMIU);
  if (error) throw toTagError(error, "apagar");
}

// Fluxos do workspace. Leitura pela view flows_overview; escrita só por create_flow e set_flow_status.

export type FlowStatus = "draft" | "active" | "paused" | "archived";

export type FlowSummary = Pick<
  Views["flows_overview"]["Row"],
  "id" | "name" | "status" | "active_version_id" | "updated_at" | "runs_7d" | "completed_7d"
>;

// Motivos de 22023 das RPCs create_flow e set_flow_status (migration b2_3a).
const FLOW_22023 = [
  "O nome do fluxo precisa ter de 1 a 120 caracteres.",
  "Fluxo arquivado não pode mudar de status.",
  "Publique o fluxo antes de ativar.",
  "Status inválido.",
];
const FLOW_FALLBACK = "Não foi possível concluir. Tente de novo em instantes.";

function toFlowError(error: PostgrestError): ApiError {
  return erroPadrao(error, FLOW_FALLBACK, FLOW_22023);
}

export const FLOWS_PAGE_SIZE = 30;
/** "todos" = todos menos os arquivados (eles têm filtro próprio). */
export type FlowListFilters = { status: "todos" | FlowStatus; search: string; page: number };
export type FlowPage = { items: FlowSummary[]; hasMore: boolean };

// 30 por página (02-TRD), do mais recente para o mais antigo; page começa em 0. Pede uma linha a mais só para
// saber se existe a próxima página.
export async function listFlows(workspaceId: string, f: FlowListFilters): Promise<FlowPage> {
  const from = f.page * FLOWS_PAGE_SIZE;
  let q = supabase
    .from("flows_overview")
    .select("id, name, status, active_version_id, updated_at, runs_7d, completed_7d")
    .eq("workspace_id", workspaceId);
  q = f.status === "todos" ? q.neq("status", "archived") : q.eq("status", f.status);
  const termo = f.search.trim();
  // % _ e \ do texto digitado valem como letra, não como curinga do ilike.
  if (termo) q = q.ilike("name", `%${termo.replace(/[\\%_]/g, "\\$&")}%`);
  const { data, error } = await q
    .order("updated_at", { ascending: false })
    .order("id", { ascending: false })
    .range(from, from + FLOWS_PAGE_SIZE);
  if (error) throw toFlowError(error);
  return { items: data.slice(0, FLOWS_PAGE_SIZE), hasMore: data.length > FLOWS_PAGE_SIZE };
}

export async function createFlow(workspaceId: string, name: string): Promise<string> {
  const { data, error } = await supabase.rpc("create_flow", {
    p_workspace_id: workspaceId,
    p_name: name,
  });
  if (error) throw toFlowError(error);
  return data;
}

// P0002 = fluxo apagado (B10d): "Não encontrado."; 42501 = sem papel: "Você não tem permissão para isso.".
export async function setFlowStatus(flowId: string, status: FlowStatus): Promise<void> {
  const { error } = await supabase.rpc("set_flow_status", { p_flow_id: flowId, p_status: status });
  if (error) throw toFlowError(error);
}

// 409 do save e do publicar (o banco recusa com PT409 e a Edge responde 409): texto fixo pelo código, nunca o da Edge.
const FLOW_CONFLICT = "Fluxo alterado em outra aba.";

const conflito = (status: number | undefined, body: { code?: unknown } | null) =>
  status === 409 || body?.code === "PT409";

// Builder: rascunho do fluxo lido em flows e salvo só pela Edge mw-flow-save.
// Formato do grafo em docs/flow-graph-contract.md (se divergir, vale o validador do backend).

export type FlowNodeType =
  | "trigger"
  | "send_message"
  | "wait_reply"
  | "delay"
  | "condition"
  | "action"
  | "public_reply"
  | "handoff";
export type FlowGraphNode = {
  id: string;
  type: FlowNodeType;
  position?: { x: number; y: number };
  data: Record<string, unknown>;
};
export type FlowGraphEdge = {
  id: string;
  source: string;
  target: string;
  sourceHandle?: string | null;
};
export type FlowGraph = { schema_version: 1; nodes: FlowGraphNode[]; edges: FlowGraphEdge[] };
export type FlowValidationError = {
  code: string;
  message: string;
  node_id?: string;
  edge_id?: string;
  /** Só em trigger_data (B3.14b): o caso do erro; o front traduz por ele, nunca pela message. */
  reason?: string;
};

export type FlowDraft = Pick<
  Tables["flows"]["Row"],
  "id" | "name" | "status" | "active_version_id" | "draft_graph" | "draft_revision" | "updated_at"
>;
export type SavedDraft = {
  updated_at: string;
  draft_revision: number;
  validation_errors: FlowValidationError[];
  // fix-ig (Manywolf docs/recados-front.md:594-598): avisos do 200, mesmo formato dos do publicar; não barram.
  warnings: PublishWarning[];
};

// O erro do save leva o status HTTP da Edge como código ("403", "404"...).
const SAVE_MESSAGES: Record<number, string> = {
  400: "O fluxo tem dados inválidos e não foi salvo.",
  401: "Sua sessão expirou. Entre de novo para continuar.",
  403: "Você não tem permissão para editar este fluxo.",
  404: "Esse fluxo não existe mais.",
  413: "O fluxo ficou grande demais para salvar. Remova alguns blocos e tente de novo.",
};
const SAVE_FALLBACK = "Não foi possível salvar. Tente de novo em instantes.";
const DRAFT_READ_FALLBACK = "Não conseguimos abrir este fluxo. Tente de novo em instantes.";

// null = o fluxo não existe no workspace ativo (ou o id da URL nem é um uuid: 22P02).
export async function getFlowDraft(workspaceId: string, flowId: string): Promise<FlowDraft | null> {
  const { data, error } = await supabase
    .from("flows")
    .select("id, name, status, active_version_id, draft_graph, draft_revision, updated_at")
    .eq("workspace_id", workspaceId)
    .eq("id", flowId)
    .maybeSingle();
  if (error) {
    const code = error.code || null;
    if (code === "22P02") return null;
    if (code === "42501") throw new ApiError(code, SAVE_MESSAGES[403]!);
    throw new ApiError(code, DRAFT_READ_FALLBACK);
  }
  return data;
}

// A Edge pede POST { flow_id, graph, expected_revision } com o JWT do usuário (o supabase-js manda o Authorization da
// sessão). expected_revision (B3.11) é a draft_revision que a tela tem: se alguém salvou depois, a Edge responde 409
// e o erro sai com o código "409" e FLOW_CONFLICT. Salva mesmo com validation_errors (só o publish barra).
export async function saveFlowDraft(
  flowId: string,
  graph: FlowGraph,
  expectedRevision: number | null,
): Promise<SavedDraft> {
  const { data, error } = await supabase.functions.invoke<Partial<SavedDraft>>("mw-flow-save", {
    body: { flow_id: flowId, graph, expected_revision: expectedRevision },
  });
  if (error) {
    const context = (error as { context?: Response }).context;
    const status = context?.status;
    if (conflito(status, await edgeBody(context))) throw new ApiError("409", FLOW_CONFLICT);
    throw new ApiError(
      status ? String(status) : null,
      (status && SAVE_MESSAGES[status]) || SAVE_FALLBACK,
    );
  }
  if (typeof data?.updated_at !== "string" || typeof data.draft_revision !== "number") {
    throw new ApiError(null, SAVE_FALLBACK);
  }
  return {
    updated_at: data.updated_at,
    draft_revision: data.draft_revision,
    validation_errors: Array.isArray(data.validation_errors) ? data.validation_errors : [],
    warnings: Array.isArray(data.warnings) ? (data.warnings as PublishWarning[]) : [],
  };
}

// Corpo JSON da resposta de erro da Edge (só para ler o code); null sem corpo.
async function edgeBody(context: Response | undefined): Promise<{ code?: unknown } | null> {
  return context ? ((await context.json().catch(() => null)) as { code?: unknown } | null) : null;
}

// Falhas: tarefas automáticas com status dead ou failed (list_failed_jobs, até 100) e reprocessamento (retry_job).

export type FailedJob = Database["manywolf"]["Functions"]["list_failed_jobs"]["Returns"][number];

const JOB_MESSAGES: Record<string, string> = {
  "42501": "Só administradores veem as falhas deste workspace.",
  "22023": "Essa tarefa não pode ser tentada de novo.",
};
const JOB_FALLBACK = "Não foi possível concluir. Tente de novo em instantes.";

export async function listFailedJobs(workspaceId: string): Promise<FailedJob[]> {
  const { data, error } = await supabase.rpc("list_failed_jobs", { p_workspace_id: workspaceId });
  if (error) {
    const code = error.code || null;
    // P0002 aqui é o workspace (não membro ou inexistente), não uma tarefa.
    if (code === "P0002") throw new ApiError(code, messageFor(code));
    throw new ApiError(code, (code && JOB_MESSAGES[code]) || JOB_FALLBACK);
  }
  return data;
}

// Contrato do backend (23/10): Json { job_id, requeued }; requeued false = a tarefa já tinha voltado para a fila. Lido
// de forma defensiva: sem os campos, conta como sucesso (null) e a tela só relê a lista.
export type RetryResult = { job_id: number | null; requeued: boolean | null };

// Erros pelo código: P0002 e 42501 com o texto padrão; 22023 com o texto do banco como veio (a lista não é fechada).
export async function retryJob(jobId: number): Promise<RetryResult> {
  const { data, error } = await supabase.rpc("retry_job", { p_job_id: jobId });
  if (error) {
    const code = error.code || null;
    if (code === "22023" && error.message) throw new ApiError(code, error.message);
    throw new ApiError(code, (code && ERROR_MESSAGES[code]) || JOB_FALLBACK);
  }
  const r = data as { job_id?: unknown; requeued?: unknown } | null;
  return {
    job_id: typeof r?.job_id === "number" ? r.job_id : null,
    requeued: typeof r?.requeued === "boolean" ? r.requeued : null,
  };
}

// Canais: contas do Instagram do workspace (grant por coluna: sempre listar as colunas) e início do OAuth,
// que só a Edge mw-ig-oauth-start faz (a chamada à Meta nunca sai do front).

export type IgAccount = Pick<
  Tables["ig_accounts"]["Row"],
  | "id"
  | "username"
  | "name"
  | "profile_picture_url"
  | "account_type"
  | "status"
  | "webhook_subscribed"
  | "token_expires_at"
  | "connected_at"
>;

const IG_MESSAGES: Record<string, string> = {
  "42501": "Só administradores podem conectar contas do Instagram.",
  P0002: "Esse workspace não está mais disponível para você.",
};
const IG_FALLBACK = "Não foi possível falar com o Instagram agora. Tente de novo em instantes.";

export async function listIgAccounts(workspaceId: string): Promise<IgAccount[]> {
  const { data, error } = await supabase
    .from("ig_accounts")
    .select(
      "id, username, name, profile_picture_url, account_type, status, webhook_subscribed, token_expires_at, connected_at",
    )
    .eq("workspace_id", workspaceId)
    .order("connected_at", { ascending: true });
  if (error) {
    const code = error.code || null;
    throw new ApiError(code, (code && IG_MESSAGES[code]) || IG_FALLBACK);
  }
  return data;
}

// Desconectar a conta do Instagram (B27, Manywolf docs/recados-front.md:676-701): só admin. Corta o acesso na hora e
// marca a exclusão dos dados da conta para purge_after (desconexão + 30 dias); reconectar antes cancela. A data só vem
// nesta resposta (disconnected_at não tem leitura pelo front); chamar de novo devolve a mesma, sem mudar nada.
// Erros: 22023 e 42501 com a frase do banco (42501 vazio: o padrão); P0002 com o texto padrão.
const IG_DESCONECTAR_FALLBACK = "Não foi possível desconectar agora. Tente de novo em instantes.";

export async function disconnectIgAccount(
  igAccountId: string,
): Promise<{ disconnectedAt: string | null; purgeAfter: string | null }> {
  const { data, error } = await supabase.rpc("disconnect_ig_account", {
    p_ig_account_id: igAccountId,
  });
  if (error) {
    const code = error.code || null;
    const msg = error.message?.trim();
    if ((code === "22023" || code === "42501") && msg) throw new ApiError(code, msg);
    throw new ApiError(code, (code && ERROR_MESSAGES[code]) || IG_DESCONECTAR_FALLBACK);
  }
  const o = data && typeof data === "object" && !Array.isArray(data) ? data : {};
  const texto = (v: unknown) => (typeof v === "string" ? v : null);
  return {
    disconnectedAt: texto((o as Record<string, unknown>)["disconnected_at"]),
    purgeAfter: texto((o as Record<string, unknown>)["purge_after"]),
  };
}

// A Edge pede POST { workspace_id } com o JWT do usuário (o supabase-js manda o Authorization da sessão).
// Ela responde 403 { error: "forbidden" } para quem não é admin do workspace.
export async function startIgOauth(workspaceId: string): Promise<string> {
  const { data, error } = await supabase.functions.invoke<{ url?: string }>("mw-ig-oauth-start", {
    body: { workspace_id: workspaceId },
  });
  if (error) {
    const { status, body } = await edgeFailure(error);
    // B42 (recados-front.md:1031): 403 { error: "workspace_archived" } é a empresa arquivada, não falta de permissão.
    if (status === 403 && body?.["error"] === "workspace_archived") {
      throw new ApiError("workspace_archived", EMPRESA_ARQUIVADA);
    }
    if (status === 403) throw new ApiError("42501", IG_MESSAGES["42501"]!);
    throw new ApiError(null, IG_FALLBACK);
  }
  if (!data?.url) throw new ApiError(null, IG_FALLBACK);
  return data.url;
}

// Posts da conta do Instagram (ig_list_media): 30 por página, do mais novo; next_cursor nulo = fim.
// Em foto, thumbnail_url vem nulo: a imagem é a media_url. O media_id é o id do Instagram (o do gatilho).

export type IgMedia = {
  id: string;
  media_id: string;
  media_type: string | null;
  media_url: string | null;
  thumbnail_url: string | null;
  caption: string | null;
  permalink: string | null;
  posted_at: string;
};
export type IgMediaPage = { items: IgMedia[]; next_cursor: string | null };

const MEDIA_FALLBACK = "Não foi possível carregar os posts. Tente de novo em instantes.";

export async function listIgMedia(accountId: string, cursor?: string | null): Promise<IgMediaPage> {
  const { data, error } = await supabase.rpc("ig_list_media", {
    p_ig_account_id: accountId,
    ...(cursor ? { p_cursor: cursor } : {}),
  });
  // P0002 (conta não encontrada): "Não encontrado." no estado de erro da grade, no lugar da lista vazia.
  if (error?.code === "P0002") throw new ApiError(error.code, messageFor(error.code));
  if (error) throw new ApiError(error.code || null, MEDIA_FALLBACK);
  const page = data as { items?: unknown; next_cursor?: unknown } | null;
  return {
    items: Array.isArray(page?.items) ? (page.items as IgMedia[]) : [],
    next_cursor: typeof page?.next_cursor === "string" ? page.next_cursor : null,
  };
}

// Moderação manual de comentários (Edge mw-ig-comments, Manywolf docs/recados-front.md, recado 20): listar os
// comentários de um post, comentar, responder, ocultar ou mostrar e apagar. Editar o texto NÃO existe na API da Meta.
// Só admin e editor. Os erros da Edge já vêm numa frase pronta em inglês (a tela da moderação é em inglês, para o
// screencast da Meta): vão para a tela como vêm.
export type IgComment = {
  id: string;
  text: string;
  username: string | null;
  timestamp: string | null;
  hidden: boolean;
  like_count: number;
  replies: IgComment[];
};
const IG_COMMENTS_FALLBACK = "Could not reach Instagram. Try again in a moment.";

async function igCommentsCall<T>(body: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase.functions.invoke<T>("mw-ig-comments", { body });
  if (error) {
    const { status, body: failure } = await edgeFailure(error);
    const text =
      typeof failure?.["error"] === "string" && failure["error"].trim() ? failure["error"] : null;
    throw new ApiError(status ? String(status) : null, text ?? IG_COMMENTS_FALLBACK);
  }
  if (!data) throw new ApiError(null, IG_COMMENTS_FALLBACK);
  return data;
}

export async function listIgComments(accountId: string, mediaId: string): Promise<IgComment[]> {
  const r = await igCommentsCall<{ comments?: IgComment[] }>({
    action: "list",
    ig_account_id: accountId,
    media_id: mediaId,
  });
  return Array.isArray(r.comments) ? r.comments : [];
}
export const createIgComment = (accountId: string, mediaId: string, text: string) =>
  igCommentsCall<{ id: string }>({
    action: "create",
    ig_account_id: accountId,
    media_id: mediaId,
    text,
  });
export const replyIgComment = (accountId: string, commentId: string, text: string) =>
  igCommentsCall<{ id: string }>({
    action: "reply",
    ig_account_id: accountId,
    comment_id: commentId,
    text,
  });
export const hideIgComment = (accountId: string, commentId: string, hidden: boolean) =>
  igCommentsCall<{ success: boolean }>({
    action: "hide",
    ig_account_id: accountId,
    comment_id: commentId,
    hidden,
  });
export const deleteIgComment = (accountId: string, commentId: string) =>
  igCommentsCall<{ success: boolean }>({
    action: "delete",
    ig_account_id: accountId,
    comment_id: commentId,
  });

// Campos personalizados do workspace (ação set_field do fluxo usa a key). Leitura direta, por membro.

export type CustomField = Pick<
  Tables["custom_fields"]["Row"],
  "id" | "key" | "label" | "field_type"
>;

export async function listCustomFields(workspaceId: string): Promise<CustomField[]> {
  const { data, error } = await supabase
    .from("custom_fields")
    .select("id, key, label, field_type")
    .eq("workspace_id", workspaceId)
    .order("label");
  if (error) {
    throw new ApiError(
      error.code || null,
      "Não foi possível carregar os campos. Tente de novo em instantes.",
    );
  }
  return data;
}

// Publicar (F2.6): a Edge mw-flow-publish pede POST { flow_id } com o JWT do usuário; ela mesma lê o
// rascunho e a revisão, valida e publica (409 = o rascunho mudou no meio). 422 traz validation_errors.

// Aviso do publicar (200): publicado, mas com algo a saber (armed_from_past: horário de início já passou).
export type PublishWarning = { code: string; message: string; node_id?: string };
export type PublishResult =
  | { ok: true; version: number; version_id: string; warnings: PublishWarning[] }
  | { ok: false; issues: FlowValidationError[] };

const PUBLISH_MESSAGES: Record<number, string> = {
  400: "Este fluxo não pode ser publicado agora. Confira se ele não está arquivado.",
  401: "Sua sessão expirou. Entre de novo para continuar.",
  403: "Você não tem permissão para publicar este fluxo.",
  404: "Esse fluxo não existe mais.",
  413: "O fluxo ficou grande demais para publicar. Remova alguns blocos e tente de novo.",
};
const PUBLISH_FALLBACK = "Não foi possível publicar. Tente de novo em instantes.";

export async function publishFlow(flowId: string): Promise<PublishResult> {
  const { data, error } = await supabase.functions.invoke<{
    version?: number;
    version_id?: string;
    warnings?: unknown;
  }>("mw-flow-publish", { body: { flow_id: flowId } });
  if (error) {
    const context = (error as { context?: Response }).context;
    const status = context?.status;
    if (status === 422 && context) {
      const body = (await context.json().catch(() => null)) as {
        validation_errors?: unknown;
      } | null;
      const issues = Array.isArray(body?.validation_errors)
        ? (body.validation_errors as FlowValidationError[])
        : [];
      return { ok: false, issues };
    }
    // 409 ou PT409: o rascunho mudou no meio.
    if (conflito(status, await edgeBody(context))) throw new ApiError("409", FLOW_CONFLICT);
    throw new ApiError(
      status ? String(status) : null,
      (status && PUBLISH_MESSAGES[status]) || PUBLISH_FALLBACK,
    );
  }
  if (typeof data?.version !== "number" || typeof data.version_id !== "string") {
    throw new ApiError(null, PUBLISH_FALLBACK);
  }
  const warnings = Array.isArray(data.warnings) ? (data.warnings as PublishWarning[]) : [];
  return { ok: true, version: data.version, version_id: data.version_id, warnings };
}

// Gerar com IA (F7, B6): request_ai_flow_draft cria o pedido e a Edge mw-flow-ai é chamada logo depois só para
// adiantar (o cron também pega). A tela lê o draft até done (flow_id = o rascunho criado) ou failed (error_message).
// Sem Realtime em ai_flow_drafts.
export type AiFlowDraft = Pick<
  Tables["ai_flow_drafts"]["Row"],
  "id" | "status" | "error_message" | "flow_id" | "finished_at"
>;
export type AiFlowSource = { tipo: "post"; mediaId: string } | { tipo: "roteiro"; texto: string };
export const AI_FALHOU = "Não foi possível gerar. Tente de novo ou monte manualmente.";
const AI_DRAFT_COLUMNS = "id, status, error_message, flow_id, finished_at";

// B42 (Manywolf docs/recados-front.md:1002-1009): os códigos novos vêm no hint do erro da RPC, com o texto em português
// no message; com um deles, o texto aparece como veio (o código do ApiError é o hint).
const HINTS_B42 = ["workspace_archived", "nome_reservado", "limite_trocas"];
export const EMPRESA_ARQUIVADA = "Esta empresa está arquivada.";
function erroComHint(error: PostgrestError): ApiError | null {
  const hint = error.hint?.trim() ?? "";
  const texto = error.message?.trim() ?? "";
  return HINTS_B42.includes(hint) && texto ? new ApiError(hint, texto) : null;
}

// P0002 e 42501 com o texto padrão; 22023 com o texto do banco. B42: empresa arquivada (hint) com o texto do banco.
function aiError(error: PostgrestError): ApiError {
  const comHint = erroComHint(error);
  if (comHint) return comHint;
  const code = error.code || null;
  if (code === "22023" && error.message) return new ApiError(code, error.message);
  return new ApiError(code, (code && ERROR_MESSAGES[code]) || AI_FALHOU);
}

// Post: p_media_id (o media_id do Instagram, do ig_list_media) e p_source_text null; roteiro: o contrário.
export async function requestAiFlowDraft(
  workspaceId: string,
  origem: AiFlowSource,
): Promise<string> {
  const { data, error } = await supabase.rpc("request_ai_flow_draft", {
    p_workspace_id: workspaceId,
    p_source_type: origem.tipo,
    // O types.ts tipa os dois como string; o banco exige null no campo da outra origem.
    p_media_id: (origem.tipo === "post" ? origem.mediaId : null) as string,
    p_source_text: (origem.tipo === "roteiro" ? origem.texto : null) as string,
  });
  if (error) throw aiError(error);
  return data;
}

// A resposta (200, 202 ou erro) não muda o caminho da tela, que segue lendo o draft.
export async function kickAiFlowDraft(draftId: string): Promise<void> {
  await supabase.functions.invoke("mw-flow-ai", { body: { draft_id: draftId } }).catch(() => null);
}

export async function getAiFlowDraft(
  workspaceId: string,
  draftId: string,
): Promise<AiFlowDraft | null> {
  const { data, error } = await supabase
    .from("ai_flow_drafts")
    .select(AI_DRAFT_COLUMNS)
    .eq("workspace_id", workspaceId)
    .eq("id", draftId)
    .maybeSingle();
  if (error) throw toApiError(error);
  return data;
}

/** Draft done do fluxo (o aviso do builder); null = o fluxo não veio da IA ou já foi aceito. */
export async function getDoneAiDraftOfFlow(
  workspaceId: string,
  flowId: string,
): Promise<AiFlowDraft | null> {
  const { data, error } = await supabase
    .from("ai_flow_drafts")
    .select(AI_DRAFT_COLUMNS)
    .eq("workspace_id", workspaceId)
    .eq("flow_id", flowId)
    .eq("status", "done")
    .limit(1)
    .maybeSingle();
  if (error) throw toApiError(error);
  return data;
}

/** Só a partir de done com flow_id; false = já estava aceito. */
export async function acceptAiFlowDraft(draftId: string): Promise<boolean> {
  const { data, error } = await supabase.rpc("set_ai_flow_draft_status", {
    p_draft_id: draftId,
    p_status: "accepted",
  });
  if (error) throw aiError(error);
  return data;
}

// Gerar com IA na campanha de grupo (B18 + B18b, Manywolf docs/recados-front.md:173-234): request_ai_wa_campaign cria o
// rascunho (a IA monta a campanha em draft) e a mesma Edge mw-flow-ai (kickAiFlowDraft) adianta. A tela lê o draft até
// done (wa_campaign_id = a campanha criada) ou failed (error_message, texto pronto). A IA nunca agenda nem envia.
export type TomCampanhaIa = "direto" | "animado" | "formal";
export type PedidoCampanhaIa = {
  waAccountId: string;
  groupIds: string[];
  briefing: string;
  pageUrl: string | null;
  steps: number;
  startDate: string;
  days: number;
  tone: TomCampanhaIa;
};
export type AiCampaignDraft = Pick<
  Tables["ai_flow_drafts"]["Row"],
  "id" | "status" | "error_message" | "page_status" | "wa_campaign_id"
>;
const AI_CAMPAIGN_COLUMNS = "id, status, error_message, page_status, wa_campaign_id";

export async function requestAiWaCampaign(
  workspaceId: string,
  p: PedidoCampanhaIa,
): Promise<string> {
  const { data, error } = await supabase.rpc("request_ai_wa_campaign", {
    p_workspace_id: workspaceId,
    p_wa_account_id: p.waAccountId,
    p_group_ids: p.groupIds,
    p_briefing: p.briefing,
    // O types.ts tipa como string; sem link, o banco espera null.
    p_page_url: p.pageUrl as string,
    p_steps: p.steps,
    p_start_date: p.startDate,
    p_days: p.days,
    p_tone: p.tone,
  });
  if (error) throw aiError(error);
  return data;
}

export async function getAiCampaignDraft(
  workspaceId: string,
  draftId: string,
): Promise<AiCampaignDraft | null> {
  const { data, error } = await supabase
    .from("ai_flow_drafts")
    .select(AI_CAMPAIGN_COLUMNS)
    .eq("workspace_id", workspaceId)
    .eq("id", draftId)
    .maybeSingle();
  if (error) throw toApiError(error);
  return data;
}

/** Draft done da campanha (a faixa do editor); null = a campanha não veio da IA ou o rascunho já foi aceito. */
export async function getDoneAiDraftOfCampaign(
  workspaceId: string,
  campaignId: string,
): Promise<AiCampaignDraft | null> {
  const { data, error } = await supabase
    .from("ai_flow_drafts")
    .select(AI_CAMPAIGN_COLUMNS)
    .eq("workspace_id", workspaceId)
    .eq("wa_campaign_id", campaignId)
    .eq("status", "done")
    .limit(1)
    .maybeSingle();
  if (error) throw toApiError(error);
  return data;
}

/** "Descartar" (Manywolf docs/recados-front.md:227): a mesma RPC do aceite (acceptAiFlowDraft) com discarded; o banco
 *  arquiva a campanha se ela ainda estiver em rascunho (agendada fica como está). */
export async function discardAiDraft(draftId: string): Promise<boolean> {
  const { data, error } = await supabase.rpc("set_ai_flow_draft_status", {
    p_draft_id: draftId,
    p_status: "discarded",
  });
  if (error) throw aiError(error);
  return data;
}

// "Lançamento com IA" (B18c-2, Manywolf docs/recados-front.md:563-610): request_ai_wa_launch cria o rascunho e a mesma
// mw-flow-ai (kickAiFlowDraft) faz a 1ª etapa; o resto anda pelo cron. A tela lê o draft (ai_plan mostra a etapa) até
// done (wa_campaign_id = a campanha "Lançamento: <produto>", em rascunho) ou failed (error_message, texto pronto).
// Datas e horas são LOCAIS do workspace, sem fuso. Opcional vazio não vai (o banco usa o padrão). A IA nunca agenda.
export type PedidoLancamentoIa = {
  waAccountId: string;
  groupIds: string[];
  briefing: string;
  groupCreatedOn: string;
  liveAt: string;
  liveUrl: string;
  tone: TomCampanhaIa;
  transcript: string | null;
  pdfAssetId: string | null;
  media: { asset_id: string; description: string }[];
  offerUrl: string | null;
  offerEndsAt: string | null;
  /** B19c: os grupos novos do grupo automático escolhido (null = nenhum). */
  rotationId: string | null;
};
export type AiLaunchDraft = Pick<
  Tables["ai_flow_drafts"]["Row"],
  "id" | "status" | "error_message" | "ai_plan" | "wa_campaign_id"
>;

export async function requestAiWaLaunch(
  workspaceId: string,
  p: PedidoLancamentoIa,
): Promise<string> {
  const { data, error } = await supabase.rpc("request_ai_wa_launch", {
    p_workspace_id: workspaceId,
    p_wa_account_id: p.waAccountId,
    p_group_ids: p.groupIds,
    p_briefing: p.briefing,
    p_group_created_on: p.groupCreatedOn,
    p_live_at: p.liveAt,
    p_live_url: p.liveUrl,
    p_tone: p.tone,
    // B19c: o grupo automático escolhido ou null (nenhum). O types.ts tipa como string; o banco aceita null (o mesmo
    // cast do p_channel do contacts_list).
    p_rotation_id: (p.rotationId ?? null) as unknown as string,
    ...(p.transcript ? { p_transcript: p.transcript } : {}),
    ...(p.pdfAssetId ? { p_pdf_asset_id: p.pdfAssetId } : {}),
    ...(p.media.length > 0 ? { p_media: p.media } : {}),
    ...(p.offerUrl ? { p_offer_url: p.offerUrl } : {}),
    ...(p.offerEndsAt ? { p_offer_ends_at: p.offerEndsAt } : {}),
  });
  if (error) throw aiError(error);
  return data;
}

export async function getAiLaunchDraft(
  workspaceId: string,
  draftId: string,
): Promise<AiLaunchDraft | null> {
  const { data, error } = await supabase
    .from("ai_flow_drafts")
    .select("id, status, error_message, ai_plan, wa_campaign_id")
    .eq("workspace_id", workspaceId)
    .eq("id", draftId)
    .maybeSingle();
  if (error) throw toApiError(error);
  return data;
}

// Gatilho "No próximo post" (B3.14): estado do gatilho da versão em vigor e o post vinculado. Leitura por
// tabela com RLS de membro; armed_at null = não é "next"; bound_media_id null com armed_at = esperando.
export type FlowTriggerState = Pick<
  Tables["flow_triggers"]["Row"],
  | "id"
  | "post_mode"
  | "armed_from"
  | "armed_at"
  | "bound_media_id"
  | "ig_account_id"
  | "keywords"
  | "match_mode"
>;
export type BoundMedia = Pick<
  Tables["ig_media"]["Row"],
  "media_id" | "media_type" | "media_url" | "thumbnail_url" | "caption" | "permalink" | "posted_at"
>;
const GATILHO_FALLBACK = "Não foi possível ver o estado do gatilho. Tente de novo em instantes.";

export async function getFlowTriggerState(
  workspaceId: string,
  flowId: string,
  versionId: string,
): Promise<FlowTriggerState | null> {
  const { data, error } = await supabase
    .from("flow_triggers")
    .select(
      "id, post_mode, armed_from, armed_at, bound_media_id, ig_account_id, keywords, match_mode",
    )
    .eq("workspace_id", workspaceId)
    .eq("flow_id", flowId)
    .eq("flow_version_id", versionId)
    .maybeSingle();
  if (error) throw new ApiError(error.code || null, GATILHO_FALLBACK);
  return data;
}

export async function getBoundMedia(
  workspaceId: string,
  mediaId: string,
): Promise<BoundMedia | null> {
  const { data, error } = await supabase
    .from("ig_media")
    .select("media_id, media_type, media_url, thumbnail_url, caption, permalink, posted_at")
    .eq("workspace_id", workspaceId)
    .eq("media_id", mediaId)
    .maybeSingle();
  if (error) throw new ApiError(error.code || null, GATILHO_FALLBACK);
  return data;
}

// Caixa de entrada (B3.7). Leitura por RPC (inbox_counters, conversations_list) e por tabela com
// colunas listadas; escrita só por RPC. As RPCs já respondem em pt-BR: a mensagem delas vai para a tela.

export type InboxTab = "awaiting_lead" | "lead_replied" | "in_service" | "resolved";
export const INBOX_TABS: InboxTab[] = ["awaiting_lead", "lead_replied", "in_service", "resolved"];
export type InboxCount = { total: number; unread: number };
export type InboxCounters = {
  tabs: Record<InboxTab, InboxCount>;
  folders: { flow_id: string; flow_name: string; total: number; unread: number }[];
  post_folders: { media_id: string; total: number; unread: number }[];
};
export type ConversationOrigin = {
  flow_id: string | null;
  flow_name: string | null;
  media_id: string | null;
  permalink: string | null;
  thumbnail_url: string | null;
} | null;
export type ConversationItem = {
  id: string;
  contact_id: string;
  contact_name: string | null;
  username: string | null;
  avatar_url: string | null;
  channel: string;
  ig_account_id: string | null;
  last_message_preview: string | null;
  last_message_at: string | null;
  last_direction: "inbound" | "outbound";
  unread_count: number;
  assigned_to: string | null;
  automation_paused: boolean;
  window_open: boolean;
  /** B3.16: os campos da coluna vêm no item; o card vai para a coluna do tab. */
  status: string;
  lead_engaged_at: string | null;
  tab: InboxTab;
  tags: { id: string; name: string }[];
  origin: ConversationOrigin;
};
export type ConversationPage = { items: ConversationItem[]; next_cursor: string | null };
export type ConversationFilters = {
  accountId?: string | null;
  tab?: InboxTab | null;
  flowId?: string | null;
  mediaId?: string | null;
  tagIds?: string[];
  search?: string;
  cursor?: string | null;
};

const INBOX_FALLBACK = "Não foi possível carregar a caixa de entrada. Tente de novo em instantes.";
const SEND_FALLBACK = "Não foi possível enviar. Tente de novo em instantes.";
const ACTION_FALLBACK = "Não foi possível concluir. Tente de novo em instantes.";

// Erro de RPC da caixa: só as frases conhecidas das RPCs da caixa (send_manual_message, set_automation_paused,
// set_conversation_resolved, mark_conversation_read, add/remove_contact_tag, conversations_list e inbox_counters, nas
// migrations do backend) aparecem como vieram; qualquer outra vira o texto padrão do código (P0002, 42501, 23505) ou,
// em 22023 e nos demais, a frase genérica da ação.
const INBOX_TEXTS = new Set([
  "Conversa não encontrada.",
  "Contato não encontrado.",
  "Tag não encontrada.",
  "Workspace não encontrado.",
  "Conta do Instagram não conectada.",
  "Conta do Instagram não encontrada.",
  "Seu papel neste workspace não permite enviar mensagens.",
  "Seu papel neste workspace não permite marcar a conversa como lida.",
  "Seu papel neste workspace não permite marcar contatos.",
  "Seu papel neste workspace não permite pausar ou retomar a automação.",
  "Seu papel neste workspace não permite resolver ou reabrir a conversa.",
  "A conta do Instagram precisa ser reconectada antes de enviar.",
  "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.",
  "A mensagem pode ter até 1000 caracteres.",
  "Escreva a mensagem antes de enviar.",
  "Esta conversa não é do Instagram.",
  "Informe se a automação fica pausada ou não.",
  "Informe se a conversa fica resolvida ou não.",
  "Aba inválida.",
  "Escolha até 50 tags.",
]);
function inboxError(error: PostgrestError, fallback: string): ApiError {
  if (INBOX_TEXTS.has(error.message)) return new ApiError(error.code || null, error.message);
  return erroPadrao(error, fallback);
}

// Leitura de tabela da conversa (conversations, contacts, messages, tags e campos do contato):
// o erro do banco é técnico ("permission denied for table ..."), então a tela recebe o texto padrão do código.
const CONVERSA_FALLBACK = "Não foi possível carregar a conversa. Tente de novo em instantes.";
function leituraConversaError(error: PostgrestError): ApiError {
  return erroPadrao(error, CONVERSA_FALLBACK);
}

const emptyCounters = (): InboxCounters => ({
  tabs: {
    awaiting_lead: { total: 0, unread: 0 },
    lead_replied: { total: 0, unread: 0 },
    in_service: { total: 0, unread: 0 },
    resolved: { total: 0, unread: 0 },
  },
  folders: [],
  post_folders: [],
});

export async function getInboxCounters(
  workspaceId: string,
  accountId?: string | null,
): Promise<InboxCounters> {
  const { data, error } = await supabase.rpc("inbox_counters", {
    p_workspace_id: workspaceId,
    ...(accountId ? { p_account_id: accountId } : {}),
  });
  if (error) throw inboxError(error, INBOX_FALLBACK);
  const raw = (data ?? {}) as Partial<InboxCounters>;
  const base = emptyCounters();
  return {
    tabs: { ...base.tabs, ...(raw.tabs ?? {}) },
    folders: Array.isArray(raw.folders) ? raw.folders : [],
    post_folders: Array.isArray(raw.post_folders) ? raw.post_folders : [],
  };
}

export async function listConversations(
  workspaceId: string,
  f: ConversationFilters = {},
): Promise<ConversationPage> {
  const { data, error } = await supabase.rpc("conversations_list", {
    p_workspace_id: workspaceId,
    ...(f.accountId ? { p_account_id: f.accountId } : {}),
    ...(f.tab ? { p_tab: f.tab } : {}),
    ...(f.flowId ? { p_flow_id: f.flowId } : {}),
    ...(f.mediaId ? { p_media_id: f.mediaId } : {}),
    ...(f.tagIds?.length ? { p_tag_ids: f.tagIds } : {}),
    ...(f.search?.trim() ? { p_search: f.search.trim() } : {}),
    ...(f.cursor ? { p_cursor: f.cursor } : {}),
  });
  if (error) throw inboxError(error, INBOX_FALLBACK);
  const page = data as { items?: unknown; next_cursor?: unknown } | null;
  return {
    items: Array.isArray(page?.items) ? (page.items as ConversationItem[]) : [],
    next_cursor: typeof page?.next_cursor === "string" ? page.next_cursor : null,
  };
}

export type Conversation = Pick<
  Tables["conversations"]["Row"],
  | "id"
  | "contact_id"
  | "ig_account_id"
  | "channel"
  | "status"
  | "automation_paused"
  | "assigned_to"
  | "unread_count"
  | "last_inbound_at"
  | "last_message_at"
>;
export type Contact = Pick<
  Tables["contacts"]["Row"],
  "id" | "name" | "first_name" | "username" | "avatar_url" | "unreachable_at"
>;

/** null = a conversa não existe, não é do workspace ativo ou a RLS não deixa ver. */
export async function getConversation(
  workspaceId: string,
  conversationId: string,
): Promise<Conversation | null> {
  const { data, error } = await supabase
    .from("conversations")
    .select(
      "id, contact_id, ig_account_id, channel, status, automation_paused, assigned_to, unread_count, last_inbound_at, last_message_at",
    )
    .eq("id", conversationId)
    .eq("workspace_id", workspaceId)
    .maybeSingle();
  if (error) {
    if (error.code === "22P02") return null;
    throw leituraConversaError(error);
  }
  return data;
}

export async function getContact(workspaceId: string, contactId: string): Promise<Contact | null> {
  const { data, error } = await supabase
    .from("contacts")
    .select("id, name, first_name, username, avatar_url, unreachable_at")
    .eq("id", contactId)
    .eq("workspace_id", workspaceId)
    .maybeSingle();
  if (error) throw leituraConversaError(error);
  return data;
}

export type Message = Pick<
  Tables["messages"]["Row"],
  | "id"
  | "direction"
  | "body"
  | "attachments"
  | "status"
  | "error_message"
  | "sent_at"
  | "created_at"
  | "sent_by"
  | "media_type"
  | "run_id"
> & {
  /** Run do fluxo que gerou a mensagem (B24): pending com run em waiting_input espera a pessoa responder. */
  run: Pick<Tables["flow_runs"]["Row"], "status" | "waiting_until"> | null;
};
// Só colunas do grant por coluna de messages para authenticated (b1_6, b3_2 e b24a, que liberou run_id): pedir outra
// dá 42501 e derruba a leitura inteira. Filtro (conversation_id) e ordem (created_at) também estão no grant. O run vem
// embutido pela FK messages_run_fkey (run_id, workspace_id → flow_runs), só com colunas do grant de flow_runs (b3_6c).
const MESSAGE_COLUMNS =
  "id, direction, body, attachments, status, error_message, sent_at, created_at, sent_by, media_type, run_id, run:flow_runs!messages_run_fkey(status, waiting_until)";

/** Últimas 50 mensagens da conversa, da mais antiga para a mais nova. `before` pagina para trás. */
export async function listMessages(
  workspaceId: string,
  conversationId: string,
  before?: string | null,
): Promise<Message[]> {
  let q = supabase
    .from("messages")
    .select(MESSAGE_COLUMNS)
    .eq("conversation_id", conversationId)
    .eq("workspace_id", workspaceId)
    .order("created_at", { ascending: false })
    .limit(50);
  if (before) q = q.lt("created_at", before);
  const { data, error } = await q;
  if (error) throw leituraConversaError(error);
  return [...data].reverse();
}

export type SentMessage = { message_id: string; status: string; existed: boolean };

/** client_message_id gerado no cliente: o mesmo id enviado de novo devolve existed: true, sem duplicar. */
export async function sendManualMessage(
  conversationId: string,
  body: string,
  clientMessageId: string,
): Promise<SentMessage> {
  const { data, error } = await supabase.rpc("send_manual_message", {
    p_conversation_id: conversationId,
    p_body: body,
    p_client_message_id: clientMessageId,
  });
  if (error) throw inboxError(error, SEND_FALLBACK);
  const r = data as Partial<SentMessage> | null;
  return {
    message_id: String(r?.message_id ?? ""),
    status: String(r?.status ?? ""),
    existed: r?.existed === true,
  };
}

export async function setAutomationPaused(
  conversationId: string,
  paused: boolean,
): Promise<boolean> {
  const { data, error } = await supabase.rpc("set_automation_paused", {
    p_conversation_id: conversationId,
    p_paused: paused,
  });
  if (error) throw inboxError(error, ACTION_FALLBACK);
  return data;
}

// Mover no kanban: resolver/reabrir (set_conversation_resolved) ou pausar/voltar à automação
// (set_automation_paused). true = mudou; false = já estava assim (ou, no resolver, o contato escreveu agora).
export type MoveAction = { rpc: "resolve" | "pause"; value: boolean };
// 22023 com frase fora do contrato: a genérica de cada ação.
function moverError(error: PostgrestError, generico22023: string): ApiError {
  if (error.code === "22023" && !INBOX_TEXTS.has(error.message)) {
    return new ApiError(error.code, generico22023);
  }
  return inboxError(error, ACTION_FALLBACK);
}
export async function moveConversation(
  conversationId: string,
  action: MoveAction,
): Promise<boolean> {
  const { data, error } =
    action.rpc === "resolve"
      ? await supabase.rpc("set_conversation_resolved", {
          p_conversation_id: conversationId,
          p_resolved: action.value,
        })
      : await supabase.rpc("set_automation_paused", {
          p_conversation_id: conversationId,
          p_paused: action.value,
        });
  if (error) throw moverError(error, "Não foi possível mover a conversa.");
  return data;
}

// Resolver (resolved true) ou reabrir (false). true = mudou; false = já estava assim, ou o contato mandou
// mensagem no mesmo instante e a conversa continua aberta. Resolvida no banco = status 'closed'.
export async function setConversationResolved(
  conversationId: string,
  resolved: boolean,
): Promise<boolean> {
  const { data, error } = await supabase.rpc("set_conversation_resolved", {
    p_conversation_id: conversationId,
    p_resolved: resolved,
  });
  if (error) throw moverError(error, "Não foi possível mudar a situação da conversa.");
  return data;
}

export async function markConversationRead(conversationId: string): Promise<void> {
  const { error } = await supabase.rpc("mark_conversation_read", {
    p_conversation_id: conversationId,
  });
  if (error) throw inboxError(error, ACTION_FALLBACK);
}

export async function listContactTagIds(workspaceId: string, contactId: string): Promise<string[]> {
  const { data, error } = await supabase
    .from("contact_tags")
    .select("tag_id")
    .eq("contact_id", contactId)
    .eq("workspace_id", workspaceId);
  if (error) throw leituraConversaError(error);
  return data.map((r) => r.tag_id);
}

export async function addContactTag(contactId: string, tagId: string): Promise<void> {
  const { error } = await supabase.rpc("add_contact_tag", {
    p_contact_id: contactId,
    p_tag_id: tagId,
  });
  if (error) throw inboxError(error, ACTION_FALLBACK);
}

export async function removeContactTag(contactId: string, tagId: string): Promise<void> {
  const { error } = await supabase.rpc("remove_contact_tag", {
    p_contact_id: contactId,
    p_tag_id: tagId,
  });
  if (error) throw inboxError(error, ACTION_FALLBACK);
}

export type ContactFieldValue = Pick<Tables["contact_field_values"]["Row"], "field_id" | "value">;

export async function listContactFieldValues(
  workspaceId: string,
  contactId: string,
): Promise<ContactFieldValue[]> {
  const { data, error } = await supabase
    .from("contact_field_values")
    .select("field_id, value")
    .eq("contact_id", contactId)
    .eq("workspace_id", workspaceId);
  if (error) throw leituraConversaError(error);
  return data;
}

// Realtime da caixa: setAuth com o token do usuário antes de assinar; filtro pelo workspace.
// Conversas: qualquer mudança (nova conversa entra como INSERT; as outras como UPDATE). Mensagens: INSERT e, desde a
// B24 (#334), UPDATE (pending que vira sent ou failed), com o mesmo filtro do workspace.
export async function subscribeInbox(
  workspaceId: string,
  handlers: {
    onConversation: (row: Partial<Tables["conversations"]["Row"]>) => void;
    onMessage: (row: Partial<Tables["messages"]["Row"]>) => void;
    /** UPDATE de uma mensagem: a linha nova, sem o run embutido. */
    onMessageUpdate: (row: Partial<Tables["messages"]["Row"]>) => void;
    /** Todo SUBSCRIBED, o primeiro e cada volta depois de uma queda: quem assina relê o que pode ter perdido
     *  (inclusive o que mudou entre a primeira leitura e a assinatura). */
    onReconectar?: () => void;
  },
): Promise<() => void> {
  const { data } = await supabase.auth.getSession();
  const token = data.session?.access_token;
  if (!token) return () => {};
  await supabase.realtime.setAuth(token);
  const filter = `workspace_id=eq.${workspaceId}`;
  const channel = supabase
    .channel(`caixa-${workspaceId}-${crypto.randomUUID()}`)
    .on(
      "postgres_changes",
      { event: "*", schema: "manywolf", table: "conversations", filter },
      (p) => handlers.onConversation((p.new ?? {}) as Partial<Tables["conversations"]["Row"]>),
    )
    .on(
      "postgres_changes",
      { event: "INSERT", schema: "manywolf", table: "messages", filter },
      (p) => handlers.onMessage((p.new ?? {}) as Partial<Tables["messages"]["Row"]>),
    )
    .on(
      "postgres_changes",
      { event: "UPDATE", schema: "manywolf", table: "messages", filter },
      (p) => handlers.onMessageUpdate((p.new ?? {}) as Partial<Tables["messages"]["Row"]>),
    )
    .subscribe((status) => {
      if (status === "SUBSCRIBED") handlers.onReconectar?.();
    });
  return () => {
    void supabase.removeChannel(channel);
  };
}

// Contatos (B5.1h): lista pela RPC contacts_list, mais novos primeiro, 30 por página (contacts_list_30);
// next_cursor vazio ou null = fim.
// Todo membro lê. A tabela contacts não é lida direto para esta tela.

// phone_link_review (L.19): e-mail que entrou pela importação ligado ao contato pelo telefone, a revisar.
export type ContactEmailStatus =
  "no_email" | "suppressed" | "phone_link_review" | "consented" | "no_consent";
export type ContactListItem = {
  id: string;
  name: string | null;
  first_name: string | null;
  username: string | null;
  avatar_url: string | null;
  email: string | null;
  phone: string | null;
  instagram_username: string | null;
  channels: ("instagram" | "whatsapp" | "email")[];
  tags: { id: string; name: string }[];
  email_status: ContactEmailStatus;
  email_suppression_reason: "unsubscribed" | "bounced" | "complaint" | null;
  origin: "instagram" | "whatsapp" | "import" | "unknown";
  created_at: string;
};
export type ContactPage = { items: ContactListItem[]; next_cursor: string | null };
export type ContactChannel = "instagram" | "whatsapp" | "email";
export type ContactFilters = {
  search?: string;
  tagIds?: string[];
  cursor?: string | null;
  /** B12: null = todos os canais. */
  channel?: ContactChannel | null;
};

export const CONTACTS_SEARCH_MAX = 100;
// Frases do contrato (a message da RPC); a tela decide o que fazer por elas.
export const CONTACTS_TAG_GONE = "Tag não encontrada.";
export const CONTACTS_BAD_CURSOR = "Cursor inválido.";
const CONTACTS_P0002 = ["Workspace não encontrado.", CONTACTS_TAG_GONE];
const CONTACTS_22023 = [
  "A busca pode ter até 100 caracteres.",
  "Escolha até 50 tags.",
  "Filtro de e-mail inválido.",
  "Canal inválido.",
  CONTACTS_BAD_CURSOR,
];
const CONTACTS_FALLBACK = "Não deu para carregar os contatos agora. Tente de novo em instantes.";

function contactsError(error: PostgrestError): ApiError {
  const code = error.code || null;
  if (code === "P0002") {
    return new ApiError(
      code,
      CONTACTS_P0002.includes(error.message) ? error.message : CONTACTS_P0002[0]!,
    );
  }
  if (code === "22023" && CONTACTS_22023.includes(error.message))
    return new ApiError(code, error.message);
  if (code === "42501") {
    return new ApiError(code, "Você não tem permissão para ver os contatos deste workspace.");
  }
  return new ApiError(code, CONTACTS_FALLBACK);
}

export async function contactsList(
  workspaceId: string,
  f: ContactFilters = {},
): Promise<ContactPage> {
  const { data, error } = await supabase.rpc("contacts_list", {
    p_workspace_id: workspaceId,
    // Sempre vai, e nunca "" (o banco responde 22023): null = todos. O gerador de tipos não marca argumento de
    // função como anulável, por isso o tipo diz string.
    p_channel: (f.channel ?? null) as unknown as string,
    ...(f.search?.trim() ? { p_search: f.search.trim() } : {}),
    ...(f.tagIds?.length ? { p_tag_ids: f.tagIds } : {}),
    ...(f.cursor ? { p_cursor: f.cursor } : {}),
  });
  if (error) throw contactsError(error);
  const page = data as { items?: unknown; next_cursor?: unknown } | null;
  return {
    items: Array.isArray(page?.items) ? (page.items as ContactListItem[]) : [],
    // Vazio ou ausente = acabou (#137).
    next_cursor:
      typeof page?.next_cursor === "string" && page.next_cursor ? page.next_cursor : null,
  };
}

// Revisão do e-mail ligado pelo telefone (L.19): só admin e editor; true tirou a marca, false já não havia marca.
// 22023 com o motivo do banco; P0002 e 42501 com o texto padrão; qualquer outro vira a frase genérica.
const REVIEW_FALLBACK = "Não deu para confirmar agora. Tente de novo em instantes.";

export async function contactEmailReviewConfirm(
  workspaceId: string,
  contactId: string,
): Promise<boolean> {
  const { data, error } = await supabase.rpc("contact_email_review_confirm", {
    p_workspace_id: workspaceId,
    p_contact_id: contactId,
  });
  if (error) {
    const code = error.code || null;
    if (code === "22023" && error.message) throw new ApiError(code, error.message);
    const padrao = code === "P0002" || code === "42501" ? ERROR_MESSAGES[code] : undefined;
    throw new ApiError(code, padrao ?? REVIEW_FALLBACK);
  }
  if (typeof data !== "boolean") throw new ApiError(null, REVIEW_FALLBACK);
  return data;
}

// Texto do consentimento da importação: a versão mais nova de consent_terms (leitura liberada a todo usuário).
// O sha256 vai no commit e o banco confere com o texto da versão.
export type ConsentTerms = Pick<Tables["consent_terms"]["Row"], "version" | "body">;

export async function currentConsentTerms(): Promise<ConsentTerms> {
  const { data, error } = await supabase
    .from("consent_terms")
    .select("version, body")
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();
  if (error || !data) throw new ApiError(error?.code || null, IMPORT_FALLBACK);
  return data;
}

// Importação de CSV (B5.1): Edge mw-contact-import, POST em /preview, /commit e /errors com ?workspace_id=.
// Só admin e editor (a Edge responde 403 para os outros). Só o /commit grava contatos.

export type ImportEncoding = "utf-8" | "windows-1252";
export const IMPORT_ENCODINGS: ImportEncoding[] = ["utf-8", "windows-1252"];
export type ImportMapping = {
  email: number;
  name: number | null;
  phone: number | null;
  tags: number[];
  fields: { column: number; key: string }[];
};
export type ImportIgnoredReason =
  "email_invalid" | "duplicate_in_file" | "too_many_columns" | "blocked" | "phone_conflict";
export type ImportWarning =
  "phone_invalid" | "field_invalid" | "name_invalid" | "tag_invalid" | "tags_limit";
export type ImportSampleRow = {
  line: number;
  ignored: ImportIgnoredReason | null;
  email: string;
  name?: string | null;
  phone?: string | null;
  tags?: string[];
  warnings?: ImportWarning[];
};
/** Sem mapping: só cabeçalhos e 5 linhas cruas. Com mapping: a prévia gravada, com import_id. */
export type ImportPreview =
  | { kind: "columns"; headers: string[]; total_rows: number; sample: string[][] }
  | {
      kind: "preview";
      import_id: string;
      headers: string[];
      total_rows: number;
      valid: number;
      invalid: Partial<Record<ImportIgnoredReason, number>>;
      warnings: Partial<Record<ImportWarning, number>>;
      sample: ImportSampleRow[];
      // B30: e-mails de domínio reservado (example.com, .test...): entram, mas o envio pula. Até 10 linhas, na ordem do
      // arquivo. Edge antiga, sem o campo: { total: 0, sample: [] }.
      reserved_emails: { total: number; sample: { line: number; email: string }[] };
    }
  | {
      kind: "ambiguous";
      samples: Partial<Record<ImportEncoding, { headers: string[]; sample: string[][] }>>;
    };
export type ImportReport = {
  status: string;
  total_rows: number;
  processed_rows: number;
  created: number;
  updated: number;
  new_tags: string[] | null;
  ignored: Partial<Record<ImportIgnoredReason, number>>;
  warnings: Partial<Record<ImportWarning, number>>;
};
export type ImportCommitInput = {
  import_id: string;
  consent_source: string;
  consent_confirmed: boolean;
  consent_terms_version: string;
  consent_terms_sha256: string;
};

export const IMPORT_TERMS_CHANGED =
  "O texto de consentimento mudou. Recarregue a página e confirme de novo.";
const IMPORT_FALLBACK = "Não deu para importar agora. Tente de novo em instantes.";
const IMPORT_MESSAGES: Record<number, string> = {
  401: "Sua sessão expirou. Entre de novo para continuar.",
  403: "Você não tem permissão para importar contatos neste workspace.",
  404: "Workspace não encontrado ou você não faz parte dele.",
  413: "O arquivo passa de 10 MB ou de 50 mil linhas. Divida em partes e tente de novo.",
};

type EdgeFailure = { status: number | null; body: Record<string, unknown> | null };

async function edgeFailure(error: unknown): Promise<EdgeFailure> {
  const context = (error as { context?: Response }).context;
  const status = typeof context?.status === "number" ? context.status : null;
  const body = context ? await context.json().catch(() => null) : null;
  return {
    status,
    body: body && typeof body === "object" ? (body as Record<string, unknown>) : null,
  };
}

// 400 traz em error uma frase pronta do backend; o resto vira a frase do status, nunca texto técnico.
function importError({ status, body }: EdgeFailure): ApiError {
  if (status === 400 && typeof body?.["error"] === "string" && body["error"].trim()) {
    return new ApiError("400", body["error"]);
  }
  return new ApiError(
    status ? String(status) : null,
    (status && IMPORT_MESSAGES[status]) || IMPORT_FALLBACK,
  );
}

const importPath = (action: string, workspaceId: string) =>
  `mw-contact-import/${action}?workspace_id=${encodeURIComponent(workspaceId)}`;

export async function contactImportPreview(
  workspaceId: string,
  file: File,
  mapping: ImportMapping | null,
  encoding: ImportEncoding | null,
): Promise<ImportPreview> {
  const form = new FormData();
  form.append("file", file);
  if (mapping) form.append("mapping", JSON.stringify(mapping));
  if (encoding) form.append("encoding", encoding);
  const { data, error } = await supabase.functions.invoke<Record<string, unknown>>(
    importPath("preview", workspaceId),
    { body: form },
  );
  if (error) {
    const failure = await edgeFailure(error);
    if (failure.status === 422 && failure.body?.["code"] === "ambiguous_encoding") {
      const samples = failure.body["samples"];
      return {
        kind: "ambiguous",
        samples:
          samples && typeof samples === "object"
            ? (samples as Extract<ImportPreview, { kind: "ambiguous" }>["samples"])
            : {},
      };
    }
    throw importError(failure);
  }
  if (!data || !Array.isArray(data["headers"])) throw new ApiError(null, IMPORT_FALLBACK);
  if (typeof data["import_id"] === "string") {
    const reservados = objeto(data["reserved_emails"]);
    return {
      kind: "preview",
      ...(data as Omit<Extract<ImportPreview, { kind: "preview" }>, "kind" | "reserved_emails">),
      reserved_emails: {
        total: typeof reservados?.["total"] === "number" ? reservados["total"] : 0,
        sample: objetos(reservados?.["sample"]).flatMap((l) => {
          const email = textoOuNulo(l["email"]);
          return typeof l["line"] === "number" && email ? [{ line: l["line"], email }] : [];
        }),
      },
    };
  }
  return {
    kind: "columns",
    ...(data as Omit<Extract<ImportPreview, { kind: "columns" }>, "kind">),
  };
}

/** Uma chamada do commit. Arquivo grande pode voltar com status diferente de "done": chamar de novo continua.
 *  Erro: ApiError com o status HTTP em code (null sem resposta, erro de rede) e o texto do backend como veio em
 *  message; quem chama decide o que repetir e o que mostrar. */
export async function contactImportCommit(
  workspaceId: string,
  input: ImportCommitInput,
): Promise<ImportReport> {
  const { data, error } = await supabase.functions.invoke<ImportReport>(
    importPath("commit", workspaceId),
    { body: input },
  );
  if (error) {
    const { status, body } = await edgeFailure(error);
    throw new ApiError(
      status ? String(status) : null,
      typeof body?.["error"] === "string" ? body["error"] : "",
    );
  }
  if (!data || typeof data.status !== "string") throw new ApiError("200", IMPORT_FALLBACK);
  return data;
}

/** CSV das linhas ignoradas ou com aviso, com o motivo de cada uma. */
export async function contactImportErrors(workspaceId: string, importId: string): Promise<Blob> {
  const { data, error } = await supabase.functions.invoke<string>(
    importPath("errors", workspaceId),
    {
      body: { import_id: importId },
    },
  );
  if (error) throw importError(await edgeFailure(error));
  return new Blob([typeof data === "string" ? data : ""], { type: "text/csv;charset=utf-8" });
}

// Configurações de e-mail. Domínio de envio (B5.2, B5.2d, B5.4f): um por workspace; todo membro lê a linha de
// email_domains; só o admin cadastra, verifica e remove pela Edge mw-email-domain (?workspace_id=). Remetente e endereço
// da empresa (B5.4a): todo membro lê email_sender_settings; só o admin grava pela email_sender_settings_save.

export type EmailDomainStatus =
  | "creating"
  | "not_started"
  | "pending"
  | "verified"
  | "partially_verified"
  | "partially_failed"
  | "failed"
  | "temporary_failure"
  // B5.4g2: remoção em andamento (ou parcial); o Remover tenta concluir de novo
  | "removing";
/** Registro DNS que o cliente publica; priority só no MX. */
export type EmailDomainRecord = {
  record: string;
  name: string;
  type: string;
  ttl: string;
  status: string;
  value: string;
  priority?: number;
};
export type EmailDomain = Omit<
  Pick<
    Tables["email_domains"]["Row"],
    | "id"
    | "workspace_id"
    | "name"
    | "status"
    | "region"
    | "verify_requested_at"
    | "check_until"
    | "last_checked_at"
    | "verified_at"
    | "last_error"
    | "created_at"
    | "updated_at"
    | "dmarc_status"
    | "dmarc_checked_at"
  >,
  "status"
> & { status: EmailDomainStatus; records: EmailDomainRecord[] };

const EMAIL_DOMAIN_COLUMNS =
  "id, workspace_id, name, status, records, region, verify_requested_at, check_until, last_checked_at, verified_at, last_error, created_at, updated_at, dmarc_status, dmarc_checked_at";
export const EMAIL_LOAD_FALLBACK = "Não deu para carregar agora. Tente de novo em instantes.";
const EMAIL_DOMAIN_FALLBACK = "Não deu para concluir agora. Tente de novo em instantes.";
const EMAIL_SENDER_FALLBACK = "Não deu para salvar agora. Tente de novo em instantes.";

function emailDomainRecords(value: unknown): EmailDomainRecord[] {
  if (!Array.isArray(value)) return [];
  return value.flatMap((r) => {
    if (!r || typeof r !== "object") return [];
    const o = r as Record<string, unknown>;
    const text = (k: string) =>
      typeof o[k] === "string" || typeof o[k] === "number" ? String(o[k]) : "";
    return [
      {
        record: text("record"),
        name: text("name"),
        type: text("type"),
        ttl: text("ttl"),
        status: text("status"),
        value: text("value"),
        ...(typeof o["priority"] === "number" ? { priority: o["priority"] } : {}),
      },
    ];
  });
}

/** O domínio de envio do workspace, ou null quando ainda não há. */
export async function getEmailDomain(workspaceId: string): Promise<EmailDomain | null> {
  const { data, error } = await supabase
    .from("email_domains")
    .select(EMAIL_DOMAIN_COLUMNS)
    .eq("workspace_id", workspaceId)
    .maybeSingle();
  if (error) throw new ApiError(error.code || null, EMAIL_LOAD_FALLBACK);
  if (!data) return null;
  return {
    ...data,
    status: data.status as EmailDomainStatus,
    records: emailDomainRecords(data.records),
  };
}

// Textos que a mw-email-domain devolve em { error } (handler.ts do origin/master, B5.2 a B5.4g2): só estes aparecem
// como vieram; qualquer outro vira a frase genérica.
const EMAIL_DOMAIN_TEXTS = new Set([
  "Faça login para continuar.",
  "Requisição inválida.",
  "Método não permitido.",
  "Ação não encontrada.",
  "Workspace não encontrado.",
  "Não encontrado.",
  "Domínio de envio não encontrado.",
  "Só o admin do workspace pode gerenciar o domínio de envio.",
  "Você não tem permissão para isso.",
  "Domínio inválido. Use um nome como news.suaempresa.com.br.",
  "Este domínio não pode ser usado para envio.",
  "Este workspace já tem um domínio de envio. Remova o atual para cadastrar outro.",
  "Este domínio não está disponível.",
  "Este domínio já está sendo cadastrado. Aguarde alguns segundos e atualize a página.",
  "O domínio mudou enquanto era cadastrado. Atualize a página.",
  "O limite de domínios de envio do WolFlow foi atingido. Avise o suporte.",
  "Este workspace não tem domínio de envio.",
  "O domínio ainda está sendo cadastrado. Tente de novo em instantes.",
  "O domínio não existe mais no provedor. Remova e cadastre de novo.",
  "O domínio ainda está sendo cadastrado. Tente remover de novo em alguns segundos.",
  "O domínio mudou enquanto era removido. Tente de novo.",
  "O domínio já está sendo removido. Aguarde alguns segundos e atualize a página.",
  "Há campanhas agendadas ou em andamento com este domínio. Cancele-as ou espere terminar antes de remover.",
  "Muitas tentativas. Tente de novo em instantes.",
  "O provedor de e-mail não respondeu. Tente de novo em instantes.",
  "Não foi possível concluir agora. Tente de novo.",
  "A requisição passa de 1 MB.",
  "A requisição demorou demais.",
]);

/** Erro da mw-email-domain; no 429, retryAfter traz os segundos do header Retry-After (null sem header). */
export type EmailDomainError = ApiError & { retryAfter: number | null };

/** create (com o nome), verify e remove. Erro: o texto de { error } quando é do contrato; senão, a frase genérica. */
export async function emailDomainAction(
  workspaceId: string,
  action: "create" | "verify" | "remove",
  name?: string,
): Promise<void> {
  const { error } = await supabase.functions.invoke(
    `mw-email-domain/${action}?workspace_id=${encodeURIComponent(workspaceId)}`,
    { method: "POST", ...(action === "create" ? { body: { name } } : {}) },
  );
  if (error) {
    const { status, body } = await edgeFailure(error);
    const text = typeof body?.["error"] === "string" ? body["error"] : "";
    const retry = Number((error as { context?: Response }).context?.headers?.get("Retry-After"));
    throw Object.assign(
      new ApiError(
        status ? String(status) : null,
        EMAIL_DOMAIN_TEXTS.has(text) ? text : EMAIL_DOMAIN_FALLBACK,
      ),
      { retryAfter: status === 429 && retry > 0 ? retry : null },
    ) as EmailDomainError;
  }
}

export type EmailSenderSettings = Pick<
  Tables["email_sender_settings"]["Row"],
  "workspace_id" | "from_name" | "company_address" | "footer_reason" | "updated_at"
>;

/** Remetente e endereço da empresa do workspace, ou null quando ainda não cadastrados. */
export async function getEmailSenderSettings(
  workspaceId: string,
): Promise<EmailSenderSettings | null> {
  const { data, error } = await supabase
    .from("email_sender_settings")
    .select("workspace_id, from_name, company_address, footer_reason, updated_at")
    .eq("workspace_id", workspaceId)
    .maybeSingle();
  if (error) throw new ApiError(error.code || null, EMAIL_LOAD_FALLBACK);
  return data;
}

// Textos do contrato das RPCs do remetente (B5.4a) e do rodapé (B5.4h); qualquer outro vira a frase genérica.
const EMAIL_SENDER_TEXTS = new Set([
  "Workspace não encontrado.",
  "Só o admin do workspace pode editar o remetente e o endereço.",
  "Preencha o nome do remetente (até 100 caracteres) e o endereço da empresa (de 5 a 300).",
]);
const EMAIL_FOOTER_TEXTS = new Set([
  "Workspace não encontrado.",
  "Só o admin do workspace pode editar o rodapé.",
  "O motivo do rodapé precisa ter de 10 a 300 caracteres, em uma linha, sem link nem endereço de site e sem os sinais < e >.",
  "Cadastre o nome do remetente e o endereço da empresa antes de personalizar o rodapé.",
]);

/** Só admin. A frase do contrato vem como está; o resto vira a frase genérica. */
export async function saveEmailSenderSettings(
  workspaceId: string,
  fromName: string,
  companyAddress: string,
): Promise<void> {
  const { data, error } = await supabase.rpc("email_sender_settings_save", {
    p_workspace_id: workspaceId,
    p_from_name: fromName,
    p_company_address: companyAddress,
  });
  if (error) {
    const known = EMAIL_SENDER_TEXTS.has(error.message);
    throw new ApiError(error.code || null, known ? error.message : EMAIL_SENDER_FALLBACK);
  }
  if (data !== true) throw new ApiError(null, EMAIL_SENDER_FALLBACK);
}

// Frase do motivo do rodapé (B5.4h): só admin; vazio volta ao texto padrão (null). Devolve a frase gravada sem espaços
// nas pontas, ou null. A frase do contrato vem como está; o resto vira a frase genérica.
export async function saveEmailFooterReason(
  workspaceId: string,
  footerReason: string,
): Promise<string | null> {
  const { data, error } = await supabase.rpc("email_sender_footer_save", {
    p_workspace_id: workspaceId,
    p_footer_reason: footerReason,
  });
  if (error) {
    const known = EMAIL_FOOTER_TEXTS.has(error.message);
    throw new ApiError(error.code || null, known ? error.message : EMAIL_SENDER_FALLBACK);
  }
  return typeof data === "string" && data ? data : null;
}

// WhatsApp (B4.1 a B4.2j): números do workspace em wa_accounts (todo membro lê, sem Realtime) e as ações da Edge
// mw-wa-connect (connect, disconnect e remove, só admin). O qr só passa pelo retorno; nunca vai para log nem armazenamento.
export type WaAccount = Pick<
  Tables["wa_accounts"]["Row"],
  | "id"
  | "workspace_id"
  | "provider"
  | "phone"
  | "profile_name"
  | "status"
  | "status_reason"
  | "connected_at"
  | "private_send_risk_accepted_at"
  | "private_send_risk_accepted_by"
  | "private_send_risk_terms_version"
  | "created_at"
  | "updated_at"
>;
export type WaAccountStatus = Pick<
  WaAccount,
  "id" | "status" | "status_reason" | "phone" | "profile_name" | "connected_at"
>;
export type WaConnectResult =
  | { wa_account_id: string; status: "pending_qr"; qr: string }
  | { wa_account_id: string; status: "connected" };
/** Erro da mw-wa-connect; waAccountId vem no 502 do QR (o "Gerar outro QR" chama de novo com ele). */
export type WaError = ApiError & { waAccountId: string | null };

const WA_ACCOUNT_COLUMNS =
  "id, workspace_id, provider, phone, profile_name, status, status_reason, connected_at, private_send_risk_accepted_at, private_send_risk_accepted_by, private_send_risk_terms_version, created_at, updated_at";
export const WA_LOAD_FALLBACK = "Não deu para carregar agora. Tente de novo em instantes.";
const WA_ACTION_FALLBACK = "Não deu para concluir agora. Tente de novo em instantes.";
// Textos que a mw-wa-connect devolve em { error } (handler.ts do origin/master, B4.2j): só estes aparecem como vieram.
const WA_TEXTS = new Set([
  "Faça login para continuar.",
  "Requisição inválida.",
  "Só o admin do workspace pode conectar um número de WhatsApp.",
  "Só o admin do workspace pode gerenciar números de WhatsApp.",
  "Workspace não encontrado.",
  "Número de WhatsApp não encontrado.",
  "Este workspace já tem 3 números de WhatsApp. Desconecte um para conectar outro.",
  "Este número já está desconectado.",
  "Desconecte o número antes de remover.",
  "Não foi possível gerar o QR Code agora. Tente de novo.",
  "Não foi possível desconectar agora. Tente de novo.",
  "Não foi possível remover agora. Tente de novo.",
  "Não foi possível conectar agora. Tente de novo.",
  "A requisição passa de 1 MB.",
  "A requisição demorou demais.",
  // B42 (recados-front.md:1029-1030): 403 { error, codigo: "workspace_archived" }.
  "Esta empresa está arquivada.",
]);

export async function listWaAccounts(workspaceId: string): Promise<WaAccount[]> {
  const { data, error } = await supabase
    .from("wa_accounts")
    .select(WA_ACCOUNT_COLUMNS)
    .eq("workspace_id", workspaceId)
    .order("created_at", { ascending: true });
  if (error) throw new ApiError(error.code || null, WA_LOAD_FALLBACK);
  return data;
}

/** Consulta do número enquanto o QR está na tela; null quando a linha não aparece mais. */
export async function getWaAccountStatus(waAccountId: string): Promise<WaAccountStatus | null> {
  const { data, error } = await supabase
    .from("wa_accounts")
    .select("id, status, status_reason, phone, profile_name, connected_at")
    .eq("id", waAccountId)
    .maybeSingle();
  if (error) throw new ApiError(error.code || null, WA_LOAD_FALLBACK);
  return data;
}

async function waAction(
  action: "connect" | "disconnect" | "remove",
  workspaceId: string,
  waAccountId: string | null,
): Promise<Record<string, unknown>> {
  const { data, error } = await supabase.functions.invoke("mw-wa-connect", {
    method: "POST",
    body: { action, workspace_id: workspaceId, wa_account_id: waAccountId },
  });
  if (error) {
    const { status, body } = await edgeFailure(error);
    const text = typeof body?.["error"] === "string" ? body["error"] : "";
    const id = typeof body?.["wa_account_id"] === "string" ? body["wa_account_id"] : null;
    throw Object.assign(
      new ApiError(status ? String(status) : null, WA_TEXTS.has(text) ? text : WA_ACTION_FALLBACK),
      { waAccountId: id },
    ) as WaError;
  }
  if (!data || typeof data !== "object") {
    throw Object.assign(new ApiError(null, WA_ACTION_FALLBACK), { waAccountId: null });
  }
  return data as Record<string, unknown>;
}

/** Sem waAccountId: número novo; com ele: reconectar ou QR novo. O qr volta como data URL de imagem. */
export async function waConnect(
  workspaceId: string,
  waAccountId: string | null,
): Promise<WaConnectResult> {
  const d = await waAction("connect", workspaceId, waAccountId);
  const id = typeof d["wa_account_id"] === "string" ? d["wa_account_id"] : null;
  const qr = typeof d["qr"] === "string" ? d["qr"] : "";
  if (id && d["status"] === "connected") return { wa_account_id: id, status: "connected" };
  if (id && d["status"] === "pending_qr" && qr) {
    return {
      wa_account_id: id,
      status: "pending_qr",
      qr: qr.startsWith("data:image/") ? qr : `data:image/png;base64,${qr}`,
    };
  }
  throw Object.assign(new ApiError(null, WA_ACTION_FALLBACK), { waAccountId: id });
}

export async function waDisconnect(workspaceId: string, waAccountId: string): Promise<void> {
  await waAction("disconnect", workspaceId, waAccountId);
}

export async function waRemove(workspaceId: string, waAccountId: string): Promise<void> {
  await waAction("remove", workspaceId, waAccountId);
}

// Grupos VIP (B4.2): grupos de cada número em wa_groups, participantes e eventos de entrada e saída (todo membro
// lê). Escrita só por request_wa_group_sync (admin e editor). size e synced_at vêm da sincronização de grupos.
export type WaGroup = Pick<
  Tables["wa_groups"]["Row"],
  "id" | "wa_account_id" | "subject" | "size" | "synced_at" | "created_at"
>;
export type WaGroupParticipant = Pick<
  Tables["wa_group_participants"]["Row"],
  "participant_jid" | "phone" | "is_admin" | "joined_at"
>;
/** action do contrato (constraint wa_group_events_action_check): add = entrou, remove = saiu. */
export type WaGroupEvent = Pick<
  Tables["wa_group_events"]["Row"],
  "id" | "participant_jid" | "phone" | "action" | "occurred_at"
>;

export const WA_GROUPS_PAGE_SIZE = 30;
/** next = cursor da página seguinte (null = acabou). */
export type WaPage<T, C> = { items: T[]; next: C | null };
// Cursor composto: uma coluna que a sincronização não muda + a chave que desempata. Página nova continua depois do
// último item visto, então linha que entra ou muda no meio não repete nem empurra outra para fora.
export type WaGroupCursor = Pick<WaGroup, "created_at" | "id">;
export type WaParticipantCursor = Pick<WaGroupParticipant, "participant_jid">;
export type WaEventCursor = Pick<WaGroupEvent, "occurred_at" | "id">;

// Valor dentro do or() do PostgREST: entre aspas, com " e \ escapados (jid e data têm ponto e dois-pontos).
const pgrst = (v: string | number) => `"${String(v).replace(/["\\]/g, "\\$&")}"`;

// Pede uma linha a mais só para saber se há próxima página.
function paginar<T, C>(data: T[], cursorDe: (item: T) => C): WaPage<T, C> {
  const items = data.slice(0, WA_GROUPS_PAGE_SIZE);
  const ultimo = items[items.length - 1];
  return { items, next: data.length > WA_GROUPS_PAGE_SIZE && ultimo ? cursorDe(ultimo) : null };
}

/** Tira os acentos (NFD sem as marcas): "Promoção" vira "Promocao". */
export const semAcento = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "");

// Busca de grupos sem acento e sem maiúscula (B43, Manywolf docs/recados-front.md:1145-1158): wa_groups_search (stable,
// GET; todo membro). O texto vai como digitado (a busca é por trecho, sem curinga); vazio = todos. "promocao",
// "PROMOÇÃO" e "ção" acham "Promoção Verão". 22023 (até 100 caracteres; ordem, limite ou cursor fora) com o texto do banco.
function buscaGruposError(
  error: PostgrestError,
  fallback: (e: PostgrestError) => ApiError,
): ApiError {
  return error.code === "22023" && error.message?.trim()
    ? new ApiError("22023", error.message)
    : fallback(error);
}

// 30 por página (02-TRD), mais novos primeiro (p_order "recentes": created_at e id, os dois desc), com o cursor do último
// da página (p_before_created_at e p_before_id, os dois juntos). size muda a cada sincronização e não entra na ordem.
export async function listWaGroups(
  workspaceId: string,
  waAccountId: string,
  cursor: WaGroupCursor | null,
  busca = "",
): Promise<WaPage<WaGroup, WaGroupCursor>> {
  const { data, error } = await supabase.rpc(
    "wa_groups_search",
    {
      p_workspace_id: workspaceId,
      p_wa_account_id: waAccountId,
      p_order: "recentes",
      p_limit: WA_GROUPS_PAGE_SIZE + 1,
      ...(busca.trim() ? { p_search: busca.trim() } : {}),
      ...(cursor ? { p_before_created_at: cursor.created_at, p_before_id: cursor.id } : {}),
    },
    { get: true },
  );
  if (error) throw buscaGruposError(error, toApiError);
  return paginar(data, (g) => ({ created_at: g.created_at, id: g.id }));
}

/** Um grupo pelo id (cabeçalho do drawer); null quando a linha não aparece mais. */
export async function getWaGroup(workspaceId: string, groupId: string): Promise<WaGroup | null> {
  const { data, error } = await supabase
    .from("wa_groups")
    .select("id, wa_account_id, subject, size, synced_at, created_at")
    .eq("workspace_id", workspaceId)
    .eq("id", groupId)
    .maybeSingle();
  if (error) throw toApiError(error);
  return data;
}

/** Maior synced_at dos grupos do número (null sem grupo sincronizado): a consulta de progresso do Sincronizar. */
export async function lastWaGroupSync(
  workspaceId: string,
  waAccountId: string,
): Promise<string | null> {
  const { data, error } = await supabase
    .from("wa_groups")
    .select("synced_at")
    .eq("workspace_id", workspaceId)
    .eq("wa_account_id", waAccountId)
    .not("synced_at", "is", null)
    .order("synced_at", { ascending: false })
    .limit(1)
    .maybeSingle();
  if (error) throw toApiError(error);
  return data?.synced_at ?? null;
}

/** Participantes atuais (left_at nulo), por participant_jid: a chave da linha no grupo (wa_group_participants não tem
 *  id nem created_at). is_admin muda com promote e demote, por isso não entra na ordem. */
export async function listWaGroupParticipants(
  workspaceId: string,
  groupId: string,
  cursor: WaParticipantCursor | null,
): Promise<WaPage<WaGroupParticipant, WaParticipantCursor>> {
  let q = supabase
    .from("wa_group_participants")
    .select("participant_jid, phone, is_admin, joined_at")
    .eq("workspace_id", workspaceId)
    .eq("group_id", groupId)
    .is("left_at", null);
  if (cursor) q = q.gt("participant_jid", cursor.participant_jid);
  const { data, error } = await q.order("participant_jid").limit(WA_GROUPS_PAGE_SIZE + 1);
  if (error) throw toApiError(error);
  return paginar(data, (p) => ({ participant_jid: p.participant_jid }));
}

/** Entradas e saídas, da mais recente para a mais antiga (occurred_at desc e id desc para desempatar). */
export async function listWaGroupEvents(
  workspaceId: string,
  groupId: string,
  cursor: WaEventCursor | null,
): Promise<WaPage<WaGroupEvent, WaEventCursor>> {
  let q = supabase
    .from("wa_group_events")
    .select("id, participant_jid, phone, action, occurred_at")
    .eq("workspace_id", workspaceId)
    .eq("group_id", groupId)
    .in("action", ["add", "remove"]);
  if (cursor) {
    const t = pgrst(cursor.occurred_at);
    q = q.or(`occurred_at.lt.${t},and(occurred_at.eq.${t},id.lt.${cursor.id})`);
  }
  const { data, error } = await q
    .order("occurred_at", { ascending: false })
    .order("id", { ascending: false })
    .limit(WA_GROUPS_PAGE_SIZE + 1);
  if (error) throw toApiError(error);
  return paginar(data, (e) => ({ occurred_at: e.occurred_at, id: e.id }));
}

/** Pede a sincronização dos grupos do número. false = já havia uma na fila; a tela trata igual a true. */
export async function requestWaGroupSync(waAccountId: string): Promise<boolean> {
  const { data, error } = await supabase.rpc("request_wa_group_sync", {
    p_wa_account_id: waAccountId,
  });
  // 22023 mostra a frase do banco (ex.: "Conecte o número antes de sincronizar os grupos."); o resto, pelo código.
  if (error?.code === "22023") throw new ApiError(error.code, error.message);
  if (error) throw toApiError(error);
  return data;
}

// Resultados dos grupos (B17a, Manywolf docs/recados-front.md:236-270): resumo por período (todo membro) e as 2 listas
// de um grupo (admin e editor; o resto recebe 42501 "Só admin e editor veem nomes e números."). Datas AAAA-MM-DD no
// fuso do workspace, período de 1 a 92 dias. 22023 com o texto do banco; P0002 e 42501 pelo código.
export type ResumoResultados = {
  entradas: number;
  saidas: number;
  estadiasFechadas: number;
  tempoMedioSegundos: number | null;
  aindaNoGrupo: number;
  jaEstavam: number;
  pessoasQueInteragiram: number;
  mensagens: number;
  votos: number;
};
export type MovimentoGrupo = {
  occurredAt: string;
  action: "add" | "remove" | string;
  name: string | null;
  phone: string | null;
  soLid: boolean;
  staySeconds: number | null;
};
export type InteracaoGrupo = {
  name: string | null;
  phone: string | null;
  soLid: boolean;
  messages: number;
  votes: number;
  lastAt: string | null;
};
export type GrupoDoWorkspace = Pick<WaGroup, "id" | "subject">;
export const RESULTADOS_PAGE_SIZE = 50;
const RESULTADOS_FALLBACK = "Não foi possível carregar os resultados. Tente de novo em instantes.";

function resultadosError(error: PostgrestError): ApiError {
  const code = error.code || null;
  if (code === "22023" && error.message) return new ApiError(code, error.message);
  return new ApiError(code, (code && ERROR_MESSAGES[code]) || RESULTADOS_FALLBACK);
}

/** Os grupos do workspace (todos os números) para o filtro, pelo nome sem acento (B43: wa_groups_search, p_order "nome",
 *  até 500); busca sem acento e sem maiúscula no banco. */
export async function listGruposDoWorkspace(
  workspaceId: string,
  busca = "",
): Promise<GrupoDoWorkspace[]> {
  const { data, error } = await supabase.rpc(
    "wa_groups_search",
    {
      p_workspace_id: workspaceId,
      p_order: "nome",
      p_limit: 500,
      ...(busca.trim() ? { p_search: busca.trim() } : {}),
    },
    { get: true },
  );
  if (error) {
    throw buscaGruposError(error, (e) => new ApiError(e.code || null, WA_LOAD_FALLBACK));
  }
  return data.map((g) => ({ id: g.id, subject: g.subject }));
}

export async function waGroupResultsSummary(
  workspaceId: string,
  de: string,
  ate: string,
  grupoId: string | null,
  signal?: AbortSignal,
): Promise<ResumoResultados> {
  let q = supabase.rpc("wa_group_results_summary", {
    p_workspace_id: workspaceId,
    p_from: de,
    p_to: ate,
    ...(grupoId ? { p_group_id: grupoId } : {}),
  });
  if (signal) q = q.abortSignal(signal);
  const { data, error } = await q;
  if (error) throw resultadosError(error);
  const o = objeto(data);
  if (!o) throw new ApiError(null, RESULTADOS_FALLBACK);
  return {
    entradas: numero(o["entradas"]),
    saidas: numero(o["saidas"]),
    estadiasFechadas: numero(o["estadias_fechadas"]),
    tempoMedioSegundos: numeroOuNulo(o["tempo_medio_segundos"]),
    aindaNoGrupo: numero(o["ainda_no_grupo"]),
    jaEstavam: numero(o["ja_estavam"]),
    pessoasQueInteragiram: numero(o["pessoas_que_interagiram"]),
    mensagens: numero(o["mensagens"]),
    votos: numero(o["votos"]),
  };
}

type PaginaResultados<T> = { items: T[]; next: string | null };

export async function waGroupMovements(
  workspaceId: string,
  grupoId: string,
  de: string,
  ate: string,
  acao: "add" | "remove" | null,
  cursor: string | null,
  signal?: AbortSignal,
): Promise<PaginaResultados<MovimentoGrupo>> {
  let q = supabase.rpc("wa_group_movements", {
    p_workspace_id: workspaceId,
    p_group_id: grupoId,
    p_from: de,
    p_to: ate,
    p_limit: RESULTADOS_PAGE_SIZE,
    ...(acao ? { p_action: acao } : {}),
    ...(cursor ? { p_cursor: cursor } : {}),
  });
  if (signal) q = q.abortSignal(signal);
  const { data, error } = await q;
  if (error) throw resultadosError(error);
  const o = objeto(data);
  return {
    items: objetos(o?.["items"]).map((m) => ({
      occurredAt: textoOuNulo(m["occurred_at"]) ?? "",
      action: textoOuNulo(m["action"]) ?? "",
      name: textoOuNulo(m["name"]),
      phone: textoOuNulo(m["phone"]),
      soLid: m["so_lid"] === true,
      staySeconds: numeroOuNulo(m["stay_seconds"]),
    })),
    next: textoOuNulo(o?.["next_cursor"]),
  };
}

export async function waGroupInteractions(
  workspaceId: string,
  grupoId: string,
  de: string,
  ate: string,
  cursor: string | null,
  signal?: AbortSignal,
): Promise<PaginaResultados<InteracaoGrupo>> {
  let q = supabase.rpc("wa_group_interactions", {
    p_workspace_id: workspaceId,
    p_group_id: grupoId,
    p_from: de,
    p_to: ate,
    p_limit: RESULTADOS_PAGE_SIZE,
    ...(cursor ? { p_cursor: cursor } : {}),
  });
  if (signal) q = q.abortSignal(signal);
  const { data, error } = await q;
  if (error) throw resultadosError(error);
  const o = objeto(data);
  return {
    items: objetos(o?.["items"]).map((m) => ({
      name: textoOuNulo(m["name"]),
      phone: textoOuNulo(m["phone"]),
      soLid: m["so_lid"] === true,
      messages: numero(m["messages"]),
      votes: numero(m["votes"]),
      lastAt: textoOuNulo(m["last_at"]),
    })),
    next: textoOuNulo(o?.["next_cursor"]),
  };
}

// Autenticação (e-mail e senha). A sessão só existe no navegador.

const SIGN_IN_FALLBACK = "Não foi possível entrar agora. Tente de novo em instantes.";

function signInMessage(error: AuthError): string {
  if (error.code === "invalid_credentials") return "E-mail ou senha incorretos.";
  if (error.code === "email_not_confirmed") return "Confirme seu e-mail antes de entrar.";
  if (error.status === 429) return "Muitas tentativas. Espere um pouco e tente de novo.";
  return SIGN_IN_FALLBACK;
}

export async function signIn(email: string, password: string): Promise<void> {
  const { error } = await supabase.auth.signInWithPassword({ email, password });
  if (error) throw new ApiError(error.code ?? null, signInMessage(error));
}

export async function signOut(): Promise<void> {
  const { error } = await supabase.auth.signOut();
  if (error) {
    throw new ApiError(
      error.code ?? null,
      "Não foi possível sair agora. Tente de novo em instantes.",
    );
  }
}

export async function getSession(): Promise<Session | null> {
  const { data } = await supabase.auth.getSession();
  return data.session;
}

/** Fecha todos os canais de Realtime (troca de identidade ou saída): nenhum evento da conta anterior chega. */
export async function fecharCanaisRealtime(): Promise<void> {
  await supabase.removeAllChannels();
}

export function onAuthChange(callback: (session: Session | null) => void): () => void {
  const { data } = supabase.auth.onAuthStateChange((_event, session) => callback(session));
  return () => data.subscription.unsubscribe();
}

// Painel (B3.10): dashboard_kpis no período [from, to), do workspace ou de uma conta, com os dias no fuso p_tz.
// Qualquer membro lê. O retorno não traz comparação com o período anterior.
// Painel (B7): kpis_overview(p_workspace_id, p_days 7|30|90), um bloco por canal com conectado. Retorno Json, lido de forma
// defensiva (número que não vier conta 0). links_rastreados e aberturas_aproximadas não aparecem na tela.
export type PainelDias = 7 | 30 | 90;
export type KpisOverview = {
  periodo: { dias: number; de: string; ate: string; fuso: string };
  instagram: {
    conectado: boolean;
    gatilhos: number;
    dms: number;
    cliques: number;
    conversas: number;
  };
  whatsapp: {
    conectado: boolean;
    grupos: number;
    participantes: number;
    enviados: number;
    falhas: number;
    entradas: number;
    saidas: number;
  };
  email: {
    conectado: boolean;
    enviados: number;
    entregues: number;
    aberturas: number;
    cliques: number;
    bounces: number;
    descadastros: number;
  };
};
const PAINEL_FALLBACK = "Não foi possível carregar o painel. Tente de novo em instantes.";
const numero = (v: unknown) => (typeof v === "number" ? v : Number(v) || 0);

export async function kpisOverview(workspaceId: string, dias: PainelDias): Promise<KpisOverview> {
  const { data, error } = await supabase.rpc("kpis_overview", {
    p_workspace_id: workspaceId,
    p_days: dias,
  });
  if (error) {
    const code = error.code || null;
    // 22023 com o texto do banco; o resto pelo código (P0002 "Não encontrado.").
    if (code === "22023" && error.message) throw new ApiError(code, error.message);
    throw new ApiError(code, (code && ERROR_MESSAGES[code]) || PAINEL_FALLBACK);
  }
  const d = (data ?? {}) as Record<string, unknown>;
  const bloco = (v: unknown) => (v && typeof v === "object" ? (v as Record<string, unknown>) : {});
  const p = bloco(d["periodo"]);
  const ig = bloco(d["instagram"]);
  const wa = bloco(d["whatsapp"]);
  const em = bloco(d["email"]);
  return {
    periodo: {
      dias: numero(p["dias"]) || dias,
      de: String(p["de"] ?? ""),
      ate: String(p["ate"] ?? ""),
      fuso: String(p["fuso"] ?? ""),
    },
    instagram: {
      conectado: ig["conectado"] === true,
      gatilhos: numero(ig["gatilhos"]),
      dms: numero(ig["dms"]),
      cliques: numero(ig["cliques"]),
      conversas: numero(ig["conversas"]),
    },
    whatsapp: {
      conectado: wa["conectado"] === true,
      grupos: numero(wa["grupos"]),
      participantes: numero(wa["participantes"]),
      enviados: numero(wa["enviados"]),
      falhas: numero(wa["falhas"]),
      entradas: numero(wa["entradas"]),
      saidas: numero(wa["saidas"]),
    },
    email: {
      conectado: em["conectado"] === true,
      enviados: numero(em["enviados"]),
      entregues: numero(em["entregues"]),
      aberturas: numero(em["aberturas"]),
      cliques: numero(em["cliques"]),
      bounces: numero(em["bounces"]),
      descadastros: numero(em["descadastros"]),
    },
  };
}

// Painel detalhado: dashboard_kpis (Instagram) e as 4 consultas da B14 (grupos e e-mail), sempre no período do
// kpis_overview. Qualquer membro lê. 22023 com o motivo do banco; P0002 e 42501 com o texto padrão; o resto, e o Json
// sem uma chave obrigatória, com a frase do painel. O signal cancela a leitura que ficou para trás.
function painelError(error: { code?: string | null; message?: string }): ApiError {
  const code = error.code || null;
  if (code === "22023" && error.message) return new ApiError(code, error.message);
  return new ApiError(code, (code && ERROR_MESSAGES[code]) || PAINEL_FALLBACK);
}
const ehNumero = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v);
const temNumeros = (o: Record<string, unknown>, chaves: string[]) =>
  chaves.every((k) => ehNumero(o[k]));
/** Lista em que todo item é objeto e passa no teste; senão, null. */
function listaValida(v: unknown, ok: (o: Record<string, unknown>) => boolean) {
  if (!Array.isArray(v)) return null;
  const itens = v.map(objeto);
  return itens.every((o): o is Record<string, unknown> => o !== null && ok(o)) ? itens : null;
}

/** dashboard_kpis: chaves garantidas por 20261008120000_mw_b3_10_dashboard_kpis.sql:198-214. */
type DashboardKpisJson = {
  comments_received: number;
  conversations_resolved: number;
  top_flows: { flow_id: string; name: string; started: number; completed: number }[];
  daily: {
    date: string;
    comments_received: number;
    flows_started: number;
    leads_engaged: number;
  }[];
};
function lerDashboardKpis(data: unknown): DashboardKpisJson | null {
  const o = objeto(data);
  if (!o || !temNumeros(o, ["comments_received", "conversations_resolved"])) return null;
  const top = listaValida(
    o["top_flows"],
    (f) =>
      typeof f["flow_id"] === "string" &&
      typeof f["name"] === "string" &&
      temNumeros(f, ["started", "completed"]),
  );
  const daily = listaValida(
    o["daily"],
    (x) =>
      typeof x["date"] === "string" &&
      temNumeros(x, ["comments_received", "flows_started", "leads_engaged"]),
  );
  return top && daily ? (o as unknown as DashboardKpisJson) : null;
}

// B14 (20270119120000_mw_b14_dashboard_series.sql) e B14b (20270120120000_mw_b14b_link_ranking_sent.sql): p_from e p_to
// em AAAA-MM-DD no fuso do workspace, de 1 a 92 dias; P0002 antes de 22023; as séries trazem todos os dias, com 0.
// Nenhuma resposta traz dado de contato.
const TOTAIS = [
  "enviados",
  "entregues",
  "aberturas",
  "cliques",
  "bounces",
  "descadastros",
] as const;
type NumerosEmail = Record<(typeof TOTAIS)[number], number>;

/** wa_daily_report: chaves garantidas por 20270119120000_mw_b14_dashboard_series.sql:78-82. */
export type SerieGrupos = {
  dias: { dia: string; enviados: number; falhas: number }[];
  totais: { enviados: number; falhas: number };
};
function lerWaDailyReport(data: unknown): SerieGrupos | null {
  const o = objeto(data);
  const totais = objeto(o?.["totais"]);
  const dias = listaValida(
    o?.["dias"],
    (x) => typeof x["dia"] === "string" && temNumeros(x, ["enviados", "falhas"]),
  );
  return totais && dias && temNumeros(totais, ["enviados", "falhas"])
    ? (o as unknown as SerieGrupos)
    : null;
}

/** email_daily_report: chaves garantidas por 20270119120000_mw_b14_dashboard_series.sql:130-141. */
export type SerieEmail = {
  aberturasAproximadas: boolean;
  dias: ({ dia: string } & NumerosEmail)[];
  totais: NumerosEmail;
};
function lerEmailDailyReport(data: unknown): SerieEmail | null {
  const o = objeto(data);
  const totais = objeto(o?.["totais"]);
  const dias = listaValida(
    o?.["dias"],
    (x) => typeof x["dia"] === "string" && temNumeros(x, [...TOTAIS]),
  );
  // aberturas_aproximadas é obrigatória (mw_b14_dashboard_series.sql:132): sem ela, ou fora de booleano, é erro.
  const aprox = o?.["aberturas_aproximadas"];
  if (!o || !totais || !dias || !temNumeros(totais, [...TOTAIS]) || typeof aprox !== "boolean") {
    return null;
  }
  return {
    aberturasAproximadas: aprox,
    dias: dias as unknown as SerieEmail["dias"],
    totais: totais as unknown as NumerosEmail,
  };
}

/** wa_link_ranking: chaves garantidas por 20270119120000_mw_b14_dashboard_series.sql:197-198 e, com a B14b, por
 *  20270120120000_mw_b14b_link_ranking_sent.sql:73-80 (ultimo_disparo é o envio confirmado, ou null com disparos 0). */
export type LinkDoPainel = {
  url: string;
  cliques: number;
  disparos: number;
  ultimoDisparo: { broadcastId: string; em: string } | null;
};
export type RankingLinks = { cliquesAproximados: boolean; links: LinkDoPainel[] };
function lerWaLinkRanking(data: unknown): RankingLinks | null {
  const o = objeto(data);
  const links = listaValida(o?.["links"], (l) => {
    const u = l["ultimo_disparo"];
    const ultimo = objeto(u);
    return (
      typeof l["url"] === "string" &&
      temNumeros(l, ["cliques", "disparos"]) &&
      (u === null ||
        (ultimo !== null &&
          typeof ultimo["broadcast_id"] === "string" &&
          typeof ultimo["em"] === "string" &&
          !Number.isNaN(Date.parse(ultimo["em"]))))
    );
  });
  // cliques_aproximados é obrigatória (mw_b14_dashboard_series.sql:198; na B14b, mw_b14b_link_ranking_sent.sql:93).
  const aprox = o?.["cliques_aproximados"];
  if (!o || !links || typeof aprox !== "boolean") return null;
  return {
    cliquesAproximados: aprox,
    links: links.map((l) => {
      const u = objeto(l["ultimo_disparo"]);
      return {
        url: l["url"] as string,
        cliques: l["cliques"] as number,
        disparos: l["disparos"] as number,
        ultimoDisparo: u
          ? { broadcastId: u["broadcast_id"] as string, em: u["em"] as string }
          : null,
      };
    }),
  };
}

/** email_campaign_ranking: chaves garantidas por 20270119120000_mw_b14_dashboard_series.sql:252-260. */
export type OrdemCampanhas = "sent" | "clicks";
export type CampanhaDoPainel = { id: string; nome: string; status: string } & NumerosEmail;
export type RankingCampanhas = {
  ordem: OrdemCampanhas;
  aberturasAproximadas: boolean;
  campanhas: CampanhaDoPainel[];
};
function lerEmailCampaignRanking(data: unknown): RankingCampanhas | null {
  const o = objeto(data);
  const lista = listaValida(
    o?.["campanhas"],
    (c) =>
      typeof c["campaign_id"] === "string" &&
      typeof c["nome"] === "string" &&
      typeof c["status"] === "string" &&
      temNumeros(c, [...TOTAIS]),
  );
  const ordem = o?.["ordem"];
  // aberturas_aproximadas é obrigatória (mw_b14_dashboard_series.sql:260).
  const aprox = o?.["aberturas_aproximadas"];
  if (!o || !lista || (ordem !== "sent" && ordem !== "clicks") || typeof aprox !== "boolean") {
    return null;
  }
  return {
    ordem,
    aberturasAproximadas: aprox,
    campanhas: lista.map((c) => ({
      id: c["campaign_id"] as string,
      nome: c["nome"] as string,
      status: c["status"] as string,
      ...(Object.fromEntries(TOTAIS.map((k) => [k, c[k]])) as NumerosEmail),
    })),
  };
}

export type PainelInstagram = {
  comentarios: number;
  resolvidas: number;
  topFluxos: { id: string; nome: string; iniciadas: number; concluidas: number }[];
  /** Um item por dia do período (o backend já manda os dias sem evento com 0). */
  dias: { data: string; comentarios: number; iniciados: number; leads: number }[];
};

export async function dashboardKpis(
  workspaceId: string,
  periodo: KpisOverview["periodo"],
  signal?: AbortSignal,
): Promise<PainelInstagram> {
  let q = supabase.rpc("dashboard_kpis", {
    p_workspace_id: workspaceId,
    p_from: periodo.de,
    p_to: periodo.ate,
    p_tz: periodo.fuso,
  });
  if (signal) q = q.abortSignal(signal);
  const { data, error } = await q;
  if (error) throw painelError(error);
  const d = lerDashboardKpis(data);
  if (!d) throw painelError({});
  return {
    comentarios: d.comments_received,
    resolvidas: d.conversations_resolved,
    topFluxos: d.top_flows.map((f) => ({
      id: f.flow_id,
      nome: f.name,
      iniciadas: f.started,
      concluidas: f.completed,
    })),
    dias: d.daily.map((x) => ({
      data: x.date,
      comentarios: x.comments_received,
      iniciados: x.flows_started,
      leads: x.leads_engaged,
    })),
  };
}

/** Dias do painel em AAAA-MM-DD no fuso do workspace: de = hoje − (dias − 1), até = hoje (usePainel calcula). */
export type DiasDoPainel = { de: string; ate: string };

export async function waDailyReport(
  workspaceId: string,
  p: DiasDoPainel,
  signal?: AbortSignal,
): Promise<SerieGrupos> {
  let q = supabase.rpc("wa_daily_report", {
    p_workspace_id: workspaceId,
    p_from: p.de,
    p_to: p.ate,
  });
  if (signal) q = q.abortSignal(signal);
  const { data, error } = await q;
  if (error) throw painelError(error);
  const d = lerWaDailyReport(data);
  if (!d) throw painelError({});
  return d;
}

export async function emailDailyReport(
  workspaceId: string,
  p: DiasDoPainel,
  signal?: AbortSignal,
): Promise<SerieEmail> {
  let q = supabase.rpc("email_daily_report", {
    p_workspace_id: workspaceId,
    p_from: p.de,
    p_to: p.ate,
  });
  if (signal) q = q.abortSignal(signal);
  const { data, error } = await q;
  if (error) throw painelError(error);
  const d = lerEmailDailyReport(data);
  if (!d) throw painelError({});
  return d;
}

/** Até 20 destinos mais clicados no período. */
export async function waLinkRanking(
  workspaceId: string,
  p: DiasDoPainel,
  signal?: AbortSignal,
): Promise<RankingLinks> {
  let q = supabase.rpc("wa_link_ranking", {
    p_workspace_id: workspaceId,
    p_from: p.de,
    p_to: p.ate,
  });
  if (signal) q = q.abortSignal(signal);
  const { data, error } = await q;
  if (error) throw painelError(error);
  const d = lerWaLinkRanking(data);
  if (!d) throw painelError({});
  return d;
}

/** Até 20 campanhas com envio no período, por enviados ("sent") ou por cliques ("clicks"). */
export async function emailCampaignRanking(
  workspaceId: string,
  p: DiasDoPainel,
  ordem: OrdemCampanhas,
  signal?: AbortSignal,
): Promise<RankingCampanhas> {
  let q = supabase.rpc("email_campaign_ranking", {
    p_workspace_id: workspaceId,
    p_from: p.de,
    p_to: p.ate,
    p_order: ordem,
  });
  if (signal) q = q.abortSignal(signal);
  const { data, error } = await q;
  if (error) throw painelError(error);
  const d = lerEmailCampaignRanking(data);
  if (!d) throw painelError({});
  return d;
}

// Sino: notificações não lidas do workspace (leitura direta, colunas explícitas) e mark_notifications_read para marcar
// lida. A tabela não tem coluna de destino: a tela leva pelo kind (send_failed e wa_groups_truncated).
export type Notificacao = Pick<
  Tables["notifications"]["Row"],
  "id" | "kind" | "body" | "created_at"
>;
const NOTIFICACOES_FALLBACK =
  "Não foi possível carregar as notificações. Tente de novo em instantes.";
const NOTIFICACOES_ACAO = "Não foi possível concluir. Tente de novo em instantes.";

export async function listUnreadNotifications(workspaceId: string): Promise<Notificacao[]> {
  const { data, error } = await supabase
    .from("notifications")
    .select("id, kind, body, created_at")
    .eq("workspace_id", workspaceId)
    .is("read_at", null)
    .order("created_at", { ascending: false })
    .limit(100);
  if (error) {
    const code = error.code || null;
    throw new ApiError(code, (code && ERROR_MESSAGES[code]) || NOTIFICACOES_FALLBACK);
  }
  return data;
}

export async function markNotificationsRead(workspaceId: string, ids: string[]): Promise<void> {
  const { error } = await supabase.rpc("mark_notifications_read", {
    p_workspace_id: workspaceId,
    p_ids: ids,
  });
  if (error) {
    const code = error.code || null;
    if (code === "22023" && error.message) throw new ApiError(code, error.message);
    throw new ApiError(code, (code && ERROR_MESSAGES[code]) || NOTIFICACOES_ACAO);
  }
}

// Disparo avulso em grupo (B2, B4.2e, 03-FLUXO 8b): criar, listar, ler, pausar, retomar e cancelar, mais o Realtime da
// wa_group_broadcasts. Escrita só admin e editor (42501). Erros pelo código; 22023 com o texto do banco.
export type BroadcastStatus = "scheduled" | "sending" | "paused" | "done" | "failed" | "canceled";
export type BroadcastListItem =
  Database["manywolf"]["Functions"]["list_wa_group_broadcasts"]["Returns"][number];
export type BroadcastCursor = Pick<BroadcastListItem, "created_at" | "id">;
/** Linha do Realtime da wa_group_broadcasts (só as colunas que vierem no evento). */
export type BroadcastRow = Partial<Tables["wa_group_broadcasts"]["Row"]>;
export const BROADCASTS_PAGE_SIZE = 30;
const BROADCAST_FALLBACK = "Não foi possível concluir. Tente de novo em instantes.";

function broadcastError(error: PostgrestError): ApiError {
  const code = error.code || null;
  if (code === "22023" && error.message) return new ApiError(code, error.message);
  return new ApiError(code, (code && ERROR_MESSAGES[code]) || BROADCAST_FALLBACK);
}

// 30 por página, mais novos primeiro (created_at desc, id desc); pede um a mais só para saber se há próxima.
export async function listWaGroupBroadcasts(
  workspaceId: string,
  cursor: BroadcastCursor | null,
): Promise<{ items: BroadcastListItem[]; next: BroadcastCursor | null }> {
  const { data, error } = await supabase.rpc("list_wa_group_broadcasts", {
    p_workspace_id: workspaceId,
    p_limit: BROADCASTS_PAGE_SIZE + 1,
    ...(cursor ? { p_before_created_at: cursor.created_at, p_before_id: cursor.id } : {}),
  });
  if (error) throw broadcastError(error);
  const todos = data ?? [];
  const items = todos.slice(0, BROADCASTS_PAGE_SIZE);
  const ultimo = items[items.length - 1];
  return {
    items,
    next:
      todos.length > BROADCASTS_PAGE_SIZE && ultimo
        ? { created_at: ultimo.created_at, id: ultimo.id }
        : null,
  };
}

export type NovoDisparo = {
  workspaceId: string;
  waAccountId: string;
  groupIds: string[];
  scheduledAt: string;
  text: string;
  mentionAll: boolean;
  mediaAssetId: string | null;
  /** Enquete (B9b): vai sem texto e sem arquivo. */
  poll: { question: string; options: string[]; multi: boolean } | null;
};

/** Devolve o id do disparo criado. */
export async function createWaGroupBroadcast(d: NovoDisparo): Promise<string> {
  const { data, error } = await supabase.rpc("create_wa_group_broadcast", {
    p_workspace_id: d.workspaceId,
    p_wa_account_id: d.waAccountId,
    p_group_ids: d.groupIds,
    p_scheduled_at: d.scheduledAt,
    // Na enquete o texto vai nulo (contrato B9b). O gerador de tipos nunca marca argumento de função como anulável,
    // por isso o tipo diz string.
    p_text: (d.poll ? null : d.text) as string,
    p_mention_all: d.mentionAll,
    ...(d.mediaAssetId && !d.poll ? { p_media_asset_id: d.mediaAssetId } : {}),
    ...(d.poll
      ? {
          p_poll_question: d.poll.question,
          p_poll_options: d.poll.options,
          p_poll_multi: d.poll.multi,
        }
      : {}),
  });
  if (error) throw broadcastError(error);
  return data;
}

export type BroadcastPart = {
  part: string;
  status: string;
  error_code: string | null;
  sent_at: string | null;
};
export type BroadcastGroup = {
  group_id: string;
  subject: string | null;
  status: string;
  parts: BroadcastPart[];
};
export type BroadcastDetail = {
  id: string;
  wa_account_id: string;
  status: string;
  pause_reason: string | null;
  failed_reason: string | null;
  scheduled_at: string | null;
  started_at: string | null;
  finished_at: string | null;
  canceled_at: string | null;
  text: string | null;
  mention_all: boolean;
  media: { type: string | null; name: string | null; size_bytes: number | null } | null;
  group_count: number;
  groups: BroadcastGroup[];
  /** Enquete (B9b); null sem enquete. votos na ordem das opções; leitura "ativa" = votos lidos. */
  poll: {
    question: string;
    options: string[];
    multi: boolean;
    votos: { opcao: string; total: number }[];
    votantes: number | null;
    leitura: string | null;
  } | null;
};

const textoOuNulo = (v: unknown) => (typeof v === "string" ? v : null);
const objeto = (v: unknown) =>
  v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null;
const objetos = (v: unknown) =>
  Array.isArray(v) ? v.map(objeto).filter((x): x is Record<string, unknown> => x !== null) : [];

// get_wa_group_broadcast (B4.2e3) devolve Json: lido de forma defensiva, campo que não vier fica nulo ou vazio.
// O banco libera o disparo para quem é membro do workspace dele, não do workspace ativo: workspace_id diferente do
// ativo (ou ausente) vira P0002 "Não encontrado.", sem dado nenhum na tela.
export async function getWaGroupBroadcast(
  workspaceId: string,
  broadcastId: string,
): Promise<BroadcastDetail> {
  const { data, error } = await supabase.rpc("get_wa_group_broadcast", {
    p_broadcast_id: broadcastId,
  });
  if (error) throw broadcastError(error);
  const d = objeto(data) ?? {};
  if (d["workspace_id"] !== workspaceId) throw new ApiError("P0002", messageFor("P0002"));
  const m = objeto(d["media"]);
  return {
    id: textoOuNulo(d["id"]) ?? broadcastId,
    wa_account_id: textoOuNulo(d["wa_account_id"]) ?? "",
    status: textoOuNulo(d["status"]) ?? "",
    pause_reason: textoOuNulo(d["pause_reason"]),
    failed_reason: textoOuNulo(d["failed_reason"]),
    scheduled_at: textoOuNulo(d["scheduled_at"]),
    started_at: textoOuNulo(d["started_at"]),
    finished_at: textoOuNulo(d["finished_at"]),
    canceled_at: textoOuNulo(d["canceled_at"]),
    text: textoOuNulo(d["text"]),
    mention_all: d["mention_all"] === true,
    media: m
      ? {
          type: textoOuNulo(m["type"]),
          name: textoOuNulo(m["name"]),
          size_bytes: typeof m["size_bytes"] === "number" ? m["size_bytes"] : null,
        }
      : null,
    group_count: typeof d["group_count"] === "number" ? d["group_count"] : 0,
    poll: textoOuNulo(d["poll_question"])
      ? {
          question: textoOuNulo(d["poll_question"])!,
          options: Array.isArray(d["poll_options"])
            ? d["poll_options"].filter((o): o is string => typeof o === "string")
            : [],
          multi: d["poll_multi"] === true,
          votos: objetos(d["votos"]).map((v) => ({
            opcao: textoOuNulo(v["opcao"]) ?? "",
            total: typeof v["total"] === "number" ? v["total"] : 0,
          })),
          votantes: typeof d["votantes"] === "number" ? d["votantes"] : null,
          leitura: textoOuNulo(d["leitura"]),
        }
      : null,
    groups: objetos(d["groups"]).map((g) => ({
      group_id: textoOuNulo(g["group_id"]) ?? "",
      subject: textoOuNulo(g["subject"]),
      status: textoOuNulo(g["status"]) ?? "",
      parts: objetos(g["parts"]).map((p) => ({
        part: textoOuNulo(p["part"]) ?? "",
        status: textoOuNulo(p["status"]) ?? "",
        error_code: textoOuNulo(p["error_code"]),
        sent_at: textoOuNulo(p["sent_at"]),
      })),
    })),
  };
}

/** Pausar, retomar ou cancelar; devolve o status novo. */
export async function changeWaGroupBroadcast(
  acao: "pause" | "resume" | "cancel",
  broadcastId: string,
): Promise<string> {
  const args = { p_broadcast_id: broadcastId };
  const { data, error } =
    acao === "pause"
      ? await supabase.rpc("pause_wa_group_broadcast", args)
      : acao === "resume"
        ? await supabase.rpc("resume_wa_group_broadcast", args)
        : await supabase.rpc("cancel_wa_group_broadcast", args);
  if (error) throw broadcastError(error);
  return data;
}

/** Realtime da wa_group_broadcasts (INSERT e UPDATE do workspace; nunca DELETE nem "*"). Devolve como cancelar. */
export async function subscribeBroadcasts(
  workspaceId: string,
  onRow: (row: BroadcastRow) => void,
): Promise<() => void> {
  const { data } = await supabase.auth.getSession();
  const token = data.session?.access_token;
  if (!token) return () => {};
  await supabase.realtime.setAuth(token);
  const filter = `workspace_id=eq.${workspaceId}`;
  const linha = (p: { new: unknown }) => onRow((p.new ?? {}) as BroadcastRow);
  const channel = supabase
    .channel(`disparos-${workspaceId}-${crypto.randomUUID()}`)
    .on(
      "postgres_changes",
      { event: "INSERT", schema: "manywolf", table: "wa_group_broadcasts", filter },
      linha,
    )
    .on(
      "postgres_changes",
      { event: "UPDATE", schema: "manywolf", table: "wa_group_broadcasts", filter },
      linha,
    )
    .subscribe();
  return () => {
    void supabase.removeChannel(channel);
  };
}

// Mídia do disparo pela Edge mw-flow-asset (a mídia de grupo reaproveita flow_assets): reserve, envio pela URL
// assinada do bucket mw-flow-assets e confirm, tudo com o JWT do usuário. Limites do disparo: imagem PNG ou JPG até
// 8 MB; vídeo e áudio nos tipos da Edge até 16 MB. Erros da Edge vão com o texto que vier.
export const MEDIA_LIMITE = "A imagem pode ter até 8 MB; vídeo e áudio, até 16 MB.";
export type MediaKind = "image" | "video" | "audio";
const MEDIA_TIPOS: Record<string, { kind: MediaKind; max: number }> = {
  "image/png": { kind: "image", max: 8_000_000 },
  "image/jpeg": { kind: "image", max: 8_000_000 },
  "video/mp4": { kind: "video", max: 16_000_000 },
  "video/ogg": { kind: "video", max: 16_000_000 },
  "video/x-msvideo": { kind: "video", max: 16_000_000 },
  "video/quicktime": { kind: "video", max: 16_000_000 },
  "video/webm": { kind: "video", max: 16_000_000 },
  "audio/aac": { kind: "audio", max: 16_000_000 },
  "audio/mp4": { kind: "audio", max: 16_000_000 },
  "audio/x-m4a": { kind: "audio", max: 16_000_000 },
  "audio/wav": { kind: "audio", max: 16_000_000 },
  "audio/x-wav": { kind: "audio", max: 16_000_000 },
};
const UPLOAD_FALLBACK = "Não foi possível enviar o arquivo. Tente de novo em instantes.";

/** Tipo de mídia do disparo pelo arquivo; null = fora do tipo ou do tamanho (a tela mostra MEDIA_LIMITE). */
export function mediaKind(file: File): MediaKind | null {
  const t = MEDIA_TIPOS[file.type.toLowerCase()];
  return t && file.size >= 1 && file.size <= t.max ? t.kind : null;
}

async function assetAction(
  action: "reserve" | "confirm",
  workspaceId: string,
  body: Record<string, unknown>,
): Promise<Record<string, unknown>> {
  const { data, error } = await supabase.functions.invoke(
    `mw-flow-asset/${action}?workspace_id=${encodeURIComponent(workspaceId)}`,
    { body },
  );
  if (error) {
    const { status, body: corpo } = await edgeFailure(error);
    const msg =
      typeof corpo?.["error"] === "string" && corpo["error"].trim() ? corpo["error"] : null;
    throw new ApiError(status ? String(status) : null, msg ?? UPLOAD_FALLBACK);
  }
  return objeto(data) ?? {};
}

async function sha256Hex(file: File): Promise<string> {
  const hash = await crypto.subtle.digest("SHA-256", await file.arrayBuffer());
  return [...new Uint8Array(hash)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// PUT na URL assinada do Storage com XMLHttpRequest, para ter o progresso (o supabase-js não expõe).
function enviarAssinado(
  path: string,
  token: string,
  file: File,
  contentType: string,
  jwt: string,
  onProgress: (fracao: number) => void,
): Promise<void> {
  const caminho = path.split("/").filter(Boolean).map(encodeURIComponent).join("/");
  const url = `${SUPABASE_URL}/storage/v1/object/upload/sign/mw-flow-assets/${caminho}?token=${encodeURIComponent(token)}`;
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    xhr.open("PUT", url);
    xhr.setRequestHeader("apikey", SUPABASE_ANON_KEY);
    xhr.setRequestHeader("authorization", `Bearer ${jwt}`);
    xhr.setRequestHeader("content-type", contentType);
    xhr.setRequestHeader("x-upsert", "false");
    xhr.upload.onprogress = (e) => {
      if (e.lengthComputable) onProgress(e.loaded / e.total);
    };
    xhr.onload = () =>
      xhr.status >= 200 && xhr.status < 300
        ? resolve()
        : reject(new ApiError(String(xhr.status), UPLOAD_FALLBACK));
    xhr.onerror = () => reject(new ApiError(null, UPLOAD_FALLBACK));
    xhr.send(file);
  });
}

/** Envia a mídia e devolve o id do asset (p_media_asset_id). Confira o arquivo com mediaKind antes. */
export async function uploadBroadcastMedia(
  workspaceId: string,
  file: File,
  onProgress: (fracao: number) => void,
): Promise<string> {
  const kind = mediaKind(file);
  if (!kind) throw new ApiError(null, MEDIA_LIMITE);
  const { data: sessao } = await supabase.auth.getSession();
  const jwt = sessao.session?.access_token;
  if (!jwt) throw new ApiError("401", "Faça login para continuar.");
  const reserva = await assetAction("reserve", workspaceId, {
    kind,
    mime: file.type,
    size_bytes: file.size,
    sha256: await sha256Hex(file),
    original_name: file.name,
  });
  const id = textoOuNulo(objeto(reserva["asset"])?.["id"]);
  if (!id) throw new ApiError(null, UPLOAD_FALLBACK);
  // Arquivo igual já enviado antes: a Edge devolve upload null e não há o que mandar.
  const upload = objeto(reserva["upload"]);
  if (upload) {
    const path = textoOuNulo(upload["path"]);
    const token = textoOuNulo(upload["token"]);
    if (!path || !token) throw new ApiError(null, UPLOAD_FALLBACK);
    const tipo = textoOuNulo(upload["content_type"]) ?? file.type;
    await enviarAssinado(path, token, file, tipo, jwt, onProgress);
    await assetAction("confirm", workspaceId, { asset_id: id });
  }
  onProgress(1);
  return id;
}

// PDF do "Lançamento com IA" (B18c-2, Manywolf docs/recados-front.md:579): o mesmo caminho da mídia do disparo
// (mw-flow-asset: reserve, envio assinado e confirm), com kind "file" e application/pdf. A Edge aceita PDF maior; o
// lançamento aceita até 10 MB (o banco confere de novo).
export const PDF_LIMITE = "Escolha um PDF de até 10 MB.";
const PDF_MAX = 10_000_000;

export const pdfValido = (file: File) =>
  file.type === "application/pdf" && file.size >= 1 && file.size <= PDF_MAX;

/** Envia o PDF e devolve o id do asset (p_pdf_asset_id). Confira o arquivo com pdfValido antes. */
export async function uploadLaunchPdf(
  workspaceId: string,
  file: File,
  onProgress: (fracao: number) => void,
): Promise<string> {
  if (!pdfValido(file)) throw new ApiError(null, PDF_LIMITE);
  const { data: sessao } = await supabase.auth.getSession();
  const jwt = sessao.session?.access_token;
  if (!jwt) throw new ApiError("401", "Faça login para continuar.");
  const reserva = await assetAction("reserve", workspaceId, {
    kind: "file",
    mime: file.type,
    size_bytes: file.size,
    sha256: await sha256Hex(file),
    original_name: file.name,
  });
  const id = textoOuNulo(objeto(reserva["asset"])?.["id"]);
  if (!id) throw new ApiError(null, UPLOAD_FALLBACK);
  const upload = objeto(reserva["upload"]);
  if (upload) {
    const path = textoOuNulo(upload["path"]);
    const token = textoOuNulo(upload["token"]);
    if (!path || !token) throw new ApiError(null, UPLOAD_FALLBACK);
    const tipo = textoOuNulo(upload["content_type"]) ?? file.type;
    await enviarAssinado(path, token, file, tipo, jwt, onProgress);
    await assetAction("confirm", workspaceId, { asset_id: id });
  }
  onProgress(1);
  return id;
}

// UTM automática (B16 + B16b, Manywolf docs/recados-front.md:324-372; docs/lovable-prompts/utm-1.md): o padrão do
// workspace por canal (utm_settings_get e utm_settings_set, só admin grava), a prévia do link (utm_preview) e a troca por
// campanha (campaign_utm_set, admin e editor; e-mail só em rascunho). A troca salva fica na coluna utm da campanha.
// utm_settings_get e utm_preview são stable e vão por GET (leitura); a prévia do padrão do workspace (p_id nulo) vai por
// POST, porque no GET o supabase-js manda o nulo como o texto "null". Erros: 22023 com a frase do banco; P0002 com o
// texto padrão; 42501 com a frase do banco quando vier, senão o padrão.
export type CanalUtm = "whatsapp" | "email" | "instagram";
export type KindUtmCampanha = "wa_campaign" | "wa_broadcast" | "email_campaign";
export type UtmCanal = { source: string; medium: string };
export type UtmSettings = { enabled: boolean } & Record<CanalUtm, UtmCanal>;
/** A troca salva na campanha; null = segue o padrão do workspace. Nunca tem "id". */
export type UtmTroca = {
  enabled?: boolean;
  source?: string;
  medium?: string;
  campaign?: string;
  content?: string;
};
export const CANAIS_UTM: CanalUtm[] = ["whatsapp", "email", "instagram"];
const UTM_FALLBACK = "Não foi possível concluir agora. Tente de novo em instantes.";

function utmError(error: PostgrestError, fallback = UTM_FALLBACK): ApiError {
  const code = error.code || null;
  const msg = error.message?.trim();
  if ((code === "22023" || code === "42501") && msg) return new ApiError(code, msg);
  return new ApiError(code, (code && ERROR_MESSAGES[code]) || fallback);
}

function lerUtmSettings(v: unknown): UtmSettings {
  const o = objeto(v) ?? {};
  const canal = (c: CanalUtm): UtmCanal => {
    const x = objeto(o[c]);
    return { source: textoOuNulo(x?.["source"]) ?? "", medium: textoOuNulo(x?.["medium"]) ?? "" };
  };
  return {
    enabled: o["enabled"] !== false,
    whatsapp: canal("whatsapp"),
    email: canal("email"),
    instagram: canal("instagram"),
  };
}

function lerUtmTroca(v: unknown): UtmTroca | null {
  const o = objeto(v);
  if (!o) return null;
  const t: UtmTroca = {};
  if (typeof o["enabled"] === "boolean") t.enabled = o["enabled"];
  for (const k of ["source", "medium", "campaign", "content"] as const) {
    const s = textoOuNulo(o[k]);
    if (s !== null) t[k] = s;
  }
  return t;
}

export async function utmSettingsGet(workspaceId: string): Promise<UtmSettings> {
  const { data, error } = await supabase.rpc(
    "utm_settings_get",
    { p_workspace_id: workspaceId },
    { get: true },
  );
  if (error) throw utmError(error, FALLBACK_MESSAGE);
  return lerUtmSettings(data);
}

/** Manda só o que mudou; devolve o padrão inteiro, já salvo. */
export async function utmSettingsSet(
  workspaceId: string,
  mudancas: Partial<UtmSettings>,
): Promise<UtmSettings> {
  const { data, error } = await supabase.rpc("utm_settings_set", {
    p_workspace_id: workspaceId,
    p_settings: mudancas,
  });
  if (error) throw utmError(error);
  return lerUtmSettings(data);
}

/** O link como vai sair. Padrão do workspace: kind do canal e id null (sem utm_id); campanha: o kind e o id. */
export async function utmPreview(
  workspaceId: string,
  kind: CanalUtm | KindUtmCampanha,
  id: string | null,
  url: string,
): Promise<string> {
  const args = {
    p_workspace_id: workspaceId,
    p_kind: kind,
    // O types.ts tipa como string; o padrão do workspace manda null.
    p_id: id as string,
    p_url: url,
  };
  const { data, error } =
    id === null
      ? await supabase.rpc("utm_preview", args)
      : await supabase.rpc("utm_preview", args, { get: true });
  if (error) throw utmError(error, FALLBACK_MESSAGE);
  return data;
}

/** A troca salva na campanha (coluna utm); null = segue o padrão do workspace. */
export async function getCampaignUtm(kind: KindUtmCampanha, id: string): Promise<UtmTroca | null> {
  const tabela =
    kind === "wa_campaign"
      ? "wa_group_campaigns"
      : kind === "wa_broadcast"
        ? "wa_group_broadcasts"
        : "email_campaigns";
  const { data, error } = await supabase.from(tabela).select("id, utm").eq("id", id).maybeSingle();
  if (error) throw utmError(error, FALLBACK_MESSAGE);
  return lerUtmTroca(data?.utm);
}

/** Salva só o que mudou; null volta ao padrão do workspace. Devolve a troca salva. */
export async function campaignUtmSet(
  kind: KindUtmCampanha,
  id: string,
  utm: UtmTroca | null,
): Promise<UtmTroca | null> {
  const { data, error } = await supabase.rpc("campaign_utm_set", {
    p_kind: kind,
    p_id: id,
    p_utm: utm,
  });
  if (error) throw utmError(error);
  return lerUtmTroca(objeto(data)?.["override"]);
}

// Templates de e-mail (B5.3c, 03-FLUXO 9): leitura direta de email_templates, com colunas explícitas e o workspace (a
// policy já esconde os arquivados, e authenticated não lê deleted_at, created_by nem updated_by: b5_3b2). Gravação só
// pela Edge mw-email-template (save e preview) e envio de teste pela mw-email-send-test, as duas com o JWT do usuário.
// B15: o caminho da v1 é o HTML pronto (kind "html", o source é o HTML); os modelos antigos em MJML (kind "blocks")
// só são lidos.
export type EmailTemplateItem = Pick<
  Tables["email_templates"]["Row"],
  "id" | "name" | "kind" | "html" | "revision" | "updated_at"
>;
export type EmailTemplate = Pick<
  Tables["email_templates"]["Row"],
  "id" | "name" | "kind" | "source" | "html" | "revision" | "updated_at"
>;
/** Erro do save; revision vem no 409 (a revisão atual no banco). */
export type TemplateError = ApiError & { revision: number | null };
const TEMPLATE_FALLBACK = "Não foi possível concluir agora. Tente de novo em instantes.";
const TEMPLATE_LOAD_FALLBACK = "Não foi possível carregar. Tente de novo em instantes.";

export async function listEmailTemplates(workspaceId: string): Promise<EmailTemplateItem[]> {
  const { data, error } = await supabase
    .from("email_templates")
    .select("id, name, kind, html, revision, updated_at")
    .eq("workspace_id", workspaceId)
    .order("updated_at", { ascending: false });
  if (error) {
    const code = error.code || null;
    throw new ApiError(code, (code && ERROR_MESSAGES[code]) || TEMPLATE_LOAD_FALLBACK);
  }
  return data;
}

/** Apaga (arquiva) o modelo (B29; Manywolf docs/lovable-prompts/email-6.md). true apagou; false já estava apagado
 *  (sucesso também). 22023 (modelo numa campanha que ainda vai sair) e 42501 com a frase do banco; P0002 "Não
 *  encontrado.". Some da lista porque a leitura da tabela só traz deleted_at nulo. */
export async function archiveEmailTemplate(templateId: string): Promise<boolean> {
  const { data, error } = await supabase.rpc("email_template_archive", { p_id: templateId });
  if (error) {
    const code = error.code || null;
    if ((code === "22023" || code === "42501") && error.message) {
      throw new ApiError(code, error.message);
    }
    throw new ApiError(code, messageFor(code));
  }
  return data === true;
}

/** O que saiu numa campanha de e-mail já agendada (B29; email-6.md, PASSO 1b): assunto, pré-cabeçalho e o HTML do envio,
 *  legível mesmo com o modelo apagado. A RPC é stable: vai por GET. P0002 (rascunho, sem envio): "Não encontrado.";
 *  22023 e 42501 com a frase do banco. */
export type ConteudoCampanhaEmail = {
  subject: string | null;
  preheader: string | null;
  html: string | null;
};
export async function getEmailCampaignContent(campaignId: string): Promise<ConteudoCampanhaEmail> {
  const { data, error } = await supabase.rpc(
    "email_campaign_content",
    { p_id: campaignId },
    { get: true },
  );
  if (error) {
    const code = error.code || null;
    if ((code === "22023" || code === "42501") && error.message) {
      throw new ApiError(code, error.message);
    }
    throw new ApiError(code, messageFor(code));
  }
  const o = objeto(data);
  return {
    subject: textoOuNulo(o?.["subject"]),
    preheader: textoOuNulo(o?.["preheader"]),
    html: textoOuNulo(o?.["html"]),
  };
}

/** null quando o template não existe no workspace ativo (ou foi apagado). */
export async function getEmailTemplate(
  workspaceId: string,
  templateId: string,
): Promise<EmailTemplate | null> {
  const { data, error } = await supabase
    .from("email_templates")
    .select("id, name, kind, source, html, revision, updated_at")
    .eq("workspace_id", workspaceId)
    .eq("id", templateId)
    .maybeSingle();
  if (error) {
    const code = error.code || null;
    if (code === "22P02") return null;
    throw new ApiError(code, (code && ERROR_MESSAGES[code]) || TEMPLATE_LOAD_FALLBACK);
  }
  return data;
}

export type SaveTemplateInput = {
  id: string | null;
  revision: number | null;
  name: string;
  kind: "html" | "blocks";
  source: string;
};

/** Os avisos do HTML pronto (B15, Manywolf docs/lovable-prompts/email-1.md:52-56; B34, recados-front.md:785-805:
 *  image_heavy e no_links, só no Salvar; B35, recados-front.md:803-815: outer_bg_removed, só no Salvar); outro tipo
 *  fica de fora. */
export type TemplateWarning =
  | { type: "image_skipped"; src: string; motivo: string }
  | { type: "image_heavy"; src: string; kb: number | null; motivo: string }
  | { type: "no_links"; motivo: string }
  | { type: "outer_bg_removed"; motivo: string }
  | { type: "removed"; item: string; count: number; motivo: string }
  | { type: "image_external"; url: string }
  | { type: "gmail_clip"; bytes: number };

const TEMPLATE_413 = "O modelo pode ter até 256 KB.";

function templateWarnings(data: unknown): TemplateWarning[] {
  const lista = objeto(data)?.["warnings"];
  if (!Array.isArray(lista)) return [];
  return lista.flatMap((w): TemplateWarning[] => {
    const o = objeto(w);
    const motivo = textoOuNulo(o?.["motivo"]) ?? "";
    if (o?.["type"] === "image_skipped") {
      return [{ type: "image_skipped", src: textoOuNulo(o["src"]) ?? "", motivo }];
    }
    if (o?.["type"] === "image_heavy") {
      const kb = typeof o["kb"] === "number" && Number.isFinite(o["kb"]) ? o["kb"] : null;
      return [{ type: "image_heavy", src: textoOuNulo(o["src"]) ?? "", kb, motivo }];
    }
    if (o?.["type"] === "no_links") return motivo ? [{ type: "no_links", motivo }] : [];
    if (o?.["type"] === "outer_bg_removed") {
      return motivo ? [{ type: "outer_bg_removed", motivo }] : [];
    }
    if (o?.["type"] === "removed") {
      const count = typeof o["count"] === "number" ? o["count"] : 1;
      return [{ type: "removed", item: textoOuNulo(o["item"]) ?? "", count, motivo }];
    }
    if (o?.["type"] === "image_external") {
      const url = textoOuNulo(o["url"]);
      return url ? [{ type: "image_external", url }] : [];
    }
    if (o?.["type"] === "gmail_clip") {
      const bytes = o["bytes"];
      return typeof bytes === "number" && Number.isFinite(bytes)
        ? [{ type: "gmail_clip", bytes }]
        : [];
    }
    return [];
  });
}

// Erros do save e da prévia: 413 e 404 com o texto da tela; o resto com o "error" que vier da Edge (o 409 leva a
// revision atual).
async function templateError(error: unknown): Promise<TemplateError> {
  const { status, body } = await edgeFailure(error);
  const texto = typeof body?.["error"] === "string" && body["error"].trim() ? body["error"] : null;
  const linha = typeof body?.["line"] === "number" ? body["line"] : null;
  const revisao = typeof body?.["revision"] === "number" ? body["revision"] : null;
  // 422 da validação traz a linha quando sabe.
  const msg =
    status === 413
      ? TEMPLATE_413
      : status === 404
        ? messageFor("P0002")
        : texto && linha !== null
          ? `${texto} (linha ${linha})`
          : texto;
  return Object.assign(new ApiError(status ? String(status) : null, msg ?? TEMPLATE_FALLBACK), {
    revision: revisao,
  }) as TemplateError;
}

/** Salva o modelo; devolve o id, a revisão nova e os avisos. Erros pelo templateError. */
export async function saveEmailTemplate(
  workspaceId: string,
  t: SaveTemplateInput,
): Promise<{ id: string; revision: number; warnings: TemplateWarning[] }> {
  const { data, error } = await supabase.functions.invoke(
    `mw-email-template/save?workspace_id=${encodeURIComponent(workspaceId)}`,
    {
      body: {
        ...(t.id ? { id: t.id, revision: t.revision } : {}),
        name: t.name,
        kind: t.kind,
        source: t.source,
      },
    },
  );
  if (error) throw await templateError(error);
  const t2 = objeto(objeto(data)?.["template"]);
  const id = textoOuNulo(t2?.["id"]);
  const revision = typeof t2?.["revision"] === "number" ? t2["revision"] : null;
  if (!id || revision === null) throw new ApiError(null, TEMPLATE_FALLBACK);
  return { id, revision, warnings: templateWarnings(data) };
}

/** Prévia do HTML pronto: não busca nem grava imagem; devolve o HTML como vai sair. */
export async function previewEmailTemplate(
  workspaceId: string,
  source: string,
): Promise<{ html: string; warnings: TemplateWarning[] }> {
  const { data, error } = await supabase.functions.invoke(
    `mw-email-template/preview?workspace_id=${encodeURIComponent(workspaceId)}`,
    { body: { kind: "html", source } },
  );
  if (error) throw await templateError(error);
  const html = objeto(data)?.["html"];
  if (typeof html !== "string") throw new ApiError(null, TEMPLATE_FALLBACK);
  return { html, warnings: templateWarnings(data) };
}

// Edição sem código (B26a; Manywolf docs/lovable-prompts/email-2.md): a Edge lista os textos, botões e imagens do modelo
// SALVO (ids t1, b1, i1... valem para aquela revisão), troca texto e link pelos ids com a revisão (409 se outra pessoa
// salvou) e marca cada editável na prévia com a classe mw-e-<id>. Erros pelo templateError (413 e 404 com o texto da
// tela; 422, 400 e 403 com o "error" da Edge).
export type TemplateEditavel = {
  id: string;
  tipo: "texto" | "botao" | "imagem";
  texto: string | null;
  link: string | null;
  src: string | null;
};
export type AvisoEditavel =
  | { type: "link_truncated"; id: string; link: string }
  | { type: "image_truncated"; id: string; src: string }
  | { type: "image_not_ours"; id: string; src: string }
  | { type: "button_no_link"; id: string; rotulo: string };
export type Editaveis = { revision: number; items: TemplateEditavel[]; warnings: AvisoEditavel[] };

function lerEditaveis(v: unknown, revision: number): Editaveis {
  const o = objeto(v);
  const items = objetos(o?.["items"]).flatMap((i): TemplateEditavel[] => {
    const id = textoOuNulo(i["id"]);
    const tipo = i["tipo"];
    if (!id || (tipo !== "texto" && tipo !== "botao" && tipo !== "imagem")) return [];
    return [
      {
        id,
        tipo,
        texto: textoOuNulo(i["texto"]),
        link: textoOuNulo(i["link"]),
        src: textoOuNulo(i["src"]),
      },
    ];
  });
  const warnings = objetos(o?.["warnings"]).flatMap((w): AvisoEditavel[] => {
    const id = textoOuNulo(w["id"]) ?? "";
    if (w["type"] === "link_truncated")
      return [{ type: w["type"], id, link: textoOuNulo(w["link"]) ?? "" }];
    if (w["type"] === "image_truncated" || w["type"] === "image_not_ours") {
      return [{ type: w["type"], id, src: textoOuNulo(w["src"]) ?? "" }];
    }
    if (w["type"] === "button_no_link") {
      return [{ type: w["type"], id, rotulo: textoOuNulo(w["rotulo"]) ?? "" }];
    }
    return [];
  });
  return { revision, items, warnings };
}

export async function listTemplateEditables(
  workspaceId: string,
  templateId: string,
): Promise<Editaveis> {
  const { data, error } = await supabase.functions.invoke(
    `mw-email-template/editaveis?workspace_id=${encodeURIComponent(workspaceId)}`,
    { body: { template_id: templateId } },
  );
  if (error) throw await templateError(error);
  const revision = objeto(data)?.["revision"];
  if (typeof revision !== "number") throw new ApiError(null, TEMPLATE_FALLBACK);
  return lerEditaveis(data, revision);
}

/** Troca texto e link pelos ids com a revisão lida; devolve a revisão nova e os editáveis dela. B26f (email-7.md):
 *  todo texto aceita link; link null tira o link de um texto que tem (422 "Este item não tem link." se não tiver). */
export async function editTemplate(
  workspaceId: string,
  templateId: string,
  revision: number,
  edits: { id: string; texto?: string; link?: string | null }[],
): Promise<Editaveis> {
  const { data, error } = await supabase.functions.invoke(
    `mw-email-template/edit?workspace_id=${encodeURIComponent(workspaceId)}`,
    { body: { template_id: templateId, revision, edits } },
  );
  if (error) throw await templateError(error);
  const nova = objeto(objeto(data)?.["template"])?.["revision"];
  if (typeof nova !== "number") throw new ApiError(null, TEMPLATE_FALLBACK);
  return lerEditaveis(objeto(data)?.["editaveis"], nova);
}

/** Prévia do modelo salvo com a classe mw-e-<id> em cada editável (nada é gravado). */
export async function previewTemplateMarcado(
  workspaceId: string,
  templateId: string,
): Promise<string> {
  const { data, error } = await supabase.functions.invoke(
    `mw-email-template/preview?workspace_id=${encodeURIComponent(workspaceId)}`,
    { body: { template_id: templateId, marcar: true } },
  );
  if (error) throw await templateError(error);
  const html = objeto(data)?.["html"];
  if (typeof html !== "string") throw new ApiError(null, TEMPLATE_FALLBACK);
  return html;
}

// Envio de teste (B36, Manywolf docs/recados-front.md:818-843): { template_id, emails } (o modelo SALVO) ou
// { campaign_id, emails } (o rascunho salvo da campanha), de 1 a 5 endereços. 200: { enviados, pulados: [{ email,
// motivo }] }. Todo erro (400, 403, 404, 429, 502) com o texto que vier da Edge; sem texto, o padrão.
export type AlvoTeste = { templateId: string } | { campaignId: string };
export type ResultadoTeste = { enviados: number; pulados: { email: string; motivo: string }[] };
export async function sendEmailTest(alvo: AlvoTeste, emails: string[]): Promise<ResultadoTeste> {
  const { data, error } = await supabase.functions.invoke("mw-email-send-test", {
    body:
      "templateId" in alvo
        ? { template_id: alvo.templateId, emails }
        : { campaign_id: alvo.campaignId, emails },
  });
  if (error) {
    const { status, body } = await edgeFailure(error);
    const texto =
      typeof body?.["error"] === "string" && body["error"].trim() ? body["error"] : null;
    throw new ApiError(status ? String(status) : null, texto ?? TEMPLATE_FALLBACK);
  }
  const o = objeto(data);
  const enviados = o?.["enviados"];
  return {
    enviados: typeof enviados === "number" ? enviados : 0,
    pulados: objetos(o?.["pulados"]).flatMap((p) => {
      const email = textoOuNulo(p["email"]);
      const motivo = textoOuNulo(p["motivo"]);
      return email && motivo ? [{ email, motivo }] : [];
    }),
  };
}

// Importar do Figma (B4, 03-FLUXO 9): request_figma_import cria a importação (admin e editor) e a Edge mw-email-figma
// processa, com o JWT do usuário. A tela acompanha lendo email_template_imports com colunas explícitas e o workspace.
export type CamadaImagem = { id: string; nome: string; motivo: string };
export type FigmaImport = {
  status: string;
  templateId: string | null;
  camadas: CamadaImagem[];
  erro: string | null;
};
const FIGMA_FALLBACK = "Não foi possível importar agora. Tente de novo em instantes.";

/** Devolve o id da importação. P0002 e 42501 pelo código; 22023 (link) e 53400 (limite) com o texto do banco. */
export async function requestFigmaImport(workspaceId: string, figmaUrl: string): Promise<string> {
  const { data, error } = await supabase.rpc("request_figma_import", {
    p_workspace_id: workspaceId,
    p_figma_url: figmaUrl,
  });
  if (error) {
    const code = error.code || null;
    if ((code === "22023" || code === "53400") && error.message) {
      throw new ApiError(code, error.message);
    }
    throw new ApiError(code, (code && ERROR_MESSAGES[code]) || FIGMA_FALLBACK);
  }
  return data;
}

/** Pede o processamento sem esperar: a tela não depende da resposta (200 ou 202), só da leitura da importação. */
export function startFigmaImport(importId: string): void {
  void supabase.functions.invoke("mw-email-figma", { body: { import_id: importId } });
}

/** null quando a importação não é deste workspace. */
export async function getFigmaImport(
  workspaceId: string,
  importId: string,
): Promise<FigmaImport | null> {
  const { data, error } = await supabase
    .from("email_template_imports")
    .select("status, template_id, fallback_layers, error_message")
    .eq("workspace_id", workspaceId)
    .eq("id", importId)
    .maybeSingle();
  if (error) {
    const code = error.code || null;
    throw new ApiError(code, (code && ERROR_MESSAGES[code]) || TEMPLATE_LOAD_FALLBACK);
  }
  if (!data) return null;
  return {
    status: data.status,
    templateId: data.template_id,
    camadas: objetos(data.fallback_layers).map((c) => ({
      id: textoOuNulo(c["id"]) ?? "",
      nome: textoOuNulo(c["nome"]) ?? "",
      motivo: textoOuNulo(c["motivo"]) ?? "",
    })),
    erro: data.error_message ?? (data.status === "failed" ? FIGMA_FALLBACK : null),
  };
}

// Campanhas de e-mail (B5.4a, B5.4a2, B3, 03-FLUXO 10): lista e detalhe lidos de email_campaigns (colunas explícitas e
// o workspace); criar e agendar pelas RPCs email_campaign_save e email_campaign_schedule (admin e editor); contagem
// pela email_campaign_estimate e relatório pela email_campaign_report (todo membro). Conflito de revisão: PT409.
export type EmailCampaignItem = Pick<
  Tables["email_campaigns"]["Row"],
  "id" | "name" | "status" | "pause_reason" | "scheduled_at" | "created_at" | "revision"
>;
export type EmailCampaign = Pick<
  Tables["email_campaigns"]["Row"],
  | "id"
  | "name"
  | "status"
  | "pause_reason"
  | "scheduled_at"
  | "started_at"
  | "finished_at"
  | "created_at"
  | "subject"
  | "preheader"
  | "revision"
  | "template_id"
  | "tag_any"
>;
export type EmailCampaignCursor = Pick<EmailCampaignItem, "created_at" | "id">;
export const EMAIL_CAMPAIGNS_PAGE_SIZE = 30;
const CAMPANHA_FALLBACK = "Não foi possível concluir. Tente de novo em instantes.";

// 22023 e o conflito de revisão (PT409) com o texto do banco; P0002 e 42501 pelo código.
function campanhaError(error: PostgrestError, fallback = CAMPANHA_FALLBACK): ApiError {
  const code = error.code || null;
  if ((code === "22023" || code === "PT409") && error.message) {
    return new ApiError(code, error.message);
  }
  return new ApiError(code, (code && ERROR_MESSAGES[code]) || fallback);
}

// 30 por página, mais novas primeiro (created_at desc, id desc); pede uma a mais só para saber se há próxima.
export async function listEmailCampaigns(
  workspaceId: string,
  cursor: EmailCampaignCursor | null,
): Promise<{ items: EmailCampaignItem[]; next: EmailCampaignCursor | null }> {
  let q = supabase
    .from("email_campaigns")
    .select("id, name, status, pause_reason, scheduled_at, created_at, revision")
    .eq("workspace_id", workspaceId);
  if (cursor) {
    q = q.or(
      `created_at.lt."${cursor.created_at}",and(created_at.eq."${cursor.created_at}",id.lt.${cursor.id})`,
    );
  }
  const { data, error } = await q
    .order("created_at", { ascending: false })
    .order("id", { ascending: false })
    .limit(EMAIL_CAMPAIGNS_PAGE_SIZE + 1);
  if (error) throw campanhaError(error, TEMPLATE_LOAD_FALLBACK);
  const items = data.slice(0, EMAIL_CAMPAIGNS_PAGE_SIZE);
  const ultimo = items[items.length - 1];
  return {
    items,
    next:
      data.length > EMAIL_CAMPAIGNS_PAGE_SIZE && ultimo
        ? { created_at: ultimo.created_at, id: ultimo.id }
        : null,
  };
}

/** null quando a campanha não existe no workspace ativo. */
export async function getEmailCampaign(
  workspaceId: string,
  id: string,
): Promise<EmailCampaign | null> {
  const { data, error } = await supabase
    .from("email_campaigns")
    .select(
      "id, name, status, pause_reason, scheduled_at, started_at, finished_at, created_at, subject, preheader, revision, template_id, tag_any",
    )
    .eq("workspace_id", workspaceId)
    .eq("id", id)
    .maybeSingle();
  if (error) {
    if (error.code === "22P02") return null;
    throw campanhaError(error, TEMPLATE_LOAD_FALLBACK);
  }
  return data;
}

export type EstimativaCampanha = {
  elegiveis: number;
  semConsentimento: number;
  bloqueados: number;
  aRevisar: number;
  // B30: e-mail de teste ou de domínio reservado; o envio pula.
  invalidos: number;
};

// Audiência só de e-mail (B28, email-4): as tags com pelo menos 1 contato que receberia o e-mail (a regra do público da
// campanha), com a contagem, pelo nome. Admin e editor; 22023 e 42501 com a frase do banco, P0002 "Não encontrado.".
export type EmailAudienceTag = { id: string; name: string; contatos: number };

function audienciaEmailError(error: PostgrestError): ApiError {
  const code = error.code || null;
  if (
    (code === "22023" || code === "42501" || code === "PT409") &&
    error.message &&
    !/permission denied/i.test(error.message)
  ) {
    return new ApiError(code, error.message);
  }
  return new ApiError(
    code,
    (code && ERROR_MESSAGES[code]) ||
      "Não foi possível concluir agora. Tente de novo em instantes.",
  );
}

export async function listEmailAudienceTags(workspaceId: string): Promise<EmailAudienceTag[]> {
  const { data, error } = await supabase.rpc(
    "email_audience_tags",
    { p_workspace_id: workspaceId },
    { get: true },
  );
  if (error) throw audienciaEmailError(error);
  return objetos(data).flatMap((t) => {
    const id = textoOuNulo(t["id"]);
    const name = textoOuNulo(t["name"]);
    const contatos = typeof t["contatos"] === "number" ? t["contatos"] : null;
    return id && name && contatos !== null ? [{ id, name, contatos }] : [];
  });
}

/** Contagem da audiência pelas tags (qualquer uma delas); sem tag nenhuma vazia, sem exclusão. */
export async function estimateEmailCampaign(
  workspaceId: string,
  tagAny: string[],
): Promise<EstimativaCampanha> {
  const { data, error } = await supabase.rpc("email_campaign_estimate", {
    p_workspace_id: workspaceId,
    p_tag_any: tagAny,
    p_tag_none: [],
  });
  if (error) throw campanhaError(error, TEMPLATE_LOAD_FALLBACK);
  const o = objeto(data);
  const n = (k: string) => (typeof o?.[k] === "number" ? (o[k] as number) : 0);
  return {
    elegiveis: n("elegiveis"),
    semConsentimento: n("sem_consentimento"),
    bloqueados: n("bloqueados"),
    aRevisar: n("a_revisar"),
    invalidos: n("invalidos"),
  };
}

export type CampanhaParaSalvar = {
  id: string | null;
  revision: number | null;
  name: string;
  templateId: string;
  subject: string;
  preheader: string;
  tagAny: string[];
};

/** Cria (id nulo) ou atualiza o rascunho; devolve o id e a revisão nova. */
export async function saveEmailCampaign(
  workspaceId: string,
  c: CampanhaParaSalvar,
): Promise<{ id: string; revision: number }> {
  const { data, error } = await supabase.rpc("email_campaign_save", {
    p_workspace_id: workspaceId,
    // Campanha nova: id e revisão nulos. Remetente: from_local vazio (o banco usa contato) e reply_to nulo. O
    // gerador de tipos nunca marca argumento de função como anulável, por isso o tipo diz string e number.
    p_id: c.id as string,
    p_revision: c.revision as number,
    p_name: c.name,
    p_template_id: c.templateId,
    p_subject: c.subject,
    p_preheader: c.preheader,
    p_from_local: "",
    p_reply_to: null as unknown as string,
    p_tag_any: c.tagAny,
    p_tag_none: [],
  });
  if (error) throw campanhaError(error);
  const o = objeto(data);
  const id = textoOuNulo(o?.["id"]);
  const revision = typeof o?.["revision"] === "number" ? o["revision"] : null;
  if (!id || revision === null) throw new ApiError(null, CAMPANHA_FALLBACK);
  return { id, revision };
}

// Apagar o rascunho (B33; Manywolf docs/recados-front.md, bloco 25): email_campaign_delete(p_id, p_revision) → true. Só
// rascunho, admin e editor, com a revisão de agora; a campanha some da lista e do detalhe. Erros com a frase do banco
// como vem: P0002 "Campanha não encontrada.", 42501 "Só admin e editor podem criar e enviar campanhas.", PT409 "Esta
// campanha já começou e não pode ser editada." e PT409 "A campanha foi alterada por outra pessoa. Recarregue.".
const ERROS_APAGAR_CAMPANHA = new Set(["P0002", "42501", "PT409", "22023"]);

export async function deleteEmailCampaign(id: string, revision: number): Promise<void> {
  const { data, error } = await supabase.rpc("email_campaign_delete", {
    p_id: id,
    p_revision: revision,
  });
  if (error) {
    const code = error.code || null;
    if (code && ERROS_APAGAR_CAMPANHA.has(code) && error.message)
      throw new ApiError(code, error.message);
    throw campanhaError(error);
  }
  if (data !== true) throw new ApiError(null, CAMPANHA_FALLBACK);
}

/** Agenda no horário local (AAAA-MM-DDTHH:mm:ss) do fuso; devolve a revisão nova. */
export async function scheduleEmailCampaign(
  id: string,
  revision: number,
  local: string,
  timeZone: string,
): Promise<{ revision: number }> {
  const { data, error } = await supabase.rpc("email_campaign_schedule", {
    p_id: id,
    p_revision: revision,
    p_local: local,
    p_timezone: timeZone,
  });
  if (error) throw campanhaError(error);
  const o = objeto(data);
  const nova = typeof o?.["revision"] === "number" ? o["revision"] : null;
  if (nova === null) throw new ApiError(null, CAMPANHA_FALLBACK);
  return { revision: nova };
}

// Listas na campanha de e-mail (B31, Manywolf docs/lovable-prompts/email-8.md Parte 2). Apagar a lista é a delete_tag
// (sai só a tag; os contatos ficam); quem vai receber e os tirados por você. 22023, 42501 e PT409 com a frase do banco;
// P0002 "Não encontrado.".

/** Apaga a tag da lista na audiência da campanha (admin e editor; a regra está na delete_tag). */
export async function deleteEmailListTag(tagId: string): Promise<void> {
  const { error } = await supabase.rpc("delete_tag", { p_tag_id: tagId });
  if (error) throw audienciaEmailError(error);
}

export type DestinatarioEmail = { contact_id: string; nome: string | null; email: string };
export const DESTINATARIOS_PAGE_SIZE = 50;
export const DESTINATARIOS_BUSCA_MAX = 100;

const destinatarios = (v: unknown): DestinatarioEmail[] =>
  objetos(v).flatMap((c) => {
    const contact_id = textoOuNulo(c["contact_id"]);
    const email = textoOuNulo(c["email"]);
    return contact_id && email ? [{ contact_id, nome: textoOuNulo(c["nome"]), email }] : [];
  });

/** Quem receberia pelas tags (e-mail válido, autorizado, fora do bloqueio), 50 por página pelo cursor "proximo";
 *  a busca acha no nome e no e-mail, sem caixa. */
export async function listEmailAudienceContacts(
  workspaceId: string,
  tagAny: string[],
  busca: string,
  after: string | null,
  limite = DESTINATARIOS_PAGE_SIZE,
): Promise<{ contatos: DestinatarioEmail[]; total: number; proximo: string | null }> {
  const termo = busca.trim().slice(0, DESTINATARIOS_BUSCA_MAX);
  const { data, error } = await supabase.rpc("email_campaign_audience_list", {
    p_workspace_id: workspaceId,
    p_tag_any: tagAny,
    p_tag_none: [],
    p_limit: limite,
    ...(termo ? { p_search: termo } : {}),
    ...(after ? { p_after: after } : {}),
  });
  if (error) throw audienciaEmailError(error);
  const o = objeto(data);
  return {
    contatos: destinatarios(o?.["contatos"]),
    total: typeof o?.["total"] === "number" ? o["total"] : 0,
    proximo: textoOuNulo(o?.["proximo"]),
  };
}

/** Troca os tirados do rascunho (vazio limpa); agendada ou revisão velha, o PT409 do banco. Desde a auditoria de
 *  15/11 (20270172120000) a revisão da campanha sobe e volta em `revision`; null = o banco não devolveu (revisão igual). */
export async function setEmailCampaignExclusions(
  campaignId: string,
  revision: number,
  contactIds: string[],
): Promise<{ excluidos: number; revision: number | null }> {
  const { data, error } = await supabase.rpc("email_campaign_exclusions_set", {
    p_campaign_id: campaignId,
    p_revision: revision,
    p_contact_ids: contactIds,
  });
  if (error) throw audienciaEmailError(error);
  const o = objeto(data);
  const n = o?.["excluidos"];
  return {
    excluidos: typeof n === "number" ? n : 0,
    revision: typeof o?.["revision"] === "number" ? o["revision"] : null,
  };
}

/** Os tirados da campanha, com nome e e-mail (todo membro lê). */
export async function getEmailCampaignExclusions(campaignId: string): Promise<DestinatarioEmail[]> {
  const { data, error } = await supabase.rpc("email_campaign_exclusions_get", {
    p_campaign_id: campaignId,
  });
  if (error) throw audienciaEmailError(error);
  return destinatarios(objeto(data)?.["excluidos"]);
}

// Estado do envio de e-mail do workspace (B23, Manywolf docs/recados-front.md:562): email_send_status, todo membro
// lê. motivo: em_liberacao, freio ou reputacao (null quando liberado); teto_hoje e usado_hoje vêm nulos em
// em_liberacao e freio. A liberação é da Wolf e não tem tela.
export type EmailSendStatus = {
  liberado: boolean;
  tetoHoje: number | null;
  usadoHoje: number | null;
  motivo: string | null;
};

export async function emailSendStatus(workspaceId: string): Promise<EmailSendStatus> {
  const { data, error } = await supabase.rpc("email_send_status", {
    p_workspace_id: workspaceId,
  });
  // B42: empresa arquivada vem com o hint workspace_archived (a faixa e o cartão mostram o texto).
  if (error) throw erroComHint(error) ?? campanhaError(error, TEMPLATE_LOAD_FALLBACK);
  const o = objeto(data);
  if (!o || typeof o["liberado"] !== "boolean") throw new ApiError(null, TEMPLATE_LOAD_FALLBACK);
  return {
    liberado: o["liberado"],
    tetoHoje: numeroOuNulo(o["teto_hoje"]),
    usadoHoje: numeroOuNulo(o["usado_hoje"]),
    motivo: textoOuNulo(o["motivo"]),
  };
}

export type TotaisCampanha = {
  enviados: number;
  entregues: number;
  aberturas: number;
  cliques: number;
  bounces: number;
  descadastros: number;
};
export type ContatoCampanha = {
  id: string;
  nome: string | null;
  email: string;
  status: string;
  aberturas: number;
  cliques: number;
  // B30: "E-mail inválido" ou "Recusado pelo provedor", como o servidor manda; null nos outros.
  motivo: string | null;
};
export const EMAIL_REPORT_PAGE_SIZE = 30;

/** Totais e uma página da lista por contato (30, pelo cursor "proximo"). */
export async function getEmailCampaignReport(
  workspaceId: string,
  campaignId: string,
  after: string | null,
): Promise<{ totais: TotaisCampanha; contatos: ContatoCampanha[]; proximo: string | null }> {
  const { data, error } = await supabase.rpc("email_campaign_report", {
    p_workspace_id: workspaceId,
    p_campaign_id: campaignId,
    p_limit: EMAIL_REPORT_PAGE_SIZE,
    ...(after ? { p_after: after } : {}),
  });
  if (error) throw campanhaError(error, TEMPLATE_LOAD_FALLBACK);
  const o = objeto(data);
  const t = objeto(o?.["totais"]);
  const n = (v: unknown) => (typeof v === "number" ? v : 0);
  return {
    totais: {
      enviados: n(t?.["enviados"]),
      entregues: n(t?.["entregues"]),
      aberturas: n(t?.["aberturas"]),
      cliques: n(t?.["cliques"]),
      bounces: n(t?.["bounces"]),
      descadastros: n(t?.["descadastros"]),
    },
    contatos: objetos(o?.["contatos"]).map((c) => ({
      id: textoOuNulo(c["id"]) ?? "",
      nome: textoOuNulo(c["nome"]),
      email: textoOuNulo(c["email"]) ?? "",
      status: textoOuNulo(c["status"]) ?? "",
      aberturas: n(c["open_count"]),
      cliques: n(c["click_count"]),
      motivo: textoOuNulo(c["motivo"]),
    })),
    proximo: textoOuNulo(o?.["proximo"]),
  };
}

// Campanhas de grupo (B9, B9v, 03-FLUXO 8): lista lida de wa_group_campaigns e wa_group_campaign_steps (colunas
// explícitas e o workspace); criar, salvar, agendar, pausar, retomar e cancelar pelas RPCs (admin e editor); o
// resultado pelo wa_group_campaign_report (todo membro). 22023 e PT409 com o texto do banco; o resto pelo código.
export type GroupCampaignItem = Pick<
  Tables["wa_group_campaigns"]["Row"],
  | "id"
  | "workspace_id"
  | "wa_account_id"
  | "name"
  | "group_ids"
  | "status"
  | "draft_revision"
  | "created_at"
  | "updated_at"
  | "archived_at"
> & { proxima: string | null };
export type GroupCampaignCursor = Pick<GroupCampaignItem, "created_at" | "id">;
export const GROUP_CAMPAIGNS_PAGE_SIZE = 30;
const CAMPANHA_GRUPO_FALLBACK = "Não foi possível concluir. Tente de novo em instantes.";

function campanhaGrupoError(error: PostgrestError, fallback = CAMPANHA_GRUPO_FALLBACK): ApiError {
  const code = error.code || null;
  if ((code === "22023" || code === "PT409") && error.message) {
    return new ApiError(code, error.message);
  }
  return new ApiError(code, (code && ERROR_MESSAGES[code]) || fallback);
}

// 30 por página, mais novas primeiro (created_at desc, id desc). "Próxima mensagem": o menor send_at das etapas
// pending de cada campanha da página.
export async function listGroupCampaigns(
  workspaceId: string,
  cursor: GroupCampaignCursor | null,
): Promise<{ items: GroupCampaignItem[]; next: GroupCampaignCursor | null }> {
  let q = supabase
    .from("wa_group_campaigns")
    .select(
      "id, workspace_id, wa_account_id, name, group_ids, status, draft_revision, created_at, updated_at, archived_at",
    )
    .eq("workspace_id", workspaceId)
    // Apagada (arquivada) sai da lista.
    .is("archived_at", null);
  if (cursor) {
    q = q.or(
      `created_at.lt.${pgrst(cursor.created_at)},and(created_at.eq.${pgrst(cursor.created_at)},id.lt.${cursor.id})`,
    );
  }
  const { data, error } = await q
    .order("created_at", { ascending: false })
    .order("id", { ascending: false })
    .limit(GROUP_CAMPAIGNS_PAGE_SIZE + 1);
  if (error) throw campanhaGrupoError(error, TEMPLATE_LOAD_FALLBACK);
  const pagina = data.slice(0, GROUP_CAMPAIGNS_PAGE_SIZE);
  const proxima = new Map<string, string>();
  if (pagina.length > 0) {
    const { data: etapas, error: e2 } = await supabase
      .from("wa_group_campaign_steps")
      .select("campaign_id, send_at")
      .eq("workspace_id", workspaceId)
      .eq("status", "pending")
      .in(
        "campaign_id",
        pagina.map((c) => c.id),
      );
    if (e2) throw campanhaGrupoError(e2, TEMPLATE_LOAD_FALLBACK);
    for (const e of etapas) {
      const atual = proxima.get(e.campaign_id);
      if (!atual || Date.parse(e.send_at) < Date.parse(atual))
        proxima.set(e.campaign_id, e.send_at);
    }
  }
  const items = pagina.map((c) => ({ ...c, proxima: proxima.get(c.id) ?? null }));
  const ultimo = items[items.length - 1];
  return {
    items,
    next:
      data.length > GROUP_CAMPAIGNS_PAGE_SIZE && ultimo
        ? { created_at: ultimo.created_at, id: ultimo.id }
        : null,
  };
}

export type ParteGrupo = {
  part: string;
  status: string;
  errorCode: string | null;
  sentAt: string | null;
};
export type GrupoEtapa = {
  groupId: string;
  subject: string | null;
  status: string;
  partes: ParteGrupo[];
};
export type EtapaGrupo = {
  id: string;
  sendAt: string;
  kind: string;
  body: string | null;
  mediaAssetId: string | null;
  pollQuestion: string | null;
  pollOptions: string[] | null;
  pollMulti: boolean;
  mentionAll: boolean;
  status: string;
  broadcastId: string | null;
  broadcast: {
    status: string;
    pauseReason: string | null;
    failedReason: string | null;
    startedAt: string | null;
    finishedAt: string | null;
  } | null;
  grupos: GrupoEtapa[];
  votos: { opcao: string; total: number }[] | null;
  votantes: number | null;
  leitura: string | null;
};
export type CampanhaGrupo = {
  id: string;
  workspaceId: string;
  waAccountId: string;
  /** B19c: grupo automático cujos grupos novos entram na campanha (null = nenhum). */
  rotationId: string | null;
  name: string;
  groupIds: string[];
  status: string;
  draftRevision: number;
  etapas: EtapaGrupo[];
};

const numeroOuNulo = (v: unknown) => (typeof v === "number" ? v : null);
const textos = (v: unknown) =>
  Array.isArray(v) ? v.filter((x): x is string => typeof x === "string") : null;

// wa_group_campaign_report devolve Json: lido de forma defensiva, campo que não vier fica nulo ou vazio.
function lerEtapa(o: Record<string, unknown>): EtapaGrupo {
  const b = objeto(o["broadcast"]);
  const votos = Array.isArray(o["votos"])
    ? objetos(o["votos"]).map((v) => ({
        opcao: textoOuNulo(v["opcao"]) ?? "",
        total: numeroOuNulo(v["total"]) ?? 0,
      }))
    : null;
  return {
    id: textoOuNulo(o["id"]) ?? "",
    sendAt: textoOuNulo(o["send_at"]) ?? "",
    kind: textoOuNulo(o["kind"]) ?? "",
    body: textoOuNulo(o["body"]),
    mediaAssetId: textoOuNulo(o["media_asset_id"]),
    pollQuestion: textoOuNulo(o["poll_question"]),
    pollOptions: textos(o["poll_options"]),
    pollMulti: o["poll_multi"] === true,
    mentionAll: o["mention_all"] === true,
    status: textoOuNulo(o["status"]) ?? "",
    broadcastId: textoOuNulo(o["broadcast_id"]),
    broadcast: b
      ? {
          status: textoOuNulo(b["status"]) ?? "",
          pauseReason: textoOuNulo(b["pause_reason"]),
          failedReason: textoOuNulo(b["failed_reason"]),
          startedAt: textoOuNulo(b["started_at"]),
          finishedAt: textoOuNulo(b["finished_at"]),
        }
      : null,
    grupos: objetos(o["groups"]).map((g) => ({
      groupId: textoOuNulo(g["group_id"]) ?? "",
      subject: textoOuNulo(g["subject"]),
      status: textoOuNulo(g["status"]) ?? "",
      partes: objetos(g["parts"]).map((p) => ({
        part: textoOuNulo(p["part"]) ?? "",
        status: textoOuNulo(p["status"]) ?? "",
        errorCode: textoOuNulo(p["error_code"]),
        sentAt: textoOuNulo(p["sent_at"]),
      })),
    })),
    votos,
    votantes: numeroOuNulo(o["votantes"]),
    leitura: textoOuNulo(o["leitura"]),
  };
}

/** A campanha e as etapas (ordem de send_at), cada uma com o disparo, os grupos e os votos da enquete. */
export async function getGroupCampaignReport(campaignId: string): Promise<CampanhaGrupo> {
  const { data, error } = await supabase.rpc("wa_group_campaign_report", {
    p_campaign_id: campaignId,
  });
  if (error) {
    if (error.code === "22P02") throw new ApiError("P0002", messageFor("P0002"));
    throw campanhaGrupoError(error, TEMPLATE_LOAD_FALLBACK);
  }
  const o = objeto(data);
  if (!o) throw new ApiError(null, TEMPLATE_LOAD_FALLBACK);
  return {
    id: textoOuNulo(o["id"]) ?? campaignId,
    workspaceId: textoOuNulo(o["workspace_id"]) ?? "",
    waAccountId: textoOuNulo(o["wa_account_id"]) ?? "",
    rotationId: textoOuNulo(o["rotation_id"]),
    name: textoOuNulo(o["name"]) ?? "",
    groupIds: textos(o["group_ids"]) ?? [],
    status: textoOuNulo(o["status"]) ?? "",
    draftRevision: numeroOuNulo(o["draft_revision"]) ?? 1,
    etapas: objetos(o["steps"]).map(lerEtapa),
  };
}

export type EtapaParaSalvar = {
  id: string;
  send_at: string;
  kind: string;
  body: string | null;
  media_asset_id: string | null;
  poll_question: string | null;
  poll_options: string[] | null;
  poll_multi: boolean;
  mention_all: boolean;
};
export type CampanhaGrupoParaSalvar = {
  /** Só ao criar. */
  workspace_id?: string;
  name: string;
  wa_account_id: string;
  group_ids: string[];
  /** B19c: o banco limpa o vínculo se a chave não vier; o save manda sempre (null = nenhum). */
  rotation_id?: string | null;
  /** A lista inteira: etapa que não vem é apagada. */
  steps: EtapaParaSalvar[];
};

/** Cria (id e revisão nulos) ou salva a campanha; devolve o id e o draft_revision novo. */
export async function saveGroupCampaign(
  campaignId: string | null,
  payload: CampanhaGrupoParaSalvar,
  draftRevision: number | null,
): Promise<{ campaignId: string; draftRevision: number }> {
  const { data, error } = await supabase.rpc("wa_group_campaign_save", {
    // Ao criar, id e revisão vão nulos. O gerador de tipos nunca marca argumento de função como anulável, por isso
    // o tipo diz string e number.
    p_campaign_id: campaignId as string,
    // rotation_id vai sempre (uuid ou null), também na criação.
    p_payload: {
      ...payload,
      rotation_id: payload.rotation_id ?? null,
    } as unknown as Database["manywolf"]["Functions"]["wa_group_campaign_save"]["Args"]["p_payload"],
    p_draft_revision: draftRevision as number,
  });
  if (error) throw campanhaGrupoError(error);
  const o = objeto(data);
  const id = textoOuNulo(o?.["campaign_id"]);
  const rev = numeroOuNulo(o?.["draft_revision"]);
  if (!id || rev === null) throw new ApiError(null, CAMPANHA_GRUPO_FALLBACK);
  return { campaignId: id, draftRevision: rev };
}

function statusERevisao(data: unknown): { status: string; draftRevision: number } {
  const o = objeto(data);
  const status = textoOuNulo(o?.["status"]);
  const rev = numeroOuNulo(o?.["draft_revision"]);
  if (!status || rev === null) throw new ApiError(null, CAMPANHA_GRUPO_FALLBACK);
  return { status, draftRevision: rev };
}

export async function scheduleGroupCampaign(
  campaignId: string,
): Promise<{ status: string; draftRevision: number }> {
  const { data, error } = await supabase.rpc("wa_group_campaign_schedule", {
    p_campaign_id: campaignId,
  });
  if (error) throw campanhaGrupoError(error);
  return statusERevisao(data);
}

/** Apagar (arquivar) em draft, done ou canceled; repetida devolve o mesmo. 22023 com o texto do banco nos outros. */
export async function archiveGroupCampaign(
  campaignId: string,
): Promise<{ status: string; draftRevision: number }> {
  const { data, error } = await supabase.rpc("wa_group_campaign_archive", {
    p_campaign_id: campaignId,
  });
  if (error) throw campanhaGrupoError(error);
  return statusERevisao(data);
}

export type AcaoCampanhaGrupo = "pause" | "resume" | "cancel";
export async function controlGroupCampaign(
  campaignId: string,
  acao: AcaoCampanhaGrupo,
): Promise<{ status: string; draftRevision: number }> {
  const { data, error } = await supabase.rpc("wa_group_campaign_control", {
    p_campaign_id: campaignId,
    p_action: acao,
  });
  if (error) throw campanhaGrupoError(error);
  return statusERevisao(data);
}

// Link de resultados (B22): a campanha concluída ganha um link público para o cliente. O token só vem no create e nunca
// é guardado (nem em localStorage); a lista não tem o token. Erros pelo campanhaGrupoError (22023 com a frase do
// banco, P0002 e 42501 com o texto padrão).
export type ResultsLinkStatus = "ativo" | "vencido" | "desligado";
export type ResultsLink = {
  id: string;
  createdAt: string;
  expiresAt: string;
  revokedAt: string | null;
  status: ResultsLinkStatus;
};
const STATUS_LINK: ResultsLinkStatus[] = ["ativo", "vencido", "desligado"];

export async function createResultsLink(
  campaignId: string,
  days: number,
): Promise<{ id: string; token: string; expiresAt: string; endereco: string }> {
  // B39: a base antes de criar; sem ela, nada é criado (o endereço só aparece na criação).
  const base = await publicBase();
  const { data, error } = await supabase.rpc("wa_results_link_create", {
    p_campaign_id: campaignId,
    p_days: days,
  });
  if (error) throw campanhaGrupoError(error);
  const o = objeto(data);
  const id = textoOuNulo(o?.["id"]);
  const token = textoOuNulo(o?.["token"]);
  const expiresAt = textoOuNulo(o?.["expires_at"]);
  const caminho = textoOuNulo(o?.["caminho"]);
  if (!id || !token || !expiresAt || !caminho) throw new ApiError(null, CAMPANHA_GRUPO_FALLBACK);
  return { id, token, expiresAt, endereco: `${base}/${caminho}` };
}

export async function listResultsLinks(campaignId: string): Promise<ResultsLink[]> {
  const { data, error } = await supabase.rpc("wa_results_links_list", {
    p_campaign_id: campaignId,
  });
  if (error) throw campanhaGrupoError(error, FALLBACK_MESSAGE);
  return objetos(data).flatMap((l) => {
    const id = textoOuNulo(l["id"]);
    const createdAt = textoOuNulo(l["created_at"]);
    const expiresAt = textoOuNulo(l["expires_at"]);
    const status = STATUS_LINK.find((s) => s === l["status"]);
    if (!id || !createdAt || !expiresAt || !status) return [];
    return [{ id, createdAt, expiresAt, revokedAt: textoOuNulo(l["revoked_at"]), status }];
  });
}

export async function revokeResultsLink(linkId: string): Promise<void> {
  const { error } = await supabase.rpc("wa_results_link_revoke", { p_link_id: linkId });
  if (error) throw campanhaGrupoError(error);
}

// Link para o cliente (B22b, Manywolf docs/recados-front.md:621-645): grupos (0 a 50) e/ou campanhas (0 a 20) num
// período (1 a 92 dias) com validade de 1 a 90 dias. Mesma regra do token da B22: só na resposta do criar, nunca
// guardado. Desligar é o revokeResultsLink. Erros: 22023 com a frase do banco; P0002 com o texto padrão; 42501 com a
// frase do banco quando vier ("Só admin e editor podem gerar o link para o cliente.") e o texto padrão quando vier vazia.
export type ClientReport = {
  id: string;
  createdAt: string;
  expiresAt: string;
  revokedAt: string | null;
  status: ResultsLinkStatus;
  de: string;
  ate: string;
  grupos: string[];
  campanhas: string[];
};
export type CampanhaParaRelatorio = {
  id: string;
  name: string;
  status: "done" | "canceled";
  groupIds: string[];
  /** Teve envio: alguma parte de alguma etapa saiu (status "sent"), a mesma conferência da wa_client_report_create
   *  (Manywolf supabase/migrations/20270150120000_mw_b22b_client_report.sql:305-313). Sem envio, o banco recusa. */
  enviada: boolean;
};

function clienteError(error: PostgrestError, fallback = CAMPANHA_GRUPO_FALLBACK): ApiError {
  const code = error.code || null;
  const msg = error.message?.trim();
  if ((code === "22023" || code === "42501") && msg) return new ApiError(code, msg);
  return new ApiError(code, (code && ERROR_MESSAGES[code]) || fallback);
}

export async function createClientReport(
  workspaceId: string,
  r: { groupIds: string[]; campaignIds: string[]; from: string; to: string; days: number },
): Promise<{ id: string; token: string; expiresAt: string; endereco: string }> {
  const base = await publicBase();
  const { data, error } = await supabase.rpc("wa_client_report_create", {
    p_workspace_id: workspaceId,
    p_group_ids: r.groupIds,
    p_campaign_ids: r.campaignIds,
    p_from: r.from,
    p_to: r.to,
    p_days: r.days,
  });
  if (error) throw clienteError(error);
  const o = objeto(data);
  const id = textoOuNulo(o?.["id"]);
  const token = textoOuNulo(o?.["token"]);
  const expiresAt = textoOuNulo(o?.["expires_at"]);
  const caminho = textoOuNulo(o?.["caminho"]);
  if (!id || !token || !expiresAt || !caminho) throw new ApiError(null, CAMPANHA_GRUPO_FALLBACK);
  return { id, token, expiresAt, endereco: `${base}/${caminho}` };
}

/** Os 100 mais novos do workspace, sem o token. A função é stable: vai por GET, que é leitura. */
export async function listClientReports(workspaceId: string): Promise<ClientReport[]> {
  const { data, error } = await supabase.rpc(
    "wa_client_reports_list",
    { p_workspace_id: workspaceId },
    { get: true },
  );
  if (error) throw clienteError(error, FALLBACK_MESSAGE);
  const nomes = (v: unknown) =>
    Array.isArray(v) ? v.filter((x): x is string => typeof x === "string") : [];
  return objetos(data).flatMap((l) => {
    const id = textoOuNulo(l["id"]);
    const createdAt = textoOuNulo(l["created_at"]);
    const expiresAt = textoOuNulo(l["expires_at"]);
    const de = textoOuNulo(l["de"]);
    const ate = textoOuNulo(l["ate"]);
    const status = STATUS_LINK.find((s) => s === l["status"]);
    if (!id || !createdAt || !expiresAt || !de || !ate || !status) return [];
    return [
      {
        id,
        createdAt,
        expiresAt,
        revokedAt: textoOuNulo(l["revoked_at"]),
        status,
        de,
        ate,
        grupos: nomes(l["grupos"]),
        campanhas: nomes(l["campanhas"]),
      },
    ];
  });
}

// Relatório da campanha de e-mail e o link para o cliente (B32; Manywolf docs/lovable-prompts/email-9.md, PASSO 1). Os
// números saem das colunas do destinatário; as taxas vêm em % com 1 casa, ou null sem denominador. O link usa a tabela,
// o token e a Edge da B22b: o token só vem no criar e nunca é guardado; a lista não tem o token; desligar é o
// revokeResultsLink. Erros: 22023 e 42501 com a frase do banco; P0002 "Não encontrado."; sem texto, o padrão abaixo.
const EMAIL_RELATORIO_FALLBACK = "Não foi possível concluir agora. Tente de novo em instantes.";
export type ResumoCampanhaEmail = {
  enviados: number;
  entregues: number;
  taxaEntrega: number | null;
  abertos: number;
  taxaAbertura: number | null;
  cliques: number;
  taxaClique: number | null;
  descadastros: number;
  devolucoes: number;
  spam: number;
  links: { link: string; cliques: number }[];
};

/** Todo membro. A função é stable: vai por GET. */
export async function getEmailCampaignSummary(
  workspaceId: string,
  campaignId: string,
): Promise<ResumoCampanhaEmail> {
  const { data, error } = await supabase.rpc(
    "email_campaign_summary",
    { p_workspace_id: workspaceId, p_campaign_id: campaignId },
    { get: true },
  );
  if (error) throw clienteError(error, EMAIL_RELATORIO_FALLBACK);
  const o = objeto(data) ?? {};
  const n = (k: string) => numeroOuNulo(o[k]) ?? 0;
  return {
    enviados: n("enviados"),
    entregues: n("entregues"),
    taxaEntrega: numeroOuNulo(o["taxa_entrega"]),
    abertos: n("abertos"),
    taxaAbertura: numeroOuNulo(o["taxa_abertura"]),
    cliques: n("cliques"),
    taxaClique: numeroOuNulo(o["taxa_clique"]),
    descadastros: n("descadastros"),
    devolucoes: n("devolucoes"),
    spam: n("spam"),
    links: objetos(o["links"]).flatMap((l) => {
      const link = textoOuNulo(l["link"]);
      return link ? [{ link, cliques: numeroOuNulo(l["cliques"]) ?? 0 }] : [];
    }),
  };
}

/** Admin e editor; só campanha que já começou a sair; validade de 1 a 90 dias. */
export async function createEmailCampaignLink(
  campaignId: string,
  days: number,
): Promise<{ id: string; token: string; expiresAt: string; endereco: string }> {
  const base = await publicBase();
  const { data, error } = await supabase.rpc("email_campaign_link_create", {
    p_campaign_id: campaignId,
    p_days: days,
  });
  if (error) throw clienteError(error, EMAIL_RELATORIO_FALLBACK);
  const o = objeto(data);
  const id = textoOuNulo(o?.["id"]);
  const token = textoOuNulo(o?.["token"]);
  const expiresAt = textoOuNulo(o?.["expires_at"]);
  const caminho = textoOuNulo(o?.["caminho"]);
  if (!id || !token || !expiresAt || !caminho) throw new ApiError(null, EMAIL_RELATORIO_FALLBACK);
  return { id, token, expiresAt, endereco: `${base}/${caminho}` };
}

/** Os 50 mais novos da campanha, sem o token. Todo membro. A função é stable: vai por GET. */
export async function listEmailCampaignLinks(campaignId: string): Promise<ResultsLink[]> {
  const { data, error } = await supabase.rpc(
    "email_campaign_links_list",
    { p_campaign_id: campaignId },
    { get: true },
  );
  if (error) throw clienteError(error, EMAIL_RELATORIO_FALLBACK);
  return objetos(data).flatMap((l) => {
    const id = textoOuNulo(l["id"]);
    const createdAt = textoOuNulo(l["created_at"]);
    const expiresAt = textoOuNulo(l["expires_at"]);
    const status = STATUS_LINK.find((s) => s === l["status"]);
    if (!id || !createdAt || !expiresAt || !status) return [];
    return [{ id, createdAt, expiresAt, revokedAt: textoOuNulo(l["revoked_at"]), status }];
  });
}

/** Campanhas que podem entrar no link (whatsapp-4.md:41): concluídas ou canceladas, não arquivadas, as 200 mais novas,
 *  com os grupos (group_ids) e se teve envio. O envio vem embutido: etapa → disparo → no máximo 1 parte "sent" (as três
 *  legíveis pelo membro; nenhuma RPC nova). */
export async function listCampanhasParaRelatorio(
  workspaceId: string,
): Promise<CampanhaParaRelatorio[]> {
  const ENVIO = "wa_group_campaign_steps.wa_group_broadcasts.wa_group_broadcast_sends";
  const { data, error } = await supabase
    .from("wa_group_campaigns")
    .select(
      "id, name, status, group_ids, wa_group_campaign_steps(wa_group_broadcasts(wa_group_broadcast_sends(id)))",
    )
    .eq("workspace_id", workspaceId)
    .in("status", ["done", "canceled"])
    .is("archived_at", null)
    .eq(`${ENVIO}.status`, "sent")
    .order("created_at", { ascending: false })
    .limit(200)
    .limit(1, { referencedTable: ENVIO });
  if (error) throw new ApiError(error.code || null, WA_LOAD_FALLBACK);
  return objetos(data).flatMap((c) => {
    const id = textoOuNulo(c["id"]);
    const status = c["status"];
    if (!id || (status !== "done" && status !== "canceled")) return [];
    const enviada = objetos(c["wa_group_campaign_steps"]).some(
      (st) => objetos(objeto(st["wa_group_broadcasts"])?.["wa_group_broadcast_sends"]).length > 0,
    );
    const grupos = c["group_ids"];
    return [
      {
        id,
        name: textoOuNulo(c["name"]) ?? "",
        status,
        groupIds: Array.isArray(grupos) ? grupos.filter((g) => typeof g === "string") : [],
        enviada,
      },
    ];
  });
}

/** Agendar a campanha gerada por IA marca o rascunho como aceito (whatsapp-1.md:90). false: não veio da IA ou já foi. */
export async function acceptAiDraftOfCampaign(
  workspaceId: string,
  campaignId: string,
): Promise<boolean> {
  const draft = await getDoneAiDraftOfCampaign(workspaceId, campaignId);
  if (!draft) return false;
  return acceptAiFlowDraft(draft.id);
}

export type EventoCampanhaGrupo = {
  tabela: "wa_group_campaigns" | "wa_group_campaign_steps" | "wa_group_broadcasts";
  linha: Record<string, unknown>;
};

/** Realtime das campanhas de grupo: INSERT e UPDATE das 3 tabelas do workspace; nunca DELETE nem "*". */
export async function subscribeGroupCampaigns(
  workspaceId: string,
  onEvento: (e: EventoCampanhaGrupo) => void,
): Promise<() => void> {
  const { data } = await supabase.auth.getSession();
  const token = data.session?.access_token;
  if (!token) return () => {};
  await supabase.realtime.setAuth(token);
  const filter = `workspace_id=eq.${workspaceId}`;
  let channel = supabase.channel(`campanhas-grupo-${workspaceId}-${crypto.randomUUID()}`);
  for (const tabela of [
    "wa_group_campaigns",
    "wa_group_campaign_steps",
    "wa_group_broadcasts",
  ] as const) {
    for (const event of ["INSERT", "UPDATE"] as const) {
      channel = channel.on(
        "postgres_changes",
        { event, schema: "manywolf", table: tabela, filter },
        (p: { new: unknown }) => onEvento({ tabela, linha: objeto(p.new) ?? {} }),
      );
    }
  }
  channel.subscribe();
  return () => {
    void supabase.removeChannel(channel);
  };
}

// Mídia da campanha (contrato da B9): imagem PNG ou JPG até 5 MB; vídeo MP4 até 16 MB; áudio AAC ou M4A até 16 MB;
// sem PDF. O envio é o mesmo do disparo (uploadBroadcastMedia).
export const MEDIA_LIMITE_CAMPANHA =
  "Imagem PNG ou JPG até 5 MB; vídeo MP4 até 16 MB; áudio AAC ou M4A até 16 MB.";
const MEDIA_CAMPANHA: Record<string, { kind: MediaKind; max: number }> = {
  "image/png": { kind: "image", max: 5_000_000 },
  "image/jpeg": { kind: "image", max: 5_000_000 },
  "video/mp4": { kind: "video", max: 16_000_000 },
  "audio/aac": { kind: "audio", max: 16_000_000 },
  "audio/mp4": { kind: "audio", max: 16_000_000 },
  "audio/x-m4a": { kind: "audio", max: 16_000_000 },
};
export const MEDIA_ACEITOS_CAMPANHA: Record<MediaKind, string> = {
  image: "image/png,image/jpeg",
  video: "video/mp4",
  audio: "audio/aac,audio/mp4,audio/x-m4a",
};

/** Tipo de mídia da campanha pelo arquivo; null = fora do tipo ou do tamanho. */
export function mediaKindCampanha(file: File): MediaKind | null {
  const t = MEDIA_CAMPANHA[file.type.toLowerCase()];
  return t && file.size >= 1 && file.size <= t.max ? t.kind : null;
}

// Grupos automáticos (B19a, B19b, B19d; Manywolf docs/lovable-prompts/whatsapp-3.md, PASSOS 2 a 4). O convite
// (chat.whatsapp.com) e o jid nunca vêm; do número de apoio, só o tipo e os 4 últimos dígitos. 22023 com o texto do
// banco; 42501 com a frase do banco quando ela vem (a do "permission denied" do Postgres fica com a padrão); P0002 com
// o texto padrão ("Não encontrado.").
export type RotacaoStatus = "active" | "paused" | "paused_account" | "full";
export type RotacaoItem = {
  id: string;
  nome: string;
  status: string;
  entryCode: string;
  grupoDaVez: number | null;
  grupos: number;
  pessoas: number;
  criadaEm: string;
};
export type RotacaoGrupo = {
  posicao: number;
  nome: string | null;
  estado: string;
  membros: number | null;
  contadoEm: string | null;
  conviteOk: boolean;
};
export type Rotacao = {
  id: string;
  nome: string;
  descricao: string | null;
  fotoAssetId: string | null;
  soAdminsEnviam: boolean;
  soAdminsEditam: boolean;
  limite: number;
  precriacao: number;
  porDia: number;
  waAccountId: string;
  apoioAccountId: string | null;
  apoioTipo: "conta" | "telefone" | null;
  apoioFinal: string | null;
  status: string;
  entryCode: string;
  grupoDaVez: number | null;
  criacao: string | null;
  criados24h: number;
  proximaCriacao: string | null;
  grupos: RotacaoGrupo[];
  cliquesPessoa: number;
  cliquesRobo: number;
};
export type RotacaoParaSalvar = {
  id: string | null;
  waAccountId: string;
  apoioAccountId: string | null;
  apoioTelefone: string | null;
  nome: string;
  descricao: string | null;
  fotoAssetId: string | null;
  soAdminsEnviam: boolean;
  soAdminsEditam: boolean;
  limite: number;
  precriacao: number;
  porDia: number;
  primeiroGrupoId: string | null;
};

const ROTACAO_FALLBACK = "Não foi possível concluir. Tente de novo em instantes.";

function rotacaoError(error: PostgrestError, fallback = ROTACAO_FALLBACK): ApiError {
  const code = error.code || null;
  if (code === "22023" && error.message) return new ApiError(code, error.message);
  if (code === "42501" && error.message && !/permission denied/i.test(error.message)) {
    return new ApiError(code, error.message);
  }
  return new ApiError(code, (code && ERROR_MESSAGES[code]) || fallback);
}

const numeroRotacao = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : null);

// Links públicos da B39 (Manywolf docs/recados-front.md:904-960): todo link que a tela mostra ou copia é
// <base>/<caminho>. A base vem do servidor (POST na mw-link com { acao: "base" }, sem login; nunca a origem do app);
// guardada nesta página depois da 1ª resposta. 503 sem texto (ou rede): o texto padrão.
let basePublica: Promise<string> | null = null;
export function publicBase(): Promise<string> {
  basePublica ??= (async () => {
    const res = await fetch(`${SUPABASE_URL}/functions/v1/mw-link`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ acao: "base" }),
      credentials: "omit",
      cache: "no-store",
      referrerPolicy: "no-referrer",
    });
    const base = textoOuNulo(objeto(await res.json().catch(() => null))?.["base"]);
    if (res.status !== 200 || !base || !/^https:\/\//.test(base))
      throw new ApiError(null, SEM_TEXTO);
    return base.replace(/\/+$/, "");
  })().catch((err: unknown) => {
    basePublica = null;
    throw err instanceof ApiError ? err : new ApiError(null, SEM_TEXTO);
  });
  return basePublica;
}

/** public_link_paths (B39): os caminhos de um grupo automático ('g', 1 item; o nome nasce na 1ª chamada) ou de um
 *  disparo ('l', um por link da mensagem). Todo papel. Erro (P0002, 22023) com o texto do banco como veio. */
export async function publicLinkPaths(
  kind: "g" | "l",
  id: string,
): Promise<{ id: string; nome: string; caminho: string }[]> {
  const { data, error } = await supabase.rpc("public_link_paths", { p_kind: kind, p_id: id });
  if (error) throw b38Error(error);
  return objetos(data).flatMap((l) => {
    const lid = textoOuNulo(l["id"]);
    const nome = textoOuNulo(l["nome"]);
    const caminho = textoOuNulo(l["caminho"]);
    return lid && nome && caminho ? [{ id: lid, nome, caminho }] : [];
  });
}

/** O link de entrada do grupo automático: <base>/g/<loja>/<nome>. */
export async function linkDoGrupoAutomatico(rotationId: string): Promise<string> {
  const [base, caminhos] = await Promise.all([publicBase(), publicLinkPaths("g", rotationId)]);
  const caminho = caminhos[0]?.caminho;
  if (!caminho) throw new ApiError(null, SEM_TEXTO);
  return `${base}/${caminho}`;
}

export async function listRotations(workspaceId: string): Promise<RotacaoItem[]> {
  const { data, error } = await supabase.rpc("wa_rotation_list", { p_workspace_id: workspaceId });
  if (error) throw rotacaoError(error, FALLBACK_MESSAGE);
  return objetos(objeto(data)?.["items"]).flatMap((r) => {
    const id = textoOuNulo(r["id"]);
    const entryCode = textoOuNulo(r["entry_code"]);
    if (!id || !entryCode) return [];
    return [
      {
        id,
        nome: textoOuNulo(r["name_base"]) ?? "",
        status: textoOuNulo(r["status"]) ?? "",
        entryCode,
        grupoDaVez: numeroRotacao(r["current_position"]),
        grupos: numeroRotacao(r["grupos"]) ?? 0,
        pessoas: numeroRotacao(r["pessoas"]) ?? 0,
        criadaEm: textoOuNulo(r["created_at"]) ?? "",
      },
    ];
  });
}

export async function getRotation(workspaceId: string, id: string): Promise<Rotacao> {
  const { data, error } = await supabase.rpc("wa_rotation_get", {
    p_workspace_id: workspaceId,
    p_id: id,
  });
  if (error) {
    if (error.code === "22P02") throw new ApiError("P0002", messageFor("P0002"));
    throw rotacaoError(error, FALLBACK_MESSAGE);
  }
  const r = objeto(data);
  if (!r) throw new ApiError(null, FALLBACK_MESSAGE);
  const tipo = textoOuNulo(r["apoio_tipo"]);
  return {
    id: textoOuNulo(r["id"]) ?? id,
    nome: textoOuNulo(r["name_base"]) ?? "",
    descricao: textoOuNulo(r["description"]),
    fotoAssetId: textoOuNulo(r["picture_asset_id"]),
    soAdminsEnviam: r["only_admins_send"] !== false,
    soAdminsEditam: r["only_admins_edit"] !== false,
    limite: numeroRotacao(r["member_limit"]) ?? 1000,
    precriacao: numeroRotacao(r["precreate_pct"]) ?? 80,
    porDia: numeroRotacao(r["daily_max"]) ?? 3,
    waAccountId: textoOuNulo(r["wa_account_id"]) ?? "",
    apoioAccountId: textoOuNulo(r["support_account_id"]),
    apoioTipo: tipo === "conta" || tipo === "telefone" ? tipo : null,
    // Só os 4 últimos dígitos: qualquer coisa além disso não é mostrada.
    apoioFinal: textoOuNulo(r["apoio_final"])?.slice(-4) ?? null,
    status: textoOuNulo(r["status"]) ?? "",
    entryCode: textoOuNulo(r["entry_code"]) ?? "",
    grupoDaVez: numeroRotacao(r["current_position"]),
    criacao: textoOuNulo(r["criacao"]),
    criados24h: numeroRotacao(r["criados_24h"]) ?? 0,
    proximaCriacao: textoOuNulo(r["proxima_criacao_depois_de"]),
    grupos: objetos(r["grupos"]).map((g) => ({
      posicao: numeroRotacao(g["posicao"]) ?? 0,
      nome: textoOuNulo(g["nome"]),
      estado: textoOuNulo(g["estado"]) ?? "",
      membros: numeroRotacao(g["membros"]),
      contadoEm: textoOuNulo(g["contado_em"]),
      conviteOk: g["convite_ok"] === true,
    })),
    cliquesPessoa: numeroRotacao(r["cliques_pessoa_7d"]) ?? 0,
    cliquesRobo: numeroRotacao(r["cliques_robo_7d"]) ?? 0,
  };
}

/** Cria (id nulo) ou edita; manda sempre todas as chaves. Devolve o id. */
export async function saveRotation(workspaceId: string, r: RotacaoParaSalvar): Promise<string> {
  // Os anuláveis vão nulos; o gerador de tipos nunca marca argumento de função como anulável, por isso o tipo diz
  // string (o mesmo cast do p_channel do contacts_list, mais acima neste arquivo).
  const nulo = (v: string | null) => v as unknown as string;
  const { data, error } = await supabase.rpc("wa_rotation_save", {
    p_workspace_id: workspaceId,
    p_id: nulo(r.id),
    p_wa_account_id: r.waAccountId,
    p_support_account_id: nulo(r.apoioAccountId),
    p_name_base: r.nome,
    p_description: nulo(r.descricao),
    p_picture_asset_id: nulo(r.fotoAssetId),
    p_only_admins_send: r.soAdminsEnviam,
    p_only_admins_edit: r.soAdminsEditam,
    p_member_limit: r.limite,
    p_precreate_pct: r.precriacao,
    p_daily_max: r.porDia,
    p_first_group_id: nulo(r.primeiroGrupoId),
    p_support_phone: nulo(r.apoioTelefone),
  });
  if (error) throw rotacaoError(error);
  const id = textoOuNulo(objeto(data)?.["id"]);
  if (!id) throw new ApiError(null, ROTACAO_FALLBACK);
  return id;
}

export async function pauseRotation(
  workspaceId: string,
  id: string,
  pausar: boolean,
): Promise<string | null> {
  const { data, error } = await supabase.rpc("wa_rotation_pause", {
    p_workspace_id: workspaceId,
    p_id: id,
    p_paused: pausar,
  });
  if (error) throw rotacaoError(error);
  return textoOuNulo(objeto(data)?.["status"]);
}

// "Criar grupo" (B19e; whatsapp-3.md PASSO 7): o número conectado cria 1 grupo com o nome exato, a descrição, a foto, as
// regras e o número de apoio. Mesmos erros dos grupos automáticos (22023 e 42501 com o texto do banco). A leitura da
// criação devolve só o estado, o id do grupo e convite_ok: nunca o convite nem o jid.
export type GrupoNovo = {
  waAccountId: string;
  nome: string;
  descricao: string | null;
  fotoAssetId: string | null;
  soAdminsEnviam: boolean;
  soAdminsEditam: boolean;
  apoioAccountId: string | null;
  apoioTelefone: string | null;
};
export type CriacaoDeGrupo = { estado: string; grupoId: string | null; conviteOk: boolean };

export async function createGroupNow(workspaceId: string, g: GrupoNovo): Promise<string> {
  // Anuláveis vão nulos; o types.ts tipa como string (o mesmo cast do p_channel do contacts_list).
  const nulo = (v: string | null) => v as unknown as string;
  const { data, error } = await supabase.rpc("wa_group_create_now", {
    p_workspace_id: workspaceId,
    p_wa_account_id: g.waAccountId,
    p_name: g.nome,
    p_description: nulo(g.descricao),
    p_picture_asset_id: nulo(g.fotoAssetId),
    p_only_admins_send: g.soAdminsEnviam,
    p_only_admins_edit: g.soAdminsEditam,
    p_support_account_id: nulo(g.apoioAccountId),
    p_support_phone: nulo(g.apoioTelefone),
  });
  if (error) throw rotacaoError(error);
  const id = textoOuNulo(objeto(data)?.["id"]);
  if (!id) throw new ApiError(null, ROTACAO_FALLBACK);
  return id;
}

export async function getGroupCreate(workspaceId: string, id: string): Promise<CriacaoDeGrupo> {
  const { data, error } = await supabase.rpc("wa_group_create_get", {
    p_workspace_id: workspaceId,
    p_id: id,
  });
  if (error) throw rotacaoError(error, FALLBACK_MESSAGE);
  const o = objeto(data);
  return {
    estado: textoOuNulo(o?.["estado"]) ?? "",
    grupoId: textoOuNulo(o?.["grupo_id"]),
    conviteOk: o?.["convite_ok"] === true,
  };
}
