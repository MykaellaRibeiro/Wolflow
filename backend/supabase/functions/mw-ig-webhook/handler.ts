// Webhook do Instagram: valida, grava cada evento em webhook_events e cria job process_event (B1.7).
// Não processa o evento aqui. Regra: docs/instagram-integracao.md › Webhook, itens 1 a 6.
// Banco, acordar do worker e waitUntil injetados para teste (B2.5c).
// B10a: assinatura ausente ou malformada recusada antes de ler o corpo; corpo com teto e prazo; 503 se o evento não
// foi gravado (a Meta reenvia); log só com etapa fixa e código filtrado (errorCode), nunca a mensagem da dependência.
// B10g: a HMAC é conferida nos bytes recebidos, antes de decodificar; as duas gravações (evento e job) têm 10 s no
// total (PERSIST_BUDGET_MS, o DB_CALL_MS da mw-flow-ai e do mw-wa-worker): o evento sem confirmação no prazo dá 503;
// o job sem tempo ou com falha dá 200, porque a varredura de órfãos o cria.
// B10g2: no reenvio de um evento já gravado, o job dele é criado na hora (mesma dedupe_key, dentro dos mesmos 10 s).
// B42c (W100): evento de conta que não existe mais ou está disconnected (o entry_id sem conta viva em ig_accounts) é
// descartado na chegada, sem gravar (200 e o log só com a contagem). A leitura entra nos mesmos 10 s; se falhar ou não
// couber, grava tudo como antes (a ingest_ig_event ignora conta desconectada e a ig_data_retention apaga o evento sem
// dono com 30 dias).
import { verifyMetaSignature } from "../_shared/meta-signature.ts";
import { extractIgEvents } from "../_shared/ig-event-id.ts";
import { errorCode, readBody } from "../_shared/http.ts";

type Inserted = Promise<{ data: { id: number }[] | null; error: unknown }>;

export const PERSIST_BUDGET_MS = 10_000;

export type WebhookDeps = {
  appSecret: string;
  verifyToken: string | undefined;
  // upsert com ignoreDuplicates: devolve só as linhas realmente inseridas; o signal corta a chamada no prazo
  insertEvents: (rows: { provider: string; event_id: string; payload: unknown }[], signal: AbortSignal) => Inserted;
  // B10g2: ids dos eventos do Instagram já gravados, pelo event_id
  selectEventIds: (eventIds: string[], signal: AbortSignal) => Inserted;
  insertJobs: (
    rows: { kind: string; payload: Record<string, unknown>; dedupe_key: string }[],
    signal: AbortSignal,
  ) => Inserted;
  // B42c: dos entry_id dados, os que têm conta do Instagram fora de disconnected; ausente = grava tudo
  liveEntries?: (entryIds: string[], signal: AbortSignal) => Promise<{ data: string[] | null; error: unknown }>;
  wake: () => Promise<Response>;
  waitUntil: (promise: Promise<unknown>) => void;
  // prazo da leitura do corpo; padrão BODY_DEADLINE_MS do _shared/http.ts
  bodyDeadlineMs?: number;
};

// prazo das gravações esgotado
class BudgetError extends Error {}

// a chamada corre contra o saldo até `deadline`: no fim do prazo o signal aborta e a espera termina sem ela
async function withinBudget<T>(deadline: number, run: (signal: AbortSignal) => Promise<T>): Promise<T> {
  const ms = deadline - Date.now();
  if (ms <= 0) throw new BudgetError("prazo");
  const controller = new AbortController();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const expired = new Promise<never>((_resolve, reject) => {
    timer = setTimeout(() => {
      controller.abort();
      reject(new BudgetError("prazo"));
    }, ms);
  });
  const call = run(controller.signal);
  // a chamada cortada ainda pode rejeitar depois do prazo: sem rejeição solta
  call.catch(() => {});
  try {
    return await Promise.race([call, expired]);
  } finally {
    clearTimeout(timer);
  }
}

const codeOf = (err: unknown) => (err instanceof BudgetError ? "prazo" : errorCode(err));

export function createWebhookHandler(deps: WebhookDeps): (req: Request) => Promise<Response> {
  return async (req) => {
    if (req.method === "GET") return handleVerify(req, deps.verifyToken);
    if (req.method === "POST") return await handleEvent(req, deps);
    return new Response("method not allowed", { status: 405 });
  };
}

function handleVerify(req: Request, expectedToken: string | undefined): Response {
  const params = new URL(req.url).searchParams;
  if (
    expectedToken &&
    params.get("hub.mode") === "subscribe" &&
    params.get("hub.verify_token") === expectedToken
  ) {
    return new Response(params.get("hub.challenge") ?? "", {
      status: 200,
      headers: { "content-type": "text/plain" },
    });
  }
  return new Response("forbidden", { status: 403 });
}

// "sha256=" + 64 hex, como a Meta manda; outro formato é recusado antes de ler o corpo (B10a)
const SIGNATURE_RE = /^sha256=[0-9a-f]{64}$/;

async function handleEvent(req: Request, deps: WebhookDeps): Promise<Response> {
  const signature = req.headers.get("x-hub-signature-256");
  // B10a: assinatura ausente ou malformada não lê o corpo (entrada pública: corpo interminável ou grande não segura a
  // execução); é a mesma resposta da assinatura inválida
  if (signature === null || !SIGNATURE_RE.test(signature)) {
    console.warn(JSON.stringify({ msg: "mw-ig-webhook: assinatura inválida", hasSignatureHeader: signature !== null }));
    return new Response("invalid signature", { status: 401 });
  }
  // B10a: o mesmo leitor das outras entradas (_shared/http.ts readBody): teto de 1 MB e prazo absoluto de 60 s; nada
  // gravado em 413, 408 ou 400 (a Meta reenvia)
  const read = await readBody(req, deps.bodyDeadlineMs);
  if (read.status !== 200) {
    console.warn(JSON.stringify({ msg: "mw-ig-webhook: corpo recusado", etapa: "ler corpo", status: read.status }));
    return new Response(read.status === 413 ? "payload too large" : read.status === 408 ? "request timeout" : "bad request", {
      status: read.status,
    });
  }
  // A Meta assina este webhook com o Instagram App Secret (confirmado com webhook real). B10g: conferida nos bytes
  // recebidos; só depois o corpo é decodificado para o JSON
  if (!await verifyMetaSignature(read.bytes, signature, deps.appSecret)) {
    console.warn(JSON.stringify({
      msg: "mw-ig-webhook: assinatura inválida",
      bodyLength: read.bytes.length,
      hasSignatureHeader: true,
    }));
    return new Response("invalid signature", { status: 401 });
  }
  const rawBody = new TextDecoder().decode(read.bytes);

  const requestId = crypto.randomUUID();
  let body: unknown;
  try {
    body = JSON.parse(rawBody);
  } catch {
    console.warn(JSON.stringify({ msg: "mw-ig-webhook: JSON inválido", requestId, bodyLength: rawBody.length }));
    return new Response("ok", { status: 200 });
  }

  // B10a: 200 só com o evento gravado. Gravação do evento não confirmada: 503 e a Meta reenvia (o unique
  // (provider, event_id) evita duplicar). Evento gravado e falha depois (job ou acordar): 200, porque a varredura de
  // órfãos (sweep_orphan_webhook_events) cria o job; nunca 500 por erro de processamento.
  let events: Awaited<ReturnType<typeof extractIgEvents>>;
  try {
    events = await extractIgEvents(body);
  } catch (err) {
    console.error(JSON.stringify({ msg: "mw-ig-webhook: erro", requestId, etapa: "ler eventos", codigo: errorCode(err) }));
    return new Response("ok", { status: 200 });
  }
  if (events.length === 0) {
    console.log(JSON.stringify({ msg: "mw-ig-webhook: gravado", requestId, eventos: 0, novos: 0, jobs: 0 }));
    return new Response("ok", { status: 200 });
  }

  // B10g: 10 s no total para as duas gravações; o job usa o que sobrar do evento
  const persistDeadline = Date.now() + PERSIST_BUDGET_MS;

  // B42c: só o evento de conta viva é gravado; sem resposta da leitura, grava tudo
  let descartados = 0;
  if (deps.liveEntries) {
    try {
      const entryIds = [...new Set(events.map((e) => e.payload.entry_id))];
      const { data, error } = await withinBudget(persistDeadline, (signal) =>
        (deps.liveEntries as NonNullable<WebhookDeps["liveEntries"]>)(entryIds, signal));
      if (error) throw error;
      const live = new Set(data ?? []);
      const kept = events.filter((e) => live.has(e.payload.entry_id));
      descartados = events.length - kept.length;
      events = kept;
    } catch (err) {
      console.warn(JSON.stringify({ msg: "mw-ig-webhook: conta não conferida, grava tudo", requestId, codigo: codeOf(err) }));
    }
    if (events.length === 0) {
      console.log(JSON.stringify({ msg: "mw-ig-webhook: gravado", requestId, eventos: 0, novos: 0, jobs: 0, descartados }));
      return new Response("ok", { status: 200 });
    }
  }
  let newIds: number[];
  try {
    const { data: inserted, error } = await withinBudget(persistDeadline, (signal) =>
      deps.insertEvents(
        events.map((e) => ({ provider: "instagram", event_id: e.event_id, payload: e.payload })),
        signal,
      ));
    if (error) throw error;
    newIds = (inserted ?? []).map((row) => row.id);
  } catch (err) {
    console.error(JSON.stringify({ msg: "mw-ig-webhook: erro de banco", requestId, etapa: "gravar evento", codigo: codeOf(err) }));
    return new Response("service unavailable", { status: 503 });
  }

  // B10g2: evento que já estava gravado (a confirmação da 1ª gravação se perdeu e a Meta reenviou) ganha o job agora,
  // pela mesma dedupe_key, sem esperar a varredura; sem tempo ou com erro na leitura, vale o de antes (200 e a
  // varredura cobre)
  let ids = newIds;
  if (newIds.length < events.length) {
    try {
      const { data, error } = await withinBudget(persistDeadline, (signal) =>
        deps.selectEventIds(events.map((e) => e.event_id), signal));
      if (error) throw error;
      ids = [...new Set([...newIds, ...(data ?? []).map((row) => row.id)])];
    } catch (err) {
      console.error(JSON.stringify({ msg: "mw-ig-webhook: erro de banco", requestId, etapa: "ler eventos gravados", codigo: codeOf(err) }));
    }
  }

  let jobs = 0;
  if (ids.length > 0) {
    try {
      const { data, error } = await withinBudget(persistDeadline, (signal) =>
        deps.insertJobs(
          ids.map((id) => ({
            kind: "process_event",
            payload: { webhook_event_id: id },
            dedupe_key: `process_event:${id}`,
          })),
          signal,
        ));
      if (error) throw error;
      jobs = (data ?? []).length;
    } catch (err) {
      console.error(JSON.stringify({ msg: "mw-ig-webhook: erro de banco", requestId, etapa: "gravar job", codigo: codeOf(err) }));
    }
  }
  console.log(JSON.stringify({ msg: "mw-ig-webhook: gravado", requestId, eventos: events.length, novos: newIds.length, jobs, descartados }));
  // job novo: acorda o worker sem esperar o cron; a resposta não depende disso
  if (jobs > 0) deps.waitUntil(wakeWorker(requestId, deps.wake));
  return new Response("ok", { status: 200 });
}

// falha só vai para o log; o cron pega os jobs no minuto seguinte
async function wakeWorker(requestId: string, wake: WebhookDeps["wake"]): Promise<void> {
  try {
    const res = await wake();
    await res.body?.cancel();
    if (!res.ok) console.warn(JSON.stringify({ msg: "mw-ig-webhook: acordar worker falhou", requestId, status: res.status }));
  } catch (err) {
    console.warn(JSON.stringify({ msg: "mw-ig-webhook: acordar worker falhou", requestId, etapa: "acordar worker", codigo: errorCode(err) }));
  }
}
