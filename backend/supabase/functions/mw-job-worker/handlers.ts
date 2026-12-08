// Mapa kind → handler do mw-job-worker. O worker só pega kinds que estão aqui.
// process_event (B1.9): a gravação toda fica em manywolf.ingest_ig_event, numa transação.
// Depois do evento gravado, dispara o primeiro gatilho que casa (B2.5b); run_flow roda o engine.
// Gatilho "no próximo post" sem vínculo só conta se o 1º post publicado depois de armado for o do comentário (B3.14c).
// Mensagem ou postback de contato com run esperando vira retomada, no lugar do gatilho (B2.7).
// ig_token_refresh (B1.5): renovação diária do token do Instagram, em token-refresh.ts.
// ig_media_sync (B1.10): espelho dos posts da conta em ig_media, em media-sync.ts.
// send_manual_message (B3.3): texto do atendente numa conversa, sem run, em manual-send.ts.
// ig_profile_fetch (B3.1e): username e nome de contato sem username, em profile-fetch.ts.
// wa_process_event (B4.1): evento da Evolution em manywolf.ingest_wa_event; número já conectado em outra conta faz o
// logout da instância na Evolution.
// ig_unsubscribe (B42c): cancela a assinatura da conta desconectada no Meta e apaga o token, em ig-unsubscribe.ts.
import { type IncomingEvent, matchTriggers, type TriggerCandidate } from "../_shared/flow-matcher.ts";
import { type EvolutionResponse, isOk, isTransient } from "../mw-wa-connect/evolution.ts";
import { type EngineDeps, type ResumeInput, runFlow } from "./engine.ts";
import { sendManualMessage } from "./manual-send.ts";
import { fetchPostTime, listMediaSince, type MediaList, type PostTime, syncIgMedia } from "./media-sync.ts";
import { unsubscribeIg } from "./ig-unsubscribe.ts";
import { fetchIgProfiles } from "./profile-fetch.ts";
import { refreshIgToken } from "./token-refresh.ts";
import { errorMessage } from "./worker.ts";

export type Job = {
  id: number;
  workspace_id: string | null;
  kind: string;
  payload: unknown;
  attempts: number;
  max_attempts: number;
  claim_token: string;
};

// rescheduleAt: o worker devolve o job para a fila nesse horário sem gastar tentativa (reschedule_job)
export type HandlerResult = { ok: true } | { ok: false; retry: boolean; error: string; rescheduleAt?: Date };
// O signal é abortado no timeout: todo handler repassa para fetch e RPCs.
// requestId da invocação do worker: vai em todo log do handler e do engine.
export type Handler = (job: Job, signal: AbortSignal, requestId: string) => Promise<HandlerResult>;

// leituras que não têm RPC: service_role, sempre filtradas por workspace
export type HandlerDeps = EngineDeps & {
  listTriggers: (workspaceId: string, igAccountId: string, kind: string, signal: AbortSignal) => Promise<
    { data: unknown[] | null; error: unknown }
  >;
  // posted_at do post em ig_media (null: post desconhecido ou sem data)
  mediaPostedAt: (workspaceId: string, igAccountId: string, mediaId: string, signal: AbortSignal) => Promise<
    { data: string | null; error: unknown }
  >;
  // received_at do evento do job (B3.14d), pela chave que veio no payload; null: evento não encontrado
  eventReceivedAt: (webhookEventId: number, signal: AbortSignal) => Promise<{ data: string | null; error: unknown }>;
  evolutionLogout: (instance: string, signal: AbortSignal) => Promise<EvolutionResponse>;
};

// contexto devolvido por manywolf.ingest_ig_event quando result = processed ou already_done
type IngestResult = {
  result?: unknown;
  reason?: unknown;
  workspace_id?: string;
  ig_account_id?: string;
  contact_id?: string | null;
  event_kind?: string | null;
  text?: string | null;
  media_id?: string | null;
  comment_id?: string | null;
  mid?: string | null;
};

export function createHandlers(deps: HandlerDeps): Record<string, Handler> {
  return {
    // verificação de saúde da fila: sempre conclui
    worker_ping: () => Promise.resolve({ ok: true }),
    process_event: (job, signal, requestId) => processEvent(job, signal, requestId, deps),
    run_flow: (job, signal, requestId) => runFlowJob(job, signal, requestId, deps),
    ig_token_refresh: (job, signal, requestId) => refreshIgToken(job, signal, requestId, deps),
    ig_media_sync: (job, signal, requestId) => syncIgMedia(job, signal, requestId, deps),
    send_manual_message: (job, signal, requestId) => sendManualMessage(job, signal, requestId, deps),
    ig_profile_fetch: (job, signal, requestId) => fetchIgProfiles(job, signal, requestId, deps),
    wa_process_event: (job, signal, requestId) => processWaEvent(job, signal, requestId, deps),
    ig_unsubscribe: (job, signal, requestId) => unsubscribeIg(job, signal, requestId, deps),
  };
}

// a gravação toda fica em manywolf.ingest_wa_event; logout_instance vem quando o número lido no QR já está conectado
// em outra conta, e de novo no retry enquanto a conta segue desconectada por esse evento
async function processWaEvent(
  job: Job,
  signal: AbortSignal,
  requestId: string,
  deps: HandlerDeps,
): Promise<HandlerResult> {
  let workspaceId = job.workspace_id;
  const log: HandlerDeps["log"] = (level, entry) => deps.log(level, { ...entry, requestId, workspace_id: workspaceId });
  const payload = job.payload as { webhook_event_id?: unknown } | null;
  const webhookEventId = payload?.webhook_event_id;
  if (typeof webhookEventId !== "number" || !Number.isSafeInteger(webhookEventId) || webhookEventId <= 0) {
    log("warn", { msg: "mw-job-worker: wa_process_event sem webhook_event_id", job_id: job.id });
    return { ok: false, retry: false, error: "payload sem webhook_event_id" };
  }

  let out: { result?: unknown; reason?: unknown; workspace_id?: string | null; logout_instance?: unknown };
  try {
    const res = await deps.rpc("ingest_wa_event", { p_webhook_event_id: webhookEventId }, signal);
    if (res.error) throw res.error;
    out = (res.data ?? {}) as typeof out;
  } catch (err) {
    log("error", {
      msg: "mw-job-worker: wa_process_event falhou",
      job_id: job.id,
      webhook_event_id: webhookEventId,
      erro: errorMessage(err),
    });
    return { ok: false, retry: true, error: errorMessage(err) };
  }

  workspaceId = out.workspace_id ?? workspaceId;
  log("log", {
    msg: "mw-job-worker: wa_process_event",
    job_id: job.id,
    webhook_event_id: webhookEventId,
    result: out.result ?? null,
    reason: out.reason ?? null,
  });
  if (typeof out.logout_instance !== "string") return { ok: true };

  // 400 (não conectada) e 404 (sem instância) já são o estado pedido; rede, 429 e 5xx repetem pelo job
  const logout = await deps.evolutionLogout(out.logout_instance, signal);
  log("log", { msg: "mw-job-worker: logout da instância", job_id: job.id, status: logout.status });
  if (isOk(logout.status) || logout.status === 400 || logout.status === 404) return { ok: true };
  return {
    ok: false,
    retry: isTransient(logout.status),
    error: `logout da instância: ${logout.status === null ? "rede" : `HTTP ${logout.status}`}`,
  };
}

async function processEvent(
  job: Job,
  signal: AbortSignal,
  requestId: string,
  handlerDeps: HandlerDeps,
): Promise<HandlerResult> {
  // workspace do evento só se conhece depois do ingest
  let workspaceId = job.workspace_id;
  const log: HandlerDeps["log"] = (level, entry) =>
    handlerDeps.log(level, { ...entry, requestId, workspace_id: workspaceId });
  const deps = { ...handlerDeps, log };
  const { rpc } = deps;
  const payload = job.payload as { webhook_event_id?: unknown } | null;
  const webhookEventId = payload?.webhook_event_id;
  if (typeof webhookEventId !== "number" || !Number.isSafeInteger(webhookEventId) || webhookEventId <= 0) {
    log("warn", { msg: "mw-job-worker: process_event sem webhook_event_id", job_id: job.id });
    return { ok: false, retry: false, error: "payload sem webhook_event_id" };
  }

  let data: unknown;
  try {
    const res = await rpc("ingest_ig_event", { p_webhook_event_id: webhookEventId }, signal);
    if (res.error) throw res.error;
    data = res.data;
  } catch (err) {
    log("error", {
      msg: "mw-job-worker: process_event falhou",
      job_id: job.id,
      webhook_event_id: webhookEventId,
      erro: errorMessage(err),
    });
    return { ok: false, retry: true, error: errorMessage(err) };
  }

  const out = (data ?? {}) as IngestResult;
  workspaceId = out.workspace_id ?? workspaceId;
  log("log", {
    msg: "mw-job-worker: process_event",
    job_id: job.id,
    webhook_event_id: webhookEventId,
    result: out.result ?? null,
    reason: out.reason ?? null,
  });
  // already_done traz o mesmo contexto: o retry reavalia o gatilho e start_flow_run é idempotente por source_ref
  if (
    (out.result !== "processed" && out.result !== "already_done") ||
    (out.event_kind !== "comment" && out.event_kind !== "message" && out.event_kind !== "postback")
  ) {
    // eco, leitura e os outros eventos não disparam nem retomam
    return { ok: true };
  }

  let rescheduleAt: Date | null;
  try {
    rescheduleAt = await startTrigger(job, webhookEventId, out, signal, deps);
  } catch (err) {
    log("error", { msg: "mw-job-worker: disparo falhou", job_id: job.id, webhook_event_id: webhookEventId, erro: errorMessage(err) });
    return { ok: false, retry: true, error: errorMessage(err) };
  }
  // post do gatilho next que a Meta ainda não lista (B3.14d): o job volta sem gastar tentativa
  if (rescheduleAt) return { ok: false, retry: true, error: "post do gatilho next fora da lista da Meta", rescheduleAt };
  return { ok: true };
}

async function startTrigger(
  job: Job,
  webhookEventId: number,
  out: IngestResult,
  signal: AbortSignal,
  deps: HandlerDeps,
): Promise<Date | null> {
  const workspaceId = out.workspace_id;
  const igAccountId = out.ig_account_id;
  const contactId = out.contact_id;
  const sourceRef = out.event_kind === "comment" ? out.comment_id : out.mid;
  if (!workspaceId || !igAccountId || !contactId || !sourceRef) return null;

  if (out.event_kind !== "comment") {
    // contato com run em waiting_input nesta conta: retomada no lugar do gatilho; postback nunca dispara gatilho
    const res = await deps.rpc("enqueue_flow_resume", { p_webhook_event_id: webhookEventId }, signal);
    if (res.error) throw res.error;
    const resumed = (res.data ?? {}) as { run_id?: string | null; enqueued?: boolean };
    deps.log("log", {
      msg: "mw-job-worker: enqueue_flow_resume",
      job_id: job.id,
      run_id: resumed.run_id ?? null,
      enqueued: resumed.enqueued ?? null,
    });
    if (resumed.run_id || out.event_kind === "postback") return null;
  }

  const kind = out.event_kind === "comment" ? "ig_comment" : "ig_dm_keyword";
  const { data: triggers, error } = await deps.listTriggers(workspaceId, igAccountId, kind, signal);
  if (error) throw error;
  const event: IncomingEvent = out.event_kind === "comment"
    ? { type: "comment", text: out.text ?? "", media_id: out.media_id ?? "" }
    : { type: "dm", text: out.text ?? "" };
  // next sem vínculo só dispara se o 1º post depois do armado for este; senão vale o próximo da lista (B3.14c)
  const armedText = new Map(
    (triggers ?? []).map((t) => [(t as { id?: unknown }).id, (t as { armed_at?: unknown }).armed_at]),
  );
  const armedOf = (t: TriggerCandidate) => {
    const text = armedText.get(t.id);
    return typeof text === "string" ? Date.parse(text) : NaN;
  };
  const matched = matchTriggers(event, (triggers ?? []) as TriggerCandidate[]);
  // uma leitura por job (B3.14d): até o menor armado entre os next sem vínculo, a mesma para todos
  const armedList = matched.filter((t) => t.post_mode === "next" && t.bound_media_id === null).map(armedOf)
    .filter((n) => !Number.isNaN(n));
  const shared: NextShared = { minArmed: Math.min(...armedList), webhookEventId, list: null, post: null };
  let first: TriggerCandidate | undefined;
  for (const t of matched) {
    if (t.post_mode === "next" && t.bound_media_id === null) {
      const bound = await bindNext(job, t, armedOf(t), out, shared, signal, deps);
      if (bound instanceof Date) return bound;
      if (!bound) continue;
    }
    first = t;
    break;
  }
  if (!first) return null;

  const res = await deps.rpc(
    "start_flow_run",
    { p_trigger_id: first.id, p_contact_id: contactId, p_source_ref: sourceRef },
    signal,
  );
  if (res.error) throw res.error;
  const started = (res.data ?? {}) as { run_id?: string | null; created?: boolean; reason?: string | null };
  deps.log("log", {
    msg: "mw-job-worker: start_flow_run",
    job_id: job.id,
    trigger_id: first.id,
    run_id: started.run_id ?? null,
    created: started.created ?? null,
    reason: started.reason ?? null,
  });
  // reason null com run_id: run novo em running ou o mesmo run devolvido; o engine ignora run parado
  if (!started.run_id || started.reason !== null) return null;

  const enqueued = await deps.enqueueJob({
    workspace_id: workspaceId,
    kind: "run_flow",
    payload: { run_id: started.run_id },
    dedupe_key: `run_flow:${started.run_id}:start`,
  }, signal);
  if (enqueued.error) throw enqueued.error;
  return null;
}

// estado dos next de um job (B3.14d): uma leitura da lista até o menor armado entre os next sem vínculo e uma leitura
// do post do comentário, as duas compartilhadas por todos os gatilhos, com o resultado que tiverem
type NextShared = {
  minArmed: number;
  webhookEventId: number;
  list: Promise<MediaList> | null;
  post: Promise<PostTime> | null;
};
// evento mais novo que isso: o job volta em RESCHEDULE_MS esperando a Meta listar o post (cerca de 3 vezes)
const POST_WAIT_MS = 90_000;
const RESCHEDULE_MS = 30_000;

// Vincula o gatilho next ao 1º post publicado depois do armado (bind_next_trigger, B3.14c). Post do comentário já em
// ig_media do armado ou de antes: nunca é o próximo post, sem leitura nem bind. Senão lê os posts da conta (uma vez por
// job, até o menor armado), grava e chama o bind, que escolhe o 1º post depois do armado e compara com o do
// comentário. Com none, lista completa e o post do comentário fora dela e de ig_media (B3.14d), lê esse post na Graph
// (uma vez por job): anterior ao armado não dispara; posterior, bind de novo; ainda none, o job volta em 30 s enquanto
// o evento tiver menos de 90 s. true = bound; Date = reagendar o job. Falha transitória da Graph lança (o job repete);
// lista incompleta, post inacessível e as outras falhas não vinculam.
async function bindNext(
  job: Job,
  trigger: TriggerCandidate,
  armedAt: number,
  out: IngestResult,
  shared: NextShared,
  signal: AbortSignal,
  deps: HandlerDeps,
): Promise<boolean | Date> {
  const mediaId = out.media_id;
  const workspaceId = out.workspace_id;
  const igAccountId = out.ig_account_id;
  if (!mediaId || !workspaceId || !igAccountId) return false;
  const entry = { job_id: job.id, trigger_id: trigger.id, media_id: mediaId };
  if (Number.isNaN(armedAt)) {
    deps.log("warn", { msg: "mw-job-worker: gatilho next sem armed_at", ...entry });
    return false;
  }

  const known = await deps.mediaPostedAt(workspaceId, igAccountId, mediaId, signal);
  if (known.error) throw known.error;
  if (known.data !== null && Date.parse(known.data) <= armedAt) {
    deps.log("log", { msg: "mw-job-worker: next ignora post anterior ao armado", ...entry });
    return false;
  }

  // B10e: o workspace do job; process_event não tem, então o que o ingest resolveu pela conta
  shared.list ??= listMediaSince(igAccountId, job.workspace_id ?? workspaceId, shared.minArmed, signal, deps);
  const list = await shared.list;
  const motivo = !list.ok ? list.reason : list.complete ? null : "lista_incompleta";
  if (!list.ok || motivo !== null) {
    deps.log("warn", { msg: "mw-job-worker: posts do gatilho next não lidos", ...entry, motivo });
    if (!list.ok && list.transient) throw new Error(list.reason);
    return false;
  }

  const bind = async () => {
    const res = await deps.rpc(
      "bind_next_trigger",
      { p_workspace_id: workspaceId, p_trigger_id: trigger.id, p_media_id: mediaId },
      signal,
    );
    if (res.error) throw res.error;
    const bound = (res.data ?? {}) as { result?: string; armed_at?: string; bound_media_id?: string };
    deps.log("log", {
      msg: "mw-job-worker: bind_next_trigger",
      ...entry,
      result: bound.result ?? null,
      armed_at: bound.armed_at ?? null,
      bound_media_id: bound.bound_media_id ?? null,
    });
    return bound.result;
  };
  const result = await bind();
  if (result !== "none" || known.data !== null || list.ids.includes(mediaId)) return result === "bound";

  // post do comentário fora da lista e de ig_media: a Meta pode demorar a listar um post novo
  shared.post ??= fetchPostTime(igAccountId, job.workspace_id ?? workspaceId, mediaId, signal, deps);
  const post = await shared.post;
  if (!post.ok) {
    const motivo = post.transient ? "falha_transitoria" : "post_inacessivel";
    deps.log("warn", { msg: "mw-job-worker: post do gatilho next não lido", ...entry, motivo, erro: post.reason });
    if (post.transient) throw new Error(post.reason);
    return false;
  }
  if (post.postedAt <= armedAt) {
    deps.log("log", { msg: "mw-job-worker: next ignora post anterior ao armado", ...entry });
    return false;
  }
  const again = await bind();
  if (again !== "none") return again === "bound";

  const received = await deps.eventReceivedAt(shared.webhookEventId, signal);
  if (received.error) throw received.error;
  const age = received.data === null ? Number.POSITIVE_INFINITY : deps.now().getTime() - Date.parse(received.data);
  if (age < POST_WAIT_MS) return new Date(deps.now().getTime() + RESCHEDULE_MS);
  deps.log("warn", { msg: "mw-job-worker: post do gatilho next não lido", ...entry, motivo: "post_ausente_na_lista" });
  return false;
}

function runFlowJob(job: Job, signal: AbortSignal, requestId: string, deps: HandlerDeps): Promise<HandlerResult> {
  // input só nos jobs de retomada: enqueue_flow_resume e sweep_due_flow_runs (B2.7)
  const payload = job.payload as { run_id?: unknown; input?: ResumeInput } | null;
  const runId = payload?.run_id;
  if (typeof runId !== "string" || runId === "") {
    deps.log("warn", { msg: "mw-job-worker: run_flow sem run_id", requestId, workspace_id: job.workspace_id, job_id: job.id });
    return Promise.resolve({ ok: false, retry: false, error: "payload sem run_id" });
  }
  // claim_jobs já somou esta tentativa; o claim deste job é o que faz dele o dono do run (B2.8b)
  return runFlow(runId, signal, deps, {
    requestId,
    workspaceId: job.workspace_id,
    lastAttempt: job.attempts >= job.max_attempts,
    jobId: job.id,
    claimToken: job.claim_token,
  }, payload?.input);
}
