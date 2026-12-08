import { assertEquals } from "jsr:@std/assert@1";
import { sendMessage, sendPrivateReply, sendPublicReply } from "../_shared/ig-send.ts";
import { createHandlers, type Job } from "./handlers.ts";
import type { Rpc } from "./worker.ts";

const NOW = new Date("2026-09-29T09:00:00.000Z");
const ACCOUNT = "0f0f0f0f-0000-4000-8000-000000000001";
const OLD = "token-velho-secreto";
const NEW = "token-novo-secreto";
const RECONNECTED = "token-reconectado-secreto";
const ISSUED = "2026-08-01T12:00:00.123456+00:00";
const JOB: Job = {
  id: 9,
  workspace_id: "w1",
  kind: "ig_token_refresh",
  payload: { ig_account_id: ACCOUNT },
  attempts: 1,
  max_attempts: 5,
  claim_token: "claim-9",
};

type Account = { token: string; issued: string; eligible: boolean; failures: number; status: string };

// banco falso com a regra da B1.5b: get_ig_token_for_refresh só com conta elegível; save e fail só aplicam com a
// emissão lida; o fetch responde com o que o caso pedir e pode mexer na conta no meio (reconexão)
function world(respond: (account: Account) => Response | Promise<Response>, opts: { rpcError?: string; eligible?: boolean } = {}) {
  const account: Account = { token: OLD, issued: ISSUED, eligible: opts.eligible ?? true, failures: 0, status: "connected" };
  const calls: { fn: string; args: Record<string, unknown>; signal: AbortSignal }[] = [];
  const requests: { url: string; signal: AbortSignal | null | undefined }[] = [];
  const logs: Record<string, unknown>[] = [];
  const ok = (data: unknown) => Promise.resolve({ data, error: null });
  const rpc: Rpc = (fn, args, signal) => {
    calls.push({ fn, args, signal });
    if (opts.rpcError) return Promise.resolve({ data: null, error: { message: opts.rpcError } });
    const current = args.p_expected_issued_at === account.issued && account.status === "connected";
    switch (fn) {
      case "get_ig_token_for_refresh":
        return ok(account.eligible ? { token: account.token, token_issued_at: account.issued } : null);
      case "save_refreshed_ig_token":
        if (!current) return ok(false);
        Object.assign(account, { token: args.p_token, issued: "2026-09-29T09:00:00+00:00", failures: 0 });
        return ok(true);
      case "fail_ig_token_refresh":
        if (!current) return ok(account.status);
        account.failures++;
        if (args.p_invalid_token === true || account.failures >= 3) account.status = "needs_reconnect";
        return ok(account.status);
    }
    return Promise.resolve({ data: null, error: { message: `rpc inesperada ${fn}` } });
  };
  const fakeFetch: typeof fetch = async (input, init) => {
    requests.push({ url: String(input), signal: init?.signal });
    return await respond(account);
  };
  const handler = createHandlers({
    rpc,
    log: (_level, entry) => logs.push(entry),
    send: { sendPrivateReply, sendMessage, sendPublicReply },
    fetch: fakeFetch,
    now: () => NOW,
    enqueueJob: () => Promise.resolve({ error: null }),
    listTriggers: () => Promise.resolve({ data: [], error: null }),
    mediaPostedAt: () => Promise.resolve({ data: null, error: null }),
    eventReceivedAt: () => Promise.resolve({ data: null, error: null }),
    evolutionLogout: () => Promise.reject(new Error("sem Evolution no teste")),
  }).ig_token_refresh;
  return { handler, account, calls, requests, logs };
}

// reconexão no meio: token e emissão novos gravados pelo save_ig_connection enquanto a Meta responde
function reconnect(account: Account) {
  Object.assign(account, { token: RECONNECTED, issued: "2026-09-29T08:59:59+00:00", failures: 0 });
}

// nenhum token, velho, novo ou da reconexão, em log nem no erro do job
function assertNoToken(logs: unknown, result: unknown) {
  const text = JSON.stringify([logs, result]);
  assertEquals([OLD, NEW, RECONNECTED, "access_token"].map((t) => text.includes(t)), [false, false, false, false]);
}

const renewed = () => Response.json({ access_token: NEW, token_type: "bearer", expires_in: 5_184_000 });
const invalidToken = () =>
  Response.json({ error: { code: 190, message: `Error validating access token ${OLD}`, type: "OAuthException" } }, {
    status: 400,
  });

Deno.test("ig_token_refresh: sucesso grava o token novo e a validade de agora + expires_in, com a emissão lida", async () => {
  const w = world(renewed);
  const signal = new AbortController().signal;

  const result = await w.handler(JOB, signal, "req-1");

  assertEquals(result, { ok: true });
  const url = new URL(w.requests[0].url);
  assertEquals([url.origin + url.pathname, url.searchParams.get("grant_type"), url.searchParams.get("access_token")], [
    "https://graph.instagram.com/refresh_access_token",
    "ig_refresh_token",
    OLD,
  ]);
  assertEquals(w.requests[0].signal, signal);
  assertEquals(w.calls.map((c) => c.fn), ["get_ig_token_for_refresh", "save_refreshed_ig_token"]);
  assertEquals(w.calls[1].args, {
    p_ig_account_id: ACCOUNT,
    p_workspace_id: "w1",
    p_token: NEW,
    p_expires_at: "2026-11-28T09:00:00.000Z",
    p_expected_issued_at: ISSUED,
  });
  assertEquals(w.calls.every((c) => c.signal === signal), true);
  assertEquals(w.account.token, NEW);
  assertNoToken(w.logs, result);
});

Deno.test("ig_token_refresh: preflight null (conta fora de connected, token de menos de 24 h ou vencido) conclui sem HTTP", async () => {
  const w = world(renewed, { eligible: false });

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals([w.calls.map((c) => c.fn), w.requests.length], [["get_ig_token_for_refresh"], 0]);
  assertEquals(w.logs.some((l) => l.msg === "mw-job-worker: ig_token_refresh sem token elegível"), true);
});

Deno.test("ig_token_refresh: reconexão entre a leitura e o save deixa o resultado obsoleto e o token da reconexão fica", async () => {
  const w = world((account) => {
    reconnect(account);
    return renewed();
  });

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(w.calls[1].args.p_expected_issued_at, ISSUED);
  assertEquals([w.account.token, w.account.status], [RECONNECTED, "connected"]);
  assertEquals(w.logs.find((l) => l.msg === "mw-job-worker: ig_token_refresh")?.salvo, false);
  assertNoToken(w.logs, result);
});

Deno.test("ig_token_refresh: reconexão durante um 190 não marca needs_reconnect", async () => {
  const w = world((account) => {
    reconnect(account);
    return invalidToken();
  });

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(!result.ok && result.retry, false);
  assertEquals(w.calls[1].args, {
    p_ig_account_id: ACCOUNT,
    p_workspace_id: "w1",
    p_invalid_token: true,
    p_expected_issued_at: ISSUED,
  });
  assertEquals([w.account.token, w.account.status, w.account.failures], [RECONNECTED, "connected", 0]);
  assertNoToken(w.logs, result);
});

Deno.test("ig_token_refresh: 190 vai para fail_ig_token_refresh como token inválido e o job termina sem retry", async () => {
  const w = world(invalidToken);

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: false, retry: false, error: "a Meta recusou a renovação (HTTP 400, código 190)" });
  assertEquals(w.calls.map((c) => c.fn), ["get_ig_token_for_refresh", "fail_ig_token_refresh"]);
  assertEquals(w.calls[1].args, {
    p_ig_account_id: ACCOUNT,
    p_workspace_id: "w1",
    p_invalid_token: true,
    p_expected_issued_at: ISSUED,
  });
  assertEquals(w.account.status, "needs_reconnect");
  assertNoToken(w.logs, result);
});

Deno.test("ig_token_refresh: erro transitório conta uma falha sem needs_reconnect e o job termina sem retry", async () => {
  const cases: { respond: () => Response; error: string }[] = [
    {
      // o erro de rede do Deno traz a URL com o token
      respond: () => {
        throw new TypeError(`error sending request for url (https://graph.instagram.com/refresh_access_token?access_token=${OLD})`);
      },
      error: "falha de rede: TypeError",
    },
    {
      respond: () => Response.json({ error: { code: 2, message: "Service temporarily unavailable" } }, { status: 503 }),
      error: "a Meta recusou a renovação (HTTP 503, código 2)",
    },
    { respond: () => new Response("<html>", { status: 502 }), error: "a Meta recusou a renovação (HTTP 502, código nenhum)" },
    { respond: () => Response.json({ token_type: "bearer" }), error: "resposta da Meta sem token ou validade" },
  ];
  for (const c of cases) {
    const w = world(c.respond);

    const result = await w.handler(JOB, new AbortController().signal, "req-1");

    assertEquals(result, { ok: false, retry: false, error: c.error });
    assertEquals(w.calls.map((call) => call.fn), ["get_ig_token_for_refresh", "fail_ig_token_refresh"]);
    assertEquals(w.calls[1].args, {
      p_ig_account_id: ACCOUNT,
      p_workspace_id: "w1",
      p_invalid_token: false,
      p_expected_issued_at: ISSUED,
    });
    assertEquals([w.account.status, w.account.failures], ["connected", 1]);
    assertNoToken(w.logs, result);
  }
});

Deno.test("ig_token_refresh: erro do banco volta com retry sem chamar a Meta", async () => {
  const w = world(renewed, { rpcError: "deadlock detected" });

  const result = await w.handler(JOB, new AbortController().signal, "req-1");

  assertEquals(result, { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(w.requests.length, 0);
});

Deno.test("ig_token_refresh: payload sem ig_account_id falha sem retry e sem rpc", async () => {
  for (const payload of [{}, null, { ig_account_id: 1 }, { ig_account_id: "" }]) {
    const w = world(renewed);

    const result = await w.handler({ ...JOB, payload }, new AbortController().signal, "req-1");

    assertEquals(result, { ok: false, retry: false, error: "payload sem ig_account_id" });
    assertEquals([w.calls.length, w.requests.length], [0, 0]);
  }
});

// ---- B10e: o workspace do job vai em toda RPC por conta ----
Deno.test("B10e: get_ig_token_for_refresh, save_refreshed_ig_token e fail_ig_token_refresh levam o workspace do job", async () => {
  for (const respond of [renewed, invalidToken]) {
    const w = world(respond);
    await w.handler(JOB, new AbortController().signal, "req-1");
    assertEquals(w.calls.length, 2);
    assertEquals(w.calls.map((c) => [c.fn, c.args.p_workspace_id]), w.calls.map((c) => [c.fn, "w1"]));
  }
});
