// Limpeza da empresa apagada de vez (B40, 20270178120000), com banco, Evolution, Resend, Storage e e-mail injetados
// para teste. Chamada só pelo cron mw-workspace-purge (a cada minuto, só quando há empresa na vez; net.http_post com
// x-mw-cron-secret); deploy com --no-verify-jwt.
// - workspace_deletion_claim dá a vez de uma empresa (kind run), o aviso de uma que esgotou as tentativas (kind notify)
//   ou nada. Até 3 empresas por execução, no prazo de 50 s.
// - Passos, nesta ordem; passo já 'ok' não roda de novo; cada um é idempotente:
//   a) whatsapp: logout (resultado não importa) e exclusão de cada instância mw- na Evolution; 2xx e 404 valem;
//   a2) instagram_meta (B42c, W100 e W107): a assinatura de cada conta do Instagram no Meta sai ANTES do token
//      (workspace_deletion_ig_tokens dá os tokens; DELETE /me/subscribed_apps, _shared/ig-unsubscribe.ts, o mesmo do
//      job ig_unsubscribe do mw-job-worker). Token vencido (190) conta como feito. Como no job, o Meta nunca deixa a
//      exclusão em "Falhou": recusa definitiva segue com o motivo meta_recusou e falha passageira volta para a fila
//      (no passo instagram) até a última tentativa da empresa (MAX_ATTEMPTS), quando segue com o motivo tentativas.
//      Os motivos ficam nas contagens do passo (canceladas, tokens_vencidos, meta_recusou, tentativas); o passo
//      instagram apaga o token em seguida. Nenhuma configuração do app no Meta muda;
//   b) instagram: workspace_deletion_instagram (token fora do Vault, conta desconectada, eventos do webhook fora);
//   c) email: cada domínio da empresa no Resend, pelo id gravado e pelo nome (o list, como o remove da mw-email-domain);
//      2xx e 404 valem. Domínio numa raiz reservada da Wolf (wolfgestao.com, wolfaceleradora.com) nunca é apagado: a
//      limpeza para ('dominio_reservado');
//   d) storage: os arquivos que o banco listou e tudo debaixo de <workspace>/ nos buckets com o workspace no caminho;
//      caminho fora do formato do bucket não é apagado (a limpeza para);
//   e) database: workspace_deletion_finish (o banco recusa sem os 4 'ok').
// - Falha: workspace_deletion_fail com o passo e um código (evolution_503, resend_rede, storage_500...); transitória
//   (rede, 429, 5xx) volta para a fila; o banco decide quando vira 'failed' e devolve notify com o aviso, que vai por
//   e-mail a quem pediu (remetente da Wolf). Sem tempo para o próximo passo: 'prazo' (volta já, sem gastar tentativa).
// - Empresa da Wolf (protected): para antes de qualquer chamada ('empresa_wolf').
// - Log e resposta só com ids, passos, contagens e códigos: nunca e-mail, nome de domínio, caminho ou corpo de resposta.
import { errorInfo, isObj } from "../_shared/http.ts";
import type { EvolutionResponse } from "../mw-wa-connect/evolution.ts";
import type { ResendResponse } from "../mw-email-domain/resend.ts";
import type { UnsubscribeResult } from "../_shared/ig-unsubscribe.ts";

export type RpcResult = { data: unknown; error: unknown };
export type Mail = { to: string; subject: string; text: string; html: string };
export type StorageResult = { ok: boolean; status: number | null };
export type Deps = {
  cronSecret: string;
  // service_role: workspace_deletion_claim, _step, _instagram, _fail e _finish
  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult>;
  evolution: {
    logout(instance: string): Promise<EvolutionResponse>;
    remove(instance: string): Promise<EvolutionResponse>;
  };
  resend: {
    list(after: string | null): Promise<ResendResponse>;
    remove(id: string): Promise<ResendResponse>;
  };
  storage: {
    // apaga os objetos dados (objeto que não existe não é erro)
    remove(bucket: string, paths: string[]): Promise<StorageResult>;
    // todos os objetos debaixo da pasta (sem a barra do fim), recursivo; truncated quando passou do teto
    list(bucket: string, folder: string): Promise<StorageResult & { paths: string[]; truncated: boolean }>;
  };
  // B42c: o cancelamento da assinatura de uma conta do Instagram no Meta, sem retry na chamada (metaUnsubscribe)
  meta: { unsubscribe(token: string): Promise<UnsubscribeResult> };
  // 1 e-mail pelo Resend, sem retry; code é o motivo da falha para o log
  sendMail(mail: Mail): Promise<{ ok: boolean; code: string }>;
  log(level: "log" | "error", entry: Record<string, unknown>): void;
  now(): number;
};

export const DEADLINE_MS = 50_000;
// tempo mínimo para começar um passo
export const STEP_MIN_MS = 10_000;
export const MAX_ITEMS = 3;
// B42c (W107): a 5ª tentativa da empresa é a última (o check de workspace_deletions.attempts vai até 5)
export const MAX_ATTEMPTS = 5;
export const MAX_LIST_PAGES = 10;
export const REMOVE_CHUNK = 100;
export const RESERVED_ROOTS = ["wolfgestao.com", "wolfaceleradora.com"];
export const STEPS = ["whatsapp", "instagram_meta", "instagram", "email", "storage", "database"] as const;
type Step = typeof STEPS[number];

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const INSTANCE_RE = /^mw-[A-Za-z0-9_-]{1,100}$/;
// o formato de cada bucket (os checks das tabelas); mw-flow-assets e mw-contact-imports levam o workspace no caminho
const PATH_RE: Record<string, (path: string, ws: string) => boolean> = {
  "mw-email-assets": (p) => /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.[a-z0-9]{1,5}$/.test(p),
  "mw-group-pictures": (p) => /^gp-[0-9a-f]{32}\.(jpg|png|webp)$/.test(p),
  "mw-flow-assets": (p, ws) => underWorkspace(p, ws),
  "mw-contact-imports": (p, ws) => underWorkspace(p, ws),
};
const PREFIX_BUCKETS = ["mw-flow-assets", "mw-contact-imports"];

export const STEP_LABEL: Record<string, string> = {
  whatsapp: "WhatsApp",
  instagram_meta: "Instagram",
  instagram: "Instagram",
  email: "e-mail",
  storage: "arquivos",
  database: "banco",
};

type Item = {
  id: string;
  token: string;
  attempt: number;
  workspaceId: string;
  steps: Record<string, string>;
  protected: boolean;
  whatsapp: string[];
  domains: { name: string; resendId: string | null }[];
  files: { bucket: string; paths: string[] }[];
  prefixes: { bucket: string; prefix: string }[];
};
type Outcome = "done" | "failed" | "lost";
export type Summary = {
  requestId: string;
  empresas: number;
  concluidas: number;
  falhas: number;
  avisos: number;
  duracao_ms: number;
};

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
    if (!deps.cronSecret || !(await secretMatches(req.headers.get("x-mw-cron-secret") ?? "", deps.cronSecret))) {
      return new Response("unauthorized", { status: 401 });
    }
    const requestId = crypto.randomUUID();
    const started = deps.now();
    const left = () => started + DEADLINE_MS - deps.now();
    const s: Summary = { requestId, empresas: 0, concluidas: 0, falhas: 0, avisos: 0, duracao_ms: 0 };
    try {
      while (s.empresas < MAX_ITEMS && left() >= 2 * STEP_MIN_MS) {
        const claim = await deps.rpc("workspace_deletion_claim", {});
        if (claim.error) throw claim.error;
        if (claim.data === null) break;
        if (!isObj(claim.data)) throw new Error("workspace_deletion_claim fora do formato");
        s.empresas++;
        if (claim.data.kind === "done") continue;
        if (claim.data.kind === "notify") {
          s.falhas++;
          if (await notify(deps, claim.data, requestId)) s.avisos++;
          continue;
        }
        const item = parseItem(claim.data);
        if (!item) throw new Error("workspace_deletion_claim fora do formato");
        const r = await run(deps, item, requestId, left);
        if (r.outcome === "done") s.concluidas++;
        if (r.outcome === "failed") s.falhas++;
        if (r.notified) s.avisos++;
      }
      s.duracao_ms = deps.now() - started;
      deps.log("log", { msg: "mw-workspace-purge: resumo", ...s });
      return Response.json(s);
    } catch (err) {
      s.duracao_ms = deps.now() - started;
      deps.log("error", { msg: "mw-workspace-purge: erro", ...s, ...errorInfo(err) });
      return Response.json({ ...s, erro: "failed" }, { status: 500 });
    }
  };
}

type StepResult = { ok: true; counts?: Record<string, number> } | { ok: false; code: string; transient: boolean };

async function run(
  deps: Deps,
  item: Item,
  requestId: string,
  left: () => number,
): Promise<{ outcome: Outcome; notified: boolean }> {
  const log = { requestId, deletion_id: item.id };
  if (item.protected) return await fail(deps, item, "database", { ok: false, code: "empresa_wolf", transient: false }, log);
  for (const step of STEPS) {
    if (step !== "database" && item.steps[step] === "ok") continue;
    // B42c: a falha do instagram_meta fica no passo instagram (o banco e a tela só conhecem esse)
    const failStep: Step = step === "instagram_meta" ? "instagram" : step;
    if (left() < STEP_MIN_MS) return await fail(deps, item, failStep, { ok: false, code: "prazo", transient: true }, log);
    let r: StepResult;
    try {
      r = await doStep(deps, item, step, left);
    } catch (err) {
      if (isObj(err) && err.lost === true) return lost(deps, { code: "PT409" }, step, log);
      deps.log("error", { msg: "mw-workspace-purge: passo", ...log, passo: step, ...errorInfo(err) });
      r = { ok: false, code: step === "storage" ? "storage_erro" : `${failStep}_erro`, transient: true };
    }
    if (!r.ok) return await fail(deps, item, failStep, r, log);
    // instagram e database gravam o próprio passo no banco
    if (step === "instagram" || step === "database") {
      if (step === "database") {
        deps.log("log", { msg: "mw-workspace-purge: concluída", ...log });
        return { outcome: "done", notified: false };
      }
      continue;
    }
    const saved = await deps.rpc("workspace_deletion_step", {
      p_id: item.id,
      p_token: item.token,
      p_step: step,
      p_counts: r.counts ?? {},
    });
    if (saved.error) return lost(deps, saved.error, step, log);
  }
  throw new Error("passos sem database");
}

async function doStep(deps: Deps, item: Item, step: Step, left: () => number): Promise<StepResult> {
  if (step === "whatsapp") return await whatsapp(deps, item);
  if (step === "instagram_meta") return await instagramMeta(deps, item);
  if (step === "email") return await email(deps, item);
  if (step === "storage") return await storage(deps, item, left);
  const fn = step === "instagram" ? "workspace_deletion_instagram" : "workspace_deletion_finish";
  const res = await deps.rpc(fn, { p_id: item.id, p_token: item.token });
  if (res.error) {
    // a vez perdida (PT409) não é falha do passo: outra execução segue
    if (isObj(res.error) && res.error.code === "PT409") throw Object.assign(new Error("lost"), { lost: true });
    return { ok: false, code: step === "instagram" ? "instagram_banco" : "database_banco", transient: true };
  }
  return { ok: true };
}

// a) cada instância: logout (já desconectada dá 400 e inexistente 404: tanto faz) e exclusão (2xx e 404 valem)
async function whatsapp(deps: Deps, item: Item): Promise<StepResult> {
  for (const instance of item.whatsapp) {
    await deps.evolution.logout(instance);
    const res = await deps.evolution.remove(instance);
    if (isOk(res.status) || res.status === 404) continue;
    return { ok: false, code: providerCode("evolution", res.status), transient: isTransient(res.status) };
  }
  return { ok: true, counts: { numeros: item.whatsapp.length } };
}

// a2) B42c: a assinatura de cada conta do Instagram no Meta, antes do passo que apaga o token. Sem conta com token:
// ok com 0. O token nunca vai para log nem para o banco
async function instagramMeta(deps: Deps, item: Item): Promise<StepResult> {
  const res = await deps.rpc("workspace_deletion_ig_tokens", { p_id: item.id, p_token: item.token });
  if (res.error) {
    if (isObj(res.error) && res.error.code === "PT409") throw Object.assign(new Error("lost"), { lost: true });
    return { ok: false, code: "instagram_banco", transient: true };
  }
  if (!Array.isArray(res.data)) return { ok: false, code: "instagram_banco", transient: true };
  const c = { canceladas: 0, tokens_vencidos: 0, meta_recusou: 0, tentativas: 0 };
  for (const x of res.data) {
    if (!isObj(x) || typeof x.token !== "string" || x.token === "") {
      return { ok: false, code: "instagram_banco", transient: false };
    }
    const r = await deps.meta.unsubscribe(x.token);
    if (r.result === "cancelada") c.canceladas++;
    else if (r.result === "token_vencido") c.tokens_vencidos++;
    // W107: a recusa definitiva não segura a exclusão (o token sai no passo instagram)
    else if (r.result === "definitiva") c.meta_recusou++;
    // passageira: volta para a fila; na última tentativa da empresa, segue
    else if (item.attempt >= MAX_ATTEMPTS) c.tentativas++;
    else return { ok: false, code: "code" in r ? r.code : "meta_erro", transient: true };
  }
  return { ok: true, counts: { contas: res.data.length, ...c } };
}

// c) cada domínio: recusa a raiz reservada; o id gravado e os ids do mesmo nome no Resend (o nome é único no team)
async function email(deps: Deps, item: Item): Promise<StepResult> {
  for (const d of item.domains) {
    if (isReservedDomain(d.name)) return { ok: false, code: "dominio_reservado", transient: false };
  }
  let removed = 0;
  for (const d of item.domains) {
    const named = await idsByName(deps, d.name);
    if (!named.ok) return { ok: false, code: providerCode("resend", named.status), transient: isTransient(named.status) };
    const ids = [...new Set([...(d.resendId ? [d.resendId] : []), ...named.ids])];
    for (const id of ids) {
      const res = await deps.resend.remove(id);
      if (isOk(res.status) || res.status === 404) {
        removed++;
        continue;
      }
      return { ok: false, code: providerCode("resend", res.status), transient: isTransient(res.status) };
    }
  }
  return { ok: true, counts: { dominios: item.domains.length, no_resend: removed } };
}

async function idsByName(
  deps: Deps,
  name: string,
): Promise<{ ok: true; ids: string[] } | { ok: false; status: number | null }> {
  const target = normalizeDomain(name);
  const ids: string[] = [];
  let after: string | null = null;
  for (let page = 0; page < MAX_LIST_PAGES; page++) {
    const res = await deps.resend.list(after);
    if (!isOk(res.status)) return { ok: false, status: res.status };
    const parsed = parseList(res.body);
    if (!parsed) return { ok: false, status: 502 };
    for (const d of parsed.data) if (normalizeDomain(d.name) === target) ids.push(d.id);
    if (!parsed.hasMore || parsed.data.length === 0) return { ok: true, ids };
    after = parsed.data[parsed.data.length - 1].id;
  }
  // mais de 10 páginas: não dá para dizer que o nome não está lá
  return { ok: false, status: 502 };
}

// d) os arquivos listados pelo banco e o que estiver debaixo de <workspace>/; caminho fora do formato para tudo
async function storage(deps: Deps, item: Item, left: () => number): Promise<StepResult> {
  let total = 0;
  for (const f of item.files) {
    const valid = PATH_RE[f.bucket];
    if (!valid || f.paths.some((p) => !valid(p, item.workspaceId))) {
      return { ok: false, code: "storage_caminho", transient: false };
    }
    const r = await removeAll(deps, f.bucket, f.paths);
    if (!r.ok) return { ok: false, code: providerCode("storage", r.status), transient: true };
    total += f.paths.length;
  }
  for (const p of item.prefixes) {
    if (!PREFIX_BUCKETS.includes(p.bucket) || p.prefix !== `${item.workspaceId}/`) {
      return { ok: false, code: "storage_caminho", transient: false };
    }
    if (left() < STEP_MIN_MS / 2) return { ok: false, code: "prazo", transient: true };
    const listed = await deps.storage.list(p.bucket, item.workspaceId);
    if (!listed.ok) return { ok: false, code: providerCode("storage", listed.status), transient: true };
    const paths = listed.paths.filter((x) => underWorkspace(x, item.workspaceId));
    const r = await removeAll(deps, p.bucket, paths);
    if (!r.ok) return { ok: false, code: providerCode("storage", r.status), transient: true };
    total += paths.length;
    // passou do teto da listagem: o que saiu saiu; a próxima execução continua (sem gastar tentativa)
    if (listed.truncated) return { ok: false, code: "prazo", transient: true };
  }
  return { ok: true, counts: { arquivos: total } };
}

async function removeAll(deps: Deps, bucket: string, paths: string[]): Promise<StorageResult> {
  for (let i = 0; i < paths.length; i += REMOVE_CHUNK) {
    const r = await deps.storage.remove(bucket, paths.slice(i, i + REMOVE_CHUNK));
    if (!r.ok) return r;
  }
  return { ok: true, status: 200 };
}

async function fail(
  deps: Deps,
  item: Item,
  step: Step,
  r: { ok: false; code: string; transient: boolean },
  log: Record<string, unknown>,
): Promise<{ outcome: Outcome; notified: boolean }> {
  deps.log("error", { msg: "mw-workspace-purge: falha", ...log, passo: step, codigo: r.code, transitoria: r.transient });
  const res = await deps.rpc("workspace_deletion_fail", {
    p_id: item.id,
    p_token: item.token,
    p_step: step,
    p_code: r.code,
    p_transient: r.transient,
  });
  if (res.error) return lost(deps, res.error, step, log);
  const notified = isObj(res.data) && res.data.notify === true ? await notify(deps, res.data, String(log.requestId)) : false;
  return { outcome: "failed", notified };
}

function lost(
  deps: Deps,
  error: unknown,
  step: Step,
  log: Record<string, unknown>,
): { outcome: Outcome; notified: boolean } {
  deps.log("error", { msg: "mw-workspace-purge: vez perdida", ...log, passo: step, ...errorInfo(error) });
  return { outcome: "lost", notified: false };
}

// o aviso: e-mail a quem pediu (só @wolfgestao.com, lido pelo banco na hora); sem e-mail, fica só a tela
async function notify(deps: Deps, data: Record<string, unknown>, requestId: string): Promise<boolean> {
  const to = typeof data.email === "string" && /^[^\s@<>",;]+@wolfgestao\.com$/.test(data.email) ? data.email : null;
  const name = typeof data.name === "string" ? data.name : "";
  const step = typeof data.step === "string" ? data.step : null;
  const code = typeof data.error === "string" && /^[a-z0-9_]{1,40}$/.test(data.error) ? data.error : "desconhecido";
  if (!to || !name) {
    deps.log("error", { msg: "mw-workspace-purge: aviso sem destinatário", requestId, deletion_id: data.id });
    return false;
  }
  const sent = await deps.sendMail(failureMail(to, name, step, code));
  deps.log(sent.ok ? "log" : "error", {
    msg: "mw-workspace-purge: aviso",
    requestId,
    deletion_id: data.id,
    resultado: sent.ok ? "sent" : "failed",
    codigo: sent.ok ? undefined : sent.code,
  });
  return sent.ok;
}

export function failureMail(to: string, name: string, step: string | null, code: string): Mail {
  const where = step && STEP_LABEL[step] ? `no passo ${STEP_LABEL[step]}` : "antes de terminar";
  const subject = `Não foi possível apagar a empresa ${name}`;
  const text = `A exclusão da empresa ${name} parou ${where} (código ${code}). Os dados dela continuam no banco.\n\n` +
    "Confira o motivo e peça a exclusão de novo em Empresas arquivadas.";
  const html = `<p>A exclusão da empresa <strong>${escapeHtml(name)}</strong> parou ${where} (código ${code}). ` +
    "Os dados dela continuam no banco.</p><p>Confira o motivo e peça a exclusão de novo em Empresas arquivadas.</p>";
  return { to, subject, text, html };
}

function parseItem(d: Record<string, unknown>): Item | null {
  if (d.kind !== "run" || !isUuid(d.id) || !isUuid(d.token) || !isUuid(d.workspace_id)) return null;
  if (!isObj(d.steps) || typeof d.protected !== "boolean") return null;
  if (!Array.isArray(d.whatsapp) || !Array.isArray(d.domains) || !Array.isArray(d.files) || !Array.isArray(d.prefixes)) {
    return null;
  }
  const steps: Record<string, string> = {};
  for (const [k, v] of Object.entries(d.steps)) steps[k] = isObj(v) && typeof v.status === "string" ? v.status : "";
  const whatsapp: string[] = [];
  for (const w of d.whatsapp) {
    if (!isObj(w) || typeof w.instance !== "string" || !INSTANCE_RE.test(w.instance)) return null;
    whatsapp.push(w.instance);
  }
  const domains: Item["domains"] = [];
  for (const x of d.domains) {
    if (!isObj(x) || typeof x.name !== "string" || x.name === "") return null;
    if (x.resend_domain_id !== null && typeof x.resend_domain_id !== "string") return null;
    domains.push({ name: x.name, resendId: x.resend_domain_id || null });
  }
  const files: Item["files"] = [];
  for (const f of d.files) {
    if (!isObj(f) || typeof f.bucket !== "string" || !Array.isArray(f.paths)) return null;
    if (f.paths.some((p) => typeof p !== "string")) return null;
    files.push({ bucket: f.bucket, paths: f.paths as string[] });
  }
  const prefixes: Item["prefixes"] = [];
  for (const p of d.prefixes) {
    if (!isObj(p) || typeof p.bucket !== "string" || typeof p.prefix !== "string") return null;
    prefixes.push({ bucket: p.bucket, prefix: p.prefix });
  }
  // B42c: a tentativa desta execução (1 a 5); ausente vale 1
  const attempt = typeof d.attempt === "number" && Number.isInteger(d.attempt) && d.attempt >= 1 ? d.attempt : 1;
  return { id: d.id, token: d.token, attempt, workspaceId: d.workspace_id, steps, protected: d.protected, whatsapp,
    domains, files, prefixes };
}

function parseList(body: unknown): { data: { id: string; name: string }[]; hasMore: boolean } | null {
  if (!isObj(body) || !Array.isArray(body.data) || typeof body.has_more !== "boolean") return null;
  const data: { id: string; name: string }[] = [];
  for (const d of body.data) {
    if (!isObj(d) || typeof d.id !== "string" || d.id === "" || typeof d.name !== "string") return null;
    data.push({ id: d.id, name: d.name });
  }
  return { data, hasMore: body.has_more };
}

export function normalizeDomain(name: string): string {
  return name.trim().replace(/\.+$/, "").trim().toLowerCase();
}

// a raiz ou um subdomínio dela (o mesmo critério do banco, email_domain_reserved_name)
export function isReservedDomain(name: string): boolean {
  const n = normalizeDomain(name);
  return RESERVED_ROOTS.some((root) => n === root || n.endsWith(`.${root}`));
}

function underWorkspace(path: string, ws: string): boolean {
  return path.startsWith(`${ws}/`) && path.length > ws.length + 1 && path.length <= 400 && !path.includes("..") &&
    !path.includes("//") && !path.includes("\\");
}

function providerCode(prefix: string, status: number | null): string {
  return status === null ? `${prefix}_rede` : `${prefix}_${status}`;
}

function isOk(status: number | null): boolean {
  return status !== null && status >= 200 && status < 300;
}

function isTransient(status: number | null): boolean {
  return status === null || status === 429 || status >= 500;
}

function isUuid(v: unknown): v is string {
  return typeof v === "string" && UUID_RE.test(v);
}

function escapeHtml(s: string): string {
  return s.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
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
