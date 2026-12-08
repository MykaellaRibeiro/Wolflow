// Moderação manual de comentários do Instagram (pedido da Meta para instagram_business_manage_comments, 02/12/2026):
// listar os comentários de um post da conta conectada, comentar, responder, ocultar ou mostrar e apagar, a pedido de
// quem está logado. Instagram API with Instagram Login (graph.instagram.com). Editar o texto de um comentário NÃO
// existe na API da Meta (só ler, responder, ocultar/mostrar e apagar): a tela diz isso e não finge editar.
// - Chamada pela tela com o JWT do usuário; deploy com --no-verify-jwt (o login é conferido aqui).
// - A conta vem do banco com o JWT do usuário (RLS: só conta de workspace do qual é membro) e o papel é conferido por
//   manywolf.has_role (admin ou editor, o mesmo das outras telas de operação). O token vem pelo get_ig_token_for_sync
//   do service_role, que também recusa conta de outro workspace. Nada novo no banco; nada é gravado.
// - Uma chamada HTTP por pedido, sem retry (comentar duas vezes é pior do que falhar). Token só no header Authorization.
// - Log só com requestId, ação e códigos: nunca token, texto de comentário nem nome de usuário.
import { classifyMetaError, type MetaErrorCategory } from "../_shared/ig-send.ts";
import { BODY_DEADLINE_MS, corsHeaders, isObj, json, readJson } from "../_shared/http.ts";

export type Account = { workspace_id: string; status: string };
export type Deps = {
  userId(jwt: string): Promise<string | null>;
  // a conta pelo cliente do usuário (RLS); null = não existe ou não é de um workspace dele
  account(jwt: string, igAccountId: string): Promise<Account | null>;
  // manywolf.has_role(workspace, roles) chamado com o JWT do usuário
  hasRole(jwt: string, workspaceId: string, roles: string[]): Promise<boolean>;
  // get_ig_token_for_sync pelo service_role; null = conta fora de "connected"
  token(igAccountId: string, workspaceId: string): Promise<string | null>;
  fetch: typeof fetch;
  log(entry: Record<string, unknown>): void;
  now?: () => number;
  graphVersion?: string;
};

export const MSG = {
  method: "Método não permitido.",
  login: "Entre na sua conta para continuar.",
  invalid: "Pedido inválido.",
  slow: "O pedido demorou demais.",
  tooLarge: "O pedido passa de 1 MB.",
  account: "Conta do Instagram não encontrada.",
  role: "Só administradores e editores podem moderar comentários.",
  disconnected: "A conta do Instagram não está conectada. Reconecte em Configurações.",
  text: "Escreva de 1 a 2.200 caracteres.",
  auth: "A conexão com o Instagram expirou. Reconecte a conta em Configurações.",
  permission: "O Instagram negou esta ação. Reconecte a conta e aceite a permissão de comentários.",
  limit: "O Instagram está limitando os pedidos agora. Tente de novo em alguns minutos.",
  gone: "Esse post ou comentário não existe mais no Instagram.",
  rejected: "O Instagram recusou este pedido.",
  unavailable: "O Instagram não está respondendo. Tente de novo em instantes.",
  internal: "Não deu para concluir agora. Tente de novo.",
};
const GRAPH_URL = "https://graph.instagram.com";
const DEFAULT_GRAPH_VERSION = "v26.0";
const TIMEOUT_MS = 12_000;
const TEXT_MAX = 2200;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ID_RE = /^[A-Za-z0-9_-]{1,64}$/;
const COMMENT_FIELDS = "id,text,username,from{id,username},timestamp,hidden,like_count";

type Input =
  | { action: "list"; ig: string; media: string }
  | { action: "create"; ig: string; media: string; text: string }
  | { action: "reply"; ig: string; comment: string; text: string }
  | { action: "hide"; ig: string; comment: string; hidden: boolean }
  | { action: "delete"; ig: string; comment: string };

export function parseInput(v: unknown): Input | null {
  if (!isObj(v) || typeof v.ig_account_id !== "string" || !UUID_RE.test(v.ig_account_id)) return null;
  const ig = v.ig_account_id;
  const id = (x: unknown) => (typeof x === "string" && ID_RE.test(x) ? x : null);
  const text = (x: unknown) => (typeof x === "string" ? x.trim() : null);
  const media = id(v.media_id);
  const comment = id(v.comment_id);
  const t = text(v.text);
  if (v.action === "list" && media) return { action: "list", ig, media };
  if (v.action === "create" && media && t !== null) return { action: "create", ig, media, text: t };
  if (v.action === "reply" && comment && t !== null) return { action: "reply", ig, comment, text: t };
  if (v.action === "hide" && comment && typeof v.hidden === "boolean") {
    return { action: "hide", ig, comment, hidden: v.hidden };
  }
  if (v.action === "delete" && comment) return { action: "delete", ig, comment };
  return null;
}

const STATUS: Partial<Record<MetaErrorCategory, [number, string]>> = {
  auth: [409, MSG.auth],
  permission: [403, MSG.permission],
  rate_limit: [429, MSG.limit],
  policy_block: [429, MSG.limit],
  expected: [404, MSG.gone],
  invalid_param: [400, MSG.rejected],
  transient: [502, MSG.unavailable],
};

type Graph = { ok: true; body: unknown } | { ok: false; category: MetaErrorCategory; code: number | undefined };

// Uma chamada só, token no header. Erro de rede ou timeout: não se sabe se a Meta recebeu; devolve "transient".
async function graph(
  deps: Deps,
  method: "GET" | "POST" | "DELETE",
  path: string,
  token: string,
  body?: Record<string, unknown>,
): Promise<Graph> {
  const version = deps.graphVersion ?? (Deno.env.get("MW_META_GRAPH_VERSION") || DEFAULT_GRAPH_VERSION);
  let res: Response;
  try {
    res = await deps.fetch(`${GRAPH_URL}/${version}/${path}`, {
      method,
      headers: { Authorization: `Bearer ${token}`, ...(body ? { "content-type": "application/json" } : {}) },
      ...(body ? { body: JSON.stringify(body) } : {}),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
  } catch {
    return { ok: false, category: "transient", code: undefined };
  }
  let parsed: unknown = null;
  try {
    parsed = await res.json();
  } catch {
    parsed = null;
  }
  if (!res.ok) {
    const e = classifyMetaError(res.status, parsed);
    return { ok: false, category: e.category, code: e.code };
  }
  return { ok: true, body: parsed };
}

const str = (x: unknown) => (typeof x === "string" ? x : null);
function comment(x: unknown): Record<string, unknown> | null {
  if (!isObj(x) || typeof x.id !== "string") return null;
  return {
    id: x.id,
    text: str(x.text) ?? "",
    username: str(x.username) ?? (isObj(x.from) ? str(x.from.username) : null),
    timestamp: str(x.timestamp),
    hidden: x.hidden === true,
    like_count: typeof x.like_count === "number" ? x.like_count : 0,
  };
}
function comments(x: unknown): Record<string, unknown>[] {
  const data = isObj(x) && Array.isArray(x.data) ? x.data : [];
  return data.flatMap((c) => {
    const base = comment(c);
    if (!base) return [];
    return [{ ...base, replies: isObj(c) ? comments(c.replies) : [] }];
  });
}

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const now = deps.now ?? Date.now;
    const deadlineAt = now() + BODY_DEADLINE_MS;
    const cors = corsHeaders(req.headers.get("origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: MSG.method }, 405, { ...cors, Allow: "POST, OPTIONS" });

    const requestId = crypto.randomUUID();
    let action = "?";
    try {
      const body = await readJson(req, Math.max(0, deadlineAt - now()));
      if (body.status === 408) return json({ error: MSG.slow }, 408, cors);
      if (body.status === 413) return json({ error: MSG.tooLarge }, 413, cors);
      const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      const user = jwt ? await deps.userId(jwt) : null;
      if (!user) return json({ error: MSG.login }, 401, cors);
      const input = body.status === 200 ? parseInput(body.value) : null;
      if (!input) return json({ error: MSG.invalid }, 400, cors);
      action = input.action;
      if ((input.action === "create" || input.action === "reply") && (input.text.length < 1 || input.text.length > TEXT_MAX)) {
        return json({ error: MSG.text }, 400, cors);
      }

      const account = await deps.account(jwt, input.ig);
      if (!account) return json({ error: MSG.account }, 404, cors);
      if (!(await deps.hasRole(jwt, account.workspace_id, ["admin", "editor"]))) {
        return json({ error: MSG.role }, 403, cors);
      }
      const token = account.status === "connected" ? await deps.token(input.ig, account.workspace_id) : null;
      if (!token) return json({ error: MSG.disconnected }, 409, cors);

      let r: Graph;
      switch (input.action) {
        case "list":
          r = await graph(
            deps,
            "GET",
            `${input.media}/comments?fields=${COMMENT_FIELDS},replies.limit(25){${COMMENT_FIELDS}}&limit=50`,
            token,
          );
          break;
        case "create":
          r = await graph(deps, "POST", `${input.media}/comments`, token, { message: input.text });
          break;
        case "reply":
          r = await graph(deps, "POST", `${input.comment}/replies`, token, { message: input.text });
          break;
        case "hide":
          r = await graph(deps, "POST", `${input.comment}?hide=${input.hidden}`, token);
          break;
        case "delete":
          r = await graph(deps, "DELETE", input.comment, token);
          break;
      }
      deps.log({
        msg: "mw-ig-comments",
        requestId,
        action,
        ok: r.ok,
        ...(r.ok ? {} : { category: r.category, code: r.code ?? null }),
      });
      if (!r.ok) {
        const [status, error] = STATUS[r.category] ?? [502, MSG.unavailable];
        return json({ error, category: r.category }, status, cors);
      }
      if (input.action === "list") return json({ comments: comments(r.body) }, 200, cors);
      if (input.action === "create" || input.action === "reply") {
        const id = isObj(r.body) && typeof r.body.id === "string" ? r.body.id : null;
        // 2xx sem id: pode ter saído; não repete
        return id ? json({ id }, 200, cors) : json({ error: MSG.unavailable, category: "unknown" }, 502, cors);
      }
      const ok = isObj(r.body) && r.body.success === true;
      return ok ? json({ success: true }, 200, cors) : json({ error: MSG.unavailable, category: "unknown" }, 502, cors);
    } catch (err) {
      deps.log({ msg: "mw-ig-comments: erro", requestId, action, erro: err instanceof Error ? err.name : "?" });
      return json({ error: MSG.internal }, 500, cors);
    }
  };
}
