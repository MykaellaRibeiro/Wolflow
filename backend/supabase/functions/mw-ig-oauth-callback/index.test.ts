// deno test --allow-env --allow-read supabase/functions/mw-ig-oauth-callback/index.test.ts
// L.45: erro do banco, do Vault e da Meta com isca (e-mail, telefone, URL, token, "Key (email)=(...)") não aparece no
// log nem na resposta; o log leva só o código. Deno.serve e fetch simulados: nada sai da máquina e o index.ts não muda.
import { assertEquals } from "jsr:@std/assert@1";
import { signOAuthState } from "../_shared/oauth-state.ts";

const SUPABASE = "http://supabase.teste";
const SECRET = "test-state-secret";
const ORIGIN = "http://localhost:8080";
const WS = "11111111-1111-4111-8111-111111111111";
const USER = "22222222-2222-4222-8222-222222222222";
const ACCOUNT = "33333333-3333-4333-8333-333333333333";
const BAIT = "Key (email)=(maria.souza@exemplo.com) já existe; telefone 5581999990000; " +
  "https://x.exemplo/?access_token=EAAGcanario; Maria Souza";
const BAIT_RE = /maria|souza|5581999990000|x\.exemplo|access_token=|EAAG|Key \(/i;

Deno.env.set("SUPABASE_URL", SUPABASE);
Deno.env.set("SUPABASE_SERVICE_ROLE_KEY", "service-role-teste");
Deno.env.set("MW_OAUTH_STATE_SECRET", SECRET);
Deno.env.set("MW_INSTAGRAM_APP_ID", "app-teste");
Deno.env.set("MW_INSTAGRAM_APP_SECRET", "secret-teste");

// cenário: o que cada chamada responde; null = sucesso
type Fail = { status: number; body: unknown } | null;
type Scenario = { membership?: Fail; save?: Fail; token?: Fail; subscribe?: Fail; reset?: Fail; mark?: Fail; notify?: Fail };
let scenario: Scenario = {};

const pgError = (code: string): Fail => ({ status: 400, body: { code, message: BAIT, details: BAIT, hint: BAIT } });
const metaError = (code: number): Fail => ({
  status: 400,
  body: { error: { message: BAIT, type: "OAuthException", code, error_subcode: 463, error_user_msg: BAIT, fbtrace_id: "x" } },
});

// code e error_subcode quaisquer (L.45: só inteiro seguro ou literal nosso entram no log)
const metaRaw = (code: unknown, subcode: unknown): Fail => ({
  status: 400,
  body: { error: { message: BAIT, type: "OAuthException", code, error_subcode: subcode } },
});

function respond(fail: Fail | undefined, ok: unknown): Response {
  return fail ? Response.json(fail.body, { status: fail.status }) : Response.json(ok);
}

globalThis.fetch = ((input: string | URL | Request, init?: RequestInit) => {
  const url = new URL(input instanceof Request ? input.url : String(input));
  const method = (init?.method ?? (input instanceof Request ? input.method : "GET")).toUpperCase();
  const path = url.pathname;
  let res: Response;
  // B42: o papel pela actor_workspace_access
  if (url.origin === SUPABASE && path === "/rest/v1/rpc/actor_workspace_access") {
    res = respond(scenario.membership, { status: "ok", role: "admin" });
  } else if (url.origin === SUPABASE && path === "/rest/v1/rpc/save_ig_connection") {
    res = respond(scenario.save, [{ ig_account_id: ACCOUNT, result: "connected" }]);
  } else if (url.origin === SUPABASE && path === "/rest/v1/ig_accounts" && method === "PATCH") {
    const marking = /webhook_subscribed":true/.test(String(init?.body ?? ""));
    res = respond(marking ? scenario.mark : scenario.reset, [{ id: ACCOUNT }]);
  } else if (url.origin === SUPABASE && path === "/rest/v1/notifications") {
    res = respond(scenario.notify, [{ id: "44444444-4444-4444-8444-444444444444" }]);
  } else if (url.host === "api.instagram.com") {
    res = respond(scenario.token, { access_token: "curto", user_id: 1789 });
  } else if (url.host === "graph.instagram.com" && path === "/access_token") {
    res = Response.json({ access_token: "longo", expires_in: 5184000 });
  } else if (url.host === "graph.instagram.com" && path.endsWith("/me")) {
    res = Response.json({ user_id: "1789", username: "conta_teste", account_type: "BUSINESS" });
  } else if (url.host === "graph.instagram.com" && path.endsWith("/me/subscribed_apps")) {
    res = respond(scenario.subscribe, { success: true });
  } else {
    res = new Response("rota não simulada", { status: 599 });
  }
  return Promise.resolve(res);
}) as typeof fetch;

let handler: ((req: Request) => Response | Promise<Response>) | null = null;
(Deno as { serve: unknown }).serve = (h: (req: Request) => Response | Promise<Response>) => {
  handler = h;
  return { finished: Promise.resolve(), shutdown: () => Promise.resolve() };
};
await import("./index.ts");

async function call(s: Scenario, withOrigin: boolean): Promise<{ res: Response; body: string; logs: string[] }> {
  scenario = s;
  const state = await signOAuthState(
    withOrigin ? { workspace_id: WS, user_id: USER, origin: ORIGIN } : { workspace_id: WS, user_id: USER },
    SECRET,
  );
  const logs: string[] = [];
  const original = { log: console.log, error: console.error, warn: console.warn };
  console.log = console.error = console.warn = (...a: unknown[]) => void logs.push(a.map(String).join(" "));
  try {
    const url = `${SUPABASE}/functions/v1/mw-ig-oauth-callback?code=abc&state=${encodeURIComponent(state)}`;
    const res = await handler!(new Request(url));
    const body = await res.text();
    return { res, body, logs };
  } finally {
    Object.assign(console, original);
  }
}

function noBait(r: { res: Response; body: string; logs: string[] }): void {
  const seen = [r.body, ...[...r.res.headers].map(([k, v]) => `${k}: ${v}`), ...r.logs].join("\n");
  assertEquals(BAIT_RE.test(seen), false, seen);
}

const codes = (logs: string[]) => logs.map((l) => JSON.parse(l)).filter((e) => e.codigo !== undefined).map((e) => `${e.etapa}:${e.codigo}`);

Deno.test("L.45: erro do banco na permissão (isca na mensagem, details e hint): log só com o código, mesmo redirect", async () => {
  const r = await call({ membership: pgError("42501") }, true);
  assertEquals(r.res.status, 303);
  assertEquals(r.res.headers.get("location"), `${ORIGIN}/settings/channels?ig=failed`);
  assertEquals(codes(r.logs), ["inesperado:42501"]);
  noBait(r);
});

Deno.test("L.45: erro do Vault na save_ig_connection (isca): log só com o código, mesma página sem origem", async () => {
  const r = await call({ save: pgError("P0001") }, false);
  assertEquals([r.res.status, r.body], [500, "Não foi possível conectar a conta, tente de novo em alguns minutos."]);
  assertEquals(codes(r.logs), ["inesperado:P0001"]);
  noBait(r);
});

Deno.test("L.45: erro da Meta no token (isca na message e no error_user_msg): log com o código da Meta, sem texto", async () => {
  const r = await call({ token: metaError(190) }, true);
  assertEquals(r.res.headers.get("location"), `${ORIGIN}/settings/channels?ig=failed`);
  const meta = r.logs.map((l) => JSON.parse(l)).find((e) => e.motivo === "erro_meta");
  assertEquals([meta?.etapa, meta?.code, meta?.error_subcode], ["token_curto", 190, 463]);
  noBait(r);
});

Deno.test("L.45: webhook da Meta falha, e o reset e o aviso falham no banco (isca): só códigos, mesma resposta", async () => {
  const r = await call({ subscribe: metaError(100), reset: pgError("23514"), notify: pgError("23503") }, false);
  assertEquals([r.res.status, r.body], [200, "Conta do Instagram conectada, mas os eventos ainda não estão ativos."]);
  assertEquals(codes(r.logs), ["webhook_subscribed:23514", "notificacao:23503"]);
  noBait(r);
});

Deno.test("L.45: webhook assinado, mas marcar no banco falha (isca): só o código, mesmo redirect", async () => {
  const r = await call({ mark: pgError("40001"), notify: pgError("XX000") }, true);
  assertEquals(r.res.headers.get("location"), `${ORIGIN}/settings/channels?ig=connected`);
  assertEquals(codes(r.logs), ["webhook_subscribed:40001", "notificacao:XX000"]);
  noBait(r);
});

const metaLogs = (logs: string[]) =>
  logs.map((l) => JSON.parse(l)).filter((e) => e.motivo === "erro_meta").map((e) => [e.etapa, e.code, e.error_subcode]);

Deno.test("L.45: code e error_subcode da Meta com texto-isca, número grande, negativo e quebrado: só inteiro seguro ou sem_codigo", async () => {
  const cases: [unknown, unknown, unknown, unknown][] = [
    ["maria.souza@exemplo.com", "https://x.exemplo/?access_token=EAAGcanario", "sem_codigo", "sem_codigo"],
    ["Key (email)=(maria.souza@exemplo.com)", 1e21, "sem_codigo", "sem_codigo"],
    [-1, 2147483648, -1, 2147483648],
    [190.5, "463", "sem_codigo", "sem_codigo"],
  ];
  for (const [code, subcode, wantCode, wantSub] of cases) {
    // ponto do erro do token (index.ts, catch do Deno.serve)
    const t = await call({ token: metaRaw(code, subcode) }, true);
    assertEquals(t.res.headers.get("location"), `${ORIGIN}/settings/channels?ig=failed`);
    assertEquals(metaLogs(t.logs), [["token_curto", wantCode, wantSub]]);
    noBait(t);
    // ponto do webhook (subscribeWebhooks)
    const w = await call({ subscribe: metaRaw(code, subcode) }, false);
    assertEquals([w.res.status, w.body], [200, "Conta do Instagram conectada, mas os eventos ainda não estão ativos."]);
    assertEquals(metaLogs(w.logs), [["subscribed_apps", wantCode, wantSub]]);
    noBait(w);
  }
});

Deno.test("L.45: os literais nossos seguem no log (webhook sem success: sem_success; subcode ausente: null)", async () => {
  const r = await call({ subscribe: { status: 200, body: { success: false } } }, false);
  assertEquals(metaLogs(r.logs), [["subscribed_apps", "sem_success", null]]);
});

Deno.test("L.45: caminho feliz segue igual (redirect connected, sem log de erro)", async () => {
  const r = await call({}, true);
  assertEquals(r.res.status, 303);
  assertEquals(r.res.headers.get("location"), `${ORIGIN}/settings/channels?ig=connected`);
  assertEquals(codes(r.logs), []);
});

Deno.test("L.45: state inválido segue igual (página 400, sem origem, sem isca)", async () => {
  scenario = {};
  const res = await handler!(new Request(`${SUPABASE}/functions/v1/mw-ig-oauth-callback?code=abc&state=${encodeURIComponent(BAIT)}`));
  assertEquals([res.status, await res.text()], [400, "Link de conexão inválido ou expirado, comece a conexão de novo."]);
});

Deno.test("B42: empresa arquivada: redirect ig=workspace_archived (sem origem, página 403) e nada da Meta", async () => {
  const archived = { status: 200, body: { status: "workspace_archived" } };
  const r = await call({ membership: archived }, true);
  assertEquals([r.res.status, r.res.headers.get("location")], [303, `${ORIGIN}/settings/channels?ig=workspace_archived`]);
  const p = await call({ membership: archived }, false);
  assertEquals([p.res.status, p.body], [403, "Esta empresa está arquivada."]);
  const notAdmin = await call({ membership: { status: 200, body: { status: "ok", role: "editor" } } }, true);
  assertEquals(notAdmin.res.headers.get("location"), `${ORIGIN}/settings/channels?ig=forbidden`);
});
