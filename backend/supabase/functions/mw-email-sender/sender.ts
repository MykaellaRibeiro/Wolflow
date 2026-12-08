// Envio das campanhas de e-mail (B5.4b; desenho §3.3), com banco e Resend injetados para teste. Chamada só pelo cron
// mw-email-sender (1 min) com x-mw-cron-secret; deploy com --no-verify-jwt.
// - Corpo lido até o fim pelo readBody (1 MB, prazo absoluto de 60 s desde a entrada, 408) e ignorado.
// - Sem MW_FRONT_PUBLIC_URL (origem https), sem a URL da mw-email-unsubscribe ou sem a chave do Resend: não faz nada.
// - Uma execução por vez: email_sender_lease (60 s, renovado a cada rodada), solto no fim; ocupado: só o resumo.
// - Orçamento de 45 s: a cada rodada, email_sender_next (uma campanha por workspace, no rodízio) e, para cada uma,
//   email_campaign_start (start) ou email_campaign_claim_batch (claim). O banco decide gate, domínio, teto do dia,
//   bloqueio, consentimento e marca da L.19; gate closed ou test recusado: nada sai.
// - Lote (claimed ou retry): e-mails montados pelo message.ts, POST /emails/batch com a Idempotency-Key do lote, até 4
//   chamadas por segundo, e o resultado no email_campaign_batch_result com o sha256 do corpo enviado:
//   2xx com um id por e-mail → sent; 429 → rate_limited (para a execução); rede, timeout, 5xx, 409 (concorrente ou
//   corpo diferente na mesma chave) ou 2xx fora da forma → transient (o banco espera 1, 2, 4 e 8 min e vira unknown
//   depois de 5 tentativas ou 24 h); 401 ou chave restrita/suspensa → nada é gravado e a execução para (o lote não é
//   queimado; volta pelo claim depois de 2 min); 400 ou 422 validation_error (B30: o lote é validado no modo strict,
//   o padrão do Resend, e um endereço recusado recusa o lote todo; nada sai) → email_campaign_batch_rejected com as
//   posições dos destinatários cujo e-mail aparece na mensagem (sem nenhum, o banco devolve todos para a fila um a
//   um; os apontados ficam failed com o motivo); outro 4xx → failed. Lote grande demais para a memória da Edge:
//   failed (lote_grande), sem chamar o Resend. O claim (B5.4b2) já corta o lote pelo tamanho, com pelo menos 1: só um
//   e-mail sozinho acima do teto chega aqui, e só o lote dele vira failed.
// - empty: email_campaign_finish. Nenhum retry na chamada HTTP.
// - Log e resposta só com contagens, ids e códigos por lista permitida: nunca e-mail, nome, assunto, token, URL de
//   descadastro, corpo do Resend nem a chave. Exceção (B30, diagnóstico): no lote recusado com validation_error, a
//   mensagem do Resend vai para o log com todo e-mail trocado por <e-mail> e no máximo 300 caracteres.
import { BODY_DEADLINE_MS, errorInfo, json, readBody } from "../_shared/http.ts";
import { errorName, type ResendResponse } from "../mw-email-domain/resend.ts";
import { type Batch, buildEmails, estimatedBytes, type Links, parseBatch } from "./message.ts";
import type { SendBatch } from "./resend-batch.ts";

export type RpcResult = { data: unknown; error: unknown };
export type Config = {
  budgetMs: number;
  // tempo que precisa sobrar para começar mais uma campanha (uma chamada ao Resend tem timeout de 10 s)
  reserveMs: number;
  leaseSeconds: number;
  minGapMs: number;
  nextLimit: number;
  maxRounds: number;
  maxBatchBytes: number;
};
export type Deps = {
  cronSecret: string;
  frontUrl: string;
  unsubscribeUrl: string;
  hasResendKey: boolean;
  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult>;
  sendBatch: SendBatch;
  log(level: "log" | "error", entry: Record<string, unknown>): void;
  now(): number;
  sleep(ms: number): Promise<void>;
  config?: Partial<Config>;
};
export type Summary = {
  requestId: string;
  ocupado: boolean;
  iniciadas: number;
  lotes: number;
  enviados: number;
  rate_limited: number;
  transientes: number;
  falhas: number;
  // B30: lotes recusados com validation_error
  recusados: number;
  fechadas: number;
  gate_closed: number;
  gate_test_recusado: number;
  chamadas_resend: number;
  erros: number;
  duracao_ms: number;
};
type Item = { campaignId: string; action: "start" | "claim"; workspace: string };
type Step = { progress: boolean; stop?: boolean };
type Ctx = { deps: Deps; cfg: Config; s: Summary; links: Links; send: SendBatch };
type Outcome =
  | { outcome: "sent"; ids: string[] }
  | { outcome: "rate_limited" | "transient" | "failed"; code: string }
  | { outcome: "rejected"; code: string }
  | { outcome: "stop"; code: string };

export const DEFAULT_CONFIG: Config = {
  budgetMs: 45_000,
  reserveMs: 12_000,
  leaseSeconds: 60,
  // 4 chamadas por segundo (desenho §3.3)
  minGapMs: 250,
  nextLimit: 10,
  maxRounds: 50,
  // 25 MB de corpo, o mesmo teto do claim da B5.4b2 (que já corta o lote por tamanho); aqui é a última barreira. O
  // limite real do Resend para o lote é medido na B5.4e
  maxBatchBytes: 25_000_000,
};
export const MSG = {
  slow: "A requisição demorou demais.",
  tooLarge: "A requisição passa de 1 MB.",
  invalid: "Requisição inválida.",
};
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const KEY_ERRORS = ["missing_api_key", "restricted_api_key", "suspended_api_key"];
const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const deadlineAt = deps.now() + BODY_DEADLINE_MS;
    if (req.method !== "POST") return json({ erro: "method" }, 405, { Allow: "POST" });
    const body = await readBody(req, Math.max(0, deadlineAt - deps.now()));
    if (body.status === 408) return json({ error: MSG.slow }, 408, {});
    if (body.status === 413) return json({ error: MSG.tooLarge }, 413, {});
    if (body.status === 400) return json({ error: MSG.invalid }, 400, {});
    if (!deps.cronSecret || !(await secretMatches(req.headers.get("x-mw-cron-secret") ?? "", deps.cronSecret))) {
      return json({ erro: "unauthorized" }, 401, {});
    }
    const requestId = crypto.randomUUID();
    const links = linksOf(deps);
    if (!links || !deps.hasResendKey) {
      deps.log("error", { msg: "mw-email-sender: configuração ausente", requestId, codigo: "config" });
      return json({ requestId, erro: "config" }, 500, {});
    }
    const { summary, error } = await runSender(requestId, deps, links);
    if (error) {
      deps.log("error", { msg: "mw-email-sender: erro", ...summary, ...errorInfo(error) });
      return json({ ...summary, erro: "failed" }, 500, {});
    }
    deps.log("log", { msg: "mw-email-sender: resumo", ...summary });
    return json(summary, 200, {});
  };
}

// origem https canônica do front e a URL https da mw-email-unsubscribe; senão null
function linksOf(deps: Deps): Links | null {
  try {
    const front = new URL(deps.frontUrl);
    const unsub = new URL(deps.unsubscribeUrl);
    if (front.protocol !== "https:" || front.origin !== deps.frontUrl) return null;
    if (unsub.protocol !== "https:" || unsub.search || unsub.hash || unsub.href !== deps.unsubscribeUrl) return null;
    if (!unsub.pathname.endsWith("/functions/v1/mw-email-unsubscribe")) return null;
    return { front: deps.frontUrl, unsubscribe: deps.unsubscribeUrl };
  } catch {
    return null;
  }
}

export async function runSender(requestId: string, deps: Deps, links: Links): Promise<{ summary: Summary; error: unknown }> {
  const cfg = { ...DEFAULT_CONFIG, ...deps.config };
  const started = deps.now();
  const s: Summary = {
    requestId,
    ocupado: false,
    iniciadas: 0,
    lotes: 0,
    enviados: 0,
    rate_limited: 0,
    transientes: 0,
    falhas: 0,
    recusados: 0,
    fechadas: 0,
    gate_closed: 0,
    gate_test_recusado: 0,
    chamadas_resend: 0,
    erros: 0,
    duracao_ms: 0,
  };
  const ctx: Ctx = { deps, cfg, s, links, send: paced(deps.sendBatch, deps.now, deps.sleep, cfg.minGapMs) };
  const left = () => started + cfg.budgetMs - deps.now();
  const lease = () => call(deps, "email_sender_lease", { p_owner: requestId, p_seconds: cfg.leaseSeconds });

  let error: unknown = null;
  try {
    if ((await lease()) !== true) {
      s.ocupado = true;
      s.duracao_ms = deps.now() - started;
      return { summary: s, error: null };
    }
  } catch (err) {
    s.duracao_ms = deps.now() - started;
    return { summary: s, error: err };
  }
  try {
    let stop = false;
    for (let round = 0; !stop && round < cfg.maxRounds && left() > cfg.reserveMs; round++) {
      // renova o lease a cada rodada; perdido (outra execução pegou depois de vencer): para
      if (round > 0 && (await lease()) !== true) break;
      const items = parseNext(await call(deps, "email_sender_next", { p_limit: cfg.nextLimit }));
      if (items.length === 0) break;
      let progress = false;
      for (const item of items) {
        if (stop || left() <= cfg.reserveMs) break;
        try {
          const step = await runItem(ctx, item, requestId);
          progress ||= step.progress;
          if (step.stop) stop = true;
        } catch (err) {
          s.erros++;
          deps.log("error", { msg: "mw-email-sender: campanha", requestId, campaign_id: item.campaignId, ...errorInfo(err) });
        }
      }
      if (!progress) break;
    }
  } catch (err) {
    error = err;
  } finally {
    try {
      await call(deps, "email_sender_release", { p_owner: requestId });
    } catch (err) {
      deps.log("error", { msg: "mw-email-sender: release falhou", requestId, ...errorInfo(err) });
    }
  }
  s.duracao_ms = deps.now() - started;
  return { summary: s, error };
}

async function runItem(ctx: Ctx, item: Item, requestId: string): Promise<Step> {
  const { deps, s } = ctx;
  if (item.action === "start") {
    const r = await call(deps, "email_campaign_start", { p_campaign_id: item.campaignId });
    if (isObj(r) && r.started === true) {
      s.iniciadas++;
      return { progress: true };
    }
    return { progress: false };
  }
  const claimed = await call(deps, "email_campaign_claim_batch", { p_campaign_id: item.campaignId });
  const status = isObj(claimed) ? claimed.status : null;
  if (status === "claimed" || status === "retry") return await sendBatch(ctx, item, claimed, requestId);
  if (status === "empty") {
    const f = await call(deps, "email_campaign_finish", { p_campaign_id: item.campaignId });
    if (isObj(f) && f.finished === true) {
      s.fechadas++;
      return { progress: true };
    }
    return { progress: false };
  }
  if (status === "skipped_only") return { progress: true };
  if (status === "gate_closed") s.gate_closed++;
  if (status === "gate_test_refused") s.gate_test_recusado++;
  // wait, paused, gone, gate: nada a fazer agora
  return { progress: false };
}

async function sendBatch(ctx: Ctx, item: Item, data: unknown, requestId: string): Promise<Step> {
  const { deps, cfg, s } = ctx;
  const batch = parseBatch(data, item.campaignId);
  if (!batch) throw new Error("lote fora do formato");
  const base = { msg: "mw-email-sender: lote", requestId, campaign_id: batch.campaignId, batch_no: batch.batchNo };

  let body: string;
  let outcome: Outcome;
  let message = "";
  if (estimatedBytes(batch) > cfg.maxBatchBytes) {
    // nada é montado nem enviado; o sha256 vai de um corpo fixo do lote (o banco exige o formato)
    body = `lote_grande:${batch.key}`;
    outcome = { outcome: "failed", code: "lote_grande" };
  } else {
    body = JSON.stringify(buildEmails(batch, item.workspace, ctx.links));
    s.chamadas_resend++;
    const res = await ctx.send(batch.key, body);
    outcome = classify(res, batch.recipients.length);
    message = resendMessage(res.body);
  }
  if (outcome.outcome === "stop") {
    s.erros++;
    deps.log("error", { ...base, resultado: "chave_recusada", codigo: outcome.code });
    return { progress: false, stop: true };
  }
  if (outcome.outcome === "rejected") {
    // B30: nada saiu; o banco divide o lote (apontados failed, os outros de volta à fila)
    // auditoria 15/11: o remetente e o reply_to são campo da campanha, não endereço de destinatário
    const positions = pointed(message, batch.recipients, [`${batch.from.local}@${batch.from.domain}`, batch.replyTo]);
    const r = await call(deps, "email_campaign_batch_rejected", {
      p_campaign_id: batch.campaignId,
      p_batch_no: batch.batchNo,
      p_idempotency_key: batch.key,
      p_payload_sha256: await sha256Hex(body),
      p_positions: positions,
    });
    s.recusados++;
    deps.log("error", {
      ...base,
      resultado: "rejected",
      codigo: outcome.code,
      apontados: positions.length,
      estado: isObj(r) && typeof r.state === "string" ? r.state : null,
      resend_mensagem: redactEmails(message),
    });
    return { progress: true };
  }
  await result(ctx, batch, await sha256Hex(body), outcome);
  if (outcome.outcome === "sent") {
    s.lotes++;
    s.enviados += batch.recipients.length;
    return { progress: true };
  }
  deps.log("error", { ...base, resultado: outcome.outcome, codigo: outcome.code });
  if (outcome.outcome === "rate_limited") {
    s.rate_limited++;
    return { progress: true, stop: true };
  }
  if (outcome.outcome === "transient") s.transientes++;
  else s.falhas++;
  return { progress: true };
}

async function result(
  ctx: Ctx,
  batch: Batch,
  sha: string,
  o: Exclude<Outcome, { outcome: "stop" | "rejected" }>,
): Promise<void> {
  await call(ctx.deps, "email_campaign_batch_result", {
    p_campaign_id: batch.campaignId,
    p_batch_no: batch.batchNo,
    p_idempotency_key: batch.key,
    p_payload_sha256: sha,
    p_outcome: o.outcome,
    p_resend_ids: o.outcome === "sent" ? o.ids : null,
    p_error_code: o.outcome === "sent" ? null : o.code,
  });
}

// resposta do Resend → resultado do lote; o código vem só de lista permitida (errorName) ou de literal
export function classify(res: ResendResponse, n: number): Outcome {
  const status = res.status;
  if (status === null) return { outcome: "transient", code: "rede" };
  if (status >= 200 && status < 300) {
    const data = isObj(res.body) ? res.body.data : null;
    if (Array.isArray(data) && data.length === n) {
      const ids = data.map((d) => (isObj(d) && typeof d.id === "string" && d.id.length >= 1 && d.id.length <= 100 ? d.id : null));
      if (ids.every((id) => id !== null)) return { outcome: "sent", ids: ids as string[] };
    }
    return { outcome: "transient", code: "resposta_invalida" };
  }
  const name = errorName(res.body);
  if (status === 429) return { outcome: "rate_limited", code: name ?? "http_429" };
  if (status === 409 || status >= 500) return { outcome: "transient", code: name ?? `http_${status}` };
  if (status === 401 || (name !== null && KEY_ERRORS.includes(name))) return { outcome: "stop", code: name ?? "http_401" };
  // B30: recusa de campo (o 403 validation_error é do domínio de teste, não de um endereço: segue failed)
  if ((status === 400 || status === 422) && name === "validation_error") return { outcome: "rejected", code: name };
  if (status >= 400 && status < 500) return { outcome: "failed", code: name ?? `http_${status}` };
  return { outcome: "transient", code: `http_${status}` };
}

// texto da mensagem do Resend ({ statusCode, name, message }); fora da forma, vazio. Nunca vai cru para o log
function resendMessage(body: unknown): string {
  const message = isObj(body) ? body.message : undefined;
  return typeof message === "string" ? message : "";
}

// posições dos destinatários cujo e-mail aparece inteiro na mensagem (sem maiúsculas; não vale como pedaço de outro).
// Auditoria 15/11: destinatário com o mesmo e-mail de um endereço da campanha (from ou reply_to) nunca é apontado: a
// mensagem que cita esse endereço fala do campo da campanha
export function pointed(
  message: string,
  recipients: { position: number; email: string }[],
  campaign: (string | null)[] = [],
): number[] {
  const text = message.toLowerCase();
  const own = new Set(campaign.flatMap((e) => (e ? [e.toLowerCase()] : [])));
  return recipients.filter((r) => {
    if (own.has(r.email.toLowerCase())) return false;
    const email = r.email.toLowerCase().replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    return new RegExp(`(^|[^a-z0-9._%+-])${email}(?![a-z0-9-]|\\.[a-z0-9])`).test(text);
  }).map((r) => r.position);
}

// a mensagem para o log: todo e-mail vira <e-mail>, espaços juntos, no máximo 300 caracteres
export function redactEmails(message: string): string {
  return message.replace(/[^\s<>()[\]{},;:"`]+@[^\s<>()[\]{},;:"`]+/g, "<e-mail>").replace(/\s+/g, " ").trim()
    .slice(0, 300);
}

function parseNext(data: unknown): Item[] {
  if (!Array.isArray(data)) throw new Error("email_sender_next fora do formato");
  return data.map((d) => {
    if (!isObj(d) || typeof d.campaign_id !== "string" || !UUID_RE.test(d.campaign_id)) {
      throw new Error("email_sender_next fora do formato");
    }
    if ((d.action !== "start" && d.action !== "claim") || typeof d.workspace_name !== "string" || !d.workspace_name) {
      throw new Error("email_sender_next fora do formato");
    }
    return { campaignId: d.campaign_id, action: d.action, workspace: d.workspace_name };
  });
}

async function call(deps: Deps, fn: string, args: Record<string, unknown>): Promise<unknown> {
  const r = await deps.rpc(fn, args);
  if (r.error) throw r.error;
  return r.data;
}

// no máximo uma chamada a cada minGapMs (4 por segundo com 250 ms)
export function paced(send: SendBatch, now: () => number, sleep: (ms: number) => Promise<void>, minGapMs: number): SendBatch {
  let last = -Infinity;
  return async (key, body) => {
    const wait = last + minGapMs - now();
    if (wait > 0) await sleep(wait);
    last = now();
    return await send(key, body);
  };
}

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

// comparação em tempo constante pelo sha256 dos dois lados
export async function secretMatches(given: string, expected: string): Promise<boolean> {
  const enc = new TextEncoder();
  const [a, b] = await Promise.all([given, expected].map(async (x) => new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(x)))));
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}
