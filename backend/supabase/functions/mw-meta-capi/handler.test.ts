// deno test supabase/functions/mw-meta-capi/handler.test.ts: a Edge do Meta com o banco e o Meta falsos. Segredo do
// cron (sem, errado, não configurado: 401 sem tocar no banco), método, claim que falha, cada ação do prepare (skipped,
// paused, closed, send), cada resultado do envio no finish (sent, retry, failed, paused), prepare e finish que falham
// ou demoram, Meta que demora (abortado no prazo), e o log e o evento sem token, e-mail, telefone nem pedido.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { createHandler, type Deps } from "./handler.ts";
import type { Purchase, SendOutcome } from "./meta.ts";

const SECRET = "segredo-do-cron";
const NOW = Date.UTC(2026, 10, 4, 15, 0, 0);
const TOKEN = "EAAtokenMuitoSecreto123456";
const EMAIL = "cliente@example.com";
const PHONE = "+5581987654321";
const ORDER = "PEDIDO-SECRETO-9";
const tok = (n: number) => `0000000${n}-0000-4000-8000-000000000000`;
const sale = (n: number) => `${n}${n}${n}${n}${n}${n}${n}${n}-2222-4333-8444-555555555555`;
const sendPrep = (n: number) => ({
  action: "send", pixel_id: "1234567890", token: TOKEN, test_event_code: "TEST123",
  event: { event_id: sale(n), event_time: "2026-11-04T14:00:00+00:00", email: EMAIL, phone: PHONE, contact_id: null,
    fbc: null, fbp: null, ip: null, user_agent: null, page_url: null, amount_minor: 19790, currency: "BRL",
    order_id: ORDER },
});

type Rpc = { fn: string; args: Record<string, unknown> };
type World = { rpcs: Rpc[]; sends: Purchase[]; logs: string[]; deps: Deps };
function world(o: {
  jobs?: number[];
  claimError?: unknown;
  prep?: (job: number) => { data?: unknown; error?: unknown; hang?: boolean };
  send?: (p: Purchase, signal: AbortSignal) => Promise<SendOutcome>;
  finish?: (args: Record<string, unknown>) => { data?: unknown; error?: unknown };
} = {}): World {
  const w: World = { rpcs: [], sends: [], logs: [], deps: null as unknown as Deps };
  const hang = (signal: AbortSignal) =>
    new Promise<never>((_, reject) => signal.addEventListener("abort", () => reject(new DOMException("x", "AbortError"))));
  w.deps = {
    cronSecret: SECRET,
    rpc(fn, args, signal) {
      w.rpcs.push({ fn, args });
      if (fn === "claim_jobs") {
        if (o.claimError) return Promise.resolve({ data: null, error: o.claimError });
        return Promise.resolve({ data: (o.jobs ?? [1]).map((id) => ({ id, claim_token: tok(id), kind: "meta_capi" })),
          error: null });
      }
      if (fn === "meta_capi_prepare") {
        const r = o.prep ? o.prep(Number(args.p_job_id)) : { data: sendPrep(Number(args.p_job_id)) };
        if (r.hang) return hang(signal);
        return Promise.resolve({ data: r.data ?? null, error: r.error ?? null });
      }
      const r = o.finish ? o.finish(args) : { data: args.p_result === "retry" ? "pending" : args.p_result };
      return Promise.resolve({ data: r.data ?? null, error: r.error ?? null });
    },
    send(p, signal) {
      w.sends.push(p);
      return o.send ? o.send(p, signal) : Promise.resolve({ result: "sent", fbtraceId: "AbC_1-x" });
    },
    log: (e) => w.logs.push(JSON.stringify(e)),
    now: () => NOW,
    dbCallMs: 30,
    metaCallMs: 30,
  };
  return w;
}
const call = (w: World, headers: Record<string, string> = { "x-mw-cron-secret": SECRET }, method = "POST") =>
  createHandler(w.deps)(new Request("http://local/functions/v1/mw-meta-capi", {
    method,
    headers,
    body: method === "POST" ? "{}" : undefined,
  }));
const finishes = (w: World) => w.rpcs.filter((r) => r.fn === "meta_capi_finish").map((r) => r.args);

Deno.test("segredo do cron: sem, errado ou não configurado = 401 sem tocar no banco; GET = 405", async () => {
  const cases: Record<string, string>[] = [{}, { "x-mw-cron-secret": "outro" }, { "x-mw-cron-secret": "" }];
  for (const headers of cases) {
    const w = world();
    assertEquals((await call(w, headers)).status, 401);
    assertEquals(w.rpcs.length, 0);
  }
  const vazio = world();
  vazio.deps.cronSecret = "";
  assertEquals((await call(vazio, { "x-mw-cron-secret": "" })).status, 401);
  assertEquals(vazio.rpcs.length, 0);
  const get = world();
  assertEquals((await call(get, { "x-mw-cron-secret": SECRET }, "GET")).status, 405);
  assertEquals(get.rpcs.length, 0);
});

Deno.test("claim só do kind meta_capi; claim que falha ou demora = 503 sem envio", async () => {
  const w = world({ jobs: [] });
  const res = await call(w);
  assertEquals(res.status, 200);
  assertEquals(w.rpcs[0], { fn: "claim_jobs", args: { p_kinds: ["meta_capi"], p_limit: 10, p_per_workspace: 10 } });
  const erro = world({ claimError: { code: "57014" } });
  assertEquals((await call(erro)).status, 503);
  assertEquals(erro.sends.length, 0);
  const lento = world();
  lento.deps.rpc = (_fn, _args, signal) =>
    new Promise((_, reject) => signal.addEventListener("abort", () => reject(new DOMException("x", "AbortError"))));
  assertEquals((await call(lento)).status, 503);
});

Deno.test("cada ação do prepare: skipped, paused e closed não chamam o Meta nem o finish; send manda e fecha com sent", async () => {
  const w = world({
    jobs: [1, 2, 3, 4, 5],
    prep: (j) => ({
      data: j === 1 ? { action: "skipped", reason: "sem_dado" } : j === 2 ? { action: "paused" }
        : j === 3 ? { action: "closed" } : j === 4 ? { action: "not_owner" } : sendPrep(j),
    }),
  });
  const res = await call(w);
  assertEquals(await res.json(), { pegos: 5, enviados: 1, pulados: 1, pausados: 1, retentar: 0, falhas: 0, fechados: 2,
    erros: 0 });
  assertEquals(w.sends.length, 1);
  assertEquals(w.rpcs.filter((r) => r.fn === "meta_capi_prepare").map((r) => r.args),
    [1, 2, 3, 4, 5].map((j) => ({ p_job_id: j, p_claim_token: tok(j) })));
  assertEquals(finishes(w), [{ p_job_id: 5, p_claim_token: tok(5), p_result: "sent", p_error_code: null,
    p_fbtrace_id: "AbC_1-x" }]);
  const p = w.sends[0];
  assertEquals([p.pixelId, p.token, p.testEventCode], ["1234567890", TOKEN, "TEST123"]);
  const ev = JSON.stringify(p.event);
  assert(!ev.includes(EMAIL) && !ev.includes("5581987654321"), "o evento leva o hash, nunca o dado");
  assertEquals((p.event.user_data as Record<string, unknown>).em,
    ["13e2c3f390a91763c2b83e0e6222dfc3c967ef82fc86c3648b00a90d977490de"]);
});

Deno.test("resultado do envio no finish: retry, failed e paused com o código; o Meta que lança vira retry", async () => {
  const outs: SendOutcome[] = [
    { result: "retry", code: "meta:rate_limit:4:-:http_400" },
    { result: "failed", code: "meta:invalid_param:100:-:http_400" },
    { result: "paused", code: "meta:auth:190:463:http_400" },
  ];
  const w = world({
    jobs: [1, 2, 3, 4],
    send: (p) => {
      const n = Number(String(p.event.event_id).slice(0, 1));
      return n === 4 ? Promise.reject(new Error(`falhou com ${TOKEN}`)) : Promise.resolve(outs[n - 1]);
    },
  });
  const res = await call(w);
  assertEquals(await res.json(), { pegos: 4, enviados: 0, pulados: 0, pausados: 1, retentar: 2, falhas: 1, fechados: 0,
    erros: 0 });
  // os jobs rodam em paralelo (handler.ts:60) e o SHA-256 é assíncrono: o finish chega em qualquer ordem
  const fins = finishes(w).sort((a, b) => Number(a.p_job_id) - Number(b.p_job_id));
  assertEquals(fins.map((a) => [a.p_job_id, a.p_result, a.p_error_code, a.p_fbtrace_id]), [
    [1, "retry", "meta:rate_limit:4:-:http_400", null],
    [2, "failed", "meta:invalid_param:100:-:http_400", null],
    [3, "paused", "meta:auth:190:463:http_400", null],
    [4, "retry", "rede:falha", null],
  ]);
});

Deno.test("Meta que demora: o envio é abortado no prazo e o job fecha como retry", async () => {
  let aborted = false;
  const w = world({
    send: (_p, signal) =>
      new Promise((resolve) =>
        signal.addEventListener("abort", () => {
          aborted = true;
          resolve({ result: "retry", code: "rede:prazo" });
        })
      ),
  });
  const res = await call(w);
  assertEquals((await res.json()).retentar, 1);
  assert(aborted);
  assertEquals(finishes(w)[0].p_error_code, "rede:prazo");
});

Deno.test("prepare que falha, demora ou vem fora do formato: sem envio nem finish; finish que falha: erro no log", async () => {
  const w = world({
    jobs: [1, 2, 3, 4],
    prep: (j) => j === 1 ? { error: { code: "40001" } } : j === 2 ? { hang: true }
      : j === 3 ? { data: { ...sendPrep(3), event: { ...sendPrep(3).event, amount_minor: "1" } } } : { data: sendPrep(4) },
    finish: () => ({ error: { code: "57014" } }),
  });
  const res = await call(w);
  assertEquals(await res.json(), { pegos: 4, enviados: 0, pulados: 0, pausados: 0, retentar: 0, falhas: 0, fechados: 0,
    erros: 4 });
  assertEquals(w.sends.length, 1);
  assertEquals(finishes(w).length, 1);
  assert(w.logs.some((l) => l.includes("finish falhou") && l.includes('"resultado":"sent"')));
});

Deno.test("log sem token, e-mail, telefone, pedido nem segredo do cron", async () => {
  const w = world({
    jobs: [1, 2],
    send: (p) => Promise.resolve(String(p.event.event_id).startsWith("1")
      ? { result: "sent", fbtraceId: "AbC_1-x" } : { result: "paused", code: "meta:auth:190:-:http_400" }),
  });
  await call(w);
  const logs = w.logs.join("\n");
  assert(logs.includes("mw-meta-capi: envio") && logs.includes('"venda":"11111111"'));
  for (const s of [TOKEN, EMAIL, "5581987654321", ORDER, SECRET, "TEST123"]) assert(!logs.includes(s), s);
});
