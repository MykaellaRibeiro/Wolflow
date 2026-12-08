import { assertEquals } from "jsr:@std/assert@1";
import { sendMessage, sendPrivateReply, sendPublicReply } from "../_shared/ig-send.ts";
import { createHandlers, type HandlerDeps, type Job } from "./handlers.ts";
import type { LogFn, Rpc } from "./worker.ts";

// dependências do disparo (B2.5b) que estes testes não usam
function deps(rpc: Rpc, log: LogFn): HandlerDeps {
  return {
    rpc,
    log,
    send: { sendPrivateReply, sendMessage, sendPublicReply },
    fetch: () => Promise.reject(new Error("sem rede no teste")),
    now: () => new Date(),
    enqueueJob: () => Promise.resolve({ error: null }),
    listTriggers: () => Promise.resolve({ data: [], error: null }),
    mediaPostedAt: () => Promise.resolve({ data: null, error: null }),
    eventReceivedAt: () => Promise.resolve({ data: null, error: null }),
    evolutionLogout: () => Promise.reject(new Error("sem Evolution no teste")),
  };
}

type Call = { fn: string; args: Record<string, unknown>; signal: AbortSignal };

function job(payload: unknown): Job {
  return { id: 3, workspace_id: null, kind: "process_event", payload, attempts: 1, max_attempts: 5, claim_token: "t" };
}

function setup(rpcResult: Awaited<ReturnType<Rpc>>) {
  const calls: Call[] = [];
  const logs: Record<string, unknown>[] = [];
  const rpc: Rpc = (fn, args, signal) => {
    calls.push({ fn, args, signal });
    return Promise.resolve(rpcResult);
  };
  const handlers = createHandlers(deps(rpc, (_level, entry) => logs.push(entry)));
  return { handler: handlers.process_event, calls, logs };
}

Deno.test("process_event: chama ingest_ig_event com o signal e conclui", async () => {
  const { handler, calls, logs } = setup({ data: { result: "processed", reason: null, workspace_id: "w1" }, error: null });
  const signal = new AbortController().signal;

  const result = await handler(job({ webhook_event_id: 42 }), signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(calls.length, 1);
  assertEquals(calls[0].fn, "ingest_ig_event");
  assertEquals(calls[0].args, { p_webhook_event_id: 42 });
  assertEquals(calls[0].signal, signal);
  assertEquals(logs[0].job_id, 3);
  assertEquals(logs[0].webhook_event_id, 42);
  assertEquals(logs[0].result, "processed");
  assertEquals(logs[0].reason, null);
  assertEquals(logs[0].requestId, "req-1");
  assertEquals(logs[0].workspace_id, "w1");
});

Deno.test("run_flow: attempts igual a max_attempts é a última tentativa e o erro com retry vira terminal", async () => {
  const ctx = {
    workspace_id: "w1",
    status: "running",
    current_node_id: "m1",
    graph: {
      schema_version: 1,
      nodes: [
        { id: "t1", type: "trigger", data: { kind: "ig_dm_keyword", ig_account_id: "0f0f0f0f-0000-4000-8000-000000000001", keywords: ["oi"], match_mode: "contains" } },
        { id: "m1", type: "send_message", data: { text: "oi" } },
      ],
      edges: [{ id: "e1", source: "t1", target: "m1" }],
    },
    source_ref: "mid1",
    trigger_kind: "ig_dm_keyword",
    ig_account_id: "0f0f0f0f-0000-4000-8000-000000000001",
    contact: { id: "c1", name: null, first_name: null, username: "ana", igsid: "igsid1" },
    conversation: { last_inbound_at: new Date().toISOString() },
    private_reply_sent_at: null,
    commented_at: null,
    sends_paused_until: null,
  };
  // claim recusado: retry que, na última tentativa, fecha o run
  const results: Record<string, unknown> = {
    get_run_context: ctx,
    acquire_run: true,
    create_outbound_message: { message_id: "msg1", status: "pending", existed: false },
    get_ig_token: "token",
    claim_outbound_send: false,
    advance_run: true,
  };
  const rpc: Rpc = (fn) => Promise.resolve({ data: results[fn] ?? null, error: null });
  const handler = createHandlers(deps(rpc, () => {})).run_flow;
  const runJob = (attempts: number): Job => ({ ...job({ run_id: "run1" }), kind: "run_flow", workspace_id: "w1", attempts });

  const fourth = await handler(runJob(4), new AbortController().signal, "req-1");
  assertEquals(!fourth.ok && fourth.retry, true);
  const fifth = await handler(runJob(5), new AbortController().signal, "req-1");
  assertEquals(fifth, { ok: false, retry: false, error: "envio sem confirmação da Meta; confira a conversa" });
});

Deno.test("process_event: erro do banco volta com retry", async () => {
  const { handler } = setup({ data: null, error: { message: "deadlock detected" } });

  const result = await handler(job({ webhook_event_id: 42 }), new AbortController().signal, "req-1");

  assertEquals(result, { ok: false, retry: true, error: "falha: desconhecido" });
});

Deno.test("process_event: erro de rede volta com retry", async () => {
  const rpc: Rpc = () => Promise.reject(new TypeError("fetch failed"));
  const handler = createHandlers(deps(rpc, () => {})).process_event;

  const result = await handler(job({ webhook_event_id: 42 }), new AbortController().signal, "req-1");

  assertEquals(result, { ok: false, retry: true, error: "falha: TypeError" });
});

Deno.test("process_event: payload sem webhook_event_id falha sem retry e não chama a rpc", async () => {
  for (const payload of [{}, null, { webhook_event_id: "42" }, { webhook_event_id: 0 }, { webhook_event_id: 1.5 }]) {
    const { handler, calls } = setup({ data: null, error: null });

    const result = await handler(job(payload), new AbortController().signal, "req-1");

    assertEquals(result, { ok: false, retry: false, error: "payload sem webhook_event_id" });
    assertEquals(calls.length, 0);
  }
});

Deno.test("process_event: comentário e DM sem run esperando disparam o gatilho; DM e postback com run esperando viram retomada", async () => {
  const context = {
    result: "processed",
    reason: null,
    workspace_id: "w1",
    ig_account_id: "acc1",
    contact_id: "c1",
    text: "Quero manywolfteste!",
    media_id: "media1",
    comment_id: "cm1",
    mid: "mid1",
  };
  const trigger = {
    id: "0f0f0f0f-0000-4000-8000-000000000009",
    kind: "ig_comment",
    media_id: null,
    post_mode: "any",
    bound_media_id: null,
    keywords: ["manywolfteste"],
    match_mode: "contains",
    created_at: "2026-09-25T12:00:00.123456+00:00",
  };
  // waiting: enqueue_flow_resume acha run em waiting_input do contato nesta conta
  const run = (eventKind: string | null, waiting: boolean) => {
    const calls: { fn: string; args: Record<string, unknown> }[] = [];
    const jobs: unknown[] = [];
    const listed: string[] = [];
    const rpc: Rpc = (fn, args) => {
      calls.push({ fn, args });
      const data = fn === "ingest_ig_event"
        ? { ...context, event_kind: eventKind }
        : fn === "enqueue_flow_resume"
        ? { run_id: waiting ? "run9" : null, enqueued: waiting }
        : { run_id: "run1", created: true, reason: null };
      return Promise.resolve({ data, error: null });
    };
    const handler = createHandlers({
      ...deps(rpc, () => {}),
      listTriggers: (_w, _a, kind) => {
        listed.push(kind);
        return Promise.resolve({ data: [{ ...trigger, kind }], error: null });
      },
      enqueueJob: (row) => {
        jobs.push(row);
        return Promise.resolve({ error: null });
      },
    }).process_event;
    return { calls, jobs, listed, result: handler(job({ webhook_event_id: 42 }), new AbortController().signal, "req-1") };
  };

  const comment = run("comment", true);
  assertEquals(await comment.result, { ok: true });
  assertEquals(comment.listed, ["ig_comment"]);
  assertEquals(comment.calls[1].args, { p_trigger_id: trigger.id, p_contact_id: "c1", p_source_ref: "cm1" });
  assertEquals(comment.jobs, [{
    workspace_id: "w1",
    kind: "run_flow",
    payload: { run_id: "run1" },
    dedupe_key: "run_flow:run1:start",
  }]);

  const dm = run("message", false);
  assertEquals(await dm.result, { ok: true });
  assertEquals(dm.listed, ["ig_dm_keyword"]);
  assertEquals(dm.calls.map((c) => c.fn), ["ingest_ig_event", "enqueue_flow_resume", "start_flow_run"]);
  assertEquals(dm.calls[1].args, { p_webhook_event_id: 42 });
  assertEquals(dm.calls[2].args.p_source_ref, "mid1");

  // com run esperando: só a retomada; postback sem run: nada; eco chega sem event_kind: nem retomada
  const cases: [string | null, boolean, string[]][] = [
    ["message", true, ["ingest_ig_event", "enqueue_flow_resume"]],
    ["postback", true, ["ingest_ig_event", "enqueue_flow_resume"]],
    ["postback", false, ["ingest_ig_event", "enqueue_flow_resume"]],
    [null, true, ["ingest_ig_event"]],
  ];
  for (const [eventKind, waiting, called] of cases) {
    const skipped = run(eventKind, waiting);
    assertEquals(await skipped.result, { ok: true });
    assertEquals(skipped.calls.map((c) => c.fn), called, `${eventKind} ${waiting}`);
    assertEquals(skipped.listed.length + skipped.jobs.length, 0, `${eventKind} ${waiting}`);
  }
});

Deno.test("run_flow: o input do job de retomada chega ao engine", async () => {
  const ctx = {
    workspace_id: "w1",
    status: "waiting_input",
    current_node_id: "w1",
    graph: {
      schema_version: 1,
      nodes: [
        { id: "t1", type: "trigger", data: { kind: "ig_dm_keyword", ig_account_id: "0f0f0f0f-0000-4000-8000-000000000001", keywords: ["oi"], match_mode: "contains" } },
        { id: "w1", type: "wait_reply", data: { timeout_minutes: 2 } },
        { id: "a", type: "send_message", data: { text: "Recebido!" } },
        { id: "b", type: "send_message", data: { text: "Ainda por aí?" } },
      ],
      edges: [
        { id: "e1", source: "t1", target: "w1" },
        { id: "e2", source: "w1", target: "a", sourceHandle: "reply" },
        { id: "e3", source: "w1", target: "b", sourceHandle: "timeout" },
      ],
    },
    flow_active: true,
  };
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  // job vira dono do run; advance_run false: outro worker avançou; o job só conclui
  const rpc: Rpc = (fn, args) => {
    calls.push({ fn, args });
    return Promise.resolve({ data: fn === "get_run_context" ? ctx : fn === "acquire_run", error: null });
  };
  const handler = createHandlers(deps(rpc, () => {})).run_flow;
  const payload = { run_id: "run1", input: { type: "timeout", node_id: "w1" } };

  const result = await handler({ ...job(payload), kind: "run_flow", workspace_id: "w1" }, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(calls.map((c) => c.fn), ["get_run_context", "acquire_run", "advance_run"]);
  // o claim do job vai em toda chamada que pega ou altera o run (B2.8b)
  assertEquals(calls[1].args, { p_run_id: "run1", p_job_id: 3, p_claim_token: "t" });
  assertEquals([calls[2].args.p_expected_node_id, calls[2].args.p_next_node_id], ["w1", "b"]);
  assertEquals([calls[2].args.p_job_id, calls[2].args.p_claim_token], [3, "t"]);
});

Deno.test("process_event: disparo que falhou volta com retry e o retry com already_done cria o run", async () => {
  const context = {
    reason: null,
    workspace_id: "w1",
    ig_account_id: "acc1",
    contact_id: "c1",
    event_kind: "comment",
    text: "manywolfteste",
    media_id: "media1",
    comment_id: "cm1",
    mid: null,
  };
  const trigger = {
    id: "0f0f0f0f-0000-4000-8000-000000000009",
    kind: "ig_comment",
    media_id: null,
    post_mode: "any",
    bound_media_id: null,
    keywords: ["manywolfteste"],
    match_mode: "contains",
    created_at: "2026-09-25T12:00:00+00:00",
  };
  let ingests = 0;
  let lists = 0;
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const jobs: unknown[] = [];
  const rpc: Rpc = (fn, args) => {
    calls.push({ fn, args });
    const data = fn === "ingest_ig_event"
      ? { ...context, result: ingests++ === 0 ? "processed" : "already_done" }
      : { run_id: "run1", created: true, reason: null };
    return Promise.resolve({ data, error: null });
  };
  const handler = createHandlers({
    ...deps(rpc, () => {}),
    listTriggers: () =>
      Promise.resolve(
        lists++ === 0 ? { data: null, error: { message: "timeout" } } : { data: [trigger], error: null },
      ),
    enqueueJob: (row) => {
      jobs.push(row);
      return Promise.resolve({ error: null });
    },
  }).process_event;

  const first = await handler(job({ webhook_event_id: 42 }), new AbortController().signal, "req-1");
  assertEquals(first, { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(calls.map((c) => c.fn), ["ingest_ig_event"]);
  assertEquals(jobs.length, 0);

  const retry = await handler(job({ webhook_event_id: 42 }), new AbortController().signal, "req-1");
  assertEquals(retry, { ok: true });
  assertEquals(calls.map((c) => c.fn), ["ingest_ig_event", "ingest_ig_event", "start_flow_run"]);
  assertEquals(calls[2].args, { p_trigger_id: trigger.id, p_contact_id: "c1", p_source_ref: "cm1" });
  assertEquals(jobs, [{ workspace_id: "w1", kind: "run_flow", payload: { run_id: "run1" }, dedupe_key: "run_flow:run1:start" }]);
});

// gatilho "no próximo post" (B3.14c): post do comentário conhecido e anterior ao armado não lê nada; senão lê os posts
// da conta até o armado, grava e só depois chama bind_next_trigger, que escolhe o 1º post depois do armado
const NEXT_ID = "0f0f0f0f-0000-4000-8000-00000000000a";
const NEXT2_ID = "0f0f0f0f-0000-4000-8000-00000000000c";
const ANY_ID = "0f0f0f0f-0000-4000-8000-00000000000b";
const ARMED = "2026-10-06T12:00:00+00:00";
const nextTrigger = {
  id: NEXT_ID,
  kind: "ig_comment",
  media_id: null,
  post_mode: "next",
  armed_at: ARMED,
  bound_media_id: null,
  keywords: ["drop"],
  match_mode: "contains",
  created_at: "2026-10-06T12:00:00+00:00",
};
const anyTrigger = { ...nextTrigger, id: ANY_ID, post_mode: "any", armed_at: null };
type GraphReply = { status: number; body: unknown } | "rede";

// página de /me/media com os timestamps dados, mais novos primeiro; com more, aponta para a próxima
let pageSeq = 0;
function page(timestamps: string[], more: boolean): GraphReply {
  const data = timestamps.map((timestamp) => ({ id: `1791${String(++pageSeq).padStart(13, "0")}`, timestamp }));
  const paging = more ? { next: "https://graph.instagram.com/proxima", cursors: { after: `cursor${pageSeq}` } } : {};
  return { status: 200, body: { data, paging } };
}

function nextSetup(opts: {
  binds: string[];
  pages?: GraphReply[];
  posted?: string | null;
  triggers?: unknown[];
  // received_at do evento (B3.14d)
  received?: string | null;
}) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const fetches: { url: string; auth: string | null }[] = [];
  const logs: Record<string, unknown>[] = [];
  const known: string[] = [];
  const binds = [...opts.binds];
  const pages = [...(opts.pages ?? [])];
  const rpc: Rpc = (fn, args) => {
    calls.push({ fn, args });
    const data = fn === "ingest_ig_event"
      ? {
        result: "processed",
        reason: null,
        workspace_id: "w1",
        ig_account_id: "acc1",
        contact_id: "c1",
        event_kind: "comment",
        text: "quero o Drop",
        media_id: "17900000000000001",
        comment_id: "cm1",
        mid: null,
      }
      : fn === "bind_next_trigger"
      ? { result: binds.shift(), armed_at: ARMED, bound_media_id: "17900000000000009" }
      : fn === "get_ig_token_for_sync"
      ? { token: "tok-segredo", token_issued_at: "2026-10-01T00:00:00+00:00" }
      : fn === "upsert_ig_media"
      ? (args.p_items as unknown[]).length
      : { run_id: "run1", created: true, reason: null };
    return Promise.resolve({ data, error: null });
  };
  const handler = createHandlers({
    ...deps(rpc, (_level, entry) => logs.push(entry)),
    fetch: (input, init) => {
      fetches.push({ url: String(input), auth: new Headers(init?.headers).get("authorization") });
      const g = pages.shift();
      if (!g || g === "rede") return Promise.reject(new TypeError(`falhou ${String(input)}`));
      return Promise.resolve(new Response(JSON.stringify(g.body), { status: g.status }));
    },
    listTriggers: () => Promise.resolve({ data: opts.triggers ?? [nextTrigger], error: null }),
    mediaPostedAt: (workspaceId, igAccountId, mediaId) => {
      known.push(`${workspaceId}:${igAccountId}:${mediaId}`);
      return Promise.resolve({ data: opts.posted ?? null, error: null });
    },
    eventReceivedAt: () => Promise.resolve({ data: opts.received ?? null, error: null }),
  }).process_event;
  const result = handler(job({ webhook_event_id: 42 }), new AbortController().signal, "req-1");
  return { result, calls, fetches, logs, known };
}

const fns = (calls: { fn: string }[]) => calls.map((c) => c.fn);
const started = (calls: { fn: string; args: Record<string, unknown> }[]) =>
  calls.find((c) => c.fn === "start_flow_run")?.args.p_trigger_id;

Deno.test("next sem vínculo: lê os posts até o armado, grava e só depois chama o bind; bound dispara", async () => {
  const s = nextSetup({ binds: ["bound"], pages: [page(["2026-10-06T14:00:00+0000", "2026-10-06T11:00:00+0000"], true)] });
  assertEquals(await s.result, { ok: true });
  assertEquals(fns(s.calls), [
    "ingest_ig_event",
    "get_ig_token_for_sync",
    "upsert_ig_media",
    "bind_next_trigger",
    "start_flow_run",
  ]);
  assertEquals(s.known, ["w1:acc1:17900000000000001"]);
  assertEquals((s.calls[2].args.p_items as unknown[]).length, 2);
  assertEquals(s.calls[3].args, { p_workspace_id: "w1", p_trigger_id: NEXT_ID, p_media_id: "17900000000000001" });
  assertEquals(started(s.calls), NEXT_ID);
  assertEquals(s.fetches.length, 1);
  assertEquals(s.fetches[0].auth, "Bearer tok-segredo");
  assertEquals(s.fetches[0].url.startsWith("https://graph.instagram.com/"), true);
  assertEquals(s.fetches[0].url.includes("/me/media?") && s.fetches[0].url.includes("timestamp"), true);
  assertEquals(s.fetches[0].url.includes("tok-segredo"), false);
  assertEquals(JSON.stringify(s.logs).includes("tok-segredo"), false);
});

Deno.test("next: a lista para na página cujo último post é do armado; post fixado antigo no topo não para", async () => {
  const s = nextSetup({
    binds: ["bound"],
    pages: [
      page(["2025-01-01T00:00:00+0000", "2026-10-06T15:00:00+0000"], true),
      page(["2026-10-06T13:00:00+0000", "2026-10-06T12:00:00+0000"], true),
      page(["2026-10-06T10:00:00+0000"], false),
    ],
  });
  assertEquals(await s.result, { ok: true });
  assertEquals(s.fetches.length, 2);
  assertEquals(s.fetches[1].url.includes("after=cursor"), true);
  assertEquals((s.calls.find((c) => c.fn === "upsert_ig_media")?.args.p_items as unknown[]).length, 4);
  assertEquals(started(s.calls), NEXT_ID);
});

Deno.test("next: lista que acaba antes do armado está completa e vai para o bind", async () => {
  const s = nextSetup({ binds: ["bound"], pages: [page(["2026-10-06T14:00:00+0000"], false)] });
  assertEquals(await s.result, { ok: true });
  assertEquals(s.fetches.length, 1);
  assertEquals(started(s.calls), NEXT_ID);
});

Deno.test("next: lista incompleta (4 páginas sem chegar ao armado) não vincula e cai no próximo gatilho", async () => {
  const cheia = () => page(Array.from({ length: 50 }, () => "2026-10-07T00:00:00+0000"), true);
  const s = nextSetup({ binds: ["bound"], pages: [cheia(), cheia(), cheia(), cheia(), cheia()], triggers: [nextTrigger, anyTrigger] });
  assertEquals(await s.result, { ok: true });
  assertEquals(s.fetches.length, 4);
  assertEquals(fns(s.calls).includes("bind_next_trigger"), false);
  assertEquals(started(s.calls), ANY_ID);
  assertEquals(s.logs.some((l) => l.motivo === "lista_incompleta"), true);
});

Deno.test("next: taken e inactive caem no próximo gatilho; sem outro, nada dispara", async () => {
  for (const bind of ["taken", "inactive"]) {
    const comOutro = nextSetup({ binds: [bind], pages: [page(["2026-10-06T11:00:00+0000"], false)], triggers: [nextTrigger, anyTrigger] });
    assertEquals(await comOutro.result, { ok: true });
    assertEquals(started(comOutro.calls), ANY_ID, bind);

    const sozinho = nextSetup({ binds: [bind], pages: [page(["2026-10-06T11:00:00+0000"], false)] });
    assertEquals(await sozinho.result, { ok: true });
    assertEquals(fns(sozinho.calls).includes("start_flow_run"), false, bind);
  }
});

Deno.test("next: rede, 429 ou 5xx na lista repete pelo job e não chama o bind", async () => {
  const replies: GraphReply[] = ["rede", { status: 503, body: {} }, { status: 429, body: { error: { code: 4 } } }];
  for (const graph of replies) {
    const s = nextSetup({ binds: ["bound"], pages: [graph], triggers: [nextTrigger, anyTrigger] });
    const result = await s.result;
    assertEquals(result.ok, false);
    if (!result.ok) assertEquals(result.retry, true);
    assertEquals(fns(s.calls).includes("bind_next_trigger"), false);
    assertEquals(fns(s.calls).includes("start_flow_run"), false);
    assertEquals(JSON.stringify(result).includes("tok-segredo"), false);
  }
});

Deno.test("next: 4xx ou resposta sem lista não vincula e cai no próximo gatilho", async () => {
  const replies: GraphReply[] = [
    { status: 400, body: { error: { code: 100, message: "Unsupported get request" } } },
    { status: 200, body: { sem: "lista" } },
  ];
  for (const graph of replies) {
    const s = nextSetup({ binds: ["bound"], pages: [graph], triggers: [nextTrigger, anyTrigger] });
    assertEquals(await s.result, { ok: true });
    assertEquals(fns(s.calls).includes("bind_next_trigger"), false);
    assertEquals(started(s.calls), ANY_ID);
    assertEquals(s.logs.some((l) => l.msg === "mw-job-worker: posts do gatilho next não lidos"), true);
    assertEquals(JSON.stringify(s.logs).includes("tok-segredo"), false);
  }
});

Deno.test("next: dois next na mesma conta fazem uma leitura só; taken no primeiro cai no segundo", async () => {
  const next2 = { ...nextTrigger, id: NEXT2_ID, armed_at: "2026-10-06T13:00:00+00:00", created_at: "2026-10-06T13:00:00+00:00" };
  const s = nextSetup({ binds: ["taken", "bound"], pages: [page(["2026-10-06T11:00:00+0000"], false)], triggers: [nextTrigger, next2] });
  assertEquals(await s.result, { ok: true });
  assertEquals(s.fetches.length, 1);
  assertEquals(s.calls.filter((c) => c.fn === "bind_next_trigger").map((c) => c.args.p_trigger_id), [NEXT_ID, NEXT2_ID]);
  assertEquals(started(s.calls), NEXT2_ID);
});

// B3.14d: uma tentativa de lista por job, até o menor armado, com qualquer resultado
Deno.test("next: dois next com lista incompleta fazem 4 chamadas, não 8, nas duas ordens de armado", async () => {
  const cheia = () => page(Array.from({ length: 50 }, () => "2026-10-07T00:00:00+0000"), true);
  for (const armed2 of ["2026-10-06T13:00:00+00:00", "2026-10-06T11:00:00+00:00"]) {
    const next2 = { ...nextTrigger, id: NEXT2_ID, armed_at: armed2, created_at: "2026-10-06T13:00:00+00:00" };
    const s = nextSetup({
      binds: ["bound"],
      pages: Array.from({ length: 8 }, cheia),
      triggers: [nextTrigger, next2, anyTrigger],
    });
    assertEquals(await s.result, { ok: true });
    assertEquals(s.fetches.length, 4, armed2);
    assertEquals(fns(s.calls).includes("bind_next_trigger"), false, armed2);
    assertEquals(started(s.calls), ANY_ID, armed2);
  }
});

Deno.test("next: dois next com armado invertido fazem uma leitura só, até o menor armado", async () => {
  const next2 = { ...nextTrigger, id: NEXT2_ID, armed_at: "2026-10-06T11:00:00+00:00", created_at: "2026-10-06T13:00:00+00:00" };
  const s = nextSetup({
    binds: ["taken", "bound"],
    pages: [page(["2026-10-06T11:30:00+0000"], true), page(["2026-10-06T10:00:00+0000"], false)],
    triggers: [nextTrigger, next2],
  });
  assertEquals(await s.result, { ok: true });
  // a 1ª página não chega às 11:00 do next2: a leitura única segue até a 2ª
  assertEquals(s.fetches.length, 2);
  assertEquals(started(s.calls), NEXT2_ID);
});

// B3.14d: none com o post do comentário fora da lista e de ig_media: uma leitura do post na Graph
const POST_URL = "/17900000000000001?fields=timestamp";
const postReply = (timestamp: string): GraphReply => ({ status: 200, body: { id: "17900000000000001", timestamp } });
const listOld = () => page(["2026-10-06T11:00:00+0000"], false);

Deno.test("next: post antigo não sincronizado faz 1 chamada a mais, não dispara e não reagenda", async () => {
  const s = nextSetup({ binds: ["none"], pages: [listOld(), postReply("2026-10-06T11:30:00+0000")], triggers: [nextTrigger, anyTrigger] });
  assertEquals(await s.result, { ok: true });
  assertEquals(s.fetches.length, 2);
  assertEquals(s.fetches[1].url.endsWith(POST_URL), true);
  assertEquals(s.fetches[1].auth, "Bearer tok-segredo");
  assertEquals(s.calls.filter((c) => c.fn === "upsert_ig_media").length, 2);
  assertEquals(s.calls.filter((c) => c.fn === "bind_next_trigger").length, 1);
  assertEquals(started(s.calls), ANY_ID);
  assertEquals(JSON.stringify(s.logs).includes("tok-segredo"), false);
});

Deno.test("next: post novo fora da lista é gravado e vincula na mesma execução", async () => {
  const s = nextSetup({ binds: ["none", "bound"], pages: [listOld(), postReply("2026-10-06T13:00:00+0000")] });
  assertEquals(await s.result, { ok: true });
  assertEquals(s.fetches.length, 2);
  assertEquals(fns(s.calls), [
    "ingest_ig_event",
    "get_ig_token_for_sync",
    "upsert_ig_media",
    "bind_next_trigger",
    "get_ig_token_for_sync",
    "upsert_ig_media",
    "bind_next_trigger",
    "start_flow_run",
  ]);
  assertEquals(started(s.calls), NEXT_ID);
});

Deno.test("next: 4xx na leitura do post não dispara, loga post_inacessivel e não reagenda; rede repete pelo job", async () => {
  const s = nextSetup({
    binds: ["none"],
    pages: [listOld(), { status: 400, body: { error: { code: 100 } } }],
    triggers: [nextTrigger, anyTrigger],
  });
  assertEquals(await s.result, { ok: true });
  assertEquals(started(s.calls), ANY_ID);
  assertEquals(s.logs.some((l) => l.motivo === "post_inacessivel"), true);

  const rede = nextSetup({ binds: ["none"], pages: [listOld(), "rede"], triggers: [nextTrigger, anyTrigger] });
  const result = await rede.result;
  assertEquals([result.ok, !result.ok && result.retry, !result.ok && result.rescheduleAt], [false, true, undefined]);
  assertEquals(fns(rede.calls).includes("start_flow_run"), false);
});

Deno.test("next: ainda none com o post novo gravado reagenda em 30 s enquanto o evento tiver menos de 90 s", async () => {
  const novo = new Date(Date.now() - 10_000).toISOString();
  const s = nextSetup({
    binds: ["none", "none"],
    pages: [listOld(), postReply("2026-10-06T13:00:00+0000")],
    triggers: [nextTrigger, anyTrigger],
    received: novo,
  });
  const result = await s.result;
  assertEquals([result.ok, !result.ok && result.retry], [false, true]);
  const wait = !result.ok && result.rescheduleAt ? result.rescheduleAt.getTime() - Date.now() : 0;
  assertEquals(wait > 25_000 && wait <= 30_000, true, `${wait}`);
  assertEquals(fns(s.calls).includes("start_flow_run"), false);

  const velho = new Date(Date.now() - 95_000).toISOString();
  const fim = nextSetup({
    binds: ["none", "none"],
    pages: [listOld(), postReply("2026-10-06T13:00:00+0000")],
    triggers: [nextTrigger, anyTrigger],
    received: velho,
  });
  assertEquals(await fim.result, { ok: true });
  assertEquals(fim.logs.some((l) => l.motivo === "post_ausente_na_lista"), true);
  assertEquals(started(fim.calls), ANY_ID);
});

Deno.test("next: comentário em post conhecido do armado ou de antes não chama a Graph nem o bind", async () => {
  for (const posted of ["2026-10-06T11:59:59+00:00", ARMED]) {
    const s = nextSetup({ binds: ["bound"], posted, triggers: [nextTrigger, anyTrigger] });
    assertEquals(await s.result, { ok: true });
    assertEquals(s.fetches.length, 0, posted);
    assertEquals(fns(s.calls), ["ingest_ig_event", "start_flow_run"], posted);
    assertEquals(started(s.calls), ANY_ID);
  }
});

Deno.test("next: post conhecido depois do armado ainda lê a lista antes do bind", async () => {
  const s = nextSetup({ binds: ["bound"], posted: "2026-10-06T13:00:00+00:00", pages: [page(["2026-10-06T11:00:00+0000"], false)] });
  assertEquals(await s.result, { ok: true });
  assertEquals(s.fetches.length, 1);
  assertEquals(fns(s.calls).indexOf("upsert_ig_media") < fns(s.calls).indexOf("bind_next_trigger"), true);
  assertEquals(started(s.calls), NEXT_ID);
});

Deno.test("next vinculado não chama o bind nem a lista: vale como post específico", async () => {
  const vinculado = { ...nextTrigger, bound_media_id: "17900000000000001" };
  const s = nextSetup({ binds: [], triggers: [vinculado] });
  assertEquals(await s.result, { ok: true });
  assertEquals(fns(s.calls), ["ingest_ig_event", "start_flow_run"]);
  assertEquals(s.known.length + s.fetches.length, 0);

  const outroPost = nextSetup({ binds: [], triggers: [{ ...nextTrigger, bound_media_id: "17900000000000002" }] });
  assertEquals(await outroPost.result, { ok: true });
  assertEquals(fns(outroPost.calls), ["ingest_ig_event"]);
});

// wa_process_event (B4.1): ingest_wa_event e, com logout_instance, o logout na Evolution
function waSetup(ingest: Awaited<ReturnType<Rpc>>, logoutStatus: number | null = 200) {
  const calls: Call[] = [];
  const logouts: { instance: string; signal: AbortSignal }[] = [];
  const rpc: Rpc = (fn, args, signal) => {
    calls.push({ fn, args, signal });
    return Promise.resolve(ingest);
  };
  const handler = createHandlers({
    ...deps(rpc, () => {}),
    evolutionLogout: (instance, signal) => {
      logouts.push({ instance, signal });
      return Promise.resolve({ status: logoutStatus, body: null });
    },
  }).wa_process_event;
  const run = (payload: unknown = { webhook_event_id: 7 }) =>
    handler({ ...job(payload), kind: "wa_process_event" }, signal, "req-1");
  const signal = new AbortController().signal;
  return { run, calls, logouts, signal };
}

Deno.test("wa_process_event: chama ingest_wa_event com o signal e conclui sem logout", async () => {
  const s = waSetup({ data: { result: "processed", reason: null, workspace_id: "w1", logout_instance: null }, error: null });

  assertEquals(await s.run(), { ok: true });
  assertEquals(s.calls.map((c) => [c.fn, c.args, c.signal]), [["ingest_wa_event", { p_webhook_event_id: 7 }, s.signal]]);
  assertEquals(s.logouts.length, 0);
});

Deno.test("wa_process_event: número em uso faz logout da instância; 200, 400 e 404 concluem", async () => {
  for (const status of [200, 400, 404]) {
    const s = waSetup(
      { data: { result: "already_done", reason: "number_in_use", logout_instance: "mw-inst" }, error: null },
      status,
    );
    assertEquals(await s.run(), { ok: true }, String(status));
    assertEquals(s.logouts.map((l) => [l.instance, l.signal]), [["mw-inst", s.signal]]);
  }
});

Deno.test("wa_process_event: logout com rede, 429 ou 5xx repete pelo job; 401 não repete", async () => {
  const ingest = { data: { result: "processed", reason: "number_in_use", logout_instance: "mw-inst" }, error: null };
  for (const [status, retry] of [[null, true], [429, true], [503, true], [401, false]] as const) {
    const s = waSetup(ingest, status);
    const result = await s.run();
    assertEquals(result.ok, false);
    if (!result.ok) assertEquals(result.retry, retry, String(status));
  }
});

Deno.test("wa_process_event: erro do ingest repete sem logout; payload sem id não repete", async () => {
  const s = waSetup({ data: null, error: { message: "timeout" } });
  assertEquals(await s.run(), { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(s.logouts.length, 0);

  assertEquals(await s.run({}), { ok: false, retry: false, error: "payload sem webhook_event_id" });
  assertEquals(s.calls.length, 1);
});

// ---- B10e: job sem workspace (process_event): o workspace que o ingest resolveu pela conta ----
Deno.test("B10e: no gatilho next, get_ig_token_for_sync e upsert_ig_media levam o workspace resolvido pela conta", async () => {
  const s = nextSetup({ binds: ["bound"], pages: [page(["2026-10-06T14:00:00+0000", "2026-10-06T11:00:00+0000"], true)] });
  assertEquals(await s.result, { ok: true });
  assertEquals(
    s.calls.filter((c) => c.fn === "get_ig_token_for_sync" || c.fn === "upsert_ig_media").map((c) => c.args.p_workspace_id),
    ["w1", "w1"],
  );
});
