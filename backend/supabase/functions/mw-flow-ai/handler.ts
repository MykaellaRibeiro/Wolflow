// Rascunho de fluxo por IA (B6), com banco, IA e relógio injetados para teste. Duas entradas:
// - cron mw-flow-ai (10 s, header x-mw-cron-secret): pega até CLAIM_LIMIT jobs ai_flow_draft pela claim_jobs;
// - chamada direta do front logo depois do pedido (JWT de admin ou editor do workspace DO DRAFT, lido do banco, nunca do
//   corpo): pega só o job daquele draft pela claim_ai_flow_draft.
// Cada job: o draft vai para running (só de pending ou running: draft já feito, aceito ou descartado não é refeito);
// a origem é a legenda e o tipo do post (ig_media) ou o roteiro gravado; a IA devolve um plano; o grafo é montado aqui
// e validado com o MESMO validador do mw-flow-save (validateFlowGraph, checkChannelLimits, attachmentErrors); grafo
// inválido: draft failed e nenhum fluxo; válido: o plano fica no draft (ai_plan) e create_ai_draft_flow cria o fluxo em
// rascunho. Nada aqui publica.
// Prazo absoluto de BUDGET_MS desde a entrada (inclui claim, leituras, IA e gravações, B6b): cada chamada ao banco tem
// até DB_CALL_MS e nunca passa do saldo; sem saldo, não começa. Retenta (até 5, pela fila) só em 429, 5xx, rede, timeout
// e erro passageiro do banco; o resto vira failed na hora. Plano já guardado não chama a IA de novo. O cron também põe em
// failed o draft cujo job ficou dead (fail_orphan_ai_flow_drafts). error_message só da lista MESSAGES; log só com
// requestId, draft_id, código, status e tokens.
// B18: o rascunho de origem wa_campaign vira uma campanha do WhatsApp em rascunho pelo mesmo job: a página de captura
// (opcional) lida pelo safeFetch e convertida em texto; a IA devolve a campanha; este código confere a saída e calcula
// os horários (wa-campaign.ts); a create_ai_wa_campaign grava pela mesma regra da tela. Nada agenda nem envia.
// B18c: o rascunho de origem wa_launch (lançamento do grupo VIP) anda em etapas pelo mesmo job: cada etapa guarda o que
// fez no ai_plan e devolve o job à fila pela ai_flow_draft_next_stage (sem gastar tentativa). Parte 1: a ficha da oferta
// (o PDF do bucket, o briefing e a transcrição; wa-launch.ts); com a ficha pronta, a etapa seguinte (parte 2) ainda não
// existe: o job fecha e o rascunho fica em "ficha_pronta", sem chamar a IA de novo.
// B18c-2: com a ficha, uma fase (ou um lote de até 20 mensagens dela) por rodada, com o manual congelado no pedido
// (ai_launch_manual); cada saída conferida e guardada no ai_plan antes de devolver o job; com todas, a conferência do
// conjunto, os horários (a contagem ancorada na hora da live) e a create_ai_wa_launch (wa-launch-plan.ts).
import {
  attachmentAssetIds,
  attachmentErrors,
  checkChannelLimits,
  type FlowGraphError,
  validateFlowGraph,
} from "../_shared/flow-graph.ts";
import { corsHeaders, errorCode, isObj, json, readJson } from "../_shared/http.ts";
import type { SafeFetchResult } from "../_shared/safe-fetch.ts";
import type { GenInput, GenResult, PhaseGenInput } from "./anthropic.ts";
import { PAGE_DEADLINE_MS, PAGE_MAX_BYTES, pageText, readableType } from "./page-text.ts";
import {
  type CampaignGenInput,
  campaignInput,
  campaignPayload,
  scheduleSteps,
  validateCampaignPlan,
} from "./wa-campaign.ts";
import {
  type FichaGenInput,
  launchInput,
  launchStage,
  PDF_MAX_BYTES,
  STAGE_FICHA_READY,
  STAGE_PHASES,
  validateFicha,
} from "./wa-launch.ts";
import {
  type Fases,
  launchCtx,
  launchName,
  launchPayload,
  launchProblem,
  manualParams,
  nextCall,
  PHASE_ERROR_TEXT,
  phaseUserText,
  planInput,
  scheduleLaunch,
  validateLaunch,
  validatePhaseSteps,
} from "./wa-launch-plan.ts";
import { localParts } from "./wa-campaign.ts";

export const BUDGET_MS = 55_000;
export const AI_TIMEOUT_MS = 40_000;
// cada chamada ao banco: até DB_CALL_MS, nunca além do saldo; com menos de MIN_DB_MS, não começa
export const DB_CALL_MS = 10_000;
export const MIN_DB_MS = 500;
// guardado para fechar o job (draft failed e finish_job)
export const FINISH_RESERVE_MS = 3_000;
// guardado, antes da IA, para gravar o resultado (plano, fluxo e finish_job); abaixo de MIN_AI_MS não chama a IA
// (vira timeout e retenta); o claim só começa com saldo para os dois
export const DB_RESERVE_MS = 10_000;
export const MIN_AI_MS = 5_000;
export const CLAIM_LIMIT = 3;
const NAME_PREFIX = "Rascunho IA: ";
const NAME_SOURCE_MAX = 40;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// motivos legíveis da falha (lista fechada; nunca texto do usuário nem da IA)
export const MESSAGES = {
  timeout: "A IA não respondeu a tempo. Tente de novo.",
  rate_limit: "Limite de uso da IA atingido. Tente de novo em alguns minutos.",
  invalid: "A IA devolveu um fluxo inválido. Tente de novo ou ajuste o texto.",
  no_caption: "O post não tem legenda para gerar o fluxo.",
  no_post: "O post não foi encontrado.",
  no_account: "Conecte uma conta do Instagram para gerar o rascunho.",
  // 03-FLUXO §3; o mesmo texto da fail_orphan_ai_flow_drafts (20261226120000)
  generic: "Não foi possível gerar. Tente de novo ou monte manualmente.",
  // B18: campanha do WhatsApp
  invalid_campaign: "A IA devolveu uma campanha inválida. Tente de novo ou ajuste o briefing.",
  no_fit: "As mensagens não cabem no período com esses grupos. Aumente os dias ou diminua as mensagens.",
  no_role: "Quem pediu não pode mais criar campanhas neste workspace.",
  no_target: "O número ou um grupo do pedido não existe mais.",
  // B18c: lançamento do grupo VIP
  no_pdf: "O PDF do pedido não está mais disponível. Gere de novo com outro PDF.",
  pdf_large: "O PDF pode ter até 10 MB.",
  pdf_unreadable: "A IA não conseguiu ler o PDF (páginas demais ou arquivo protegido). Envie um PDF menor.",
  invalid_material: "A IA não conseguiu montar a ficha da oferta. Tente de novo ou ajuste o material.",
  // B18c-2
  no_fit_launch: "As mensagens não cabem nos dias e horários do lançamento. Revise as datas, os grupos ou o manual.",
  no_target_launch: "O número, um grupo, o grupo automático ou uma mídia do pedido não existe mais.",
  // B18c-3: o manual não cabe nas datas (conferido antes de qualquer chamada à IA)
  launch_no_fit: "O manual de disparos pede mais mensagens do que cabem nas datas deste lançamento (enquetes, link da " +
    "live, contagens ou oferta). Ajuste as datas da live e do grupo, ou o manual.",
  // B18c-6: a IA pôs contato nas mensagens e não corrigiu na nova chamada
  launch_contact: "A IA pôs um contato (telefone, e-mail ou link do WhatsApp) nas mensagens e não corrigiu. Tire os " +
    "contatos do material e gere de novo.",
  // B18e: o Gerar com IA sem manual ativo (o mesmo texto do pedido do lançamento)
  no_manual: "Cadastre o manual de disparos antes de gerar a campanha.",
} as const;
export type MessageKey = keyof typeof MESSAGES;

export type DbError = { code?: string; message: string };
export type Job = {
  id: number;
  workspace_id: string;
  payload: unknown;
  claim_token: string;
  attempts: number;
  max_attempts: number;
};
export type DraftRow = {
  id: string;
  workspace_id: string;
  source_type: "post" | "roteiro" | "wa_campaign" | "wa_launch";
  media_id: string | null;
  source_text: string | null;
  // B18: o pedido da campanha do WhatsApp (só na origem wa_campaign)
  input?: unknown;
  status: string;
  // plano de uma tentativa anterior que não chegou a criar o fluxo, com os tokens dela
  ai_plan: unknown;
  tokens_in: number | null;
  tokens_out: number | null;
};
export type MediaRow = { caption: string | null; media_type: string | null; ig_account_id: string };
// B18c: o arquivo do pedido (flow_assets do workspace)
export type AssetRow = { path: string; kind: string; mime: string; size_bytes: number; uploaded_at: string | null };

// service_role: sempre filtrado pelo workspace do job ou do draft; ms é o prazo da chamada
export type ServiceDb = {
  rpc(fn: string, args: Record<string, unknown>, ms: number): Promise<{ data: unknown; error: DbError | null }>;
  // pending ou running → running; devolve o draft, ou null se não está mais em geração (feito, aceito, descartado)
  draftToRunning(draftId: string, workspaceId: string, ms: number): Promise<DraftRow | null>;
  // guarda o plano e os tokens no draft running; lança em erro de banco
  savePlan(draftId: string, workspaceId: string, plan: unknown, tokensIn: number, tokensOut: number, ms: number): Promise<void>;
  // running → failed com o motivo da lista e os tokens; lança em erro de banco
  draftFailed(
    draftId: string,
    workspaceId: string,
    message: string,
    tokensIn: number,
    tokensOut: number,
    ms: number,
  ): Promise<void>;
  // status e fluxo do draft (releitura depois de erro passageiro na criação); null se não existe no workspace
  draftState(
    draftId: string,
    workspaceId: string,
    ms: number,
  ): Promise<{ status: string; flow_id: string | null; wa_campaign_id?: string | null } | null>;
  media(workspaceId: string, mediaId: string, ms: number): Promise<MediaRow | null>;
  // conta do gatilho do roteiro: a connected mais antiga do workspace; sem connected, a needs_reconnect mais antiga;
  // nunca disconnected; null sem nenhuma dessas
  firstAccount(workspaceId: string, ms: number): Promise<string | null>;
  // B18c: o arquivo do workspace (null se não existe nele) e os bytes dele no bucket (null se sumiu); opcionais para as
  // montagens de antes (sem eles, o lançamento não anda)
  asset?(workspaceId: string, assetId: string, ms: number): Promise<AssetRow | null>;
  download?(path: string, ms: number): Promise<Uint8Array | null>;
};
// chave anon + JWT do usuário: RLS e auth.uid() valem; ms é o prazo da chamada
export type UserDb = {
  userId(ms: number): Promise<string | null>;
  // workspace do draft pela RLS (null: não existe ou não é membro); lança em erro de banco
  draftWorkspace(draftId: string, ms: number): Promise<string | null>;
  // admin ou editor no workspace (has_role); lança em erro de banco
  canEdit(workspaceId: string, ms: number): Promise<boolean>;
};
export type Deps = {
  cronSecret: string;
  service: ServiceDb;
  forUser(jwt: string): UserDb;
  generate(input: GenInput, timeoutMs: number): Promise<GenResult>;
  // B18: a campanha do WhatsApp e a leitura da página (safeFetch, na index.ts)
  generateCampaign(input: CampaignGenInput, timeoutMs: number): Promise<GenResult>;
  // B18c: a ficha da oferta do lançamento (opcional como os 2 do ServiceDb)
  generateFicha?(input: FichaGenInput, timeoutMs: number): Promise<GenResult>;
  // B18c-2: as mensagens de uma fase (opcional, como a ficha)
  generatePhase?(input: PhaseGenInput, timeoutMs: number): Promise<GenResult>;
  fetchPage(url: string, maxBytes: number, deadlineMs: number): Promise<SafeFetchResult>;
  log(level: "log" | "warn" | "error", entry: Record<string, unknown>): void;
  now(): number;
};

// next (B18c): a etapa terminou e o job voltou para a fila
type Outcome = "done" | "failed" | "retry" | "skipped" | "next";

// sem saldo para começar uma chamada: a chamada não começa
class DeadlineError extends Error {}

// prazo de uma chamada ao banco: até DB_CALL_MS, guardando `reserve` do saldo até o prazo absoluto
function callMs(deps: Deps, deadline: number, reserve: number): number {
  const ms = Math.min(DB_CALL_MS, deadline - deps.now() - reserve);
  if (ms < MIN_DB_MS) throw new DeadlineError("prazo");
  return ms;
}

function codeOf(err: unknown): string {
  return err instanceof DeadlineError ? "prazo" : errorCode(err);
}

// Passageiros (retenta pela fila): prazo, concorrência e cancelamento (40001, 40P01, 57014), limite de conexão (53300,
// 53400 e a classe 08), conexão do PostgREST (PGRST000 a PGRST003), HTTP 5xx, rede e abort (o supabase-js devolve
// esses dois sem SQLSTATE: code ausente, vazio ou "20"). O resto (22023, 42501, P0002, ...) é permanente.
const TRANSIENT_CODES = ["40001", "40P01", "57014", "53300", "53400", "AbortError", "TimeoutError", "TypeError"];
export function isTransientDb(err: unknown): boolean {
  if (err instanceof DeadlineError) return true;
  const code = errorCode(err);
  if (TRANSIENT_CODES.includes(code) || /^http_5[0-9]{2}$/.test(code) || /^PGRST00[0-3]$/.test(code)) return true;
  if (code.startsWith("http_")) return false;
  const raw = isObj(err) ? err.code : undefined;
  if (typeof raw === "string" && /^08[0-9A-Z]{3}$/.test(raw)) return true;
  return raw === undefined || raw === null || raw === "" || raw === "20";
}

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    // prazo absoluto desde a entrada da Edge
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
        // o corpo do cron ({}) é lido até o fim, como em toda entrada, no saldo do prazo absoluto (B6c)
        const body = await readJson(req, Math.max(0, deadline - deps.now()));
        if (body.status === 408) return json({ error: "A requisição demorou demais." }, 408, cors);
        return Response.json(await runCron(deps, requestId, deadline));
      }
      return await direct(deps, req, requestId, cors, deadline);
    } catch (err) {
      deps.log("error", { msg: "mw-flow-ai: erro", requestId, codigo: codeOf(err) });
      return json({ error: MESSAGES.generic }, 500, cors);
    }
  };
}

async function runCron(deps: Deps, requestId: string, deadline: number): Promise<Record<string, number>> {
  let ms: number;
  try {
    // só pega job com saldo para a IA e para gravar
    ms = callMs(deps, deadline, MIN_AI_MS + DB_RESERVE_MS);
  } catch {
    return { pegos: 0, feitos: 0, falhas: 0, retentar: 0 };
  }
  const { data, error } = await deps.service.rpc("claim_jobs", {
    p_kinds: ["ai_flow_draft"],
    p_limit: CLAIM_LIMIT,
    p_per_workspace: 1,
  }, ms);
  if (error) throw error;
  const jobs = (Array.isArray(data) ? data : []) as Job[];
  // depois da claim_jobs (que vira dead o job esgotado preso em running), junto com os jobs
  const [, ...outcomes] = await Promise.all([
    failOrphans(deps, requestId, deadline),
    ...jobs.map((job) => processJob(deps, job, requestId, deadline)),
  ]);
  const count = (o: Outcome) => outcomes.filter((x) => x === o).length;
  const stages = count("next");
  return {
    pegos: jobs.length,
    feitos: count("done"),
    falhas: count("failed"),
    retentar: count("retry"),
    ...(stages > 0 ? { etapas: stages } : {}),
  };
}

// draft pending ou running cujo job está dead ou não existe: failed com MESSAGES.generic, gravado pela RPC; nunca lança
async function failOrphans(deps: Deps, requestId: string, deadline: number): Promise<void> {
  try {
    const { data, error } = await deps.service.rpc("fail_orphan_ai_flow_drafts", {}, callMs(deps, deadline, 0));
    if (error) throw error;
    if (typeof data === "number" && data > 0) deps.log("warn", { msg: "mw-flow-ai: drafts sem job", requestId, drafts: data });
  } catch (err) {
    deps.log("error", { msg: "mw-flow-ai: drafts sem job", requestId, codigo: codeOf(err) });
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
  if (!(await user.userId(callMs(deps, deadline, 0)))) return json({ error: "Faça login para continuar." }, 401, cors);

  // no saldo do prazo absoluto, já descontada a autenticação (B6c)
  const body = await readJson(req, Math.max(0, deadline - deps.now()));
  if (body.status === 413) return json({ error: "A requisição passou do tamanho máximo de 1 MB." }, 413, cors);
  if (body.status === 408) return json({ error: "A requisição demorou demais." }, 408, cors);
  const input = body.status === 200 && isObj(body.value) ? body.value : null;
  const draftId = input && typeof input.draft_id === "string" && UUID_RE.test(input.draft_id) ? input.draft_id : null;
  if (!draftId) return json({ error: "Requisição inválida." }, 400, cors);

  // o workspace vem do draft gravado (RLS do usuário), nunca do corpo
  const workspaceId = await user.draftWorkspace(draftId, callMs(deps, deadline, 0));
  if (!workspaceId) return json({ error: "Rascunho não encontrado." }, 404, cors);
  if (!(await user.canEdit(workspaceId, callMs(deps, deadline, 0)))) {
    return json({ error: "Seu papel neste workspace não permite gerar rascunho por IA." }, 403, cors);
  }

  // sem saldo para a IA e para gravar: não pega o job; o cron pega depois
  let ms: number;
  try {
    ms = callMs(deps, deadline, MIN_AI_MS + DB_RESERVE_MS);
  } catch {
    return json({ draft_id: draftId, processado: false }, 202, cors);
  }
  const { data, error } = await deps.service.rpc("claim_ai_flow_draft", { p_draft_id: draftId }, ms);
  if (error) throw error;
  // o job é achado pelo draft (dedupe_key), então é do mesmo workspace; o processamento relê o draft pelo workspace do job
  const job = (Array.isArray(data) ? data[0] : null) as Job | null;
  // sem job pegável (o cron já pegou, ou espera a próxima tentativa): o front acompanha pelo draft
  if (!job) return json({ draft_id: draftId, processado: false }, 202, cors);
  // B18: o tempo da IA da campanha volta na resposta (a prova mede o prazo de 40 s; o log não é lido por API)
  const timing: Timing = {};
  const outcome = await processJob(deps, job, requestId, deadline, timing);
  return json({ draft_id: draftId, processado: true, resultado: outcome, ...timing }, 200, cors);
}

// Um job: nunca lança; cada saída termina o job pela finish_job com o claim_token dele
type Timing = { ia_ms?: number };

async function processJob(
  deps: Deps,
  job: Job,
  requestId: string,
  deadline: number,
  timing: Timing = {},
): Promise<Outcome> {
  const started = deps.now();
  const ms = (reserve: number) => callMs(deps, deadline, reserve);
  const draftId = isObj(job.payload) && typeof job.payload.draft_id === "string" && UUID_RE.test(job.payload.draft_id)
    ? job.payload.draft_id
    : null;
  const base = { msg: "mw-flow-ai: job", requestId, job_id: job.id, draft_id: draftId };
  let tokensIn = 0;
  let tokensOut = 0;
  const finish = async (ok: boolean, code: string | null, retry: boolean) => {
    try {
      const { error } = await deps.service.rpc("finish_job", {
        p_id: job.id,
        p_claim_token: job.claim_token,
        p_ok: ok,
        p_error: code === null ? null : `falha: ${code}`,
        p_retry: retry,
      }, ms(0));
      if (error) throw error;
    } catch (err) {
      // o job fica running até a recuperação da claim_jobs
      deps.log("error", { ...base, etapa: "finish_job", codigo: codeOf(err) });
    }
  };
  const fail = async (key: MessageKey, code: string): Promise<Outcome> => {
    if (draftId) {
      await deps.service.draftFailed(draftId, job.workspace_id, MESSAGES[key], tokensIn, tokensOut, ms(0));
    }
    await finish(false, code, false);
    deps.log("warn", { ...base, resultado: "failed", motivo: key, codigo: code, tokens_in: tokensIn, tokens_out: tokensOut });
    return "failed";
  };
  // transitório: retenta pela fila; na última tentativa, failed com o motivo
  const transient = async (key: MessageKey, code: string): Promise<Outcome> => {
    if (job.attempts >= job.max_attempts) return await fail(key, code);
    await finish(false, code, true);
    deps.log("warn", { ...base, resultado: "retry", motivo: key, codigo: code, tentativa: job.attempts });
    return "retry";
  };
  // falha ao gravar o plano ou o fluxo: passageira retenta (o plano guardado evita outra chamada à IA); permanente vira
  // failed na hora
  const saveFailed = async (etapa: string, err: unknown): Promise<Outcome> => {
    const code = codeOf(err);
    deps.log("error", { ...base, etapa, codigo: code });
    return isTransientDb(err) ? await transient("generic", code) : await fail("generic", code);
  };

  try {
    if (!draftId) {
      await finish(false, "payload", false);
      deps.log("error", { ...base, resultado: "failed", codigo: "payload" });
      return "failed";
    }
    const draft = await deps.service.draftToRunning(draftId, job.workspace_id, ms(FINISH_RESERVE_MS));
    if (!draft) {
      await finish(true, null, false);
      deps.log("log", { ...base, resultado: "sem_trabalho" });
      return "skipped";
    }

    // B18: campanha do WhatsApp. O plano guardado leva junto o page_status ({page_status, plan}): a nova tentativa não
    // lê a página nem chama a IA de novo
    if (draft.source_type === "wa_campaign") {
      const input = campaignInput(draft.input, draft.source_text);
      if (!input) return await fail("generic", "entrada");
      const saved = isObj(draft.ai_plan) && "plan" in draft.ai_plan ? draft.ai_plan : null;
      // B18e: a 1ª saída fora do formato do manual deixou os erros no ai_plan ({page_status, retry}): esta é a nova
      // chamada, com os erros no pedido; ela (e o plano guardado, e a última tentativa do job) corrige no código
      const retryErrors = !saved && isObj(draft.ai_plan) && Array.isArray(draft.ai_plan.retry)
        ? draft.ai_plan.retry.filter((e): e is string => typeof e === "string")
        : [];
      const fix = saved !== null || retryErrors.length > 0 || job.attempts >= job.max_attempts;
      let plan: unknown;
      let pageStatus: "lida" | "nao_lida" | null = null;
      if (saved) {
        plan = saved.plan;
        pageStatus = saved.page_status === "lida" || saved.page_status === "nao_lida" ? saved.page_status : null;
        tokensIn = draft.tokens_in ?? 0;
        tokensOut = draft.tokens_out ?? 0;
      } else {
        // B18e: o manual ativo da Wolf, o mesmo do lançamento
        let manualRes: { data: unknown; error: DbError | null };
        try {
          manualRes = await deps.service.rpc("ai_active_launch_manual", {}, ms(FINISH_RESERVE_MS));
        } catch (err) {
          return isTransientDb(err) ? await transient("generic", codeOf(err)) : await fail("generic", "manual");
        }
        if (manualRes.error) {
          if (manualRes.error.code === "22023") return await fail("no_manual", "sem_manual");
          if (isTransientDb(manualRes.error)) return await transient("generic", codeOf(manualRes.error));
          return await fail("generic", "manual");
        }
        const manual = isObj(manualRes.data) && typeof manualRes.data.body === "string" ? manualRes.data.body : null;
        if (!manual) return await fail("generic", "manual");
        let text: string | null = null;
        if (input.pageUrl) {
          // a página não come o tempo da IA: até PAGE_DEADLINE_MS, e só com saldo para a IA e para gravar
          const room = deadline - deps.now() - DB_RESERVE_MS - MIN_AI_MS;
          const page: SafeFetchResult = room >= 1_000
            ? await deps.fetchPage(input.pageUrl, PAGE_MAX_BYTES, Math.min(PAGE_DEADLINE_MS, room))
            : { ok: false, codigo: "timeout" };
          if (page.ok && readableType(page.contentType)) {
            text = pageText(new TextDecoder().decode(page.bytes), page.contentType) || null;
          }
          pageStatus = text ? "lida" : "nao_lida";
          if (!text) deps.log("warn", { ...base, etapa: "pagina", codigo: page.ok ? "tipo_ou_vazia" : page.codigo });
        }
        const timeoutMs = Math.min(AI_TIMEOUT_MS, deadline - deps.now() - DB_RESERVE_MS);
        if (timeoutMs < MIN_AI_MS) return await transient("timeout", "prazo");
        const aiStarted = deps.now();
        const result = await deps.generateCampaign({
          briefing: input.briefing,
          pageText: text,
          pageUrl: input.pageUrl,
          steps: input.steps,
          days: input.days,
          tone: input.tone,
          manual,
          retryErrors,
        }, timeoutMs);
        // na nova chamada, os tokens somam com os da 1ª
        tokensIn = (retryErrors.length > 0 ? draft.tokens_in ?? 0 : 0) + result.tokensIn;
        tokensOut = (retryErrors.length > 0 ? draft.tokens_out ?? 0 : 0) + result.tokensOut;
        // o tempo da IA (medição do prazo de 40 s com 30 mensagens)
        timing.ia_ms = deps.now() - aiStarted;
        deps.log("log", { ...base, etapa: "ia", ia_ms: timing.ia_ms, mensagens: input.steps });
        if (!result.ok) {
          if (result.kind === "rate_limit") return await transient("rate_limit", result.code);
          if (result.kind === "timeout") return await transient("timeout", result.code);
          if (result.kind === "transient") return await transient("generic", result.code);
          if (result.kind === "invalid") return await fail("invalid_campaign", result.code);
          return await fail("generic", result.code);
        }
        plan = result.plan;
      }

      let checked = validateCampaignPlan(plan, input, fix);
      // B18d: o contato na 1ª saída também volta à fila com os erros
      if (!checked.ok && (checked.code === "estilo" || checked.code === "contato") && !fix) {
        // B18e: a 1ª saída fora do formato: os erros no ai_plan e o job de volta à fila (a nova chamada vem na próxima
        // tentativa); sem conseguir guardar, corrige no código
        try {
          await deps.service.savePlan(draftId, job.workspace_id, { page_status: pageStatus, retry: checked.errors ?? [] },
            tokensIn, tokensOut, ms(FINISH_RESERVE_MS));
          await finish(false, "estilo", true);
          deps.log("warn", { ...base, resultado: "retry", etapa: "validacao", codigo: checked.code,
            mensagens: checked.errors?.length ?? 0, tokens_in: tokensIn, tokens_out: tokensOut });
          return "retry";
        } catch (err) {
          deps.log("error", { ...base, etapa: "ai_plan", codigo: codeOf(err) });
          checked = validateCampaignPlan(plan, input, true);
        }
      }
      if (!checked.ok) {
        deps.log("warn", { ...base, etapa: "validacao", codigo: checked.code });
        // B18d: ainda com contato na nova chamada (ou na última tentativa do job): a mensagem própria
        if (checked.code === "contato") return await fail("launch_contact", "campanha_contato");
        return await fail("invalid_campaign", `campanha_${checked.code}`);
      }
      if (checked.fixed > 0) deps.log("warn", { ...base, etapa: "formato_corrigido", mensagens: checked.fixed });
      const at = scheduleSteps(checked.steps, input, new Date(deps.now()));
      if (!at) return await fail("no_fit", "nao_cabe");

      let kept = saved !== null;
      if (!kept) {
        try {
          await deps.service.savePlan(draftId, job.workspace_id, { page_status: pageStatus, plan }, tokensIn, tokensOut,
            ms(FINISH_RESERVE_MS));
          kept = true;
        } catch (err) {
          deps.log("error", { ...base, etapa: "ai_plan", codigo: codeOf(err) });
        }
      }
      // erro da gravação: o do banco decide o motivo; passageiro com o plano guardado retenta sem chamar a IA; sem plano
      // guardado, relê o rascunho (pode ter gravado antes da resposta se perder)
      const createFailed = async (err: unknown): Promise<Outcome> => {
        const raw = isObj(err) && typeof err.code === "string" ? err.code : "";
        if (raw === "42501") return await fail("no_role", "sem_papel");
        if (raw === "P0002") return await fail("no_target", "sem_alvo");
        if (raw === "22023") return await fail("invalid_campaign", "regra_da_tela");
        if (!isTransientDb(err)) return await fail("generic", codeOf(err));
        if (kept) return await saveFailed("create_ai_wa_campaign", err);
        try {
          const state = await deps.service.draftState(draftId, job.workspace_id, ms(0));
          if (state?.status === "done" && state.wa_campaign_id) {
            await finish(true, null, false);
            deps.log("log", { ...base, resultado: "done", releitura: true, ms: deps.now() - started });
            return "done";
          }
        } catch (e) {
          deps.log("error", { ...base, etapa: "releitura", codigo: codeOf(e) });
        }
        return await fail("generic", codeOf(err));
      };
      let created: { data: unknown; error: DbError | null };
      try {
        created = await deps.service.rpc("create_ai_wa_campaign", {
          p_draft_id: draftId,
          p_job_id: job.id,
          p_claim_token: job.claim_token,
          p_payload: campaignPayload(checked.name, checked.steps, at),
          p_page_status: pageStatus,
          p_tokens_in: tokensIn,
          p_tokens_out: tokensOut,
        }, ms(FINISH_RESERVE_MS));
      } catch (err) {
        return await createFailed(err);
      }
      if (created.error) return await createFailed(created.error);
      await finish(true, null, false);
      deps.log("log", {
        ...base,
        resultado: "done",
        campanha: typeof created.data === "string" ? created.data : null,
        mensagens: checked.steps.length,
        pagina: pageStatus,
        plano_guardado: saved !== null,
        tokens_in: tokensIn,
        tokens_out: tokensOut,
        ms: deps.now() - started,
      });
      return "done";
    }

    // B18c: lançamento do grupo VIP em etapas (parte 1: a ficha da oferta)
    if (draft.source_type === "wa_launch") {
      const input = launchInput(draft.input, draft.source_text);
      if (!input) return await fail("generic", "entrada");
      // B18c-3: o manual congelado no pedido e o contexto antes de qualquer chamada à IA (a ficha também): a fase que não
      // cabe nas datas falha na hora, com a mensagem launch_no_fit
      const plan = isObj(draft.ai_plan) ? draft.ai_plan as {
        ficha?: unknown;
        hoje?: unknown;
        fases?: unknown;
        retry?: unknown;
      } : {};
      const got = await deps.service.rpc("ai_launch_manual", { p_manual_id: input.manualId }, ms(FINISH_RESERVE_MS));
      if (got.error) {
        if (isTransientDb(got.error)) return await transient("generic", codeOf(got.error));
        return await fail("generic", "manual");
      }
      const manual = isObj(got.data) ? got.data : null;
      const params = manual ? manualParams(manual.params) : null;
      const pin = planInput(draft.input);
      if (!manual || typeof manual.body !== "string" || !params || !pin) return await fail("generic", "entrada");
      // o início das janelas fica o do 1º lote (a fase não muda de dia no meio)
      const today = typeof plan.hoje === "string" ? plan.hoje : localParts(new Date(deps.now()), pin.timezone).date;
      const ctx = launchCtx(pin, params, today);
      const problem = launchProblem(ctx);
      if (problem) return await fail("launch_no_fit", `manual_${problem}`);
      // B18c-2: com a ficha, as fases e a gravação
      if (launchStage(draft.ai_plan) !== null) {
        const generatePhase = deps.generatePhase;
        if (!generatePhase) return await fail("generic", "sem_configuracao");
        const { retry: savedRetry, ...saved } = plan;
        tokensIn = draft.tokens_in ?? 0;
        tokensOut = draft.tokens_out ?? 0;
        const fases: Fases = isObj(saved.fases) ? saved.fases as Fases : {};
        const call = nextCall(ctx, fases);
        if (call) {
          // decisão 8 do tech lead (05/11): saída inválida ganha 1 nova chamada SÓ desta fase, com os erros no pedido
          const retry = isObj(savedRetry) && savedRetry.phase === call.phase && savedRetry.done === call.done
            ? savedRetry
            : null;
          const retryErrors = retry && Array.isArray(retry.errors)
            ? retry.errors.filter((e): e is string => typeof e === "string")
            : [];
          // grava o ai_plan e devolve o job à fila sem gastar tentativa
          const saveAndNext = async (plan: unknown, label: string): Promise<Outcome> => {
            try {
              await deps.service.savePlan(draftId, job.workspace_id, plan, tokensIn, tokensOut, ms(FINISH_RESERVE_MS));
            } catch (err) {
              return await saveFailed("ai_plan", err);
            }
            let advanced: { data: unknown; error: DbError | null };
            try {
              advanced = await deps.service.rpc("ai_flow_draft_next_stage", {
                p_draft_id: draftId,
                p_job_id: job.id,
                p_claim_token: job.claim_token,
              }, ms(0));
            } catch (err) {
              return await saveFailed("ai_flow_draft_next_stage", err);
            }
            if (advanced.error) return await saveFailed("ai_flow_draft_next_stage", advanced.error);
            deps.log("log", { ...base, resultado: "proxima_etapa", etapa: label, tokens_in: tokensIn,
              tokens_out: tokensOut, ms: deps.now() - started });
            return "next";
          };
          const invalid = async (code: string, errors: string[]) => {
            // B18c-6: a 2ª saída ainda com contato falha com a mensagem própria
            const contact = errors.some((e) => e.endsWith(PHASE_ERROR_TEXT.contato));
            if (retry) return await fail(contact ? "launch_contact" : "invalid_campaign", `fase_${contact ? "contato" : code}`);
            return await saveAndNext({
              ...saved,
              etapa: STAGE_PHASES,
              hoje: today,
              fases,
              ...(ctx.skippedMarcos.length > 0 ? { contagens_puladas: ctx.skippedMarcos } : {}),
              retry: { phase: call.phase, done: call.done, errors },
            }, `${call.phase}_nova_chamada`);
          };
          const timeoutMs = Math.min(AI_TIMEOUT_MS, deadline - deps.now() - DB_RESERVE_MS);
          if (timeoutMs < MIN_AI_MS) return await transient("timeout", "prazo");
          const aiStarted = deps.now();
          const result = await generatePhase(
            { text: phaseUserText(ctx, fases, call, manual.body, saved.ficha, retryErrors) },
            timeoutMs,
          );
          tokensIn += result.tokensIn;
          tokensOut += result.tokensOut;
          timing.ia_ms = deps.now() - aiStarted;
          deps.log("log", { ...base, etapa: "fase_ia", fase: call.phase, mensagens: call.count, ia_ms: timing.ia_ms });
          if (!result.ok) {
            if (result.kind === "rate_limit") return await transient("rate_limit", result.code);
            if (result.kind === "timeout") return await transient("timeout", result.code);
            if (result.kind === "transient") return await transient("generic", result.code);
            if (result.kind === "invalid") return await invalid(result.code, [PHASE_ERROR_TEXT.formato]);
            return await fail("generic", result.code);
          }
          // B18e: a nova chamada (retry) corrige o formato no código
          const checked = validatePhaseSteps(result.plan, ctx, fases, call, retry !== null);
          if (!checked.ok) {
            deps.log("warn", { ...base, etapa: "validacao", fase: call.phase, codigo: checked.code, nova_chamada: !retry });
            return await invalid(checked.code, checked.errors);
          }
          // o retry sai do ai_plan (a próxima chamada começa limpa)
          return await saveAndNext({
            ...saved,
            etapa: STAGE_PHASES,
            hoje: today,
            fases: { ...fases, [call.phase]: [...(fases[call.phase] ?? []), ...checked.steps] },
            // B18c-4: os marcos da contagem pulados (antes do início da janela)
            ...(ctx.skippedMarcos.length > 0 ? { contagens_puladas: ctx.skippedMarcos } : {}),
          }, call.phase);
        }
        // todas as fases: o conjunto, os horários e a gravação (sem IA; a nova tentativa refaz só isto)
        const all = validateLaunch(ctx, fases);
        if (!all.ok) {
          deps.log("warn", { ...base, etapa: "validacao", codigo: all.code });
          return await fail(all.code === "contato" ? "launch_contact" : "invalid_campaign", `conjunto_${all.code}`);
        }
        // B18c-5: os "Marcar todos" desligados pela rede de segurança ficam registrados no ai_plan
        if (all.mentionsOff > 0) {
          deps.log("warn", { ...base, etapa: "marcar_todos", desligados: all.mentionsOff });
          try {
            await deps.service.savePlan(draftId, job.workspace_id, {
              ...saved,
              etapa: STAGE_PHASES,
              hoje: today,
              fases,
              ...(ctx.skippedMarcos.length > 0 ? { contagens_puladas: ctx.skippedMarcos } : {}),
              marcar_todos_desligados: all.mentionsOff,
            }, tokensIn, tokensOut, ms(FINISH_RESERVE_MS));
          } catch (err) {
            return await saveFailed("ai_plan", err);
          }
        }
        const placed = scheduleLaunch(ctx, all.steps, new Date(deps.now()));
        if (!placed) return await fail("no_fit_launch", "nao_cabe");
        let created: { data: unknown; error: DbError | null };
        try {
          created = await deps.service.rpc("create_ai_wa_launch", {
            p_draft_id: draftId,
            p_job_id: job.id,
            p_claim_token: job.claim_token,
            p_payload: launchPayload(launchName(saved.ficha), placed),
            p_tokens_in: tokensIn,
            p_tokens_out: tokensOut,
          }, ms(FINISH_RESERVE_MS));
        } catch (err) {
          return await saveFailed("create_ai_wa_launch", err);
        }
        if (created.error) {
          const raw = typeof created.error.code === "string" ? created.error.code : "";
          if (raw === "42501") return await fail("no_role", "sem_papel");
          if (raw === "P0002") return await fail("no_target_launch", "sem_alvo");
          if (raw === "22023") return await fail("invalid_campaign", "regra_da_tela");
          return await saveFailed("create_ai_wa_launch", created.error);
        }
        await finish(true, null, false);
        deps.log("log", { ...base, resultado: "done", campanha: typeof created.data === "string" ? created.data : null,
          mensagens: placed.length, tokens_in: tokensIn, tokens_out: tokensOut, ms: deps.now() - started });
        return "done";
      }
      const { asset: readAsset, download } = deps.service;
      const generateFicha = deps.generateFicha;
      if (!readAsset || !download || !generateFicha) return await fail("generic", "sem_configuracao");
      let pdf: Uint8Array | null = null;
      if (input.pdfAssetId) {
        const asset = await readAsset(draft.workspace_id, input.pdfAssetId, ms(FINISH_RESERVE_MS));
        if (!asset || !asset.uploaded_at || asset.kind !== "file" || asset.mime !== "application/pdf") {
          return await fail("no_pdf", "pdf_sumiu");
        }
        if (asset.size_bytes > PDF_MAX_BYTES) return await fail("pdf_large", "pdf_grande");
        // o arquivo não come o tempo da IA: só com saldo para ela e para gravar
        pdf = await download(asset.path, ms(MIN_AI_MS + DB_RESERVE_MS));
        if (!pdf) return await fail("no_pdf", "pdf_sumiu");
        if (pdf.length > PDF_MAX_BYTES) return await fail("pdf_large", "pdf_grande");
      }
      const timeoutMs = Math.min(AI_TIMEOUT_MS, deadline - deps.now() - DB_RESERVE_MS);
      if (timeoutMs < MIN_AI_MS) return await transient("timeout", "prazo");
      const aiStarted = deps.now();
      const result = await generateFicha({ briefing: input.briefing, transcript: input.transcript, pdf }, timeoutMs);
      tokensIn = result.tokensIn;
      tokensOut = result.tokensOut;
      timing.ia_ms = deps.now() - aiStarted;
      deps.log("log", { ...base, etapa: "ficha_ia", ia_ms: timing.ia_ms, pdf_bytes: pdf?.length ?? 0 });
      if (!result.ok) {
        if (result.kind === "rate_limit") return await transient("rate_limit", result.code);
        if (result.kind === "timeout") return await transient("timeout", result.code);
        if (result.kind === "transient") return await transient("generic", result.code);
        // 400 com o PDF: páginas demais ou arquivo que a API não lê (o código vem do status, nunca da mensagem)
        if (pdf && result.kind === "fatal" && result.code === "http_400") return await fail("pdf_unreadable", result.code);
        if (result.kind === "invalid") return await fail("invalid_material", result.code);
        return await fail("generic", result.code);
      }
      const checked = validateFicha(result.plan);
      if (!checked.ok) {
        deps.log("warn", { ...base, etapa: "validacao", codigo: checked.code });
        return await fail("invalid_material", `ficha_${checked.code}`);
      }
      // B18c-6: os trechos de contato saíram da ficha (só a contagem vai para o log)
      if (checked.contatos > 0) deps.log("warn", { ...base, etapa: "ficha_contato", removidos: checked.contatos });
      // a ficha guardada antes de devolver o job: a etapa refeita não chama a IA de novo
      try {
        await deps.service.savePlan(draftId, job.workspace_id, { etapa: STAGE_FICHA_READY, ficha: checked.ficha },
          tokensIn, tokensOut, ms(FINISH_RESERVE_MS));
      } catch (err) {
        return await saveFailed("ai_plan", err);
      }
      let next: { data: unknown; error: DbError | null };
      try {
        next = await deps.service.rpc("ai_flow_draft_next_stage", {
          p_draft_id: draftId,
          p_job_id: job.id,
          p_claim_token: job.claim_token,
        }, ms(0));
      } catch (err) {
        return await saveFailed("ai_flow_draft_next_stage", err);
      }
      if (next.error) return await saveFailed("ai_flow_draft_next_stage", next.error);
      deps.log("log", {
        ...base,
        resultado: "proxima_etapa",
        etapa: STAGE_FICHA_READY,
        tokens_in: tokensIn,
        tokens_out: tokensOut,
        ms: deps.now() - started,
      });
      return "next";
    }

    // origem: legenda e tipo do post, ou o roteiro; e a conta do gatilho
    let gen: GenInput;
    let trigger: TriggerCtx;
    if (draft.source_type === "post") {
      const media = draft.media_id
        ? await deps.service.media(draft.workspace_id, draft.media_id, ms(FINISH_RESERVE_MS))
        : null;
      if (!media || !draft.media_id) return await fail("no_post", "sem_post");
      const caption = (media.caption ?? "").trim();
      if (!caption) return await fail("no_caption", "sem_legenda");
      gen = { sourceType: "post", mediaType: media.media_type, text: caption };
      trigger = { accountId: media.ig_account_id, mediaId: draft.media_id };
    } else {
      const text = (draft.source_text ?? "").trim();
      const accountId = await deps.service.firstAccount(draft.workspace_id, ms(FINISH_RESERVE_MS));
      if (!accountId) return await fail("no_account", "sem_conta");
      gen = { sourceType: "roteiro", mediaType: null, text };
      trigger = { accountId, mediaId: null };
    }

    // plano guardado por uma tentativa anterior: não chama a IA de novo
    const savedPlan = draft.ai_plan !== null && draft.ai_plan !== undefined;
    let plan: unknown;
    if (savedPlan) {
      plan = draft.ai_plan;
      tokensIn = draft.tokens_in ?? 0;
      tokensOut = draft.tokens_out ?? 0;
    } else {
      const timeoutMs = Math.min(AI_TIMEOUT_MS, deadline - deps.now() - DB_RESERVE_MS);
      if (timeoutMs < MIN_AI_MS) return await transient("timeout", "prazo");
      const result = await deps.generate(gen, timeoutMs);
      tokensIn = result.tokensIn;
      tokensOut = result.tokensOut;
      if (!result.ok) {
        if (result.kind === "rate_limit") return await transient("rate_limit", result.code);
        if (result.kind === "timeout") return await transient("timeout", result.code);
        if (result.kind === "transient") return await transient("generic", result.code);
        // recusa do modelo: failed com o motivo genérico, sem outro modelo
        if (result.kind === "refused") return await fail("generic", result.code);
        if (result.kind === "invalid") return await fail("invalid", result.code);
        return await fail("generic", result.code);
      }
      plan = result.plan;
    }

    const graph = buildGraph(plan, gen.text, trigger);
    const errors = graph ? graphErrors(graph) : [{ code: "invalid_shape" }];
    if (errors.length > 0) {
      deps.log("warn", { ...base, etapa: "validacao", erros: [...new Set(errors.map((e) => e.code))] });
      return await fail("invalid", "grafo_invalido");
    }

    // plano não gravado: segue com o plano em memória; se o fluxo também falhar, nunca retenta (retentar chamaria a
    // IA de novo)
    let planKept = savedPlan;
    if (!savedPlan) {
      try {
        await deps.service.savePlan(draftId, job.workspace_id, plan, tokensIn, tokensOut, ms(FINISH_RESERVE_MS));
        planKept = true;
      } catch (err) {
        deps.log("error", { ...base, etapa: "ai_plan", codigo: codeOf(err) });
      }
    }
    // sem plano gravado: erro passageiro pode ter vindo depois do commit, então relê o draft (feito com fluxo: done);
    // senão draft failed (erro só no log; a fail_orphan_ai_flow_drafts fecha o draft depois) e o job sempre sem retry
    const failNoPlan = async (err: unknown): Promise<Outcome> => {
      const code = codeOf(err);
      deps.log("error", { ...base, etapa: "create_ai_draft_flow", codigo: code });
      if (isTransientDb(err)) {
        try {
          const state = await deps.service.draftState(draftId, job.workspace_id, ms(0));
          if (state?.status === "done" && state.flow_id) {
            await finish(true, null, false);
            deps.log("log", {
              ...base,
              resultado: "done",
              flow_id: state.flow_id,
              plano_guardado: false,
              releitura: true,
              tokens_in: tokensIn,
              tokens_out: tokensOut,
              ms: deps.now() - started,
            });
            return "done";
          }
        } catch (e) {
          deps.log("error", { ...base, etapa: "releitura", codigo: codeOf(e) });
        }
      }
      try {
        await deps.service.draftFailed(draftId, job.workspace_id, MESSAGES.generic, tokensIn, tokensOut, ms(0));
      } catch (e) {
        deps.log("error", { ...base, etapa: "draft_failed", codigo: codeOf(e) });
      }
      await finish(false, code, false);
      deps.log("warn", { ...base, resultado: "failed", motivo: "generic", codigo: code, tokens_in: tokensIn, tokens_out: tokensOut });
      return "failed";
    };
    const createFailed = (err: unknown) => (planKept ? saveFailed("create_ai_draft_flow", err) : failNoPlan(err));
    let created: { data: unknown; error: DbError | null };
    try {
      created = await deps.service.rpc("create_ai_draft_flow", {
        p_draft_id: draftId,
        p_job_id: job.id,
        p_claim_token: job.claim_token,
        p_name: flowName(gen.text),
        p_graph: graph,
        p_tokens_in: tokensIn,
        p_tokens_out: tokensOut,
      }, ms(FINISH_RESERVE_MS));
    } catch (err) {
      return await createFailed(err);
    }
    if (created.error) return await createFailed(created.error);
    await finish(true, null, false);
    deps.log("log", {
      ...base,
      resultado: "done",
      flow_id: typeof created.data === "string" ? created.data : null,
      plano_guardado: savedPlan,
      tokens_in: tokensIn,
      tokens_out: tokensOut,
      ms: deps.now() - started,
    });
    return "done";
  } catch (err) {
    // erro de banco no meio: retenta pela fila (o claim é do job; o draft fica running até a próxima tentativa)
    deps.log("error", { ...base, etapa: "processamento", codigo: codeOf(err) });
    try {
      return await transient("generic", codeOf(err));
    } catch (inner) {
      deps.log("error", { ...base, etapa: "falha", codigo: codeOf(inner) });
      return "retry";
    }
  }
}

// erros do validador do mw-flow-save, na mesma ordem; anexo nunca vem da IA: qualquer um é recusado (arquivo que não
// existe no workspace)
export function graphErrors(graph: Record<string, unknown>): Pick<FlowGraphError, "code">[] {
  const result = validateFlowGraph(graph);
  if (!result.ok) return result.errors;
  const assets = attachmentAssetIds(result.graph);
  return [...checkChannelLimits(result.graph), ...(assets.length > 0 ? attachmentErrors(result.graph, new Map()) : [])];
}

export type TriggerCtx = { accountId: string; mediaId: string | null };

// Monta o grafo do plano da IA: gatilho de comentário (post: o post escolhido; roteiro: o próximo post publicado),
// resposta pública se houver e as mensagens em sequência. Link só se o endereço está escrito na origem (a IA não
// inventa link). Plano fora do formato: null.
export function buildGraph(plan: unknown, sourceText: string, trigger: TriggerCtx): Record<string, unknown> | null {
  if (!isObj(plan)) return null;
  const keywords = strings(plan.keywords);
  const replies = strings(plan.public_replies);
  const messages = Array.isArray(plan.messages) ? plan.messages : null;
  if (!keywords || !replies || !messages || !messages.every(isObj)) return null;

  const triggerData: Record<string, unknown> = {
    kind: "ig_comment",
    ig_account_id: trigger.accountId,
    keywords,
    match_mode: "contains",
    ...(trigger.mediaId ? { post_mode: "specific", media_id: trigger.mediaId } : { post_mode: "next" }),
  };
  const nodes: Record<string, unknown>[] = [{ id: "t1", type: "trigger", data: triggerData }];
  if (replies.length > 0) nodes.push({ id: "r1", type: "public_reply", data: { variants: replies } });
  messages.forEach((m, i) => {
    if (typeof m.text !== "string") return;
    const url = typeof m.link_url === "string" ? m.link_url.trim() : "";
    const title = typeof m.link_title === "string" ? m.link_title.trim() : "";
    const data: Record<string, unknown> = { text: m.text };
    if (url && title && sourceText.includes(url)) data.buttons = [{ id: `l${i + 1}`, title, type: "url", url }];
    nodes.push({ id: `m${i + 1}`, type: "send_message", data });
  });
  if (nodes.length - (replies.length > 0 ? 2 : 1) !== messages.length) return null;

  nodes.forEach((n, i) => (n.position = { x: 0, y: i * 160 }));
  const edges = nodes.slice(1).map((n, i) => ({ id: `e${i + 1}`, source: String(nodes[i].id), target: String(n.id) }));
  return { schema_version: 1, nodes, edges };
}

// "Rascunho IA: " + o começo da origem, espaços juntados, até 40 caracteres, aparado
export function flowName(sourceText: string): string {
  const start = [...sourceText.replace(/\s+/g, " ").trim()].slice(0, NAME_SOURCE_MAX).join("").trim();
  return `${NAME_PREFIX}${start}`.trim();
}

function strings(value: unknown): string[] | null {
  return Array.isArray(value) && value.every((v) => typeof v === "string") ? value as string[] : null;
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
