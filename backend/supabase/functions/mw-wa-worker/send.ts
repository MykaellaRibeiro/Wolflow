// B4.2g: envio de um grupo de um disparo (job wa_group_send), chamado pelo worker.ts. Desenho em
// docs/design/B4.2-grupos-whatsapp.md seção 4.3, plano aprovado em 15/10 (docs/pendencias-tecnicas.md):
// 1. claim_wa_group_send: o banco decide gate, conta, ritmo, teto e grupo e marca as partes sending com o
//    attempt_token, antes de qualquer chamada HTTP;
// 2. antes de enviar (nada saiu ainda): connectionState open com o nome da própria instância; com o gate test, ou sem o
//    gate no claim (banco anterior à 20261124120000), o nome ATUAL do grupo (findGroupInfos, mesmo id) começando com
//    "MW teste"; a URL assinada de 10 min da mídia, gerada só aqui e nunca gravada nem logada. Falha aqui devolve as
//    partes (release_wa_group_send) com o motivo da tabela;
// 3. envio parte a parte (media antes de text) e o resultado de cada uma (apply_wa_group_send_outcome).
// Tudo o que pode ter saído vira unknown (not_confirmed) e nunca é reenviado: sem resposta (prazo ou rede), exceção na
// chamada de envio, 5xx e 2xx sem key.id. 429 devolve (rate_limited); 401 e 403 devolvem e pausam (provider_error); 404
// devolve e pausa a conta (account_disconnected); outro 4xx é failed pelo trecho da mensagem (hipóteses em ERROR_HINTS,
// confirmadas na B4.2h) ou provider_error. Log, last_error e error_detail só com textos fixos, códigos e ids do banco:
// nunca telefone, JID, URL, key.id, texto, nome de arquivo ou corpo da Evolution.
import {
  connectionInfo,
  connectionState,
  findGroupInfos,
  groupInfo,
  type GroupsConfig,
  type GroupsResponse,
  INSTANCE_PREFIX,
  isOk,
  sendMessage,
  type SendEndpoint,
  SEND_TIMEOUT_MS,
  TIMEOUT_MS,
} from "./evolution-groups.ts";
import { callMs, DB_CALL_MS, MIN_READ_MS, RESULT_RESERVE_MS } from "./budget.ts";
import { envLinkBase, trackedText } from "./links.ts";

export type SendOutcome =
  | { ok: true; note: string }
  | { ok: false; retry: boolean; error: string }
  | { rescheduleAt: Date; note: string };
export type SendIO = {
  requestId: string;
  // RPC do banco: lança em erro (o worker transforma em StepError com o código)
  rpc(fn: string, args: Record<string, unknown>): Promise<unknown>;
  evolution: GroupsConfig;
  // URL assinada do Storage; null em erro
  signedUrl(bucket: string, path: string, seconds: number): Promise<string | null>;
  log(level: "log" | "warn" | "error", entry: Record<string, unknown>): void;
  // B4.2a2d: o que sobra do prazo absoluto da invocação (ms) e o relógio do worker
  left(): number;
  now(): number;
};
// workspace_id conferido pelo worker (uuid do job); o grupo e a conta do claim são desse workspace
export type SendJob = { id: number; workspace_id: string; claim_token: string; attempts?: number; max_attempts?: number };
export type SendAccount = { id: string; evolution_instance: string | null };

export const SIGNED_URL_SECONDS = 600;
export const MEDIA_BUCKET = "mw-flow-assets";
export const TEST_PREFIX = "MW teste";
export const MENTION_MODES = ["mentionsEveryOne", "everyOne"];
export const AUDIO_MODES = ["sendWhatsAppAudio", "sendMedia"];
export const DEFAULT_MODES = { mention: "mentionsEveryOne", audio: "sendWhatsAppAudio" };
// B1: "Marcar todos" é o @all nativo do WhatsApp, pela Evolution com o patch infra/evolution (opção mentionsAll; o
// mention_mode do gate fica sem uso). O texto ou a legenda ganham " @all" no fim se ainda não tiverem "@all"; sem
// texto, saem só "@all". O banco guarda o texto como foi escrito
export const ALL_TOKEN = "@all";
// B11b: tetos do banco para o texto da parte text e para a legenda (20261220120000_mw_b1_mention_all_option.sql:99-112)
const TEXT_MAX = 4096;
const CAPTION_MAX = 1024;
// auditoria 14/11: "@all" só conta como palavra solta (o mesmo teste do banco); "email@all.com" e "@allison" ganham o
// " @all" no fim
export const HAS_ALL = /(^|\s)@all(\s|$)/;
export function withAll(text: string | null): string {
  if (!text) return ALL_TOKEN;
  return HAS_ALL.test(text) ? text : `${text} ${ALL_TOKEN}`;
}
// hipóteses da B4.2g, confirmadas ou trocadas na B4.2h: trecho da mensagem de erro de um 4xx (em minúsculas) → motivo.
// media_invalid só vale na parte media
export const ERROR_HINTS: [string, "not_admin" | "not_member" | "media_invalid"][] = [
  ["not-authorized", "not_admin"],
  ["forbidden", "not_member"],
  ["not a participant", "not_member"],
  ["item-not-found", "not_member"],
  ["media must be", "media_invalid"],
  ["mimetype", "media_invalid"],
];
// resultados da claim que não enviam nada (wait e daily_limit reagendam o job para next_at)
const CLAIM_IDLE = ["not_owner", "gate_closed", "no_account", "account_disconnected", "empty"];
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const JID_RE = /^[0-9]{6,40}(-[0-9]{6,20})?@g\.us$/;
const KEY_ID_RE = /^[A-Za-z0-9]{6,128}$/;
const MEDIA_TYPES = ["image", "video", "document", "audio"];

type PartKind = "text" | "media" | "poll";
type Part = { send_id: number; part: PartKind };
type Media = { type: string; mime: string; file_name: string | null; bucket: string; path: string };
// B9: enquete da etapa de campanha (claim a partir da 20261228120000; sem o campo, banco anterior: sem enquete)
type Poll = { question: string; options: string[]; multi: boolean };
type Content = { broadcast_id: string; group_id: string; group_jid: string; text: string | null; mention_all: boolean;
  media: Media | null; poll: Poll | null };
type Modes = { mention: string; audio: string };
type Reason = "retry" | "rate_limited" | "account_disconnected" | "provider_error";
type Verdict =
  | { kind: "sent"; id: string }
  | { kind: "unknown"; why: string }
  | { kind: "failed"; code: "not_admin" | "not_member" | "media_invalid" | "provider_error" }
  | { kind: "release"; reason: Exclude<Reason, "retry"> };
// antes do envio: ok com o que o envio precisa, ou o motivo de devolver (out_of_filter: nome atual fora de "MW teste")
type Prep =
  | { ok: true; c: Content; m: Modes; url: string | null; instance: string }
  | { ok: false; reason: Reason | "out_of_filter" | "no_time"; why: string };

export async function sendGroup(io: SendIO, job: SendJob, account: SendAccount): Promise<SendOutcome> {
  // B4.2a2d: o grupo só é pego se couberem a claim, o estado e um envio inteiro com o resultado e o finish; senão o job
  // volta para a fila sem gastar tentativa e nada é marcado
  if (io.left() < DB_CALL_MS + MIN_READ_MS + sendMsDefault(io) + RESULT_RESERVE_MS) {
    return { rescheduleAt: new Date(io.now()), note: "sem tempo na invocação (claim do grupo)" };
  }
  const raw = await io.rpc("claim_wa_group_send", {
    p_wa_account_id: account.id,
    p_job_id: job.id,
    p_claim_token: job.claim_token,
  });
  const data: Record<string, unknown> = isObj(raw) ? raw : {};
  const result = data.result;
  if (result !== "claimed") {
    if (result === "wait" || result === "daily_limit") {
      const at = Date.parse(String(data.next_at));
      if (Number.isFinite(at)) return { rescheduleAt: new Date(at), note: `claim ${result}` };
    }
    if (typeof result === "string" && CLAIM_IDLE.includes(result)) return { ok: true, note: `claim ${result}` };
    return { ok: false, retry: true, error: "claim_wa_group_send: resposta fora do formato" };
  }
  const parts = partsOf(data);
  const token = typeof data.attempt_token === "string" && UUID_RE.test(data.attempt_token) ? data.attempt_token : null;
  // sem token ou partes não há como devolver: as partes ficam sending e viram unknown em 2 min (nunca reenviadas)
  if (!parts || !token) return { ok: false, retry: true, error: "claim_wa_group_send: resposta fora do formato" };
  const base = {
    requestId: io.requestId,
    job_id: job.id,
    broadcast_id: uuidOrNull(data.broadcast_id),
    group_id: uuidOrNull(data.group_id),
  };
  const release = async (sendId: number, reason: Reason, why: string) => {
    const out = await io.rpc("release_wa_group_send", { p_send_id: sendId, p_attempt_token: token, p_reason: reason });
    io.log(reason === "retry" || reason === "rate_limited" ? "warn" : "error", {
      msg: "mw-wa-worker: envio devolvido",
      ...base,
      motivo: reason,
      etapa: why,
      resultado: typeof out === "string" ? out : "sem resposta",
    });
  };

  // fase 2: nada saiu ainda; qualquer exceção devolve as partes
  let prep: Prep;
  try {
    prep = await prepare(io, account, data, parts);
  } catch {
    prep = { ok: false, reason: "retry", why: "exceção antes do envio" };
  }
  if (!prep.ok) {
    const first = parts[0].send_id;
    if (prep.reason === "no_time") {
      // nada saiu: as partes voltam para pending e o job para a fila, sem gastar tentativa
      await release(first, "retry", prep.why);
      return { rescheduleAt: new Date(io.now()), note: prep.why };
    }
    if (prep.reason === "out_of_filter") {
      // com o nome em cache zerado, a próxima claim marca o grupo como skipped (out_of_filter)
      await io.rpc("mark_wa_group_out_of_filter", { p_group_id: base.group_id, p_workspace_id: job.workspace_id });
      await release(first, "retry", prep.why);
      return { ok: true, note: "grupo fora de MW teste pelo nome atual; nada enviado" };
    }
    if (prep.reason === "retry") {
      // tentativas pelo job (claim_jobs soma a cada vez; o reagendamento do wait devolve): a última pausa o disparo
      if (typeof job.attempts === "number" && typeof job.max_attempts === "number" && job.attempts >= job.max_attempts) {
        await release(first, "provider_error", prep.why);
        return { ok: false, retry: false, error: `${prep.why}; tentativas acabaram, disparo pausado` };
      }
      await release(first, "retry", prep.why);
      return { ok: false, retry: true, error: prep.why };
    }
    await release(first, prep.reason, prep.why);
    return released(prep.reason, prep.why);
  }

  // fase 3: parte a parte; o que pode ter saído vira unknown
  const { m, url, instance } = prep;
  // B11 e B11h: os links do texto (ou da legenda) viram links rastreados (rota /l/ do front) pelo envio da parte que
  // leva o texto; qualquer falha manda o texto original (links.ts). A enquete não muda. B11b: só se o texto trocado, com o " @all" do "Marcar
  // todos", couber no teto da parte (o mesmo do banco: texto 4096, legenda 1024, em caracteres)
  const max = parts.some((p) => p.part === "text") ? TEXT_MAX : CAPTION_MAX;
  const fits = (t: string) => [...(prep.c.mention_all ? withAll(t) : t)].length <= max;
  const c = {
    ...prep.c,
    text: await trackedText(io, prep.c.text, textSendId(parts, prep.c), token, envLinkBase(), base, fits),
  };
  let sent = 0;
  for (let i = 0; i < parts.length; i++) {
    const p = parts[i];
    const req = buildRequest(p.part, c, m, url);
    if (!req) {
      await release(p.send_id, "provider_error", "parte sem conteúdo para enviar");
      return released("provider_error", "parte sem conteúdo para enviar");
    }
    // B4.2a2d: o envio nunca é encurtado; sem o prazo inteiro dele mais o resultado e o finish, esta parte e as seguintes
    // voltam para pending (nada saiu delas)
    const sendMs = callMs(io.left(), sendMsDefault(io), RESULT_RESERVE_MS, sendMsDefault(io));
    if (sendMs === null) {
      await release(p.send_id, "retry", "sem tempo na invocação para o envio");
      return i === 0
        ? { rescheduleAt: new Date(io.now()), note: "sem tempo na invocação (envio)" }
        : { ok: true, note: `enviado ${sent} de ${parts.length}; sem tempo na invocação para a parte ${p.part}` };
    }
    let res: GroupsResponse | null;
    try {
      res = await sendMessage({ ...io.evolution, timeoutMs: sendMs }, instance, req.endpoint, req.body);
    } catch {
      res = null;
    }
    const v = classifySend(res, p.part);
    const detail = `Evolution ${req.endpoint}: ${res === null ? "exceção" : res.status === null
      ? `${FALHA_TEXTO[res.falha ?? "rede"]} em ${res.ms} ms`
      : `HTTP ${res.status}`}`;
    io.log(v.kind === "sent" ? "log" : "warn", {
      msg: "mw-wa-worker: envio",
      ...base,
      parte: p.part,
      endpoint: req.endpoint,
      status: res?.status ?? null,
      ms: res?.ms ?? null,
      resultado: v.kind,
      codigo: v.kind === "failed" ? v.code : v.kind === "release" ? v.reason : v.kind === "unknown" ? "not_confirmed" : null,
    });
    if (v.kind === "release") {
      await release(p.send_id, v.reason, detail);
      return released(v.reason, detail);
    }
    await io.rpc("apply_wa_group_send_outcome", {
      p_send_id: p.send_id,
      p_attempt_token: token,
      p_outcome: v.kind,
      p_provider_message_id: v.kind === "sent" ? v.id : null,
      p_error_code: v.kind === "sent" ? null : v.kind === "unknown" ? "not_confirmed" : v.code,
      p_error_detail: v.kind === "sent" ? null : `${detail}${v.kind === "unknown" ? ` (${v.why})` : ` (${v.code})`}`,
    });
    if (v.kind !== "sent") {
      // a parte seguinte não foi tentada: volta para pending
      if (i + 1 < parts.length) await release(parts[i + 1].send_id, "retry", "parte anterior não saiu");
      return { ok: true, note: `${v.kind === "unknown" ? "unknown (not_confirmed)" : `failed (${v.code})`} na parte ${p.part}` };
    }
    sent++;
  }
  return { ok: true, note: `enviado ${sent} de ${parts.length}` };
}

// fase 2: conferências antes do envio; nenhuma chamada daqui envia mensagem
async function prepare(io: SendIO, account: SendAccount, data: Record<string, unknown>, parts: Part[]): Promise<Prep> {
  const instance = account.evolution_instance;
  if (!instance || !instance.startsWith(INSTANCE_PREFIX)) {
    return { ok: false, reason: "provider_error", why: "instância fora do prefixo mw-" };
  }
  const c = contentOf(data, parts);
  if (!c) return { ok: false, reason: "provider_error", why: "claim_wa_group_send: conteúdo fora do formato" };
  const m = modesOf(data);
  if (!m) return { ok: false, reason: "provider_error", why: "claim_wa_group_send: modo fora da lista" };
  if (data.gate !== undefined && data.gate !== "test" && data.gate !== "open") {
    return { ok: false, reason: "provider_error", why: "claim_wa_group_send: gate fora da lista" };
  }

  // B4.2a2d: as leituras deixam tempo para um envio inteiro, o resultado e o finish
  const readReserve = sendMsDefault(io) + RESULT_RESERVE_MS;
  const stCfg = evoCfg(io, io.evolution.timeoutMs ?? TIMEOUT_MS, readReserve, MIN_READ_MS);
  if (!stCfg) return { ok: false, reason: "no_time", why: "sem tempo na invocação (connectionState)" };
  const st = await connectionState(stCfg, instance);
  const stFail = beforeSendFailure("connectionState", st);
  if (stFail) return stFail;
  const info = connectionInfo(st.body);
  if (!info || info.instanceName !== instance) {
    return { ok: false, reason: "provider_error", why: "Evolution connectionState: outra instância ou fora do formato" };
  }
  if (info.state !== "open") {
    return { ok: false, reason: "account_disconnected", why: `Evolution connectionState: ${info.state}` };
  }

  // gate test (ou banco sem o gate no claim): só grupo cujo nome ATUAL começa com "MW teste", com o mesmo id
  if (data.gate !== "open") {
    const giCfg = evoCfg(io, io.evolution.timeoutMs ?? TIMEOUT_MS, readReserve, MIN_READ_MS);
    if (!giCfg) return { ok: false, reason: "no_time", why: "sem tempo na invocação (findGroupInfos)" };
    const gi = await findGroupInfos(giCfg, instance, c.group_jid);
    const giFail = beforeSendFailure("findGroupInfos", gi);
    if (giFail) return giFail;
    const g = groupInfo(gi.body);
    if (!g || g.id !== c.group_jid) {
      return { ok: false, reason: "provider_error", why: "Evolution findGroupInfos: outro grupo ou fora do formato" };
    }
    if (!g.subject?.startsWith(TEST_PREFIX)) {
      return { ok: false, reason: "out_of_filter", why: "Evolution findGroupInfos: nome atual fora de MW teste" };
    }
  }

  let url: string | null = null;
  if (c.media) {
    if (c.media.bucket !== MEDIA_BUCKET) {
      return { ok: false, reason: "provider_error", why: "claim_wa_group_send: bucket fora do esperado" };
    }
    if (io.left() < DB_CALL_MS + readReserve) {
      return { ok: false, reason: "no_time", why: "sem tempo na invocação (URL assinada)" };
    }
    url = await io.signedUrl(c.media.bucket, c.media.path, SIGNED_URL_SECONDS);
    if (typeof url !== "string" || !url.startsWith("https://")) {
      return { ok: false, reason: "retry", why: "URL assinada da mídia não gerada" };
    }
  }
  return { ok: true, c, m, url, instance };
}

// resposta de uma chamada antes do envio: null = 2xx; senão o motivo de devolver
function beforeSendFailure(step: string, res: GroupsResponse): Prep | null {
  if (res.status === null) {
    return { ok: false, reason: "retry", why: `Evolution ${step}: ${FALHA_TEXTO[res.falha ?? "rede"]} em ${res.ms} ms` };
  }
  if (isOk(res.status)) return null;
  const why = `Evolution ${step}: HTTP ${res.status}`;
  if (res.status === 404 && step === "connectionState") return { ok: false, reason: "account_disconnected", why };
  if (res.status === 429) return { ok: false, reason: "rate_limited", why };
  if (res.status === 401 || res.status === 403) return { ok: false, reason: "provider_error", why };
  return { ok: false, reason: "retry", why };
}

// resposta do envio de uma parte → resultado (tabela do plano da B4.2g)
export function classifySend(res: GroupsResponse | null, part: PartKind): Verdict {
  if (res === null) return { kind: "unknown", why: "exceção na chamada" };
  if (res.status === null) {
    return { kind: "unknown", why: res.falha === "prazo" ? "prazo" : res.falha === "grande" ? "resposta acima do teto" : "rede" };
  }
  if (isOk(res.status)) {
    const id = keyId(res.body);
    return id ? { kind: "sent", id } : { kind: "unknown", why: "2xx sem key.id" };
  }
  if (res.status === 429) return { kind: "release", reason: "rate_limited" };
  if (res.status === 401 || res.status === 403) return { kind: "release", reason: "provider_error" };
  if (res.status === 404) return { kind: "release", reason: "account_disconnected" };
  if (res.status >= 500) return { kind: "unknown", why: "5xx" };
  if (res.status >= 400) {
    const text = errorText(res.body);
    for (const [hint, code] of ERROR_HINTS) {
      if (text.includes(hint) && (code !== "media_invalid" || part === "media")) return { kind: "failed", code };
    }
    return { kind: "failed", code: "provider_error" };
  }
  return { kind: "unknown", why: `HTTP ${res.status}` };
}

// corpo da Evolution 2.3.7 para a parte; null se o claim não traz o que a parte precisa
export function buildRequest(part: PartKind, c: Content, m: Modes, url: string | null):
  { endpoint: SendEndpoint; body: Record<string, unknown> } | null {
  // B9: a Evolution 2.3.7 aceita de 2 a 10 opções e selectableCount de 0 a 10: única 1, múltipla todas as opções; o
  // pollMessage não repassa mentionsAll (o "@all" sai na parte text logo depois)
  if (part === "poll") {
    if (!c.poll) return null;
    return { endpoint: "sendPoll", body: { number: c.group_jid, name: c.poll.question,
      selectableCount: c.poll.multi ? c.poll.options.length : 1, values: c.poll.options } };
  }
  if (part === "text") {
    if (!c.text && !c.mention_all) return null;
    const text = c.mention_all ? withAll(c.text) : c.text;
    return { endpoint: "sendText", body: c.mention_all ? { number: c.group_jid, text, mentionsAll: true } : { number: c.group_jid, text } };
  }
  if (!c.media || !url) return null;
  const fileName = c.media.file_name ?? "arquivo";
  if (c.media.type === "audio") {
    return m.audio === "sendWhatsAppAudio"
      ? { endpoint: "sendWhatsAppAudio", body: { number: c.group_jid, audio: url } }
      : {
        endpoint: "sendMedia",
        body: { number: c.group_jid, mediatype: "audio", mimetype: c.media.mime, media: url, fileName },
      };
  }
  const body: Record<string, unknown> = {
    number: c.group_jid,
    mediatype: c.media.type,
    mimetype: c.media.mime,
    media: url,
    fileName,
  };
  if (c.mention_all) {
    body.caption = withAll(c.text);
    body.mentionsAll = true;
  } else if (c.text) {
    body.caption = c.text;
  }
  return { endpoint: "sendMedia", body };
}

// B4.2a2d: falha sem resposta da Evolution, em texto fixo
const FALHA_TEXTO: Record<"prazo" | "rede" | "grande", string> = {
  prazo: "prazo estourado",
  rede: "erro de rede",
  grande: "resposta acima do teto",
};

function sendMsDefault(io: SendIO): number {
  return io.evolution.timeoutMs ?? SEND_TIMEOUT_MS;
}

// Evolution com o prazo que sobra (o padrão, limitado ao que sobra menos a reserva); null = não cabe
function evoCfg(io: SendIO, defaultMs: number, reserveMs: number, minMs: number): GroupsConfig | null {
  const ms = callMs(io.left(), defaultMs, reserveMs, minMs);
  return ms === null ? null : { ...io.evolution, timeoutMs: ms };
}

function released(reason: Reason, why: string): SendOutcome {
  if (reason === "provider_error") return { ok: false, retry: false, error: `${why}; disparo pausado` };
  if (reason === "account_disconnected") return { ok: true, note: `${why}; disparos da conta pausados` };
  if (reason === "rate_limited") return { ok: true, note: `${why}; de novo em pelo menos 5 min` };
  return { ok: true, note: why };
}

// B11: o envio da parte que leva o texto: a parte text; sem ela, a mídia com legenda (imagem, vídeo ou documento)
function textSendId(parts: Part[], c: Content): number | null {
  const text = parts.find((p) => p.part === "text");
  if (text) return text.send_id;
  const media = parts.find((p) => p.part === "media");
  return media && c.media && c.media.type !== "audio" ? media.send_id : null;
}

// partes do claimed: 1 ou 2, ids inteiros positivos, sem parte repetida, media (ou poll) antes de text
function partsOf(data: Record<string, unknown>): Part[] | null {
  if (!Array.isArray(data.parts) || data.parts.length < 1 || data.parts.length > 2) return null;
  const out: Part[] = [];
  for (const p of data.parts) {
    if (!isObj(p) || typeof p.send_id !== "number" || !Number.isSafeInteger(p.send_id) || p.send_id <= 0
      || (p.part !== "text" && p.part !== "media" && p.part !== "poll") || out.some((o) => o.part === p.part)) return null;
    out.push({ send_id: p.send_id, part: p.part });
  }
  return out.sort((a, b) => (a.part === "text" ? 1 : 0) - (b.part === "text" ? 1 : 0));
}

// B9: a enquete do claimed, nos limites da Evolution 2.3.7 (pergunta de 1 a 255; de 2 a 10 opções de 1 a 100, sem
// repetir); ausente ou null = sem enquete; fora do formato = undefined
function pollOf(v: unknown): Poll | null | undefined {
  if (v === undefined || v === null) return null;
  if (!isObj(v) || typeof v.question !== "string" || v.question.trim() === "" || v.question.length > 255
    || !Array.isArray(v.options) || v.options.length < 2 || v.options.length > 10 || typeof v.multi !== "boolean") {
    return undefined;
  }
  const options = v.options;
  if (!options.every((o) => typeof o === "string" && o.trim() !== "" && o.length <= 100)
    || new Set(options.map((o) => String(o).trim())).size !== options.length) return undefined;
  return { question: v.question, options: options as string[], multi: v.multi };
}

// conteúdo do claimed conferido contra as partes: text só com texto; media só com mídia; com imagem, vídeo ou PDF não
// há parte text (o texto vai na legenda)
function contentOf(data: Record<string, unknown>, parts: Part[]): Content | null {
  const broadcast = uuidOrNull(data.broadcast_id);
  const group = uuidOrNull(data.group_id);
  if (!broadcast || !group || typeof data.group_jid !== "string" || !JID_RE.test(data.group_jid)) return null;
  const text = data.text === null ? null : typeof data.text === "string" && data.text.trim() !== "" ? data.text : undefined;
  if (text === undefined || typeof data.mention_all !== "boolean") return null;
  let media: Media | null = null;
  if (data.media !== null && data.media !== undefined) {
    const x = data.media;
    if (!isObj(x) || typeof x.type !== "string" || !MEDIA_TYPES.includes(x.type) || typeof x.mime !== "string"
      || typeof x.bucket !== "string" || typeof x.path !== "string" || x.path === ""
      || (x.file_name !== null && typeof x.file_name !== "string")) return null;
    media = { type: x.type, mime: x.mime, file_name: x.file_name as string | null, bucket: x.bucket, path: x.path };
  }
  const poll = pollOf(data.poll);
  if (poll === undefined) return null;
  const hasMedia = parts.some((p) => p.part === "media");
  const hasText = parts.some((p) => p.part === "text");
  const hasPoll = parts.some((p) => p.part === "poll");
  // B4.2g2: a claim devolve a mídia do disparo também quando volta só o texto de um áudio já enviado (achado 1 do
  // Codex na B4.2g). Parte media exige a mídia; parte text ao lado de mídia só com áudio; só as partes devolvidas são
  // preparadas (sem parte media, a mídia sai do conteúdo e nenhuma URL assinada é gerada)
  // B1: parte text sem texto só no áudio com "Marcar todos" (a parte sai só "@all"); B9: e na enquete com "Marcar
  // todos"; parte poll exige a enquete
  if ((hasMedia && media === null) || (hasPoll && poll === null) ||
    (hasText && !text && !(data.mention_all === true && (media?.type === "audio" || poll !== null))) ||
    (hasText && media !== null && media.type !== "audio")) {
    return null;
  }
  return { broadcast_id: broadcast, group_id: group, group_jid: data.group_jid, text, mention_all: data.mention_all,
    media: hasMedia ? media : null, poll };
}

// modos congelados no claim; ausentes (banco anterior à 20261124120000) = os padrões; fora da lista = null
function modesOf(data: Record<string, unknown>): Modes | null {
  const mention = data.mention_mode === undefined ? DEFAULT_MODES.mention : data.mention_mode;
  const audio = data.audio_mode === undefined ? DEFAULT_MODES.audio : data.audio_mode;
  if (typeof mention !== "string" || !MENTION_MODES.includes(mention)) return null;
  if (typeof audio !== "string" || !AUDIO_MODES.includes(audio)) return null;
  return { mention, audio };
}

function keyId(body: unknown): string | null {
  if (!isObj(body) || !isObj(body.key)) return null;
  const id = body.key.id;
  return typeof id === "string" && KEY_ID_RE.test(id) ? id : null;
}

// mensagens de erro da Evolution só para casar com ERROR_HINTS; nunca gravadas nem logadas
function errorText(body: unknown): string {
  const out: string[] = [];
  const add = (v: unknown) => {
    if (typeof v === "string") out.push(v);
    else if (Array.isArray(v)) v.slice(0, 20).forEach(add);
  };
  if (isObj(body)) {
    add(body.message);
    add(body.error);
    if (isObj(body.response)) add(body.response.message);
  }
  return out.join(" ").toLowerCase().slice(0, 4000);
}

function uuidOrNull(v: unknown): string | null {
  return typeof v === "string" && UUID_RE.test(v) ? v : null;
}

function isObj(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
