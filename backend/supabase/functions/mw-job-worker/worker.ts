// Loop do mw-job-worker, com rpc e relógio injetados para teste.
// Prazo global por invocação; timeout do handler aborta o signal e não chama finish_job:
// o job fica running e a recuperação de presos do claim_jobs o devolve.
// O timeout de cada job cabe no prazo restante menos a margem do finish_job; sem tempo
// mínimo o handler não roda, o job volta com retry e o loop encerra.
import { errorCode } from "../_shared/http.ts";
import type { Handler, HandlerResult, Job } from "./handlers.ts";

export type RpcResult = { data: unknown; error: unknown };
export type Rpc = (fn: string, args: Record<string, unknown>, signal: AbortSignal) => Promise<RpcResult>;
export type LogFn = (level: "log" | "warn" | "error", entry: Record<string, unknown>) => void;

export type WorkerConfig = {
  budgetMs: number;
  handlerTimeoutMs: number;
  claimMarginMs: number;
  finishMarginMs: number;
  minHandlerMs: number;
  claimLimit: number;
  claimPerWorkspace: number;
  dueLimit: number;
};

export const DEFAULT_CONFIG: WorkerConfig = {
  budgetMs: 45_000,
  handlerTimeoutMs: 20_000,
  claimMarginMs: 5_000,
  finishMarginMs: 3_000,
  minHandlerMs: 1_000,
  claimLimit: 20,
  claimPerWorkspace: 5,
  // esperas vencidas por invocação; o resto entra na seguinte, das mais antigas para as mais novas
  dueLimit: 200,
};

// modo rápido (B3.21b): o cron chama a cada 10 s, então só pega job nos primeiros 8 s (o laço pega enquanto sobra
// handlerTimeoutMs + claimMarginMs); o handler que começou mantém os 20 s, para não ficar running até a recuperação
// de presos. Limites por invocação proporcionais a 8 s de 45 s
const FAST_CLAIM_WINDOW_MS = 8_000;
export const FAST_CONFIG: Partial<WorkerConfig> = {
  budgetMs: FAST_CLAIM_WINDOW_MS + DEFAULT_CONFIG.handlerTimeoutMs + DEFAULT_CONFIG.claimMarginMs,
  claimLimit: 4,
  claimPerWorkspace: 1,
  dueLimit: 40,
};

export type WorkerDeps = {
  rpc: Rpc;
  now: () => number;
  handlers: Record<string, Handler>;
  log: LogFn;
  config?: Partial<WorkerConfig>;
  // modo rápido (B3.21, cron de 10 s): só esperas vencidas e a fila; as outras varreduras ficam no cron de 1 min
  fast?: boolean;
};

export type Summary = {
  requestId: string;
  varridos: number;
  vencidos: number;
  pegos: number;
  concluidos: number;
  falhas: number;
  timeouts: number;
  not_owner: number;
  reagendados: number;
  duracao_ms: number;
};

export async function runWorker(
  requestId: string,
  deps: WorkerDeps,
): Promise<{ summary: Summary; error: unknown }> {
  const cfg = { ...DEFAULT_CONFIG, ...(deps.fast ? FAST_CONFIG : {}), ...deps.config };
  const started = deps.now();
  const deadline = started + cfg.budgetMs;
  const remaining = () => deadline - deps.now();
  const summary: Summary = {
    requestId,
    varridos: 0,
    vencidos: 0,
    pegos: 0,
    concluidos: 0,
    falhas: 0,
    timeouts: 0,
    not_owner: 0,
    reagendados: 0,
    duracao_ms: 0,
  };

  // Toda RPC é abortada quando o prazo global acaba.
  const call = async (fn: string, args: Record<string, unknown>): Promise<unknown> => {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), Math.max(remaining(), 0));
    try {
      const { data, error } = await deps.rpc(fn, args, controller.signal);
      if (error) throw error;
      return data;
    } finally {
      clearTimeout(timer);
    }
  };

  let semTempo = false;
  const processJob = async (job: Job): Promise<void> => {
    const timeoutMs = Math.min(cfg.handlerTimeoutMs, remaining() - cfg.finishMarginMs);
    let result: HandlerResult | "timeout";
    if (timeoutMs < cfg.minHandlerMs) {
      semTempo = true;
      result = { ok: false, retry: true, error: "sem tempo nesta invocação" };
    } else {
      result = await runHandler(job, deps.handlers, timeoutMs, requestId);
    }
    if (result === "timeout") {
      deps.log("warn", {
        msg: "mw-job-worker: timeout",
        requestId,
        workspace_id: job.workspace_id,
        job_id: job.id,
        motivo: "timeout",
      });
      summary.timeouts++;
      return;
    }
    // volta para a fila no horário pedido sem gastar tentativa
    if (!result.ok && result.rescheduleAt) {
      try {
        const rescheduled = await call("reschedule_job", {
          p_id: job.id,
          p_claim_token: job.claim_token,
          p_run_at: result.rescheduleAt.toISOString(),
        });
        if (rescheduled === "not_owner") {
          deps.log("warn", {
            msg: "mw-job-worker: not_owner",
            requestId,
            workspace_id: job.workspace_id,
            job_id: job.id,
            kind: job.kind,
          });
          summary.not_owner++;
        } else {
          summary.reagendados++;
        }
      } catch (err) {
        // sem reschedule o job volta pela recuperação de presos do claim_jobs
        deps.log("error", {
          msg: "mw-job-worker: reschedule_job falhou",
          requestId,
          workspace_id: job.workspace_id,
          job_id: job.id,
          erro: errorMessage(err),
        });
        summary.falhas++;
      }
      return;
    }
    let finished: unknown;
    try {
      finished = await call("finish_job", {
        p_id: job.id,
        p_claim_token: job.claim_token,
        p_ok: result.ok,
        p_error: result.ok ? null : result.error,
        p_retry: result.ok ? true : result.retry,
      });
    } catch (err) {
      // Sem finish o job volta pela recuperação de presos do claim_jobs.
      deps.log("error", {
        msg: "mw-job-worker: finish_job falhou",
        requestId,
        workspace_id: job.workspace_id,
        job_id: job.id,
        erro: errorMessage(err),
      });
      summary.falhas++;
      return;
    }
    if (finished === "not_owner") {
      deps.log("warn", {
        msg: "mw-job-worker: not_owner",
        requestId,
        workspace_id: job.workspace_id,
        job_id: job.id,
        kind: job.kind,
      });
      summary.not_owner++;
    } else if (result.ok) {
      summary.concluidos++;
    } else {
      summary.falhas++;
      deps.log("warn", {
        msg: "mw-job-worker: job falhou",
        requestId,
        workspace_id: job.workspace_id,
        job_id: job.id,
        kind: job.kind,
        resultado: finished,
      });
    }
  };

  try {
    if (!deps.fast) {
      const swept = await call("sweep_orphan_webhook_events", {});
      summary.varridos = typeof swept === "number" ? swept : 0;
    }
    // esperas vencidas (B2.7): timeout e fim de delay viram job run_flow antes do claim
    const due = await call("sweep_due_flow_runs", { p_limit: cfg.dueLimit });
    summary.vencidos = typeof due === "number" ? due : 0;
    if (!deps.fast) {
      // envio manual sem job vivo (B3.3b): pending ou sending há mais de 10 min vira failed
      await call("fail_orphan_manual_messages", {});
      // perfil de contato sem username (B3.1e): no máximo um job ig_profile_fetch por conta a cada 10 min.
      // Secundário: a falha só vai para o log e o claim segue
      try {
        await call("enqueue_ig_profile_fetch", {});
      } catch (err) {
        deps.log("error", { msg: "mw-job-worker: enqueue_ig_profile_fetch falhou", requestId, erro: errorMessage(err) });
      }
    }

    const kinds = Object.keys(deps.handlers);
    // Só pega jobs se ainda der tempo de rodar um handler inteiro e concluir.
    while (remaining() > cfg.handlerTimeoutMs + cfg.claimMarginMs) {
      const jobs = ((await call("claim_jobs", {
        p_kinds: kinds,
        p_limit: cfg.claimLimit,
        p_per_workspace: cfg.claimPerWorkspace,
      })) ?? []) as Job[];
      if (jobs.length === 0) break;
      summary.pegos += jobs.length;
      await Promise.all(jobs.map(processJob));
      if (semTempo) break;
    }
  } catch (err) {
    summary.duracao_ms = deps.now() - started;
    return { summary, error: err };
  }

  summary.duracao_ms = deps.now() - started;
  return { summary, error: null };
}

// Exceção vira falha com retry. Timeout aborta o signal e devolve "timeout".
async function runHandler(
  job: Job,
  handlers: Record<string, Handler>,
  timeoutMs: number,
  requestId: string,
): Promise<HandlerResult | "timeout"> {
  const handler = handlers[job.kind];
  if (!handler) return { ok: false, retry: false, error: `sem handler para ${job.kind}` };

  const controller = new AbortController();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<"timeout">((resolve) => {
    timer = setTimeout(() => {
      // resolve antes de abortar: a rejeição do handler por causa do abort não vence a corrida
      resolve("timeout");
      controller.abort(new DOMException("timeout do handler", "TimeoutError"));
    }, timeoutMs);
  });

  try {
    return await Promise.race([handler(job, controller.signal, requestId), timeout]);
  } catch (err) {
    if (controller.signal.aborted) return "timeout";
    return { ok: false, retry: true, error: errorMessage(err) };
  } finally {
    clearTimeout(timer);
  }
}

// L.43: o erro que vai para o log e para jobs.last_error é só o código, por lista permitida (_shared/http.ts
// errorCode: status HTTP, SQLSTATE conhecido, código do PostgREST, classe do runtime); nunca a mensagem do banco ou da
// dependência, que pode trazer dado de cliente (Key (email)=(...)), nome, telefone, URL ou token
export function errorMessage(err: unknown): string {
  return `falha: ${errorCode(err)}`;
}
