// Envio manual (B3.3): job de manywolf.send_manual_message, um texto do atendente numa conversa, sem run.
// Mesmo protocolo do envio do motor (engine.ts): claim pending → sending, uma chamada HTTP, resultado numa transação
// (manywolf.apply_manual_send_outcome, que só aplica com o claim deste job).
// Janela de 24 h conferida de novo aqui: o job pode rodar depois de retry ou de pausa da conta.
// Timeout ou rede: não se sabe se a Meta recebeu; a mensagem falha sem reenviar. Sending ao reprocessar, idem.
// Erro de banco na última tentativa: failed sem reenviar; o que ainda ficar em pending ou sending com o job dead
// a varredura manywolf.fail_orphan_manual_messages fecha (B3.3b).
// Nunca loga token nem texto da mensagem.
import { isWithinMessagingWindow } from "../_shared/ig-send.ts";
import type { EngineDeps } from "./engine.ts";
import type { HandlerResult, Job } from "./handlers.ts";
import { errorMessage } from "./worker.ts";

export type ManualSendDeps = Pick<EngineDeps, "rpc" | "send" | "fetch" | "now" | "log">;

// formato de manywolf.get_manual_send_context
type ManualContext = {
  workspace_id: string;
  status: string;
  body: string | null;
  manual: boolean;
  ig_account_id: string;
  igsid: string | null;
  last_inbound_at: string | null;
  sends_paused_until: string | null;
};

// mesmos textos do motor (engine.ts)
const UNCONFIRMED = "envio sem confirmação da Meta; confira a conversa";
const WINDOW_CLOSED = "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.";
// janela de 24 h da Meta (a mesma do isWithinMessagingWindow): prazo do claim
const WINDOW_MS = 24 * 60 * 60_000;
const NO_TOKEN = "A conta do Instagram não está conectada.";
const PAUSED = "envios da conta pausados";
const EXHAUSTED = "O Instagram ficou instável e não conseguimos enviar depois de 5 tentativas.";
// o mesmo texto de manywolf.fail_orphan_manual_messages
const ORPHAN = "Não confirmamos o envio. Confira no Instagram antes de reenviar.";

export async function sendManualMessage(
  job: Job,
  signal: AbortSignal,
  requestId: string,
  deps: ManualSendDeps,
): Promise<HandlerResult> {
  const messageId = (job.payload as { message_id?: unknown } | null)?.message_id;
  const log = (level: "log" | "warn" | "error", entry: Record<string, unknown>) =>
    deps.log(level, { ...entry, requestId, workspace_id: job.workspace_id, job_id: job.id, message_id: messageId ?? null });
  if (typeof messageId !== "string" || messageId === "") {
    log("warn", { msg: "mw-job-worker: send_manual_message sem message_id" });
    return { ok: false, retry: false, error: "payload sem message_id" };
  }
  const call = async (fn: string, args: Record<string, unknown>) => {
    const { data, error } = await deps.rpc(fn, args, signal);
    if (error) throw error;
    return data;
  };
  // claim_jobs já somou esta tentativa
  const lastAttempt = job.attempts >= job.max_attempts;

  // reason: erro do job em retry ou reagendamento; result: devolvido depois de aplicar (job dead)
  const apply = async (outcome: Record<string, unknown>, reason = "", result?: HandlerResult): Promise<HandlerResult> => {
    const applied = (await call("apply_manual_send_outcome", {
      p_message_id: messageId,
      p_outcome: outcome,
      p_job_id: job.id,
      p_claim_token: job.claim_token,
    })) as { applied?: unknown; job_action?: unknown; run_at?: unknown };
    log("log", {
      msg: "mw-job-worker: apply_manual_send_outcome",
      kind: outcome.kind,
      applied: applied.applied === true,
      job_action: applied.job_action ?? null,
    });
    // applied false: outro job aplicou ou a mensagem já saiu de pending ou sending; só conclui
    if (applied.applied !== true) return { ok: true };
    if (applied.job_action === "reschedule") {
      return { ok: false, retry: true, error: reason, rescheduleAt: new Date(String(applied.run_at)) };
    }
    if (applied.job_action === "retry") return { ok: false, retry: true, error: reason };
    return result ?? { ok: true };
  };
  // terminal antes do HTTP: pending → failed no mesmo apply, sem claim
  const failBeforeSend = (errorCode: string, lastError: string) =>
    apply({ kind: "final", before_send: true, error_code: errorCode, last_error: lastError }, lastError);

  // true depois do claim: a mensagem está em sending
  let claimed = false;
  try {
    const ctx = (await call("get_manual_send_context", { p_message_id: messageId })) as ManualContext | null;
    if (!ctx || ctx.manual !== true) {
      log("warn", { msg: "mw-job-worker: send_manual_message sem mensagem manual" });
      return { ok: false, retry: false, error: "mensagem de envio manual não encontrada" };
    }
    // B10e: mensagem de outro workspace (o do job): sem token, sem HTTP e sem gravar; o job fecha dead
    if (ctx.workspace_id !== job.workspace_id) {
      log("warn", { msg: "mw-job-worker: send_manual_message de outro workspace", codigo: "workspace" });
      return { ok: false, retry: false, error: "falha: workspace" };
    }
    // sending: uma execução anterior chamou a Meta sem confirmação; não reenvia
    if (ctx.status === "sending") return await apply({ kind: "final", error_code: "unconfirmed", last_error: UNCONFIRMED });
    // enviada, lida ou falha já gravada
    if (ctx.status !== "pending") return { ok: true };

    if (!isWithinMessagingWindow(ctx.last_inbound_at, deps.now())) return await failBeforeSend("window_closed", WINDOW_CLOSED);
    // conta pausada (368): a mensagem segue pending e o job volta no fim da pausa
    const pausedUntil = ctx.sends_paused_until === null ? NaN : Date.parse(ctx.sends_paused_until);
    if (pausedUntil > deps.now().getTime()) return { ok: false, retry: true, error: PAUSED, rescheduleAt: new Date(pausedUntil) };

    const token = await call("get_ig_token", { p_ig_account_id: ctx.ig_account_id, p_workspace_id: job.workspace_id });
    if (typeof token !== "string" || token === "") return await failBeforeSend("auth", NO_TOKEN);
    // B10c2: prazo da janela de 24 h e claim numa transação só (claim_outbound_send_until, sem cota); prazo vencido não
    // muda nada no banco e fecha antes do HTTP; o envio sai logo depois do claim, sem outra chamada ao banco no meio
    const claim = (await call("claim_outbound_send_until", {
      p_message_id: messageId,
      p_not_after: new Date(Date.parse(ctx.last_inbound_at ?? "") + WINDOW_MS).toISOString(),
      p_slot_ig_account_id: null,
      p_job_id: job.id,
      p_claim_token: job.claim_token,
    })) as { claimed?: unknown; reason?: unknown } | null;
    if (claim?.reason === "deadline") return await failBeforeSend("window_closed", WINDOW_CLOSED);
    // não reservada: a mensagem saiu de pending; este job só conclui
    if (claim?.claimed !== true) return { ok: true };
    claimed = true;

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
    const result = await deps.send.sendMessage(
      { token, recipientId: ctx.igsid ?? "", text: ctx.body ?? "", signal },
      { fetch: trackedFetch },
    );
    if (result.ok) return await apply({ kind: "sent", mid: result.mid ?? null });

    const e = result.error;
    log("warn", {
      msg: "mw-job-worker: envio manual recusado",
      categoria: e.category,
      code: e.code ?? null,
      subcode: e.subcode ?? null,
      retry: e.retry,
      rede: networkFailure,
      erro: e.rawMessage,
    });
    // em sending: falha agora sem reenviar, como a próxima tentativa faria
    if (networkFailure) return await apply({ kind: "final", error_code: "unconfirmed", last_error: UNCONFIRMED }, e.rawMessage);
    // 368: pausa a conta e volta no fim da pausa sem gastar tentativa, mesmo na última
    if (e.pauseAccountMs !== undefined) {
      return await apply({ kind: "retry", pause_until: new Date(deps.now().getTime() + e.pauseAccountMs).toISOString() }, e.rawMessage);
    }
    if (e.retry && !lastAttempt) return await apply({ kind: "retry" }, e.rawMessage);
    // tentativas esgotadas: texto sem prometer nova tentativa
    const finalMessage = e.retry ? EXHAUSTED : e.userMessage;
    return await apply(
      {
        kind: "final",
        error_code: String(e.code ?? e.category),
        last_error: finalMessage,
        reconnect: e.reconnect === true,
        unreachable: e.category === "blocked",
        notify_kind: e.reconnect ? "ig_account_needs_reconnect" : e.category === "permission" ? "ig_permission_error" : null,
      },
      e.rawMessage,
      // última tentativa com erro que teria retry: o job termina dead com o mesmo motivo
      e.retry ? { ok: false, retry: false, error: finalMessage } : undefined,
    );
  } catch (err) {
    // erro do banco: o job tenta de novo; sending ao reprocessar falha sem reenviar
    log("error", { msg: "mw-job-worker: send_manual_message falhou", erro: errorMessage(err) });
    // última tentativa: não haverá outra para fechar a mensagem; failed agora, sem reenviar. O job morre com o erro;
    // se este apply também falhar ou não aplicar, a varredura fecha a mensagem
    if (lastAttempt) {
      try {
        await apply({ kind: "final", before_send: !claimed, error_code: "unconfirmed", last_error: ORPHAN });
      } catch (finalErr) {
        log("error", { msg: "mw-job-worker: send_manual_message sem fechar a mensagem", erro: errorMessage(finalErr) });
      }
    }
    return { ok: false, retry: true, error: errorMessage(err) };
  }
}
