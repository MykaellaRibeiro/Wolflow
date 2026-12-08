// Executor do fluxo (B2.5b): roda o run a partir do nó atual, até 20 nós por job.
// Cada passo grava por advance_run (compare-and-set do nó atual); false = outro worker avançou.
// Envio: mensagem nasce pending, claim pending → sending, uma chamada HTTP, grava o resultado.
// Timeout ou rede deixa em sending: ao reprocessar não reenvia e o run falha.
// Na última tentativa do job, erro com retry vira terminal: run failed e job dead (B2.5c).
// Retomada (B2.7): job com input continua o run do nó em que ele esperava; se o run já saiu dessa espera,
// o job só conclui.
// Condição, ação, resposta pública e humano (B2.8): ação e humano aplicam o efeito e avançam o run numa transação
// (apply_flow_action); falha na resposta pública grava o motivo e o run segue.
// Dono do run (B2.8b): o job pega o run (acquire_run) antes da primeira alteração e toda função que altera o run
// leva o claim do job; o banco recusa quem não é o dono. Em 20 nós o próprio job volta para a fila.
// Pausa da conversa (B3.4): com automation_paused, o passo seguinte do run (início, continuação ou retomada) o encerra
// sem enviar (end_paused_run); só o input velho, de uma espera que o run já deixou, não encerra. A pausa é relida sob o
// lock da conversa; desfeita antes dele, o job volta para a fila (B3.4b).
// Resposta confirma o envio (B24b): mensagem em sending sem confirmação da Meta (timeout ou rede) com resposta do
// contato gravada depois dela (clique, quick reply ou texto) vira sent e o run segue pelo clique (confirm_send_by_reply);
// sem resposta, falha como antes.
// Nunca loga token, texto de mensagem, de resposta pública nem grafo.
import {
  type ActionData,
  delaySeconds,
  type FlowGraph,
  type FlowGraphResult,
  type FlowNode,
  validateFlowGraph,
} from "../_shared/flow-graph.ts";
import {
  type IgAttachment,
  type IgButton,
  isPrivateReplyAllowed,
  isWithinMessagingWindow,
  type sendMessage,
  type sendPrivateReply,
  type sendPublicReply,
  type SendResult,
} from "../_shared/ig-send.ts";
import { errorCode } from "../_shared/http.ts";
import { checkFollowsAccount } from "./follow-check.ts";
import type { HandlerResult } from "./handlers.ts";
import type { LogFn, Rpc } from "./worker.ts";

export type EnqueueJob = (
  row: { workspace_id: string; kind: string; payload: Record<string, unknown>; dedupe_key: string },
  signal: AbortSignal,
) => Promise<{ error: unknown }>;

export type EngineDeps = {
  rpc: Rpc;
  send: { sendPrivateReply: typeof sendPrivateReply; sendMessage: typeof sendMessage; sendPublicReply: typeof sendPublicReply };
  fetch: typeof fetch;
  now: () => Date;
  enqueueJob: EnqueueJob;
  log: LogFn;
  // URL assinada do bucket privado mw-flow-assets (service_role), para o envio de mídia (B3.20d); só o nó com anexo usa
  signedUrls?: (paths: string[], seconds: number) => Promise<{ path: string; url: string }[]>;
};

// do job que roda o run: correlação dos logs, se é a última tentativa e o claim que faz dele o dono do run (B2.8b)
export type RunInfo = { requestId: string; workspaceId: string | null; lastAttempt: boolean; jobId: number; claimToken: string };

// retomada (B2.7), montada por manywolf.enqueue_flow_resume e manywolf.sweep_due_flow_runs;
// node_id é o nó em que o run esperava quando o job foi criado
export type ResumeInput = {
  type: "postback" | "quick_reply" | "text" | "timeout" | "delay_done";
  node_id: string;
  payload?: string | null;
  is_echo?: boolean;
};

// formato de manywolf.get_run_context
type RunContext = {
  workspace_id: string;
  status: string;
  current_node_id: string | null;
  graph: unknown;
  source_ref: string;
  trigger_kind: string;
  ig_account_id: string;
  contact: {
    id: string;
    name: string | null;
    first_name: string | null;
    username: string | null;
    igsid: string | null;
  };
  conversation: { last_inbound_at: string | null; automation_paused: boolean } | null;
  private_reply_sent_at: string | null;
  commented_at: string | null;
  sends_paused_until: string | null;
  flow_active: boolean;
  // B24: o run espera no nó com a mensagem dele ainda pendente (espera implícita depois da resposta privada)
  waiting_reply?: boolean;
};

type Advance = {
  step: "entered" | "completed" | "failed" | "skipped";
  next: string | null;
  run: "running" | "waiting_input" | "waiting_delay" | "completed" | "failed" | "ended_window_closed" | "expired";
  nextRunAt?: Date;
  waitingUntil?: Date;
  error?: string;
};
// retomada do nó de mensagem com timeout_minutes (B3.28c): o avanço vai pela advance_message_wait, que arbitra pelo
// horário do toque e move o run para o destino de quem ganha; targets: marca de cada escolha → destino, e "timeout" →
// destino do lembrete; mark: a marca do toque deste job (reply)
type Arbitrate = { input: "reply" | "timeout"; mark: string | null; targets: Record<string, string> };
// retry: userMessage vai para o run se esta for a última tentativa
// reschedule: volta para a fila nesse horário sem gastar tentativa
// jobError: o run terminou e o job termina dead com esse motivo
// applied: apply_send_outcome já gravou tudo; result, quando há, é o que o job devolve
type Outcome =
  | { advance: Advance; jobError?: string; arbitrate?: Arbitrate }
  | { retry: string; userMessage: string }
  | { reschedule: Date; reason: string }
  | { applied: { moved: boolean; run: string; next: string | null; result?: HandlerResult } };
type Call = (fn: string, args: Record<string, unknown>) => Promise<unknown>;

const MAX_NODES = 20;
// pegam o run ou alteram o run, as mensagens e as respostas públicas dele: vão com o claim do job (B2.8b)
const OWNED = new Set([
  "acquire_run",
  "advance_run",
  "create_outbound_message",
  "mark_private_reply_sent",
  "claim_outbound_send_until",
  "apply_send_outcome",
  "apply_flow_action",
  "create_public_reply",
  "claim_public_reply",
  "apply_public_reply_outcome",
  "end_paused_run",
  // B24 (c)
  "end_flow_off_wait",
  "advance_message_wait",
  // B24b
  "confirm_send_by_reply",
]);
const MINUTE_MS = 60_000;
const DAY_MS = 24 * 60 * MINUTE_MS;
const UNCONFIRMED = "envio sem confirmação da Meta; confira a conversa";
const UNSUPPORTED = "nó ainda não suportado";
const INVALID_GRAPH = "fluxo inválido ou nó atual não encontrado";
const WINDOW_CLOSED = "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.";
// fix-ig (05/11): depois da resposta privada a um comentário, sem nada da pessoa depois dela (closedText)
// B24: espera implícita depois da resposta privada: o motivo no run enquanto espera, o prazo (desde a resposta privada)
// e o motivo quando o prazo vence
const AWAITING = "Aguardando a pessoa responder para mandar as próximas mensagens.";
const REPLY_WAIT_MS = 7 * 24 * 60 * 60_000;
const NO_REPLY = "A pessoa não respondeu em 7 dias.";
const REPLY_NEEDED =
  "O Instagram só libera a próxima mensagem depois que a pessoa tocar num botão ou responder. Coloque um botão na " +
  "mensagem anterior.";
const NO_TOKEN = "A conta do Instagram não está conectada.";
const REFUSED = "O Instagram recusou o envio.";
const EXPIRED = "comentário com mais de 7 dias; a Meta não permite responder";
const PAUSED = "envios da conta pausados";
const EXHAUSTED = "O Instagram ficou instável e não conseguimos enviar depois de 5 tentativas.";
const INTERNAL = "Falha interna ao processar o fluxo.";
const FLOW_OFF = "fluxo desligado antes da resposta";
const PUBLIC_UNCONFIRMED = "resposta pública sem confirmação da Meta";
// mídia (B3.20d): o arquivo conferido de novo no envio (workspace do run, enviado, kind igual ao type do anexo)
const ASSET_UNAVAILABLE = "O anexo da mensagem não existe neste workspace, não terminou de enviar ou é de outro tipo.";
// a resposta privada do comentário vai só com texto e botões no ig-send
const MEDIA_PRIVATE_REPLY = "Mídia não pode ser a resposta privada do comentário. Envie um texto antes da mídia.";
// a URL assinada não é gravada nem logada; a erro do Storage vira este texto fixo (sem a mensagem dele)
const SIGNED_URLS_FAILED = "assinatura das URLs do anexo falhou";
// URL assinada de 1 h (desenho da B3.20): a Meta baixa o arquivo depois de aceitar o envio e pode tentar de novo; o
// job gera outra a cada tentativa, então a URL não precisa valer mais que isso
const SIGNED_URL_SECONDS = 3600;
const PUBLIC_REFUSED = "O Instagram recusou a resposta pública.";
const PUBLIC_UNSTABLE = "O Instagram ficou instável e a resposta pública não foi enviada.";
const PUBLIC_EXPIRED = "Resposta pública não enviada: passaram 7 dias desde o comentário.";

export async function runFlow(
  runId: string,
  signal: AbortSignal,
  deps: EngineDeps,
  info: RunInfo,
  input?: ResumeInput,
): Promise<HandlerResult> {
  const call: Call = async (fn, args) => {
    const owned = OWNED.has(fn) ? { ...args, p_job_id: info.jobId, p_claim_token: info.claimToken } : args;
    const { data, error } = await deps.rpc(fn, owned, signal);
    if (error) throw error;
    return data;
  };
  let workspaceId = info.workspaceId;
  const log = (level: "log" | "warn" | "error", entry: Record<string, unknown>) =>
    deps.log(level, { ...entry, requestId: info.requestId, workspace_id: workspaceId, run_id: runId });

  // nó atual do último contexto lido: base do advance_run de falha interna na última tentativa
  let currentNode: string | null | undefined;
  // pausa do último contexto lido (B3.4b): na última tentativa o run fecha pela pausa, não como falha
  let currentPaused = false;
  try {
    let next: string | null = null;
    for (let i = 0; i < MAX_NODES; i++) {
      const ctx = (await call("get_run_context", { p_run_id: runId })) as RunContext;
      // B10e: run de outro workspace (o do job): não mexe no run, sem token e sem HTTP; o job fecha dead
      if (info.workspaceId !== null && ctx.workspace_id !== info.workspaceId) {
        log("warn", { msg: "mw-job-worker: run_flow de outro workspace", codigo: "workspace" });
        return { ok: false, retry: false, error: "falha: workspace" };
      }
      // retomada só na 1ª leitura e com o run parado; em running o job segue do nó atual, como a continuação de
      // 20 nós ou a volta de um 368 (B2.8b); depois o loop segue normal
      const resume = i === 0 && ctx.status !== "running" ? input : undefined;
      if (!resume && ctx.status !== "running") return { ok: true };
      workspaceId = ctx.workspace_id;
      currentNode = ctx.current_node_id;

      // conversa pausada (B3.4): este passo encerra o run, qualquer que seja o input (eco e texto no nó de botões
      // também); input velho, de uma espera que o run já deixou, não é passo deste run
      const paused = ctx.conversation?.automation_paused === true && (!resume || waitingFor(ctx, resume));
      currentPaused = paused;

      const parsed = validateFlowGraph(ctx.graph);
      const node = parsed.ok ? parsed.graph.nodes.find((n) => n.id === ctx.current_node_id) : undefined;
      // B24 (c): espera implícita com o fluxo pausado ou arquivado: a mensagem que esperava vira não enviada e o run
      // termina no mesmo passo (end_flow_off_wait), depois de pegar o run
      const flowOffWait = resume !== undefined && !paused && resume.is_echo !== true && ctx.waiting_reply === true &&
        !ctx.flow_active && waitingFor(ctx, resume);
      // a retomada decide antes de pegar o run (só leitura)
      const resumed = resume && !paused && !flowOffWait ? await resumeAt(node, parsed, ctx, resume, runId) : undefined;
      // eco, run fora da espera do input, texto no nó de botões ou escolha sem aresta: nada muda
      if (resumed === null) {
        log("log", {
          msg: "mw-job-worker: run_flow retomada sem efeito",
          node_id: ctx.current_node_id,
          run_status: ctx.status,
          retomada: resume?.type ?? null,
        });
        return { ok: true };
      }
      // dono do run (B2.8b): pega antes da primeira alteração; false = outro job é o dono e este só conclui
      if (i === 0 && (await call("acquire_run", { p_run_id: runId })) !== true) {
        log("log", {
          msg: "mw-job-worker: run_flow outro job é o dono",
          node_id: ctx.current_node_id,
          run_status: ctx.status,
          retomada: resume?.type ?? null,
        });
        return { ok: true };
      }
      const outcome = paused
        ? await endPaused(ctx.current_node_id, runId, call, { ...deps, log })
        : flowOffWait
        ? await endFlowOffWait(ctx.current_node_id, runId, call, { ...deps, log })
        : resumed ??
          (parsed.ok && node
            ? await runNode(node, parsed.graph, ctx, runId, call, signal, { ...deps, log }, info.lastAttempt)
            : failAt(ctx.current_node_id, INVALID_GRAPH));

      if ("applied" in outcome) {
        const ap = outcome.applied;
        if (ap.result) return ap.result;
        if (!ap.moved || ap.run !== "running") return { ok: true };
        next = ap.next;
        continue;
      }
      if ("reschedule" in outcome) {
        log("warn", {
          msg: "mw-job-worker: run_flow reagendado",
          node_id: ctx.current_node_id,
          ate: outcome.reschedule.toISOString(),
        });
        return { ok: false, retry: true, error: outcome.reason, rescheduleAt: outcome.reschedule };
      }
      let step: { advance: Advance; jobError?: string; arbitrate?: Arbitrate };
      if ("retry" in outcome) {
        if (!info.lastAttempt) {
          log("warn", { msg: "mw-job-worker: run_flow com retry", node_id: ctx.current_node_id, erro: outcome.retry });
          return { ok: false, retry: true, error: outcome.retry };
        }
        // última tentativa: o run não fica running com o job morto
        log("error", { msg: "mw-job-worker: run_flow última tentativa", node_id: ctx.current_node_id, erro: outcome.retry });
        step = { ...failAt(ctx.current_node_id, outcome.userMessage), jobError: outcome.userMessage };
      } else {
        step = outcome;
      }
      const a = step.advance;
      const advanceRun = () =>
        call("advance_run", {
          p_run_id: runId,
          p_expected_node_id: ctx.current_node_id,
          p_step_status: a.step,
          p_next_node_id: a.next,
          p_run_status: a.run,
          p_next_run_at: a.nextRunAt?.toISOString() ?? null,
          p_waiting_until: a.waitingUntil?.toISOString() ?? null,
          p_error: a.error ?? null,
        });
      const moved = step.arbitrate
        ? await arbitrated(step.arbitrate, ctx.current_node_id, runId, call, advanceRun, log)
        : await advanceRun();
      log("log", {
        msg: "mw-job-worker: run_flow",
        node_id: ctx.current_node_id,
        node_type: node?.type ?? null,
        step: a.step,
        run_status: a.run,
        avancou: moved === true,
        retomada: resume?.type ?? null,
      });
      if (step.jobError !== undefined) return { ok: false, retry: false, error: step.jobError };
      // false: outro worker avançou ou o run terminou
      if (moved !== true || a.run !== "running") return { ok: true };
      next = a.next;
    }

    // 20 nós e ainda running: o próprio job volta para a fila agora e, no próximo claim, pega o run de novo como o
    // mesmo job e segue do nó atual (B2.8b); reschedule_job não gasta tentativa
    log("log", { msg: "mw-job-worker: run_flow continua no próximo claim", node_id: next });
    return { ok: false, retry: true, error: "continua depois de 20 nós", rescheduleAt: deps.now() };
  } catch (err) {
    // B3.28c: só o código por lista permitida (_shared/http.ts), nunca a mensagem do banco ou da dependência
    log("error", { msg: "mw-job-worker: run_flow falhou", codigo: errorCode(err) });
    // última tentativa: uma tentativa, sem lançar, de não deixar o run running com o job morto
    if (info.lastAttempt) {
      try {
        // retomada sem contexto lido: só o nó em que o run esperava, nunca um nó relido para onde ele já andou
        let nodeId: string | null;
        let closeByPause = currentPaused;
        if (currentNode !== undefined) {
          nodeId = currentNode;
        } else if (input) {
          nodeId = input.node_id;
        } else {
          const ctx = (await call("get_run_context", { p_run_id: runId })) as RunContext;
          nodeId = ctx.current_node_id;
          closeByPause = ctx.conversation?.automation_paused === true;
        }
        // só o dono fecha (B2.8b): false = outro job é o dono e segue com o run
        if ((await call("acquire_run", { p_run_id: runId })) === true) {
          // conversa pausada (B3.4b): fecha pela pausa, como os outros caminhos; applied false = outro dono ou o run
          // andou. Pausa desfeita sob o lock: fecha como falha interna, como antes
          const ended = closeByPause
            ? (await call("end_paused_run", { p_run_id: runId, p_expected_node_id: nodeId })) as { ended?: unknown }
            : undefined;
          if (ended === undefined || ended.ended === false) {
            await call("advance_run", {
              p_run_id: runId,
              p_expected_node_id: nodeId,
              p_step_status: "failed",
              p_next_node_id: nodeId,
              p_run_status: "failed",
              p_next_run_at: null,
              p_waiting_until: null,
              p_error: INTERNAL,
            });
          }
        }
      } catch (closeErr) {
        log("error", { msg: "mw-job-worker: run_flow não encerrou o run", codigo: errorCode(closeErr) });
      }
    }
    return { ok: false, retry: true, error: `falha: ${errorCode(err)}` };
  }
}

function runNode(
  node: FlowNode,
  graph: FlowGraph,
  ctx: RunContext,
  runId: string,
  call: Call,
  signal: AbortSignal,
  deps: EngineDeps,
  lastAttempt: boolean,
): Promise<Outcome> | Outcome {
  switch (node.type) {
    case "trigger":
      return goOn(graph, node.id);
    case "send_message":
      return sendNode(node, graph, ctx, runId, call, signal, deps, lastAttempt);
    case "wait_reply":
      return {
        advance: {
          step: "entered",
          next: node.id,
          run: "waiting_input",
          waitingUntil: new Date(deps.now().getTime() + node.data.timeout_minutes * MINUTE_MS),
        },
      };
    case "delay":
      return {
        advance: {
          step: "entered",
          next: node.id,
          run: "waiting_delay",
          // seconds, ou o legado minutes (B3.21)
          nextRunAt: new Date(deps.now().getTime() + delaySeconds(node.data) * 1000),
        },
      };
    case "condition":
      return conditionNode(node, graph, ctx, runId, call, signal, deps);
    case "action":
      return actionNode(node.data, node.id, graph, runId, call, deps);
    case "handoff":
      return actionNode({ kind: "handoff" }, node.id, graph, runId, call, deps);
    case "public_reply":
      return publicReplyNode(node, graph, ctx, runId, call, signal, deps);
  }
}

// retomada (B2.7): null = o evento não muda o run e o job só conclui
// compare-and-set: o run precisa estar no nó e no status em que esperava quando o job foi criado
async function resumeAt(
  node: FlowNode | undefined,
  parsed: FlowGraphResult,
  ctx: RunContext,
  input: ResumeInput,
  runId: string,
): Promise<{ advance: Advance; arbitrate?: Arbitrate } | null> {
  // eco nunca retoma
  if (input.is_echo === true || !waitingFor(ctx, input)) return null;
  if (!parsed.ok || !node) return failAt(ctx.current_node_id, INVALID_GRAPH);
  // fluxo pausado ou arquivado: termina sem enviar, qualquer que seja o input
  if (!ctx.flow_active) return { advance: { step: "skipped", next: node.id, run: "completed", error: FLOW_OFF } };
  // B24: espera implícita (a mensagem do nó ainda não saiu): a resposta da pessoa (texto, botão ou resposta rápida) ou o
  // prazo voltam o run ao nó; o envio decide de novo (sai com a conversa aberta, espera de novo ou termina no prazo)
  if (ctx.waiting_reply === true && node.type === "send_message" && input.type !== "delay_done") {
    return { advance: { step: "entered", next: node.id, run: "running" } };
  }
  if (input.type === "delay_done") return node.type === "delay" ? goOn(parsed.graph, node.id) : null;
  // wait_reply: qualquer postback, quick reply ou texto é resposta
  if (node.type === "wait_reply") return follow(parsed.graph, node.id, input.type === "timeout" ? "timeout" : "reply");
  if (node.type !== "send_message") return null;
  // botões ou quick replies sem toque no prazo: com timeout_minutes (B3.28), segue a saída "timeout" (o validador exige
  // a aresta); sem o campo, 24 h sem toque encerra, como antes (um botão de id "timeout" de fluxo antigo não é a saída)
  // B3.28c: com timeout_minutes, toque e prazo são arbitrados no banco pelo horário do toque (advance_message_wait),
  // qualquer que seja a ordem da fila; os dois jobs levam os destinos das duas saídas
  const buttons = (node.data.buttons ?? []).filter((b) => b.type !== "url");
  const choices = [...buttons, ...(node.data.quick_replies ?? [])];
  const targets = async (): Promise<Record<string, string>> => {
    const map: Record<string, string> = {};
    for (const c of choices) {
      const next = follow(parsed.graph, node.id, c.id)?.advance.next;
      if (next) map[await choiceMark(runId, node.id, c.id)] = next;
    }
    const reminder = follow(parsed.graph, node.id, "timeout")?.advance.next;
    if (reminder) map.timeout = reminder;
    return map;
  };
  if (input.type === "timeout") {
    const reminder = node.data.timeout_minutes !== undefined ? follow(parsed.graph, node.id, "timeout") : null;
    if (!reminder) return failAt(node.id, closedText(ctx), "ended_window_closed");
    return { ...reminder, arbitrate: { input: "timeout", mark: null, targets: await targets() } };
  }
  // o payload é a marca da escolha (B2.7b): segue a aresta da que bate com este run e este nó; clique de outro
  // nó ou de outro run e texto (payload null) não batem e não avançam; botão de link não é escolha
  for (const choice of choices) {
    const choiceMarkValue = await choiceMark(runId, node.id, choice.id);
    if (choiceMarkValue !== input.payload) continue;
    const go = follow(parsed.graph, node.id, choice.id);
    return go && node.data.timeout_minutes !== undefined
      ? { ...go, arbitrate: { input: "reply", mark: choiceMarkValue, targets: await targets() } }
      : go;
  }
  return null;
}

// avanço arbitrado do nó de mensagem com timeout_minutes (B3.28c): true = andou, para o destino de quem ganhou (o toque
// até o prazo, inclusive igual, ou o prazo, se o toque veio depois), mesmo que não seja o caminho deste job. Banco antes
// da 20261129120000 (sem a função, PGRST202): a advance_run de antes, em que vence quem anda primeiro
async function arbitrated(
  arb: Arbitrate,
  nodeId: string | null,
  runId: string,
  call: Call,
  advanceRun: () => Promise<unknown>,
  log: (level: "log" | "warn" | "error", entry: Record<string, unknown>) => void,
): Promise<boolean> {
  let result: { moved?: unknown; decided?: unknown };
  try {
    result = (await call("advance_message_wait", {
      p_run_id: runId,
      p_node_id: nodeId,
      p_targets: arb.targets,
      p_input: arb.input,
      p_mark: arb.mark,
    })) as typeof result;
  } catch (err) {
    if ((err as { code?: unknown } | null)?.code !== "PGRST202") throw err;
    log("warn", { msg: "mw-job-worker: advance_message_wait ausente; avanço sem arbitragem", node_id: nodeId });
    return (await advanceRun()) === true;
  }
  if (result.moved === true && (result.decided === "reply" || result.decided === "timeout") && result.decided !== arb.input) {
    log("log", {
      msg: "mw-job-worker: run_flow toque e prazo arbitrados",
      node_id: nodeId,
      retomada: arb.input,
      ganhou: result.decided === "reply" ? "toque" : "prazo",
    });
  }
  return result.moved === true;
}

// o run ainda está no nó e no status em que esperava quando o job de retomada foi criado
function waitingFor(ctx: RunContext, input: ResumeInput): boolean {
  const waiting = input.type === "delay_done" ? "waiting_delay" : "waiting_input";
  return ctx.status === waiting && ctx.current_node_id === input.node_id;
}

// conversa pausada (B3.4): encerra o run no nó atual, completed com o passo skipped; a mensagem ou resposta pública
// pending do nó vira failed no mesmo lock (manywolf.end_paused_run). applied false: outro job é o dono ou o run andou
async function endPaused(nodeId: string | null, runId: string, call: Call, deps: EngineDeps): Promise<Outcome> {
  const ended = (await call("end_paused_run", { p_run_id: runId, p_expected_node_id: nodeId })) as {
    applied?: unknown;
    ended?: unknown;
    run_status?: unknown;
    next_node_id?: unknown;
  };
  // retomada entre a leitura do passo e o lock da conversa (B3.4b): nada mudou; o mesmo job volta para a fila agora,
  // sem gastar tentativa, e no próximo claim segue do nó atual ou aplica o mesmo input
  if (ended.ended === false) {
    deps.log("log", { msg: "mw-job-worker: run_flow pausa desfeita antes do encerramento", node_id: nodeId });
    return { reschedule: deps.now(), reason: "pausa desfeita antes do encerramento" };
  }
  deps.log("log", {
    msg: "mw-job-worker: end_paused_run",
    node_id: nodeId,
    applied: ended.applied === true,
    run_status: ended.run_status ?? null,
  });
  return {
    applied: {
      moved: ended.applied === true,
      run: String(ended.run_status),
      next: (ended.next_node_id as string | null | undefined) ?? null,
    },
  };
}

// B24 (c): fluxo desligado durante a espera implícita (manywolf.end_flow_off_wait): a mensagem pending do nó vira
// failed com o motivo fixo e o run termina completed com o passo skipped, no mesmo lock. ended false: o fluxo voltou a
// ficar ativo antes do lock; o mesmo job volta para a fila agora, sem gastar tentativa, e retoma pela regra de sempre
async function endFlowOffWait(nodeId: string | null, runId: string, call: Call, deps: EngineDeps): Promise<Outcome> {
  const ended = (await call("end_flow_off_wait", { p_run_id: runId, p_expected_node_id: nodeId })) as {
    applied?: unknown;
    ended?: unknown;
    run_status?: unknown;
    next_node_id?: unknown;
  };
  if (ended.ended === false) {
    deps.log("log", { msg: "mw-job-worker: run_flow fluxo reativado antes do encerramento", node_id: nodeId });
    return { reschedule: deps.now(), reason: "fluxo reativado antes do encerramento" };
  }
  deps.log("log", {
    msg: "mw-job-worker: end_flow_off_wait",
    node_id: nodeId,
    applied: ended.applied === true,
    run_status: ended.run_status ?? null,
  });
  return {
    applied: {
      moved: ended.applied === true,
      run: String(ended.run_status),
      next: (ended.next_node_id as string | null | undefined) ?? null,
    },
  };
}

// marca do botão ou da quick reply (B2.7b): "p" + 20 primeiros hexadecimais de sha256(run_id:node_id:id);
// cabe no formato de id do ig-send
async function choiceMark(runId: string, nodeId: string, choiceId: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${runId}:${nodeId}:${choiceId}`));
  return "p" + Array.from(new Uint8Array(digest, 0, 10), (b) => b.toString(16).padStart(2, "0")).join("");
}

async function sendNode(
  node: Extract<FlowNode, { type: "send_message" }>,
  graph: FlowGraph,
  ctx: RunContext,
  runId: string,
  call: Call,
  signal: AbortSignal,
  deps: EngineDeps,
  lastAttempt: boolean,
): Promise<Outcome> {
  const buttons = node.data.buttons ?? [];
  const quickReplies = node.data.quick_replies ?? [];
  // com botão de postback ou quick reply espera o clique no próprio nó por até 24 h (retomada: B2.7), ou pelo tempo
  // sem resposta do nó (timeout_minutes, B3.28); só com links segue a saída padrão ou termina
  const choices = buttons.filter((b) => b.type !== "url").length + quickReplies.length;
  const waitMs = node.data.timeout_minutes !== undefined ? node.data.timeout_minutes * MINUTE_MS : DAY_MS;
  const done = (): { advance: Advance } =>
    choices > 0
      ? { advance: { step: "entered", next: node.id, run: "waiting_input", waitingUntil: new Date(deps.now().getTime() + waitMs) } }
      : goOn(graph, node.id);

  const channel = ctx.trigger_kind === "ig_comment" && ctx.private_reply_sent_at === null
    ? "private_reply"
    : windowOpen(ctx, deps.now())
    ? "message"
    : "closed";
  // imagem e quick reply em private reply não têm envio no ig-send
  if (node.data.image_url !== undefined || (channel === "private_reply" && quickReplies.length > 0)) {
    return failAt(node.id, UNSUPPORTED);
  }
  // nó com anexo (B3.20d): sem texto nem botões (o validador garante); a resposta privada não leva mídia
  const attachments = node.data.attachments;
  if (attachments !== undefined && channel === "private_reply") return failAt(node.id, MEDIA_PRIVATE_REPLY);

  // botão e quick reply vão com a marca do run (B2.7b), calculada antes de gravar ou reservar qualquer coisa;
  // link vai como web_url, sem marca
  const igButtons: IgButton[] = await Promise.all(
    buttons.map(async (b): Promise<IgButton> =>
      b.type === "url"
        ? { type: "web_url", title: b.title, url: b.url }
        : { type: "postback", title: b.title, payload: await choiceMark(runId, node.id, b.id) }
    ),
  );
  const igQuickReplies = await Promise.all(
    quickReplies.map(async (q) => ({ title: q.title, payload: await choiceMark(runId, node.id, q.id) })),
  );

  // mensagem com mídia grava o anexo como está no grafo (type e asset_id), nunca a URL; sem texto, body nulo
  const text = attachments === undefined ? render(node.data.text, ctx.contact) : null;
  const created = (await call("create_outbound_message", {
    p_run_id: runId,
    p_node_id: node.id,
    p_body: text,
    p_attachments: (attachments ?? []).map((a) => ({ type: a.type, asset_id: a.asset_id })),
  })) as { applied?: unknown; message_id: string; status: string };
  // applied false: outro job é o dono do run (B2.8b); só conclui
  if (created.applied === false) return { applied: { moved: false, run: "", next: null, result: { ok: true } } };
  const messageId = created.message_id;

  // B24b: a mensagem em sending sem confirmação da Meta foi entregue se o contato já respondeu depois dela (clique, quick
  // reply ou texto): vira sent e o run segue pelo 1º toque numa escolha do nó, ou, sem toque, como no envio confirmado
  // (done); tudo numa transação (manywolf.confirm_send_by_reply). null: sem resposta, o run não é deste job ou banco
  // antes da 20270158120000 (PGRST202); o motor segue como antes. Nunca reenvia
  const confirmByReply = async (): Promise<Outcome | null> => {
    const targets: Record<string, string> = {};
    for (const c of [...buttons.filter((b) => b.type !== "url"), ...quickReplies]) {
      const next = follow(graph, node.id, c.id)?.advance.next;
      if (next) targets[await choiceMark(runId, node.id, c.id)] = next;
    }
    const a = done().advance;
    let res: { confirmed?: unknown; decided?: unknown; run_status?: unknown; next_node_id?: unknown };
    try {
      res = (await call("confirm_send_by_reply", {
        p_message_id: messageId,
        p_run_id: runId,
        p_node_id: node.id,
        p_targets: targets,
        p_on_reply: {
          step_status: a.step,
          next_node_id: a.next,
          run_status: a.run,
          waiting_until: a.waitingUntil?.toISOString() ?? null,
        },
        p_via_private_reply: channel === "private_reply",
      })) as typeof res;
    } catch (err) {
      if ((err as { code?: unknown } | null)?.code !== "PGRST202") throw err;
      deps.log("warn", { msg: "mw-job-worker: confirm_send_by_reply ausente; envio sem confirmação", node_id: node.id });
      return null;
    }
    deps.log("log", {
      msg: "mw-job-worker: confirm_send_by_reply",
      node_id: node.id,
      confirmed: res?.confirmed === true,
      decided: res?.decided ?? null,
    });
    if (res?.confirmed !== true) return null;
    return {
      applied: {
        moved: true,
        run: String(res.run_status),
        next: (res.next_node_id as string | null | undefined) ?? null,
      },
    };
  };

  // um dono por run (APLICADAS.md): sending aqui é de uma execução que já não é dona do run; não reenvia
  if (created.status === "sending") return (await confirmByReply()) ?? failAt(node.id, UNCONFIRMED);
  if (created.status === "failed") return failAt(node.id, REFUSED);
  if (created.status !== "pending") {
    // enviada numa tentativa que não chegou a avançar
    if (channel === "private_reply") await call("mark_private_reply_sent", { p_run_id: runId });
    return done();
  }

  // resultado do envio aplicado numa transação só (manywolf.apply_send_outcome)
  // reason: erro do job em retry ou reagendamento; result: devolvido depois de aplicar (job dead)
  const apply = async (outcome: Record<string, unknown>, reason = "", result?: HandlerResult): Promise<Outcome> => {
    let applied: { applied?: unknown; job_action?: unknown; run_at?: unknown };
    try {
      applied = (await call("apply_send_outcome", {
        p_message_id: messageId,
        p_run_id: runId,
        p_expected_node_id: node.id,
        p_outcome: outcome,
      })) as typeof applied;
    } catch (err) {
      // nada aplicado: depois do HTTP a mensagem segue em sending e o retry falha o run sem reenviar;
      // antes do HTTP segue pending
      deps.log("error", {
        msg: "mw-job-worker: apply_send_outcome falhou",
        node_id: node.id,
        kind: outcome.kind,
        mid: outcome.mid ?? null,
        codigo: errorCode(err),
      });
      throw err;
    }
    deps.log("log", {
      msg: "mw-job-worker: apply_send_outcome",
      node_id: node.id,
      kind: outcome.kind,
      applied: applied.applied === true,
      job_action: applied.job_action ?? null,
    });
    // applied false: outro worker já aplicou; só conclui o job
    if (applied.applied !== true) return { applied: { moved: false, run: "", next: null, result: { ok: true } } };
    if (applied.job_action === "reschedule") {
      const rescheduleAt = new Date(String(applied.run_at));
      return { applied: { moved: true, run: "running", next: node.id, result: { ok: false, retry: true, error: reason, rescheduleAt } } };
    }
    if (applied.job_action === "retry") {
      return { applied: { moved: true, run: "running", next: node.id, result: { ok: false, retry: true, error: reason } } };
    }
    return {
      applied: {
        moved: true,
        run: String(outcome.run_status),
        next: (outcome.next_node_id as string | null | undefined) ?? node.id,
        result,
      },
    };
  };

  // terminal antes do HTTP: a mensagem vai de pending a failed no mesmo apply, sem claim;
  // se o apply falhar ela segue pending e o retry chega ao mesmo motivo
  const failBeforeSend = (
    category: string,
    lastError: string,
    runStatus: "failed" | "ended_window_closed" | "expired" = "failed",
    result?: HandlerResult,
  ): Promise<Outcome> =>
    apply({
      kind: "final",
      before_send: true,
      category,
      run_status: runStatus,
      last_error: lastError,
      error_code: category,
      reconnect: false,
      unreachable: false,
      notify_kind: null,
      slot_window_start: null,
    }, lastError, result);

  if (channel === "closed") {
    // B24: depois da resposta privada, sem nada da pessoa: a mensagem fica pendente e o run espera a resposta até 7 dias
    // da resposta privada (a retomada volta a este nó); vencido, termina sem enviar. DM comum, ou a resposta da pessoa
    // já fora das 24 h: como antes
    if (awaitingReply(ctx)) {
      const until = Date.parse(ctx.private_reply_sent_at ?? "") + REPLY_WAIT_MS;
      if (deps.now().getTime() < until) {
        return { advance: { step: "entered", next: node.id, run: "waiting_input", waitingUntil: new Date(until), error: AWAITING } };
      }
      return await failBeforeSend("no_reply", NO_REPLY, "expired");
    }
    return await failBeforeSend("window_closed", closedText(ctx), "ended_window_closed");
  }

  // antes de qualquer HTTP: private reply só até 7 dias do comentário
  if (channel === "private_reply" && !isPrivateReplyAllowed(ctx.commented_at, deps.now())) {
    return await failBeforeSend("expired", EXPIRED, "expired");
  }

  // conta pausada (368): a mensagem segue pending e o job volta no fim da pausa
  const pausedUntil = ctx.sends_paused_until === null ? NaN : Date.parse(ctx.sends_paused_until);
  if (pausedUntil > deps.now().getTime()) return { reschedule: new Date(pausedUntil), reason: PAUSED };

  const token = await call("get_ig_token", { p_ig_account_id: ctx.ig_account_id, p_workspace_id: ctx.workspace_id });
  if (typeof token !== "string" || token === "") return await failBeforeSend("auth", NO_TOKEN);

  // mídia (B3.20d): o arquivo conferido de novo antes do envio (flow_asset_paths só devolve os enviados do workspace
  // do run) e a URL assinada gerada agora, a cada tentativa; a URL só vai para o ig-send
  let media: IgAttachment[] | undefined;
  if (attachments !== undefined) {
    const found = (await call("flow_asset_paths", {
      p_workspace_id: ctx.workspace_id,
      p_asset_ids: attachments.map((a) => a.asset_id),
    })) as { id: string; kind: string; path: string }[] | null;
    const byId = new Map((found ?? []).map((f) => [String(f.id).toLowerCase(), f]));
    const assets = attachments.map((a) => ({ a, asset: byId.get(a.asset_id.toLowerCase()) }));
    if (assets.some(({ a, asset }) => !asset || asset.kind !== a.type)) {
      return await failBeforeSend("asset_unavailable", ASSET_UNAVAILABLE);
    }
    let signed: { path: string; url: string }[];
    try {
      if (!deps.signedUrls) throw new Error(SIGNED_URLS_FAILED);
      signed = await deps.signedUrls(assets.map(({ asset }) => asset!.path), SIGNED_URL_SECONDS);
    } catch {
      // erro do Storage: a mensagem segue pending e o job tenta de novo; nunca a mensagem dele (pode trazer a URL)
      throw new Error(SIGNED_URLS_FAILED);
    }
    const byPath = new Map(signed.map((s) => [s.path, s.url]));
    media = assets.map(({ a, asset }) => ({ type: a.type, url: byPath.get(asset!.path) ?? "" }));
    if (media.some((m) => m.url === "")) throw new Error(SIGNED_URLS_FAILED);
  }

  // B10c2: prazo (janela de 24 h da DM ou 7 dias da private reply), vaga de 750/h e claim numa transação só
  // (claim_outbound_send_until). Prazo vencido, hora cheia ou claim recusado não mudam nada no banco; o envio sai logo
  // depois do claim, sem outra chamada ao banco no meio
  const deadline = channel === "private_reply"
    ? Date.parse(ctx.commented_at ?? "") + 7 * DAY_MS
    : Date.parse(ctx.conversation?.last_inbound_at ?? "") + DAY_MS;
  const claim = (await call("claim_outbound_send_until", {
    p_message_id: messageId,
    p_not_after: new Date(deadline).toISOString(),
    p_slot_ig_account_id: channel === "private_reply" ? ctx.ig_account_id : null,
  })) as { claimed?: unknown; reason?: unknown; slot_window_start?: unknown } | null;
  if (claim?.reason === "deadline") {
    // a mensagem segue pending: fecha antes do HTTP; se o apply falhar, a próxima execução fecha pela conferência inicial
    return channel === "private_reply"
      ? await failBeforeSend("expired", EXPIRED, "expired")
      : await failBeforeSend("window_closed", closedText(ctx), "ended_window_closed");
  }
  if (claim?.reason === "slots_full") {
    // B10b: hora cheia (750 por conta, janela da hora cheia): volta para a fila no início da hora seguinte sem gastar
    // tentativa, também na última; o prazo de 7 dias encerra
    const hour = 60 * MINUTE_MS;
    const nextHour = new Date(Math.floor(deps.now().getTime() / hour) * hour + hour);
    return { reschedule: nextHour, reason: "limite de 750 private replies por hora atingido" };
  }
  if (claim?.claimed !== true) return { retry: "mensagem mudou de estado antes do envio", userMessage: UNCONFIRMED };
  const slot: unknown = claim.slot_window_start ?? null;

  // exceção no fetch = timeout ou rede: não se sabe se a Meta recebeu
  let networkFailure = false;
  const trackedFetch: typeof fetch = async (input, init) => {
    try {
      return await deps.fetch(input, init);
    } catch (err) {
      networkFailure = true;
      throw err;
    }
  };
  const result: SendResult = media !== undefined
    ? await deps.send.sendMessage(
      { token, recipientId: ctx.contact.igsid ?? "", attachments: media, signal },
      { fetch: trackedFetch },
    )
    : channel === "private_reply"
    ? await deps.send.sendPrivateReply(
      { token, commentId: ctx.source_ref, text: text ?? "", buttons: igButtons, signal },
      { fetch: trackedFetch },
    )
    : await deps.send.sendMessage({
      token,
      recipientId: ctx.contact.igsid ?? "",
      text: text ?? "",
      buttons: igButtons,
      quickReplies: igQuickReplies,
      signal,
    }, { fetch: trackedFetch });

  const slotWindow = channel === "private_reply" ? slot : null;

  if (result.ok) {
    const a = done().advance;
    return await apply({
      kind: "sent",
      mid: result.mid ?? null,
      via_private_reply: channel === "private_reply",
      step_status: a.step,
      next_node_id: a.next,
      run_status: a.run,
      waiting_until: a.waitingUntil?.toISOString() ?? null,
      next_run_at: a.nextRunAt?.toISOString() ?? null,
    });
  }

  const e = result.error;
  deps.log("warn", {
    msg: "mw-job-worker: envio recusado",
    run_id: runId,
    node_id: node.id,
    canal: channel,
    categoria: e.category,
    code: e.code ?? null,
    subcode: e.subcode ?? null,
    retry: e.retry,
    rede: networkFailure,
    erro: e.rawMessage,
    mensagem_usuario: e.userMessage,
  });
  // fica em sending: com resposta do contato já gravada, confirma (B24b); senão, a próxima tentativa confere de novo e
  // falha o run sem reenviar; na última, o run falha agora
  if (networkFailure) return (await confirmByReply()) ?? { retry: UNCONFIRMED, userMessage: UNCONFIRMED };

  // 368: pausa a conta e volta no fim da pausa sem gastar tentativa, mesmo na última
  if (e.pauseAccountMs !== undefined) {
    return await apply({
      kind: "retry",
      pause_until: new Date(deps.now().getTime() + e.pauseAccountMs).toISOString(),
      slot_window_start: slotWindow,
    }, e.rawMessage);
  }
  if (e.retry && !lastAttempt) {
    return await apply({ kind: "retry", slot_window_start: slotWindow }, e.rawMessage);
  }
  // tentativas esgotadas: texto sem prometer nova tentativa; o userMessage da Meta fica no log acima
  const finalMessage = e.retry ? EXHAUSTED : e.userMessage;
  return await apply(
    {
      kind: "final",
      category: e.category,
      // regra: docs/instagram-integracao.md › Classificação de erro (2018028 → ended_window_closed)
      run_status: e.category === "window_closed" ? "ended_window_closed" : "failed",
      last_error: finalMessage,
      error_code: String(e.code ?? e.category),
      reconnect: e.reconnect === true,
      unreachable: e.category === "blocked",
      notify_kind: e.reconnect ? "ig_account_needs_reconnect" : e.category === "permission" ? "ig_permission_error" : null,
      slot_window_start: slotWindow,
    },
    e.rawMessage,
    // última tentativa com erro que teria retry: o job termina dead com o mesmo motivo
    e.retry ? { ok: false, retry: false, error: finalMessage } : undefined,
  );
}

// condição (B2.8): regras em E. Regra de tag: tags do contato do run (tag de outro workspace conta como "não tem").
// Regra follows_account (B45): a Meta diz se o contato segue a conta (uma chamada, só se houver essa regra); sem
// resposta da Meta (null, erro, sem token ou sem igsid) vale "segue" (fail open, plano em instagram-integracao.md)
async function conditionNode(
  node: Extract<FlowNode, { type: "condition" }>,
  graph: FlowGraph,
  ctx: RunContext,
  runId: string,
  call: Call,
  signal: AbortSignal,
  deps: EngineDeps,
): Promise<Outcome> {
  const rules = node.data.rules;
  const tagRules = rules.filter((r) => r.field === "tag");
  let has = new Set<string>();
  if (tagRules.length > 0) {
    const tags = (await call("get_run_contact_tags", { p_run_id: runId, p_tag_ids: tagRules.map((r) => r.value) })) as string[];
    has = new Set(tags);
  }
  let follows: boolean | null = null;
  if (rules.some((r) => r.field === "follows_account")) {
    const token = await call("get_ig_token", { p_ig_account_id: ctx.ig_account_id, p_workspace_id: ctx.workspace_id });
    follows = await checkFollowsAccount(
      { token: typeof token === "string" ? token : "", igsid: ctx.contact.igsid },
      { fetch: deps.fetch, signal },
    );
    deps.log("log", { msg: "mw-job-worker: condição segue a conta", node_id: node.id, resultado: follows ?? "sem resposta" });
  }
  const pass = rules.every((r) =>
    r.field === "tag" ? has.has(r.value) === (r.op === "has") : (follows ?? true) === (r.op === "is")
  );
  return follow(graph, node.id, pass ? "true" : "false") ?? failAt(node.id, INVALID_GRAPH);
}

// ação e humano (B2.8): efeito e avanço numa transação (manywolf.apply_flow_action); repetir o nó é sem efeito
async function actionNode(
  action: ActionData | { kind: "handoff" },
  nodeId: string,
  graph: FlowGraph,
  runId: string,
  call: Call,
  deps: EngineDeps,
): Promise<Outcome> {
  const applied = (await call("apply_flow_action", {
    p_run_id: runId,
    p_expected_node_id: nodeId,
    p_action: action,
    p_next_node_id: goOn(graph, nodeId).advance.next,
  })) as { applied?: unknown; run_status?: unknown; next_node_id?: unknown };
  deps.log("log", {
    msg: "mw-job-worker: apply_flow_action",
    node_id: nodeId,
    kind: action.kind,
    applied: applied.applied === true,
    run_status: applied.run_status ?? null,
  });
  return {
    applied: {
      moved: applied.applied === true,
      run: String(applied.run_status),
      next: (applied.next_node_id as string | null | undefined) ?? null,
    },
  };
}

// resposta pública (B2.8): só em run de comentário; mesmo protocolo da DM (pending, claim, uma chamada HTTP,
// resultado e avanço numa transação: manywolf.apply_public_reply_outcome). Falha grava o motivo e o run segue
// pela aresta padrão; só o 368 volta para a fila.
async function publicReplyNode(
  node: Extract<FlowNode, { type: "public_reply" }>,
  graph: FlowGraph,
  ctx: RunContext,
  runId: string,
  call: Call,
  signal: AbortSignal,
  deps: EngineDeps,
): Promise<Outcome> {
  const go = goOn(graph, node.id).advance;
  const failOn = (error: string): { advance: Advance } => ({ advance: { ...go, step: "failed", error } });
  if (ctx.trigger_kind !== "ig_comment") return { advance: { ...go, step: "skipped" } };

  // variação fixa por run e nó: o retry manda o mesmo texto
  const variants = node.data.variants;
  const text = render(variants[await variantIndex(runId, node.id, variants.length)], ctx.contact);
  const created = (await call("create_public_reply", { p_run_id: runId, p_node_id: node.id, p_body: text })) as {
    applied?: unknown;
    public_reply_id: string;
    status: string;
    body: string;
  };
  // applied false: outro job é o dono do run (B2.8b); só conclui
  if (created.applied === false) return { applied: { moved: false, run: "", next: null, result: { ok: true } } };
  const replyId = created.public_reply_id;
  // um dono por run (APLICADAS.md): sending aqui é de uma execução que já não é dona do run, sem confirmação;
  // não reenvia
  if (created.status === "sending") return failOn(PUBLIC_UNCONFIRMED);
  if (created.status === "failed") return failOn(PUBLIC_REFUSED);
  if (created.status !== "pending") return { advance: go };

  // reason: erro do job no reagendamento
  const apply = async (outcome: Record<string, unknown>, reason = ""): Promise<Outcome> => {
    const applied = (await call("apply_public_reply_outcome", {
      p_public_reply_id: replyId,
      p_run_id: runId,
      p_expected_node_id: node.id,
      p_outcome: { ...outcome, next_node_id: go.next, run_status: go.run },
    })) as { applied?: unknown; job_action?: unknown; run_at?: unknown };
    deps.log("log", {
      msg: "mw-job-worker: apply_public_reply_outcome",
      node_id: node.id,
      kind: outcome.kind,
      applied: applied.applied === true,
      job_action: applied.job_action ?? null,
    });
    // applied false: outro worker já aplicou; só conclui o job
    if (applied.applied !== true) return { applied: { moved: false, run: "", next: null, result: { ok: true } } };
    if (applied.job_action === "reschedule") {
      const rescheduleAt = new Date(String(applied.run_at));
      return { applied: { moved: true, run: "running", next: node.id, result: { ok: false, retry: true, error: reason, rescheduleAt } } };
    }
    return { applied: { moved: true, run: go.run, next: go.next } };
  };

  // B10c2: 368 que persiste não reagenda para sempre: passados 7 dias do comentário (o prazo da private reply), a
  // resposta fecha como expired, sem envio, e o run segue pela saída padrão. B10c3: conferido antes da pausa, do token
  // e do claim, para a pausa que termina depois dos 7 dias não fazer outro POST
  const blockedTooLong = () => !isPrivateReplyAllowed(ctx.commented_at, deps.now());
  if (blockedTooLong()) return await apply({ kind: "final", before_send: true, error_code: "expired", last_error: PUBLIC_EXPIRED });

  // conta pausada (368): a resposta segue pending e o job volta no fim da pausa
  const pausedUntil = ctx.sends_paused_until === null ? NaN : Date.parse(ctx.sends_paused_until);
  if (pausedUntil > deps.now().getTime()) return { reschedule: new Date(pausedUntil), reason: PAUSED };

  const token = await call("get_ig_token", { p_ig_account_id: ctx.ig_account_id, p_workspace_id: ctx.workspace_id });
  if (typeof token !== "string" || token === "") {
    return await apply({ kind: "final", before_send: true, error_code: "auth", last_error: NO_TOKEN });
  }
  // false: outro worker pegou a resposta ou o run saiu de running; o job só conclui
  if ((await call("claim_public_reply", { p_public_reply_id: replyId })) !== true) {
    return { applied: { moved: false, run: "", next: null, result: { ok: true } } };
  }

  // exceção no fetch = timeout ou rede: não se sabe se a Meta recebeu
  let networkFailure = false;
  const trackedFetch: typeof fetch = async (input, init) => {
    try {
      return await deps.fetch(input, init);
    } catch (err) {
      networkFailure = true;
      throw err;
    }
  };
  // envia o texto gravado
  const result = await deps.send.sendPublicReply(
    { token, commentId: ctx.source_ref, text: created.body, signal },
    { fetch: trackedFetch },
  );
  if (result.ok) return await apply({ kind: "sent", reply_id: result.commentReplyId ?? null });

  const e = result.error;
  deps.log("warn", {
    msg: "mw-job-worker: resposta pública recusada",
    node_id: node.id,
    categoria: e.category,
    code: e.code ?? null,
    subcode: e.subcode ?? null,
    rede: networkFailure,
    erro: e.rawMessage,
  });
  // fica em sending e o run segue agora pelo advance_run do loop; o retry não reenvia
  if (networkFailure) return failOn(PUBLIC_UNCONFIRMED);
  if (e.pauseAccountMs !== undefined) {
    if (blockedTooLong()) return await apply({ kind: "final", error_code: "expired", last_error: PUBLIC_EXPIRED });
    return await apply({ kind: "retry", pause_until: new Date(deps.now().getTime() + e.pauseAccountMs).toISOString() }, e.rawMessage);
  }
  // transitório também sem retry do job: o userMessage dele promete nova tentativa
  return await apply({
    kind: "final",
    error_code: String(e.code ?? e.category),
    last_error: e.retry ? PUBLIC_UNSTABLE : e.userMessage,
  });
}

// variação da resposta pública (B2.8): 4 primeiros bytes de sha256(run_id:node_id) como inteiro, mod quantidade
async function variantIndex(runId: string, nodeId: string, count: number): Promise<number> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${runId}:${nodeId}`));
  return new DataView(digest).getUint32(0) % count;
}

// janela fechada: depois da resposta privada a um comentário, sem mensagem da pessoa depois dela, a Meta só libera a
// próxima com a interação (REPLY_NEEDED); o resto é a janela de 24 h da DM comum
function closedText(ctx: RunContext): string {
  return awaitingReply(ctx) ? REPLY_NEEDED : WINDOW_CLOSED;
}

// resposta privada enviada e nenhuma mensagem da pessoa depois dela (private_reply_sent_at só existe em run de
// comentário)
function awaitingReply(ctx: RunContext): boolean {
  const replied = ctx.private_reply_sent_at;
  const last = ctx.conversation?.last_inbound_at ?? null;
  return replied !== null && (last === null || Date.parse(last) <= Date.parse(replied));
}

// janela de 24 h aberta; depois da private reply, só com inbound mais novo que ela
function windowOpen(ctx: RunContext, now: Date): boolean {
  const lastInbound = ctx.conversation?.last_inbound_at ?? null;
  if (lastInbound === null || !isWithinMessagingWindow(lastInbound, now)) return false;
  return ctx.private_reply_sent_at === null || Date.parse(lastInbound) > Date.parse(ctx.private_reply_sent_at);
}

// {{first_name}}: first_name, senão primeira palavra do name, senão vazio
// variável vazia leva junto a vírgula logo antes dela (com os espaços); a vírgula logo depois só sai quando a
// variável abre o texto (B2.8c). Depois tira espaço antes de pontuação e colapsa espaços duplos
function render(text: string, contact: RunContext["contact"]): string {
  const firstName = contact.first_name?.trim() || contact.name?.trim().split(/\s+/)[0] || "";
  const values: Record<string, string> = { first_name: firstName, username: contact.username ?? "" };
  const dropIfEmpty = (match: string, name: string) => (values[name] === "" ? "" : match);
  return text
    .replace(/ *, *\{\{(first_name|username)\}\}/g, dropIfEmpty)
    .replace(/^ *\{\{(first_name|username)\}\} *, */, dropIfEmpty)
    .replace(/\{\{(first_name|username)\}\}/g, (_, name: string) => values[name])
    .replace(/ +(?=[!?,.:])/g, "")
    .replace(/ {2,}/g, " ")
    .trim();
}

// segue a aresta padrão; sem aresta o run termina
function goOn(graph: FlowGraph, nodeId: string): { advance: Advance } {
  const next = graph.edges.find((e) => e.source === nodeId && e.sourceHandle === undefined)?.target ?? null;
  return { advance: { step: "completed", next, run: next === null ? "completed" : "running" } };
}

// segue a saída do handle; sem aresta, null
function follow(graph: FlowGraph, nodeId: string, handle: string | null): { advance: Advance } | null {
  const next = graph.edges.find((e) => e.source === nodeId && e.sourceHandle === handle)?.target;
  return next === undefined ? null : { advance: { step: "completed", next, run: "running" } };
}

function failAt(
  nodeId: string | null,
  error: string,
  run: "failed" | "ended_window_closed" | "expired" = "failed",
): { advance: Advance } {
  return { advance: { step: "failed", next: nodeId, run, error } };
}
