// Job ig_unsubscribe (B42c, W100; 20270181120000), da disconnect_ig_account: cancela a assinatura da conta desconectada
// no Meta e apaga o token. A chamada ao Meta fica em _shared/ig-unsubscribe.ts (W108), a mesma da mw-workspace-purge.
// - ig_unsubscribe_target dá o token da conta ainda disconnected (null: reconectada, sem token ou de outro workspace:
//   nada a fazer). Cancelada ou token vencido apagam o token com esse motivo; definitiva apaga com 'meta_recusou';
//   passageira repete pela fila e, na última tentativa, apaga com 'tentativas'. O token nunca fica: quem falha de vez
//   ainda passa pela rede de segurança da ig_data_retention. Erro do banco (também a RPC ausente antes do apply) repete
//   pela fila.
// Log só com ids, resultado e códigos: nunca o token, a URL com o token ou a mensagem do Meta.
import { metaUnsubscribe } from "../_shared/ig-unsubscribe.ts";
import type { EngineDeps } from "./engine.ts";
import type { HandlerResult, Job } from "./handlers.ts";
import { errorMessage } from "./worker.ts";

export type UnsubscribeDeps = Pick<EngineDeps, "rpc" | "fetch" | "log">;

export async function unsubscribeIg(
  job: Job,
  signal: AbortSignal,
  requestId: string,
  deps: UnsubscribeDeps,
): Promise<HandlerResult> {
  const igAccountId = (job.payload as { ig_account_id?: unknown } | null)?.ig_account_id;
  const log = (level: "log" | "warn" | "error", entry: Record<string, unknown>) =>
    deps.log(level, { ...entry, requestId, workspace_id: job.workspace_id, job_id: job.id, ig_account_id: igAccountId });
  if (typeof igAccountId !== "string" || igAccountId === "" || !job.workspace_id) {
    log("warn", { msg: "mw-job-worker: ig_unsubscribe sem conta ou workspace" });
    return { ok: false, retry: false, error: "payload sem ig_account_id ou job sem workspace" };
  }
  const call = async (fn: string, args: Record<string, unknown>) => {
    const { data, error } = await deps.rpc(fn, args, signal);
    if (error) throw error;
    return data;
  };
  try {
    const target = (await call("ig_unsubscribe_target", {
      p_ig_account_id: igAccountId,
      p_workspace_id: job.workspace_id,
    })) as { token?: unknown; secret_id?: unknown } | null;
    if (typeof target?.token !== "string" || target.token === "" || typeof target.secret_id !== "string") {
      log("log", { msg: "mw-job-worker: ig_unsubscribe sem token a cancelar" });
      return { ok: true };
    }
    const meta = await metaUnsubscribe(target.token, signal, deps.fetch);
    const lastAttempt = job.attempts >= job.max_attempts;
    if (meta.result === "passageira" && !lastAttempt) {
      log("warn", { msg: "mw-job-worker: ig_unsubscribe falhou, tenta de novo", codigo: meta.code });
      return { ok: false, retry: true, error: meta.code };
    }
    const motivo = meta.result === "passageira" ? "tentativas"
      : meta.result === "definitiva" ? "meta_recusou" : meta.result;
    const apagado = await call("ig_unsubscribe_finish", {
      p_ig_account_id: igAccountId,
      p_workspace_id: job.workspace_id,
      p_secret_id: target.secret_id,
      p_result: motivo,
    });
    log(motivo === "cancelada" || motivo === "token_vencido" ? "log" : "warn", {
      msg: "mw-job-worker: ig_unsubscribe",
      motivo,
      token_apagado: apagado === true,
      codigo: "code" in meta ? meta.code : undefined,
    });
    return { ok: true };
  } catch (err) {
    log("error", { msg: "mw-job-worker: ig_unsubscribe erro de banco", erro: errorMessage(err) });
    return { ok: false, retry: true, error: errorMessage(err) };
  }
}
