// deno test --allow-read=supabase supabase/functions/mw-wa-worker/health.test.ts
// L.39: conta connected cuja instância sumiu da Evolution (connectionState 404 com corpo JSON) vira disconnected pela
// mark_wa_account_missing, também sem o MW_WA_SYNC_ONLY_PREFIX (a sincronização diária confere antes do filtro); 404
// sem corpo JSON (proxy, URL errada) não desconecta. L.49: o reschedule_job tem a mesma conferência de prazo do
// finish_job (B4.2a2f): com menos de 1 s até os 140 s não é chamado e nenhum prazo passa dos 140 s.
// Banco e Evolution falsos com relógio injetado, como no budget.test.ts.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { createHandler, type Deps, type RpcResult } from "./worker.ts";
import { INVOCATION_MS } from "./budget.ts";

const SECRET = "mw-cron-SEGREDO-de-teste";
const WS = "11111111-1111-4111-8111-111111111111";
const ACC = "22222222-2222-4222-8222-222222222222";
const INSTANCE = `mw-${ACC}`;
const PHONE = "5581988887777";
const T0 = 1_800_000_000_000;
type Route = "connectionState" | "fetchAllGroups";
type Evo = { status: number; body: string; ms?: number; ignoraPrazo?: boolean };
const EVO_404 = { status: 404, body: JSON.stringify({ status: 404, error: "Not Found",
  response: { message: [`The "${INSTANCE}" instance does not exist`] } }) };

function harness(o: { prefix: string; state?: Evo; status?: string; marked?: boolean }) {
  let clock = T0;
  const limits = new WeakMap<AbortSignal, number>();
  const signalFor = (ms: number) => {
    const ctl = new AbortController();
    limits.set(ctl.signal, clock + ms);
    return ctl.signal;
  };
  const calls: { fn: string; args: Record<string, unknown>; at: number; until: number }[] = [];
  const evo: Route[] = [];
  const logs: string[] = [];
  const result = (fn: string): unknown => {
    switch (fn) {
      case "enqueue_wa_maintenance":
        return 0;
      case "enqueue_wa_group_sends":
        return { unknown: 0, late: 0, started: 0, done: 0, jobs: 0 };
      case "claim_jobs":
        return calls.filter((c) => c.fn === "claim_jobs").length > 1 ? [] : [{ id: 900, workspace_id: WS,
          kind: "wa_group_sync", payload: { wa_account_id: ACC }, claim_token: "tok", attempts: 1, max_attempts: 5 }];
      case "mark_wa_account_missing":
        return o.marked ?? true;
      case "apply_wa_group_sync":
        return { result: "applied", groups: 0, total: 0, left: 0, member_jobs: 0 };
      case "finish_job":
        return "done";
      case "reschedule_job":
        return "pending";
    }
    throw new Error(`rpc ${fn} inesperada`);
  };
  const deps: Deps = {
    cronSecret: SECRET,
    signalFor,
    rpc(fn, args, signal) {
      calls.push({ fn, args, at: clock, until: (signal && limits.get(signal)) ?? Infinity });
      clock += 100;
      return Promise.resolve({ data: result(fn), error: null } as RpcResult);
    },
    account() {
      clock += 100;
      return Promise.resolve({ id: ACC, workspace_id: WS, provider: "evolution", status: o.status ?? "connected",
        status_reason: null, phone: PHONE, evolution_instance: INSTANCE, evolution_deleted_at: null,
        status_event_at: new Date(T0).toISOString() });
    },
    group: () => Promise.resolve(null),
    evolution: {
      url: "https://evo.exemplo.com",
      apiKey: "CHAVE-de-teste",
      now: () => clock,
      signalFor,
      fetch: (input, init) => {
        const route = (["connectionState", "fetchAllGroups"] as Route[]).find((r) => String(input).includes(`/${r}/`))!;
        evo.push(route);
        const r: Evo = route === "connectionState"
          ? o.state ?? { status: 200, body: JSON.stringify({ instance: { instanceName: INSTANCE, state: "open" } }) }
          : { status: 200, body: "[]" };
        const until = init?.signal ? limits.get(init.signal) ?? Infinity : Infinity;
        // ignoraPrazo: a resposta chega depois do prazo da chamada (o abort não cortou a tempo)
        clock = r.ignoraPrazo ? clock + (r.ms ?? 1_000) : Math.min(clock + (r.ms ?? 1_000), until);
        return Promise.resolve(new Response(r.body, { status: r.status }));
      },
    },
    // B22d: a foto do grupo (não usada aqui)
    fetchPicture: () => Promise.resolve(null),
    storePicture: () => Promise.reject(new Error("não usado")),
    removePicture: () => Promise.reject(new Error("não usado")),
    signedUrl: () => Promise.resolve(null),
    syncOnlyPrefix: o.prefix,
    log: (level, entry) => logs.push(`${level} ${JSON.stringify(entry)}`),
    now: () => clock,
    config: { budgetMs: INVOCATION_MS, jobReserveMs: 0 },
  };
  const run = async () => {
    const res = await createHandler(deps)(new Request("https://x/f", { method: "POST", headers: { "x-mw-cron-secret": SECRET } }));
    return { status: res.status, summary: await res.json() };
  };
  const fns = () => calls.map((c) => c.fn).filter((f) => !f.startsWith("enqueue_"));
  const finish = () => calls.find((c) => c.fn === "finish_job" || c.fn === "reschedule_job");
  return { run, calls, fns, finish, evo, logs };
}

const semIsca = (logs: string[]) => {
  for (const s of [INSTANCE, PHONE, "CHAVE-de-teste", "evo.exemplo.com"]) {
    assert(!logs.some((l) => l.includes(s)), `log com ${s}`);
  }
};

Deno.test("L.39 (a): sem o filtro (produção), a sincronização diária acha a instância sumida e desconecta a conta", async () => {
  const h = harness({ prefix: "", state: EVO_404 });
  const r = await h.run();
  assertEquals(r.status, 200);
  assertEquals(h.evo, ["connectionState"]);
  assertEquals(h.fns(), ["claim_jobs", "mark_wa_account_missing", "finish_job"]);
  const mark = h.calls.find((c) => c.fn === "mark_wa_account_missing")!;
  assertEquals(mark.args, { p_wa_account_id: ACC, p_instance: INSTANCE });
  assertEquals([h.finish()!.args.p_ok, r.summary.concluidos], [true, 1]);
  assert(h.logs.some((l) => l.includes("instância não existe na Evolution") && l.includes('"desconectada":true')));
  semIsca(h.logs);
});

Deno.test("L.39 (b): com o filtro, o mesmo 404 desconecta; a conta que já mudou (false) só vai para o log", async () => {
  const h = harness({ prefix: "MW teste", state: EVO_404, marked: false });
  await h.run();
  assertEquals(h.evo, ["connectionState"]);
  assertEquals(h.fns(), ["claim_jobs", "mark_wa_account_missing", "finish_job"]);
  assert(h.logs.some((l) => l.includes('"desconectada":false')));
  semIsca(h.logs);
});

Deno.test("L.39 (c): a conta já desconectada não chama a Evolution nem marca de novo", async () => {
  const h = harness({ prefix: "", state: EVO_404, status: "disconnected" });
  await h.run();
  assertEquals([h.evo, h.fns()], [[], ["claim_jobs", "finish_job"]]);
});

Deno.test("L.39 (d): 404 sem corpo JSON (proxy ou URL errada) não desconecta: falha definitiva como antes", async () => {
  for (const body of ["<html>404 Not Found</html>", "", "[]"]) {
    const h = harness({ prefix: "", state: { status: 404, body } });
    await h.run();
    assert(!h.fns().includes("mark_wa_account_missing"), body);
    assertEquals([h.finish()!.args.p_ok, h.finish()!.args.p_retry], [false, false], body);
  }
});

Deno.test("L.39 (e): sem o filtro, open termina em 'sincronização desligada' sem listar; close não desconecta", async () => {
  const open = harness({ prefix: "" });
  await open.run();
  assertEquals([open.evo, open.fns()], [["connectionState"], ["claim_jobs", "finish_job"]]);
  assert(open.logs.some((l) => l.includes("sincronização desligada")));
  const close = harness({ prefix: "", state: { status: 200,
    body: JSON.stringify({ instance: { instanceName: INSTANCE, state: "close" } }) } });
  await close.run();
  assert(!close.fns().includes("mark_wa_account_missing"));
  assertEquals(close.finish()!.args.p_ok, true);
});

Deno.test("L.39 (f): com o filtro e open, a sincronização segue com 1 connectionState só", async () => {
  const h = harness({ prefix: "MW teste" });
  await h.run();
  assertEquals(h.evo, ["connectionState", "fetchAllGroups"]);
  assertEquals(h.fns(), ["claim_jobs", "apply_wa_group_sync", "finish_job"]);
});

Deno.test("L.49 (a): 429 que chega com 0,4 s de sobra: o reschedule_job não é chamado e nada passa dos 140 s", async () => {
  // enqueues, claim e conta: 0,4 s + 139,2 s de connectionState que ignora o prazo = 139,6 s (sobram 0,4 s)
  const h = harness({ prefix: "MW teste", state: { status: 429, body: "{}", ms: 139_200, ignoraPrazo: true } });
  const r = await h.run();
  assertEquals(r.status, 500);
  assertEquals(h.calls.filter((c) => c.fn === "reschedule_job").length, 0);
  for (const c of h.calls) assert(c.until <= T0 + INVOCATION_MS, `${c.fn} com prazo depois dos 140 s`);
  assert(h.logs.some((l) => l.includes('"codigo":"sem_tempo"') && l.includes("reschedule_job")));
});

Deno.test("L.49 (b): 429 com 1,4 s de sobra: reagenda com o prazo até os 140 s, não além", async () => {
  const h = harness({ prefix: "MW teste", state: { status: 429, body: "{}", ms: 138_200, ignoraPrazo: true } });
  const r = await h.run();
  const re = h.calls.filter((c) => c.fn === "reschedule_job");
  assertEquals([r.status, re.length], [200, 1]);
  assert(re[0].until <= T0 + INVOCATION_MS, `prazo depois dos 140 s: ${re[0].until - T0}`);
});

Deno.test("auditoria 14/11: 404 com JSON que não cita a instância pedida (rota errada, outra instância) não desconecta", async () => {
  for (const body of [
    { message: `Cannot GET /instance/connectionState/${INSTANCE}`, error: "Not Found", statusCode: 404 },
    { status: 404, error: "Not Found", response: { message: ["Not Found"] } },
    { status: 404, error: "Not Found", response: { message: ['The "mw-outra-instancia" instance does not exist'] } },
    {},
  ]) {
    const h = harness({ prefix: "", state: { status: 404, body: JSON.stringify(body) } });
    await h.run();
    assert(!h.fns().includes("mark_wa_account_missing"), JSON.stringify(body));
    assertEquals([h.finish()!.args.p_ok, h.finish()!.args.p_retry], [false, false], JSON.stringify(body));
  }
  // o 404 da Evolution com a instância pedida desconecta (o mesmo do L.39 a)
  const h = harness({ prefix: "", state: EVO_404 });
  await h.run();
  assert(h.fns().includes("mark_wa_account_missing"));
});
