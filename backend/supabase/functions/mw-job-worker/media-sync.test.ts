import { assertEquals } from "jsr:@std/assert@1";
import { sendMessage, sendPrivateReply, sendPublicReply } from "../_shared/ig-send.ts";
import { createHandlers, type Job } from "./handlers.ts";
import type { Rpc } from "./worker.ts";

const ACCOUNT = "0f0f0f0f-0000-4000-8000-000000000001";
const TOKEN = "token-da-conta-secreto";
const ISSUED = "2026-09-01T12:00:00.123456+00:00";
const JOB: Job = {
  id: 11,
  workspace_id: "w1",
  kind: "ig_media_sync",
  payload: { ig_account_id: ACCOUNT },
  attempts: 1,
  max_attempts: 5,
  claim_token: "claim-11",
};

type Request = { url: URL; auth: string | null; signal: AbortSignal | null | undefined };

// posts da página n, com n * 50 de deslocamento
const posts = (page: number, count: number) =>
  Array.from({ length: count }, (_, i) => ({
    id: `m${page * 50 + i + 1}`,
    media_type: "IMAGE",
    timestamp: "2026-09-29T10:00:00+0000",
  }));
// página com next e cursor after "c<n>"
const pageWithNext = (page: number, count: number) =>
  Response.json({ data: posts(page, count), paging: { cursors: { after: `c${page + 1}` }, next: `https://graph.instagram.com/next${page}` } });

// claim: a reserva da foto (B3.17) passa e o save grava
function world(
  respond: (req: Request, n: number) => Response,
  opts: { rpcError?: string; connected?: boolean; claim?: boolean } = {},
) {
  const calls: { fn: string; args: Record<string, unknown>; signal: AbortSignal }[] = [];
  const requests: Request[] = [];
  const logs: Record<string, unknown>[] = [];
  const rpc: Rpc = (fn, args, signal) => {
    calls.push({ fn, args, signal });
    if (opts.rpcError) return Promise.resolve({ data: null, error: { message: opts.rpcError } });
    const data = fn === "get_ig_token_for_sync"
      ? (opts.connected ?? true) ? { token: TOKEN, token_issued_at: ISSUED } : null
      : fn === "upsert_ig_media"
      ? (args.p_items as unknown[]).length
      : opts.claim && (fn === "claim_ig_account_profile_refresh" || fn === "save_ig_account_picture")
      ? true
      : "needs_reconnect";
    return Promise.resolve({ data, error: null });
  };
  const fakeFetch: typeof fetch = (input, init) => {
    const req = { url: new URL(String(input)), auth: new Headers(init?.headers).get("Authorization"), signal: init?.signal };
    requests.push(req);
    try {
      return Promise.resolve(respond(req, requests.length));
    } catch (err) {
      return Promise.reject(err);
    }
  };
  const handler = createHandlers({
    rpc,
    log: (_level, entry) => logs.push(entry),
    send: { sendPrivateReply, sendMessage, sendPublicReply },
    fetch: fakeFetch,
    now: () => new Date(),
    enqueueJob: () => Promise.resolve({ error: null }),
    listTriggers: () => Promise.resolve({ data: [], error: null }),
    mediaPostedAt: () => Promise.resolve({ data: null, error: null }),
    eventReceivedAt: () => Promise.resolve({ data: null, error: null }),
    evolutionLogout: () => Promise.reject(new Error("sem Evolution no teste")),
  }).ig_media_sync;
  return { handler, calls, requests, logs };
}

// o token nunca em log, no erro do job nem na URL
function assertNoToken(w: { logs: unknown; requests: Request[] }, result: unknown) {
  const text = JSON.stringify([w.logs, result, w.requests.map((r) => r.url.href)]);
  assertEquals(text.includes(TOKEN), false);
}

Deno.test("ig_media_sync: segue a paginação até 200 posts e grava tudo numa chamada", async () => {
  // a Meta sempre tem mais: para em 4 páginas de 50
  const w = world((_req, n) => pageWithNext(n - 1, 50));
  const signal = new AbortController().signal;

  const result = await w.handler(JOB, signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(w.requests.length, 4);
  assertEquals(w.requests.map((r) => r.url.searchParams.get("after")), [null, "c1", "c2", "c3"]);
  const first = w.requests[0];
  assertEquals([first.url.origin, first.url.pathname.endsWith("/me/media")], ["https://graph.instagram.com", true]);
  assertEquals([first.url.searchParams.get("fields"), first.url.searchParams.get("limit")], [
    "id,caption,media_type,media_url,thumbnail_url,permalink,timestamp",
    "50",
  ]);
  assertEquals(w.requests.every((r) => r.auth === `Bearer ${TOKEN}` && r.signal === signal), true);
  // a reserva da foto (B3.17) vem depois dos posts; aqui ela não passa e não há chamada a mais à Meta
  assertEquals(w.calls.map((c) => c.fn), ["get_ig_token_for_sync", "upsert_ig_media", "claim_ig_account_profile_refresh"]);
  const items = w.calls[1].args.p_items as { id: string }[];
  assertEquals([items.length, items[0].id, items[199].id], [200, "m1", "m200"]);
  assertEquals(w.calls.every((c) => c.signal === signal), true);
  assertNoToken(w, result);
});

Deno.test("ig_media_sync: sem next para na página e grava o que veio", async () => {
  const w = world((_req, n) => n === 1 ? pageWithNext(0, 50) : Response.json({ data: posts(1, 10), paging: {} }));

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals([w.requests.length, (w.calls[1].args.p_items as unknown[]).length], [2, 60]);
});

Deno.test("ig_media_sync: 190 vai para fail_ig_token_refresh com a emissão lida, sem gravar e sem retry", async () => {
  const w = world((_req, n) =>
    n === 1
      ? pageWithNext(0, 50)
      : Response.json({ error: { code: 190, message: `Invalid OAuth access token ${TOKEN}` } }, { status: 400 })
  );

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: false, retry: false, error: "a Meta recusou a leitura dos posts (HTTP 400, código 190)" });
  assertEquals(w.calls.map((c) => c.fn), ["get_ig_token_for_sync", "fail_ig_token_refresh"]);
  assertEquals(w.calls[1].args, {
    p_ig_account_id: ACCOUNT,
    p_workspace_id: "w1",
    p_invalid_token: true,
    p_expected_issued_at: ISSUED,
  });
  assertNoToken(w, result);
});

Deno.test("ig_media_sync: erro transitório falha com retry, sem gravar e sem marcar a conta", async () => {
  const cases: { respond: () => Response; error: string }[] = [
    {
      respond: () => {
        throw new TypeError("error sending request for url (https://graph.instagram.com/v26.0/me/media?fields=id)");
      },
      error: "falha de rede: TypeError",
    },
    {
      respond: () => Response.json({ error: { code: 2, message: "Service temporarily unavailable" } }, { status: 503 }),
      error: "a Meta recusou a leitura dos posts (HTTP 503, código 2)",
    },
    {
      respond: () => Response.json({ error: { code: 4, message: "Application request limit reached" } }, { status: 400 }),
      error: "a Meta recusou a leitura dos posts (HTTP 400, código 4)",
    },
    { respond: () => Response.json({ paging: {} }), error: "resposta da Meta sem lista de posts" },
  ];
  for (const c of cases) {
    const w = world(c.respond);

    const result = await w.handler(JOB, new AbortController().signal, "req-1");

    assertEquals(result, { ok: false, retry: true, error: c.error });
    assertEquals(w.calls.map((call) => call.fn), ["get_ig_token_for_sync", "claim_ig_account_profile_refresh"]);
    assertNoToken(w, result);
  }
});

Deno.test("ig_media_sync: com a reserva passando, erro transitório renova a foto e o 190 não", async () => {
  const picture = "https://scontent-gru2-1.cdninstagram.com/v/foto.jpg?oe=6712C4D5";
  const transient = world(
    (req) =>
      req.url.pathname.endsWith("/me/media")
        ? Response.json({ error: { code: 2, message: "Service temporarily unavailable" } }, { status: 503 })
        : Response.json({ profile_picture_url: picture }),
    { claim: true },
  );

  const result = await transient.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: false, retry: true, error: "a Meta recusou a leitura dos posts (HTTP 503, código 2)" });
  assertEquals(transient.requests.map((r) => r.url.pathname), ["/v26.0/me/media", "/v26.0/me"]);
  assertEquals(transient.calls.map((c) => c.fn), [
    "get_ig_token_for_sync",
    "claim_ig_account_profile_refresh",
    "save_ig_account_picture",
  ]);
  assertEquals(transient.calls[2].args.p_url, picture);
  assertNoToken(transient, result);

  const invalid = world(
    () => Response.json({ error: { code: 190, message: `Invalid OAuth access token ${TOKEN}` } }, { status: 400 }),
    { claim: true },
  );

  const invalidResult = await invalid.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(invalidResult, { ok: false, retry: false, error: "a Meta recusou a leitura dos posts (HTTP 400, código 190)" });
  assertEquals(invalid.requests.map((r) => r.url.pathname), ["/v26.0/me/media"]);
  assertEquals(invalid.calls.map((c) => c.fn), ["get_ig_token_for_sync", "fail_ig_token_refresh"]);
  assertNoToken(invalid, invalidResult);
});

Deno.test("ig_media_sync: conta fora de connected conclui sem HTTP", async () => {
  const w = world(() => pageWithNext(0, 50), { connected: false });

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals([w.calls.map((c) => c.fn), w.requests.length], [["get_ig_token_for_sync"], 0]);
});

Deno.test("ig_media_sync: erro do banco volta com retry sem chamar a Meta", async () => {
  const w = world(() => pageWithNext(0, 50), { rpcError: "deadlock detected" });

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(w.requests.length, 0);
});

Deno.test("ig_media_sync: payload sem ig_account_id falha sem retry e sem rpc", async () => {
  for (const payload of [{}, null, { ig_account_id: 1 }, { ig_account_id: "" }]) {
    const w = world(() => pageWithNext(0, 50));

    const result = await w.handler({ ...JOB, payload }, new AbortController().signal, "req-1");

    assertEquals(result, { ok: false, retry: false, error: "payload sem ig_account_id" });
    assertEquals([w.calls.length, w.requests.length], [0, 0]);
  }
});

Deno.test("L.43: isca: erro do banco com dado de cliente, nome, telefone, URL e token não vai para o log nem para o retorno do job", async () => {
  const bait = `duplicate key value violates unique constraint "x" Key (email)=(x@y.com) Maria Souza 5581999990000 ` +
    "https://cdn.exemplo/a?token=1 EAAGcanario";
  const w = world(() => pageWithNext(0, 50), { rpcError: bait });
  const result = await w.handler(JOB, new AbortController().signal, "req-1");
  assertEquals(result, { ok: false, retry: true, error: "falha: desconhecido" });
  const all = JSON.stringify([w.logs, result]);
  for (const c of ["x@y.com", "Maria Souza", "5581999990000", "https://cdn.exemplo", "EAAGcanario", "Key (email)"]) {
    assertEquals(all.includes(c), false, c);
  }
});

// ---- B10c2: 368 com subcódigo nas leituras de posts volta ao comportamento de antes da B10c (sem retry) ----
Deno.test("B10c2: 368 com 1545041, 2018028 ou 2018001 em fetchPostTime e na lista de posts não é transitório (como antes da B10c)", async () => {
  const { fetchPostTime, listMediaSince } = await import("./media-sync.ts");
  for (const sub of [1545041, 2018028, 2018001]) {
    const meta = () => Response.json({ error: { code: 368, error_subcode: sub, message: "bloqueado" } }, { status: 400 });
    const deps = {
      rpc: (fn: string) => Promise.resolve({ data: fn === "get_ig_token_for_sync" ? { token: TOKEN } : null, error: null }),
      fetch: (() => Promise.resolve(meta())) as typeof fetch,
      log: () => {},
    };
    const post = await fetchPostTime(ACCOUNT, "w1", "m1", new AbortController().signal, deps as never);
    assertEquals(post, { ok: false, transient: false, reason: "a Meta recusou a leitura do post (HTTP 400, código 368)" }, String(sub));
    const list = await listMediaSince(ACCOUNT, "w1", 0, new AbortController().signal, deps as never);
    assertEquals(list, { ok: false, transient: false, reason: "a Meta recusou a leitura dos posts (HTTP 400, código 368)" }, String(sub));
  }
  // 368 sem subcódigo segue transitório, como antes
  const plain = {
    rpc: (fn: string) => Promise.resolve({ data: fn === "get_ig_token_for_sync" ? { token: TOKEN } : null, error: null }),
    fetch: (() => Promise.resolve(Response.json({ error: { code: 368, message: "bloqueado" } }, { status: 400 }))) as typeof fetch,
    log: () => {},
  };
  const plainPost = await fetchPostTime(ACCOUNT, "w1", "m1", new AbortController().signal, plain as never);
  assertEquals(!plainPost.ok && plainPost.transient, true);
});

// ---- B10e: o workspace do job vai em toda RPC por conta ----
Deno.test("B10e: ig_media_sync leva o workspace do job em get_ig_token_for_sync, upsert_ig_media, foto e 190", async () => {
  const picture = "https://scontent-gru2-1.cdninstagram.com/v/foto.jpg?oe=6712C4D5";
  const ok = world(
    (req) =>
      req.url.pathname.endsWith("/me/media")
        ? Response.json({ data: posts(0, 3), paging: {} })
        : Response.json({ profile_picture_url: picture }),
    { claim: true },
  );
  await ok.handler(JOB, new AbortController().signal, "req-1");
  const invalid = world(() => Response.json({ error: { code: 190, message: "x" } }, { status: 400 }), { claim: true });
  await invalid.handler(JOB, new AbortController().signal, "req-1");
  const calls = [...ok.calls, ...invalid.calls];
  assertEquals([...new Set(calls.map((c) => c.fn))].sort(), [
    "claim_ig_account_profile_refresh",
    "fail_ig_token_refresh",
    "get_ig_token_for_sync",
    "save_ig_account_picture",
    "upsert_ig_media",
  ]);
  assertEquals(calls.filter((c) => c.args.p_workspace_id !== "w1").map((c) => c.fn), []);
});

Deno.test("B10e: listMediaSince e fetchPostTime levam o workspace recebido em get_ig_token_for_sync e upsert_ig_media", async () => {
  const { fetchPostTime, listMediaSince } = await import("./media-sync.ts");
  const seen: [string, unknown][] = [];
  const deps = (body: unknown) => ({
    rpc: (fn: string, args: Record<string, unknown>) => {
      seen.push([fn, args.p_workspace_id]);
      return Promise.resolve({ data: fn === "get_ig_token_for_sync" ? { token: TOKEN } : 1, error: null });
    },
    fetch: (() => Promise.resolve(Response.json(body))) as typeof fetch,
    log: () => {},
  });
  await listMediaSince(ACCOUNT, "w1", 0, new AbortController().signal, deps({ data: posts(0, 2), paging: {} }) as never);
  await fetchPostTime(ACCOUNT, "w1", "m1", new AbortController().signal,
    deps({ id: "m1", timestamp: "2026-09-29T10:00:00+0000" }) as never);
  assertEquals(seen, [
    ["get_ig_token_for_sync", "w1"],
    ["upsert_ig_media", "w1"],
    ["get_ig_token_for_sync", "w1"],
    ["upsert_ig_media", "w1"],
  ]);
});
