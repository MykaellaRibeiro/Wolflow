// Purchase pela API de Conversões do Meta (B20b; levantamento de 04/11, seção 1). Sem estado e sem log:
// - buildEvent: o evento da venda. E-mail (aparado e em minúsculas), telefone (só os dígitos, com o país, sem "+") e o
//   id do contato vão em SHA-256 hex; fbc, fbp, IP e navegador vão crus, só quando passam no formato (um rastreio
//   torto não derruba o evento); event_time em segundos, nunca no futuro; event_id = o id da venda; valor em decimal
//   pelas casas da moeda; action_source "website" só com navegador e página (o Meta exige os 2), senão
//   "system_generated" (não confirmado: a prova com test_event_code confirma);
// - sendPurchase: POST graph.facebook.com/<versão>/<pixel>/events com o token no cabeçalho, sem retry (o retry é do
//   job). Resultado só com código nosso (a categoria, o código e o subcódigo inteiros e o status HTTP pelo
//   classifyMetaError do _shared), nunca o texto do Meta: 190 = paused (o workspace pausa até um token novo); rede,
//   prazo, 5xx, 1, 2, 4, 17 e 613 = retry; o resto = failed.
import { classifyMetaError } from "../_shared/ig-send.ts";

export const GRAPH_URL = "https://graph.facebook.com";
export const DEFAULT_GRAPH_VERSION = "v26.0";

export type SaleEvent = {
  event_id: string;
  event_time: string;
  email: string | null;
  phone: string | null;
  contact_id: string | null;
  fbc: string | null;
  fbp: string | null;
  ip: string | null;
  user_agent: string | null;
  page_url: string | null;
  amount_minor: number;
  currency: string;
  order_id: string;
};
export type Purchase = { pixelId: string; token: string; testEventCode: string | null; event: Record<string, unknown> };
export type SendOutcome =
  | { result: "sent"; fbtraceId: string | null }
  | { result: "retry" | "failed" | "paused"; code: string };
export type SendDeps = { fetch?: typeof fetch; version?: string; signal: AbortSignal };

const FBC = /^fb\.[0-9]\.[0-9]{10,13}\.[!-~]{1,500}$/;
const FBP = /^fb\.[0-9]\.[0-9]{10,13}\.[0-9]{1,30}$/;
const IPV4 = /^(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])){3}$/;
const IPV6 = /^[0-9A-Fa-f:.]{2,45}$/;
// deno-lint-ignore no-control-regex
const CONTROL = /[\u0000-\u001f\u007f-\u009f]/;
const PIXEL = /^[0-9]{5,20}$/;
const TEST_CODE = /^[A-Za-z0-9]{1,64}$/;
const TRACE = /^[A-Za-z0-9_-]{1,100}$/;
const VERSION = /^v[0-9]{1,3}\.[0-9]$/;
const NETWORK: Record<string, string> = { TimeoutError: "rede:prazo", AbortError: "rede:abort", TypeError: "rede:falha" };

export async function sha256Hex(text: string): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
  return Array.from(digest, (b) => b.toString(16).padStart(2, "0")).join("");
}

export const normEmail = (email: string) => email.trim().toLowerCase();
export const normPhone = (phone: string) => phone.replace(/[^0-9]/g, "");

// casas decimais da moeda pelo ICU (BRL e USD 2, JPY 0, KWD 3); moeda que o ICU não conhece: 2
export function minorDigits(currency: string): number {
  try {
    const d = new Intl.NumberFormat("en", { style: "currency", currency }).resolvedOptions().maximumFractionDigits;
    return typeof d === "number" && d >= 0 && d <= 4 ? d : 2;
  } catch {
    return 2;
  }
}

export function eventValue(amountMinor: number, currency: string): number {
  const d = minorDigits(currency);
  return Number((amountMinor / 10 ** d).toFixed(d));
}

const cleanText = (v: string | null, max: number) =>
  typeof v === "string" && v.length >= 1 && v.length <= max && !CONTROL.test(v) ? v : null;

function pageUrl(v: string | null): string | null {
  const raw = cleanText(v, 2048);
  if (!raw) return null;
  try {
    const u = new URL(raw);
    return u.protocol === "https:" || u.protocol === "http:" ? raw : null;
  } catch {
    return null;
  }
}

export async function buildEvent(e: SaleEvent, nowMs: number): Promise<Record<string, unknown>> {
  const user: Record<string, unknown> = {};
  const email = e.email ? normEmail(e.email) : "";
  if (email) user.em = [await sha256Hex(email)];
  const phone = e.phone ? normPhone(e.phone) : "";
  if (phone) user.ph = [await sha256Hex(phone)];
  if (e.contact_id) user.external_id = [await sha256Hex(e.contact_id)];
  if (e.fbc && FBC.test(e.fbc)) user.fbc = e.fbc;
  if (e.fbp && FBP.test(e.fbp)) user.fbp = e.fbp;
  if (e.ip && (IPV4.test(e.ip) || (e.ip.includes(":") && IPV6.test(e.ip)))) user.client_ip_address = e.ip;
  const ua = cleanText(e.user_agent, 1024);
  if (ua) user.client_user_agent = ua;
  const url = pageUrl(e.page_url);
  const website = ua !== null && url !== null;
  const at = Math.floor(Date.parse(e.event_time) / 1000);
  return {
    event_name: "Purchase",
    event_time: Math.min(at, Math.floor(nowMs / 1000)),
    event_id: e.event_id,
    action_source: website ? "website" : "system_generated",
    ...(website ? { event_source_url: url } : {}),
    user_data: user,
    custom_data: { value: eventValue(e.amount_minor, e.currency), currency: e.currency, order_id: e.order_id },
  };
}

export function graphVersion(raw: string | undefined): string {
  return raw && VERSION.test(raw) ? raw : DEFAULT_GRAPH_VERSION;
}

export async function sendPurchase(p: Purchase, deps: SendDeps): Promise<SendOutcome> {
  if (!PIXEL.test(p.pixelId)) return { result: "failed", code: "config:pixel" };
  if (!p.token) return { result: "paused", code: "config:token" };
  const body: Record<string, unknown> = { data: [p.event] };
  if (p.testEventCode && TEST_CODE.test(p.testEventCode)) body.test_event_code = p.testEventCode;
  let res: Response;
  try {
    res = await (deps.fetch ?? fetch)(`${GRAPH_URL}/${graphVersion(deps.version)}/${p.pixelId}/events`, {
      method: "POST",
      headers: { Authorization: `Bearer ${p.token}`, "content-type": "application/json" },
      body: JSON.stringify(body),
      signal: deps.signal,
    });
  } catch (err) {
    // prazo, abort ou rede: não se sabe se o Meta recebeu; o job repete com o mesmo event_id (o Meta deduplica)
    const name = err instanceof Error ? err.name : "";
    return { result: "retry", code: NETWORK[name] ?? "rede:falha" };
  }
  let parsed: unknown = null;
  try {
    parsed = await res.json();
  } catch {
    parsed = null;
  }
  const obj = typeof parsed === "object" && parsed !== null ? parsed as Record<string, unknown> : {};
  if (res.ok) {
    if (obj.events_received !== 1) return { result: "failed", code: `meta:sem_recebimento:http_${res.status}` };
    const trace = typeof obj.fbtrace_id === "string" && TRACE.test(obj.fbtrace_id) ? obj.fbtrace_id : null;
    return { result: "sent", fbtraceId: trace };
  }
  const err = classifyMetaError(res.status, parsed);
  const code = err.rawMessage;
  if (err.category === "auth") return { result: "paused", code };
  if (err.category === "transient" || err.category === "rate_limit") return { result: "retry", code };
  if (err.category === "unknown" && res.status >= 500) return { result: "retry", code };
  return { result: "failed", code };
}
