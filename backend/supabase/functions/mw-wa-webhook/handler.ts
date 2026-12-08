// Webhook da Evolution (B4.1): confere o segredo do header e grava o evento e o job wa_process_event numa transação
// (manywolf.store_wa_webhook_event). Não processa o evento aqui: a gravação toda fica em manywolf.ingest_wa_event, no
// worker. A Evolution 2.3.7 não assina o corpo; só repassa os headers do webhook da instância (docs/decisions/005).
// Banco, acordar do worker e waitUntil injetados para teste, como no mw-ig-webhook.
// Filtro de entrada (B4.2c2), por lista permitida, antes de gravar: sem MW_WA_SYNC_ONLY_PREFIX só connection.update
// passa (fechado por padrão; liberar é a L.38). Com o prefixo: connection.update; groups.upsert só com os itens cujo
// nome começa no prefixo (o payload gravado é o filtrado); o resto (mensagem privada, envio, status de entrega, qualquer
// outro tipo) é descartado com 200. O log do descarte leva só o tipo e a instância.
// B4.2c3: o payload gravado é um envelope novo, só com os campos que a ingest_wa_event lê (event, instance e,
// dentro de data, os de cada tipo; participante só com id, phoneNumber, admin, isAdmin e isSuperAdmin): nada do corpo
// cru além disso vai para o banco. Corpo com teto de 1 MiB (MAX_BODY_BYTES).
// B4.2c4: group-participants.update nunca é gravado pelo webhook (o nome em cache não prova que o grupo ainda é de
// teste): com o prefixo, só enfileira o job de membros do grupo (enqueue_wa_group_members_by_event, que confere conta,
// grupo ativo e nome em cache no prefixo); o mw-wa-worker lê o nome atual na Evolution antes de gravar membros. A
// instance tem de ser mw-<uuid> antes de qualquer log ou banco (inválida loga só "invalida"). Leitura do corpo com prazo
// absoluto desde a entrada (BODY_DEADLINE_MS) e cancel sem espera; código de erro por lista permitida (codeOf).
// B4.2c5: o groups.upsert também não leva participants no envelope (o nome do evento pode ser antigo); a
// ingest_wa_event grava só o grupo e enfileira o job de membros, que o mw-wa-worker roda conferindo o nome atual.
// L.38: a conta liberada pela Wolf (wa_sync_released pela instância) sai do filtro de prova: todos os itens do
// groups.upsert, mensagem privada, envio, status de entrega e o group-participants.update, cada um com o envelope só
// dos campos que a ingest_wa_event lê (releasedPayload). A conta desligada segue o MW_WA_SYNC_ONLY_PREFIX como antes.

export type WebhookDeps = {
  secret: string;
  // MW_WA_SYNC_ONLY_PREFIX; vazio = só connection.update (para a conta não liberada)
  syncOnlyPrefix: string;
  // L.38: a conta da instância está liberada (wa_sync_released, com cache no index.ts); ausente ou erro = desligada
  syncReleased?: (instance: string) => Promise<boolean>;
  // B9v: MW_WA_VOTE_HASH_KEY, a chave do HMAC do votante; vazio = voto ignorado (vote_hash_key_missing). Nunca trocar
  // depois que houver votos (o mesmo votante passaria a contar 2 vezes)
  voteHashKey?: string;
  // B17: o interruptor da gravação de mensagens de grupo (wa_group_messages_enabled, com cache no index.ts); ausente ou
  // erro = desligado (a mensagem de grupo é descartada como antes)
  groupMessagesEnabled?: () => Promise<boolean>;
  // job de membros pelo evento de participante: queued, deduped, out_of_filter ou unknown_instance
  enqueueMembers: (
    instance: string,
    groupJid: string,
    prefix: string,
  ) => Promise<{ data: string | null; error: unknown }>;
  // id do evento novo; null quando o event_id já estava gravado (sem job novo)
  storeEvent: (eventId: string, payload: Record<string, unknown>) => Promise<{ data: number | null; error: unknown }>;
  wake: () => Promise<Response>;
  waitUntil: (promise: Promise<unknown>) => void;
  // prazo absoluto da leitura do corpo desde a entrada; padrão BODY_DEADLINE_MS (os testes injetam um curto)
  bodyDeadlineMs?: number;
};

// os eventos assinados na criação da instância (mw-wa-connect/evolution.ts), como vêm no corpo
const EVENTS = new Set([
  "connection.update",
  "messages.upsert",
  "send.message",
  "messages.update",
  "group-participants.update",
  "groups.upsert",
]);

const encoder = new TextEncoder();
// o maior evento permitido é o groups.upsert de um grupo cheio (1.024 membros × ~120 B ≈ 120 KB); a instância não
// manda base64 (mw-wa-connect/evolution.ts:40)
export const MAX_BODY_BYTES = 1_048_576;
// o gateway do Supabase derruba envio parado em ~15 s (registro); este é o teto, não o caso comum
export const BODY_DEADLINE_MS = 60_000;
// nome da instância criada pelo start_wa_connection ('mw-' || uuid)
const INSTANCE_RE = /^mw-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const MEMBER_RESULTS = ["queued", "deduped", "out_of_filter", "unknown_instance"];

export function createWebhookHandler(deps: WebhookDeps): (req: Request) => Promise<Response> {
  return async (req) => {
    // relógio desde a entrada: um prazo só para a drenagem do 401 e para a leitura do corpo
    const deadline = Date.now() + (deps.bodyDeadlineMs ?? BODY_DEADLINE_MS);
    if (req.method !== "POST") return new Response("method not allowed", { status: 405 });

    // 401 a Evolution não reenvia: corpo de quem não tem o segredo não fica na fila de retry. O corpo é drenado antes
    // do 401, pelo mesmo motivo do teto (readCapped): responder sem ler até o fim trava no gateway e vira 504
    const header = req.headers.get("x-mw-wa-secret");
    if (!deps.secret || !(await secretMatches(header ?? "", deps.secret))) {
      const reader = req.body?.getReader();
      if (reader) await drainReader(reader, deadline);
      console.warn(JSON.stringify({ msg: "mw-wa-webhook: segredo inválido", hasSecretHeader: header !== null }));
      return new Response("unauthorized", { status: 401 });
    }

    const requestId = crypto.randomUUID();
    const read = await readCapped(req, deadline);
    if ("tooLarge" in read) {
      console.warn(JSON.stringify({
        msg: "mw-wa-webhook: corpo acima do teto",
        requestId,
        tamanho: read.tooLarge,
        drenado: read.drained,
      }));
      return new Response("ok", { status: 200 });
    }
    // abaixo do teto e sem terminar no prazo: nada gravado; 408 a Evolution reenvia
    if ("expired" in read) {
      console.warn(JSON.stringify({ msg: "mw-wa-webhook: corpo não terminou no prazo", requestId, lido: read.expired }));
      return new Response("request timeout", { status: 408 });
    }
    if ("broken" in read) {
      console.warn(JSON.stringify({ msg: "mw-wa-webhook: corpo quebrado", requestId, lido: read.broken }));
      return new Response("bad request", { status: 400 });
    }
    const rawBody = read.text;
    let body: unknown;
    try {
      body = JSON.parse(rawBody);
    } catch {
      console.warn(JSON.stringify({ msg: "mw-wa-webhook: JSON inválido", requestId, bodyLength: rawBody.length }));
      return new Response("ok", { status: 200 });
    }

    // B9v: voto de enquete em grupo: uma linha de log só com códigos; a gravação do envelope poll.vote vem no storeEvent
    const vote = pollVoteCodes(body);
    if (vote) console.log(JSON.stringify({ codigo: "poll_vote", ...vote, requestId }));

    // Evento e job gravam juntos ou nada fica: erro de banco responde 500 e a Evolution reenvia (5xx e timeout, até
    // 10 vezes). O evento não é processado aqui, então não há erro de processamento
    try {
      const result = await storeEvent(rawBody, body, deps);
      console.log(JSON.stringify({
        msg: result.fora
          ? "mw-wa-webhook: descartado"
          : result.membros
          ? "mw-wa-webhook: job de membros"
          : "mw-wa-webhook: gravado",
        requestId,
        ...result,
      }));
      if (result.novos > 0) deps.waitUntil(wakeWorker(requestId, deps.wake));
    } catch (err) {
      const e = err instanceof StepError ? err : new StepError("gravar evento", "banco", codeOf(err));
      console.error(JSON.stringify({
        msg: "mw-wa-webhook: erro de banco",
        requestId,
        etapa: e.etapa,
        categoria: e.categoria,
        codigo: e.codigo,
      }));
      return new Response("error", { status: 500 });
    }
    return new Response("ok", { status: 200 });
  };
}

// Corpo com teto e prazo absoluto (deadline, desde a entrada). Responder antes de ler o corpo até o fim trava no
// gateway do Supabase por ~160 s e devolve 504, mesmo com cancel (diagnóstico de 09/10, com Content-Length e com
// stream), e a Evolution reenviaria. Por isso, acima de MAX_BODY_BYTES (pelo Content-Length ou pela contagem), o corpo
// é lido até o fim descartando os bytes, sem acumular e sem teto de bytes. Prazo estourado (de qualquer tamanho):
// cancel sem esperar por ele e resposta na hora (regra do _shared/http.ts, af40407). O prazo é um timer que só marca
// e cancela (watchDeadline), nunca Promise.race por leitura: a revisão da pasta do Instagram mostrou que o race segura
// cada pedaço lido na memória até o fim (200 MB drenados = 206 MB)
export async function readCapped(
  req: Request,
  deadline: number,
): Promise<{ text: string } | { tooLarge: number; drained: boolean } | { expired: number } | { broken: number }> {
  const reader = req.body?.getReader();
  if (!reader) return { text: "" };
  const declared = Number(req.headers.get("content-length"));
  let over = Number.isFinite(declared) && declared > MAX_BODY_BYTES;
  const chunks: Uint8Array[] = [];
  let total = 0;
  const watch = watchDeadline(reader, deadline);
  try {
    for (;;) {
      let next: ReadableStreamReadResult<Uint8Array>;
      try {
        next = await reader.read();
      } catch {
        if (watch.expired()) return over ? { tooLarge: total, drained: false } : { expired: total };
        return over ? { tooLarge: total, drained: false } : { broken: total };
      }
      // o cancel do timer encerra a leitura pendente com done: o prazo vem antes do fim
      if (watch.expired()) return over ? { tooLarge: total, drained: false } : { expired: total };
      if (next.done) break;
      total += next.value.byteLength;
      if (total > MAX_BODY_BYTES) over = true;
      // até o teto guarda (vai para o JSON.parse); acima, só conta e descarta
      if (!over) chunks.push(next.value);
      else chunks.length = 0;
    }
  } finally {
    watch.stop();
  }
  if (over) return { tooLarge: total, drained: true };
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const c of chunks) {
    bytes.set(c, offset);
    offset += c.byteLength;
  }
  return { text: new TextDecoder().decode(bytes) };
}

// prazo absoluto: o timer só marca expirado e dispara o cancel sem esperar por ele; quem lê faz await reader.read() e
// confere expired() depois de cada leitura
function watchDeadline(
  reader: ReadableStreamDefaultReader<Uint8Array>,
  deadline: number,
): { expired: () => boolean; stop: () => void } {
  let expired = false;
  const timer = setTimeout(() => {
    expired = true;
    cancelWithoutWaiting(reader);
  }, Math.max(0, deadline - Date.now()));
  return { expired: () => expired, stop: () => clearTimeout(timer) };
}

// lê e descarta o corpo até o fim (401), sem guardar nenhum pedaço e sem teto de bytes, até o prazo absoluto; erro de
// leitura encerra (o 401 sai do mesmo jeito)
async function drainReader(reader: ReadableStreamDefaultReader<Uint8Array>, deadline: number): Promise<void> {
  const watch = watchDeadline(reader, deadline);
  try {
    for (;;) {
      const { done } = await reader.read();
      if (done || watch.expired()) return;
    }
  } catch {
    return;
  } finally {
    watch.stop();
  }
}

// o cancel pode nunca resolver: a resposta não espera por ele; falha vai para o log só com o código
function cancelWithoutWaiting(reader: ReadableStreamDefaultReader<Uint8Array>): void {
  reader.cancel().catch((err) =>
    console.error(JSON.stringify({ msg: "mw-wa-webhook: cancel falhou", codigo: codeOf(err) }))
  );
}

// erro de dependência sem a mensagem dela (pode trazer telefone, JID, segredo ou URL): só etapa, categoria e código
class StepError extends Error {
  constructor(readonly etapa: string, readonly categoria: string, readonly codigo: string) {
    super(`erro de ${categoria} em ${etapa}`);
  }
}

// SQLSTATE aceitos, por código exato (Postgres, apêndice A): conexão, dado inválido, integridade, transação abortada,
// autenticação, serialização e deadlock, permissão e objeto inexistente, recursos e lock, cancelado pelo tempo ou pelo
// operador, raise do PL/pgSQL e erro interno
const SQLSTATES = [
  "08000", "08003", "08006",
  "22001", "22003", "22023", "22P02",
  "23502", "23503", "23505", "23514",
  "25P02",
  "28000", "28P01",
  "40001", "40P01",
  "42501", "42601", "42703", "42883", "42P01",
  "53300", "54000", "55P03",
  "57014", "57P01",
  "P0001", "P0002",
  "XX000",
];
const ERROR_CLASSES: [new (...args: never[]) => unknown, string][] = [
  [TypeError, "TypeError"],
  [RangeError, "RangeError"],
  [SyntaxError, "SyntaxError"],
  [Error, "Error"],
];

// código do erro por lista permitida, nunca refletindo texto do próprio erro (cópia local do errorCode do
// _shared/http.ts, af40407, com as regras da revisão da pasta do Instagram): cada campo lido UMA vez numa const (um
// getter não troca o valor entre a conferência e o uso), tudo dentro de try/catch (getter ou Proxy que lança vira
// "desconhecido"); status HTTP inteiro de 100 a 599, SQLSTATE da lista exata, código do PostgREST, AbortError ou
// TimeoutError de DOMException, classe do runtime por instanceof; o resto "desconhecido"
function codeOf(err: unknown): string {
  try {
    if (typeof err !== "object" || err === null) return "desconhecido";
    const e = err as Record<string, unknown>;
    const status = e.status;
    const statusCode = e.statusCode;
    const code = e.code;
    if (typeof status === "number" && Number.isInteger(status) && status >= 100 && status <= 599) return `http_${status}`;
    if (typeof statusCode === "string" && /^[1-5][0-9]{2}$/.test(statusCode)) return `http_${statusCode}`;
    if (typeof code === "string" && (SQLSTATES.includes(code) || /^PGRST[0-9]{3}$/.test(code))) return code;
    if (err instanceof DOMException) {
      const name = err.name;
      return name === "AbortError" || name === "TimeoutError" ? name : "DOMException";
    }
    for (const [cls, name] of ERROR_CLASSES) if (err instanceof cls) return name;
    return "desconhecido";
  } catch {
    return "desconhecido";
  }
}

type Extracted = { event_id: string; payload: Record<string, unknown> } | { skip: string };

// Um evento por POST. event_id: mensagem pelo id da chave (recebida, enviada pelo celular e pela API caem no mesmo),
// status pelo id e pelo status, o resto pelo sha256 do corpo (o reenvio da Evolution é o mesmo corpo).
// Mensagem de grupo, status@broadcast e canal ficam de fora até ter item próprio. O apikey do corpo não é gravado.
// Instância fora de mw-<uuid> não segue (nem para o log)
export async function extractWaEvent(rawBody: string, body: unknown): Promise<Extracted> {
  if (!isObj(body)) return { skip: "corpo" };
  const { event, instance, data } = body;
  if (typeof event !== "string" || !EVENTS.has(event)) return { skip: "evento" };
  if (typeof instance !== "string" || !INSTANCE_RE.test(instance)) return { skip: "instância" };
  const { apikey: _apikey, ...payload } = body;

  if (event === "messages.upsert" || event === "send.message") {
    const key = isObj(data) && isObj(data.key) ? data.key : null;
    if (!key || typeof key.id !== "string" || key.id === "" || typeof key.remoteJid !== "string") {
      return { skip: "mensagem" };
    }
    if (outsideChat(key.remoteJid)) return { skip: "grupo" };
    return { event_id: `msg:${instance}:${key.id}`, payload };
  }
  if (event === "messages.update") {
    if (!isObj(data) || typeof data.keyId !== "string" || data.keyId === "" || typeof data.status !== "string") {
      return { skip: "status" };
    }
    if (typeof data.remoteJid === "string" && outsideChat(data.remoteJid)) return { skip: "grupo" };
    return { event_id: `ack:${instance}:${data.keyId}:${data.status}`, payload };
  }
  return { event_id: `${event}:${instance}:${await sha256Hex(rawBody)}`, payload };
}

// B9v fase 1 (teste de viabilidade dos votos): o messages.upsert com messageType pollUpdateMessage num grupo, que a
// Evolution 2.3.7 decifra antes de mandar (whatsapp.baileys.service.ts:1206-1303), vira só códigos: decifrado "sim"
// (selectedOptions com 1 ou mais itens), "vazio" (presente e vazio: voto retirado ou falha da decifragem; a fase 1 mede
// qual) ou "nao" (sem selectedOptions); quantas opções; os 6 primeiros caracteres do id da enquete. Nunca o votante,
// o nome, as opções, a pergunta, o grupo nem a instância. null para qualquer outro evento
export function pollVoteCodes(body: unknown): { decifrado: "sim" | "vazio" | "nao"; opcoes: number; poll: string } | null {
  if (!isObj(body) || body.event !== "messages.upsert" || typeof body.instance !== "string"
    || !INSTANCE_RE.test(body.instance)) return null;
  const data = body.data;
  if (!isObj(data) || data.messageType !== "pollUpdateMessage" || !isObj(data.key)
    || typeof data.key.remoteJid !== "string" || !data.key.remoteJid.endsWith("@g.us")) return null;
  const update = isObj(data.message) && isObj(data.message.pollUpdateMessage) ? data.message.pollUpdateMessage : null;
  const pollKey = update && isObj(update.pollCreationMessageKey) ? update.pollCreationMessageKey : null;
  const pollId = pollKey && typeof pollKey.id === "string" && /^[A-Za-z0-9]{6,}$/.test(pollKey.id)
    ? pollKey.id.slice(0, 6)
    : "?";
  const selected = update && isObj(update.vote) ? update.vote.selectedOptions : undefined;
  if (!Array.isArray(selected)) return { decifrado: "nao", opcoes: 0, poll: pollId };
  return { decifrado: selected.length > 0 ? "sim" : "vazio", opcoes: selected.length, poll: pollId };
}

// B9v fase 2: o envelope poll.vote do voto decifrado, montado do zero: poll_id (o id da nossa enquete), group_jid,
// voter_hash (HMAC-SHA256 do número do votante, em key.participant ou key.participantAlt, senão do participant; sem o
// sufixo de aparelho, com o MW_WA_VOTE_HASH_KEY), options (os nomes
// escolhidos; vazio = voto retirado) e at (senderTimestampMs; senão messageTimestamp). A pergunta nunca entra. B17
// (decisão da dona, 30/10): também voter_jid (o mesmo id do hash: o número quando vier), voter_phone (só os dígitos do
// número) e voter_name (pushName); o LID só entra quando não há número. "nao" (sem selectedOptions), sem a chave, sem
// participant ou fora do formato: skip com o motivo (só o código vai para o log). null quando não é voto de enquete em
// grupo
export async function voteEnvelope(body: unknown, hashKey: string):
  Promise<{ event_id: string; payload: Record<string, unknown> } | { skip: string } | null> {
  const codes = pollVoteCodes(body);
  if (!codes || !isObj(body) || !isObj(body.data) || !isObj(body.data.key)) return null;
  if (codes.decifrado === "nao") return { skip: "nao_decifrado" };
  if (!hashKey) return { skip: "vote_hash_key_missing" };
  const data = body.data;
  const key = body.data.key;
  const participant = voterId(key.participant);
  if (participant === "" || !participant.includes("@")) return { skip: "sem_votante" };
  // B9v3: a mesma pessoa vem ora com o LID em participant e o número em participantAlt, ora o contrário; o hash é
  // sempre do número quando ele vier em um dos dois
  const alt = voterId(key.participantAlt);
  const voter = [participant, alt].find((id) => id.endsWith("@s.whatsapp.net")) ?? participant;
  const update = isObj(data.message) && isObj(data.message.pollUpdateMessage) ? data.message.pollUpdateMessage : {};
  const pollKey = isObj(update.pollCreationMessageKey) ? update.pollCreationMessageKey : {};
  const selected = isObj(update.vote) && Array.isArray(update.vote.selectedOptions) ? update.vote.selectedOptions : [];
  if (typeof pollKey.id !== "string" || !/^[A-Za-z0-9]{6,128}$/.test(pollKey.id) || typeof key.id !== "string"
    || key.id === "" || !selected.every((o) => typeof o === "string")) return { skip: "voto_fora_do_formato" };
  const sent = msOf(update.senderTimestampMs);
  const at = sent !== null
    ? sent
    : typeof data.messageTimestamp === "number" && data.messageTimestamp > 0 ? data.messageTimestamp * 1000 : null;
  return {
    event_id: `vote:${body.instance}:${key.id}`,
    payload: { event: "poll.vote", instance: body.instance, data: { poll_id: pollKey.id, group_jid: key.remoteJid,
      voter_hash: await hmacHex(hashKey, voter), options: selected, ...(at === null ? {} : { at }),
      ...who("voter", voter, data.pushName) } },
  };
}

// B17: quem mandou (jid, os dígitos do número quando o jid é número, e o pushName), com o prefixo dado
function who(prefix: "voter" | "sender", jid: string, pushName: unknown): Record<string, string> {
  const phone = /^([0-9]{8,15})@s\.whatsapp\.net$/.exec(jid)?.[1];
  const name = typeof pushName === "string" ? pushName.trim().slice(0, 100) : "";
  return {
    [`${prefix}_jid`]: jid,
    ...(phone ? { [`${prefix}_phone`]: phone } : {}),
    ...(name ? { [`${prefix}_name`]: name } : {}),
  };
}

// B17: mensagem de quem não é a conta num grupo (fora o voto e a mensagem de sistema que apaga ou edita): o envelope
// group.message só com o grupo, quem mandou e o key.id (idempotência pelo event_id). O texto, a mídia e o tipo nunca
// entram. null quando não é mensagem de grupo; skip sem quem mandou
export function groupMessageEnvelope(body: unknown):
  { event_id: string; payload: Record<string, unknown> } | { skip: string } | null {
  if (!isObj(body) || body.event !== "messages.upsert" || typeof body.instance !== "string"
    || !INSTANCE_RE.test(body.instance)) return null;
  const data = body.data;
  if (!isObj(data) || !isObj(data.key) || typeof data.key.remoteJid !== "string"
    || !data.key.remoteJid.endsWith("@g.us")) return null;
  const key = data.key;
  if (key.fromMe === true || data.messageType === "pollUpdateMessage" || data.messageType === "protocolMessage") {
    return { skip: "grupo" };
  }
  if (typeof key.id !== "string" || !/^[A-Za-z0-9]{6,128}$/.test(key.id)) return { skip: "grupo" };
  const participant = voterId(key.participant);
  const alt = voterId(key.participantAlt);
  const sender = [participant, alt].find((id) => id.endsWith("@s.whatsapp.net")) ??
    (participant.includes("@") ? participant : "");
  if (sender === "") return { skip: "sem_remetente" };
  return {
    event_id: `gmsg:${body.instance}:${key.id}`,
    payload: { event: "group.message", instance: body.instance, data: { group_jid: key.remoteJid, message_id: key.id,
      ...who("sender", sender, data.pushName) } },
  };
}

// o JID do votante sem o sufixo de aparelho (":12@"); "" se não for texto
function voterId(v: unknown): string {
  return typeof v === "string" ? v.replace(/:[0-9]+@/, "@") : "";
}

// B9v2: o senderTimestampMs em milissegundos. A Evolution 2.3.7 só converte o messageTimestamp para número
// (whatsapp.baileys.service.ts:1170-1172); o senderTimestampMs da pollUpdateMessage chega como o Long do protobuf
// ({low, high, unsigned}). Aceita também número e texto de dígitos; o resto é null (cai no segundo do messageTimestamp)
// B9v3: convertido uma vez e só aceito se for inteiro seguro entre 2001-09-09 e 2100-01-01 (UTC)
const MS_MIN = 1_000_000_000_000;
const MS_MAX = 4_102_444_800_000;
function msOf(v: unknown): number | null {
  let ms: number | null = null;
  if (typeof v === "number") ms = v;
  else if (typeof v === "string" && /^[0-9]{1,16}$/.test(v)) ms = Number(v);
  else if (isObj(v) && Number.isInteger(v.low) && Number.isInteger(v.high)) {
    ms = (v.high as number) * 2 ** 32 + ((v.low as number) >>> 0);
  }
  return ms !== null && Number.isSafeInteger(ms) && ms >= MS_MIN && ms <= MS_MAX ? ms : null;
}

async function hmacHex(key: string, text: string): Promise<string> {
  const k = await crypto.subtle.importKey("raw", encoder.encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", k, encoder.encode(text)));
  return Array.from(sig, (b) => b.toString(16).padStart(2, "0")).join("");
}

type StoreResult = {
  eventos: number;
  novos: number;
  fora?: string;
  motivo?: string;
  evento?: string;
  instancia?: string;
  membros?: string;
};

async function storeEvent(rawBody: string, body: unknown, deps: WebhookDeps): Promise<StoreResult> {
  // B9v: o voto decifrado vai como o envelope poll.vote
  const vote = await voteEnvelope(body, deps.voteHashKey ?? "");
  if (vote && "skip" in vote) return { eventos: 0, novos: 0, fora: "voto", motivo: vote.skip };
  // B17: as outras mensagens de grupo só com o filtro aberto (prefixo) e a gravação ligada; senão, descartadas como antes
  const group = vote ? null : groupMessageEnvelope(body);
  if (group && "skip" in group) return { eventos: 0, novos: 0, fora: group.skip };
  // L.38: filtro aberto é o prefixo ou a conta liberada
  if (group && (!(await messagesEnabled(deps))
    || (!deps.syncOnlyPrefix && !(await released(deps, group.payload.instance as string))))) {
    return { eventos: 0, novos: 0, fora: "grupo" };
  }
  // envelope montado do zero (voto ou mensagem de grupo)
  const built = vote ?? group;
  const extracted = built ?? await extractWaEvent(rawBody, body);
  if ("skip" in extracted) {
    const invalid = extracted.skip === "instância" ? { instancia: "invalida" } : {};
    return { eventos: 0, novos: 0, fora: extracted.skip, ...invalid };
  }
  // extractWaEvent validou os dois
  const event = extracted.payload.event as string;
  const instance = extracted.payload.instance as string;

  // L.38: a conta liberada passa inteira; connection.update, voto e mensagem de grupo não dependem disso
  const open = !built && event !== "connection.update" && await released(deps, instance);
  if (event === "group-participants.update" && !open && deps.syncOnlyPrefix) {
    return await enqueueMembers(instance, extracted.payload.data, deps);
  }
  // o envelope do voto e o da mensagem de grupo já são montados do zero; os outros passam pela lista permitida
  const payload = built ? built.payload : allowedPayload(extracted.payload, deps.syncOnlyPrefix, open);
  if (!payload) return { eventos: 0, novos: 0, fora: "filtro", evento: event, instancia: instance };

  let stored: { data: number | null; error: unknown };
  try {
    stored = await deps.storeEvent(extracted.event_id, payload);
  } catch (err) {
    throw new StepError("store_wa_webhook_event", "banco", codeOf(err));
  }
  const { data: id, error } = stored;
  // instância sem conta (B4.1b): o banco não grava evento nem job; 200 para a Evolution não reenviar
  if (isObj(error) && error.code === "P0002") return { eventos: 0, novos: 0, fora: "instância desconhecida" };
  if (error) throw new StepError("store_wa_webhook_event", "banco", codeOf(error));
  return { eventos: 1, novos: id === null ? 0 : 1 };
}

// L.38: a liberação da conta; sem a dependência ou com erro, desligada (fechado por padrão, como o filtro)
async function released(deps: WebhookDeps, instance: string): Promise<boolean> {
  if (!deps.syncReleased) return false;
  try {
    return (await deps.syncReleased(instance)) === true;
  } catch {
    return false;
  }
}

// B17: o interruptor; sem a dependência ou com erro, desligado (fechado por padrão, como o filtro)
async function messagesEnabled(deps: WebhookDeps): Promise<boolean> {
  if (!deps.groupMessagesEnabled) return false;
  try {
    return (await deps.groupMessagesEnabled()) === true;
  } catch {
    return false;
  }
}

// filtro de prova (B4.2c4): o participante não é gravado; só o job de membros do grupo, que o mw-wa-worker roda
// conferindo o nome atual na Evolution. O banco decide (conta connected, grupo ativo, nome em cache no prefixo) e
// deduplica pela janela de 5 min; o reenvio da Evolution cai no mesmo job. Sem evento gravado, o worker não é acordado
// aqui: o cron do mw-wa-worker pega o job
async function enqueueMembers(instance: string, data: unknown, deps: WebhookDeps): Promise<StoreResult> {
  const event = "group-participants.update";
  const groupJid = isObj(data) ? data.id : null;
  if (typeof groupJid !== "string" || !groupJid.endsWith("@g.us")) {
    return { eventos: 0, novos: 0, fora: "grupo", evento: event, instancia: instance };
  }
  let res: { data: string | null; error: unknown };
  try {
    res = await deps.enqueueMembers(instance, groupJid, deps.syncOnlyPrefix);
  } catch (err) {
    throw new StepError("enqueue_wa_group_members_by_event", "banco", codeOf(err));
  }
  if (res.error) throw new StepError("enqueue_wa_group_members_by_event", "banco", codeOf(res.error));
  if (typeof res.data !== "string" || !MEMBER_RESULTS.includes(res.data)) {
    throw new StepError("enqueue_wa_group_members_by_event", "banco", "SEM_RESPOSTA");
  }
  return { eventos: 0, novos: 0, evento: event, instancia: instance, membros: res.data };
}

// lista permitida: o envelope a gravar ou null para descartar. O envelope é montado do zero, só com os campos que a
// ingest_wa_event lê (20261016120000): connection.update state, wuid, statusReason e profileName; groups.upsert, por
// item, id e subject (B4.2c5: sem participants; membros só pelo mw-wa-worker). group-participants.update não chega aqui
// (enqueueMembers); a L.38 devolve o envelope dele (id, action, author, participants e participantsData[].jid.{id,
// phoneNumber})
function allowedPayload(payload: Record<string, unknown>, prefix: string, open = false): Record<string, unknown> | null {
  const { event, instance, data } = payload;
  const envelope = (d: unknown) => ({ event, instance, data: d });
  if (event === "connection.update") {
    return envelope(pick(isObj(data) ? data : {}, ["state", "wuid", "statusReason", "profileName"]));
  }
  if (open) {
    const d = releasedPayload(event as string, data);
    return d === null ? null : envelope(d);
  }
  if (!prefix) return null;
  const inPrefix = (subject: unknown) => typeof subject === "string" && subject.startsWith(prefix);

  if (event === "groups.upsert") {
    if (isObj(data)) return inPrefix(data.subject) ? envelope(pick(data, ["id", "subject"])) : null;
    if (!Array.isArray(data)) return null;
    const kept = data.filter((g) => isObj(g) && inPrefix(g.subject)).map((g) => pick(g, ["id", "subject"]));
    return kept.length > 0 ? envelope(kept) : null;
  }
  return null;
}

// L.38: o data do envelope da conta liberada, só com os campos que a ingest_wa_event lê: groups.upsert com todos os itens
// (id e subject, sem participants, como a B4.2c5); mensagem privada e envio com a chave (id, remoteJid, fromMe) e o
// pushName; status de entrega com keyId, status e remoteJid; participante com id, action, author, participants (id,
// phoneNumber, admin, isAdmin e isSuperAdmin; texto fica texto) e participantsData[].jid (id e phoneNumber). Texto da
// mensagem, mídia e o resto do corpo não entram. null = descartar
function releasedPayload(event: string, data: unknown): unknown {
  if (event === "groups.upsert") {
    if (isObj(data)) return pick(data, ["id", "subject"]);
    if (!Array.isArray(data)) return null;
    const kept = data.filter(isObj).map((g) => pick(g, ["id", "subject"]));
    return kept.length > 0 ? kept : null;
  }
  if (!isObj(data)) return null;
  if (event === "messages.upsert" || event === "send.message") {
    return { key: pick(isObj(data.key) ? data.key : {}, ["id", "remoteJid", "fromMe"]), ...pick(data, ["pushName"]) };
  }
  if (event === "messages.update") return pick(data, ["keyId", "status", "remoteJid"]);
  if (event === "group-participants.update") {
    const participants = Array.isArray(data.participants)
      ? data.participants.filter((p) => typeof p === "string" || isObj(p))
        .map((p) => typeof p === "string" ? p : pick(p as Record<string, unknown>,
          ["id", "phoneNumber", "admin", "isAdmin", "isSuperAdmin"]))
      : [];
    const participantsData = Array.isArray(data.participantsData)
      ? data.participantsData.filter((d) => isObj(d) && isObj(d.jid))
        .map((d) => ({ jid: pick((d as Record<string, unknown>).jid as Record<string, unknown>, ["id", "phoneNumber"]) }))
      : [];
    return { ...pick(data, ["id", "action", "author"]), participants, participantsData };
  }
  return null;
}

// só as chaves pedidas e só valores simples (texto, número, booleano ou null)
function pick(obj: Record<string, unknown>, keys: string[]): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const k of keys) {
    const v = obj[k];
    if (v === null || typeof v === "string" || typeof v === "number" || typeof v === "boolean") out[k] = v;
  }
  return out;
}

function outsideChat(jid: string): boolean {
  return jid.endsWith("@g.us") || jid.endsWith("@broadcast") || jid.endsWith("@newsletter");
}

async function sha256Hex(text: string): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(text)));
  return Array.from(digest, (b) => b.toString(16).padStart(2, "0")).join("");
}

// falha só vai para o log; o cron pega os jobs no minuto seguinte
async function wakeWorker(requestId: string, wake: WebhookDeps["wake"]): Promise<void> {
  try {
    const res = await wake();
    await res.body?.cancel();
    if (!res.ok) console.warn(JSON.stringify({ msg: "mw-wa-webhook: acordar worker falhou", requestId, status: res.status }));
  } catch (err) {
    console.warn(JSON.stringify({
      msg: "mw-wa-webhook: acordar worker falhou",
      requestId,
      etapa: "acordar worker",
      categoria: "fetch",
      codigo: codeOf(err),
    }));
  }
}

function isObj(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

// compara os SHA-256 (32 bytes dos dois lados) percorrendo sempre todos os bytes: o tempo não depende do tamanho nem
// de onde o segredo difere
async function secretMatches(a: string, b: string): Promise<boolean> {
  const [aHash, bHash] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(a)),
    crypto.subtle.digest("SHA-256", encoder.encode(b)),
  ]);
  const aBytes = new Uint8Array(aHash);
  const bBytes = new Uint8Array(bHash);
  let diff = 0;
  for (let i = 0; i < aBytes.length; i++) diff |= aBytes[i] ^ bBytes[i];
  return diff === 0;
}
