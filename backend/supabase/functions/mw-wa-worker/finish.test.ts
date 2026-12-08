// deno test --allow-read=supabase supabase/functions/mw-wa-worker/finish.test.ts
// B4.2a2e (achado do Codex na B4.2a2d, 754e960): o finish_job repete só falha passageira, com o mesmo claim_token,
// dentro do prazo de 140 s. Banco falso com a regra da finish_job (20260924195257:64-109: só age com o job running e o
// mesmo token, limpa o token ao aplicar, senão not_owner) e da recuperação da claim_jobs (running há mais de 10 min
// volta para pending); relógio injetado, como no budget.test.ts.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { createHandler, type Deps, type RpcResult } from "./worker.ts";
import { DB_CALL_MS, INVOCATION_MS } from "./budget.ts";

const SECRET = "mw-cron-SEGREDO-de-teste";
const WS = "11111111-1111-4111-8111-111111111111";
const ACC = "22222222-2222-4222-8222-222222222222";
const INSTANCE = `mw-${ACC}`;
const PHONE = "5581988887777";
const JID = "120363999999999999@g.us";
const ATTEMPT = "55555555-5555-4555-8555-555555555555";
const T0 = 1_800_000_000_000;
// nada disto pode aparecer no log
const ISCA = [PHONE, JID, INSTANCE, "https://segredo.exemplo.com", "TOKEN-ISCA", "tok-"];
type Route = "connectionState" | "findGroupInfos" | "sendText";
const ROUTES: Route[] = ["connectionState", "findGroupInfos", "sendText"];
// resposta da finish_job, na ordem das chamadas: "ok" segue a regra do banco; { code } falha sem aplicar; "aplica_e_estoura"
// aplica e a resposta não chega (o prazo da chamada estoura)
type Plan = "ok" | { code?: string } | "aplica_e_estoura";
const OPEN = { budgetMs: INVOCATION_MS, jobReserveMs: 0 };

// sleepExtraMs: atraso do timer além da espera pedida (B4.2a2f)
function harness(o: { dbMs: number; evoMs?: Partial<Record<Route, number>>; sleepExtraMs?: number }) {
  let clock = T0;
  const limits = new WeakMap<AbortSignal, { ctl: AbortController; until: number }>();
  const signalFor = (ms: number) => {
    const ctl = new AbortController();
    limits.set(ctl.signal, { ctl, until: clock + ms });
    return ctl.signal;
  };
  const spend = (d: number, signal?: AbortSignal | null): boolean => {
    const l = signal ? limits.get(signal) : undefined;
    if (l && clock + d > l.until) {
      clock = Math.max(clock, l.until);
      l.ctl.abort(new DOMException("prazo", "TimeoutError"));
      return false;
    }
    clock += d;
    return true;
  };
  let tokens = 0;
  const job = { id: 900, status: "pending", token: null as string | null, attempts: 0, max: 5, lockedAt: 0 };
  const part = { send_id: 12, status: "pending" };
  const st = { plan: [] as Plan[] };
  const finishCalls: { token: unknown; at: number; until: number }[] = [];
  const evoCalls: Route[] = [];
  const logs: string[] = [];

  const finishJob = (args: Record<string, unknown>): string => {
    if (job.status !== "running" || job.token !== args.p_claim_token) return "not_owner";
    job.status = args.p_ok ? "done" : "pending";
    job.token = null;
    return job.status;
  };
  const result = (fn: string, args: Record<string, unknown>): unknown => {
    switch (fn) {
      case "enqueue_wa_maintenance":
        return 0;
      case "enqueue_wa_group_sends":
        return { unknown: 0, late: 0, started: 0, done: 0, jobs: 0 };
      case "claim_jobs":
        if (job.status === "running" && job.lockedAt < clock - 10 * 60_000) {
          job.status = "pending";
          job.token = null;
        }
        if (job.status !== "pending" || job.attempts >= job.max) return [];
        job.status = "running";
        job.token = `tok-${++tokens}`;
        job.attempts++;
        job.lockedAt = clock;
        return [{ id: job.id, workspace_id: WS, kind: "wa_group_send", payload: { wa_account_id: ACC },
          claim_token: job.token, attempts: job.attempts, max_attempts: job.max }];
      case "claim_wa_group_send":
        if (part.status !== "pending") return { result: "empty" };
        part.status = "sending";
        return { result: "claimed", broadcast_id: "33333333-3333-4333-8333-333333333333",
          group_id: "44444444-4444-4444-8444-444444444444", group_jid: JID, text: "Oi", mention_all: false,
          media: null, attempt_token: ATTEMPT, parts: [{ send_id: part.send_id, part: "text" }], gate: "test",
          mention_mode: "mentionsEveryOne", audio_mode: "sendWhatsAppAudio" };
      case "apply_wa_group_send_outcome":
        part.status = String(args.p_outcome);
        return args.p_outcome;
      case "release_wa_group_send":
        part.status = "pending";
        return "released";
    }
    throw new Error(`rpc ${fn} inesperada`);
  };
  const deps: Deps = {
    cronSecret: SECRET,
    signalFor,
    rpc(fn, args, signal) {
      if (fn === "finish_job") {
        finishCalls.push({ token: args.p_claim_token, at: clock, until: (signal && limits.get(signal)?.until) ?? Infinity });
        const p = st.plan.shift() ?? "ok";
        if (p === "aplica_e_estoura") {
          finishJob(args);
          spend(DB_CALL_MS + 1, signal);
          return Promise.resolve({ data: null, error: { message: "AbortError: TOKEN-ISCA", code: "" } });
        }
        if (!spend(o.dbMs, signal)) return Promise.resolve({ data: null, error: { message: "AbortError", code: "" } });
        if (p === "ok") return Promise.resolve({ data: finishJob(args), error: null });
        // a mensagem leva isca: só o código pode ir para o log
        return Promise.resolve({ data: null, error: { message: `falha ${PHONE} https://segredo.exemplo.com`, code: p.code } });
      }
      if (!spend(o.dbMs, signal)) return Promise.resolve({ data: null, error: { message: "AbortError", code: "" } });
      return Promise.resolve({ data: result(fn, args), error: null } as RpcResult);
    },
    account(_id, _ws, signal) {
      if (!spend(o.dbMs, signal)) return Promise.reject(new DOMException("prazo", "AbortError"));
      return Promise.resolve({ id: ACC, workspace_id: WS, provider: "evolution", status: "connected", status_reason: null,
        phone: PHONE, evolution_instance: INSTANCE, evolution_deleted_at: null, status_event_at: new Date(T0).toISOString() });
    },
    group: () => Promise.resolve(null),
    evolution: {
      url: "https://evo.exemplo.com",
      apiKey: "CHAVE-de-teste",
      now: () => clock,
      signalFor,
      fetch: (input, init) => {
        const route = ROUTES.find((r) => String(input).includes(`/${r}/`))!;
        evoCalls.push(route);
        if (!spend(o.evoMs?.[route] ?? 1_000, init?.signal)) return Promise.reject(init?.signal?.reason);
        const bodies: Record<Route, unknown> = {
          connectionState: { instance: { instanceName: INSTANCE, state: "open" } },
          findGroupInfos: { id: JID, subject: "MW teste 1", participants: [] },
          sendText: { key: { id: "3EB0AAAABBBBCCCC" } },
        };
        return Promise.resolve(new Response(JSON.stringify(bodies[route]), { status: route === "sendText" ? 201 : 200 }));
      },
    },
    // B22d: a foto do grupo (não usada aqui)
    fetchPicture: () => Promise.resolve(null),
    storePicture: () => Promise.reject(new Error("não usado")),
    removePicture: () => Promise.reject(new Error("não usado")),
    signedUrl: () => Promise.resolve(null),
    syncOnlyPrefix: "MW teste",
    log: (level, entry) => logs.push(`${level} ${JSON.stringify(entry)}`),
    now: () => clock,
    sleep: (ms) => {
      clock += ms + (o.sleepExtraMs ?? 0);
      return Promise.resolve();
    },
    config: OPEN,
  };
  const run = async () => {
    const start = clock;
    finishCalls.length = 0;
    const res = await createHandler(deps)(new Request("https://x/f", { method: "POST", headers: { "x-mw-cron-secret": SECRET } }));
    return { status: res.status, summary: await res.json(), end: clock - start, start };
  };
  const sends = () => evoCalls.filter((r) => r === "sendText").length;
  const later = (ms: number) => clock += ms;
  return { run, job, part, st, finishCalls, sends, logs, later };
}

const semIsca = (logs: string[]) => {
  for (const s of ISCA) assert(!logs.some((l) => l.includes(s)), `log com ${s}`);
};

Deno.test("B4.2a2e (a): 1º finish com PGRST000 (500) ou sem código (rede), o 2º funciona: job done com o mesmo token e 1 envio", async () => {
  for (const code of ["PGRST000", ""]) {
    const h = harness({ dbMs: 700 });
    h.st.plan = [{ code }, "ok"];
    const r = await h.run();
    assertEquals([r.status, r.summary.concluidos, r.summary.not_owner], [200, 1, 0], code);
    assertEquals([h.job.status, h.job.token, h.part.status, h.sends()], ["done", null, "sent", 1], code);
    assertEquals(h.finishCalls.map((c) => c.token), ["tok-1", "tok-1"], code);
    // espera curta antes da 2ª tentativa
    assertEquals(h.finishCalls[1].at - h.finishCalls[0].at, 700 + 250, code);
    assert(h.logs.some((l) => l.includes("finish_job falhou, repetindo") && l.includes(`"codigo":"${code || "desconhecido"}"`)), code);
    semIsca(h.logs);
  }
});

Deno.test("B4.2a2e (b): finish falhando até o prazo para antes de 140 s, sem novo envio; a retomada depois de 10 min não reenvia", async () => {
  // enqueues, claim, conta, claim do grupo, estado e nome a 9 s; envio de 29,9 s: o finish começa com 38,1 s de sobra
  const h = harness({ dbMs: 9_000, evoMs: { connectionState: 9_000, findGroupInfos: 9_000, sendText: 29_900 } });
  h.st.plan = Array.from({ length: 20 }, () => ({ code: "PGRST000" }));
  const r = await h.run();
  assertEquals(r.status, 500);
  assert(r.end <= INVOCATION_MS, `passou do prazo: ${r.end}`);
  assert(h.finishCalls.length > 1, "não repetiu");
  assertEquals(new Set(h.finishCalls.map((c) => c.token)).size, 1);
  // a invocação acabou: job preso em running, envio gravado, nada reenviado
  assertEquals([h.job.status, h.part.status, h.sends()], ["running", "sent", 1]);
  semIsca(h.logs);

  // próxima invocação depois do lease (10 min): a claim_jobs devolve o job e o claim do grupo não tem parte pending
  h.st.plan = [];
  h.later(11 * 60_000);
  const r2 = await h.run();
  assertEquals([r2.status, r2.summary.pegos, r2.summary.concluidos], [200, 1, 1]);
  assertEquals([h.job.status, h.job.attempts, h.sends()], ["done", 2, 1]);
});

Deno.test("B4.2a2e (c): 1º finish aplicado e com o prazo estourado; o 2º com o mesmo token é not_owner, sem efeito e sem erro", async () => {
  const h = harness({ dbMs: 700 });
  h.st.plan = ["aplica_e_estoura"];
  const r = await h.run();
  assertEquals([r.status, r.summary.not_owner], [200, 1]);
  assertEquals(h.finishCalls.map((c) => c.token), ["tok-1", "tok-1"]);
  assertEquals([h.job.status, h.job.token, h.job.attempts, h.sends()], ["done", null, 1, 1]);
  assert(h.logs.some((l) => l.includes("finish_job falhou, repetindo") && l.includes('"codigo":"prazo"')));
  assert(!h.logs.some((l) => l.startsWith("error ")));
  semIsca(h.logs);
});

Deno.test("B4.2a2e (d): erro definitivo (4xx do PostgREST, dado, permissão) não repete", async () => {
  for (const code of ["PGRST202", "PGRST116", "PGRST301", "42501", "22P02", "P0001"]) {
    const h = harness({ dbMs: 700 });
    h.st.plan = [{ code }];
    const r = await h.run();
    assertEquals([r.status, h.finishCalls.length, h.sends()], [500, 1, 1], code);
    assert(!h.logs.some((l) => l.includes("repetindo")), code);
    semIsca(h.logs);
  }
});

// B4.2a2f (achado do Codex na B4.2a2e, f20b255): a espera pode acordar atrasada; nenhuma chamada do finish começa sem 1 s
// para terminar dentro dos 140 s, e o prazo dela nunca passa dos 140 s
Deno.test("B4.2a2f (a): reprodução do Codex, timer 10.001 ms atrasado: nenhuma chamada depois dos 140 s, sem novo envio", async () => {
  const h = harness({ dbMs: 9_000, evoMs: { connectionState: 9_000, findGroupInfos: 9_000, sendText: 29_900 },
    sleepExtraMs: 10_001 });
  h.st.plan = Array.from({ length: 20 }, () => ({ code: "PGRST000" }));
  const r = await h.run();
  const deadline = r.start + INVOCATION_MS;
  // antes: chamadas aos 101.900, 121.151 e 140.652 ms e retorno aos 141.652 ms
  assertEquals(h.finishCalls.map((c) => c.at - r.start), [101_900, 121_151]);
  for (const c of h.finishCalls) assert(c.until <= deadline, `prazo da chamada passa dos 140 s: ${c.until - r.start}`);
  // o retorno é o fim da espera atrasada (140.652 ms), sem chamada depois dela
  assertEquals([r.status, r.end], [500, 140_652]);
  assertEquals([h.job.status, h.part.status, h.sends()], ["running", "sent", 1]);
  assert(h.logs.some((l) => l.includes('"codigo":"sem_tempo"')));
  semIsca(h.logs);
});

Deno.test("B4.2a2f (b): a espera que atravessa os 140 s não faz nenhuma chamada nova; a retomada não reenvia", async () => {
  const h = harness({ dbMs: 9_000, evoMs: { connectionState: 9_000, findGroupInfos: 9_000, sendText: 29_900 },
    sleepExtraMs: 30_000 });
  h.st.plan = Array.from({ length: 20 }, () => ({ code: "PGRST000" }));
  const r = await h.run();
  assertEquals(h.finishCalls.map((c) => c.at - r.start), [101_900]);
  assert(r.end > INVOCATION_MS, "a espera devia atravessar os 140 s");
  assertEquals([r.status, h.job.status, h.sends()], [500, "running", 1]);
  h.st.plan = [];
  h.later(11 * 60_000);
  const r2 = await h.run();
  assertEquals([r2.status, h.job.status, h.sends()], [200, "done", 1]);
});

Deno.test("B4.2a2f (c): o timer acorda com 0,55 s de sobra: menos de 1 s, nenhuma chamada começa e nenhum prazo passa dos 140 s", async () => {
  // chamada 1 aos 101.900 ms; espera de 250 ms + 9.400 ms; chamada 2 aos 120.550 ms; espera de 500 ms + 9.400 ms acorda
  // aos 139.450 ms
  const h = harness({ dbMs: 9_000, evoMs: { connectionState: 9_000, findGroupInfos: 9_000, sendText: 29_900 },
    sleepExtraMs: 9_400 });
  h.st.plan = Array.from({ length: 20 }, () => ({ code: "PGRST000" }));
  const r = await h.run();
  const deadline = r.start + INVOCATION_MS;
  assertEquals(h.finishCalls.map((c) => c.at - r.start), [101_900, 120_550]);
  for (const c of h.finishCalls) {
    assert(deadline - c.at >= 1_000, `chamada com menos de 1 s: ${c.at - r.start}`);
    assert(c.until <= deadline, `prazo da chamada passa dos 140 s: ${c.until - r.start}`);
  }
  assertEquals([r.status, r.end, h.sends()], [500, 139_450, 1]);
});
