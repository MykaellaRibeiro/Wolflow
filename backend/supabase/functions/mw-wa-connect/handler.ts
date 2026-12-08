// Conexão de número de WhatsApp pela Evolution (B4.1), só para o admin do workspace. start_wa_connection grava
// pending_qr (ou devolve limite e já conectado) antes da Evolution; conta nova cria a instância, conta existente pede
// QR novo pelo connect (404 recria; instância ainda logada faz logout antes). O QR volta em base64 e nunca vai para log
// nem tabela; o front chama de novo para QR novo. Quem muda para connected ou disconnected é o webhook.
// B4.2j: campo opcional action no corpo: connect (padrão, o contrato de antes), disconnect e remove (wa_account_id
// obrigatório). Quem não é membro (ou workspace inexistente) recebe 404; membro sem ser admin, 403. disconnect: só de
// connected ou pending_qr; begin_wa_account_action grava a marca, logout na Evolution (2xx, 400 "não conectada" e 404
// contam como sucesso), finish_wa_account_action grava manual_disconnect; Evolution que falhou (outro status, rede ou
// timeout) responde 502 e só limpa a marca. remove: só de disconnected; apaga a instância (2xx e 404 são sucesso) e
// grava removed_at; falha 502 sem mudar o banco. Corpo pelo readJson do _shared com prazo absoluto desde a entrada:
// acima de 1 MB 413, prazo vencido 408.
// B42 (auditoria W085): o papel vem da actor_workspace_access (nunca de memberships direto): a equipe sem verificação
// não passa e a empresa arquivada responde 403 { error: "Esta empresa está arquivada.", codigo: "workspace_archived" }.
// Banco e Evolution injetados para teste.
import { BODY_DEADLINE_MS, corsHeaders, errorInfo, isObj, json, readJson } from "../_shared/http.ts";
import { type EvolutionResponse, isOk, isOpen, qrBase64 } from "./evolution.ts";

export type StartResult = { wa_account_id: string | null; evolution_instance: string | null; result: string };
export type Action = "connect" | "disconnect" | "remove";
// resposta das RPCs da B4.2j: begin {result, evolution_instance}; finish o texto do resultado
export type BeginResult = { result: string; evolution_instance: string | null };
export type Deps = {
  userId(jwt: string): Promise<string | null>;
  // papel do usuário no workspace (null: não é membro ou o workspace não existe; ARCHIVED: a empresa está arquivada);
  // lança em erro de banco
  role(workspaceId: string, userId: string): Promise<string | null>;
  startConnection(workspaceId: string, waAccountId: string | null): Promise<StartResult>;
  beginAction(workspaceId: string, waAccountId: string, action: "disconnect" | "remove"): Promise<BeginResult>;
  finishAction(workspaceId: string, waAccountId: string, action: "disconnect" | "remove", ok: boolean): Promise<string>;
  evolution: {
    create(instance: string): Promise<EvolutionResponse>;
    connect(instance: string): Promise<EvolutionResponse>;
    logout(instance: string): Promise<EvolutionResponse>;
    remove(instance: string): Promise<EvolutionResponse>;
  };
  log: (entry: Record<string, unknown>) => void;
  now?: () => number;
};

export const ARCHIVED = "workspace_archived";
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ACTIONS: Action[] = ["connect", "disconnect", "remove"];
export const MSG = {
  method: "Método não permitido.",
  login: "Faça login para continuar.",
  invalid: "Requisição inválida.",
  tooLarge: "A requisição passa de 1 MB.",
  slow: "A requisição demorou demais.",
  workspace: "Workspace não encontrado.",
  archived: "Esta empresa está arquivada.",
  connectAdmin: "Só o admin do workspace pode conectar um número de WhatsApp.",
  manageAdmin: "Só o admin do workspace pode gerenciar números de WhatsApp.",
  account: "Número de WhatsApp não encontrado.",
  limit: "Este workspace já tem 3 números de WhatsApp. Desconecte um para conectar outro.",
  qrFailed: "Não foi possível gerar o QR Code agora. Tente de novo.",
  alreadyDisconnected: "Este número já está desconectado.",
  disconnectFailed: "Não foi possível desconectar agora. Tente de novo.",
  notDisconnected: "Desconecte o número antes de remover.",
  removeFailed: "Não foi possível remover agora. Tente de novo.",
  generic: "Não foi possível conectar agora. Tente de novo.",
};

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  const now = deps.now ?? Date.now;
  return async (req) => {
    // o prazo da leitura do corpo conta desde a entrada do pedido
    const deadlineAt = now() + BODY_DEADLINE_MS;
    const cors = corsHeaders(req.headers.get("origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: MSG.method }, 405, cors);

    const requestId = crypto.randomUUID();
    try {
      const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      const userId = jwt ? await deps.userId(jwt) : null;
      if (!userId) return json({ error: MSG.login }, 401, cors);

      const body = await readJson(req, Math.max(0, deadlineAt - now()));
      if (body.status === 413) return json({ error: MSG.tooLarge }, 413, cors);
      if (body.status === 408) return json({ error: MSG.slow }, 408, cors);
      const input = body.status === 200 && isObj(body.value) ? body.value : null;
      const action = input?.action ?? "connect";
      const workspaceId = input?.workspace_id;
      const waAccountId = input?.wa_account_id ?? null;
      if (
        !ACTIONS.includes(action as Action) ||
        typeof workspaceId !== "string" || !UUID_RE.test(workspaceId) ||
        (waAccountId !== null && (typeof waAccountId !== "string" || !UUID_RE.test(waAccountId))) ||
        (action !== "connect" && waAccountId === null)
      ) {
        return json({ error: MSG.invalid }, 400, cors);
      }

      const role = await deps.role(workspaceId, userId);
      if (role === null) return json({ error: MSG.workspace }, 404, cors);
      if (role === ARCHIVED) return json({ error: MSG.archived, codigo: ARCHIVED }, 403, cors);
      if (role !== "admin") {
        return json({ error: action === "connect" ? MSG.connectAdmin : MSG.manageAdmin }, 403, cors);
      }

      const ctx: Ctx = { deps, cors, requestId, workspaceId };
      if (action === "disconnect") return await disconnect(ctx, waAccountId as string);
      if (action === "remove") return await remove(ctx, waAccountId as string);
      return await connect(ctx, waAccountId as string | null);
    } catch (err) {
      deps.log({ msg: "mw-wa-connect: erro", requestId, ...errorInfo(err) });
      return json({ error: MSG.generic }, 500, cors);
    }
  };
}

type Ctx = { deps: Deps; cors: Record<string, string>; requestId: string; workspaceId: string };

async function connect(ctx: Ctx, waAccountId: string | null): Promise<Response> {
  const { deps, cors } = ctx;
  const start = await deps.startConnection(ctx.workspaceId, waAccountId);
  const log = { requestId: ctx.requestId, workspace_id: ctx.workspaceId, wa_account_id: start.wa_account_id, result: start.result };
  if (start.result === "not_found") return json({ error: MSG.account }, 404, cors);
  if (start.result === "limit_reached") return json({ error: MSG.limit }, 409, cors);
  if (start.result === "already_connected") {
    return json({ wa_account_id: start.wa_account_id, status: "connected" }, 200, cors);
  }
  if (!start.wa_account_id || !start.evolution_instance) throw new Error(`start_wa_connection: ${start.result}`);

  const { qr, step, status } = await requestQr(start.evolution_instance, start.result === "created", deps);
  if (!qr) {
    deps.log({ msg: "mw-wa-connect: QR não gerado", ...log, etapa: step, status });
    return json({ error: MSG.qrFailed, wa_account_id: start.wa_account_id }, 502, cors);
  }
  deps.log({ msg: "mw-wa-connect: QR gerado", ...log, etapa: step });
  return json({ wa_account_id: start.wa_account_id, status: "pending_qr", qr }, 200, cors);
}

// logout: 2xx desconectou, 400 a instância já não estava conectada (pending_qr) e 404 ela não existe: nos três o número
// fica desconectado. Sem sucesso, o finish só limpa a marca e o status fica
async function disconnect(ctx: Ctx, waAccountId: string): Promise<Response> {
  const { deps, cors } = ctx;
  const log = { requestId: ctx.requestId, workspace_id: ctx.workspaceId, wa_account_id: waAccountId, acao: "disconnect" };
  const begin = await deps.beginAction(ctx.workspaceId, waAccountId, "disconnect");
  if (begin.result === "not_found") return json({ error: MSG.account }, 404, cors);
  if (begin.result === "already_disconnected") return json({ error: MSG.alreadyDisconnected }, 409, cors);
  if (begin.result !== "ok" || !begin.evolution_instance) throw new Error(`begin_wa_account_action: ${begin.result}`);

  const res = await deps.evolution.logout(begin.evolution_instance);
  const done = isOk(res.status) || res.status === 400 || res.status === 404;
  const finished = await deps.finishAction(ctx.workspaceId, waAccountId, "disconnect", done);
  if (!done) {
    deps.log({ msg: "mw-wa-connect: logout falhou", ...log, etapa: "logout", status: res.status });
    return json({ error: MSG.disconnectFailed }, 502, cors);
  }
  if (finished === "not_found") return json({ error: MSG.account }, 404, cors);
  if (finished !== "disconnected") throw new Error(`finish_wa_account_action: ${finished}`);
  deps.log({ msg: "mw-wa-connect: desconectado", ...log, status: res.status });
  return json({ wa_account_id: waAccountId, status: "disconnected" }, 200, cors);
}

// delete: 2xx apagou e 404 a instância já não existia; o resto falha sem mudar o banco
async function remove(ctx: Ctx, waAccountId: string): Promise<Response> {
  const { deps, cors } = ctx;
  const log = { requestId: ctx.requestId, workspace_id: ctx.workspaceId, wa_account_id: waAccountId, acao: "remove" };
  const begin = await deps.beginAction(ctx.workspaceId, waAccountId, "remove");
  if (begin.result === "not_found") return json({ error: MSG.account }, 404, cors);
  if (begin.result === "not_disconnected") return json({ error: MSG.notDisconnected }, 409, cors);
  if (begin.result !== "ok" || !begin.evolution_instance) throw new Error(`begin_wa_account_action: ${begin.result}`);

  const res = await deps.evolution.remove(begin.evolution_instance);
  if (!isOk(res.status) && res.status !== 404) {
    deps.log({ msg: "mw-wa-connect: delete falhou", ...log, etapa: "delete", status: res.status });
    return json({ error: MSG.removeFailed }, 502, cors);
  }
  const finished = await deps.finishAction(ctx.workspaceId, waAccountId, "remove", true);
  if (finished === "not_found") return json({ error: MSG.account }, 404, cors);
  if (finished === "not_disconnected") return json({ error: MSG.notDisconnected }, 409, cors);
  if (finished !== "removed") throw new Error(`finish_wa_account_action: ${finished}`);
  deps.log({ msg: "mw-wa-connect: removido", ...log, status: res.status });
  return json({ wa_account_id: waAccountId, removed: true }, 200, cors);
}

// etapa e status da última chamada, para o log; nunca o corpo
async function requestQr(
  instance: string,
  isNew: boolean,
  deps: Deps,
): Promise<{ qr: string | null; step: string; status: number | null }> {
  if (!isNew) {
    let res = await deps.evolution.connect(instance);
    // instância ainda logada (o logout do número em uso não chegou): logout e QR novo
    if (isOk(res.status) && isOpen(res.body)) {
      const out = await deps.evolution.logout(instance);
      if (!isOk(out.status)) return { qr: null, step: "logout", status: out.status };
      res = await deps.evolution.connect(instance);
    }
    if (res.status !== 404) return { qr: isOk(res.status) ? qrBase64(res.body) : null, step: "connect", status: res.status };
  }
  const res = await deps.evolution.create(instance);
  return { qr: isOk(res.status) ? qrBase64(res.body) : null, step: "create", status: res.status };
}
