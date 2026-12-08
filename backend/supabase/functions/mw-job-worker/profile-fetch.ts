// Perfil de contato sem username (B3.1e): job de manywolf.enqueue_ig_profile_fetch, até 10 contatos por conta a cada
// 10 min. GET /<IGSID>?fields=username,name, um contato por vez, com o signal do job e sem retry HTTP; cada resultado
// vai para save_ig_contact_profile, que nunca sobrescreve e marca a tentativa (transitório: 1 h; negação: 7 dias).
// 4, 17 e 613 param o lote sem marcar ninguém: o resto volta na próxima janela, e o job conclui (nada a fazer no painel).
// A conta sair de connected no meio do lote (P0002 do save) para do mesmo jeito. 368 grava paused (o banco pausa a conta
// e avisa) e para o lote, com qualquer subcódigo; com 1545041 grava paused_unavailable, marca e pausa na mesma
// transação (B8b, B10c). 551 ou 1545041 sem 368 gravam unavailable e permissão grava permission, e o lote segue
// (B3.1f). Contato sem conversa nesta conta (P0002 "Contato não encontrado." do save) é pulado e o lote segue (B10c).
// 190: fail_ig_token_refresh com a emissão lida, como no media-sync. Depois do 1º GET nada tem retry pelo job: repetir
// o lote refaria os GETs de quem já foi gravado; quem ficou sem marca volta na próxima janela.
// Log só com contagens; nunca username, nome, igsid ou token. Token só no header Authorization.
import { classifyMetaError } from "../_shared/ig-send.ts";
import type { EngineDeps } from "./engine.ts";
import type { HandlerResult, Job } from "./handlers.ts";
import { errorMessage } from "./worker.ts";

const GRAPH_URL = "https://graph.instagram.com";
// mesmo padrão do ig-send
const DEFAULT_GRAPH_VERSION = "v26.0";
const FIELDS = "username,name";
const MAX_CONTACTS = 10;
// P0002 do save_ig_contact_profile para conta inexistente ou fora de connected (20261001150000_mw_b3_1f)
const NOT_CONNECTED = "Conta do Instagram não conectada.";
// P0002 do save_ig_contact_profile para contato sem conversa do Instagram nesta conta (20261001150000:135)
const CONTACT_NOT_FOUND = "Contato não encontrado.";

export type ProfileFetchDeps = Pick<EngineDeps, "rpc" | "fetch" | "log">;
type Target = { contact_id: string; igsid: string };
type Fetched =
  | { kind: "ok"; username: string | null; name: string | null }
  | { kind: "paused"; reason: string; unavailable: boolean }
  | {
    kind: "denied" | "transient" | "unavailable" | "permission" | "rate_limit" | "invalid_token" | "aborted";
    reason: string;
  };

export async function fetchIgProfiles(
  job: Job,
  signal: AbortSignal,
  requestId: string,
  deps: ProfileFetchDeps,
): Promise<HandlerResult> {
  const log = (level: "log" | "warn" | "error", entry: Record<string, unknown>) =>
    deps.log(level, { ...entry, requestId, workspace_id: job.workspace_id, job_id: job.id });
  const payload = job.payload as { ig_account_id?: unknown; contacts?: unknown } | null;
  const igAccountId = payload?.ig_account_id;
  const contacts = payload?.contacts;
  if (
    typeof igAccountId !== "string" || igAccountId === "" || !Array.isArray(contacts) || contacts.length === 0 ||
    !contacts.every(isTarget)
  ) {
    log("warn", { msg: "mw-job-worker: ig_profile_fetch payload inválido" });
    return { ok: false, retry: false, error: "payload sem ig_account_id ou contatos" };
  }
  const call = async (fn: string, args: Record<string, unknown>) => {
    const { data, error } = await deps.rpc(fn, args, signal);
    if (error) throw error;
    return data;
  };

  let target: { token?: unknown; token_issued_at?: unknown } | null;
  try {
    target = (await call("get_ig_token_for_sync", {
      p_ig_account_id: igAccountId,
      p_workspace_id: job.workspace_id,
    })) as typeof target;
  } catch (err) {
    // nenhum GET feito ainda: o job pode tentar de novo
    log("error", { msg: "mw-job-worker: ig_profile_fetch erro de banco", ig_account_id: igAccountId, erro: errorMessage(err) });
    return { ok: false, retry: true, error: errorMessage(err) };
  }
  // null: a conta saiu de connected; os contatos voltam quando ela voltar
  if (typeof target?.token !== "string" || target.token === "" || typeof target.token_issued_at !== "string") {
    log("log", { msg: "mw-job-worker: ig_profile_fetch sem conta connected", ig_account_id: igAccountId });
    return { ok: true };
  }
  const token = target.token;
  const version = Deno.env.get("MW_META_GRAPH_VERSION") || DEFAULT_GRAPH_VERSION;

  const counts = {
    consultados: 0,
    ganharam_username: 0,
    sem_username: 0,
    negados: 0,
    indisponiveis: 0,
    sem_permissao: 0,
    transitorios: 0,
    sem_conversa: 0,
  };
  let result: HandlerResult = { ok: true };
  let parou: string | null = null;
  for (const contact of (contacts as Target[]).slice(0, MAX_CONTACTS)) {
    if (signal.aborted) {
      parou = "abortado";
      result = { ok: false, retry: false, error: "abortado" };
      break;
    }
    counts.consultados++;
    const got = await fetchProfile(token, version, contact.igsid, signal, deps.fetch);
    if (got.kind === "aborted") {
      parou = got.reason;
      result = { ok: false, retry: false, error: got.reason };
      break;
    }
    if (got.kind === "rate_limit") {
      parou = `limite da Meta (${got.reason})`;
      break;
    }
    try {
      if (got.kind === "invalid_token") {
        const status = await call("fail_ig_token_refresh", {
          p_ig_account_id: igAccountId,
          p_workspace_id: job.workspace_id,
          p_invalid_token: true,
          p_expected_issued_at: target.token_issued_at,
        });
        parou = `token inválido (${got.reason})`;
        log("warn", { msg: "mw-job-worker: ig_profile_fetch token inválido", ig_account_id: igAccountId, status });
        result = { ok: false, retry: false, error: `a Meta recusou o token (${got.reason})` };
        break;
      }
      // 368 + 1545041: marca e pausa na mesma transação (paused_unavailable, B10c)
      const outcome = got.kind === "paused" && got.unavailable ? "paused_unavailable" : got.kind;
      if (outcome === "paused_unavailable") counts.indisponiveis++;
      const filled = await call("save_ig_contact_profile", {
        p_ig_account_id: igAccountId,
        p_workspace_id: job.workspace_id,
        p_contact_id: contact.contact_id,
        p_outcome: outcome,
        p_username: got.kind === "ok" ? got.username : null,
        p_name: got.kind === "ok" ? got.name : null,
      });
      if (got.kind === "paused") {
        parou = `conta pausada pela Meta (${got.reason})`;
        break;
      }
      if (got.kind === "denied") counts.negados++;
      else if (got.kind === "unavailable") counts.indisponiveis++;
      else if (got.kind === "permission") counts.sem_permissao++;
      else if (got.kind === "transient") counts.transitorios++;
      else if (filled === true) counts.ganharam_username++;
      else counts.sem_username++;
    } catch (err) {
      if (isNotConnected(err)) {
        parou = "conta fora de connected";
        break;
      }
      // contato sem conversa nesta conta (P0002 do save): pula sem marcar e o lote segue (B10c)
      if (isContactNotFound(err)) {
        counts.sem_conversa++;
        continue;
      }
      parou = "erro de banco";
      log("error", { msg: "mw-job-worker: ig_profile_fetch erro de banco", ig_account_id: igAccountId, erro: errorMessage(err) });
      result = { ok: false, retry: false, error: errorMessage(err) };
      break;
    }
  }
  log(parou === null ? "log" : "warn", {
    msg: "mw-job-worker: ig_profile_fetch",
    ig_account_id: igAccountId,
    contatos: contacts.length,
    ...counts,
    parou,
  });
  return result;
}

// Um GET, com o timeout do handler pelo signal; o motivo leva só status e código, nunca a mensagem da Meta nem a URL.
async function fetchProfile(
  token: string,
  version: string,
  igsid: string,
  signal: AbortSignal,
  doFetch: typeof fetch,
): Promise<Fetched> {
  let res: Response;
  try {
    res = await doFetch(`${GRAPH_URL}/${version}/${encodeURIComponent(igsid)}?${new URLSearchParams({ fields: FIELDS })}`, {
      headers: { Authorization: `Bearer ${token}` },
      signal,
    });
  } catch (err) {
    if (signal.aborted) return { kind: "aborted", reason: "abortado" };
    // só o nome do erro: a mensagem do erro de rede traz a URL
    return { kind: "transient", reason: `falha de rede: ${err instanceof Error ? err.name : "Error"}` };
  }
  let body: unknown = null;
  try {
    body = await res.json();
  } catch {
    body = null;
  }
  if (signal.aborted) return { kind: "aborted", reason: "abortado" };
  if (res.ok) {
    if (typeof body !== "object" || body === null) return { kind: "transient", reason: "resposta da Meta sem perfil" };
    const profile = body as { username?: unknown; name?: unknown };
    return { kind: "ok", username: text(profile.username), name: text(profile.name) };
  }
  const error = classifyMetaError(res.status, body);
  const reason = `HTTP ${res.status}, código ${error.code ?? "nenhum"}`;
  if (error.category === "auth") return { kind: "invalid_token", reason };
  if (error.category === "rate_limit") return { kind: "rate_limit", reason };
  // 368 pausa com qualquer subcódigo (B8b); a marca vem do subcódigo 1545041 em si, porque a categoria do 368 é
  // sempre policy_block (B10c)
  if (error.code === 368) return { kind: "paused", reason, unavailable: error.subcode === 1545041 };
  if (error.category === "blocked") return { kind: "unavailable", reason };
  if (error.category === "permission") return { kind: "permission", reason };
  return { kind: error.retry ? "transient" : "denied", reason };
}

function isTarget(value: unknown): value is Target {
  const t = value as { contact_id?: unknown; igsid?: unknown } | null;
  return typeof t?.contact_id === "string" && t.contact_id !== "" && typeof t.igsid === "string" && t.igsid !== "";
}

function isNotConnected(err: unknown): boolean {
  const e = err as { code?: unknown; message?: unknown } | null;
  return e?.code === "P0002" && e.message === NOT_CONNECTED;
}

function isContactNotFound(err: unknown): boolean {
  const e = err as { code?: unknown; message?: unknown } | null;
  return e?.code === "P0002" && e.message === CONTACT_NOT_FOUND;
}

function text(value: unknown): string | null {
  return typeof value === "string" && value.trim() !== "" ? value : null;
}
