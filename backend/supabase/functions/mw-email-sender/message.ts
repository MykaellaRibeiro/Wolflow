// Monta os e-mails de um lote (B5.4b) a partir do payload do email_campaign_claim_batch (B5.4a): o snapshot da
// campanha mais, por destinatário, as variáveis do contato congeladas pelo claim na 1ª montagem do lote (B5.4b2: toda
// repetição traz as mesmas; o contato atual não é lido) e o token de descadastro.
// - variáveis: a mesma regra da prévia (mw-email-template/variables.ts, importado sem mudar: mudar aquele arquivo muda
//   o envio): no HTML o valor vai escapado; na parte texto, no assunto e no pré-cabeçalho, cru (o pré-cabeçalho é
//   escapado ao entrar no HTML);
// - pré-cabeçalho: bloco oculto logo depois do <body> (sem <body>, no começo);
// - rodapé obrigatório, fora do modelo: a frase do motivo, o endereço da empresa e o link "Descadastrar" para
//   {MW_FRONT_PUBLIC_URL}/descadastro?t=<token>; no HTML antes do último </body> (sem ele, no fim) e no fim da parte
//   texto. A frase é a do workspace congelada no agendamento (B5.4h, decisão de 15/10: footer_reason do payload); sem
//   ela (null ou payload de antes da B5.4h), o padrão "Você recebeu este e-mail porque autorizou receber comunicações de
//   {nome do workspace}.", com o nome congelado (workspace_name) ou, sem ele, o atual. Escapada no HTML sempre;
// - cabeçalhos List-Unsubscribe: <mw-email-unsubscribe?t=<token>> e List-Unsubscribe-Post: List-Unsubscribe=One-Click
//   (RFC 8058) em todo e-mail;
// - remetente "from_name" <from_local@domínio>, com o nome entre aspas;
// - B16: com a utm do payload (congelada no agendamento), a UTM entra nos links depois das variáveis e antes do rodapé
//   (utm.ts); sem ela (payload de antes da B16, null, ou o lote do envio de teste), o e-mail é o de antes. B16b: a utm
//   congelada traz o código da campanha (id), que sai como utm_id em todo link com UTM, igual em toda tentativa.
import { type Contact, type FieldValue, renderHtml, renderText } from "../mw-email-template/variables.ts";
import { parseUtm, type Utm, utmExtraBytes, utmHtml, utmText } from "./utm.ts";

export type Recipient = {
  id: string;
  position: number;
  email: string;
  first_name: string | null;
  name: string | null;
  custom: Record<string, FieldValue>;
  token: string;
};
export type Batch = {
  campaignId: string;
  batchNo: number;
  key: string;
  from: { name: string; local: string; domain: string };
  replyTo: string | null;
  subject: string;
  preheader: string | null;
  html: string;
  text: string;
  companyAddress: string;
  // B5.4h: frase do motivo e nome do workspace congelados (null = o padrão e o nome atual)
  footerReason: string | null;
  workspaceName: string | null;
  recipients: Recipient[];
  // B16: UTM congelada no agendamento; ausente ou null = sem UTM
  utm?: Utm | null;
};
export type Email = {
  from: string;
  to: string[];
  subject: string;
  html: string;
  text: string;
  reply_to?: string;
  headers: Record<string, string>;
};
// front: origem pública do front (MW_FRONT_PUBLIC_URL); unsubscribe: URL da Edge mw-email-unsubscribe
export type Links = { front: string; unsubscribe: string };

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const TOKEN_RE = /^[0-9a-f]{64}$/;
const LOCAL_RE = /^[a-z0-9._-]{1,64}$/;
const DOMAIN_RE = /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9-]{2,63}$/;
// e-mail já validado no banco (email_is_valid); aqui só a forma que não quebra o campo to
const EMAIL_RE = /^[^\s@<>",;]+@[^\s@<>",;]+$/;
export const MAX_RECIPIENTS = 100;

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const isStr = (v: unknown, max: number, min = 1): v is string =>
  typeof v === "string" && v.length >= min && v.length <= max;
const strOrNull = (v: unknown, max: number): v is string | null => v === null || isStr(v, max);
// campo que pode faltar (payload de antes da B5.4h): ausente ou null = null; string no tamanho = ela; resto = undefined
export const optionalStr = (v: unknown, max: number, min = 1): string | null | undefined =>
  v === undefined || v === null ? null : isStr(v, max, min) ? v : undefined;
// a frase do motivo tem de 10 a 300 caracteres (check do banco, 20261122120000)
export const FOOTER_REASON_MIN = 10;
export const FOOTER_REASON_MAX = 300;

// payload do claim conferido campo a campo; null quando qualquer coisa foge do contrato da B5.4a
export function parseBatch(data: unknown, campaignId: string): Batch | null {
  if (!isObj(data) || (data.status !== "claimed" && data.status !== "retry")) return null;
  const batchNo = data.batch_no;
  if (data.campaign_id !== campaignId || !UUID_RE.test(campaignId)) return null;
  if (typeof batchNo !== "number" || !Number.isInteger(batchNo) || batchNo < 1) return null;
  if (data.idempotency_key !== `mw-camp-${campaignId}-${batchNo}`) return null;
  const from = data.from;
  if (!isObj(from) || !isStr(from.name, 100) || !isStr(from.local, 64) || !LOCAL_RE.test(from.local)) return null;
  if (!isStr(from.domain, 253) || !DOMAIN_RE.test(from.domain)) return null;
  if (!strOrNull(data.reply_to, 254) || (data.reply_to !== null && !EMAIL_RE.test(data.reply_to))) return null;
  if (!isStr(data.subject, 200) || !strOrNull(data.preheader, 200)) return null;
  if (!isStr(data.html, 1_048_576) || !isStr(data.text, 1_048_576, 0) || !isStr(data.company_address, 300, 5)) return null;
  const footerReason = optionalStr(data.footer_reason, FOOTER_REASON_MAX, FOOTER_REASON_MIN);
  const workspaceName = optionalStr(data.workspace_name, 1000);
  if (footerReason === undefined || workspaceName === undefined) return null;
  const utm = parseUtm(data.utm);
  if (utm === undefined) return null;
  if (!Array.isArray(data.recipients) || data.recipients.length < 1 || data.recipients.length > MAX_RECIPIENTS) {
    return null;
  }
  const recipients: Recipient[] = [];
  for (const [i, r] of data.recipients.entries()) {
    if (!isObj(r) || r.position !== i || !isStr(r.id, 36) || !UUID_RE.test(r.id)) return null;
    if (!isStr(r.email, 254) || !EMAIL_RE.test(r.email) || !isStr(r.unsubscribe_token, 64) || !TOKEN_RE.test(r.unsubscribe_token)) {
      return null;
    }
    if (!strOrNull(r.first_name, 1000) || !strOrNull(r.name, 1000) || !isObj(r.custom)) return null;
    const custom: Record<string, FieldValue> = {};
    for (const [k, v] of Object.entries(r.custom)) {
      if (!isObj(v) || typeof v.type !== "string") return null;
      custom[k] = { type: v.type, value: v.value };
    }
    recipients.push({
      id: r.id,
      position: i,
      email: r.email,
      first_name: r.first_name,
      name: r.name,
      custom,
      token: r.unsubscribe_token,
    });
  }
  return {
    campaignId,
    batchNo,
    key: data.idempotency_key as string,
    from: { name: from.name, local: from.local, domain: from.domain },
    replyTo: data.reply_to,
    subject: data.subject,
    preheader: data.preheader,
    html: data.html,
    text: data.text,
    companyAddress: data.company_address,
    footerReason,
    workspaceName,
    recipients,
    utm,
  };
}

// rodapé, cabeçalhos e campos de cada e-mail, em bytes: a mesma folga do claim (20261116120000)
export const PER_EMAIL_OVERHEAD = 4_000;

// tamanho estimado do corpo do lote em bytes, antes de montar (para não estourar a memória da Edge): a mesma conta do
// claim da B5.4b2 (HTML e texto do snapshot, a folga e as variáveis congeladas de cada destinatário). B16: com UTM, o
// acréscimo de cada link do modelo e dos que vierem das variáveis (nas 2 partes)
export function estimatedBytes(batch: Batch): number {
  const enc = new TextEncoder();
  const base = enc.encode(batch.html).length + enc.encode(batch.text).length + PER_EMAIL_OVERHEAD;
  return batch.recipients.reduce((sum, r) => {
    const vars = JSON.stringify({ first_name: r.first_name, name: r.name, custom: r.custom });
    const extra = batch.utm ? utmExtraBytes(batch.html + vars, batch.text + vars, batch.utm) : 0;
    return sum + base + enc.encode(vars).length + extra;
  }, 0);
}

const esc = (s: string) =>
  s.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
const oneLine = (s: string) => s.replace(/[\r\n\t]+/g, " ").trim();

export const FOOTER_REASON = (workspace: string) =>
  `Você recebeu este e-mail porque autorizou receber comunicações de ${workspace}.`;

export function unsubscribePage(links: Links, token: string): string {
  return `${links.front}/descadastro?t=${token}`;
}

function footerHtml(reason: string, address: string, link: string): string {
  return `<div style="margin:0 auto;padding:24px 16px;max-width:600px;font-family:Arial,Helvetica,sans-serif;` +
    `font-size:12px;line-height:18px;color:#666666;text-align:center">` +
    `<p style="margin:0 0 8px">${esc(reason)}</p>` +
    `<p style="margin:0 0 8px">${esc(address)}</p>` +
    `<p style="margin:0"><a href="${esc(link)}" style="color:#666666;text-decoration:underline">Descadastrar</a></p>` +
    `</div>`;
}

// antes do último </body>; sem ele, no fim
function beforeBodyEnd(html: string, piece: string): string {
  let last = -1;
  for (const m of html.matchAll(/<\/body\s*>/gi)) last = m.index ?? last;
  return last < 0 ? html + piece : html.slice(0, last) + piece + html.slice(last);
}

// logo depois do 1º <body ...>; sem ele, no começo
function afterBodyStart(html: string, piece: string): string {
  const m = /<body\b[^>]*>/i.exec(html);
  if (!m) return piece + html;
  const end = m.index + m[0].length;
  return html.slice(0, end) + piece + html.slice(end);
}

export function buildEmails(batch: Batch, workspace: string, links: Links): Email[] {
  const name = oneLine(batch.from.name).replace(/["\\]/g, "\\$&");
  const from = `"${name}" <${batch.from.local}@${batch.from.domain}>`;
  const reason = batch.footerReason !== null
    ? oneLine(batch.footerReason)
    : FOOTER_REASON(oneLine(batch.workspaceName ?? workspace));
  const address = oneLine(batch.companyAddress);
  // B16: o front e a Edge de descadastro são nossos e nunca ganham UTM
  const own = [links.front, links.unsubscribe];
  const utm = batch.utm ?? null;
  return batch.recipients.map((r) => {
    const contact: Contact = { first_name: r.first_name, name: r.name, email: r.email, custom: r.custom };
    const link = unsubscribePage(links, r.token);
    let html = renderHtml(batch.html, contact);
    // B16: depois das variáveis e antes do pré-cabeçalho e do rodapé
    if (utm) html = utmHtml(html, utm, own);
    if (batch.preheader) {
      const pre = oneLine(renderText(batch.preheader, contact));
      if (pre) {
        html = afterBodyStart(html,
          `<div style="display:none;max-height:0;overflow:hidden;mso-hide:all" aria-hidden="true">${esc(pre)}</div>`);
      }
    }
    html = beforeBodyEnd(html, footerHtml(reason, address, link));
    const body = renderText(batch.text, contact);
    const text = `${utm ? utmText(body, utm, own) : body}\n\n---\n${reason}\n${address}\nDescadastrar: ${link}\n`;
    return {
      from,
      to: [r.email],
      subject: oneLine(renderText(batch.subject, contact)),
      html,
      text,
      ...(batch.replyTo ? { reply_to: batch.replyTo } : {}),
      headers: {
        "List-Unsubscribe": `<${links.unsubscribe}?t=${r.token}>`,
        "List-Unsubscribe-Post": "List-Unsubscribe=One-Click",
      },
    };
  });
}
