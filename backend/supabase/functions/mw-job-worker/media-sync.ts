// Espelho dos posts da conta (B1.10): job de manywolf.enqueue_ig_media_sync, a cada 30 min por conta connected.
// Lê /me/media 50 por página, pela paginação da Meta, até 200 posts, e grava tudo numa chamada (upsert_ig_media).
// 190: mesma regra da renovação, pelo fail_ig_token_refresh com a emissão lida (needs_reconnect com aviso; reconexão
// no meio não é marcada). Outro erro: o job falha com o retry normal.
// Depois dos posts, fora do 190, a foto da conta (B3.17, account-profile.ts), que não muda o resultado do job.
// Token só no header Authorization; nunca em log, nem a mensagem do erro de rede.
import { classifyMetaError } from "../_shared/ig-send.ts";
import { refreshAccountPicture } from "./account-profile.ts";
import type { EngineDeps } from "./engine.ts";
import type { HandlerResult, Job } from "./handlers.ts";
import { errorMessage } from "./worker.ts";

const GRAPH_URL = "https://graph.instagram.com";
// mesmo padrão do ig-send
const DEFAULT_GRAPH_VERSION = "v26.0";
const FIELDS = "id,caption,media_type,media_url,thumbnail_url,permalink,timestamp";
const PAGE_SIZE = 50;
const MAX_POSTS = 200;

export type MediaSyncDeps = Pick<EngineDeps, "rpc" | "fetch" | "log">;

// B10c2: nas leituras de posts, 368 com estes subcódigos segue como antes da B10c, classificado pelo subcódigo e sem
// retry; a precedência do 368 (pausa e retry) vale só para os envios
const READ_SUBCODES_FIRST = new Set([2018028, 2018001, 1545041]);
function readRetry(error: { code?: number; subcode?: number; retry: boolean }): boolean {
  return error.code === 368 && error.subcode !== undefined && READ_SUBCODES_FIRST.has(error.subcode) ? false : error.retry;
}
// complete: chegou ao stopAt ou a lista acabou; transient: rede, 429 ou 5xx
type Fetched =
  | { items: unknown[]; pages: number; complete: boolean }
  | { failed: string; invalid: boolean; transient: boolean };

export async function syncIgMedia(
  job: Job,
  signal: AbortSignal,
  requestId: string,
  deps: MediaSyncDeps,
): Promise<HandlerResult> {
  const log = (level: "log" | "warn" | "error", entry: Record<string, unknown>) =>
    deps.log(level, { ...entry, requestId, workspace_id: job.workspace_id, job_id: job.id });
  const igAccountId = (job.payload as { ig_account_id?: unknown } | null)?.ig_account_id;
  if (typeof igAccountId !== "string" || igAccountId === "") {
    log("warn", { msg: "mw-job-worker: ig_media_sync sem ig_account_id" });
    return { ok: false, retry: false, error: "payload sem ig_account_id" };
  }
  const call = async (fn: string, args: Record<string, unknown>) => {
    const { data, error } = await deps.rpc(fn, args, signal);
    if (error) throw error;
    return data;
  };

  try {
    const target = (await call("get_ig_token_for_sync", {
      p_ig_account_id: igAccountId,
      p_workspace_id: job.workspace_id,
    })) as
      | { token?: unknown; token_issued_at?: unknown }
      | null;
    // null: a conta saiu de connected; nada a ler
    if (typeof target?.token !== "string" || target.token === "" || typeof target.token_issued_at !== "string") {
      log("log", { msg: "mw-job-worker: ig_media_sync sem conta connected", ig_account_id: igAccountId });
      return { ok: true };
    }
    const version = Deno.env.get("MW_META_GRAPH_VERSION") || DEFAULT_GRAPH_VERSION;
    const fetched = await fetchMedia(target.token, version, signal, deps.fetch);

    if ("items" in fetched) {
      const saved = await call("upsert_ig_media", {
        p_ig_account_id: igAccountId,
        p_workspace_id: job.workspace_id,
        p_items: fetched.items,
      });
      log("log", {
        msg: "mw-job-worker: ig_media_sync",
        ig_account_id: igAccountId,
        paginas: fetched.pages,
        posts: fetched.items.length,
        gravados: saved,
      });
      await refreshAccountPicture(igAccountId, job.workspace_id, target.token, target.token_issued_at, version, signal, deps,
        log);
      return { ok: true };
    }
    if (fetched.invalid) {
      const status = await call("fail_ig_token_refresh", {
        p_ig_account_id: igAccountId,
        p_workspace_id: job.workspace_id,
        p_invalid_token: true,
        p_expected_issued_at: target.token_issued_at,
      });
      log("warn", { msg: "mw-job-worker: ig_media_sync token inválido", ig_account_id: igAccountId, motivo: fetched.failed, status });
      return { ok: false, retry: false, error: fetched.failed };
    }
    log("warn", { msg: "mw-job-worker: ig_media_sync falhou", ig_account_id: igAccountId, motivo: fetched.failed });
    await refreshAccountPicture(igAccountId, job.workspace_id, target.token, target.token_issued_at, version, signal, deps, log);
    return { ok: false, retry: true, error: fetched.failed };
  } catch (err) {
    // erro do banco: o job tenta de novo
    log("error", { msg: "mw-job-worker: ig_media_sync erro de banco", ig_account_id: igAccountId, erro: errorMessage(err) });
    return { ok: false, retry: true, error: errorMessage(err) };
  }
}

// Posts da conta até o armado do gatilho "no próximo post" (B3.14c): mais novos primeiro, para na página cujo último
// post (o mais antigo; post fixado vem no topo) é do armedAt ou de antes, ou quando a lista acaba; teto de 200 posts
// (4 páginas). Grava o que leu pelo upsert_ig_media. complete false: bateu o teto sem chegar ao armedAt. Sem retry
// aqui: transient = rede, 429 ou 5xx, que o job repete; o resto não vincula. Token só no header, nunca em log.
// ids: os posts lidos (B3.14d), para saber se o post do comentário veio na lista.
export type MediaList =
  | { ok: true; complete: boolean; ids: string[] }
  | { ok: false; transient: boolean; reason: string };

export async function listMediaSince(
  igAccountId: string,
  workspaceId: string | null,
  armedAt: number,
  signal: AbortSignal,
  deps: MediaSyncDeps,
): Promise<MediaList> {
  const target = await deps.rpc(
    "get_ig_token_for_sync",
    { p_ig_account_id: igAccountId, p_workspace_id: workspaceId },
    signal,
  );
  if (target.error) throw target.error;
  const token = (target.data as { token?: unknown } | null)?.token;
  if (typeof token !== "string" || token === "") return { ok: false, transient: false, reason: "conta sem token" };

  const version = Deno.env.get("MW_META_GRAPH_VERSION") || DEFAULT_GRAPH_VERSION;
  const fetched = await fetchMedia(token, version, signal, deps.fetch, armedAt);
  if ("failed" in fetched) return { ok: false, transient: fetched.transient, reason: fetched.failed };
  if (fetched.items.length > 0) {
    const saved = await deps.rpc(
      "upsert_ig_media",
      { p_ig_account_id: igAccountId, p_workspace_id: workspaceId, p_items: fetched.items },
      signal,
    );
    if (saved.error) throw saved.error;
  }
  const ids = fetched.items.map((item) => (item as { id?: unknown } | null)?.id).filter((id) => typeof id === "string");
  return { ok: true, complete: fetched.complete, ids: ids as string[] };
}

// Um post só (B3.14d): depois da lista completa, o post do comentário que não veio nela nem está em ig_media (a Meta
// pode demorar a listar um post novo). GET /{media-id}?fields=timestamp com o token no header, uma chamada, sem retry
// aqui; grava pelo upsert_ig_media. transient = rede, 429 ou 5xx, que o job repete; o resto (post apagado, sem
// permissão) não vincula. Token só no header, nunca em log.
export type PostTime = { ok: true; postedAt: number } | { ok: false; transient: boolean; reason: string };

export async function fetchPostTime(
  igAccountId: string,
  workspaceId: string | null,
  mediaId: string,
  signal: AbortSignal,
  deps: MediaSyncDeps,
): Promise<PostTime> {
  const target = await deps.rpc(
    "get_ig_token_for_sync",
    { p_ig_account_id: igAccountId, p_workspace_id: workspaceId },
    signal,
  );
  if (target.error) throw target.error;
  const token = (target.data as { token?: unknown } | null)?.token;
  if (typeof token !== "string" || token === "") return { ok: false, transient: false, reason: "conta sem token" };

  const version = Deno.env.get("MW_META_GRAPH_VERSION") || DEFAULT_GRAPH_VERSION;
  let res: Response;
  try {
    res = await deps.fetch(`${GRAPH_URL}/${version}/${encodeURIComponent(mediaId)}?fields=timestamp`, {
      headers: { Authorization: `Bearer ${token}` },
      signal,
    });
  } catch (err) {
    // só o nome do erro: a mensagem do erro de rede traz a URL
    return { ok: false, transient: true, reason: `falha de rede: ${err instanceof Error ? err.name : "Error"}` };
  }
  let body: unknown = null;
  try {
    body = await res.json();
  } catch {
    body = null;
  }
  if (!res.ok) {
    const error = classifyMetaError(res.status, body);
    return {
      ok: false,
      transient: readRetry(error),
      reason: `a Meta recusou a leitura do post (HTTP ${res.status}, código ${error.code ?? "nenhum"})`,
    };
  }
  const post = body as { id?: unknown; timestamp?: unknown } | null;
  const postedAt = typeof post?.timestamp === "string" ? Date.parse(post.timestamp) : NaN;
  if (post?.id !== mediaId || Number.isNaN(postedAt)) {
    return { ok: false, transient: false, reason: "resposta da Meta sem o post ou sem timestamp" };
  }
  const saved = await deps.rpc(
    "upsert_ig_media",
    { p_ig_account_id: igAccountId, p_workspace_id: workspaceId, p_items: [post] },
    signal,
  );
  if (saved.error) throw saved.error;
  // 0: o media_id já é de outra conta e não é tomado
  if (saved.data !== 1) return { ok: false, transient: false, reason: "post não gravado em ig_media" };
  return { ok: true, postedAt };
}

// Uma chamada por página, com o timeout do handler pelo signal; o cursor after vem da resposta anterior. Com stopAt,
// para na página cujo último post tem timestamp <= stopAt.
async function fetchMedia(
  token: string,
  version: string,
  signal: AbortSignal,
  doFetch: typeof fetch,
  stopAt?: number,
): Promise<Fetched> {
  const items: unknown[] = [];
  let pages = 0;
  let after: string | null = null;
  let complete = false;
  while (items.length < MAX_POSTS) {
    const params = new URLSearchParams({ fields: FIELDS, limit: String(Math.min(PAGE_SIZE, MAX_POSTS - items.length)) });
    if (after !== null) params.set("after", after);
    let res: Response;
    try {
      res = await doFetch(`${GRAPH_URL}/${version}/me/media?${params}`, {
        headers: { Authorization: `Bearer ${token}` },
        signal,
      });
    } catch (err) {
      // só o nome do erro: a mensagem do erro de rede traz a URL
      return { failed: `falha de rede: ${err instanceof Error ? err.name : "Error"}`, invalid: false, transient: true };
    }
    let body: unknown = null;
    try {
      body = await res.json();
    } catch {
      body = null;
    }
    if (!res.ok) {
      // só status e código: a mensagem da Meta não vai para log nem para o job
      const error = classifyMetaError(res.status, body);
      return {
        failed: `a Meta recusou a leitura dos posts (HTTP ${res.status}, código ${error.code ?? "nenhum"})`,
        invalid: error.code === 190,
        transient: readRetry(error),
      };
    }
    const page = body as { data?: unknown; paging?: { next?: unknown; cursors?: { after?: unknown } } } | null;
    if (!Array.isArray(page?.data)) {
      return { failed: "resposta da Meta sem lista de posts", invalid: false, transient: false };
    }
    pages++;
    items.push(...page.data);
    if (stopAt !== undefined && page.data.length > 0) {
      const last = Date.parse(String((page.data[page.data.length - 1] as { timestamp?: unknown } | null)?.timestamp));
      if (last <= stopAt) {
        complete = true;
        break;
      }
    }
    // sem next ou página vazia: acabou
    const next = page.paging?.cursors?.after;
    if (typeof page.paging?.next !== "string" || typeof next !== "string" || next === "" || page.data.length === 0) {
      complete = true;
      break;
    }
    after = next;
  }
  return { items: items.slice(0, MAX_POSTS), pages, complete };
}
