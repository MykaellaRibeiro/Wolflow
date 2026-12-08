// Callback da conexão do Instagram (B1.4b): troca o code, grava conta e token por
// save_ig_connection e assina os webhooks da conta. Volta para o front do state (B3.8, redirect.ts);
// sem origem válida no state, responde uma página simples em pt-BR.
// Regra: docs/instagram-integracao.md › Endpoints e › OAuth state.
import { createClient } from "npm:@supabase/supabase-js@2";
import { errorInfo } from "../_shared/http.ts";
import { type OAuthState, verifyOAuthState } from "../_shared/oauth-state.ts";
import { frontOrigin, type Outcome, redirectToFront } from "./redirect.ts";

const TOKEN_URL = "https://api.instagram.com/oauth/access_token";
const GRAPH_URL = "https://graph.instagram.com";
const GRAPH_VERSION = Deno.env.get("MW_META_GRAPH_VERSION") || "v26.0";
const META_TIMEOUT_MS = 10_000;
// origem: ChatbotX-main/integrations/instagram/src/apis/auth.ts (MIT)
// Meta renomeou CREATOR para MEDIA_CREATOR: aceitar os dois.
const VALID_ACCOUNT_TYPES = ["BUSINESS", "CREATOR", "MEDIA_CREATOR"];
const SUBSCRIBED_FIELDS =
  "comments,live_comments,messages,messaging_postbacks,messaging_seen,messaging_referral,message_reactions";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const REDIRECT_URI = `${SUPABASE_URL}/functions/v1/mw-ig-oauth-callback`;
const supabase = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
});

type Result = { outcome: Outcome; webhookInactive?: boolean };

class MetaCallError extends Error {
  constructor(readonly etapa: string, readonly code: unknown, readonly subcode: unknown) {
    super(`Meta: falha em ${etapa}`);
  }
}

Deno.serve(async (req) => {
  if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
  const requestId = crypto.randomUUID();
  let result: Result;
  // origem do front só de state válido; o erro depois dele (failed) também volta para ela
  let origin: string | null = null;
  try {
    const params = new URL(req.url).searchParams;
    const state = await verifyOAuthState(params.get("state"), Deno.env.get("MW_OAUTH_STATE_SECRET") ?? "");
    origin = frontOrigin(state);
    result = await handleCallback(params, state, requestId);
  } catch (err) {
    if (err instanceof MetaCallError) {
      log(requestId, err.etapa, "erro_meta", { code: metaCode(err.code), error_subcode: metaCode(err.subcode) });
    } else {
      // L.45: só o código (lista permitida do _shared); a mensagem do banco, do Vault ou do runtime pode trazer dado
      log(requestId, "inesperado", "erro", errorInfo(err));
    }
    result = { outcome: "failed" };
  }
  return origin ? redirectToFront(origin, result.outcome) : page(result);
});

async function handleCallback(params: URLSearchParams, state: OAuthState | null, requestId: string): Promise<Result> {
  if (params.get("error")) {
    // se a Meta devolve o state no erro (pendencias-tecnicas.md, B3.8)
    log(requestId, "autorizar", "negado_pelo_usuario", {
      state_presente: params.get("state") !== null,
      state_valido: state !== null,
    });
    return { outcome: "denied" };
  }

  if (!state) {
    log(requestId, "state", "invalido_ou_expirado");
    return { outcome: "invalid" };
  }

  // B42: o papel pela actor_workspace_access (nunca memberships direto): a equipe sem verificação não passa e a empresa
  // arquivada volta workspace_archived
  const { data: access, error: accessError } = await supabase.rpc("actor_workspace_access", {
    p_actor: state.user_id,
    p_workspace_id: state.workspace_id,
  });
  if (accessError) throw accessError;
  const accessStatus = access && typeof access === "object" ? (access as Record<string, unknown>).status : null;
  const accessRole = access && typeof access === "object" ? (access as Record<string, unknown>).role : null;
  if (accessStatus === "workspace_archived") {
    log(requestId, "permissao", "empresa_arquivada");
    return { outcome: "workspace_archived" };
  }
  if (accessStatus !== "ok" || accessRole !== "admin") {
    log(requestId, "permissao", "nao_e_admin");
    return { outcome: "forbidden" };
  }

  // A Meta pode anexar "#_" ao code.
  const code = (params.get("code") ?? "").replace(/#_$/, "");
  if (!code) {
    log(requestId, "code", "ausente");
    return { outcome: "invalid" };
  }

  const appId = Deno.env.get("MW_INSTAGRAM_APP_ID") ?? "";
  const appSecret = Deno.env.get("MW_INSTAGRAM_APP_SECRET") ?? "";
  if (!appId || !appSecret) throw new Error("MW_INSTAGRAM_APP_ID ou MW_INSTAGRAM_APP_SECRET ausente");

  // 1. code → token curto
  const shortRes = await metaFetch("token_curto", TOKEN_URL, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: appId,
      client_secret: appSecret,
      grant_type: "authorization_code",
      redirect_uri: REDIRECT_URI,
      code,
    }).toString(),
  });
  // A resposta vem na raiz ou dentro de data[0], conforme a versão da doc.
  const shortData = Array.isArray(shortRes.data) && isObject(shortRes.data[0]) ? shortRes.data[0] : shortRes;
  const shortToken = str(shortData.access_token);
  if (!shortToken) throw new MetaCallError("token_curto", "sem_access_token", null);

  // 2. token curto → token longo. Esta chamada só aceita token e secret na query (doc da Meta).
  const longUrl = new URL(`${GRAPH_URL}/access_token`);
  longUrl.search = new URLSearchParams({
    grant_type: "ig_exchange_token",
    client_secret: appSecret,
    access_token: shortToken,
  }).toString();
  const longRes = await metaFetch("token_longo", longUrl.toString(), { method: "GET" });
  const longToken = str(longRes.access_token);
  const expiresIn = typeof longRes.expires_in === "number" ? longRes.expires_in : null;
  if (!longToken || expiresIn === null) throw new MetaCallError("token_longo", "sem_access_token", null);

  // 3. perfil: guardar user_id, não id
  const me = await metaFetch(
    "perfil",
    `${GRAPH_URL}/${GRAPH_VERSION}/me?fields=user_id,username,name,profile_picture_url,account_type`,
    { method: "GET", headers: { Authorization: `Bearer ${longToken}` } },
  );
  const igUserId = idString(me.user_id);
  if (!igUserId) throw new MetaCallError("perfil", "sem_user_id", null);
  const accountType = str(me.account_type);
  if (!accountType || !VALID_ACCOUNT_TYPES.includes(accountType)) {
    log(requestId, "perfil", "conta_nao_profissional");
    return { outcome: "not_professional" };
  }

  // 4. grava conta e token (Vault) numa única RPC
  const { data: saved, error: saveError } = await supabase.rpc("save_ig_connection", {
    p_workspace_id: state.workspace_id,
    p_ig_user_id: igUserId,
    p_username: str(me.username),
    p_name: str(me.name),
    p_profile_picture_url: str(me.profile_picture_url),
    p_account_type: accountType,
    p_token: longToken,
    p_token_expires_at: new Date(Date.now() + expiresIn * 1000).toISOString(),
  });
  if (saveError) throw saveError;
  const row = (saved as { ig_account_id: string | null; result: string }[] | null)?.[0];
  if (!row) throw new Error("save_ig_connection sem retorno");
  if (row.result === "already_connected") {
    log(requestId, "gravar", "ja_conectada_em_outro_workspace");
    return { outcome: "already_connected" };
  }
  if (row.result === "limit_reached") {
    log(requestId, "gravar", "limite_de_contas_do_workspace");
    return { outcome: "limit_reached" };
  }
  if ((row.result !== "connected" && row.result !== "reconnected") || !row.ig_account_id) {
    throw new Error(`save_ig_connection: resultado inesperado ${row.result}`);
  }
  const outcome: Outcome = row.result;

  // 5. assina os webhooks da conta; falha aqui não desfaz a conexão
  const webhookOk = await subscribeWebhooks(requestId, longToken, row.ig_account_id, state.workspace_id);
  if (!webhookOk) {
    const { error: notifyError } = await supabase.from("notifications").insert({
      workspace_id: state.workspace_id,
      user_id: state.user_id,
      kind: "ig_webhook_subscribe_failed",
      body: "A conta do Instagram foi conectada, mas os eventos ainda não estão ativos. Conecte a conta de novo para tentar outra vez.",
    }).select("id");
    if (notifyError) log(requestId, "notificacao", "erro", errorInfo(notifyError));
  }

  log(requestId, "fim", outcome, { webhook_subscribed: webhookOk });
  return { outcome, webhookInactive: !webhookOk };
}

async function subscribeWebhooks(
  requestId: string,
  token: string,
  igAccountId: string,
  workspaceId: string,
): Promise<boolean> {
  try {
    const url = `${GRAPH_URL}/${GRAPH_VERSION}/me/subscribed_apps?subscribed_fields=${SUBSCRIBED_FIELDS}`;
    const res = await metaFetch("subscribed_apps", url, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}` },
    });
    if (res.success !== true) throw new MetaCallError("subscribed_apps", "sem_success", null);
  } catch (err) {
    if (err instanceof MetaCallError) {
      log(requestId, err.etapa, "erro_meta", { code: metaCode(err.code), error_subcode: metaCode(err.subcode) });
    } else {
      log(requestId, "subscribed_apps", "erro", errorInfo(err));
    }
    // Reconexão não pode herdar true da conexão anterior.
    const { error: resetError } = await supabase
      .from("ig_accounts")
      .update({ webhook_subscribed: false })
      .eq("id", igAccountId)
      .eq("workspace_id", workspaceId)
      .select("id");
    if (resetError) log(requestId, "webhook_subscribed", "erro", errorInfo(resetError));
    return false;
  }

  const { error } = await supabase
    .from("ig_accounts")
    .update({ webhook_subscribed: true })
    .eq("id", igAccountId)
    .eq("workspace_id", workspaceId)
    .select("id");
  if (error) {
    log(requestId, "webhook_subscribed", "erro", errorInfo(error));
    return false;
  }
  return true;
}

// Uma chamada, timeout de 10 s, sem retry. Nunca loga URL, corpo ou token.
async function metaFetch(etapa: string, url: string, init: RequestInit): Promise<Record<string, unknown>> {
  let res: Response;
  try {
    res = await fetch(url, { ...init, signal: AbortSignal.timeout(META_TIMEOUT_MS) });
  } catch (err) {
    const reason = err instanceof DOMException && err.name === "TimeoutError" ? "timeout" : "rede";
    throw new MetaCallError(etapa, reason, null);
  }
  let body: unknown = null;
  try {
    body = await res.json();
  } catch {
    // corpo não JSON
  }
  const data = isObject(body) ? body : {};
  const error = isObject(data.error) ? data.error : null;
  if (!res.ok || error) {
    // Graph: { error: { code, error_subcode } }; api.instagram.com: { code, error_type }
    throw new MetaCallError(etapa, error?.code ?? data.code ?? res.status, error?.error_subcode ?? null);
  }
  return data;
}

// Texto puro: o gateway do Supabase troca text/html por text/plain. Só sem origem válida no state (B3.8).
const PAGES: Record<Outcome, { status: number; text: string }> = {
  connected: { status: 200, text: "Conta do Instagram conectada, pode fechar esta janela." },
  reconnected: { status: 200, text: "Conta do Instagram reconectada, pode fechar esta janela." },
  denied: { status: 400, text: "Conexão cancelada: a autorização no Instagram não foi concedida." },
  invalid: { status: 400, text: "Link de conexão inválido ou expirado, comece a conexão de novo." },
  forbidden: { status: 403, text: "Só administradores do workspace podem conectar contas do Instagram." },
  already_connected: { status: 409, text: "Esta conta do Instagram já está conectada a outro workspace." },
  not_professional: {
    status: 422,
    text: "Esta conta não é profissional, mude para Empresa ou Criador de conteúdo no Instagram e tente de novo.",
  },
  failed: { status: 500, text: "Não foi possível conectar a conta, tente de novo em alguns minutos." },
  limit_reached: { status: 409, text: "Este workspace já tem 3 contas do Instagram conectadas, o limite." },
  workspace_archived: { status: 403, text: "Esta empresa está arquivada." },
};

function page(result: Result): Response {
  const base = PAGES[result.outcome];
  const text = result.webhookInactive ? "Conta do Instagram conectada, mas os eventos ainda não estão ativos." : base.text;
  return new Response(text, {
    status: base.status,
    headers: {
      "content-type": "text/plain; charset=utf-8",
      "cache-control": "no-store",
      "referrer-policy": "no-referrer",
    },
  });
}

function log(requestId: string, etapa: string, motivo: string, extra: Record<string, unknown> = {}): void {
  console.log(JSON.stringify({ msg: "mw-ig-oauth-callback", requestId, etapa, motivo, ...extra }));
}

// L.45: code e error_subcode vêm da Meta (terceiro): no log só inteiro seguro ou um literal nosso; ausente fica null;
// qualquer outra coisa (texto, número quebrado ou grande demais) vira "sem_codigo"
const OUR_META_CODES = ["timeout", "rede", "sem_access_token", "sem_user_id", "sem_success"];
function metaCode(value: unknown): number | string | null {
  if (value === null || value === undefined) return null;
  if (typeof value === "number" && Number.isSafeInteger(value)) return value;
  if (typeof value === "string" && OUR_META_CODES.includes(value)) return value;
  return "sem_codigo";
}

function str(value: unknown): string | null {
  return typeof value === "string" && value !== "" ? value : null;
}

function idString(value: unknown): string | null {
  if (typeof value === "number") return String(value);
  return str(value);
}

function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
