// Renovação diária do token do Instagram (B1.5): job de manywolf.enqueue_ig_token_refresh, uma chamada ao refresh.
// Sucesso grava token, validade e emissão (save_refreshed_ig_token). Falha vai para fail_ig_token_refresh: 190 vira
// needs_reconnect na hora; outro erro soma uma falha e o job termina (amanhã a fila tenta de novo).
// Amarrado ao token lido (B1.5b): get_ig_token_for_refresh só devolve token de conta que ainda pode renovar, e o save
// e o fail levam o token_issued_at lido; reconexão no meio deixa o resultado obsoleto e o banco não muda nada.
// O token vai na query string (a Meta exige): nunca logar a URL, o token nem a mensagem do erro de rede.
import { classifyMetaError } from "../_shared/ig-send.ts";
import type { EngineDeps } from "./engine.ts";
import type { HandlerResult, Job } from "./handlers.ts";
import { errorMessage } from "./worker.ts";

const REFRESH_URL = "https://graph.instagram.com/refresh_access_token";

export type TokenRefreshDeps = Pick<EngineDeps, "rpc" | "fetch" | "now" | "log">;
type Refresh = { token: string; expiresIn: number } | { failed: string; invalid: boolean };

export async function refreshIgToken(
  job: Job,
  signal: AbortSignal,
  requestId: string,
  deps: TokenRefreshDeps,
): Promise<HandlerResult> {
  const log = (level: "log" | "warn" | "error", entry: Record<string, unknown>) =>
    deps.log(level, { ...entry, requestId, workspace_id: job.workspace_id, job_id: job.id });
  const igAccountId = (job.payload as { ig_account_id?: unknown } | null)?.ig_account_id;
  if (typeof igAccountId !== "string" || igAccountId === "") {
    log("warn", { msg: "mw-job-worker: ig_token_refresh sem ig_account_id" });
    return { ok: false, retry: false, error: "payload sem ig_account_id" };
  }
  const call = async (fn: string, args: Record<string, unknown>) => {
    const { data, error } = await deps.rpc(fn, args, signal);
    if (error) throw error;
    return data;
  };

  try {
    const target = (await call("get_ig_token_for_refresh", {
      p_ig_account_id: igAccountId,
      p_workspace_id: job.workspace_id,
    })) as
      | { token?: unknown; token_issued_at?: unknown }
      | null;
    // null: a conta saiu de connected, o token tem menos de 24 h ou venceu; nada a renovar
    if (typeof target?.token !== "string" || target.token === "" || typeof target.token_issued_at !== "string") {
      log("log", { msg: "mw-job-worker: ig_token_refresh sem token elegível", ig_account_id: igAccountId });
      return { ok: true };
    }
    const issuedAt = target.token_issued_at;
    const refresh = await requestRefresh(target.token, signal, deps.fetch);

    if ("token" in refresh) {
      const expiresAt = new Date(deps.now().getTime() + refresh.expiresIn * 1000).toISOString();
      const saved = await call("save_refreshed_ig_token", {
        p_ig_account_id: igAccountId,
        p_workspace_id: job.workspace_id,
        p_token: refresh.token,
        p_expires_at: expiresAt,
        p_expected_issued_at: issuedAt,
      });
      // false: reconexão ou saída de connected no meio; resultado obsoleto e nada mudou
      log("log", { msg: "mw-job-worker: ig_token_refresh", ig_account_id: igAccountId, salvo: saved === true, expira_em: expiresAt });
      return { ok: true };
    }

    const status = await call("fail_ig_token_refresh", {
      p_ig_account_id: igAccountId,
      p_workspace_id: job.workspace_id,
      p_invalid_token: refresh.invalid,
      p_expected_issued_at: issuedAt,
    });
    log("warn", { msg: "mw-job-worker: ig_token_refresh falhou", ig_account_id: igAccountId, motivo: refresh.failed, status });
    return { ok: false, retry: false, error: refresh.failed };
  } catch (err) {
    // erro do banco: o job tenta de novo
    log("error", { msg: "mw-job-worker: ig_token_refresh erro de banco", ig_account_id: igAccountId, erro: errorMessage(err) });
    return { ok: false, retry: true, error: errorMessage(err) };
  }
}

// Uma chamada só, com o timeout do handler pelo signal.
async function requestRefresh(token: string, signal: AbortSignal, doFetch: typeof fetch): Promise<Refresh> {
  let res: Response;
  try {
    res = await doFetch(`${REFRESH_URL}?grant_type=ig_refresh_token&access_token=${encodeURIComponent(token)}`, { signal });
  } catch (err) {
    // a mensagem do erro de rede traz a URL, e a URL traz o token: só o nome do erro
    return { failed: `falha de rede: ${err instanceof Error ? err.name : "Error"}`, invalid: false };
  }
  let body: unknown = null;
  try {
    body = await res.json();
  } catch {
    body = null;
  }
  if (res.ok) {
    const b = body as { access_token?: unknown; expires_in?: unknown } | null;
    if (typeof b?.access_token === "string" && b.access_token !== "" && typeof b.expires_in === "number" && b.expires_in > 0) {
      return { token: b.access_token, expiresIn: b.expires_in };
    }
    return { failed: "resposta da Meta sem token ou validade", invalid: false };
  }
  // só status e código: a mensagem da Meta não vai para log nem para o job
  const error = classifyMetaError(res.status, body);
  return {
    failed: `a Meta recusou a renovação (HTTP ${res.status}, código ${error.code ?? "nenhum"})`,
    invalid: error.code === 190,
  };
}
