import { assert, assertEquals } from "jsr:@std/assert@1";
import type { Job } from "./handlers.ts";
import { unsubscribeIg } from "./ig-unsubscribe.ts";
import type { Rpc } from "./worker.ts";

const ACCOUNT = "0f0f0f0f-0000-4000-8000-000000000001";
const SECRET = "0f0f0f0f-0000-4000-8000-0000000000aa";
const TOKEN = "token-secreto-da-conta";
const JOB: Job = {
  id: 7,
  workspace_id: "w1",
  kind: "ig_unsubscribe",
  payload: { ig_account_id: ACCOUNT },
  attempts: 1,
  max_attempts: 5,
  claim_token: "claim-7",
};
const signal = new AbortController().signal;
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status });

// banco falso: o target devolve o token enquanto a conta guarda o segredo; o finish grava o motivo e apaga
function world(respond: () => Response | Promise<Response>, opts: { target?: unknown; rpcError?: boolean } = {}) {
  const state = { secret: SECRET as string | null, motivo: null as string | null };
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const requests: { url: string; init?: RequestInit }[] = [];
  const logs: Record<string, unknown>[] = [];
  const rpc: Rpc = (fn, args) => {
    calls.push({ fn, args });
    if (opts.rpcError) return Promise.resolve({ data: null, error: { code: "PGRST202", message: "sem a função" } });
    if (fn === "ig_unsubscribe_target") {
      const data = opts.target !== undefined ? opts.target : state.secret ? { token: TOKEN, secret_id: state.secret } : null;
      return Promise.resolve({ data, error: null });
    }
    if (fn === "ig_unsubscribe_finish") {
      const apagou = state.secret !== null && args.p_secret_id === state.secret;
      if (apagou) {
        state.secret = null;
        state.motivo = String(args.p_result);
      }
      return Promise.resolve({ data: apagou, error: null });
    }
    return Promise.resolve({ data: null, error: { message: `rpc inesperada ${fn}` } });
  };
  const doFetch = ((url: string, init?: RequestInit) => {
    requests.push({ url, init });
    return Promise.resolve(respond());
  }) as typeof fetch;
  const deps = { rpc, fetch: doFetch, log: (_l: string, e: Record<string, unknown>) => logs.push(e) } as unknown as
    Parameters<typeof unsubscribeIg>[3];
  return { state, calls, requests, logs, deps };
}

Deno.test("ig_unsubscribe: cancelada apaga o token com o motivo; nada de token no log", async () => {
  const w = world(() => json(200, { success: true }));
  assertEquals(await unsubscribeIg(JOB, signal, "req", w.deps), { ok: true });
  assertEquals(w.state, { secret: null, motivo: "cancelada" });
  assertEquals(w.calls.find((c) => c.fn === "ig_unsubscribe_finish")?.args.p_secret_id, SECRET);
  assert(!JSON.stringify(w.logs).includes(TOKEN));
});

Deno.test("ig_unsubscribe: token vencido e 4xx definitivo apagam o token do mesmo jeito", async () => {
  const a = world(() => json(401, { error: { code: 190 } }));
  assertEquals(await unsubscribeIg(JOB, signal, "req", a.deps), { ok: true });
  assertEquals(a.state.motivo, "token_vencido");
  const b = world(() => json(400, { error: { code: 100 } }));
  assertEquals(await unsubscribeIg(JOB, signal, "req", b.deps), { ok: true });
  assertEquals(b.state, { secret: null, motivo: "meta_recusou" });
});

Deno.test("ig_unsubscribe: passageira repete pela fila e, na última tentativa, apaga com 'tentativas'", async () => {
  const a = world(() => json(503, {}));
  const r = await unsubscribeIg(JOB, signal, "req", a.deps);
  assertEquals(r.ok, false);
  assertEquals(r.ok === false && r.retry, true);
  assertEquals(a.state.secret, SECRET);
  const b = world(() => json(503, {}));
  assertEquals(await unsubscribeIg({ ...JOB, attempts: 5 }, signal, "req", b.deps), { ok: true });
  assertEquals(b.state, { secret: null, motivo: "tentativas" });
});

Deno.test("ig_unsubscribe: sem token a cancelar (reconectada ou já sem token) termina sem chamar o Meta", async () => {
  const w = world(() => json(200, { success: true }), { target: null });
  assertEquals(await unsubscribeIg(JOB, signal, "req", w.deps), { ok: true });
  assertEquals(w.requests.length, 0);
});

Deno.test("ig_unsubscribe: erro do banco (também a RPC que ainda não existe) repete pela fila sem chamar o Meta", async () => {
  const w = world(() => json(200, { success: true }), { rpcError: true });
  const r = await unsubscribeIg(JOB, signal, "req", w.deps);
  assertEquals(r.ok === false && r.retry, true);
  assertEquals(w.requests.length, 0);
});

Deno.test("ig_unsubscribe: payload sem conta não repete", async () => {
  const w = world(() => json(200, { success: true }));
  const r = await unsubscribeIg({ ...JOB, payload: {} }, signal, "req", w.deps);
  assertEquals(r.ok === false && r.retry, false);
});
