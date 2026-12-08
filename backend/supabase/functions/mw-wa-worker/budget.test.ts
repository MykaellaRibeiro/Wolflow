// deno test --allow-read=supabase --v8-flags=--expose-gc supabase/functions/mw-wa-worker/budget.test.ts
// B4.2a2d: latências ACUMULADAS no fluxo inteiro, com relógio injetado: banco, Evolution e o prazo de cada chamada andam
// no mesmo relógio (o signal do prazo aborta quando a duração simulada passa dele). Nenhuma invocação passa de 140 s e
// todo job pego termina (finish_job ou reschedule_job), nunca fica running.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { createHandler, type Deps, type RpcResult } from "./worker.ts";
import { INVOCATION_MS, RESULT_RESERVE_MS } from "./budget.ts";
import { connectionState, MAX_RESPONSE_BYTES } from "./evolution-groups.ts";

const SECRET = "mw-cron-SEGREDO-de-teste";
const WS = "11111111-1111-4111-8111-111111111111";
const ACC = "22222222-2222-4222-8222-222222222222";
const INSTANCE = `mw-${ACC}`;
const JID = "120363999999999999@g.us";
const T0 = 1_800_000_000_000;
const TOKEN = "55555555-5555-4555-8555-555555555555";
type Route = "connectionState" | "fetchAllGroups" | "findGroupInfos" | "sendText" | "sendMedia" | "sendWhatsAppAudio";
const ROUTES: Route[] = ["connectionState", "fetchAllGroups", "findGroupInfos", "sendText", "sendMedia", "sendWhatsAppAudio"];

type Opts = {
  kind: "wa_group_sync" | "wa_group_send";
  dbMs: number;
  evoMs: Partial<Record<Route, number>>;
  config?: Deps["config"];
  // corpo de uma rota (padrão: o certo para cada uma)
  body?: Partial<Record<Route, BodyInit>>;
};

function harness(o: Opts) {
  let clock = T0;
  const limits = new WeakMap<AbortSignal, { ctl: AbortController; until: number }>();
  const signalFor = (ms: number) => {
    const ctl = new AbortController();
    limits.set(ctl.signal, { ctl, until: clock + ms });
    return ctl.signal;
  };
  // anda o relógio a duração d, ou só até o prazo do signal (e aborta): false = abortada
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
  const events: string[] = [];
  const done: { fn: string; at: number; args: Record<string, unknown> }[] = [];
  const evoCalls: { route: Route; at: number; body: unknown }[] = [];
  let jobsLeft = 1;
  const result = (fn: string, args: Record<string, unknown>): unknown => {
    switch (fn) {
      case "enqueue_wa_maintenance":
        return 0;
      case "enqueue_wa_group_sends":
        return { unknown: 0, late: 0, started: 0, done: 0, jobs: 1 };
      case "claim_jobs":
        if (jobsLeft-- <= 0) return [];
        return [{ id: 900, workspace_id: WS, kind: o.kind, payload: { wa_account_id: ACC }, claim_token: "tok",
          attempts: 1, max_attempts: 5 }];
      case "apply_wa_group_sync":
        return { result: "applied", groups: 1, total: 1, left: 0, member_jobs: 0 };
      // B22d: a fila das fotos depois da apply
      case "enqueue_wa_group_pictures":
        return 0;
      case "claim_wa_group_send":
        return { result: "claimed", broadcast_id: "33333333-3333-4333-8333-333333333333",
          group_id: "44444444-4444-4444-8444-444444444444", group_jid: JID, text: "Oi @todos", mention_all: true,
          media: { type: "audio", mime: "audio/mp4", file_name: null, bucket: "mw-flow-assets", path: `${WS}/a.m4a` },
          attempt_token: TOKEN, parts: [{ send_id: 11, part: "media" }, { send_id: 12, part: "text" }], gate: "test",
          mention_mode: "mentionsEveryOne", audio_mode: "sendWhatsAppAudio" };
      case "apply_wa_group_send_outcome":
        return args.p_outcome;
      case "release_wa_group_send":
        return "released";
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
      events.push(fn);
      if (!spend(o.dbMs, signal)) return Promise.resolve({ data: null, error: { message: "AbortError", code: "" } });
      done.push({ fn, at: clock, args });
      return Promise.resolve({ data: result(fn, args), error: null } as RpcResult);
    },
    account(_id, _ws, signal) {
      events.push("conta");
      if (!spend(o.dbMs, signal)) return Promise.reject(new DOMException("prazo", "AbortError"));
      return Promise.resolve({ id: ACC, workspace_id: WS, provider: "evolution", status: "connected", status_reason: null,
        phone: "5500912345678", evolution_instance: INSTANCE, evolution_deleted_at: null,
        status_event_at: new Date(T0).toISOString() });
    },
    group: () => Promise.resolve(null),
    evolution: {
      url: "https://evo.exemplo.com",
      apiKey: "CHAVE-de-teste",
      now: () => clock,
      signalFor,
      fetch: (input, init) => {
        const url = String(input);
        const route = ROUTES.find((r) => url.includes(`/${r}/`))!;
        evoCalls.push({ route, at: clock, body: init?.body ? JSON.parse(String(init.body)) : null });
        if (!spend(o.evoMs[route] ?? 1_000, init?.signal)) return Promise.reject(init?.signal?.reason);
        const bodies: Record<Route, unknown> = {
          connectionState: { instance: { instanceName: INSTANCE, state: "open" } },
          fetchAllGroups: [{ id: JID, subject: "MW teste 1", size: 3 }],
          findGroupInfos: { id: JID, subject: "MW teste 1", participants: [] },
          sendText: { key: { id: "3EB0AAAABBBBCCCC" } },
          sendMedia: { key: { id: "3EB0AAAABBBBCCCC" } },
          sendWhatsAppAudio: { key: { id: "3EB0AAAABBBBCCCC" } },
        };
        const body = o.body?.[route] ?? JSON.stringify(bodies[route]);
        return Promise.resolve(new Response(body, { status: route.startsWith("send") ? 201 : 200 }));
      },
    },
    // B22d: a foto do grupo (não usada aqui)
    fetchPicture: () => Promise.resolve(null),
    storePicture: () => Promise.reject(new Error("não usado")),
    removePicture: () => Promise.reject(new Error("não usado")),
    signedUrl: () => {
      clock += o.dbMs;
      return Promise.resolve("https://x.supabase.co/storage/v1/object/sign/a?token=t");
    },
    syncOnlyPrefix: "MW teste",
    log: () => {},
    now: () => clock,
    config: o.config,
  };
  const run = async () => {
    const res = await createHandler(deps)(new Request("https://x/f", { method: "POST", headers: { "x-mw-cron-secret": SECRET } }));
    return { status: res.status, summary: await res.json(), end: clock - T0 };
  };
  const finished = () => done.filter((d) => d.fn === "finish_job" || d.fn === "reschedule_job");
  return { run, events, done, finished, evoCalls };
}

// portão de início aberto (job pode começar a qualquer momento): só o prazo absoluto segura a invocação
const OPEN = { budgetMs: INVOCATION_MS, jobReserveMs: 0 };

Deno.test("cenário do Codex (banco 7 s, connectionState 4 s, fetchAllGroups 119 s): o job nem começa, nada fica running", async () => {
  const h = harness({ kind: "wa_group_sync", dbMs: 7_000, evoMs: { connectionState: 4_000, fetchAllGroups: 119_000 } });
  const r = await h.run();
  // os 2 enqueues levam 14 s: passou o portão de 10 s e nenhum job é pego
  assertEquals([r.status, r.summary.pegos, r.end], [200, 0, 14_000]);
  assert(!h.events.includes("claim_jobs"));
});

Deno.test("cenário do Codex com o portão aberto: a lista recebe só o que sobra, estoura antes do prazo e o finish roda", async () => {
  const h = harness({ kind: "wa_group_sync", dbMs: 7_000, evoMs: { connectionState: 4_000, fetchAllGroups: 119_000 },
    config: OPEN });
  const r = await h.run();
  // enqueues 14 s, claim 21 s, conta 28 s, estado 32 s; a lista recebe 140 - 32 - 20 = 88 s e estoura em 120 s; finish
  // em 127 s (antes: 158 s, com sucesso)
  assertEquals(r.end, 127_000);
  assert(r.end <= INVOCATION_MS);
  const [f] = h.finished();
  assertEquals([f.fn, f.args.p_ok, f.args.p_retry, f.args.p_error],
    ["finish_job", false, true, "Evolution fetchAllGroups: prazo estourado em 88000 ms"]);
  assertEquals(h.finished().length, 1);
});

Deno.test("sincronização que cabe: banco 4 s e lista de 90 s terminam ok antes do prazo", async () => {
  const h = harness({ kind: "wa_group_sync", dbMs: 4_000, evoMs: { connectionState: 4_000, fetchAllGroups: 90_000 },
    config: OPEN });
  const r = await h.run();
  // B22d: mais 4 s da enqueue_wa_group_pictures depois da apply (118 s → 122 s), ainda dentro do prazo
  assertEquals(r.end, 122_000);
  assertEquals([h.finished()[0].args.p_ok, h.done.filter((d) => d.fn === "apply_wa_group_sync").length,
    h.done.filter((d) => d.fn === "enqueue_wa_group_pictures").length], [true, 1, 1]);
});

Deno.test("sem tempo para a lista (menos de 60 s): o job é reagendado sem gastar tentativa e a lista não começa", async () => {
  const h = harness({ kind: "wa_group_sync", dbMs: 9_900, evoMs: { connectionState: 4_900 },
    config: { ...OPEN, invocationMs: 100_000 } });
  const r = await h.run();
  assert(r.end <= 100_000, String(r.end));
  assertEquals(h.evoCalls.map((c) => c.route), ["connectionState"]);
  assertEquals(h.finished().map((f) => f.fn), ["reschedule_job"]);
});

Deno.test("envio com banco a 9 s: a 2ª parte não cabe com o prazo inteiro, volta para pending e nada é cortado no meio", async () => {
  const h = harness({ kind: "wa_group_send", dbMs: 9_000,
    evoMs: { connectionState: 4_000, findGroupInfos: 4_000, sendWhatsAppAudio: 29_000, sendText: 29_000 }, config: OPEN });
  const r = await h.run();
  assert(r.end <= INVOCATION_MS, String(r.end));
  // 1 envio só (o áudio, com os 30 s inteiros); o texto não começa
  assertEquals(h.evoCalls.filter((c) => c.route.startsWith("send")).map((c) => c.route), ["sendWhatsAppAudio"]);
  assertEquals(h.done.filter((d) => d.fn === "apply_wa_group_send_outcome").map((d) => d.args.p_outcome), ["sent"]);
  const rel = h.done.filter((d) => d.fn === "release_wa_group_send");
  assertEquals(rel.map((d) => [d.args.p_send_id, d.args.p_reason]), [[12, "retry"]]);
  assertEquals([h.finished().length, h.finished()[0].args.p_ok], [1, true]);
});

Deno.test("envio sem tempo para a claim do grupo: o job volta sem marcar nada", async () => {
  const h = harness({ kind: "wa_group_send", dbMs: 9_000, evoMs: {}, config: { ...OPEN, invocationMs: 90_000 } });
  const r = await h.run();
  assert(r.end <= 90_000);
  assert(!h.events.includes("claim_wa_group_send"));
  assertEquals(h.finished().map((f) => f.fn), ["reschedule_job"]);
});

Deno.test("todos os cenários: o finish sempre roda dentro do prazo, mesmo com o banco no limite de 10 s", async () => {
  for (const dbMs of [1_000, 4_000, 7_000, 9_900]) {
    for (const kind of ["wa_group_sync", "wa_group_send"] as const) {
      const h = harness({ kind, dbMs, evoMs: { connectionState: 9_000, findGroupInfos: 9_000, fetchAllGroups: 200_000,
        sendWhatsAppAudio: 29_900, sendText: 29_900 }, config: OPEN });
      const r = await h.run();
      assert(r.end <= INVOCATION_MS, `${kind} ${dbMs}: ${r.end}`);
      if (h.events.includes("claim_jobs") && r.summary.pegos === 1) {
        assertEquals(h.finished().length, 1, `${kind} ${dbMs}: job sem finish`);
      }
      assertEquals(r.status, 200, `${kind} ${dbMs}`);
    }
  }
  assertEquals(RESULT_RESERVE_MS, 20_000);
});

Deno.test("corpo acima do teto (100 MB): para no teto, cancela o resto sem esperar e a memória não cresce", async () => {
  const CHUNK = 1_000_000;
  let pulled = 0;
  let canceled = false;
  const stream = () => new ReadableStream<Uint8Array>({
    pull(c) {
      if (pulled >= 100 * CHUNK) return c.close();
      pulled += CHUNK;
      c.enqueue(new Uint8Array(CHUNK).fill(97));
    },
    cancel() {
      canceled = true;
    },
  });
  const gc = (globalThis as { gc?: () => void }).gc;
  gc?.();
  const before = Deno.memoryUsage().heapUsed;
  const res = await connectionState({ url: "https://evo", apiKey: "k", fetch: () => Promise.resolve(new Response(stream())) },
    INSTANCE);
  gc?.();
  const growth = Deno.memoryUsage().heapUsed - before;
  assertEquals([res.status, res.falha, res.body], [null, "grande", null]);
  assert(pulled <= MAX_RESPONSE_BYTES + 2 * CHUNK, `leu ${pulled} bytes`);
  await new Promise((r) => setTimeout(r, 0));
  assert(canceled, "o resto não foi cancelado");
  assert(gc !== undefined, "rode com --v8-flags=--expose-gc");
  assert(growth < 30_000_000, `memória cresceu ${growth} bytes`);
  // uma lista de 500 grupos com descrição de 2048 caracteres cabe com folga
  const big = JSON.stringify(Array.from({ length: 500 }, (_, i) => ({ id: `120363${String(i).padStart(12, "0")}@g.us`,
    subject: `MW teste ${i}`, desc: "d".repeat(2048), pictureUrl: `https://pps.whatsapp.net/${"p".repeat(300)}`, size: 1024 })));
  assert(big.length < MAX_RESPONSE_BYTES / 4);
  const ok = await connectionState({ url: "https://evo", apiKey: "k", fetch: () => Promise.resolve(new Response(big)) },
    INSTANCE);
  assertEquals([ok.status, Array.isArray(ok.body) && (ok.body as unknown[]).length], [200, 500]);
});

Deno.test("lista acima do teto na sincronização: falha definitiva com o código, sem nada do corpo", async () => {
  const huge = new ReadableStream<Uint8Array>({
    start(c) {
      for (let i = 0; i < 9; i++) c.enqueue(new Uint8Array(1_000_000).fill(120));
      c.close();
    },
  });
  const h = harness({ kind: "wa_group_sync", dbMs: 100, evoMs: { connectionState: 100, fetchAllGroups: 100 },
    body: { fetchAllGroups: huge } });
  await h.run();
  const [f] = h.finished();
  assertEquals([f.args.p_ok, f.args.p_retry], [false, false]);
  assert(String(f.args.p_error).startsWith("Evolution fetchAllGroups: resposta acima do teto em "), String(f.args.p_error));
  assert(!String(f.args.p_error).includes("xxxx"));
});
