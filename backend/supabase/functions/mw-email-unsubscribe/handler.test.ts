// deno test --allow-env=MW_ALLOWED_ORIGINS supabase/functions/mw-email-unsubscribe/handler.test.ts
import { assertEquals } from "jsr:@std/assert@1";
import { BODY_DEADLINE_MS } from "../_shared/http.ts";
import { createHandler, type Deps, MSG, type RpcResult } from "./handler.ts";

// iscas: nenhuma pode aparecer no log nem na resposta
const EMAIL = "isca.pessoa@example.com";
const TOKEN = "a1".repeat(32);
const OTHER = "b2".repeat(32);
const UNKNOWN = "c3".repeat(32);
const BASE = "http://local/functions/v1/mw-email-unsubscribe";

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

// banco simulado com a regra da email_unsubscribe: hash conhecido grava o e-mail na lista do workspace (ok) ou já
// estava (already); desconhecido é invalid. O e-mail volta numa chave a mais, que a Edge tem de descartar
async function fakeDb() {
  const recipients = new Map<string, { ws: string; email: string; from: string }>([
    [await sha256Hex(TOKEN), { ws: "w1", email: EMAIL, from: "Loja Um" }],
    [await sha256Hex(OTHER), { ws: "w1", email: EMAIL, from: "Loja Dois" }],
  ]);
  const list = new Set<string>();
  const calls: Record<string, unknown>[] = [];
  const logs: Record<string, unknown>[] = [];
  let failWith: RpcResult | null = null;
  let answer: unknown = undefined;
  const deps: Deps = {
    rpc(fn, args) {
      calls.push({ fn, ...args });
      if (failWith) return Promise.resolve(failWith);
      if (answer !== undefined) return Promise.resolve({ data: answer, error: null });
      const r = recipients.get(String(args.p_token_hash));
      if (!r) return Promise.resolve({ data: { resultado: "invalid" }, error: null });
      const key = `${r.ws}:${r.email}`;
      const resultado = list.has(key) ? "already" : "ok";
      list.add(key);
      return Promise.resolve({ data: { resultado, from_name: r.from, email: r.email }, error: null });
    },
    log: (entry) => logs.push(entry),
  };
  return {
    deps,
    calls,
    logs,
    list,
    fail(result: RpcResult) {
      failWith = result;
    },
    answer(data: unknown) {
      answer = data;
    },
  };
}

const oneClick = (query: string, extra: RequestInit = {}) =>
  new Request(`${BASE}${query}`, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: "List-Unsubscribe=One-Click",
    ...extra,
  });

async function read(res: Response) {
  return { status: res.status, body: await res.text(), headers: [...res.headers.entries()] };
}

// nenhuma isca no log nem nas respostas; o log só tem msg, requestId e código
function noLeak(texts: string[]) {
  return async () => {
    const baits = [EMAIL, "isca", TOKEN, OTHER, UNKNOWN, await sha256Hex(TOKEN), await sha256Hex(UNKNOWN), "?t="];
    for (const text of texts) for (const bait of baits) assertEquals(text.includes(bait), false, `vazou: ${bait}`);
  };
}

Deno.test("one-click: ok com o from_name e o sha256 do token; repetir dá already; outro token do mesmo e-mail already", async () => {
  const db = await fakeDb();
  const handler = createHandler(db.deps);
  const first = await read(await handler(oneClick(`?t=${TOKEN}`)));
  const again = await read(await handler(oneClick(`?t=${TOKEN}`)));
  const other = await read(await handler(oneClick(`?t=${OTHER}`)));
  assertEquals([first.status, JSON.parse(first.body)], [200, { resultado: "ok", from_name: "Loja Um" }]);
  assertEquals([again.status, JSON.parse(again.body)], [200, { resultado: "already", from_name: "Loja Um" }]);
  assertEquals([other.status, JSON.parse(other.body)], [200, { resultado: "already", from_name: "Loja Dois" }]);
  assertEquals(db.calls, [
    { fn: "email_unsubscribe", p_token_hash: await sha256Hex(TOKEN) },
    { fn: "email_unsubscribe", p_token_hash: await sha256Hex(TOKEN) },
    { fn: "email_unsubscribe", p_token_hash: await sha256Hex(OTHER) },
  ]);
  assertEquals([db.list.size, db.logs], [1, []]);
  await noLeak([first.body, again.body, other.body])();
});

Deno.test("página do front: sem corpo e com JSON vazio, de origem liberada (CORS) e de origem recusada (sem Allow-*)", async () => {
  const db = await fakeDb();
  const handler = createHandler(db.deps);
  const noBody = await handler(new Request(`${BASE}?t=${TOKEN}`, { method: "POST", headers: { origin: "http://localhost:8080" } }));
  const emptyJson = await handler(new Request(`${BASE}?t=${TOKEN}`, {
    method: "POST",
    headers: { origin: "https://outra.example", "content-type": "application/json" },
    body: "{}",
  }));
  assertEquals([noBody.status, await noBody.json()], [200, { resultado: "ok", from_name: "Loja Um" }]);
  assertEquals(noBody.headers.get("access-control-allow-origin"), "http://localhost:8080");
  assertEquals([emptyJson.status, await emptyJson.json()], [200, { resultado: "already", from_name: "Loja Um" }]);
  assertEquals([emptyJson.headers.get("access-control-allow-origin"), emptyJson.headers.get("vary")], [null, "Origin"]);
  const pre = await handler(new Request(BASE, { method: "OPTIONS", headers: { origin: "http://localhost:8080" } }));
  const preBad = await handler(new Request(BASE, { method: "OPTIONS", headers: { origin: "https://outra.example" } }));
  assertEquals([pre.status, pre.headers.get("access-control-allow-methods")], [204, "POST, OPTIONS"]);
  assertEquals([preBad.status, preBad.headers.get("access-control-allow-origin")], [204, null]);
});

Deno.test("token desconhecido e mal formado: a MESMA resposta (status, corpo e cabeçalhos); mal formado não chega ao banco", async () => {
  const db = await fakeDb();
  const handler = createHandler(db.deps);
  const unknown = await read(await handler(oneClick(`?t=${UNKNOWN}`)));
  assertEquals(db.calls.length, 1);
  const malformed = [
    "",
    "?t=",
    `?t=${TOKEN.toUpperCase()}`,
    `?t=${TOKEN.slice(0, 63)}`,
    `?t=${TOKEN}0`,
    `?t=${"g".repeat(64)}`,
    `?t=%20${TOKEN.slice(0, 63)}`,
    `?t=${TOKEN}&t=${TOKEN}`,
    `?t=${"a".repeat(10_000)}`,
    `?token=${TOKEN}`,
  ];
  for (const query of malformed) {
    const res = await read(await handler(oneClick(query)));
    assertEquals(res, unknown, query.slice(0, 40));
  }
  assertEquals([unknown.status, JSON.parse(unknown.body)], [200, { resultado: "invalid" }]);
  assertEquals([db.calls.length, db.list.size, db.logs], [1, 0, []]);
});

Deno.test("só POST: GET, HEAD, PUT e DELETE com token válido dão 405 e não descadastram", async () => {
  const db = await fakeDb();
  const handler = createHandler(db.deps);
  for (const method of ["GET", "HEAD", "PUT", "DELETE"]) {
    const res = await handler(new Request(`${BASE}?t=${TOKEN}`, { method }));
    assertEquals([res.status, res.headers.get("allow")], [405, "POST, OPTIONS"], method);
    if (method !== "HEAD") assertEquals(await res.json(), { error: MSG.method });
  }
  assertEquals([db.calls.length, db.list.size], [0, 0]);
});

Deno.test("corpo acima de 1 MB: 413 depois de ler até o fim, sem chamar o banco", async () => {
  const db = await fakeDb();
  const handler = createHandler(db.deps);
  let read = 0;
  let i = 0;
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (i++ < 3) {
        read += 600_000;
        controller.enqueue(new Uint8Array(600_000));
      } else controller.close();
    },
  });
  const res = await handler(oneClick(`?t=${TOKEN}`, { body }));
  assertEquals([res.status, await res.json(), read], [413, { error: MSG.tooLarge }, 1_800_000]);
  assertEquals([db.calls.length, db.list.size], [0, 0]);
});

Deno.test("corpo parado: 408 no prazo absoluto desde a entrada (relógio injetado), cancelado, sem chamar o banco", async () => {
  const db = await fakeDb();
  // a entrada vê 0; a leitura começa com 50 ms de prazo restante
  const times = [0, BODY_DEADLINE_MS - 50];
  const handler = createHandler({ ...db.deps, now: () => times.shift() ?? BODY_DEADLINE_MS });
  let cancelled = false;
  let sent = false;
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (!sent) {
        sent = true;
        controller.enqueue(new TextEncoder().encode("List-"));
        return;
      }
      return new Promise<void>(() => {});
    },
    cancel() {
      cancelled = true;
    },
  });
  const start = Date.now();
  const res = await handler(oneClick(`?t=${TOKEN}`, { body }));
  const elapsed = Date.now() - start;
  assertEquals([res.status, await res.json(), cancelled], [408, { error: MSG.slow }, true]);
  assertEquals(elapsed >= 40 && elapsed < 1_000, true, String(elapsed));
  assertEquals([db.calls.length, db.list.size], [0, 0]);
});

Deno.test("corpo que quebra no meio: 400 sem chamar o banco", async () => {
  const db = await fakeDb();
  const handler = createHandler(db.deps);
  let i = 0;
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (i++ === 0) controller.enqueue(new TextEncoder().encode("List-"));
      else controller.error(new TypeError("conexão caiu"));
    },
  });
  const res = await handler(oneClick(`?t=${TOKEN}`, { body }));
  assertEquals([res.status, await res.json(), db.calls.length], [400, { error: MSG.invalid }, 0]);
});

Deno.test("erro do banco com isca: 500 genérico; o log só tem msg, requestId e o código", async () => {
  const db = await fakeDb();
  db.fail({ data: null, error: { code: "XX000", message: `falhou para ${EMAIL} com ${TOKEN}` } });
  const handler = createHandler(db.deps);
  const res = await read(await handler(oneClick(`?t=${TOKEN}`)));
  assertEquals([res.status, JSON.parse(res.body)], [500, { error: MSG.internal }]);
  assertEquals(db.logs.length, 1);
  assertEquals(Object.keys(db.logs[0]).sort(), ["codigo", "msg", "requestId"]);
  assertEquals([db.logs[0].msg, db.logs[0].codigo], ["mw-email-unsubscribe: erro", "XX000"]);
  await noLeak([res.body, JSON.stringify(db.logs)])();
});

Deno.test("resposta do banco: só os campos do contrato chegam; fora do contrato dá 500 sem vazar", async () => {
  const cases: [unknown, number, unknown][] = [
    [{ resultado: "ok", from_name: "Loja", email: EMAIL }, 200, { resultado: "ok", from_name: "Loja" }],
    [{ resultado: "already" }, 200, { resultado: "already" }],
    [{ resultado: "invalid", from_name: "Loja", email: EMAIL }, 200, { resultado: "invalid" }],
    [{ resultado: "outro" }, 500, { error: MSG.internal }],
    [{ resultado: "ok", from_name: 7 }, 500, { error: MSG.internal }],
    [{ resultado: "ok", from_name: "" }, 500, { error: MSG.internal }],
    [{ resultado: "ok", from_name: "x".repeat(101) }, 500, { error: MSG.internal }],
    [null, 500, { error: MSG.internal }],
    [[{ resultado: "ok" }], 500, { error: MSG.internal }],
  ];
  for (const [data, status, body] of cases) {
    const db = await fakeDb();
    db.answer(data);
    const res = await read(await createHandler(db.deps)(oneClick(`?t=${TOKEN}`)));
    assertEquals([res.status, JSON.parse(res.body)], [status, body], JSON.stringify(data));
    await noLeak([res.body, JSON.stringify(db.logs)])();
  }
});
