// Cliente da API de domínios do Resend (B5.2), só as chamadas do mw-email-domain: criar, listar, ler, verificar e
// apagar. B3d: todo domínio nasce com o subdomínio de rastreio "links" e com abertura e clique ligados; nenhuma chamada
// muda o rastreio depois (sem PATCH); o estado vem do GET (tracking em parseDomain). Chave no header Authorization e nunca em outro lugar; corpo de resposta não vai para log (traz os registros
// DNS e, no erro, o nome do domínio). Sem retry na chamada: o front pede de novo e o worker repete pelo job.
// User-Agent é obrigatório no Resend (sem ele, 403).

export type ResendConfig = { apiKey: string; fetch: typeof fetch; timeoutMs: number; baseUrl?: string };
// status null: rede, timeout ou abort. retryAfter: segundos do header retry-after (ou ratelimit-reset), se vier
export type ResendResponse = { status: number | null; body: unknown; retryAfter: number | null };
export type ResendRecord = {
  record: string;
  name: string;
  type: string;
  ttl: string;
  status: string;
  value: string;
  priority?: number;
};
// rastreio como o Resend devolveu; campo ausente ou fora do formato vira nulo
export type ResendTracking = { subdomain: string | null; open: boolean | null; click: boolean | null };
export type ResendDomain = { id: string; name: string; status: string; records: ResendRecord[]; tracking: ResendTracking };
export type ResendClient = {
  create(name: string): Promise<ResendResponse>;
  list(after: string | null): Promise<ResendResponse>;
  get(id: string): Promise<ResendResponse>;
  verify(id: string): Promise<ResendResponse>;
  remove(id: string): Promise<ResendResponse>;
};

const BASE_URL = "https://api.resend.com";
const USER_AGENT = "wolflow-mw-email-domain";
export const REGION = "sa-east-1";
// subdomínio de rastreio de todo domínio novo (decisão da dona: links.<domínio>)
export const TRACKING_SUBDOMAIN = "links";
// um rótulo DNS (o mesmo check da coluna email_domains.tracking_subdomain)
const LABEL_RE = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/;
// os 7 status do Resend que a tabela aceita (email_domains_status_check, sem 'creating')
export const DOMAIN_STATUSES = [
  "not_started",
  "pending",
  "verified",
  "partially_verified",
  "partially_failed",
  "failed",
  "temporary_failure",
];
// teto da tabela (email_domains_records_check)
const MAX_RECORDS = 20;
// abaixo dos 16384 de octet_length(records::text): o jsonb como texto tem espaços que o JSON.stringify não põe
const MAX_RECORDS_BYTES = 14000;
export const LIST_LIMIT = 100;

export function createResend(cfg: ResendConfig): ResendClient {
  return {
    create: (name) =>
      call(cfg, "POST", "/domains", {
        name,
        region: REGION,
        tracking_subdomain: TRACKING_SUBDOMAIN,
        open_tracking: true,
        click_tracking: true,
      }),
    list: (after) => call(cfg, "GET", `/domains?limit=${LIST_LIMIT}${after ? `&after=${encodeURIComponent(after)}` : ""}`),
    get: (id) => call(cfg, "GET", `/domains/${encodeURIComponent(id)}`),
    verify: (id) => call(cfg, "POST", `/domains/${encodeURIComponent(id)}/verify`),
    remove: (id) => call(cfg, "DELETE", `/domains/${encodeURIComponent(id)}`),
  };
}

export function isOk(status: number | null): boolean {
  return status !== null && status >= 200 && status < 300;
}

// códigos de erro documentados pelo Resend (resend.com/docs/api-reference/errors, lidos em 10/10)
const RESEND_ERRORS = [
  "invalid_idempotency_key", "validation_error", "missing_api_key", "restricted_api_key", "email_above_quota",
  "invalid_permission", "suspended_api_key", "not_found", "method_not_allowed", "concurrent_idempotent_requests",
  "invalid_idempotent_request", "resource_locked", "invalid_attachment", "invalid_parameter", "missing_required_field",
  "missing_required_parameter", "daily_quota_exceeded", "monthly_quota_exceeded", "rate_limit_exceeded",
  "application_error", "service_unavailable",
];

// name do erro do Resend ({ statusCode, name, message }) para o log e o p_error: só por lista permitida (B5.3c3),
// nunca o texto que veio do Resend; name fora da lista, ou leitura que falha, vira "desconhecido"; sem name, null
export function errorName(body: unknown): string | null {
  try {
    const name = rawName(body);
    if (name === null) return null;
    return RESEND_ERRORS.includes(name) ? name : "desconhecido";
  } catch {
    return "desconhecido";
  }
}

// cada campo lido uma vez, numa const; só para classificar a recusa (isDomainLimit), nunca para log
function rawName(body: unknown): string | null {
  const name = isObj(body) ? body.name : undefined;
  return typeof name === "string" ? name : null;
}

function errorMessage(body: unknown): string {
  try {
    const message = isObj(body) ? body.message : undefined;
    return typeof message === "string" ? message : "";
  } catch {
    return "";
  }
}

// 403 "The `x` domain has been registered already."
export function isRegisteredAlready(res: ResendResponse): boolean {
  return res.status === 403 && /registered already/i.test(errorMessage(res.body));
}

// recusa por limite de domínios do plano: o texto exato não está na documentação, então a busca é defensiva e fica
// fora do 429 (rate limit) e do nome repetido
export function isDomainLimit(res: ResendResponse): boolean {
  if (res.status === null || res.status < 400 || res.status >= 500 || res.status === 429) return false;
  if (isRegisteredAlready(res)) return false;
  // name vem em snake_case (rate_limit_exceeded): _ vira espaço para a fronteira de palavra
  let name: string | null = null;
  try {
    name = rawName(res.body);
  } catch {
    // leitura que falha: sem name
  }
  const text = `${name ?? ""} ${errorMessage(res.body)}`.replace(/_/g, " ");
  return /\b(limits?|limited|quota|maximum|upgrade|plan)\b/i.test(text);
}

// domínio do create e do get; null quando falta campo, o status não é um dos 7 ou os registros não cabem na tabela
export function parseDomain(body: unknown): ResendDomain | null {
  if (!isObj(body) || !isText(body.id) || !isText(body.name) || typeof body.status !== "string") return null;
  if (!DOMAIN_STATUSES.includes(body.status) || !Array.isArray(body.records)) return null;
  if (body.records.length > MAX_RECORDS) return null;
  const records: ResendRecord[] = [];
  for (const r of body.records) {
    if (!isObj(r)) return null;
    const { record, name, type, ttl, status, value, priority } = r;
    if (![record, name, type, ttl, status, value].every((v) => typeof v === "string" && v.length <= 2048)) return null;
    if (priority !== undefined && typeof priority !== "number") return null;
    records.push({
      record: record as string,
      name: name as string,
      type: type as string,
      ttl: ttl as string,
      status: status as string,
      value: value as string,
      ...(priority === undefined ? {} : { priority }),
    });
  }
  if (new TextEncoder().encode(JSON.stringify(records)).length > MAX_RECORDS_BYTES) return null;
  const { tracking_subdomain: sub, open_tracking: open, click_tracking: click } = body;
  const tracking: ResendTracking = {
    subdomain: typeof sub === "string" && LABEL_RE.test(sub) ? sub : null,
    open: typeof open === "boolean" ? open : null,
    click: typeof click === "boolean" ? click : null,
  };
  return { id: body.id, name: body.name, status: body.status, records, tracking };
}

// página do list: só id e nome de cada domínio; null quando a forma não bate
export function parseList(body: unknown): { data: { id: string; name: string }[]; hasMore: boolean } | null {
  if (!isObj(body) || !Array.isArray(body.data) || typeof body.has_more !== "boolean") return null;
  const data: { id: string; name: string }[] = [];
  for (const d of body.data) {
    if (!isObj(d) || !isText(d.id) || !isText(d.name)) return null;
    data.push({ id: d.id, name: d.name });
  }
  return { data, hasMore: body.has_more };
}

async function call(cfg: ResendConfig, method: string, path: string, body?: Record<string, unknown>): Promise<ResendResponse> {
  if (!cfg.apiKey) throw new Error("MW_RESEND_API_KEY ausente");
  const headers: Record<string, string> = { Authorization: `Bearer ${cfg.apiKey}`, "User-Agent": USER_AGENT };
  if (body) headers["content-type"] = "application/json";
  let res: Response;
  let text: string;
  try {
    res = await cfg.fetch(`${cfg.baseUrl ?? BASE_URL}${path}`, {
      method,
      headers,
      body: body ? JSON.stringify(body) : undefined,
      signal: AbortSignal.timeout(cfg.timeoutMs),
    });
    text = await res.text();
  } catch {
    return { status: null, body: null, retryAfter: null };
  }
  const retryAfter = seconds(res.headers.get("retry-after")) ?? seconds(res.headers.get("ratelimit-reset"));
  try {
    return { status: res.status, body: text ? JSON.parse(text) : null, retryAfter };
  } catch {
    return { status: res.status, body: null, retryAfter };
  }
}

function seconds(value: string | null): number | null {
  if (value === null || !/^\d+$/.test(value.trim())) return null;
  return Number(value.trim());
}

function isText(value: unknown): value is string {
  return typeof value === "string" && value !== "" && value.length <= 253;
}

function isObj(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
