// deno test --allow-env=MW_ALLOWED_ORIGINS,MW_META_GRAPH_VERSION supabase/functions/mw-ig-comments/
import { assert, assertEquals } from "jsr:@std/assert@1";
import { createHandler, type Deps, MSG, parseInput } from "./handler.ts";

const USER = "aaaaaaaa-0000-4000-8000-000000000001";
const IG = "bbbbbbbb-0000-4000-8000-000000000002";
const WS = "cccccccc-0000-4000-8000-000000000003";
const TOKEN = "IGAAtoken-secreto";
const BASE = "http://local/functions/v1/mw-ig-comments";

type Call = { url: string; method: string; auth: string | null; body: string | null };
function world(
  opts: { role?: boolean; account?: boolean; status?: string; token?: boolean; reply?: () => Response } = {},
) {
  const calls: Call[] = [];
  const logs: Record<string, unknown>[] = [];
  const deps: Deps = {
    userId: (jwt) => Promise.resolve(jwt === "jwt-ok" ? USER : null),
    account: (_jwt, id) =>
      Promise.resolve(opts.account === false || id !== IG ? null : { workspace_id: WS, status: opts.status ?? "connected" }),
    hasRole: (_jwt, ws, roles) => Promise.resolve(opts.role !== false && ws === WS && roles.includes("editor")),
    token: () => Promise.resolve(opts.token === false ? null : TOKEN),
    fetch: (url, init) => {
      calls.push({
        url: String(url),
        method: String(init?.method),
        auth: new Headers(init?.headers).get("authorization"),
        body: init?.body ? String(init.body) : null,
      });
      return Promise.resolve(opts.reply?.() ?? new Response(JSON.stringify({ id: "1789" }), { status: 200 }));
    },
    log: (e) => logs.push(e),
    graphVersion: "v1",
  };
  return { calls, logs, handler: createHandler(deps) };
}
const post = (body: unknown, jwt = "jwt-ok") =>
  new Request(BASE, {
    method: "POST",
    headers: { "content-type": "application/json", ...(jwt ? { authorization: `Bearer ${jwt}` } : {}) },
    body: JSON.stringify(body),
  });
async function call(w: ReturnType<typeof world>, body: unknown, jwt?: string) {
  const res = await w.handler(post(body, jwt));
  return { status: res.status, body: await res.json() };
}
const meta = (status: number, error: Record<string, unknown>) => () =>
  new Response(JSON.stringify({ error }), { status });

Deno.test("parseInput: id da conta em uuid, ids da Meta fechados e o texto aparado", () => {
  assertEquals(parseInput({ action: "list", ig_account_id: IG, media_id: "1789_2" }), { action: "list", ig: IG, media: "1789_2" });
  assertEquals(parseInput({ action: "create", ig_account_id: IG, media_id: "1", text: "  oi  " }), {
    action: "create", ig: IG, media: "1", text: "oi",
  });
  for (
    const bad of [
      { action: "list", ig_account_id: "x", media_id: "1" },
      { action: "list", ig_account_id: IG, media_id: "1/../2" },
      { action: "list", ig_account_id: IG },
      { action: "hide", ig_account_id: IG, comment_id: "1", hidden: "true" },
      { action: "edit", ig_account_id: IG, comment_id: "1", text: "a" },
      { action: "delete", ig_account_id: IG, comment_id: "a b" },
    ]
  ) assertEquals(parseInput(bad), null, JSON.stringify(bad));
});

Deno.test("sem login 401; conta de outro workspace 404; sem papel 403; conta desconectada 409; nada chega à Meta", async () => {
  const a = world();
  assertEquals((await call(a, { action: "list", ig_account_id: IG, media_id: "1" }, "")).status, 401);
  const b = world({ account: false });
  assertEquals(await call(b, { action: "list", ig_account_id: IG, media_id: "1" }), { status: 404, body: { error: MSG.account } });
  const c = world({ role: false });
  assertEquals(await call(c, { action: "delete", ig_account_id: IG, comment_id: "1" }), { status: 403, body: { error: MSG.role } });
  const d = world({ status: "needs_reconnect" });
  assertEquals((await call(d, { action: "list", ig_account_id: IG, media_id: "1" })).status, 409);
  const e = world({ token: false });
  assertEquals((await call(e, { action: "list", ig_account_id: IG, media_id: "1" })).status, 409);
  for (const w of [a, b, c, d, e]) assertEquals(w.calls.length, 0);
});

Deno.test("create, reply, hide e delete: o método, o caminho e o corpo certos, token só no header, uma chamada", async () => {
  const w = world();
  assertEquals(await call(w, { action: "create", ig_account_id: IG, media_id: "55", text: "Nice post" }), {
    status: 200, body: { id: "1789" },
  });
  assertEquals(await call(w, { action: "reply", ig_account_id: IG, comment_id: "66", text: "Thanks!" }), {
    status: 200, body: { id: "1789" },
  });
  assertEquals(w.calls[0], {
    url: "https://graph.instagram.com/v1/55/comments", method: "POST", auth: `Bearer ${TOKEN}`, body: '{"message":"Nice post"}',
  });
  assertEquals(w.calls[1]!.url, "https://graph.instagram.com/v1/66/replies");
  const h = world({ reply: () => new Response('{"success":true}', { status: 200 }) });
  assertEquals((await call(h, { action: "hide", ig_account_id: IG, comment_id: "66", hidden: true })).body, { success: true });
  assertEquals((await call(h, { action: "hide", ig_account_id: IG, comment_id: "66", hidden: false })).status, 200);
  assertEquals((await call(h, { action: "delete", ig_account_id: IG, comment_id: "66" })).body, { success: true });
  assertEquals(h.calls.map((c) => [c.method, c.url]), [
    ["POST", "https://graph.instagram.com/v1/66?hide=true"],
    ["POST", "https://graph.instagram.com/v1/66?hide=false"],
    ["DELETE", "https://graph.instagram.com/v1/66"],
  ]);
  assert(!JSON.stringify([...w.logs, ...h.logs]).includes(TOKEN));
  assert(!JSON.stringify(w.logs).includes("Nice post"));
});

Deno.test("texto de 1 a 2.200 caracteres; vazio e longo não chegam à Meta", async () => {
  const w = world();
  for (const text of ["   ", "x".repeat(2201)]) {
    assertEquals(await call(w, { action: "create", ig_account_id: IG, media_id: "1", text }), { status: 400, body: { error: MSG.text } });
  }
  assertEquals((await call(w, { action: "reply", ig_account_id: IG, comment_id: "1", text: "x".repeat(2200) })).status, 200);
  assertEquals(w.calls.length, 1);
});

Deno.test("list: comentários com respostas, só os campos da tela", async () => {
  const w = world({
    reply: () =>
      new Response(JSON.stringify({
        data: [{
          id: "1", text: "oi", username: "ana", timestamp: "2026-12-02T10:00:00+0000", hidden: false, like_count: 2, from: { id: "9" },
          replies: { data: [{ id: "2", text: "olá", username: "loja", timestamp: "2026-12-02T11:00:00+0000", hidden: true }] },
        }],
      }), { status: 200 }),
  });
  const r = await call(w, { action: "list", ig_account_id: IG, media_id: "55" });
  assertEquals(r.status, 200);
  assertEquals(r.body.comments, [{
    id: "1", text: "oi", username: "ana", timestamp: "2026-12-02T10:00:00+0000", hidden: false, like_count: 2,
    replies: [{ id: "2", text: "olá", username: "loja", timestamp: "2026-12-02T11:00:00+0000", hidden: true, like_count: 0, replies: [] }],
  }]);
  assert(w.calls[0]!.url.startsWith("https://graph.instagram.com/v1/55/comments?fields=id"));
  assertEquals(w.calls[0]!.method, "GET");
});

Deno.test("list: sem username, usa o from.username", async () => {
  const w = world({
    reply: () =>
      new Response(JSON.stringify({ data: [{ id: "5", text: "Time", from: { id: "9", username: "bia" } }, { id: "6", text: "y" }] }), { status: 200 }),
  });
  const r = await call(w, { action: "list", ig_account_id: IG, media_id: "55" });
  const c = r.body.comments as { username: string | null }[];
  assertEquals(c.map((x) => x.username), ["bia", null]);
});

Deno.test("erros da Meta viram a frase e o status certos; sem retry e sem texto da Meta na resposta", async () => {
  const cases: [number, Record<string, unknown>, number, string][] = [
    [400, { code: 190, message: "SEGREDO" }, 409, MSG.auth],
    [403, { code: 200, message: "SEGREDO" }, 403, MSG.permission],
    [400, { code: 4, message: "SEGREDO" }, 429, MSG.limit],
    [400, { code: 100, error_subcode: 33, message: "SEGREDO" }, 404, MSG.gone],
    [500, { message: "SEGREDO" }, 502, MSG.unavailable],
  ];
  for (const [httpStatus, error, status, text] of cases) {
    const w = world({ reply: meta(httpStatus, error) });
    const r = await call(w, { action: "delete", ig_account_id: IG, comment_id: "1" });
    assertEquals([r.status, r.body.error], [status, text]);
    assertEquals(w.calls.length, 1);
    assert(!JSON.stringify([r, w.logs]).includes("SEGREDO"));
  }
  // 2xx sem id: pode ter saído, não repete e avisa
  const w = world({ reply: () => new Response("{}", { status: 200 }) });
  assertEquals((await call(w, { action: "create", ig_account_id: IG, media_id: "1", text: "a" })).status, 502);
});
