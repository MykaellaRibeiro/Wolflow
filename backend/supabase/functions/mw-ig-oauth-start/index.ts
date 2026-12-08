// Início da conexão do Instagram (B1.4b): admin do workspace recebe a URL de autorização.
// Regra: docs/instagram-integracao.md › Endpoints (Autorizar) e › OAuth state.
import { createClient } from "npm:@supabase/supabase-js@2";
import { corsHeaders, errorCode } from "../_shared/http.ts";
import { signOAuthState } from "../_shared/oauth-state.ts";

// origem: ChatbotX-main/integrations/instagram/src/constants.ts (MIT)
const INSTAGRAM_BUSINESS_SCOPES = [
  "instagram_business_basic",
  "instagram_business_manage_messages",
  "instagram_business_manage_comments",
];
const AUTHORIZE_URL = "https://www.instagram.com/oauth/authorize";
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
// service_role só para validar o JWT e ler o papel pela actor_workspace_access (B42: nunca memberships direto; a equipe
// sem verificação não passa e a empresa arquivada responde 403 { error: "workspace_archived" }).
const supabase = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
});

Deno.serve(async (req) => {
  const cors = corsHeaders(req.headers.get("origin"));
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405, cors);

  const requestId = crypto.randomUUID();
  try {
    const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (!jwt) return json({ error: "unauthorized" }, 401, cors);
    const { data: auth, error: authError } = await supabase.auth.getUser(jwt);
    if (authError || !auth.user) return json({ error: "unauthorized" }, 401, cors);
    const userId = auth.user.id;

    let body: unknown;
    try {
      body = await req.json();
    } catch {
      return json({ error: "invalid_request" }, 400, cors);
    }
    const workspaceId = typeof body === "object" && body !== null
      ? (body as Record<string, unknown>).workspace_id
      : undefined;
    if (typeof workspaceId !== "string" || !UUID_RE.test(workspaceId)) {
      return json({ error: "invalid_request" }, 400, cors);
    }

    const { data: access, error: accessError } = await supabase.rpc("actor_workspace_access", {
      p_actor: userId,
      p_workspace_id: workspaceId,
    });
    if (accessError) throw accessError;
    const status = access && typeof access === "object" ? (access as Record<string, unknown>).status : null;
    const role = access && typeof access === "object" ? (access as Record<string, unknown>).role : null;
    if (status === "workspace_archived") return json({ error: "workspace_archived" }, 403, cors);
    if (status !== "ok" || role !== "admin") return json({ error: "forbidden" }, 403, cors);

    const appId = Deno.env.get("MW_INSTAGRAM_APP_ID");
    if (!appId) throw new Error("MW_INSTAGRAM_APP_ID ausente");
    // origin só quando o Origin está na lista do CORS (B3.8): o callback volta para ela; sem ela, página de texto
    const state = await signOAuthState(
      { workspace_id: workspaceId, user_id: userId, origin: cors["Access-Control-Allow-Origin"] },
      Deno.env.get("MW_OAUTH_STATE_SECRET") ?? "",
    );
    const params = new URLSearchParams({
      client_id: appId,
      redirect_uri: `${SUPABASE_URL}/functions/v1/mw-ig-oauth-callback`,
      response_type: "code",
      scope: INSTAGRAM_BUSINESS_SCOPES.join(","),
      state,
    });
    return json({ url: `${AUTHORIZE_URL}?${params.toString()}` }, 200, cors);
  } catch (err) {
    // só o código: a mensagem do erro pode levar a URL ou dado do banco
    console.error(JSON.stringify({ msg: "mw-ig-oauth-start: erro", requestId, codigo: errorCode(err) }));
    return json({ error: "failed" }, 500, cors);
  }
});

function json(body: Record<string, unknown>, status: number, headers: Record<string, string>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...headers, "content-type": "application/json" },
  });
}
