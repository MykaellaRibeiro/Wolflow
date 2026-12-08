import { assert, assertEquals } from "jsr:@std/assert@1";
import { FakeTime } from "jsr:@std/testing@1/time";
import type { Handler, Job } from "./handlers.ts";
import { DEFAULT_CONFIG, errorMessage, FAST_CONFIG, type Rpc, runWorker, type WorkerDeps } from "./worker.ts";

type Call = { fn: string; args: Record<string, unknown> };

function job(kind: string, id = 1): Job {
  return { id, workspace_id: null, kind, payload: {}, attempts: 1, max_attempts: 5, claim_token: `token-${id}` };
}

// rpc falsa: claim_jobs devolve os lotes na ordem e depois lista vazia.
function fakeRpc(batches: Job[][]): { rpc: Rpc; calls: Call[] } {
  const calls: Call[] = [];
  const queue = [...batches];
  const rpc: Rpc = (fn, args) => {
    calls.push({ fn, args });
    if (fn === "sweep_orphan_webhook_events") return Promise.resolve({ data: 0, error: null });
    if (fn === "sweep_due_flow_runs") return Promise.resolve({ data: 0, error: null });
    if (fn === "fail_orphan_manual_messages") return Promise.resolve({ data: 0, error: null });
    if (fn === "enqueue_ig_profile_fetch") return Promise.resolve({ data: 0, error: null });
    if (fn === "claim_jobs") return Promise.resolve({ data: queue.shift() ?? [], error: null });
    if (fn === "finish_job") return Promise.resolve({ data: args.p_ok ? "done" : "pending", error: null });
    return Promise.resolve({ data: null, error: { message: `rpc inesperada ${fn}` } });
  };
  return { rpc, calls };
}

function deps(rpc: Rpc, handlers: Record<string, Handler>, now: () => number = () => 0): WorkerDeps {
  return { rpc, now, handlers, log: () => {}, config: { handlerTimeoutMs: 20, minHandlerMs: 1 } };
}

// Relógio simulado com a config padrão: claim_jobs devolve o lote no instante claimAt.
// Handler "hang" só termina no abort e registra quanto tempo simulado ficou rodando.
async function runAtClaim(claimAt: number, size: number) {
  const time = new FakeTime(0);
  try {
    const durations: number[] = [];
    const hang: Handler = (_job, signal) => {
      const start = Date.now();
      return new Promise((_, reject) =>
        signal.addEventListener("abort", () => {
          durations.push(Date.now() - start);
          reject(new Error("abortado"));
        })
      );
    };
    const { rpc: base, calls } = fakeRpc([Array.from({ length: size }, (_, i) => job("hang", i + 1))]);
    let claimed = false;
    const rpc: Rpc = (fn, args, signal) => {
      if (fn === "claim_jobs" && !claimed) {
        claimed = true;
        time.tick(claimAt - Date.now());
      }
      return base(fn, args, signal);
    };
    const run = runWorker("req", { rpc, now: () => Date.now(), handlers: { hang }, log: () => {} });
    await time.runAllAsync();
    const { summary, error } = await run;
    return { summary, error, calls, durations, end: Date.now() };
  } finally {
    time.restore();
  }
}

Deno.test("claim devolve aos 40 s: primeiro handler com timeout de no máximo 2 s", async () => {
  const { durations, error } = await runAtClaim(40_000, 3);

  assertEquals(error, null);
  assertEquals(durations.length, 3);
  assert(durations[0] <= 2_000, `timeout do primeiro handler: ${durations[0]} ms`);
});

Deno.test("claim devolve aos 44 s: nenhum handler roda e todos voltam com retry", async () => {
  const { durations, calls, summary } = await runAtClaim(44_000, 3);

  assertEquals(durations.length, 0);
  const finish = calls.filter((c) => c.fn === "finish_job");
  assertEquals(finish.map((c) => c.args.p_id), [1, 2, 3]);
  for (const c of finish) {
    assertEquals(c.args.p_ok, false);
    assertEquals(c.args.p_retry, true);
    assertEquals(c.args.p_error, "sem tempo nesta invocação");
  }
  assertEquals(calls.filter((c) => c.fn === "claim_jobs").length, 1);
  assertEquals(summary.pegos, 3);
});

Deno.test("invocação nunca passa de 45 s no relógio simulado", async () => {
  for (const claimAt of [0, 10_000, 20_000, 30_000, 40_000, 41_500, 42_000, 44_000, 44_999]) {
    const { end, summary } = await runAtClaim(claimAt, 2);
    assert(end <= 45_000, `claim aos ${claimAt} ms terminou aos ${end} ms`);
    assert(summary.duracao_ms <= 45_000, `claim aos ${claimAt} ms: duracao_ms ${summary.duracao_ms}`);
  }
});

Deno.test("handler que estoura o timeout: signal abortado e finish_job não chamado", async () => {
  let received: AbortSignal | null = null;
  const slow: Handler = (_job, signal) => {
    received = signal;
    return new Promise((_, reject) => signal.addEventListener("abort", () => reject(new Error("abortado"))));
  };
  const { rpc, calls } = fakeRpc([[job("slow")]]);
  const { summary, error } = await runWorker("req", deps(rpc, { slow }));

  assertEquals(error, null);
  assertEquals((received as AbortSignal | null)?.aborted, true);
  assertEquals(calls.filter((c) => c.fn === "finish_job").length, 0);
  assertEquals(summary.timeouts, 1);
});

Deno.test("tempo restante abaixo de 25 s: claim_jobs não é chamado", async () => {
  let first = true;
  // começa em 0 e já está em 21 s na primeira conferência: restam 24 s
  const now = () => {
    if (first) {
      first = false;
      return 0;
    }
    return 21_000;
  };
  const { rpc, calls } = fakeRpc([[job("worker_ping")]]);
  const { summary } = await runWorker("req", {
    rpc,
    now,
    handlers: { worker_ping: () => Promise.resolve({ ok: true }) },
    log: () => {},
  });

  assertEquals(calls.filter((c) => c.fn === "claim_jobs").length, 0);
  assertEquals(summary.pegos, 0);
});

Deno.test("handler que lança erro: finish_job com ok false e retry true", async () => {
  const failing: Handler = () => Promise.reject(new Error("falhou"));
  const { rpc, calls } = fakeRpc([[job("failing")]]);
  const { summary } = await runWorker("req", deps(rpc, { failing }));

  const finish = calls.filter((c) => c.fn === "finish_job");
  assertEquals(finish.length, 1);
  assertEquals(finish[0].args.p_ok, false);
  assertEquals(finish[0].args.p_retry, true);
  assertEquals(finish[0].args.p_claim_token, "token-1");
  assertEquals(summary.falhas, 1);
});

Deno.test("handler com rescheduleAt: reschedule_job com o claim_token e sem finish_job", async () => {
  const at = new Date("2026-09-25T13:00:00.000Z");
  const { rpc: base, calls } = fakeRpc([[job("paused", 4)]]);
  const rpc: Rpc = (fn, args, signal) => {
    if (fn === "reschedule_job") {
      calls.push({ fn, args });
      return Promise.resolve({ data: "pending", error: null });
    }
    return base(fn, args, signal);
  };
  let requestId = "";
  const paused: Handler = (_job, _signal, id) => {
    requestId = id;
    return Promise.resolve({ ok: false, retry: true, error: "pausada", rescheduleAt: at });
  };
  const { summary } = await runWorker("req", deps(rpc, { paused }));

  assertEquals(requestId, "req");
  assertEquals(calls.filter((c) => c.fn === "finish_job").length, 0);
  assertEquals(calls.filter((c) => c.fn === "reschedule_job").map((c) => c.args), [
    { p_id: 4, p_claim_token: "token-4", p_run_at: at.toISOString() },
  ]);
  assertEquals(summary.reagendados, 1);
  assertEquals(summary.falhas, 0);
});

Deno.test("logs de timeout, not_owner, falha de reagendamento, falha de conclusão e job falho com workspace_id", async () => {
  const run = async (handler: Handler, answers: Record<string, { data: unknown; error: unknown }>) => {
    const logs: Record<string, unknown>[] = [];
    const { rpc: base } = fakeRpc([[{ ...job("h", 5), workspace_id: "w1" }]]);
    const rpc: Rpc = (fn, args, signal) => answers[fn] ? Promise.resolve(answers[fn]) : base(fn, args, signal);
    await runWorker("req", { ...deps(rpc, { h: handler }), log: (_level, entry) => logs.push(entry) });
    return logs;
  };
  const hang: Handler = (_job, signal) => new Promise((_, reject) => signal.addEventListener("abort", () => reject(new Error("x"))));
  const failed: Handler = () => Promise.resolve({ ok: false, retry: true, error: "falhou" });
  const paused: Handler = () =>
    Promise.resolve({ ok: false, retry: true, error: "pausada", rescheduleAt: new Date("2026-09-25T13:00:00.000Z") });
  const ok: Handler = () => Promise.resolve({ ok: true });
  const broken = { data: null, error: { message: "banco fora" } };

  const cases: [string, Record<string, unknown>[]][] = [
    ["mw-job-worker: timeout", await run(hang, {})],
    ["mw-job-worker: not_owner", await run(ok, { finish_job: { data: "not_owner", error: null } })],
    ["mw-job-worker: not_owner", await run(paused, { reschedule_job: { data: "not_owner", error: null } })],
    ["mw-job-worker: reschedule_job falhou", await run(paused, { reschedule_job: broken })],
    ["mw-job-worker: finish_job falhou", await run(ok, { finish_job: broken })],
    ["mw-job-worker: job falhou", await run(failed, {})],
  ];
  for (const [msg, logs] of cases) {
    const entry = logs.find((l) => l.msg === msg);
    assertEquals([entry?.msg, entry?.requestId, entry?.workspace_id, entry?.job_id], [msg, "req", "w1", 5]);
  }
});

Deno.test("esperas vencidas: sweep_due_flow_runs a cada invocação, antes do claim, e o número no resumo", async () => {
  const { rpc: base, calls } = fakeRpc([]);
  const rpc: Rpc = (fn, args, signal) => {
    if (fn !== "sweep_due_flow_runs") return base(fn, args, signal);
    calls.push({ fn, args });
    return Promise.resolve({ data: 2, error: null });
  };
  const { summary, error } = await runWorker("req", deps(rpc, { worker_ping: () => Promise.resolve({ ok: true }) }));

  assertEquals(error, null);
  assertEquals(calls.map((c) => c.fn), [
    "sweep_orphan_webhook_events",
    "sweep_due_flow_runs",
    "fail_orphan_manual_messages",
    "enqueue_ig_profile_fetch",
    "claim_jobs",
  ]);
  // lote da varredura (B2.7b)
  assertEquals(calls[1].args, { p_limit: 200 });
  // fila de perfil (B3.1e): sem argumento, o lote de 10 fica no banco
  assertEquals(calls[3].args, {});
  assertEquals(summary.vencidos, 2);
});

Deno.test("modo rápido (B3.21): só esperas vencidas e a fila, sem as outras varreduras; processa os jobs", async () => {
  const { rpc, calls } = fakeRpc([[job("worker_ping", 9)]]);
  const { summary, error } = await runWorker("req", {
    ...deps(rpc, { worker_ping: () => Promise.resolve({ ok: true }) }),
    fast: true,
  });

  assertEquals(error, null);
  assertEquals(calls.map((c) => c.fn), ["sweep_due_flow_runs", "claim_jobs", "finish_job", "claim_jobs"]);
  assertEquals(summary.concluidos, 1);
  assertEquals(summary.varridos, 0);
});

Deno.test("modo rápido (B3.21b): limites 4/1/40 e claim só nos primeiros 8 s; o modo completo fica com 20/5/200", async () => {
  // cada claim_jobs avança 4 s no relógio: claims em 0 e 4 s; em 8 s a janela fechou
  let clock = 0;
  const ok: Handler = () => Promise.resolve({ ok: true });
  const { rpc: base, calls } = fakeRpc([[job("worker_ping", 1)], [job("worker_ping", 2)], [job("worker_ping", 3)]]);
  const rpc: Rpc = (fn, args, signal) => {
    if (fn === "claim_jobs") clock += 4_000;
    return base(fn, args, signal);
  };
  const { summary, error } = await runWorker("req", { rpc, now: () => clock, handlers: { worker_ping: ok }, log: () => {}, fast: true });

  assertEquals(error, null);
  const claims = calls.filter((c) => c.fn === "claim_jobs");
  assertEquals(claims.length, 2);
  assertEquals(claims.map((c) => [c.args.p_limit, c.args.p_per_workspace]), [[4, 1], [4, 1]]);
  assertEquals(calls.find((c) => c.fn === "sweep_due_flow_runs")?.args, { p_limit: 40 });
  assertEquals(summary.concluidos, 2);
  // o handler mantém o timeout do modo completo
  assertEquals((FAST_CONFIG.budgetMs ?? 0) - DEFAULT_CONFIG.handlerTimeoutMs - DEFAULT_CONFIG.claimMarginMs, 8_000);
  assertEquals(FAST_CONFIG.handlerTimeoutMs, undefined);

  const full = fakeRpc([[job("worker_ping", 4)]]);
  await runWorker("req", { rpc: full.rpc, now: () => 0, handlers: { worker_ping: ok }, log: () => {} });
  assertEquals(full.calls.find((c) => c.fn === "claim_jobs")?.args.p_limit, 20);
  assertEquals(full.calls.find((c) => c.fn === "claim_jobs")?.args.p_per_workspace, 5);
  assertEquals(full.calls.find((c) => c.fn === "sweep_due_flow_runs")?.args, { p_limit: 200 });
});

Deno.test("enqueue_ig_profile_fetch com erro: loga e o claim segue", async () => {
  const logs: Record<string, unknown>[] = [];
  const { rpc: base, calls } = fakeRpc([[job("worker_ping", 8)]]);
  const rpc: Rpc = (fn, args, signal) => {
    if (fn !== "enqueue_ig_profile_fetch") return base(fn, args, signal);
    calls.push({ fn, args });
    return Promise.resolve({ data: null, error: { message: "function manywolf.enqueue_ig_profile_fetch() does not exist" } });
  };
  const { summary, error } = await runWorker("req", {
    ...deps(rpc, { worker_ping: () => Promise.resolve({ ok: true }) }),
    log: (_level, entry) => logs.push(entry),
  });

  assertEquals(error, null);
  assertEquals(summary.concluidos, 1);
  const entry = logs.find((l) => l.msg === "mw-job-worker: enqueue_ig_profile_fetch falhou");
  assertEquals([entry?.requestId, typeof entry?.erro], ["req", "string"]);
});

Deno.test("handler ok: finish_job com ok true", async () => {
  const { rpc, calls } = fakeRpc([[job("worker_ping", 7)]]);
  const { summary } = await runWorker("req", deps(rpc, { worker_ping: () => Promise.resolve({ ok: true }) }));

  const finish = calls.filter((c) => c.fn === "finish_job");
  assertEquals(finish.length, 1);
  assertEquals(finish[0].args.p_id, 7);
  assertEquals(finish[0].args.p_ok, true);
  assertEquals(summary.concluidos, 1);
});

// ---------- L.43: erro só com código ----------

const CANARIES = ["x@y.com", "Maria Souza", "5581999990000", "https://cdn.exemplo/a?token=1", "EAAGcanario"];
const bait = `duplicate key value violates unique constraint "contacts_email_key" Key (email)=(x@y.com) ` +
  `Maria Souza 5581999990000 https://cdn.exemplo/a?token=1 EAAGcanario`;

Deno.test("L.43: errorMessage devolve só o código (SQLSTATE, PostgREST, status, classe), nunca a mensagem", () => {
  const cases: [unknown, string][] = [
    [{ code: "23505", message: bait, details: bait, hint: bait }, "falha: 23505"],
    [{ code: "PGRST116", message: bait }, "falha: PGRST116"],
    [{ status: 503, message: bait }, "falha: http_503"],
    [new TypeError(bait), "falha: TypeError"],
    [new DOMException(bait, "TimeoutError"), "falha: TimeoutError"],
    [{ message: bait }, "falha: desconhecido"],
    [bait, "falha: desconhecido"],
    [{ code: bait, message: bait }, "falha: desconhecido"],
  ];
  for (const [err, expected] of cases) {
    const got = errorMessage(err);
    assertEquals(got, expected, JSON.stringify(err).slice(0, 40));
    for (const c of CANARIES) assertEquals(got.includes(c), false, c);
  }
});
