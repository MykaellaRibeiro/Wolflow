// Envio de teste de uma campanha (B5.4d; desenho §3.6 e §7), com banco e Resend injetados para teste. Chamada pela tela
// com o JWT do usuário; deploy com --no-verify-jwt (o login é conferido aqui, como na mw-email-domain).
// - Corpo { campaign_id, member_ids } lido até o fim pelo readJson (1 MB, prazo absoluto de 60 s desde a entrada, 408).
// - O usuário vem só do JWT (nunca do corpo); o banco (email_campaign_test_prepare, service_role) decide tudo, na ordem
//   P0002 → 42501 → gate → membros → estado → modelo → assunto → endereço → domínio → teto (53400), e só então reserva
//   uma linha e devolve o conteúdo e os e-mails de login dos membros.
// - Os e-mails saem pelo buildEmails da mw-email-sender (assunto com "[Teste] " vindo do banco; {{email}} = e-mail do
//   membro; as outras variáveis com o texto padrão; rodapé com a frase e o nome que o banco devolve (B5.4h, regra da
//   B5.4d: rascunho com os atuais, agendada com os congelados; sem frase, o padrão com o nome) e o endereço; token
//   aleatório que não fica gravado: a /descadastro e o one-click respondem "invalid") num POST /emails/batch com a chave mw-test-<id>, sem retry.
// - O resultado vai para email_campaign_test_result (sent ou failed com o código). Falha do Resend: 502.
// - Log só com requestId e códigos por lista permitida: nunca e-mail, nome, assunto, token, URL nem a chave do Resend.
// - B3t (20261225120000): com o corpo { template_id } (sozinho), o teste de um modelo, sem campanha: o banco
//   (email_test_template_prepare) decide na ordem P0002 → 42501 → gate → endereço → domínio → teto (o mesmo de 20 por
//   hora) e devolve um destinatário só, o login de quem clicou; as variáveis sem texto padrão ganham o exemplo
//   (withExamples); o resto (envio, rodapé, token, resultado, erros e log) é o mesmo caminho do teste de campanha.
// - B36 (20270175120000): { template_id, emails } ou { campaign_id, emails } (sem member_ids): o teste para endereços
//   digitados (1 a 5) pela email_test_prepare_to, com as mesmas recusas e o mesmo teto (cada endereço que sai conta 1).
//   Inválido ou repetido: o banco devolve só a posição e a resposta é 400 "E-mail inválido: <endereço>." ou "E-mail
//   repetido: <endereço>." (o endereço nunca vai para o log). Descadastrado ou na lista de bloqueio não recebe e volta
//   em pulados com o motivo; resposta { enviados, pulados }. Sem emails, tudo igual a antes.
// Importa sem mudar mw-email-sender/message.ts e sender.ts (classify) e mw-email-domain/resend.ts: mudar esses arquivos
// passa a afetar o envio de teste.
import { BODY_DEADLINE_MS, corsHeaders, errorInfo, isObj, json, readJson } from "../_shared/http.ts";
import type { ResendResponse } from "../mw-email-domain/resend.ts";
import {
  type Batch,
  buildEmails,
  FOOTER_REASON_MAX,
  FOOTER_REASON_MIN,
  type Links,
  optionalStr,
} from "../mw-email-sender/message.ts";
import type { SendBatch } from "../mw-email-sender/resend-batch.ts";
import { classify } from "../mw-email-sender/sender.ts";

export type RpcResult = { data: unknown; error: unknown };
export type Deps = {
  // id do usuário do JWT (auth.getUser); null quando o token não vale
  userId(jwt: string): Promise<string | null>;
  // service_role: email_campaign_test_prepare e email_campaign_test_result
  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult>;
  sendBatch: SendBatch;
  frontUrl: string;
  unsubscribeUrl: string;
  hasResendKey: boolean;
  log(entry: Record<string, unknown>): void;
  // relógio do prazo de leitura do corpo (o teste injeta); padrão Date.now
  now?: () => number;
};

export const MSG = {
  method: "Método não permitido.",
  login: "Faça login para continuar.",
  invalid: "Requisição inválida.",
  slow: "A requisição demorou demais.",
  tooLarge: "A requisição passa de 1 MB.",
  provider: "O provedor de e-mail não respondeu. Tente de novo em instantes.",
  internal: "Não foi possível concluir agora. Tente de novo.",
};
// textos do banco (20261118120000) que a tela recebe como estão; outro texto com o mesmo código vira o padrão
const DB_TEXTS: Record<string, string[]> = {
  P0002: ["Campanha não encontrada.", "Modelo não encontrado."],
  "42501": ["Só admin e editor podem criar e enviar campanhas.", "Só admin e editor podem editar modelos de e-mail."],
  "22023": [
    "O envio de e-mails está desligado no momento.",
    // auditoria de 15/11 (20270172120000) e B36 (20270175120000)
    "O envio de e-mail deste workspace ainda está em liberação pela Wolf.",
    "O envio de e-mail deste workspace está pausado pela Wolf: devoluções ou reclamações acima do limite.",
    "Escolha de 1 a 5 e-mails.",
    "Escolha de 1 a 5 membros do workspace.",
    "Esta campanha não aceita mais envio de teste.",
    "Escolha um modelo salvo.",
    "Dados da campanha inválidos.",
    "Cadastre o endereço da empresa antes de enviar o teste.",
    // B3e (20270107120000): membro descadastrado no workspace
    "Este e-mail descadastrou e não recebe envios deste workspace.",
    "O domínio de envio precisa estar verificado.",
  ],
  "53400": ["Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde."],
};
const DB_STATUS: Record<string, [number, string]> = {
  P0002: [404, "Não encontrado."],
  "42501": [403, "Você não tem permissão para isso."],
  "22023": [400, "Dados inválidos."],
  "53400": [429, "Limite atingido. Tente de novo mais tarde."],
};
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const LOCAL_RE = /^[a-z0-9._-]{1,64}$/;
const DOMAIN_RE = /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9-]{2,63}$/;
const EMAIL_RE = /^[^\s@<>",;]+@[^\s@<>",;]+$/;
// o banco recusa mais de 5 com o texto dele; acima disto nem chega ao banco
const MAX_MEMBER_IDS = 50;
const MAX_TYPED = 50;
const MAX_TYPED_LEN = 320;

type CampaignInput = { campaignId: string; memberIds: string[] };
// B36: endereços digitados, num modelo ou numa campanha
type TypedInput = { emails: string[]; templateId: string | null; campaignId: string | null };
type Input = CampaignInput | { templateId: string } | TypedInput;
type Skipped = { email: string; motivo: string };
type Test = {
  id: string;
  key: string;
  workspace: string;
  batch: Batch;
};

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const now = deps.now ?? Date.now;
    // o prazo do corpo conta desde a entrada do pedido
    const deadlineAt = now() + BODY_DEADLINE_MS;
    const cors = corsHeaders(req.headers.get("origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: MSG.method }, 405, { ...cors, Allow: "POST, OPTIONS" });

    const requestId = crypto.randomUUID();
    let testId: string | null = null;
    try {
      // o corpo é lido até o fim antes de qualquer resposta
      const body = await readJson(req, Math.max(0, deadlineAt - now()));
      if (body.status === 408) return json({ error: MSG.slow }, 408, cors);
      if (body.status === 413) return json({ error: MSG.tooLarge }, 413, cors);
      const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      const user = jwt ? await deps.userId(jwt) : null;
      if (!user || !UUID_RE.test(user)) return json({ error: MSG.login }, 401, cors);
      const input = body.status === 200 ? parseInput(body.value) : null;
      if (!input) return json({ error: MSG.invalid }, 400, cors);
      // sem configuração, nada é reservado
      const links = linksOf(deps);
      if (!links || !deps.hasResendKey) {
        deps.log({ msg: "mw-email-send-test: configuração ausente", requestId, codigo: "config" });
        return json({ error: MSG.internal }, 500, cors);
      }

      if ("emails" in input) return await typedTest(deps, input, user, links, requestId, cors);
      const prep = "templateId" in input
        ? await deps.rpc("email_test_template_prepare", { p_user_id: user, p_template_id: input.templateId })
        : await deps.rpc("email_campaign_test_prepare", {
          p_user_id: user,
          p_campaign_id: input.campaignId,
          p_member_ids: input.memberIds,
        });
      if (prep.error) return dbError(prep.error, cors);
      testId = isObj(prep.data) && typeof prep.data.test_id === "string" && UUID_RE.test(prep.data.test_id)
        ? prep.data.test_id
        : null;
      const test = "templateId" in input ? parseTemplateTest(prep.data, input.templateId, user) : parseTest(prep.data, input);
      if (!test) {
        if (testId) await finish(deps, testId, "failed", "payload_invalido", requestId);
        throw new Error("email_campaign_test_prepare fora do formato");
      }

      const emails = buildEmails(test.batch, test.workspace, links);
      const res: ResendResponse = await deps.sendBatch(test.key, JSON.stringify(emails));
      const outcome = classify(res, emails.length);
      if (outcome.outcome === "sent") {
        await finish(deps, test.id, "sent", null, requestId);
        return json({ enviados: emails.length }, 200, cors);
      }
      await finish(deps, test.id, "failed", outcome.code, requestId);
      deps.log({ msg: "mw-email-send-test: provedor", requestId, resultado: "failed", codigo: outcome.code });
      return json({ error: MSG.provider }, 502, cors);
    } catch (err) {
      deps.log({ msg: "mw-email-send-test: erro", requestId, ...errorInfo(err) });
      return json({ error: MSG.internal }, 500, cors);
    }
  };
}

// B36: o teste para endereços digitados; o resto (envio, resultado, erros) é o mesmo caminho
async function typedTest(
  deps: Deps,
  input: TypedInput,
  user: string,
  links: Links,
  requestId: string,
  cors: Record<string, string>,
): Promise<Response> {
  const prep = await deps.rpc("email_test_prepare_to", {
    p_user_id: user,
    p_template_id: input.templateId,
    p_campaign_id: input.campaignId,
    p_emails: input.emails,
  });
  if (prep.error) return dbError(prep.error, cors);
  const data = prep.data;
  // inválido ou repetido: a posição (1 a 5) vem do banco; o texto leva o endereço como foi digitado (sem log)
  for (const [field, text] of [["invalid", "E-mail inválido"], ["repeated", "E-mail repetido"]] as const) {
    const at = isObj(data) ? data[field] : undefined;
    if (typeof at === "number" && Number.isInteger(at) && at >= 1 && at <= input.emails.length) {
      return json({ error: `${text}: ${input.emails[at - 1].trim()}.` }, 400, cors);
    }
  }
  const skipped = isObj(data) ? parseSkipped(data.skipped) : null;
  if (!skipped) throw new Error("email_test_prepare_to fora do formato");
  // todos pulados: nada reservado, nada enviado
  if (isObj(data) && data.test_id === null && Array.isArray(data.recipients) && data.recipients.length === 0) {
    return json({ enviados: 0, pulados: skipped }, 200, cors);
  }
  const testId = isObj(data) && typeof data.test_id === "string" && UUID_RE.test(data.test_id) ? data.test_id : null;
  const test = parseTypedTest(data, input, user);
  if (!test) {
    if (testId) await finish(deps, testId, "failed", "payload_invalido", requestId);
    throw new Error("email_test_prepare_to fora do formato");
  }
  const emails = buildEmails(test.batch, test.workspace, links);
  const res: ResendResponse = await deps.sendBatch(test.key, JSON.stringify(emails));
  const outcome = classify(res, emails.length);
  if (outcome.outcome === "sent") {
    await finish(deps, test.id, "sent", null, requestId);
    return json({ enviados: emails.length, pulados: skipped }, 200, cors);
  }
  await finish(deps, test.id, "failed", outcome.code, requestId);
  deps.log({ msg: "mw-email-send-test: provedor", requestId, resultado: "failed", codigo: outcome.code });
  return json({ error: MSG.provider }, 502, cors);
}

// grava o resultado; se falhar, só o log (o e-mail já saiu ou já falhou)
async function finish(deps: Deps, testId: string, outcome: "sent" | "failed", code: string | null, requestId: string) {
  try {
    const r = await deps.rpc("email_campaign_test_result", { p_test_id: testId, p_outcome: outcome, p_error_code: code });
    if (r.error) throw r.error;
  } catch (err) {
    deps.log({ msg: "mw-email-send-test: resultado não gravado", requestId, ...errorInfo(err) });
  }
}

// erro do banco: código conhecido vira o HTTP dele com o texto da lista (ou o padrão do código); o resto é exceção
function dbError(error: unknown, cors: Record<string, string>): Response {
  const code = isObj(error) && typeof error.code === "string" ? error.code : "";
  const mapped = DB_STATUS[code];
  if (!mapped) throw error;
  const message = isObj(error) && typeof error.message === "string" ? error.message : "";
  const text = DB_TEXTS[code].includes(message) ? message : mapped[1];
  return json({ error: text }, mapped[0], cors);
}

// B3t: { template_id } sozinho (sem campaign_id nem member_ids) é o teste de modelo. B36: com emails, o modelo ou a
// campanha (um dos dois) para os endereços digitados, sem member_ids
function parseInput(value: unknown): Input | null {
  if (isObj(value) && "emails" in value) {
    if ("member_ids" in value || ("template_id" in value) === ("campaign_id" in value)) return null;
    const id = "template_id" in value ? value.template_id : value.campaign_id;
    const emails = value.emails;
    if (typeof id !== "string" || !UUID_RE.test(id) || !Array.isArray(emails) || emails.length > MAX_TYPED) return null;
    if (!emails.every((e) => typeof e === "string" && e.length <= MAX_TYPED_LEN)) return null;
    const lower = id.toLowerCase();
    return {
      emails: emails as string[],
      templateId: "template_id" in value ? lower : null,
      campaignId: "campaign_id" in value ? lower : null,
    };
  }
  if (isObj(value) && "template_id" in value) {
    if ("campaign_id" in value || "member_ids" in value) return null;
    const id = value.template_id;
    return typeof id === "string" && UUID_RE.test(id) ? { templateId: id.toLowerCase() } : null;
  }
  if (!isObj(value) || typeof value.campaign_id !== "string" || !UUID_RE.test(value.campaign_id)) return null;
  const ids = value.member_ids;
  if (!Array.isArray(ids) || ids.length > MAX_MEMBER_IDS) return null;
  if (!ids.every((id) => typeof id === "string" && UUID_RE.test(id))) return null;
  return { campaignId: value.campaign_id.toLowerCase(), memberIds: (ids as string[]).map((id) => id.toLowerCase()) };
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

const isStr = (v: unknown, max: number, min = 1): v is string => typeof v === "string" && v.length >= min && v.length <= max;

// conteúdo do prepare conferido campo a campo; os membros na ordem pedida
function parseTest(data: unknown, input: CampaignInput): Test | null {
  if (!isObj(data) || !isStr(data.test_id, 36) || !UUID_RE.test(data.test_id)) return null;
  if (data.idempotency_key !== `mw-test-${data.test_id}` || data.campaign_id !== input.campaignId) return null;
  const from = data.from;
  if (!isObj(from) || !isStr(from.name, 100) || !isStr(from.local, 64) || !LOCAL_RE.test(from.local)) return null;
  if (!isStr(from.domain, 253) || !DOMAIN_RE.test(from.domain) || !isStr(data.workspace_name, 200)) return null;
  if (data.reply_to !== null && (!isStr(data.reply_to, 254) || !EMAIL_RE.test(data.reply_to))) return null;
  if (!isStr(data.subject, 220) || !data.subject.startsWith("[Teste] ")) return null;
  if (data.preheader !== null && !isStr(data.preheader, 200)) return null;
  if (!isStr(data.html, 1_048_576) || !isStr(data.text, 1_048_576, 0) || !isStr(data.company_address, 300, 5)) return null;
  // B5.4h: a frase do rodapé (atual no rascunho, congelada na agendada; null ou ausente = o padrão com o nome)
  const footerReason = optionalStr(data.footer_reason, FOOTER_REASON_MAX, FOOTER_REASON_MIN);
  if (footerReason === undefined) return null;
  const recipients = data.recipients;
  if (!Array.isArray(recipients) || recipients.length !== input.memberIds.length) return null;
  const out: Batch["recipients"] = [];
  for (const [i, r] of recipients.entries()) {
    if (!isObj(r) || r.user_id !== input.memberIds[i] || !isStr(r.email, 254) || !EMAIL_RE.test(r.email)) return null;
    out.push({ id: r.user_id, position: i, email: r.email, first_name: null, name: null, custom: {}, token: randomToken() });
  }
  return {
    id: data.test_id,
    key: data.idempotency_key as string,
    workspace: data.workspace_name,
    batch: {
      campaignId: input.campaignId,
      batchNo: 1,
      key: data.idempotency_key as string,
      from: { name: from.name, local: from.local, domain: from.domain },
      replyTo: data.reply_to as string | null,
      subject: data.subject,
      preheader: data.preheader as string | null,
      html: data.html,
      text: data.text,
      companyAddress: data.company_address,
      footerReason,
      workspaceName: null,
      recipients: out,
    },
  };
}

// B3t: conteúdo do teste de modelo conferido campo a campo; um destinatário só, o próprio usuário do JWT; sem
// resposta-para e sem pré-cabeçalho; as variáveis sem texto padrão ganham o exemplo (withExamples)
function parseTemplateTest(data: unknown, templateId: string, user: string): Test | null {
  if (!isObj(data) || !isStr(data.test_id, 36) || !UUID_RE.test(data.test_id)) return null;
  if (data.idempotency_key !== `mw-test-${data.test_id}` || data.template_id !== templateId) return null;
  const from = data.from;
  if (!isObj(from) || !isStr(from.name, 100) || !isStr(from.local, 64) || !LOCAL_RE.test(from.local)) return null;
  if (!isStr(from.domain, 253) || !DOMAIN_RE.test(from.domain) || !isStr(data.workspace_name, 200)) return null;
  if (data.reply_to !== null || data.preheader !== null) return null;
  if (!isStr(data.subject, 220) || !data.subject.startsWith("[Teste] ")) return null;
  if (!isStr(data.html, 1_048_576) || !isStr(data.text, 1_048_576, 0) || !isStr(data.company_address, 300, 5)) return null;
  const footerReason = optionalStr(data.footer_reason, FOOTER_REASON_MAX, FOOTER_REASON_MIN);
  if (footerReason === undefined) return null;
  const recipients = data.recipients;
  if (!Array.isArray(recipients) || recipients.length !== 1) return null;
  const [r] = recipients;
  if (!isObj(r) || r.user_id !== user || !isStr(r.email, 254) || !EMAIL_RE.test(r.email)) return null;
  return {
    id: data.test_id,
    key: data.idempotency_key as string,
    workspace: data.workspace_name,
    batch: {
      campaignId: templateId,
      batchNo: 1,
      key: data.idempotency_key as string,
      from: { name: from.name, local: from.local, domain: from.domain },
      replyTo: null,
      subject: data.subject,
      preheader: null,
      html: withExamples(data.html, true),
      text: withExamples(data.text, false),
      companyAddress: data.company_address,
      footerReason,
      workspaceName: null,
      recipients: [{ id: user, position: 0, email: r.email, first_name: null, name: null, custom: {}, token: randomToken() }],
    },
  };
}

// B36: os pulados (endereço e motivo) como o banco devolve; senão null
function parseSkipped(value: unknown): Skipped[] | null {
  if (!Array.isArray(value) || value.length > 5) return null;
  const out: Skipped[] = [];
  for (const s of value) {
    if (!isObj(s) || !isStr(s.email, 254) || !EMAIL_RE.test(s.email) || !isStr(s.motivo, 200)) return null;
    out.push({ email: s.email, motivo: s.motivo });
  }
  return out;
}

// B36: conteúdo do teste para endereços digitados, conferido campo a campo; de 1 a 5 destinatários; o modelo sem
// resposta-para nem pré-cabeçalho e com os exemplos (como no B3t); a campanha como no teste de campanha
function parseTypedTest(data: unknown, input: TypedInput, user: string): Test | null {
  if (!isObj(data) || !isStr(data.test_id, 36) || !UUID_RE.test(data.test_id)) return null;
  if (data.idempotency_key !== `mw-test-${data.test_id}`) return null;
  if (data.template_id !== input.templateId || data.campaign_id !== input.campaignId) return null;
  const from = data.from;
  if (!isObj(from) || !isStr(from.name, 100) || !isStr(from.local, 64) || !LOCAL_RE.test(from.local)) return null;
  if (!isStr(from.domain, 253) || !DOMAIN_RE.test(from.domain) || !isStr(data.workspace_name, 200)) return null;
  const template = input.templateId !== null;
  if (template && (data.reply_to !== null || data.preheader !== null)) return null;
  if (data.reply_to !== null && (!isStr(data.reply_to, 254) || !EMAIL_RE.test(data.reply_to))) return null;
  if (data.preheader !== null && !isStr(data.preheader, 200)) return null;
  if (!isStr(data.subject, 220) || !data.subject.startsWith("[Teste] ")) return null;
  if (!isStr(data.html, 1_048_576) || !isStr(data.text, 1_048_576, 0) || !isStr(data.company_address, 300, 5)) return null;
  const footerReason = optionalStr(data.footer_reason, FOOTER_REASON_MAX, FOOTER_REASON_MIN);
  if (footerReason === undefined) return null;
  const recipients = data.recipients;
  if (!Array.isArray(recipients) || recipients.length < 1 || recipients.length > 5) return null;
  const out: Batch["recipients"] = [];
  for (const [i, r] of recipients.entries()) {
    if (!isObj(r) || !isStr(r.email, 254) || !EMAIL_RE.test(r.email)) return null;
    out.push({ id: user, position: i, email: r.email, first_name: null, name: null, custom: {}, token: randomToken() });
  }
  return {
    id: data.test_id,
    key: data.idempotency_key as string,
    workspace: data.workspace_name,
    batch: {
      campaignId: (input.templateId ?? input.campaignId) as string,
      batchNo: 1,
      key: data.idempotency_key as string,
      from: { name: from.name, local: from.local, domain: from.domain },
      replyTo: data.reply_to as string | null,
      subject: data.subject,
      preheader: data.preheader as string | null,
      html: template ? withExamples(data.html, true) : data.html,
      text: template ? withExamples(data.text, false) : data.text,
      companyAddress: data.company_address,
      footerReason,
      workspaceName: null,
      recipients: out,
    },
  };
}

// B3t: {{first_name}}, {{name}} e {{custom.x}} sem texto padrão ganham o exemplo como texto padrão (Maria, Maria Silva e
// exemplo); com texto padrão, fica o do modelo. No HTML o delimitador é &quot; (vale em texto e em alt/title); no texto,
// aspas. {{email}} fica como está: o valor é o login de quem clicou
const EXAMPLES: Record<string, string> = { first_name: "Maria", name: "Maria Silva" };
const NO_FALLBACK = /\{\{(first_name|name|custom\.[^\s{}|"&<>]{1,64})\}\}/g;
export function withExamples(source: string, html: boolean): string {
  return source.replace(NO_FALLBACK, (_, name: string) => {
    const example = EXAMPLES[name] ?? "exemplo";
    return html ? `{{${name}|&quot;${example}&quot;}}` : `{{${name}|"${example}"}}`;
  });
}

// 32 bytes aleatórios em hex: o formato do token de descadastro, sem linha no banco (não descadastra ninguém)
function randomToken(): string {
  return Array.from(crypto.getRandomValues(new Uint8Array(32)), (b) => b.toString(16).padStart(2, "0")).join("");
}
