// Worker do WhatsApp (B4.2c, docs/design/B4.2-grupos-whatsapp.md seções 4.1, 4.2 e 5), com banco, Evolution e relógio
// injetados para teste. Chamado pelo cron mw-wa-worker a cada 1 min com o header x-mw-cron-secret: sem o segredo certo
// responde 401 antes de qualquer RPC. Depois chama enqueue_wa_maintenance (sincronização diária, perfil sem nome e
// limpeza de instância expirada) e pega um job por vez, só dos kinds do WhatsApp (KINDS; o mw-job-worker pega os do
// mapa dele e o mw-email-worker o dele, conferido em kinds.test.ts), até 20 por execução ou o fim do orçamento de 50 s.
// Um job só começa com 30 s de sobra: a lista de grupos leva cerca de 20 s (decisão 009). Ações:
// - wa_group_sync: fetchAllGroups sem participantes → apply_wa_group_sync (empty_ignored vai para o log);
// - wa_group_members: findGroupInfos do grupo (nome atual e membros na mesma resposta) → apply_wa_group_members em
//   lotes de 500 com a mesma hora de início (B11e: o horário do banco pela wa_sync_ticket, pedido antes do
//   findGroupInfos); lista vazia não é gravada (tiraria todo mundo do grupo) e vai para o log;
// - wa_profile_fetch: fetchInstances com instanceName (só a instância pedida vale) e, sem nome, fetchProfile →
//   set_wa_profile_name; nos dois, o número da resposta tem de ser o da conta;
// - wa_instance_cleanup: confere de novo a conta e só apaga instância com o prefixo mw- igual à da conta →
//   mark_wa_instance_deleted;
// - B22d, wa_group_picture: a foto do grupo copiada para o bucket privado mw-group-pictures (o link da Evolution
//   expira): enfileirado pela enqueue_wa_group_pictures depois da apply_wa_group_sync (só o grupo cuja foto mudou);
//   baixa o link guardado (só https do WhatsApp, até 1 MB, imagem), sobe com um nome opaco e grava pela
//   set_wa_group_picture; o objeto anterior é apagado. Sem foto, limpa. Foto que não baixa termina sem gravar.
// Conta fora de connected: termina ok sem gravar. Grupos, membros e perfil conferem antes o connectionState (B4.2c2):
// fora de open termina ok sem gravar, com log; instância que não existe (404) é falha sem repetir, com log. Evolution: 429
// reagenda em 60 s sem gastar tentativa; rede, timeout e 5xx voltam com retry (backoff do finish_job); outro 4xx ou
// formato inesperado é definitivo. Log só com ids, etapa, status e contagens: nunca instância, telefone, JID, nome ou
// corpo de resposta.
// MW_WA_SYNC_ONLY_PREFIX (syncOnlyPrefix) é obrigatório (B4.2c2, B4.2c3): sem ele grupos, membros e perfil terminam sem
// chamar a Evolution ("sincronização desligada"; só a limpeza de instância roda); com ele, só grupos com o nome nesse
// prefixo, e membros só de grupo cujo nome atual está no prefixo. Liberar é a L.38.
// L.38: a conta liberada pela Wolf (sync_released_at, com o número de agora igual ao liberado) sai do filtro: todos
// os grupos, membros e perfil, com ou sem o prefixo; a desligada segue o prefixo como antes.
// B4.2c3: connectionState só vale com a instância pedida e estado conhecido; fetchInstances só com exatamente a
// instância pedida; resposta 2xx fora do formato é definitiva. Todo não-2xx passa pelo classificador: 404 definitivo,
// 429 reagenda, o resto (401, 403, outros 4xx, 5xx, rede) repete pelo backoff da fila até dead.
// B4.2c4: o nome em cache não prova que o grupo ainda é de teste: membros só depois do nome atual (findGroupInfos) no
// prefixo, conferido o id do grupo; fora do prefixo, mark_wa_group_out_of_filter zera o cache e nada de membros é
// gravado. Perfil só com o número da resposta (ownerJid do fetchInstances; wuid e numberExists do fetchProfile) igual ao
// da conta; ausente ou divergente é definitivo sem gravar. groups_limit da apply_wa_group_members (teto de 500 ativos)
// termina ok sem gravar. Código de erro por lista permitida (codeOf).
// B4.2g: depois do enqueue_wa_maintenance, o enqueue_wa_group_sends (disparos agendados que começam, partes presas
// em sending viram unknown, um job wa_group_send por conta com grupo a enviar); o wa_group_send é o envio de um grupo
// (send.ts), governado pelo wa_group_send_gate e não pelo MW_WA_SYNC_ONLY_PREFIX.
// B4.2a2d: prazo absoluto de 140 s por invocação, contado da entrada (budget.ts): cada chamada ao banco e à Evolution
// recebe só o que sobra menos a reserva do resultado e do finish_job; o que não cabe não começa (o job é reagendado
// sem gastar tentativa) e o finish_job sempre roda. Corpo da Evolution com teto de bytes (evolution-groups.ts).
// B4.2a2e: o finish_job repete falha passageira com o mesmo claim_token dentro do prazo da invocação (finishJob).
// B19a: wa_group_create é uma posição de um grupo automático, governado pela wa_group_create_gate (a claim confere a
// trava, a conta e o teto) e não pelo MW_WA_SYNC_ONLY_PREFIX: create uma vez com a tentativa já gravada, depois as
// regras, o convite e a foto, cada etapa gravada; a contagem do wa_group_members vai para a wa_rotation_after_count.
import {
  callMs,
  DB_CALL_MS,
  INVOCATION_MS,
  MIN_DB_MS,
  MIN_LIST_MS,
  MIN_READ_MS,
  RESULT_RESERVE_MS,
} from "./budget.ts";
import { sendGroup } from "./send.ts";
import {
  connectionState,
  CREATE_TIMEOUT_MS,
  createdGroupJid,
  createGroup,
  deleteInstance,
  fetchAllGroups,
  fetchInstances,
  fetchProfile,
  findGroupInfos,
  groupInfo,
  type GroupsConfig,
  type GroupSetting,
  type GroupsResponse,
  INSTANCE_PREFIX,
  connectionInfo,
  instanceProfile,
  inviteCode,
  inviteCodeOf,
  isOk,
  LONG_TIMEOUT_MS,
  parseGroups,
  profileIdentity,
  TIMEOUT_MS,
  updateGroupPicture,
  updateGroupSetting,
} from "./evolution-groups.ts";

export type DbError = { code?: string; message: string };
export type RpcResult = { data: unknown; error: DbError | null };
// B4.2a2d: o signal é o prazo da chamada (o que sobra da invocação, até 10 s)
export type Rpc = (fn: string, args: Record<string, unknown>, signal?: AbortSignal) => Promise<RpcResult>;
export type AccountRow = {
  id: string;
  workspace_id: string;
  provider: string;
  status: string;
  status_reason: string | null;
  phone: string | null;
  evolution_instance: string | null;
  evolution_deleted_at: string | null;
  status_event_at: string;
  // L.38: liberação da conta pela Wolf (ausente nos testes antigos = desligada)
  sync_released_at?: string | null;
  sync_released_phone?: string | null;
};
export type GroupRow = {
  id: string;
  workspace_id: string;
  wa_account_id: string;
  group_jid: string;
  subject: string | null;
  // B22d: o link da foto na Evolution (da sincronização) e a chave da foto já copiada
  picture_url?: string | null;
  picture_key?: string | null;
};
export type LogFn = (level: "log" | "warn" | "error", entry: Record<string, unknown>) => void;
export type Config = { budgetMs: number; jobReserveMs: number; maxJobs: number; invocationMs: number };
export type Deps = {
  cronSecret: string;
  rpc: Rpc;
  // linhas pelo id e pelo workspace do job (service_role); lançam em erro de banco; signal = prazo da chamada
  account(id: string, workspaceId: string, signal?: AbortSignal): Promise<AccountRow | null>;
  group(id: string, workspaceId: string, signal?: AbortSignal): Promise<GroupRow | null>;
  evolution: GroupsConfig;
  // B4.2a2d: signal do prazo das chamadas ao banco (padrão AbortSignal.timeout; o teste usa o relógio injetado)
  signalFor?: (ms: number) => AbortSignal;
  // B4.2g: URL assinada do Storage para a mídia do disparo (null em erro); nunca gravada nem logada
  signedUrl(bucket: string, path: string, seconds: number): Promise<string | null>;
  // B22d: a foto do grupo: baixa (null quando não é imagem, passa de maxBytes, expirou ou não respondeu em ms), grava e
  // apaga no bucket privado (as 2 lançam em erro)
  fetchPicture(url: string, maxBytes: number, ms: number): Promise<{ bytes: Uint8Array; type: string } | null>;
  storePicture(path: string, bytes: Uint8Array, type: string): Promise<void>;
  removePicture(path: string): Promise<void>;
  syncOnlyPrefix: string;
  log: LogFn;
  now: () => number;
  // B4.2a2e: espera entre as tentativas do finish_job (padrão setTimeout; o teste anda o relógio injetado)
  sleep?: (ms: number) => Promise<void>;
  config?: Partial<Config>;
};
// attempts e max_attempts vêm da claim_jobs (o wa_group_send pausa o disparo na última tentativa)
export type Job = {
  id: number;
  workspace_id: string | null;
  kind: string;
  payload: unknown;
  claim_token: string;
  attempts?: number;
  max_attempts?: number;
};
// B4.2a2b: chamada à Evolution sem resposta, por lista permitida; B4.2a2d: corpo acima do teto
type Falha = "prazo_estourado" | "erro_de_rede" | "resposta_grande";
const FALHA_TEXTO: Record<Falha, string> = {
  prazo_estourado: "prazo estourado",
  erro_de_rede: "erro de rede",
  resposta_grande: "resposta acima do teto",
};
type Outcome =
  | { ok: true; note: string }
  | { ok: false; retry: boolean; error: string; falha?: Falha; chamada_ms?: number }
  | { rescheduleAt: Date; note: string };
export type Summary = {
  requestId: string;
  enfileirados: number | null;
  // B4.2d: código da falha da manutenção (codeOf, lista permitida), nunca a mensagem; ausente quando deu certo
  enqueue_codigo?: string;
  // B4.2g: código da falha do enqueue_wa_group_sends, ausente quando deu certo
  disparos_codigo?: string;
  pegos: number;
  concluidos: number;
  falhas: number;
  reagendados: number;
  not_owner: number;
  duracao_ms: number;
};

export const KINDS = ["wa_group_sync", "wa_group_members", "wa_profile_fetch", "wa_instance_cleanup", "wa_group_send",
  "wa_group_create", "wa_group_picture"];
// B4.2a2c: o wa_group_sync só é pego como 1º job da invocação (as claims seguintes vêm sem ele) e o laço para depois
// dele. B4.2a2d: o tempo de cada chamada sai do prazo absoluto da invocação (INVOCATION_MS, 140 s, abaixo dos 150 s do
// cron e da Edge): o connectionState até 5 s (SYNC_STATE_TIMEOUT_MS) e o fetchAllGroups até 120 s (LONG_TIMEOUT_MS),
// cada um limitado ao que sobra menos a reserva do apply_wa_group_sync e do finish_job; a conta antiga de 142 s
// supunha 1 s para enqueue, claim e leitura da conta, sem limitá-las.
export const KINDS_AFTER_FIRST = KINDS.filter((k) => k !== "wa_group_sync");
export const SYNC_STATE_TIMEOUT_MS = 5_000;
// portão de início: um job só começa nos primeiros 10 s (budgetMs - jobReserveMs) desde a entrada; invocationMs é o
// prazo absoluto de todas as chamadas
export const DEFAULT_CONFIG: Config = { budgetMs: 50_000, jobReserveMs: 40_000, maxJobs: 20, invocationMs: INVOCATION_MS };
export const MEMBERS_BATCH = 500;
const RATE_LIMIT_RESCHEDULE_S = 60;
const CLEANUP_AFTER_MS = 24 * 60 * 60 * 1000;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const encoder = new TextEncoder();

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
    if (!deps.cronSecret || !(await secretMatches(req.headers.get("x-mw-cron-secret") ?? "", deps.cronSecret))) {
      return new Response("unauthorized", { status: 401 });
    }
    const { summary, error } = await runWorker(crypto.randomUUID(), deps);
    if (error) {
      deps.log("error", { msg: "mw-wa-worker: erro", ...summary, ...errorFields(error, "execução") });
      return Response.json({ ...summary, erro: "failed" }, { status: 500 });
    }
    deps.log("log", { msg: "mw-wa-worker: resumo", ...summary });
    return Response.json(summary);
  };
}

export async function runWorker(requestId: string, deps: Deps): Promise<{ summary: Summary; error: unknown }> {
  const cfg = { ...DEFAULT_CONFIG, ...deps.config };
  const started = deps.now();
  const summary: Summary = {
    requestId,
    enfileirados: null,
    pegos: 0,
    concluidos: 0,
    falhas: 0,
    reagendados: 0,
    not_owner: 0,
    duracao_ms: 0,
  };
  // B4.2a2d: prazo absoluto contado da entrada (o tempo dos enqueues e das claims entra na conta)
  const ctx: Ctx = { deps, requestId, deadline: started + cfg.invocationMs };
  if (deps.syncOnlyPrefix) {
    deps.log("warn", { msg: "mw-wa-worker: filtro de teste ativo (MW_WA_SYNC_ONLY_PREFIX)", requestId });
  }

  try {
    // secundário: sem enqueue, os jobs que já estão na fila seguem
    const enq = await timed(ctx, "enqueue_wa_maintenance", {});
    if (enq.error) {
      // no resumo também: o cron roda sozinho e o log das Edges não é lido pela Management API
      summary.enqueue_codigo = codeOf(enq.error);
      deps.log("error", {
        msg: "mw-wa-worker: enqueue falhou",
        requestId,
        etapa: "enqueue_wa_maintenance",
        categoria: "banco",
        codigo: summary.enqueue_codigo,
      });
    }
    else summary.enfileirados = typeof enq.data === "number" ? enq.data : null;
    // B4.2g: secundário também (os jobs de envio já na fila seguem)
    const sends = await timed(ctx, "enqueue_wa_group_sends", {});
    if (sends.error) {
      summary.disparos_codigo = codeOf(sends.error);
      deps.log("error", {
        msg: "mw-wa-worker: enqueue dos disparos falhou",
        requestId,
        etapa: "enqueue_wa_group_sends",
        categoria: "banco",
        codigo: summary.disparos_codigo,
      });
    }

    while (summary.pegos < cfg.maxJobs && started + cfg.budgetMs - deps.now() > cfg.jobReserveMs) {
      // B4.2a2d: sem tempo para a claim, o resultado e o finish de um job, nenhum job novo é pego
      if (left(ctx) < DB_CALL_MS + RESULT_RESERVE_MS) break;
      // B4.2a2c: o wa_group_sync só entra na 1ª claim; depois dele, nenhum outro job nesta invocação
      const kinds = summary.pegos === 0 ? KINDS : KINDS_AFTER_FIRST;
      const claimed = await call(ctx, "claim_jobs", { p_kinds: kinds, p_limit: 1, p_per_workspace: 1 });
      const job = Array.isArray(claimed) ? claimed[0] as Job | undefined : undefined;
      if (!job) break;
      summary.pegos++;
      await finish(ctx, job, await runJob(ctx, job), summary);
      if (job.kind === "wa_group_sync") break;
    }
  } catch (err) {
    summary.duracao_ms = deps.now() - started;
    return { summary, error: err };
  }
  summary.duracao_ms = deps.now() - started;
  return { summary, error: null };
}

// deadline: fim absoluto da invocação (ms, no relógio de deps.now)
type Ctx = { deps: Deps; requestId: string; deadline: number };
const left = (ctx: Ctx) => ctx.deadline - ctx.deps.now();
// sem tempo para a próxima chamada: o job volta para a fila sem gastar tentativa, nada cortado no meio
const NO_TIME = "sem tempo na invocação";
const noTime = (ctx: Ctx, etapa: string): Outcome => ({ rescheduleAt: new Date(ctx.deps.now()), note: `${NO_TIME} (${etapa})` });

async function finish(ctx: Ctx, job: Job, outcome: Outcome, summary: Summary): Promise<void> {
  const base = { requestId: ctx.requestId, workspace_id: job.workspace_id, job_id: job.id, kind: job.kind };
  let res: unknown;
  if ("rescheduleAt" in outcome) {
    // L.49: a mesma conferência do finish_job (B4.2a2f): sem 1 s para a chamada terminar dentro dos 140 s, não chama; a
    // invocação termina e o job fica para a retomada da claim_jobs (10 min)
    if (left(ctx) < MIN_DB_MS) throw new StepError("reschedule_job", "banco", "sem_tempo");
    res = await call(ctx, "reschedule_job", {
      p_id: job.id,
      p_claim_token: job.claim_token,
      p_run_at: outcome.rescheduleAt.toISOString(),
    });
    if (res !== "not_owner") summary.reagendados++;
    ctx.deps.log("log", { msg: "mw-wa-worker: reagendado", ...base, motivo: outcome.note });
  } else {
    res = await finishJob(ctx, job, {
      p_id: job.id,
      p_claim_token: job.claim_token,
      p_ok: outcome.ok,
      p_error: outcome.ok ? null : outcome.error,
      p_retry: outcome.ok ? true : outcome.retry,
    });
    if (res !== "not_owner") {
      if (outcome.ok) summary.concluidos++;
      else summary.falhas++;
    }
    ctx.deps.log(outcome.ok ? "log" : "warn", {
      msg: outcome.ok ? "mw-wa-worker: concluído" : "mw-wa-worker: falhou",
      ...base,
      ...(outcome.ok ? { resultado: outcome.note } : { erro: outcome.error, retry: outcome.retry }),
      // código e duração em campos próprios (nunca instância, URL, chave ou corpo)
      ...(!outcome.ok && outcome.falha ? { falha: outcome.falha, chamada_ms: outcome.chamada_ms } : {}),
    });
  }
  if (res === "not_owner") {
    summary.not_owner++;
    ctx.deps.log("warn", { msg: "mw-wa-worker: not_owner", ...base });
  }
}

// B4.2a2e (achado do Codex na B4.2a2d, 754e960): o finish_job repete só falha passageira, com o mesmo claim_token, espera
// crescente e só se a próxima tentativa couber no prazo da invocação (a reserva do resultado e do finish). Repetir é
// seguro: o finish_job só age com o job running e o mesmo token e limpa o token ao aplicar (20260924195257:83-106); a
// tentativa depois de um finish já aplicado (prazo estourado depois de mandar) devolve not_owner sem efeito. Definitivo
// (4xx do PostgREST, SQLSTATE de dado, permissão ou objeto) não repete. Esgotado: a invocação termina sem novo envio; o
// job preso volta pela claim_jobs depois de 10 min e o resultado do envio já está gravado (não reenvia)
const FINISH_WAITS_MS = [250, 500, 1_000, 2_000];
// passageiro: sem código (rede ou gateway sem corpo do PostgREST), prazo da chamada, exceção de transporte, PostgREST sem
// banco (PGRST000 a PGRST003, 503/504), conexão, cancelado pelo tempo ou pelo operador, serialização, deadlock e
// conexões esgotadas
const FINISH_TRANSIENT = ["", "prazo", "TypeError", "AbortError", "TimeoutError", "PGRST000", "PGRST001", "PGRST002",
  "PGRST003", "08000", "08003", "08006", "57014", "57P01", "40001", "40P01", "53300"];

async function finishJob(ctx: Ctx, job: Job, args: Record<string, unknown>): Promise<unknown> {
  for (let tentativa = 1;; tentativa++) {
    // B4.2a2f (achado do Codex na B4.2a2e, f20b255): o prazo é conferido antes de cada chamada, também depois da espera
    // (o timer pode acordar atrasado); sem 1 s para a chamada terminar dentro dos 140 s, não chama: a invocação termina
    // sem novo envio e o job fica para a retomada da claim_jobs
    if (left(ctx) < MIN_DB_MS) throw new StepError("finish_job", "banco", "sem_tempo");
    let raw: string;
    let codigo: string;
    try {
      const { data, error } = await timed(ctx, "finish_job", args);
      if (!error) return data;
      raw = rawCode(error);
      codigo = codeOf(error);
    } catch (err) {
      // exceção do cliente (rede): o db() já a trocou pelo código da etapa
      codigo = err instanceof StepError ? err.codigo : codeOf(err);
      raw = codigo === "desconhecido" ? "" : codigo;
    }
    const wait = FINISH_WAITS_MS[tentativa - 1];
    if (!FINISH_TRANSIENT.includes(raw) || wait === undefined || left(ctx) - wait < MIN_DB_MS) {
      throw new StepError("finish_job", "banco", codigo);
    }
    ctx.deps.log("warn", {
      msg: "mw-wa-worker: finish_job falhou, repetindo",
      requestId: ctx.requestId,
      job_id: job.id,
      codigo,
      tentativa,
    });
    await (ctx.deps.sleep ?? ((ms) => new Promise((r) => setTimeout(r, ms))))(wait);
  }
}

// código cru do erro do PostgREST só para comparar com a lista (nunca vai para o log); ausente ou ilegível = ""
function rawCode(err: DbError): string {
  try {
    const code = err.code;
    return typeof code === "string" ? code : "";
  } catch {
    return "";
  }
}

// exceção (banco) vira falha com retry
async function runJob(ctx: Ctx, job: Job): Promise<Outcome> {
  const p = job.payload as Record<string, unknown> | null;
  const accountId = typeof p?.wa_account_id === "string" ? p.wa_account_id : "";
  const groupId = typeof p?.group_id === "string" ? p.group_id : "";
  const rotationGroupId = typeof p?.rotation_group_id === "string" ? p.rotation_group_id : "";
  if (!KINDS.includes(job.kind) || !UUID_RE.test(accountId) || !UUID_RE.test(job.workspace_id ?? "")
    || ((job.kind === "wa_group_members" || job.kind === "wa_group_picture") && !UUID_RE.test(groupId))
    || (job.kind === "wa_group_create" && !UUID_RE.test(rotationGroupId))) {
    return { ok: false, retry: false, error: "payload inválido" };
  }
  try {
    const signal = dbSignal(ctx);
    if (!signal) return noTime(ctx, "conta");
    const account = await db("conta", () => ctx.deps.account(accountId, job.workspace_id as string, signal), signal);
    if (!account || account.provider !== "evolution" || !account.evolution_instance) {
      return { ok: true, note: "sem conta" };
    }
    if (job.kind === "wa_instance_cleanup") return await cleanup(ctx, job, account);
    // B4.2g: a claim confere a conta (fora de connected pausa os disparos) e o gate; o filtro de sincronização não vale
    if (job.kind === "wa_group_send") {
      return await sendGroup({
        requestId: ctx.requestId,
        rpc: (fn, args) => call(ctx, fn, args),
        evolution: ctx.deps.evolution,
        signedUrl: (bucket, path, seconds) => ctx.deps.signedUrl(bucket, path, seconds),
        log: ctx.deps.log,
        left: () => left(ctx),
        now: ctx.deps.now,
      }, { ...job, workspace_id: job.workspace_id as string }, account);
    }
    if (account.status !== "connected") return { ok: true, note: `conta ${account.status}` };
    // B19a: governado pela trava de criação (na claim), não pelo filtro de sincronização
    if (job.kind === "wa_group_create") return await rotationGroup(ctx, job, account, rotationGroupId);
    // L.39: a sincronização diária confere o connectionState antes do filtro (só leitura na Evolution): a instância que
    // não existe mais desconecta a conta com aviso também sem o MW_WA_SYNC_ONLY_PREFIX
    if (job.kind === "wa_group_sync") {
      const notOpen = await checkOpen(ctx, job, account, syncStateConfig(ctx.deps.evolution).timeoutMs);
      if (notOpen) return notOpen;
    }
    // fechado por padrão: sem o prefixo e sem a liberação da conta (L.38), nada que grava dado vindo da Evolution roda
    if (!ctx.deps.syncOnlyPrefix && !released(account)) {
      ctx.deps.log("warn", {
        msg: "mw-wa-worker: sincronização desligada",
        requestId: ctx.requestId,
        job_id: job.id,
        kind: job.kind,
      });
      return { ok: true, note: "sincronização desligada" };
    }
    if (job.kind === "wa_group_sync") return await syncGroups(ctx, job, account);
    if (job.kind === "wa_group_members") return await syncMembers(ctx, job, account, groupId);
    if (job.kind === "wa_group_picture") return await copyPicture(ctx, job, account, groupId);
    return await fetchProfileName(ctx, job, account);
  } catch (err) {
    // texto fixo por etapa com o código; nunca a mensagem do erro (vai para o log e para jobs.last_error)
    return {
      ok: false,
      retry: true,
      error: err instanceof StepError
        ? err.message
        : `erro inesperado em ${job.kind} (${codeOf(err)})`,
    };
  }
}

// auditoria 14/11: algum texto do corpo cita a instância entre aspas
function citesInstance(body: unknown, instance: string): boolean {
  if (typeof body === "string") return body.includes(`"${instance}"`);
  if (Array.isArray(body)) return body.some((x) => citesInstance(x, instance));
  if (typeof body === "object" && body !== null) return Object.values(body).some((x) => citesInstance(x, instance));
  return false;
}

// conta connected no banco pode não estar open na Evolution (sessão restaurada, instância apagada no painel); null = open.
// B4.2a2d: o prazo é o padrão (defaultMs) limitado ao que sobra da invocação menos a reserva; sem tempo, reagenda
async function checkOpen(
  ctx: Ctx,
  job: Job,
  account: AccountRow,
  defaultMs = ctx.deps.evolution.timeoutMs ?? TIMEOUT_MS,
): Promise<Outcome | null> {
  const instance = account.evolution_instance as string;
  const cfg = evoCfg(ctx, defaultMs, MIN_READ_MS);
  if (!cfg) return noTime(ctx, "connectionState");
  const res = await connectionState(cfg, instance);
  const base = { requestId: ctx.requestId, job_id: job.id, wa_account_id: account.id };
  // L.39: 404 com corpo JSON da Evolution é a instância que não existe mais: a conta connected vira disconnected
  // (instance_missing) com o aviso do close. 404 sem corpo JSON (proxy, URL errada) segue como falha, sem desconectar.
  // Auditoria 14/11: só o 404 que cita a instância pedida entre aspas (The "<instância>" instance does not exist); o 404
  // genérico, mesmo com a instância no caminho ("Cannot GET /instance/connectionState/<instância>"), não desconecta
  if (res.status === 404 && typeof res.body === "object" && res.body !== null && !Array.isArray(res.body) &&
    citesInstance(res.body, instance)) {
    const marked = await call(ctx, "mark_wa_account_missing", { p_wa_account_id: account.id, p_instance: instance });
    ctx.deps.log("error", { msg: "mw-wa-worker: instância não existe na Evolution", ...base, desconectada: marked === true });
    return { ok: true, note: `instância não existe na Evolution${marked === true ? ": conta desconectada" : ", conta mudou"}` };
  }
  if (!isOk(res.status)) return provider(ctx, job, "connectionState", res);
  const info = connectionInfo(res.body);
  if (!info) {
    ctx.deps.log("error", { msg: "mw-wa-worker: connectionState com resposta fora do formato", ...base });
    return { ok: false, retry: false, error: "Evolution connectionState: resposta inesperada" };
  }
  if (info.instanceName !== instance) {
    ctx.deps.log("error", { msg: "mw-wa-worker: connectionState de outra instância", ...base });
    return { ok: false, retry: false, error: "Evolution connectionState: instância diferente na resposta" };
  }
  if (info.state === "open") return null;
  ctx.deps.log("warn", {
    msg: "mw-wa-worker: conta connected no banco, não open na Evolution",
    ...base,
    estado: info.state,
  });
  return { ok: true, note: `não open na Evolution (${info.state})` };
}

// B4.2a2c: na sincronização, o connectionState tem prazo de no máximo 5 s (sobra para os 120 s do fetchAllGroups)
export function syncStateConfig(cfg: GroupsConfig): GroupsConfig {
  return { ...cfg, timeoutMs: Math.min(cfg.timeoutMs ?? SYNC_STATE_TIMEOUT_MS, SYNC_STATE_TIMEOUT_MS) };
}

// L.38: conta liberada pela Wolf, valendo só com o número de agora igual ao liberado (reconectada com outro número volta
// a filtrar)
function released(account: AccountRow): boolean {
  return !!account.sync_released_at && !!account.phone && account.sync_released_phone === account.phone;
}

// L.38: o grupo passa no filtro: conta liberada, ou nome no MW_WA_SYNC_ONLY_PREFIX
function inFilter(ctx: Ctx, account: AccountRow, subject: string | null | undefined): boolean {
  return released(account) || (ctx.deps.syncOnlyPrefix !== "" && subject?.startsWith(ctx.deps.syncOnlyPrefix) === true);
}

// o connectionState já foi conferido no runJob (L.39)
async function syncGroups(ctx: Ctx, job: Job, account: AccountRow): Promise<Outcome> {
  // B4.2a2d: a lista recebe o que sobra até 120 s, menos a reserva do apply e do finish; com menos de 60 s não começa
  const listCfg = evoCfg(ctx, ctx.deps.evolution.longTimeoutMs ?? LONG_TIMEOUT_MS, MIN_LIST_MS);
  if (!listCfg) return noTime(ctx, "fetchAllGroups");
  const res = await fetchAllGroups(listCfg, account.evolution_instance as string);
  if (!isOk(res.status)) return provider(ctx, job, "fetchAllGroups", res);
  let groups = parseGroups(res.body);
  if (!groups) return { ok: false, retry: false, error: "Evolution fetchAllGroups: formato inesperado" };
  // L.38: a conta liberada entra com todos os grupos (o teto de 500 e a ordem por tamanho são da apply)
  groups = groups.filter((g) => inFilter(ctx, account, g.subject));

  const applied = await timed(ctx, "apply_wa_group_sync", { p_wa_account_id: account.id, p_groups: groups });
  if (applied.error?.code === "P0002") return { ok: true, note: "sem conta" };
  if (applied.error) throw new StepError("apply_wa_group_sync", "banco", codeOf(applied.error));
  const out = applied.data as Record<string, unknown> | null;
  if (out?.result === "empty_ignored") {
    ctx.deps.log("warn", {
      msg: "mw-wa-worker: lista de grupos vazia ignorada",
      requestId: ctx.requestId,
      job_id: job.id,
      wa_account_id: account.id,
      filtro: !released(account),
    });
    return { ok: true, note: "empty_ignored" };
  }
  if (out?.result === "account_disconnected") return { ok: true, note: "conta desconectada" };
  if (out?.result !== "applied") throw new StepError("apply_wa_group_sync", "banco", "SEM_RESPOSTA");
  // B22d: as fotos que mudaram entram na fila (wa_group_picture); erro aqui (banco ou rede) só vai para o log: a
  // sincronização já foi gravada
  let picturesError: unknown = null;
  try {
    const pictures = await timed(ctx, "enqueue_wa_group_pictures", { p_wa_account_id: account.id });
    picturesError = pictures.error;
  } catch (err) {
    picturesError = err;
  }
  if (picturesError) {
    ctx.deps.log("warn", { msg: "mw-wa-worker: fila das fotos dos grupos falhou", requestId: ctx.requestId, job_id: job.id,
      codigo: codeOf(picturesError) });
  }
  return {
    ok: true,
    note: `grupos ${out.groups} de ${out.total}, fora ${out.left}, jobs de membros ${out.member_jobs}`,
  };
}

async function syncMembers(ctx: Ctx, job: Job, account: AccountRow, groupId: string): Promise<Outcome> {
  const signal = dbSignal(ctx);
  if (!signal) return noTime(ctx, "grupo");
  const group = await db("grupo", () => ctx.deps.group(groupId, account.workspace_id, signal), signal);
  if (!group || group.wa_account_id !== account.id) return { ok: true, note: "sem grupo" };
  const base = { requestId: ctx.requestId, job_id: job.id, group_id: group.id };
  // pré-filtro pelo nome em cache (job enfileirado antes de o grupo mudar de nome ou de o filtro mudar): sem chamar a
  // Evolution
  if (!inFilter(ctx, account, group.subject)) {
    ctx.deps.log("warn", { msg: "mw-wa-worker: grupo fora do filtro", ...base });
    return { ok: true, note: "grupo fora do filtro" };
  }
  const notOpen = await checkOpen(ctx, job, account);
  if (notOpen) return notOpen;
  // lida antes da chamada: evento aplicado depois disso vale mais que a lista. B11e: o horário vem do banco (ticket), o
  // mesmo relógio do received_at dos webhooks; o relógio da Edge não entra
  const startedAt = await call(ctx, "wa_sync_ticket", {});
  if (typeof startedAt !== "string" || Number.isNaN(Date.parse(startedAt))) {
    throw new StepError("wa_sync_ticket", "banco", "SEM_RESPOSTA");
  }
  // nome atual e membros na mesma resposta (o mesmo groupMetadata): sem janela de renomeação entre duas leituras
  const infoCfg = evoCfg(ctx, ctx.deps.evolution.timeoutMs ?? TIMEOUT_MS, MIN_READ_MS);
  if (!infoCfg) return noTime(ctx, "findGroupInfos");
  const res = await findGroupInfos(infoCfg, account.evolution_instance as string, group.group_jid);
  if (!isOk(res.status)) return provider(ctx, job, "findGroupInfos", res);
  const info = groupInfo(res.body);
  if (!info) return { ok: false, retry: false, error: "Evolution findGroupInfos: formato inesperado" };
  if (info.id !== group.group_jid) {
    ctx.deps.log("error", { msg: "mw-wa-worker: findGroupInfos de outro grupo", ...base });
    return { ok: false, retry: false, error: "Evolution findGroupInfos: grupo diferente na resposta" };
  }
  if (!inFilter(ctx, account, info.subject)) {
    // o nome novo não é gravado; com o cache zerado o webhook para de enfileirar e o próximo job nem chama a Evolution
    const marked = await call(ctx, "mark_wa_group_out_of_filter", {
      p_group_id: group.id,
      p_workspace_id: account.workspace_id,
    });
    ctx.deps.log("warn", { msg: "mw-wa-worker: grupo renomeado para fora do filtro", ...base });
    return { ok: true, note: `grupo fora do filtro (nome atual)${marked === true ? "" : ", cache já vazio"}` };
  }
  const participants = info.participants;
  if (participants.length === 0) {
    ctx.deps.log("warn", { msg: "mw-wa-worker: lista de participantes vazia ignorada", ...base });
    return { ok: true, note: "lista vazia ignorada" };
  }

  let upserted = 0;
  let saidas = 0;
  for (let i = 0; i < participants.length; i += MEMBERS_BATCH) {
    const applied = await timed(ctx, "apply_wa_group_members", {
      p_group_id: group.id,
      p_sync_started_at: startedAt,
      p_participants: participants.slice(i, i + MEMBERS_BATCH),
      p_last: i + MEMBERS_BATCH >= participants.length,
    });
    if (applied.error?.code === "P0002") return { ok: true, note: "sem grupo" };
    if (applied.error) throw new StepError("apply_wa_group_members", "banco", codeOf(applied.error));
    const out = applied.data as Record<string, unknown> | null;
    if (out?.result === "account_disconnected") return { ok: true, note: "conta desconectada" };
    if (out?.result === "groups_limit") {
      ctx.deps.log("warn", { msg: "mw-wa-worker: grupo fora dos 500 ativos, membros não gravados", ...base });
      return { ok: true, note: "teto de 500 grupos" };
    }
    if (out?.result !== "applied") throw new StepError("apply_wa_group_members", "banco", "SEM_RESPOSTA");
    upserted += Number(out.upserted) || 0;
    saidas += Number(out.left) || 0;
  }
  // B19a: grupo de um grupo automático: a contagem vai para a virada (secundário: erro só no log, os membros já estão
  // gravados)
  const counted = await timed(ctx, "wa_rotation_after_count", {
    p_group_id: group.id,
    p_workspace_id: account.workspace_id,
    p_members: participants.length,
  });
  if (counted.error) {
    ctx.deps.log("warn", { msg: "mw-wa-worker: contagem do grupo automático falhou", ...base, codigo: codeOf(counted.error) });
  }
  return { ok: true, note: `membros ${participants.length}, gravados ${upserted}, saíram ${saidas}` };
}

// B22d: a foto do grupo
export const PICTURE_MAX_BYTES = 1_048_576;
export const PICTURE_TIMEOUT_MS = 10_000;
const PICTURE_EXT: Record<string, string> = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp" };
// a chave da foto: o link sem a query (a mesma regra da wa_group_picture_key do banco)
export function pictureKey(url: string | null | undefined): string | null {
  return typeof url === "string" && /^https:\/\//.test(url) ? url.split("?")[0] : null;
}
// só o CDN do WhatsApp (o link vem da Evolution, mas é baixado por aqui)
export function pictureHostOk(url: string): boolean {
  try {
    const u = new URL(url);
    return u.protocol === "https:" && /(^|\.)whatsapp\.net$/.test(u.hostname);
  } catch {
    return false;
  }
}
// auditoria 14/11: o cliente do Storage não recebe o prazo; a chamada só começa com o tempo de uma chamada ao banco
// sobrando, além da reserva do que vem depois dela
const storageFits = (ctx: Ctx, reserveMs = RESULT_RESERVE_MS) =>
  callMs(left(ctx), DB_CALL_MS, reserveMs, MIN_DB_MS) !== null;
const hex32 = () =>[...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");

// B22d: a foto do grupo no bucket privado. Mesma chave: nada a fazer; sem link: limpa; link fora do WhatsApp ou foto que
// não baixa (expirou, não é imagem, acima de 1 MB): termina sem gravar (a próxima sincronização tenta de novo). O nome
// do objeto é opaco (gp-<32 hex>); o anterior é apagado depois de gravar (erro só no log)
async function copyPicture(ctx: Ctx, job: Job, account: AccountRow, groupId: string): Promise<Outcome> {
  const signal = dbSignal(ctx);
  if (!signal) return noTime(ctx, "grupo");
  const group = await db("grupo", () => ctx.deps.group(groupId, account.workspace_id, signal), signal);
  if (!group || group.wa_account_id !== account.id) return { ok: true, note: "sem grupo" };
  const base = { requestId: ctx.requestId, job_id: job.id, group_id: group.id };
  if (!inFilter(ctx, account, group.subject)) return { ok: true, note: "grupo fora do filtro" };
  const key = pictureKey(group.picture_url);
  if (key === (group.picture_key ?? null)) return { ok: true, note: "foto igual" };
  let path: string | null = null;
  if (key !== null) {
    if (!pictureHostOk(group.picture_url as string)) {
      ctx.deps.log("warn", { msg: "mw-wa-worker: foto do grupo fora do WhatsApp", ...base });
      return { ok: true, note: "foto fora do WhatsApp" };
    }
    const ms = callMs(left(ctx), PICTURE_TIMEOUT_MS, RESULT_RESERVE_MS, MIN_READ_MS);
    if (ms === null) return noTime(ctx, "foto");
    const img = await ctx.deps.fetchPicture(group.picture_url as string, PICTURE_MAX_BYTES, ms);
    const ext = img ? PICTURE_EXT[img.type] : undefined;
    if (!img || !ext || img.bytes.length === 0 || img.bytes.length > PICTURE_MAX_BYTES) {
      ctx.deps.log("warn", { msg: "mw-wa-worker: foto do grupo não baixada", ...base });
      return { ok: true, note: "foto não baixada" };
    }
    // auditoria 14/11: o upload só começa com tempo para ele e para a set_wa_group_picture depois
    if (!storageFits(ctx, RESULT_RESERVE_MS + DB_CALL_MS)) return noTime(ctx, "storage");
    path = `gp-${hex32()}.${ext}`;
    try {
      await ctx.deps.storePicture(path, img.bytes, img.type);
    } catch (err) {
      throw new StepError("foto", "storage", codeOf(err));
    }
  }
  const set = await timed(ctx, "set_wa_group_picture", {
    p_group_id: group.id,
    p_workspace_id: account.workspace_id,
    p_path: path,
    p_key: key,
  });
  if (set.error && path !== null) {
    // auditoria 14/11: a foto gravada que o banco não aceitou não fica órfã no bucket (erro só no log)
    if (storageFits(ctx)) {
      try {
        await ctx.deps.removePicture(path);
      } catch (err) {
        ctx.deps.log("warn", { msg: "mw-wa-worker: foto nova do grupo não apagada", ...base, codigo: codeOf(err) });
      }
    } else {
      ctx.deps.log("warn", { msg: "mw-wa-worker: foto nova do grupo não apagada", ...base, codigo: "sem_tempo" });
    }
  }
  if (set.error?.code === "P0002") return { ok: true, note: "sem grupo" };
  if (set.error) throw new StepError("set_wa_group_picture", "banco", codeOf(set.error));
  const out = set.data as Record<string, unknown> | null;
  const old = typeof out?.old_path === "string" ? out.old_path : null;
  if (old !== null && old !== path && !storageFits(ctx)) {
    ctx.deps.log("warn", { msg: "mw-wa-worker: foto antiga do grupo não apagada", ...base, codigo: "sem_tempo" });
  } else if (old !== null && old !== path) {
    try {
      await ctx.deps.removePicture(old);
    } catch (err) {
      ctx.deps.log("warn", { msg: "mw-wa-worker: foto antiga do grupo não apagada", ...base, codigo: codeOf(err) });
    }
  }
  return { ok: true, note: path ? "foto copiada" : "foto removida" };
}

// B19a: uma posição de um grupo automático; a claim decide. create: a tentativa já está gravada, a chamada sai uma vez
// (sem retry e com o prazo inteiro); 2xx com o jid grava o grupo e segue para as etapas; 4xx (menos 429) é failed; o
// resto (sem resposta, 429, 5xx, 2xx sem o jid) é unknown (a sincronização adota pelo nome). Etapas: as 2 regras e o
// convite pelo classificador (o job repete); a foto com erro conta a tentativa e não segura o grupo. O log leva só ids,
// etapa e status: nunca nome, jid, telefone, URL ou convite
const PICTURE_URL_SECONDS = 300;
const SETTINGS: GroupSetting[] = ["announcement", "not_announcement", "locked", "unlocked"];
const GROUP_JID_RE = /^[0-9]+(-[0-9]+)?@g\.us$/;

async function rotationGroup(ctx: Ctx, job: Job, account: AccountRow, rgId: string): Promise<Outcome> {
  const notOpen = await checkOpen(ctx, job, account);
  if (notOpen) return notOpen;
  const createMs = ctx.deps.evolution.timeoutMs ?? CREATE_TIMEOUT_MS;
  // a claim grava a tentativa: só com tempo para ela, o create inteiro e o resultado
  if (callMs(left(ctx), createMs, RESULT_RESERVE_MS + DB_CALL_MS, createMs) === null) return noTime(ctx, "create");
  const ids = { p_rotation_group_id: rgId, p_workspace_id: account.workspace_id };
  let claim = await call(ctx, "claim_wa_group_create", ids) as Record<string, unknown> | null;
  const base = { requestId: ctx.requestId, job_id: job.id, rotation_group_id: rgId };
  if (claim?.result === "create") {
    const cfg = evoCfg(ctx, createMs, createMs);
    const body = {
      subject: String(claim.subject ?? ""),
      participants: Array.isArray(claim.participants) ? claim.participants.map(String) : [],
      ...(typeof claim.description === "string" && claim.description !== "" ? { description: claim.description } : {}),
      ...(claim.promote === true ? { promoteParticipants: true } : {}),
    };
    // sem prazo agora (a claim demorou): nada sai e a tentativa vai para unknown (nunca cria sem ter certeza)
    const res = cfg ? await createGroup(cfg, account.evolution_instance as string, body) : null;
    const jid = res && isOk(res.status) ? createdGroupJid(res.body) : null;
    const outcome = jid ? "created"
      : res && res.status !== null && res.status >= 400 && res.status < 500 && res.status !== 429 ? "failed" : "unknown";
    const codigo = !res ? "sem_tempo" : res.status === null ? (res.falha ?? "rede") : `http_${res.status}`;
    const applied = await call(ctx, "apply_wa_group_created", {
      ...ids,
      p_token: claim.token,
      p_outcome: outcome,
      p_group_jid: jid,
      p_code: codigo,
    });
    ctx.deps.log(outcome === "created" ? "log" : "warn", {
      msg: "mw-wa-worker: create do grupo automático",
      ...base,
      resultado: outcome,
      codigo,
      gravado: String(applied),
    });
    if (outcome !== "created" || applied !== "created") return { ok: true, note: `create ${outcome} (${codigo})` };
    claim = await call(ctx, "claim_wa_group_create", ids) as Record<string, unknown> | null;
  }
  if (claim?.result === "idle") return { ok: true, note: `nada a fazer (${String(claim.reason)})` };
  if (claim?.result !== "steps") throw new StepError("claim_wa_group_create", "banco", "SEM_RESPOSTA");
  return await rotationSteps(ctx, job, account, ids, claim);
}

async function rotationSteps(
  ctx: Ctx,
  job: Job,
  account: AccountRow,
  ids: { p_rotation_group_id: string; p_workspace_id: string },
  claim: Record<string, unknown>,
): Promise<Outcome> {
  const jid = typeof claim.group_jid === "string" ? claim.group_jid : "";
  if (!GROUP_JID_RE.test(jid)) return { ok: false, retry: false, error: "claim_wa_group_create: grupo fora do formato" };
  const instance = account.evolution_instance as string;
  const done: string[] = [];
  const step = (p_step: string, invite: string | null = null) =>
    call(ctx, "apply_wa_rotation_step", { ...ids, p_step, p_invite_code: invite });
  for (const field of ["send_rule", "edit_rule"]) {
    const action = claim[field];
    if (action === undefined) continue;
    if (!SETTINGS.includes(action as GroupSetting)) {
      return { ok: false, retry: false, error: "claim_wa_group_create: regra fora da lista" };
    }
    const cfg = evoCfg(ctx, ctx.deps.evolution.timeoutMs ?? TIMEOUT_MS, MIN_READ_MS);
    if (!cfg) return noTime(ctx, "updateSetting");
    const res = await updateGroupSetting(cfg, instance, jid, action as GroupSetting);
    if (!isOk(res.status)) return provider(ctx, job, "updateSetting", res);
    await step(field);
    done.push(field);
  }
  if (claim.invite === true) {
    const cfg = evoCfg(ctx, ctx.deps.evolution.timeoutMs ?? TIMEOUT_MS, MIN_READ_MS);
    if (!cfg) return noTime(ctx, "inviteCode");
    const res = await inviteCode(cfg, instance, jid);
    if (!isOk(res.status)) return provider(ctx, job, "inviteCode", res);
    const code = inviteCodeOf(res.body);
    if (!code) return { ok: false, retry: false, error: "Evolution inviteCode: formato inesperado" };
    await step("invite", code);
    done.push("invite");
  }
  const picture = claim.picture as Record<string, unknown> | undefined;
  if (picture && typeof picture.bucket === "string" && typeof picture.path === "string") {
    // auditoria 14/11: a URL assinada (Storage, sem prazo próprio) só com tempo para ela
    if (!storageFits(ctx)) return noTime(ctx, "signedUrl");
    const url = await ctx.deps.signedUrl(picture.bucket, picture.path, PICTURE_URL_SECONDS);
    const cfg = evoCfg(ctx, ctx.deps.evolution.timeoutMs ?? TIMEOUT_MS, MIN_READ_MS);
    if (!cfg) return noTime(ctx, "updateGroupPicture");
    const res = url ? await updateGroupPicture(cfg, instance, jid, url) : null;
    if (res && isOk(res.status)) {
      await step("picture");
      done.push("picture");
    } else {
      // a foto não segura o grupo: conta a tentativa (até 3) e segue
      await step("picture_failed");
      ctx.deps.log("warn", {
        msg: "mw-wa-worker: foto do grupo automático falhou",
        requestId: ctx.requestId,
        job_id: job.id,
        rotation_group_id: ids.p_rotation_group_id,
        codigo: !res ? "sem_url" : res.status === null ? (res.falha ?? "rede") : `http_${res.status}`,
      });
    }
  }
  return { ok: true, note: `etapas: ${done.join(", ") || "nenhuma"}` };
}

// não-2xx pelo classificador; 2xx fora do formato, sem exatamente a instância pedida ou com outro número é definitivo;
// "sem nome" só quando a Evolution respondeu 2xx do número da conta sem o nome
async function fetchProfileName(ctx: Ctx, job: Job, account: AccountRow): Promise<Outcome> {
  // sem número no banco não há com o que conferir a resposta
  if (!account.phone) return { ok: false, retry: false, error: "conta sem número" };
  const notOpen = await checkOpen(ctx, job, account);
  if (notOpen) return notOpen;
  const base = { requestId: ctx.requestId, job_id: job.id, wa_account_id: account.id };
  const instance = account.evolution_instance as string;
  const instCfg = evoCfg(ctx, ctx.deps.evolution.timeoutMs ?? TIMEOUT_MS, MIN_READ_MS);
  if (!instCfg) return noTime(ctx, "fetchInstances");
  const res = await fetchInstances(instCfg, instance);
  if (!isOk(res.status)) return provider(ctx, job, "fetchInstances", res);
  const found = instanceProfile(res.body, instance);
  if (!found) return { ok: false, retry: false, error: "Evolution fetchInstances: formato inesperado" };
  if (found.matches !== 1) {
    ctx.deps.log("error", {
      msg: "mw-wa-worker: fetchInstances sem exatamente a instância pedida",
      requestId: ctx.requestId,
      job_id: job.id,
      encontradas: found.matches,
    });
    return { ok: false, retry: false, error: "Evolution fetchInstances: instância pedida ausente ou repetida" };
  }
  // o nome só vale se a instância está no número da conta (ownerJid ausente também não vale)
  if (found.phone !== account.phone) {
    ctx.deps.log("error", { msg: "mw-wa-worker: fetchInstances com outro número ou sem número", ...base });
    return { ok: false, retry: false, error: "Evolution fetchInstances: número diferente na resposta" };
  }
  let name = found.name;
  if (!name) {
    const profCfg = evoCfg(ctx, ctx.deps.evolution.timeoutMs ?? TIMEOUT_MS, MIN_READ_MS);
    if (!profCfg) return noTime(ctx, "fetchProfile");
    const profile = await fetchProfile(profCfg, instance, account.phone);
    if (!isOk(profile.status)) return provider(ctx, job, "fetchProfile", profile);
    const who = profileIdentity(profile.body);
    if (!who) return { ok: false, retry: false, error: "Evolution fetchProfile: formato inesperado" };
    // wuid de outro número, sem wuid ou sem numberExists true (inclui a resposta de falha interna da Evolution)
    if (!who.numberExists || who.phone !== account.phone) {
      ctx.deps.log("error", { msg: "mw-wa-worker: fetchProfile com outro número ou sem confirmação", ...base });
      return { ok: false, retry: false, error: "Evolution fetchProfile: número diferente na resposta" };
    }
    name = who.name;
  }
  if (!name) return { ok: true, note: "sem nome" };
  const set = await call(ctx, "set_wa_profile_name", { p_wa_account_id: account.id, p_name: name });
  return { ok: true, note: set === true ? "nome gravado" : "conta não connected" };
}

// só a instância de pending_qr expirado, sem número, parada há mais de 24 h e ainda não apagada, e só com o prefixo mw-
async function cleanup(ctx: Ctx, job: Job, account: AccountRow): Promise<Outcome> {
  const stale = Date.parse(account.status_event_at) < ctx.deps.now() - CLEANUP_AFTER_MS;
  if (account.status !== "disconnected" || account.status_reason !== "qr_expired" || account.phone !== null
    || account.evolution_deleted_at !== null || !stale) {
    return { ok: true, note: "limpeza não se aplica" };
  }
  const instance = account.evolution_instance as string;
  if (!instance.startsWith(INSTANCE_PREFIX)) {
    ctx.deps.log("error", {
      msg: "mw-wa-worker: instância fora do prefixo mw-, nada apagado",
      requestId: ctx.requestId,
      job_id: job.id,
      wa_account_id: account.id,
    });
    return { ok: false, retry: false, error: "instância fora do prefixo mw-" };
  }
  const delCfg = evoCfg(ctx, ctx.deps.evolution.timeoutMs ?? TIMEOUT_MS, MIN_READ_MS);
  if (!delCfg) return noTime(ctx, "delete");
  const res = await deleteInstance(delCfg, instance);
  if (!isOk(res.status) && res.status !== 404) return provider(ctx, job, "delete", res);
  const marked = await call(ctx, "mark_wa_instance_deleted", { p_wa_account_id: account.id });
  return { ok: true, note: `${res.status === 404 ? "já não existia" : "apagada"}${marked === true ? "" : ", conta mudou"}` };
}

// classificador de todo não-2xx: 429 reagenda em 60 s; 404 (instância ou recurso não existe) é definitivo, com log; o
// resto (401, 403, outros 4xx, 5xx, rede, timeout) repete pelo backoff da fila até dead. Sem resposta (B4.2a2b): o texto
// gravado diz se foi o prazo da chamada ou erro de rede e quanto durou, e o log leva o código e a duração em campos.
// B4.2a2d: corpo acima do teto é definitivo (repetir traria o mesmo corpo)
function provider(ctx: Ctx, job: Job, step: string, res: GroupsResponse): Outcome {
  const falha: Falha | undefined = res.status === null
    ? (res.falha === "prazo" ? "prazo_estourado" : res.falha === "grande" ? "resposta_grande" : "erro_de_rede")
    : undefined;
  const detail = `Evolution ${step}: ${falha ? `${FALHA_TEXTO[falha]} em ${res.ms} ms` : `HTTP ${res.status}`}`;
  if (res.status === 429) return { rescheduleAt: new Date(ctx.deps.now() + RATE_LIMIT_RESCHEDULE_S * 1000), note: detail };
  if (res.status === 404) {
    ctx.deps.log("error", { msg: `mw-wa-worker: ${step} devolveu 404`, requestId: ctx.requestId, job_id: job.id });
    return { ok: false, retry: false, error: detail };
  }
  return {
    ok: false,
    retry: falha !== "resposta_grande",
    error: detail,
    ...(falha ? { falha, chamada_ms: res.ms } : {}),
  };
}

// B4.2a2d: reserva de cada RPC no prazo da invocação. finish_job e reschedule_job usam o que sobra, até 10 s e nunca
// além dos 140 s (B4.2a2f e L.49: quem chama confere antes 1 s de sobra); quem grava o resultado deixa o finish; o resto
// deixa o resultado e o finish
const FINISH_FNS = ["finish_job", "reschedule_job"];
const RESULT_FNS = ["apply_wa_group_sync", "apply_wa_group_members", "set_wa_profile_name", "mark_wa_instance_deleted",
  "enqueue_wa_group_pictures", "set_wa_group_picture",
  "mark_wa_group_out_of_filter", "apply_wa_group_send_outcome", "release_wa_group_send", "apply_wa_group_created",
  "apply_wa_rotation_step", "wa_rotation_after_count", "mark_wa_account_missing"];

function signalOf(ctx: Ctx, ms: number): AbortSignal {
  return ctx.deps.signalFor ? ctx.deps.signalFor(ms) : AbortSignal.timeout(ms);
}

// prazo de uma leitura de linha (conta, grupo): até 10 s, deixando o resultado e o finish; null = não cabe
function dbSignal(ctx: Ctx): AbortSignal | null {
  const ms = callMs(left(ctx), DB_CALL_MS, RESULT_RESERVE_MS, MIN_DB_MS);
  return ms === null ? null : signalOf(ctx, ms);
}

// Evolution com o prazo que sobra (o padrão da chamada, limitado ao que sobra menos o resultado e o finish); null = não
// cabe. O mínimo nunca passa do próprio padrão
function evoCfg(ctx: Ctx, defaultMs: number, minMs: number): GroupsConfig | null {
  const ms = callMs(left(ctx), defaultMs, RESULT_RESERVE_MS, minMs);
  return ms === null ? null : { ...ctx.deps.evolution, timeoutMs: ms, longTimeoutMs: ms };
}

// RPC com o prazo que sobra; sem tempo, "sem_tempo" sem chamar; abortada pelo prazo, "prazo"
async function timed(ctx: Ctx, fn: string, args: Record<string, unknown>): Promise<RpcResult> {
  // B4.2a2f e L.49: finish_job e reschedule_job têm só o que resta (até 10 s), sem o mínimo de 1 s além do prazo
  const ms = FINISH_FNS.includes(fn)
    ? Math.min(DB_CALL_MS, left(ctx))
    : callMs(left(ctx), DB_CALL_MS, RESULT_FNS.includes(fn) ? DB_CALL_MS : RESULT_RESERVE_MS, MIN_DB_MS);
  if (ms === null) return { data: null, error: { code: "sem_tempo", message: NO_TIME } };
  const signal = signalOf(ctx, ms);
  const res = await db(fn, () => ctx.deps.rpc(fn, args, signal), signal);
  return res.error && signal.aborted ? { data: null, error: { code: "prazo", message: "prazo da chamada" } } : res;
}

async function call(ctx: Ctx, fn: string, args: Record<string, unknown>): Promise<unknown> {
  const { data, error } = await timed(ctx, fn, args);
  if (error) throw new StepError(fn, "banco", codeOf(error));
  return data;
}

// erro de dependência sem a mensagem dela (pode trazer telefone, JID, segredo ou URL): só etapa, categoria e código.
// A mensagem do StepError é texto fixo, ex.: "erro de banco em apply_wa_group_members (22P02)"
export class StepError extends Error {
  constructor(readonly etapa: string, readonly categoria: string, readonly codigo: string) {
    super(`erro de ${categoria} em ${etapa} (${codigo})`);
  }
}

// chamada ao banco: exceção vira StepError da etapa ("prazo" se o signal do prazo abortou)
async function db<T>(etapa: string, fn: () => Promise<T>, signal?: AbortSignal): Promise<T> {
  try {
    return await fn();
  } catch (err) {
    throw err instanceof StepError ? err : new StepError(etapa, "banco", signal?.aborted ? "prazo" : codeOf(err));
  }
}

// SQLSTATE aceitos, por código exato (Postgres, apêndice A): conexão, dado inválido, integridade, transação abortada,
// autenticação, serialização e deadlock, permissão e objeto inexistente, recursos e lock, cancelado pelo tempo ou pelo
// operador, raise do PL/pgSQL e erro interno
// B4.2a2d: códigos do próprio worker para o prazo da invocação
const LOCAL_CODES = ["sem_tempo", "prazo"];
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
export function codeOf(err: unknown): string {
  try {
    if (typeof err !== "object" || err === null) return "desconhecido";
    const e = err as Record<string, unknown>;
    const status = e.status;
    const statusCode = e.statusCode;
    const code = e.code;
    if (typeof status === "number" && Number.isInteger(status) && status >= 100 && status <= 599) return `http_${status}`;
    if (typeof statusCode === "string" && /^[1-5][0-9]{2}$/.test(statusCode)) return `http_${statusCode}`;
    if (typeof code === "string" && (SQLSTATES.includes(code) || LOCAL_CODES.includes(code) || /^PGRST[0-9]{3}$/.test(code))) {
      return code;
    }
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

// campos de log de um erro: etapa, categoria e código, nunca a mensagem
function errorFields(err: unknown, etapa: string): { etapa: string; categoria: string; codigo: string } {
  if (err instanceof StepError) return { etapa: err.etapa, categoria: err.categoria, codigo: err.codigo };
  return { etapa, categoria: "banco", codigo: codeOf(err) };
}

// a comparação dos digests percorre sempre os 32 bytes
export async function secretMatches(given: string, expected: string): Promise<boolean> {
  const [a, b] = await Promise.all([given, expected].map(async (s) =>
    new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(s)))
  ));
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

