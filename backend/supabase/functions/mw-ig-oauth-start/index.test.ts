// deno test --allow-env --allow-read supabase/functions/mw-ig-oauth-start/index.test.ts
// B10d: erro do banco, da rede ou de configuração com isca (e-mail, telefone, URL, token) não aparece no log nem na
// resposta; o log leva só o código. Deno.serve e fetch simulados: nada sai da máquina. E o config.toml: as Edges que
// validam o JWT no código ficam com verify_jwt = false, como estão publicadas.
import { assert, assertEquals } from "jsr:@std/assert@1";

const SUPABASE = "http://supabase.teste";
const ORIGIN = "http://localhost:8080";
const WS = "11111111-1111-4111-8111-111111111111";
const USER = "22222222-2222-4222-8222-222222222222";
const BAIT = "Key (email)=(maria.souza@exemplo.com) já existe; telefone 5581999990000; " +
  "https://x.exemplo/?access_token=EAAGcanario; Maria Souza";
const BAIT_RE = /maria|souza|5581999990000|x\.exemplo|access_token=|EAAG|Key \(/i;

Deno.env.set("SUPABASE_URL", SUPABASE);
Deno.env.set("SUPABASE_SERVICE_ROLE_KEY", "service-role-teste");
Deno.env.set("MW_OAUTH_STATE_SECRET", "test-state-secret");
Deno.env.set("MW_INSTAGRAM_APP_ID", "app-teste");
Deno.env.set("MW_ALLOWED_ORIGINS", ORIGIN);

// cenário da leitura de memberships: null = sucesso; "rede" = fetch rejeita com a isca
type Fail = { status: number; body: unknown } | "rede" | null;
let membership: Fail = null;

globalThis.fetch = ((input: string | URL | Request, _init?: RequestInit) => {
  const url = new URL(input instanceof Request ? input.url : String(input));
  if (url.origin === SUPABASE && url.pathname === "/auth/v1/user") {
    return Promise.resolve(Response.json({ id: USER, aud: "authenticated", role: "authenticated" }));
  }
  // B42: o papel pela actor_workspace_access
  if (url.origin === SUPABASE && url.pathname === "/rest/v1/rpc/actor_workspace_access") {
    if (membership === "rede") return Promise.reject(new TypeError(BAIT));
    if (membership) return Promise.resolve(Response.json(membership.body, { status: membership.status }));
    return Promise.resolve(Response.json({ status: "ok", role: "admin" }));
  }
  return Promise.resolve(new Response("rota não simulada", { status: 599 }));
}) as typeof fetch;

let handler: ((req: Request) => Response | Promise<Response>) | null = null;
(Deno as { serve: unknown }).serve = (h: (req: Request) => Response | Promise<Response>) => {
  handler = h;
  return { finished: Promise.resolve(), shutdown: () => Promise.resolve() };
};
await import("./index.ts");

async function call(fail: Fail): Promise<{ res: Response; body: string; logs: string[] }> {
  membership = fail;
  const logs: string[] = [];
  const original = { log: console.log, error: console.error, warn: console.warn };
  console.log = console.error = console.warn = (...a: unknown[]) => void logs.push(a.map(String).join(" "));
  try {
    const res = await handler!(new Request(`${SUPABASE}/functions/v1/mw-ig-oauth-start`, {
      method: "POST",
      headers: { authorization: "Bearer jwt-teste", origin: ORIGIN, "content-type": "application/json" },
      body: JSON.stringify({ workspace_id: WS }),
    }));
    return { res, body: await res.text(), logs };
  } finally {
    Object.assign(console, original);
  }
}

// 500 genérico; o log é 1 linha com msg, requestId e código, sem o texto do erro
function onlyCode(r: { res: Response; body: string; logs: string[] }, codigo: string): void {
  assertEquals([r.res.status, r.body], [500, '{"error":"failed"}']);
  assertEquals(r.logs.length, 1);
  const entry = JSON.parse(r.logs[0]);
  assertEquals(Object.keys(entry).sort(), ["codigo", "msg", "requestId"]);
  assertEquals([entry.msg, entry.codigo], ["mw-ig-oauth-start: erro", codigo]);
  const seen = [r.body, ...[...r.res.headers].map(([k, v]) => `${k}: ${v}`), ...r.logs].join("\n");
  assertEquals(BAIT_RE.test(seen), false, seen);
}

Deno.test("B10d oauth-start: admin recebe a URL de autorização", async () => {
  const r = await call(null);
  assertEquals(r.res.status, 200);
  const url = new URL(JSON.parse(r.body).url);
  assertEquals([url.origin + url.pathname, url.searchParams.get("client_id")], [
    "https://www.instagram.com/oauth/authorize",
    "app-teste",
  ]);
  assertEquals(r.logs, []);
});

Deno.test("B10d oauth-start: erro do banco com isca na mensagem, details e hint: log só com o código", async () => {
  const r = await call({ status: 400, body: { code: "40001", message: BAIT, details: BAIT, hint: BAIT } });
  onlyCode(r, "40001");
});

Deno.test("B10d oauth-start: erro de rede com isca: log só com o código", async () => {
  const r = await call("rede");
  const entry = JSON.parse(r.logs[0] ?? "{}");
  assert(typeof entry.codigo === "string" && /^[A-Za-z0-9_]+$/.test(entry.codigo), r.logs[0]);
  onlyCode(r, entry.codigo);
});

Deno.test("B10d oauth-start: sem MW_INSTAGRAM_APP_ID: log só com o código, sem o nome do secret", async () => {
  Deno.env.delete("MW_INSTAGRAM_APP_ID");
  try {
    const r = await call(null);
    onlyCode(r, "Error");
    assertEquals(r.logs[0].includes("MW_INSTAGRAM_APP_ID"), false);
  } finally {
    Deno.env.set("MW_INSTAGRAM_APP_ID", "app-teste");
  }
});

Deno.test("B10d config.toml: verify_jwt = false nas Edges que validam o JWT no código", async () => {
  const toml = await Deno.readTextFile(new URL("../../config.toml", import.meta.url));
  const section = (slug: string) => {
    const lines = toml.replaceAll("\r\n", "\n").split("\n");
    const at = lines.indexOf(`[functions.${slug}]`);
    if (at < 0) return null;
    const end = lines.findIndex((l, i) => i > at && l.startsWith("["));
    return lines.slice(at + 1, end < 0 ? undefined : end).map((l) => l.trim()).filter((l) => l && !l.startsWith("#"));
  };
  for (const slug of ["mw-flow-save", "mw-flow-publish", "mw-flow-asset", "mw-flow-ai", "mw-ig-oauth-start"]) {
    assertEquals(section(slug), ["verify_jwt = false"], slug);
  }
});

Deno.test("B42: empresa arquivada: 403 workspace_archived; papel que não é admin ou none: forbidden", async () => {
  const a = await call({ status: 200, body: { status: "workspace_archived" } });
  assertEquals([a.res.status, JSON.parse(a.body)], [403, { error: "workspace_archived" }]);
  for (const body of [{ status: "ok", role: "editor" }, { status: "none" }]) {
    const r = await call({ status: 200, body });
    assertEquals([r.res.status, JSON.parse(r.body)], [403, { error: "forbidden" }]);
  }
});
