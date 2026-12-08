import { assertEquals } from "jsr:@std/assert@1";
import { sendMessage, sendPrivateReply, sendPublicReply } from "../_shared/ig-send.ts";
import { createHandlers, type Job } from "./handlers.ts";
import type { Rpc } from "./worker.ts";

const ACCOUNT = "0f0f0f0f-0000-4000-8000-000000000001";
const TOKEN = "token-da-conta-secreto";
const ISSUED = "2026-09-01T12:00:00.123456+00:00";
const CONTACTS = [1, 2, 3].map((n) => ({ contact_id: `c${n}`, igsid: `igsid-secreto-${n}` }));
const JOB: Job = {
  id: 21,
  workspace_id: "w1",
  kind: "ig_profile_fetch",
  payload: { ig_account_id: ACCOUNT, contacts: CONTACTS },
  attempts: 1,
  max_attempts: 5,
  claim_token: "claim-21",
};

type Request = { url: URL; auth: string | null; signal: AbortSignal | null | undefined };
const profile = (n: number) => Response.json({ username: `usuario_secreto_${n}`, name: `Nome Secreto ${n}`, id: `x${n}` });
const metaError = (status: number, code: number) =>
  Response.json({ error: { code, message: `erro da Meta com ${TOKEN}` } }, { status });

function world(
  respond: (req: Request, n: number) => Response | Promise<Response>,
  opts: { rpcError?: string; tokenError?: string; connected?: boolean; saveError?: (n: number) => unknown } = {},
) {
  const calls: { fn: string; args: Record<string, unknown>; signal: AbortSignal }[] = [];
  const requests: Request[] = [];
  const logs: Record<string, unknown>[] = [];
  const rpc: Rpc = (fn, args, signal) => {
    calls.push({ fn, args, signal });
    if (fn === "get_ig_token_for_sync") {
      if (opts.tokenError) return Promise.resolve({ data: null, error: { message: opts.tokenError } });
      return Promise.resolve({ data: (opts.connected ?? true) ? { token: TOKEN, token_issued_at: ISSUED } : null, error: null });
    }
    if (opts.rpcError) return Promise.resolve({ data: null, error: { message: opts.rpcError } });
    const saveError = fn === "save_ig_contact_profile" ? opts.saveError?.(calls.filter((c) => c.fn === fn).length) : null;
    if (saveError) return Promise.resolve({ data: null, error: saveError });
    const data = fn === "save_ig_contact_profile" ? args.p_outcome === "ok" && args.p_username !== null : "needs_reconnect";
    return Promise.resolve({ data, error: null });
  };
  const fakeFetch: typeof fetch = async (input, init) => {
    const req = { url: new URL(String(input)), auth: new Headers(init?.headers).get("Authorization"), signal: init?.signal };
    requests.push(req);
    return await respond(req, requests.length);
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
  }).ig_profile_fetch;
  const saves = () => calls.filter((c) => c.fn === "save_ig_contact_profile").map((c) => c.args);
  const summary = () => logs.find((l) => l.msg === "mw-job-worker: ig_profile_fetch");
  return { handler, calls, requests, logs, saves, summary };
}

// nunca token, username, nome ou igsid em log e no erro do job; token nunca na URL
function assertNoSecrets(w: { logs: unknown; requests: Request[] }, result: unknown) {
  const text = JSON.stringify([w.logs, result]);
  for (const secret of [TOKEN, "usuario_secreto", "Nome Secreto", "igsid-secreto"]) assertEquals(text.includes(secret), false);
  assertEquals(w.requests.some((r) => r.url.href.includes(TOKEN)), false);
}

Deno.test("ig_profile_fetch: GET por contato em sequência e grava username e nome de cada um", async () => {
  const w = world((_req, n) => profile(n));
  const signal = new AbortController().signal;

  const result = await w.handler(JOB, signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(w.requests.map((r) => r.url.pathname), ["/v26.0/igsid-secreto-1", "/v26.0/igsid-secreto-2", "/v26.0/igsid-secreto-3"]);
  const first = w.requests[0];
  assertEquals([first.url.origin, first.url.searchParams.get("fields")], ["https://graph.instagram.com", "username,name"]);
  assertEquals(w.requests.every((r) => r.auth === `Bearer ${TOKEN}` && r.signal === signal), true);
  assertEquals(w.calls.map((c) => c.fn), ["get_ig_token_for_sync", ...CONTACTS.map(() => "save_ig_contact_profile")]);
  assertEquals(w.saves()[1], {
    p_ig_account_id: ACCOUNT,
    p_workspace_id: "w1",
    p_contact_id: "c2",
    p_outcome: "ok",
    p_username: "usuario_secreto_2",
    p_name: "Nome Secreto 2",
  });
  assertEquals(w.calls.every((c) => c.signal === signal), true);
  const s = w.summary();
  assertEquals([s?.requestId, s?.workspace_id, s?.job_id, s?.contatos, s?.consultados, s?.ganharam_username, s?.parou], [
    "req-1",
    "w1",
    21,
    3,
    3,
    3,
    null,
  ]);
  assertNoSecrets(w, result);
});

Deno.test("ig_profile_fetch: negação da Meta marca denied sem username e segue o lote", async () => {
  // 230 (consentimento), código fora da tabela e 100 (parâmetro): não retentam
  const w = world((_req, n) => n === 1 ? metaError(400, 230) : n === 2 ? metaError(400, 12345) : metaError(400, 100));

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(w.requests.length, 3);
  assertEquals(w.saves().map((a) => [a.p_contact_id, a.p_outcome, a.p_username, a.p_name]), [
    ["c1", "denied", null, null],
    ["c2", "denied", null, null],
    ["c3", "denied", null, null],
  ]);
  assertEquals(w.summary()?.negados, 3);
  assertNoSecrets(w, result);
});

Deno.test("ig_profile_fetch: transitório marca transient e segue o lote", async () => {
  const w = world((_req, n) => {
    if (n === 1) throw new TypeError("error sending request for url (https://graph.instagram.com/v26.0/igsid-secreto-1)");
    if (n === 2) return metaError(503, 2);
    return new Response("<html>", { status: 200 });
  });

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(w.saves().map((a) => [a.p_contact_id, a.p_outcome]), [["c1", "transient"], ["c2", "transient"], ["c3", "transient"]]);
  assertEquals(w.summary()?.transitorios, 3);
  assertNoSecrets(w, result);
});

Deno.test("ig_profile_fetch: 4, 17 e 613 param o lote sem marcar o contato e o job conclui", async () => {
  for (const code of [4, 17, 613]) {
    const w = world((_req, n) => n === 1 ? profile(1) : metaError(400, code));

    const result = await w.handler(JOB, new AbortController().signal, "req-1");

    assertEquals(result, { ok: true });
    assertEquals(w.requests.length, 2);
    assertEquals(w.saves().map((a) => a.p_contact_id), ["c1"]);
    assertEquals([w.summary()?.consultados, w.summary()?.parou], [2, `limite da Meta (HTTP 400, código ${code})`]);
    assertNoSecrets(w, result);
  }
});

Deno.test("ig_profile_fetch: 368 grava paused, para o lote sem outro GET e o job conclui", async () => {
  const w = world((_req, n) => n === 1 ? profile(1) : metaError(400, 368));

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(w.requests.length, 2);
  assertEquals(w.saves().map((a) => [a.p_contact_id, a.p_outcome, a.p_username, a.p_name]), [
    ["c1", "ok", "usuario_secreto_1", "Nome Secreto 1"],
    ["c2", "paused", null, null],
  ]);
  assertEquals([w.summary()?.consultados, w.summary()?.parou], [2, "conta pausada pela Meta (HTTP 400, código 368)"]);
  assertNoSecrets(w, result);
});

const metaSubError = (code: number, subcode: number) =>
  Response.json({ error: { code, error_subcode: subcode, message: `erro da Meta com ${TOKEN}` } }, { status: 400 });

Deno.test("ig_profile_fetch: 368 com 1545041 no 1º contato marca e pausa numa chamada só (paused_unavailable) e para com um só GET (B8b, B10c)", async () => {
  const w = world(() => metaSubError(368, 1545041));

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(w.requests.length, 1);
  assertEquals(w.saves().map((a) => [a.p_contact_id, a.p_outcome, a.p_username, a.p_name]), [
    ["c1", "paused_unavailable", null, null],
  ]);
  const s = w.summary();
  assertEquals([s?.consultados, s?.indisponiveis, s?.parou], [1, 1, "conta pausada pela Meta (HTTP 400, código 368)"]);
  assertNoSecrets(w, result);
});

Deno.test("ig_profile_fetch: 368 com 2018001, 2018028 ou 33 pausa e para sem marcar o contato (B8b)", async () => {
  for (const subcode of [2018001, 2018028, 33]) {
    const w = world((_req, n) => n === 1 ? profile(1) : metaSubError(368, subcode));

    const result = await w.handler(JOB, new AbortController().signal, "req-1");

    assertEquals(result, { ok: true });
    assertEquals(w.requests.length, 2);
    assertEquals(w.saves().map((a) => [a.p_contact_id, a.p_outcome]), [["c1", "ok"], ["c2", "paused"]]);
    assertEquals([w.summary()?.indisponiveis, w.summary()?.parou], [0, "conta pausada pela Meta (HTTP 400, código 368)"]);
    assertNoSecrets(w, result);
  }
});

Deno.test("ig_profile_fetch: 551 e 1545041 gravam unavailable, permissão grava permission, e o lote segue", async () => {
  const blocked = world((_req, n) =>
    n === 1
      ? metaError(400, 551)
      : n === 2
      ? Response.json({ error: { code: 10, error_subcode: 1545041, message: `erro da Meta com ${TOKEN}` } }, { status: 400 })
      : metaError(403, 10)
  );

  const result = await blocked.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(blocked.saves().map((a) => [a.p_contact_id, a.p_outcome, a.p_username, a.p_name]), [
    ["c1", "unavailable", null, null],
    ["c2", "unavailable", null, null],
    ["c3", "permission", null, null],
  ]);
  const s = blocked.summary();
  assertEquals([s?.consultados, s?.indisponiveis, s?.sem_permissao, s?.negados, s?.parou], [3, 2, 1, 0, null]);
  assertNoSecrets(blocked, result);

  // 3 e 200 a 299 também são permissão
  const permission = world((_req, n) => metaError(403, [3, 200, 299][n - 1]));
  assertEquals(await permission.handler(JOB, new AbortController().signal, "req-1"), { ok: true });
  assertEquals(permission.saves().map((a) => a.p_outcome), ["permission", "permission", "permission"]);
  assertEquals(permission.summary()?.sem_permissao, 3);
});

Deno.test("ig_profile_fetch: conta fora de connected no meio do lote para sem erro; contato não encontrado é pulado e o lote segue (B10c)", async () => {
  const off = world((_req, n) => profile(n), {
    saveError: (n) => n === 2 ? { code: "P0002", message: "Conta do Instagram não conectada." } : null,
  });

  const result = await off.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals([off.requests.length, off.saves().map((a) => a.p_contact_id)], [2, ["c1", "c2"]]);
  const s = off.summary();
  assertEquals([s?.consultados, s?.ganharam_username, s?.parou], [2, 1, "conta fora de connected"]);
  assertEquals(off.logs.some((l) => l.msg === "mw-job-worker: ig_profile_fetch erro de banco"), false);
  assertNoSecrets(off, result);

  const gone = world((_req, n) => profile(n), {
    saveError: (n) => n === 1 ? { code: "P0002", message: "Contato não encontrado." } : null,
  });
  const goneResult = await gone.handler(JOB, new AbortController().signal, "req-1");
  assertEquals(goneResult, { ok: true });
  // o 1º sem conversa na conta é pulado sem marca; o 2º e o 3º são consultados e gravados
  assertEquals([gone.requests.length, gone.saves().map((a) => a.p_contact_id)], [3, ["c1", "c2", "c3"]]);
  const g = gone.summary();
  assertEquals([g?.consultados, g?.sem_conversa, g?.ganharam_username, g?.parou], [3, 1, 2, null]);
  assertEquals(gone.logs.some((l) => l.msg === "mw-job-worker: ig_profile_fetch erro de banco"), false);
  assertNoSecrets(gone, goneResult);
});

Deno.test("ig_profile_fetch: 190 chama fail_ig_token_refresh com a emissão lida e para sem retry", async () => {
  const w = world((_req, n) => n === 1 ? profile(1) : metaError(400, 190));

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: false, retry: false, error: "a Meta recusou o token (HTTP 400, código 190)" });
  assertEquals(w.requests.length, 2);
  assertEquals(w.calls.map((c) => c.fn), ["get_ig_token_for_sync", "save_ig_contact_profile", "fail_ig_token_refresh"]);
  assertEquals(w.calls[2].args, {
    p_ig_account_id: ACCOUNT,
    p_workspace_id: "w1",
    p_invalid_token: true,
    p_expected_issued_at: ISSUED,
  });
  assertNoSecrets(w, result);
});

Deno.test("ig_profile_fetch: signal abortado no meio para sem outro GET nem gravação", async () => {
  const controller = new AbortController();
  const w = world((_req, n) => {
    if (n === 1) return profile(1);
    controller.abort(new DOMException("timeout do handler", "TimeoutError"));
    return Promise.reject(new DOMException("aborted", "AbortError"));
  });

  const result = await w.handler(JOB, controller.signal, "req-1");

  assertEquals(result, { ok: false, retry: false, error: "abortado" });
  assertEquals([w.requests.length, w.saves().map((a) => a.p_contact_id)], [2, ["c1"]]);
  assertEquals(w.summary()?.parou, "abortado");
});

Deno.test("ig_profile_fetch: conta fora de connected conclui sem GET; erro de banco no token volta com retry", async () => {
  const off = world(() => profile(1), { connected: false });
  assertEquals(await off.handler(JOB, new AbortController().signal, "req-1"), { ok: true });
  assertEquals([off.calls.map((c) => c.fn), off.requests.length], [["get_ig_token_for_sync"], 0]);

  const broken = world(() => profile(1), { tokenError: "deadlock detected" });
  assertEquals(await broken.handler(JOB, new AbortController().signal, "req-1"), {
    ok: false,
    retry: true,
    error: "falha: desconhecido",
  });
  assertEquals(broken.requests.length, 0);
});

Deno.test("ig_profile_fetch: erro de banco ao gravar para o lote sem retry", async () => {
  const w = world((_req, n) => profile(n), { rpcError: "deadlock detected" });

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: false, retry: false, error: "falha: desconhecido" });
  assertEquals([w.requests.length, w.saves().length], [1, 1]);
});

Deno.test("ig_profile_fetch: payload inválido falha sem retry, sem rpc e sem GET", async () => {
  const bad = [{}, null, { ig_account_id: ACCOUNT }, { ig_account_id: ACCOUNT, contacts: [] }, {
    ig_account_id: ACCOUNT,
    contacts: [{ contact_id: "c1" }],
  }, { ig_account_id: "", contacts: CONTACTS }];
  for (const payload of bad) {
    const w = world(() => profile(1));

    const result = await w.handler({ ...JOB, payload }, new AbortController().signal, "req-1");

    assertEquals(result, { ok: false, retry: false, error: "payload sem ig_account_id ou contatos" });
    assertEquals([w.calls.length, w.requests.length], [0, 0]);
  }
});

// ---- B10e: o workspace do job vai em toda RPC por conta ----
Deno.test("B10e: ig_profile_fetch leva o workspace do job em get_ig_token_for_sync, save_ig_contact_profile e 190", async () => {
  const ok = world((_req, n) => profile(n));
  await ok.handler(JOB, new AbortController().signal, "req-1");
  const invalid = world(() => metaError(400, 190));
  await invalid.handler(JOB, new AbortController().signal, "req-1");
  const calls = [...ok.calls, ...invalid.calls];
  assertEquals([...new Set(calls.map((c) => c.fn))].sort(), [
    "fail_ig_token_refresh",
    "get_ig_token_for_sync",
    "save_ig_contact_profile",
  ]);
  assertEquals(calls.filter((c) => c.args.p_workspace_id !== "w1").map((c) => c.fn), []);
});
