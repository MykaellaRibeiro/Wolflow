// Importação do Figma por link (B4), com banco, Figma, download e relógio injetados para teste. Duas entradas, como a
// mw-flow-ai:
// - cron mw-email-figma (10 s, header x-mw-cron-secret): até CLAIM_LIMIT jobs figma_import pela claim_jobs, e a faxina
//   dos pedidos sem job vivo (fail_orphan_figma_imports);
// - chamada direta do front logo depois do pedido (JWT de admin ou editor do workspace DO PEDIDO, lido pelo RLS do
//   usuário, nunca do corpo): só o job daquele pedido pela claim_figma_import.
// Cada job: o pedido vai para running (só de pending ou running); lê o frame na API do Figma (só a chave e o nó que a
// RPC validou); converte pela convenção (convert.ts); exporta as imagens (B26d: JPG só com fundo opaco, senão PNG; até
// 1200 px de largura; a que passa de 1 MB vem de novo menor, até 1x; a camada que o Figma não desenha fica de fora com
// aviso), baixa cada uma pelo safeFetch
// (só dos hosts aceitos, até 1 MB), confere o tipo pelos bytes e grava em email_assets pela reserva, o upload e a marca
// (ator = quem pediu; dedupe por sha256); monta o modelo pelo MESMO caminho do editor (build.ts: MJML, limpeza de XSS,
// variáveis e texto) e finish_figma_import salva e marca done numa transação (repetir não duplica).
// Prazo absoluto de BUDGET_MS desde a entrada; cada chamada externa até o seu teto e nunca além do saldo. Repete pela
// fila (até 5) só em 429, 5xx, rede, prazo, falha passageira do banco ou do Storage; o resto vira failed na hora, com o
// texto da lista MESSAGES. Log só com requestId, job_id, import_id, etapa e código: nunca o token, o link, a chave do
// arquivo, os textos ou as URLs do Figma.
import { corsHeaders, errorCode, isObj, json, readJson } from "../_shared/http.ts";
import type { SafeFetchResult } from "../_shared/safe-fetch.ts";
import { buildTemplate, BUILD_MSG, type CustomField, sniffImage } from "../mw-email-template/build.ts";
import { convertFrame, type FigmaNode, withImages } from "./convert.ts";
import { type ExportItem, exportPlan } from "./export-plan.ts";
import type { FigmaClient, FigmaCode, RateInfo } from "./figma.ts";

export const BUDGET_MS = 55_000;
// cada chamada ao Figma e cada download: até 15 s, nunca além do saldo
export const STEP_MS = 15_000;
// guardado para fechar o job (pedido failed e finish_job)
export const FINISH_RESERVE_MS = 5_000;
// abaixo disto de saldo, a leitura do frame não começa (o job volta para a fila)
export const MIN_START_MS = 20_000;
// B4f2: janela da escala 2, nunca mais que metade do saldo útil (a escala 1 fica com a outra metade, no mínimo).
// B4f3 (meta de 30 s do 02-TRD, decisão do tech lead): a janela cai de 20 s para 8 s, e a escala 2 só começa se a
// leitura do frame terminou em até SCALE2_START_MS desde a entrada; senão, direto à escala 1, como a B4
export const SCALE2_MS = 8_000;
export const SCALE2_START_MS = 10_000;
export const MAX_IMAGE_BYTES = 1_048_576;
export const CLAIM_LIMIT = 2;
const PARALLEL = 6;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// motivos legíveis da falha (lista fechada; nunca texto do Figma). 03-FLUXO §9 e decisões da dona de 23/10
export const MESSAGES = {
  frameType: "O link precisa apontar para um frame, não para um grupo ou seção.",
  width: "O frame precisa ter entre 480 e 800 px de largura.",
  forbidden: "A conta da Wolf não tem acesso a este arquivo. Compartilhe o arquivo e tente de novo.",
  notFound: "Arquivo ou frame não encontrado. Confira o link.",
  tooManyImages: "O frame tem mais de 40 imagens.",
  // auditoria 15/11: o teto de camadas (convert.ts, MAX_NODES), contado antes de converter
  tooManyNodes: "O frame tem camadas demais (mais de 5.000). Divida o frame ou junte camadas no Figma e tente de novo.",
  imageSize: "Uma imagem do frame passa de 1 MB. Reduza no Figma e tente de novo.",
  images: "Não foi possível baixar as imagens do frame. Tente de novo.",
  // B26g: o texto vai com o tempo (FIGMA_LIMIT); esta é a forma sem o tempo
  figmaLimit: "O Figma limitou o acesso desta conta (assento de visualização). Peça um assento Dev ou Full para a conta do token, ou tente de novo mais tarde.",
  quota: "O limite de 200 MB de imagens deste workspace foi atingido.",
  role: "Só admin e editor podem editar modelos de e-mail.",
  tooBig: "O frame gera um modelo grande demais para o editor.",
  refused: "O frame gera um modelo que o editor não aceita.",
  // o mesmo texto da fail_orphan_figma_imports (20261229120000)
  generic: "Não foi possível importar agora. Tente de novo em alguns minutos.",
} as const;
export type MessageKey = keyof typeof MESSAGES;
// B26g (15/11): o Figma limita a conta do token: o assento de visualização ou colaboração (limite "low") tem poucas
// chamadas por mês, e esperar a fila só gasta o que sobra. Com o tipo low, a importação falha na hora com o motivo e o
// tempo legível. Auditoria 15/11: outro tipo (high) com espera acima de LIMIT_WAIT_S não falha nem gasta tentativa: o
// job é reagendado para depois do Retry-After (reschedule_job) e o pedido continua running, com o texto FIGMA_WAIT no
// error_message (o front já mostra o error_message do pedido; o finish_figma_import apaga no done). Até LIMIT_WAIT_S,
// ou sem espera, repete pela fila como antes. B37 (reconferência da [C], 16/11): de 300 para 30 s; de 31 a 300 s a
// fila voltava antes do Retry-After e gastava tentativa
export const LIMIT_WAIT_S = 30;
export const FIGMA_WAIT = (tempo: string) =>
  `O Figma pediu uma pausa nas chamadas desta conta. A importação tenta de novo sozinha em ${tempo}.`;
export const FIGMA_LIMIT = (tempo: string | null) =>
  "O Figma limitou o acesso desta conta (assento de visualização). Peça um assento Dev ou Full para a conta do token, " +
  `ou tente de novo ${tempo ? `em ${tempo}` : "mais tarde"}.`;
// segundos → "N minutos", "N horas" ou "N dias" (para cima); null sem espera
export function waitText(seconds: number | null): string | null {
  if (seconds === null || !Number.isFinite(seconds) || seconds <= 0) return null;
  const unit = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;
  if (seconds < 3600) return unit(Math.ceil(seconds / 60), "minuto", "minutos");
  if (seconds < 86400) return unit(Math.ceil(seconds / 3600), "hora", "horas");
  return unit(Math.ceil(seconds / 86400), "dia", "dias");
}
// B26d (decisão de 14/11): a falha de uma imagem diz a camada (até 40 caracteres, export-plan.ts) e o motivo. O nome vai
// só para o pedido (a tela); o log continua só com o código
export const IMAGE_MESSAGES = {
  size: (n: string) => `A imagem '${n}' passou de 1 MB mesmo comprimida.`,
  type: (n: string) => `A imagem '${n}' não veio num formato aceito (PNG, JPG ou GIF).`,
  host: (n: string) => `A imagem '${n}' veio de um endereço não aceito.`,
};
// B26d (decisão de 14/11): a camada sem imagem no Figma (URL nula em todas as escalas) sai do modelo e entra no aviso
export const MOTIVO_SEM_IMAGEM = "sem imagem no Figma (camada vazia ou invisível), ficou de fora";

export type DbError = { code?: string; message?: string };
export type RpcResult = { data: unknown; error: DbError | null };
export type Job = {
  id: number;
  workspace_id: string;
  payload: unknown;
  claim_token: string;
  attempts: number;
  max_attempts: number;
  // o da tentativa anterior ("falha: <código>"), quando houve
  last_error?: string | null;
};
export type ImportRow = {
  id: string;
  workspace_id: string;
  file_key: string;
  node_id: string;
  status: string;
  created_by: string | null;
};
// service_role: sempre filtrado pelo workspace do job
export type ServiceDb = {
  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult>;
  // pedido → running (só de pending ou running); null se não existe ou já terminou
  importToRunning(importId: string, workspaceId: string): Promise<ImportRow | null>;
  importFailed(importId: string, workspaceId: string, message: string): Promise<void>;
  // auditoria 15/11: o pedido running ganha o texto da espera (não muda o status)
  importWaiting(importId: string, workspaceId: string, message: string): Promise<void>;
  customFields(workspaceId: string, keys: string[]): Promise<CustomField[]>;
  upload(path: string, bytes: Uint8Array, contentType: string): Promise<{ error: unknown }>;
  // B4f3: devolve ao job já done o last_error da tentativa anterior (o finish_job com p_ok apaga)
  keepJobError(jobId: number, workspaceId: string, lastError: string): Promise<void>;
};
// cliente do usuário (chave anon + JWT): RLS e auth.uid() valem
export type UserDb = {
  userId(): Promise<string | null>;
  importWorkspace(importId: string): Promise<string | null>;
  canEdit(workspaceId: string): Promise<boolean>;
};
export type Deps = {
  cronSecret: string;
  hasFigmaToken: boolean;
  // URL pública do bucket mw-email-assets com a barra final
  assetBase: string;
  service: ServiceDb;
  forUser(jwt: string): UserDb;
  figma: FigmaClient;
  // download sem SSRF (safeFetch), até 1 MB
  download(url: string, ms: number): Promise<SafeFetchResult>;
  log(entry: Record<string, unknown>): void;
  now(): number;
  workNow?: () => number;
};
type Outcome = "done" | "failed" | "retry" | "skipped";
// image: qual das IMAGE_MESSAGES vale para a falha final desta imagem
type Step = { ok: true; url: string } | { ok: false; key: MessageKey | null; code: string; image?: keyof typeof IMAGE_MESSAGES };

// Passageiros (repete pela fila): concorrência e cancelamento (40001, 40P01, 57014), conexão (53300, 53400, classe 08),
// PostgREST (PGRST000 a PGRST003), HTTP 5xx, rede e abort (sem SQLSTATE). O resto é permanente (a mesma regra da B6)
const TRANSIENT_CODES = ["40001", "40P01", "57014", "53300", "53400", "AbortError", "TimeoutError", "TypeError"];
export function isTransientDb(err: unknown): boolean {
  const code = errorCode(err);
  if (TRANSIENT_CODES.includes(code) || /^http_5[0-9]{2}$/.test(code) || /^PGRST00[0-3]$/.test(code)) return true;
  if (code.startsWith("http_")) return false;
  const raw = isObj(err) ? err.code : undefined;
  if (typeof raw === "string" && /^08[0-9A-Z]{3}$/.test(raw)) return true;
  return raw === undefined || raw === null || raw === "" || raw === "20";
}

const FIGMA_FINAL: Partial<Record<FigmaCode, MessageKey>> = {
  forbidden: "forbidden",
  not_found: "notFound",
  too_large: "tooBig",
  invalid: "generic",
};
const CONVERT_FINAL: Record<"frame_type" | "width" | "too_many_images" | "too_many_nodes", MessageKey> = {
  frame_type: "frameType",
  width: "width",
  too_many_images: "tooManyImages",
  too_many_nodes: "tooManyNodes",
};

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const deadline = deps.now() + BUDGET_MS;
    const cors = corsHeaders(req.headers.get("origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: "Método não permitido." }, 405, cors);
    const requestId = crypto.randomUUID();
    try {
      const given = req.headers.get("x-mw-cron-secret");
      if (given !== null) {
        if (!deps.cronSecret || !(await secretMatches(given, deps.cronSecret))) {
          return new Response("unauthorized", { status: 401 });
        }
        const body = await readJson(req, Math.max(0, deadline - deps.now()));
        if (body.status === 408) return json({ error: "A requisição demorou demais." }, 408, cors);
        return Response.json(await runCron(deps, requestId, deadline));
      }
      return await direct(deps, req, requestId, cors, deadline);
    } catch (err) {
      deps.log({ msg: "mw-email-figma: erro", requestId, codigo: errorCode(err) });
      return json({ error: MESSAGES.generic }, 500, cors);
    }
  };
}

async function runCron(deps: Deps, requestId: string, deadline: number): Promise<Record<string, number>> {
  const { data, error } = await deps.service.rpc("claim_jobs", {
    p_kinds: ["figma_import"],
    p_limit: CLAIM_LIMIT,
    p_per_workspace: 1,
  });
  if (error) throw error;
  const jobs = (Array.isArray(data) ? data : []) as Job[];
  const [, ...outcomes] = await Promise.all([
    failOrphans(deps, requestId),
    ...jobs.map((job) => processJob(deps, job, requestId, deadline)),
  ]);
  const count = (o: Outcome) => outcomes.filter((x) => x === o).length;
  return { pegos: jobs.length, feitos: count("done"), falhas: count("failed"), retentar: count("retry") };
}

// pedido pending ou running cujo job está dead ou não existe: failed com o texto genérico; nunca lança
async function failOrphans(deps: Deps, requestId: string): Promise<void> {
  try {
    const { data, error } = await deps.service.rpc("fail_orphan_figma_imports", {});
    if (error) throw error;
    if (typeof data === "number" && data > 0) deps.log({ msg: "mw-email-figma: pedidos sem job", requestId, pedidos: data });
  } catch (err) {
    deps.log({ msg: "mw-email-figma: pedidos sem job", requestId, codigo: errorCode(err) });
  }
}

async function direct(
  deps: Deps,
  req: Request,
  requestId: string,
  cors: Record<string, string>,
  deadline: number,
): Promise<Response> {
  const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!jwt) return json({ error: "Faça login para continuar." }, 401, cors);
  const user = deps.forUser(jwt);
  if (!(await user.userId())) return json({ error: "Faça login para continuar." }, 401, cors);
  const body = await readJson(req, Math.max(0, deadline - deps.now()));
  if (body.status === 413) return json({ error: "A requisição passou do tamanho máximo de 1 MB." }, 413, cors);
  if (body.status === 408) return json({ error: "A requisição demorou demais." }, 408, cors);
  const input = body.status === 200 && isObj(body.value) ? body.value : null;
  const importId = input && typeof input.import_id === "string" && UUID_RE.test(input.import_id) ? input.import_id : null;
  if (!importId) return json({ error: "Requisição inválida." }, 400, cors);
  // o workspace vem do pedido gravado (RLS do usuário), nunca do corpo
  const workspaceId = await user.importWorkspace(importId);
  if (!workspaceId) return json({ error: "Importação não encontrada." }, 404, cors);
  if (!(await user.canEdit(workspaceId))) return json({ error: MESSAGES.role }, 403, cors);
  const { data, error } = await deps.service.rpc("claim_figma_import", { p_import_id: importId });
  if (error) throw error;
  const job = (Array.isArray(data) ? data[0] : null) as Job | null;
  // sem job pegável (o cron já pegou, ou espera a próxima tentativa): o front acompanha pelo pedido
  if (!job) return json({ import_id: importId, processado: false }, 202, cors);
  const resultado = await processJob(deps, job, requestId, deadline);
  return json({ import_id: importId, processado: true, resultado }, 200, cors);
}

const sha256Hex = async (bytes: Uint8Array) =>
  [...new Uint8Array(await crypto.subtle.digest("SHA-256", new Uint8Array(bytes)))].map((b) => b.toString(16).padStart(2, "0")).join("");

// uma imagem do frame: baixa, confere o tipo, grava no bucket (dedupe pela reserva) e devolve a URL pública
async function storeImage(deps: Deps, imp: ImportRow, url: string, ms: number): Promise<Step> {
  const got = await deps.download(url, ms);
  if (!got.ok) {
    if (got.codigo === "too_large") return { ok: false, key: "imageSize", code: "imagem_grande", image: "size" };
    if (got.codigo === "blocked_host" || got.codigo === "invalid_url") {
      return { ok: false, key: "images", code: got.codigo, image: "host" };
    }
    return { ok: false, key: null, code: got.codigo };
  }
  const type = sniffImage(got.bytes);
  if (!type) return { ok: false, key: "images", code: "tipo_imagem", image: "type" };
  const reserved = await deps.service.rpc("email_asset_reserve", {
    p_workspace_id: imp.workspace_id,
    p_actor: imp.created_by,
    p_sha256: await sha256Hex(got.bytes),
    p_content_type: type,
    p_bytes: got.bytes.byteLength,
  });
  if (reserved.error) return dbStep(reserved.error);
  const row = Array.isArray(reserved.data) ? reserved.data[0] : null;
  if (!isObj(row) || typeof row.status !== "string") return { ok: false, key: "generic", code: "reserva" };
  if (row.status === "quota") return { ok: false, key: "quota", code: "quota" };
  if (typeof row.id !== "string" || typeof row.path !== "string") return { ok: false, key: "generic", code: "reserva" };
  if (row.status === "existing" && row.uploaded === true) return { ok: true, url: deps.assetBase + row.path };
  const up = await deps.service.upload(row.path, got.bytes, type);
  if (up.error) return { ok: false, key: null, code: "storage" };
  const marked = await deps.service.rpc("email_asset_mark_uploaded", {
    p_workspace_id: imp.workspace_id,
    p_actor: imp.created_by,
    p_id: row.id,
  });
  if (marked.error) return dbStep(marked.error);
  if (marked.data !== true) return { ok: false, key: "generic", code: "marca" };
  return { ok: true, url: deps.assetBase + row.path };
}

function dbStep(error: DbError): Step {
  if (error.code === "42501") return { ok: false, key: "role", code: "42501" };
  return isTransientDb(error) ? { ok: false, key: null, code: errorCode(error) } : { ok: false, key: "generic", code: errorCode(error) };
}

// Um job: nunca lança; cada saída termina o job pela finish_job com o claim_token dele
async function processJob(deps: Deps, job: Job, requestId: string, deadline: number): Promise<Outcome> {
  const importId = isObj(job.payload) && typeof job.payload.import_id === "string" && UUID_RE.test(job.payload.import_id)
    ? job.payload.import_id
    : null;
  const base = { msg: "mw-email-figma: job", requestId, job_id: job.id, import_id: importId, tentativa: job.attempts };
  const left = () => deadline - deps.now();
  const stepMs = () => Math.max(0, Math.min(STEP_MS, left() - FINISH_RESERVE_MS));
  let imp: ImportRow | null = null;

  const finish = async (ok: boolean, code: string | null, retry: boolean) => {
    try {
      const r = await deps.service.rpc("finish_job", {
        p_id: job.id,
        p_claim_token: job.claim_token,
        p_ok: ok,
        p_error: code ? `falha: ${code}` : null,
        p_retry: retry,
      });
      if (r.error) throw r.error;
    } catch (err) {
      deps.log({ ...base, etapa: "finish_job", codigo: errorCode(err) });
    }
  };
  const fail = async (key: MessageKey, code: string, text?: string): Promise<Outcome> => {
    if (imp) {
      try {
        await deps.service.importFailed(imp.id, imp.workspace_id, text ?? MESSAGES[key]);
      } catch (err) {
        deps.log({ ...base, etapa: "pedido_failed", codigo: errorCode(err) });
      }
    }
    deps.log({ ...base, resultado: "failed", motivo: key, codigo: code });
    await finish(false, code, false);
    return "failed";
  };
  const transient = async (code: string): Promise<Outcome> => {
    if (job.attempts >= job.max_attempts) return await fail("generic", code);
    deps.log({ ...base, resultado: "retry", codigo: code });
    await finish(false, code, true);
    return "retry";
  };
  // B26g: o 429 do Figma, com os cabeçalhos no log (nunca o token); low falha na hora com o motivo; auditoria 15/11: o
  // resto com espera longa é reagendado para depois do Retry-After, sem gastar tentativa
  const limited = async (rate: RateInfo | undefined): Promise<Outcome> => {
    const r = rate ?? { retryAfter: null, type: null, tier: null };
    deps.log({ ...base, etapa: "figma_429", retry_after_s: r.retryAfter, limite_tipo: r.type, plano: r.tier });
    if (r.type === "low") return await fail("figmaLimit", "rate_limit", FIGMA_LIMIT(waitText(r.retryAfter)));
    if (r.retryAfter !== null && r.retryAfter > LIMIT_WAIT_S && imp) return await wait(imp, r.retryAfter);
    return await transient("rate_limit");
  };
  const wait = async (row: ImportRow, seconds: number): Promise<Outcome> => {
    const r = await deps.service.rpc("reschedule_job", {
      p_id: job.id,
      p_claim_token: job.claim_token,
      p_run_at: new Date(deps.now() + seconds * 1000).toISOString(),
    });
    if (r.error) {
      deps.log({ ...base, etapa: "reschedule_job", codigo: errorCode(r.error) });
      return await transient("rate_limit");
    }
    try {
      await deps.service.importWaiting(row.id, row.workspace_id, FIGMA_WAIT(waitText(seconds) ?? "alguns minutos"));
    } catch (err) {
      deps.log({ ...base, etapa: "pedido_espera", codigo: errorCode(err) });
    }
    deps.log({ ...base, resultado: "reagendado", codigo: "rate_limit", retry_after_s: seconds });
    return "retry";
  };

  if (!importId) return await fail("generic", "payload");
  try {
    imp = await deps.service.importToRunning(importId, job.workspace_id);
    if (!imp) {
      deps.log({ ...base, resultado: "skipped" });
      await finish(true, null, false);
      // B4f3: o código da tentativa que falhou antes não se perde (no E4 de 29/10, o skipped depois da faxina o apagou)
      if (typeof job.last_error === "string" && job.last_error !== "") {
        try {
          await deps.service.keepJobError(job.id, job.workspace_id, job.last_error);
        } catch (err) {
          deps.log({ ...base, etapa: "erro_anterior", codigo: errorCode(err) });
        }
      }
      return "skipped";
    }
    if (!deps.hasFigmaToken) return await transient("sem_token");
    if (left() < MIN_START_MS) return await transient("sem_prazo");

    const node = await deps.figma.node(imp.file_key, imp.node_id, stepMs());
    if (!node.ok) {
      if (node.code === "rate_limit") return await limited(node.rate);
      const key = FIGMA_FINAL[node.code];
      return key ? await fail(key, node.code) : await transient(node.code);
    }
    const conv = convertFrame(node.value);
    if (!conv.ok) return await fail(CONVERT_FINAL[conv.reason], conv.reason);

    // B4f: escala 2 (nítida em tela de alta densidade); a imagem que passa de 1 MB nela é exportada de novo menor, só
    // ela; em 1x, passar de 1 MB é a falha final
    // B4f2 (Codex, BUG 2): a escala acima de 1 só dentro da janela dela (SCALE2_MS); o que não coube (lote não começado,
    // ou passageira com a janela já fechada) vai para 1x junto com as grandes. Na repetição pela fila, só 1x (o caminho
    // da B4): a importação termina sempre que a B4 terminaria
    // B4f3: escala acima de 1 só na 1ª tentativa e com o frame lido em até SCALE2_START_MS desde a entrada
    // B26d: cada imagem com o formato e as escalas dela (export-plan.ts: JPG com fundo opaco, até 1200 px, depois a metade
    // do caminho até 1 e 1x); uma chamada ao Figma por formato e escala, em paralelo; a URL nula tenta a escala seguinte
    // e, em 1x, a camada fica de fora (skipped) com o aviso
    const scale2End = deps.now() + Math.min(SCALE2_MS, (left() - FINISH_RESERVE_MS) / 2);
    const scale2 = job.attempts <= 1 && BUDGET_MS - left() <= SCALE2_START_MS;
    const urlOf = new Map<string, string>();
    const skipped = new Set<string>();
    const scaleOf = (it: ExportItem) => it.scales[it.level];
    const last = (it: ExportItem) => it.level === it.scales.length - 1;
    const up = (it: ExportItem) => ({ ...it, level: it.level + 1 });
    const toOne = (it: ExportItem) => ({ ...it, level: it.scales.length - 1 });
    let pending = exportPlan(node.value, conv.images, scale2);
    while (pending.length > 0) {
      pending.sort((a, b) => a.idx - b.idx);
      // primeiro as de escala acima de 1 (na janela delas); as de 1x esperam a última rodada
      const high = pending.filter((it) => scaleOf(it) > 1);
      const items = high.length > 0 ? high : pending;
      const rest = high.length > 0 ? pending.filter((it) => scaleOf(it) === 1) : [];
      const two = high.length > 0;
      const window = () => (two ? Math.max(0, Math.min(stepMs(), scale2End - deps.now())) : stepMs());
      if (window() <= 0) {
        if (!two) return await transient("sem_prazo");
        pending = [...rest, ...items.map(toOne)];
        continue;
      }
      const groups = new Map<string, ExportItem[]>();
      for (const it of items) {
        const k = `${it.format}@${scaleOf(it)}`;
        groups.set(k, [...(groups.get(k) ?? []), it]);
      }
      const current = imp;
      const ms0 = window();
      const results = await Promise.all([...groups.values()].map((g) =>
        deps.figma.images(current.file_key, g.map((it) => it.id), ms0, scaleOf(g[0]), g[0].format)
      ));
      const bad = results.find((r) => !r.ok);
      if (bad && !bad.ok) {
        if (bad.code === "invalid") return await fail("images", "imagens_invalidas");
        if (bad.code === "rate_limit") return await limited(bad.rate);
        const key = FIGMA_FINAL[bad.code];
        if (key) return await fail(key, bad.code);
        if (two && window() <= 0) {
          pending = [...rest, ...items.map(toOne)];
          continue;
        }
        return await transient(bad.code);
      }
      const exported: Record<string, string | null> = Object.assign({}, ...results.map((r) => r.ok ? r.value : {}));
      const next: ExportItem[] = [];
      for (let i = 0; i < items.length; i += PARALLEL) {
        if (window() <= 0) {
          if (!two) return await transient("sem_prazo");
          next.push(...items.slice(i).map(toOne));
          break;
        }
        const ms = window();
        const batch = items.slice(i, i + PARALLEL);
        const steps = await Promise.all(batch.map((it): Promise<Step> => {
          const url = exported[it.id];
          return url === null || url === undefined
            ? Promise.resolve({ ok: false, key: null, code: "sem_imagem" })
            : storeImage(deps, current, url, ms);
        }));
        const closed = two && window() <= 0;
        const empty = (s: Step) => !s.ok && s.code === "sem_imagem";
        // a sem imagem nunca é falha nem passageira: vai para a escala seguinte ou, em 1x, fica de fora
        const retry = (s: Step, it: ExportItem) => !s.ok && !last(it) && (s.key === "imageSize" || (s.key === null && closed));
        // falha final primeiro (com o nome da camada quando é de uma imagem); depois a passageira
        const k = steps.findIndex((s, j) => !s.ok && s.key !== null && !retry(s, batch[j]));
        const final = k >= 0 ? steps[k] : null;
        if (final && !final.ok && final.key) {
          return await fail(final.key, final.code, final.image ? IMAGE_MESSAGES[final.image](batch[k].nome) : undefined);
        }
        const passing = steps.find((s, j) => !s.ok && !empty(s) && !retry(s, batch[j]));
        if (passing && !passing.ok) return await transient(passing.code);
        steps.forEach((s, j) => {
          const it = batch[j];
          if (s.ok) urlOf.set(it.id, s.url);
          // B26g: a camada sem imagem fica de fora já (em outra escala o Figma também não desenha; cada chamada gasta o
          // limite da conta)
          else if (empty(s)) skipped.add(it.id);
          else next.push(s.key === null && !empty(s) ? toOne(it) : up(it));
        });
      }
      pending = [...rest, ...next];
    }
    const urls = conv.images.map((id) => skipped.has(id) ? null : urlOf.get(id) ?? "");
    const fallback = [
      ...conv.fallback.filter((f) => !skipped.has(f.id)),
      ...conv.images.filter((id) => skipped.has(id)).map((id) => ({
        id,
        nome: conv.fallback.find((f) => f.id === id)?.nome ?? nameOf(node.value, id),
        motivo: MOTIVO_SEM_IMAGEM,
      })),
    ];

    const mjml = withImages(conv.mjml, urls);
    const workspaceId = imp.workspace_id;
    const built = await buildTemplate({
      assetBase: deps.assetBase,
      workNow: deps.workNow,
      customFields: (keys) => deps.service.customFields(workspaceId, keys),
    }, "blocks", mjml);
    if ("refusal" in built) {
      const big = "error" in built.refusal &&
        (built.refusal.error === BUILD_MSG.mjmlTooLarge || built.refusal.error === BUILD_MSG.htmlTooLarge);
      return await fail(big ? "tooBig" : "refused", "recusado");
    }
    const fin = await deps.service.rpc("finish_figma_import", {
      p_import_id: imp.id,
      p_job_id: job.id,
      p_claim_token: job.claim_token,
      p_name: conv.name,
      p_source: mjml,
      p_html: built.html,
      p_text: built.text,
      p_variables: built.variables,
      p_fallback: fallback,
    });
    if (fin.error) {
      if (fin.error.code === "42501") return await fail("role", "42501");
      return isTransientDb(fin.error) ? await transient(errorCode(fin.error)) : await fail("generic", errorCode(fin.error));
    }
    deps.log({ ...base, resultado: "done", imagens: urls.length, camadas_em_imagem: fallback.length, sem_imagem: skipped.size });
    await finish(true, null, false);
    return "done";
  } catch (err) {
    return isTransientDb(err) ? await transient(errorCode(err)) : await fail("generic", errorCode(err));
  }
}

// o nome da camada como está no Figma (o mesmo do fallback do convert.ts)
function nameOf(root: FigmaNode, id: string): string {
  const stack = [root];
  while (stack.length > 0) {
    const n = stack.pop()!;
    if (n.id === id) return n.name;
    stack.push(...(n.children ?? []));
  }
  return "";
}

// comparação em tempo constante pelo sha256 dos dois lados
export async function secretMatches(given: string, expected: string): Promise<boolean> {
  const enc = new TextEncoder();
  const [a, b] = await Promise.all(
    [given, expected].map(async (x) => new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(x)))),
  );
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}
