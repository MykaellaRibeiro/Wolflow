import { assertEquals } from "jsr:@std/assert@1";
import { sendMessage, sendPrivateReply, sendPublicReply } from "../_shared/ig-send.ts";
import { createHandlers, type HandlerResult, type Job } from "./handlers.ts";
import type { Rpc } from "./worker.ts";

const MESSAGE = "0f0f0f0f-0000-4000-8000-0000000000aa";
const ACCOUNT = "0f0f0f0f-0000-4000-8000-000000000001";
const TOKEN = "token-da-conta-secreto";
const TEXT = "texto do atendente que não vai para log";
const IGSID = "17841400000000001";
const NOW = new Date("2026-09-30T12:00:00Z");
const JOB: Job = {
  id: 21,
  workspace_id: "w1",
  kind: "send_manual_message",
  payload: { message_id: MESSAGE },
  attempts: 1,
  max_attempts: 5,
  claim_token: "claim-21",
};
const CTX = {
  workspace_id: "w1",
  status: "pending",
  body: TEXT,
  manual: true,
  ig_account_id: ACCOUNT,
  igsid: IGSID,
  last_inbound_at: "2026-09-30T02:00:00Z",
  sends_paused_until: null,
};
const OWNED = { p_job_id: JOB.id, p_claim_token: JOB.claim_token };
const UNCONFIRMED = "envio sem confirmação da Meta; confira a conversa";

type Call = { fn: string; args: Record<string, unknown> };
type Opts = {
  ctx?: Record<string, unknown> | null;
  token?: string | null;
  claim?: boolean;
  applied?: Record<string, unknown>;
  rpcError?: string;
  // quantas chamadas de apply_manual_send_outcome falham com erro de banco, a partir da primeira
  applyErrors?: number;
  // B10c: o relógio pula para `at` depois da RPC `call` (a janela vence no meio do envio)
  nowAfter?: { call: string; at: string };
};

// Meta: resposta de cada chamada; exceção = falha de rede
function world(respond: () => Response, opts: Opts = {}) {
  const calls: Call[] = [];
  const requests: { url: string; body: Record<string, unknown> }[] = [];
  const logs: Record<string, unknown>[] = [];
  let applyFailures = 0;
  let clock = NOW;
  // estado da mensagem como o banco guarda: o claim leva a sending (B10c2)
  const baseCtx = opts.ctx === undefined ? CTX : opts.ctx;
  let status = baseCtx === null ? null : String(baseCtx.status);
  const rpc: Rpc = (fn, args) => {
    calls.push({ fn, args });
    if (opts.nowAfter?.call === fn) clock = new Date(opts.nowAfter.at);
    if (opts.rpcError && fn === "get_manual_send_context") {
      return Promise.resolve({ data: null, error: { message: opts.rpcError } });
    }
    if (fn === "apply_manual_send_outcome" && applyFailures < (opts.applyErrors ?? 0)) {
      applyFailures++;
      return Promise.resolve({ data: null, error: { message: "banco fora" } });
    }
    // mesma regra de manywolf.claim_outbound_send_until: prazo vencido ou claim recusado não mudam nada
    if (fn === "claim_outbound_send_until") {
      if (clock.getTime() >= Date.parse(String(args.p_not_after))) {
        return Promise.resolve({ data: { claimed: false, reason: "deadline", slot_window_start: null }, error: null });
      }
      if (!(opts.claim ?? true) || status !== "pending") {
        return Promise.resolve({ data: { claimed: false, reason: "not_claimed", slot_window_start: null }, error: null });
      }
      status = "sending";
      return Promise.resolve({ data: { claimed: true, reason: null, slot_window_start: null }, error: null });
    }
    const data = fn === "get_manual_send_context"
      ? baseCtx === null ? null : { ...baseCtx, status }
      : fn === "get_ig_token"
      ? opts.token === undefined ? TOKEN : opts.token
      : fn === "claim_outbound_send"
      ? opts.claim ?? true
      : opts.applied ?? { applied: true, job_action: "done" };
    if (fn === "claim_outbound_send" && data === true) status = "sending";
    return Promise.resolve({ data, error: null });
  };
  const fakeFetch: typeof fetch = (input, init) => {
    requests.push({ url: String(input), body: JSON.parse(String(init?.body)) });
    try {
      return Promise.resolve(respond());
    } catch (err) {
      return Promise.reject(err);
    }
  };
  const handler = createHandlers({
    rpc,
    log: (_level, entry) => logs.push(entry),
    send: { sendPrivateReply, sendMessage, sendPublicReply },
    fetch: fakeFetch,
    now: () => clock,
    enqueueJob: () => Promise.resolve({ error: null }),
    listTriggers: () => Promise.resolve({ data: [], error: null }),
    mediaPostedAt: () => Promise.resolve({ data: null, error: null }),
    eventReceivedAt: () => Promise.resolve({ data: null, error: null }),
    evolutionLogout: () => Promise.reject(new Error("sem Evolution no teste")),
  }).send_manual_message;
  const run = (job: Job = JOB): Promise<HandlerResult> => handler(job, new AbortController().signal, "req-1");
  const outcome = () => calls.find((c) => c.fn === "apply_manual_send_outcome")?.args;
  return { run, calls, requests, logs, outcome };
}

const sent = () => Response.json({ recipient_id: IGSID, message_id: "mid.meta.1" });
const metaError = (status: number, code: number, subcode?: number) =>
  Response.json({ error: { message: "erro da Meta", code, error_subcode: subcode } }, { status });
const fns = (calls: Call[]) => calls.map((c) => c.fn);

// token e texto nunca em log nem no erro do job
function assertNoSecret(w: { logs: unknown }, result: unknown) {
  const text = JSON.stringify([w.logs, result]);
  assertEquals([text.includes(TOKEN), text.includes(TEXT)], [false, false]);
}

Deno.test("send_manual_message: envia o texto gravado para o igsid e aplica sent com o claim do job", async () => {
  const w = world(sent);
  const result = await w.run();

  assertEquals(result, { ok: true });
  assertEquals(fns(w.calls), ["get_manual_send_context", "get_ig_token", "claim_outbound_send_until", "apply_manual_send_outcome"]);
  // prazo do claim: a janela de 24 h desde o último inbound; o manual não usa a cota de 750/h
  assertEquals(w.calls[2].args, {
    p_message_id: MESSAGE,
    p_not_after: "2026-10-01T02:00:00.000Z",
    p_slot_ig_account_id: null,
    ...OWNED,
  });
  assertEquals(w.outcome(), { p_message_id: MESSAGE, p_outcome: { kind: "sent", mid: "mid.meta.1" }, ...OWNED });
  assertEquals(w.requests.length, 1);
  assertEquals(w.requests[0].body, { recipient: { id: IGSID }, message: { text: TEXT, metadata: "SENT_BY_AUTOMACOES" } });
  assertNoSecret(w, result);
});

Deno.test("send_manual_message: sending ao reprocessar falha sem reenviar", async () => {
  const w = world(sent, { ctx: { ...CTX, status: "sending" } });
  const result = await w.run();

  assertEquals(result, { ok: true });
  assertEquals(w.requests.length, 0);
  assertEquals(fns(w.calls), ["get_manual_send_context", "apply_manual_send_outcome"]);
  assertEquals(w.outcome()?.p_outcome, { kind: "final", error_code: "unconfirmed", last_error: UNCONFIRMED });
});

Deno.test("send_manual_message: mensagem já enviada só conclui", async () => {
  const w = world(sent, { ctx: { ...CTX, status: "sent" } });
  assertEquals(await w.run(), { ok: true });
  assertEquals([w.requests.length, fns(w.calls)], [0, ["get_manual_send_context"]]);
});

Deno.test("send_manual_message: janela fechada na hora do envio falha antes do HTTP, sem token nem claim", async () => {
  const w = world(sent, { ctx: { ...CTX, last_inbound_at: "2026-09-29T11:59:59Z" } });
  const result = await w.run();

  assertEquals(result, { ok: true });
  assertEquals(w.requests.length, 0);
  assertEquals(fns(w.calls), ["get_manual_send_context", "apply_manual_send_outcome"]);
  assertEquals(w.outcome()?.p_outcome, {
    kind: "final",
    before_send: true,
    error_code: "window_closed",
    last_error: "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.",
  });
});

Deno.test("send_manual_message: conta pausada reagenda para o fim da pausa sem tocar na mensagem", async () => {
  const w = world(sent, { ctx: { ...CTX, sends_paused_until: "2026-09-30T13:00:00Z" } });
  const result = await w.run();

  assertEquals(result, { ok: false, retry: true, error: "envios da conta pausados", rescheduleAt: new Date("2026-09-30T13:00:00Z") });
  assertEquals([w.requests.length, fns(w.calls)], [0, ["get_manual_send_context"]]);
});

Deno.test("send_manual_message: sem token falha antes do HTTP", async () => {
  const w = world(sent, { token: null });
  await w.run();

  assertEquals(w.requests.length, 0);
  assertEquals(w.outcome()?.p_outcome, {
    kind: "final",
    before_send: true,
    error_code: "auth",
    last_error: "A conta do Instagram não está conectada.",
  });
});

Deno.test("send_manual_message: claim recusado não envia e só conclui", async () => {
  const w = world(sent, { claim: false });
  assertEquals(await w.run(), { ok: true });
  assertEquals([w.requests.length, fns(w.calls).includes("apply_manual_send_outcome")], [0, false]);
});

Deno.test("send_manual_message: transitório tenta de novo; na última tentativa falha e o job morre", async () => {
  const w = world(() => metaError(500, 2), { applied: { applied: true, job_action: "retry" } });
  assertEquals(await w.run(), { ok: false, retry: true, error: "meta:transient:2:-:http_500" });
  assertEquals(w.outcome()?.p_outcome, { kind: "retry" });

  const exhausted = "O Instagram ficou instável e não conseguimos enviar depois de 5 tentativas.";
  const last = world(() => metaError(500, 2));
  assertEquals(await last.run({ ...JOB, attempts: 5 }), { ok: false, retry: false, error: exhausted });
  assertEquals(last.outcome()?.p_outcome, {
    kind: "final",
    error_code: "2",
    last_error: exhausted,
    reconnect: false,
    unreachable: false,
    notify_kind: null,
  });
  assertEquals(w.requests.length + last.requests.length, 2);
});

Deno.test("send_manual_message: 368 pausa a conta e reagenda para o fim da pausa gravada", async () => {
  const w = world(() => metaError(400, 368), {
    applied: { applied: true, job_action: "reschedule", run_at: "2026-09-30T13:30:00Z" },
  });
  const result = await w.run({ ...JOB, attempts: 5 });

  assertEquals(result, { ok: false, retry: true, error: "meta:policy_block:368:-:http_400", rescheduleAt: new Date("2026-09-30T13:30:00Z") });
  assertEquals(w.outcome()?.p_outcome, { kind: "retry", pause_until: "2026-09-30T13:00:00.000Z" });
});

Deno.test("send_manual_message: falha de rede falha agora sem reenviar", async () => {
  const w = world(() => {
    throw new TypeError("connection reset");
  });
  const result = await w.run();

  assertEquals(result, { ok: true });
  assertEquals(w.requests.length, 1);
  assertEquals(w.outcome()?.p_outcome, { kind: "final", error_code: "unconfirmed", last_error: UNCONFIRMED });
});

Deno.test("send_manual_message: 190 falha, pede reconexão e avisa", async () => {
  const w = world(() => metaError(401, 190));
  await w.run();

  assertEquals(w.outcome()?.p_outcome, {
    kind: "final",
    error_code: "190",
    last_error: "A conexão com o Instagram expirou. Reconecte a conta.",
    reconnect: true,
    unreachable: false,
    notify_kind: "ig_account_needs_reconnect",
  });
});

Deno.test("send_manual_message: janela fechada pela Meta (2018028) falha sem retry", async () => {
  const w = world(() => metaError(400, 10, 2018028));
  assertEquals(await w.run(), { ok: true });
  assertEquals(w.outcome()?.p_outcome, {
    kind: "final",
    error_code: "10",
    last_error: "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.",
    reconnect: false,
    unreachable: false,
    notify_kind: null,
  });
});

Deno.test("send_manual_message: applied false de quem não é o dono só conclui", async () => {
  const w = world(() => metaError(500, 2), { applied: { applied: false, job_action: "done" } });
  assertEquals(await w.run(), { ok: true });
});

Deno.test("send_manual_message: payload sem message_id, mensagem sem contexto e erro de banco", async () => {
  const w = world(sent);
  assertEquals(await w.run({ ...JOB, payload: {} }), { ok: false, retry: false, error: "payload sem message_id" });
  assertEquals(w.calls.length, 0);

  const missing = world(sent, { ctx: null });
  assertEquals(await missing.run(), { ok: false, retry: false, error: "mensagem de envio manual não encontrada" });
  const notManual = world(sent, { ctx: { ...CTX, manual: false } });
  assertEquals(await notManual.run(), { ok: false, retry: false, error: "mensagem de envio manual não encontrada" });

  const db = world(sent, { rpcError: "banco fora" });
  assertEquals(await db.run(), { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(db.requests.length, 0);
});

Deno.test("send_manual_message: erro de banco no apply; na última tentativa fecha com o final unconfirmed, antes tenta de novo", async () => {
  const orphan = "Não confirmamos o envio. Confira no Instagram antes de reenviar.";
  const applies = (calls: Call[]) => calls.filter((c) => c.fn === "apply_manual_send_outcome").map((c) => c.args.p_outcome);

  // tentativa não final: retry, sem outro apply
  const w = world(sent, { applyErrors: 1 });
  assertEquals(await w.run(), { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(applies(w.calls), [{ kind: "sent", mid: "mid.meta.1" }]);

  // última, depois do claim: final unconfirmed de sending com o claim do job; o job morre com o erro, sem reenviar
  const last = world(sent, { applyErrors: 1 });
  assertEquals(await last.run({ ...JOB, attempts: 5 }), { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(applies(last.calls), [
    { kind: "sent", mid: "mid.meta.1" },
    { kind: "final", before_send: false, error_code: "unconfirmed", last_error: orphan },
  ]);
  assertEquals(last.calls.at(-1)?.args, { p_message_id: MESSAGE, p_outcome: applies(last.calls)[1], ...OWNED });
  assertEquals(last.requests.length, 1);
  assertNoSecret(last, null);

  // última, antes do claim: final de pending
  const early = world(sent, { rpcError: "banco fora" });
  assertEquals(await early.run({ ...JOB, attempts: 5 }), { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(applies(early.calls), [{ kind: "final", before_send: true, error_code: "unconfirmed", last_error: orphan }]);
  assertEquals(early.requests.length, 0);

  // o final também falha: não relança; o job morre e a varredura fecha a mensagem
  const both = world(sent, { applyErrors: 2 });
  assertEquals(await both.run({ ...JOB, attempts: 5 }), { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(applies(both.calls).length, 2);
});

// ---- B10c: janela conferida de novo depois do claim; 368 antes do subcódigo ----
Deno.test("send_manual_message (B10c): janela vencendo durante o token → nenhum envio e falha com o texto de janela fechada", async () => {
  const w = world(sent, {
    ctx: { ...CTX, last_inbound_at: "2026-09-29T12:00:01Z" },
    nowAfter: { call: "get_ig_token", at: "2026-09-30T12:00:05Z" },
  });
  const result = await w.run();

  assertEquals(result, { ok: true });
  assertEquals(w.requests.length, 0);
  assertEquals(fns(w.calls), ["get_manual_send_context", "get_ig_token", "claim_outbound_send_until", "apply_manual_send_outcome"]);
  assertEquals(w.outcome()?.p_outcome, {
    kind: "final",
    before_send: true,
    error_code: "window_closed",
    last_error: "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.",
  });
});

Deno.test("send_manual_message (B10c): 368 com 1545041, 2018001 ou 2018028 → pausa a conta e reenvia depois", async () => {
  for (const sub of [1545041, 2018001, 2018028]) {
    const w = world(() => metaError(400, 368, sub), {
      applied: { applied: true, job_action: "reschedule", run_at: "2026-09-30T13:00:00Z" },
    });
    const result = await w.run();

    assertEquals(result, {
      ok: false,
      retry: true,
      error: `meta:policy_block:368:${sub}:http_400`,
      rescheduleAt: new Date("2026-09-30T13:00:00Z"),
    }, String(sub));
    assertEquals(w.outcome()?.p_outcome, { kind: "retry", pause_until: "2026-09-30T13:00:00.000Z" }, String(sub));
  }
});

Deno.test("send_manual_message (B10c2): prazo vence durante o token e o 1º fechamento falha → a nova execução fecha sem POST", async () => {
  const w = world(sent, {
    ctx: { ...CTX, last_inbound_at: "2026-09-29T12:00:01Z" },
    nowAfter: { call: "get_ig_token", at: "2026-09-30T12:00:05Z" },
    applyErrors: 1,
  });
  // 1ª: o claim recusa pelo prazo (a mensagem segue pending) e o fechamento falha
  assertEquals((await w.run()).ok, false);
  // 2ª e 3ª: a conferência inicial fecha com a janela fechada, sem token, claim nem POST
  await w.run();
  await w.run();
  const applies = w.calls.filter((c) => c.fn === "apply_manual_send_outcome").map((c) => c.args.p_outcome);
  assertEquals(applies.at(-1), {
    kind: "final",
    before_send: true,
    error_code: "window_closed",
    last_error: "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.",
  });
  assertEquals([w.requests.length, applies.some((o) => (o as { error_code?: string }).error_code === "unconfirmed")], [0, false]);
  assertEquals(fns(w.calls).filter((f) => f === "claim_outbound_send_until" || f === "claim_outbound_send").length, 1);
});

// ---- B10e: o workspace do job ----
Deno.test("B10e: get_ig_token leva o workspace do job", async () => {
  const w = world(() => Response.json({ recipient_id: IGSID, message_id: "mid-1" }));
  await w.run();
  assertEquals(w.calls.filter((c) => c.fn === "get_ig_token").map((c) => c.args.p_workspace_id), ["w1"]);
  assertEquals(w.requests.length, 1);
});

Deno.test("B10e: mensagem de outro workspace: sem get_ig_token, sem HTTP, sem gravar, job dead e log com codigo workspace", async () => {
  const w = world(() => Response.json({ recipient_id: IGSID, message_id: "mid-1" }), { ctx: { ...CTX, workspace_id: "w2" } });
  const result = await w.run();
  assertEquals(result, { ok: false, retry: false, error: "falha: workspace" });
  assertEquals(w.calls.map((c) => c.fn), ["get_manual_send_context"]);
  assertEquals(w.requests.length, 0);
  assertEquals(w.logs.filter((l) => l.codigo === "workspace").length, 1);
});
