// Envio para o Instagram (B2.6): private reply, mensagem e resposta pública.
// Regra: docs/instagram-integracao.md › Endpoints, › Envio e retry, › Classificação de erro.
// Nenhum retry aqui: cada função faz no máximo uma chamada HTTP; retry só pelo job.
// Nunca loga: token e texto da mensagem não saem deste módulo.

// origem do formato de botão e quick reply:
// ChatbotX-main/integrations/instagram/src/handlers/message/outgoing-message/ (MIT)
export type IgButton =
  | { type: "postback"; title: string; payload: string }
  | { type: "web_url"; title: string; url: string };
export type IgQuickReply = { title: string; payload: string };
// anexo de mídia (B3.20d) pela URL do arquivo; a URL é assinada e curta, e nunca sai deste módulo nem do erro
export type IgAttachment = { type: "image" | "video" | "audio" | "file"; url: string };

export type MetaErrorCategory =
  | "auth"
  | "rate_limit"
  | "window_closed"
  | "invalid_recipient"
  | "blocked"
  | "permission"
  | "policy_block"
  | "expected"
  | "invalid_param"
  | "transient"
  | "unknown";

export type MetaSendError = {
  category: MetaErrorCategory;
  retry: boolean;
  pauseAccountMs?: number;
  reconnect?: boolean;
  code?: number;
  subcode?: number;
  userMessage: string;
  rawMessage: string;
};

// headers de uso da Meta já parseados; null quando ausente ou ilegível
export type MetaUsage = {
  appUsage: Record<string, number> | null;
  businessUseCaseUsage: Record<string, unknown> | null;
};

export type SendResult =
  | { ok: true; mid?: string; commentReplyId?: string; usage: MetaUsage }
  | { ok: false; error: MetaSendError; usage: MetaUsage };

export type SendDeps = { fetch?: typeof fetch; graphVersion?: string };

const GRAPH_URL = "https://graph.instagram.com";
const DEFAULT_GRAPH_VERSION = "v26.0";
// eco com este metadata é descartado na ingestão (› Eco das nossas mensagens)
export const SENT_BY_METADATA = "SENT_BY_AUTOMACOES";
const HOUR_MS = 3_600_000;
const MESSAGING_WINDOW_MS = 24 * HOUR_MS;
const PRIVATE_REPLY_WINDOW_MS = 7 * 24 * HOUR_MS;
const NO_USAGE: MetaUsage = { appUsage: null, businessUseCaseUsage: null };
// mesmos limites do validador do grafo (B2.2)
const TEXT_MAX = 1000;
const TITLE_MAX = 20;
const BUTTONS_MAX = 3;
const QUICK_REPLIES_MAX = 13;
const URL_MAX = 2000;
// mensagem com link vai no button template: texto até 640 (B3.13b; o validador do grafo já recusa no save e no publish)
const LINK_TEXT_MAX = 640;
// mídia (B3.20d), pela documentação da Meta (Instagram API with Instagram Login › Send Messages): até 10 imagens numa
// mensagem; vídeo, áudio e arquivo (PDF), um por mensagem
const IMAGES_MAX = 10;
const ATTACHMENT_TYPES: readonly string[] = ["image", "video", "audio", "file"];
// URL no texto de erro da Meta (pode ecoar a URL assinada): trocada antes do erro sair deste módulo; desde a B3.28c o
// rawMessage já não leva o texto da Meta, e a troca fica como segunda barreira
const URL_IN_TEXT = /https?:\/\/\S+/gi;
// erro de rede do fetch: só estes nomes vão para o rawMessage
const NETWORK_ERRORS: readonly string[] = ["AbortError", "TimeoutError", "TypeError"];
const ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;
const SPACE = /\s/;
// 2xx sem id: pode ter saído; reenviar duplicaria
const NO_ID_ERROR: MetaSendError = {
  category: "unknown",
  retry: false,
  userMessage: "A Meta aceitou o envio sem confirmar o id. Confira a conversa antes de reenviar.",
  rawMessage: "resposta 2xx sem id",
};

type Rule = Pick<MetaSendError, "retry" | "pauseAccountMs" | "reconnect" | "userMessage">;
// userMessage para a tela, em pt-BR; rawMessage (B3.28c) só com categoria, código, subcódigo e status, nunca o texto da
// Meta (pode trazer nome, telefone, token, caminho ou URL, inteira ou codificada), porque vai para o log e para o job
const RULES: Record<MetaErrorCategory, Rule> = {
  auth: { retry: false, reconnect: true, userMessage: "A conexão com o Instagram expirou. Reconecte a conta." },
  rate_limit: { retry: true, userMessage: "O Instagram limitou os envios por agora. Vamos tentar de novo em instantes." },
  window_closed: {
    retry: false,
    userMessage: "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.",
  },
  invalid_recipient: { retry: false, userMessage: "O destinatário não foi encontrado no Instagram." },
  blocked: { retry: false, userMessage: "O contato bloqueou a conta ou não está disponível." },
  permission: { retry: false, userMessage: "O app não tem permissão para este envio no Instagram." },
  policy_block: {
    retry: true,
    pauseAccountMs: HOUR_MS,
    userMessage: "O Instagram bloqueou os envios da conta temporariamente. Vamos pausar por 1 hora.",
  },
  expected: { retry: false, userMessage: "O comentário ou a mensagem não existe mais no Instagram." },
  invalid_param: { retry: false, userMessage: "O Instagram recusou o conteúdo da mensagem." },
  transient: { retry: true, userMessage: "Instabilidade na conexão com o Instagram. Vamos tentar de novo." },
  unknown: { retry: false, userMessage: "O Instagram recusou o envio." },
};

// Private reply: 1 por comentário, até 7 dias; recipient.comment_id.
export function sendPrivateReply(
  args: { token: string; commentId: string; text: string; buttons?: IgButton[]; signal: AbortSignal },
  deps: SendDeps = {},
): Promise<SendResult> {
  const problem = !isId(args.commentId) ? "comentário inválido" : checkContent(args.text, args.buttons, undefined);
  if (problem) return Promise.resolve(invalid(problem));
  const message = buildMessage(args.text, undefined, args.buttons, undefined);
  return postMessage(args.token, { recipient: { comment_id: args.commentId }, message }, args.signal, deps);
}

// Mensagem: só dentro de 24 h da última mensagem do contato; recipient.id.
// Texto ou imagem (um por mensagem); botões só com texto; quick replies com qualquer um.
// attachments (B3.20d): sozinho, sem texto, imagem, botões nem quick replies; 1 anexo vai em message.attachment e de 2
// a 10 imagens em message.attachments (lista), cada um com payload.url
export async function sendMessage(
  args: {
    token: string;
    recipientId: string;
    text?: string;
    imageUrl?: string;
    attachments?: IgAttachment[];
    buttons?: IgButton[];
    quickReplies?: IgQuickReply[];
    signal: AbortSignal;
  },
  deps: SendDeps = {},
): Promise<SendResult> {
  if (args.attachments !== undefined) {
    const problem = !isId(args.recipientId)
      ? "destinatário inválido"
      : args.text !== undefined || args.imageUrl !== undefined || (args.buttons?.length ?? 0) > 0 ||
          (args.quickReplies?.length ?? 0) > 0
      ? "anexo sem texto, imagem, botões nem quick replies"
      : checkAttachments(args.attachments);
    if (problem) return invalid(problem);
    const message = buildAttachmentMessage(args.attachments);
    const result = await postMessage(args.token, { recipient: { id: args.recipientId }, message }, args.signal, deps);
    // o erro pode ir para o log e para o job: nunca com a URL assinada
    if (result.ok) return result;
    return { ...result, error: { ...result.error, rawMessage: result.error.rawMessage.replace(URL_IN_TEXT, "<url>") } };
  }
  const hasImage = args.imageUrl !== undefined;
  const problem = !isId(args.recipientId)
    ? "destinatário inválido"
    : (args.text !== undefined) === hasImage
    ? "mensagem precisa de texto ou imagem, um dos dois"
    : hasImage && !isHttps(args.imageUrl)
    ? "imagem precisa de URL https"
    : hasImage && (args.buttons?.length ?? 0) > 0
    ? "botões só com texto"
    : checkContent(args.text, args.buttons, args.quickReplies);
  if (problem) return invalid(problem);
  const message = buildMessage(args.text, args.imageUrl, args.buttons, args.quickReplies);
  return await postMessage(args.token, { recipient: { id: args.recipientId }, message }, args.signal, deps);
}

// de 1 a 10 imagens, ou 1 vídeo, áudio ou arquivo; URL https de até 2000 caracteres. null = ok
function checkAttachments(list: IgAttachment[]): string | null {
  if (!Array.isArray(list) || list.length === 0) return "anexo sem arquivo";
  if (!list.every((a) => ATTACHMENT_TYPES.includes(a.type))) return "tipo de anexo inválido";
  if (list.length > 1 && !list.every((a) => a.type === "image")) return "mais de 1 anexo só com imagens";
  if (list.length > IMAGES_MAX) return "mais de 10 imagens";
  if (!list.every((a) => textOk(a.url, URL_MAX) && isHttps(a.url))) return "anexo precisa de URL https";
  return null;
}

function buildAttachmentMessage(list: IgAttachment[]): Record<string, unknown> {
  const item = (a: IgAttachment) => ({ type: a.type, payload: { url: a.url } });
  return list.length === 1
    ? { attachment: item(list[0]), metadata: SENT_BY_METADATA }
    : { attachments: list.map(item), metadata: SENT_BY_METADATA };
}

// Resposta pública: POST /<comment_id>/replies só aceita message (texto); sem metadata.
export async function sendPublicReply(
  args: { token: string; commentId: string; text: string; signal: AbortSignal },
  deps: SendDeps = {},
): Promise<SendResult> {
  if (!isId(args.commentId)) return invalid("comentário inválido");
  if (!textOk(args.text, TEXT_MAX)) return invalid("texto fora de 1 a 1000 caracteres");
  const path = `${encodeURIComponent(args.commentId)}/replies`;
  const res = await post(path, args.token, { message: args.text }, args.signal, deps);
  if (!res.ok) return res;
  const id = isObj(res.body) ? successId(res.body.id) : null;
  if (id === null) return { ok: false, error: NO_ID_ERROR, usage: res.usage };
  return { ok: true, commentReplyId: id, usage: res.usage };
}

// Tabela › Classificação de erro: 368 (B10c), subcódigo, depois código, e só sem código o status HTTP.
export function classifyMetaError(status: number, body: unknown): MetaSendError {
  const error = isObj(body) && isObj(body.error) ? body.error : {};
  const code = toInt(error.code);
  const subcode = toInt(error.error_subcode);
  const category = categorize(status, code, subcode);
  // B3.28c: montado só com o que já é nosso ou inteiro; o error.message da Meta não sai deste módulo
  const http = Number.isInteger(status) && status >= 100 && status <= 599 ? status : 0;
  const rawMessage = `meta:${category}:${code ?? "-"}:${subcode ?? "-"}:http_${http}`;
  return { category, ...RULES[category], code, subcode, rawMessage };
}

// 24 h desde a última mensagem do contato. Sem data ou data ilegível: fora (fail closed).
export function isWithinMessagingWindow(lastInboundAt: string | null, now: Date): boolean {
  return isWithin(lastInboundAt, now, MESSAGING_WINDOW_MS);
}

// Private reply só até 7 dias depois do comentário.
export function isPrivateReplyAllowed(commentedAt: string | null, now: Date): boolean {
  return isWithin(commentedAt, now, PRIVATE_REPLY_WINDOW_MS);
}

function categorize(status: number, code: number | undefined, subcode: number | undefined): MetaErrorCategory {
  // 0º 368 com qualquer subcódigo: o bloqueio da Meta pausa a conta em todo envio (B10c)
  if (code === 368) return "policy_block";
  // 1º subcódigo da tabela
  if (subcode === 2018028) return "window_closed";
  if (subcode === 2018001) return "invalid_recipient";
  if (subcode === 1545041) return "blocked";
  if (code === 100 && subcode === 33) return "expected";
  // 2º código da tabela; 3º código fora da tabela não retenta, qualquer que seja o status
  if (code !== undefined) return codeCategory(code);
  // 4º sem código: 5xx é transitório
  return status >= 500 ? "transient" : "unknown";
}

function codeCategory(code: number): MetaErrorCategory {
  if (code === 1 || code === 2) return "transient";
  if (code === 190) return "auth";
  if (code === 4 || code === 17 || code === 613) return "rate_limit";
  if (code === 551) return "blocked";
  if (code === 368) return "policy_block";
  if (code === 230) return "expected";
  if (code === 100) return "invalid_param";
  if (code === 10 || code === 3 || (code >= 200 && code <= 299)) return "permission";
  return "unknown";
}

// null = ok; o motivo vai só em rawMessage
function checkContent(
  text: string | undefined,
  buttons: IgButton[] | undefined,
  quickReplies: IgQuickReply[] | undefined,
): string | null {
  const b = buttons ?? [];
  const q = quickReplies ?? [];
  if (text !== undefined && !textOk(text, TEXT_MAX)) return "texto fora de 1 a 1000 caracteres";
  // B3.13b: grafo publicado antes da regra do validador não chega à Meta com texto longo e link
  if (text !== undefined && b.some((x) => x.type === "web_url") && !textOk(text, LINK_TEXT_MAX)) {
    return "texto com link acima de 640 caracteres";
  }
  if (b.length > 0 && q.length > 0) return "botões e quick replies juntos";
  if (b.length > BUTTONS_MAX) return "mais de 3 botões";
  if (q.length > QUICK_REPLIES_MAX) return "mais de 13 quick replies";
  // payload vira o id da escolha no postback: único dentro da mensagem
  const payloads = new Set<string>();
  for (const button of b) {
    if (!textOk(button.title, TITLE_MAX)) return "título de botão fora de 1 a 20 caracteres";
    if (button.type === "postback" ? !isId(button.payload) : button.type !== "web_url") return "botão inválido";
    if (button.type === "postback") {
      if (payloads.has(button.payload)) return "id de botão repetido";
      payloads.add(button.payload);
    }
    // tamanho antes de parsear: não monta URL de texto gigante
    if (button.type === "web_url" && !(textOk(button.url, URL_MAX) && isHttps(button.url))) {
      return "URL do botão precisa ser https válida com até 2000 caracteres";
    }
  }
  for (const reply of q) {
    if (!textOk(reply.title, TITLE_MAX)) return "título de quick reply fora de 1 a 20 caracteres";
    if (!isId(reply.payload)) return "quick reply inválida";
    if (payloads.has(reply.payload)) return "id de quick reply repetido";
    payloads.add(reply.payload);
  }
  return null;
}

// de 1 a max code points, não só espaço; mesma regra do B2.2
function textOk(text: unknown, max: number): boolean {
  if (typeof text !== "string") return false;
  let count = 0;
  let filled = false;
  for (const ch of text) {
    if (++count > max) return false;
    if (!filled && !SPACE.test(ch)) filled = true;
  }
  return filled;
}

// id devolvido pela Meta: vale com pelo menos um caractere não branco (mark_message_sent faz btrim)
function successId(value: unknown): string | null {
  return typeof value === "string" && value.trim() !== "" ? value : null;
}

function isId(value: unknown): value is string {
  return typeof value === "string" && ID_PATTERN.test(value);
}

function isHttps(value: unknown): boolean {
  if (typeof value !== "string") return false;
  try {
    return new URL(value).protocol === "https:";
  } catch {
    return false;
  }
}

function buildMessage(
  text: string | undefined,
  imageUrl: string | undefined,
  buttons: IgButton[] | undefined,
  quickReplies: IgQuickReply[] | undefined,
): Record<string, unknown> {
  const message: Record<string, unknown> = buttons && buttons.length > 0
    ? {
      attachment: {
        type: "template",
        payload: { template_type: "button", text, buttons: buttons.map(toButton) },
      },
    }
    : imageUrl
    ? { attachment: { type: "image", payload: { url: imageUrl } } }
    : { text };
  if (quickReplies && quickReplies.length > 0) {
    message.quick_replies = quickReplies.map((q) => ({ content_type: "text", title: q.title, payload: q.payload }));
  }
  message.metadata = SENT_BY_METADATA;
  return message;
}

// só os campos do formato: nada extra vai para a Meta
function toButton(b: IgButton): IgButton {
  return b.type === "web_url"
    ? { type: "web_url", title: b.title, url: b.url }
    : { type: "postback", title: b.title, payload: b.payload };
}

async function postMessage(
  token: string,
  body: Record<string, unknown>,
  signal: AbortSignal,
  deps: SendDeps,
): Promise<SendResult> {
  const res = await post("me/messages", token, body, signal, deps);
  if (!res.ok) return res;
  const mid = isObj(res.body) ? successId(res.body.message_id) : null;
  if (mid === null) return { ok: false, error: NO_ID_ERROR, usage: res.usage };
  return { ok: true, mid, usage: res.usage };
}

// Uma chamada só. Token apenas no header Authorization, nunca na URL.
async function post(
  path: string,
  token: string,
  body: Record<string, unknown>,
  signal: AbortSignal,
  deps: SendDeps,
): Promise<{ ok: true; body: unknown; usage: MetaUsage } | { ok: false; error: MetaSendError; usage: MetaUsage }> {
  if (!token) return invalid("envio sem token");
  const doFetch = deps.fetch ?? fetch;
  const version = deps.graphVersion ?? (Deno.env.get("MW_META_GRAPH_VERSION") || DEFAULT_GRAPH_VERSION);
  let res: Response;
  try {
    res = await doFetch(`${GRAPH_URL}/${version}/${path}`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify(body),
      signal,
    });
  } catch (err) {
    // timeout pelo signal, abort ou rede: não se sabe se a Meta recebeu; só o job decide
    // B3.28c: o nome só por lista fechada (um erro de fora pode trazer qualquer name)
    const name = err instanceof Error && NETWORK_ERRORS.includes(err.name) ? err.name : "Error";
    const error: MetaSendError = { category: "transient", ...RULES.transient, rawMessage: `falha de rede: ${name}` };
    return { ok: false, error, usage: NO_USAGE };
  }
  const usage = parseUsage(res.headers);
  let parsed: unknown = null;
  try {
    parsed = await res.json();
  } catch {
    parsed = null;
  }
  if (!res.ok) return { ok: false, error: classifyMetaError(res.status, parsed), usage };
  return { ok: true, body: parsed, usage };
}

function invalid(rawMessage: string): { ok: false; error: MetaSendError; usage: MetaUsage } {
  return { ok: false, error: { category: "invalid_param", ...RULES.invalid_param, rawMessage }, usage: NO_USAGE };
}

function parseUsage(headers: Headers): MetaUsage {
  const app = parseJsonObject(headers.get("x-app-usage"));
  let appUsage: Record<string, number> | null = null;
  if (app) {
    appUsage = {};
    for (const [key, value] of Object.entries(app)) {
      if (typeof value === "number" && Number.isFinite(value)) appUsage[key] = value;
    }
  }
  return { appUsage, businessUseCaseUsage: parseJsonObject(headers.get("x-business-use-case-usage")) };
}

function parseJsonObject(value: string | null): Record<string, unknown> | null {
  if (value === null) return null;
  try {
    const parsed: unknown = JSON.parse(value);
    return isObj(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

function isWithin(at: string | null, now: Date, windowMs: number): boolean {
  if (at === null) return false;
  const t = Date.parse(at);
  const n = now.getTime();
  if (Number.isNaN(t) || Number.isNaN(n)) return false;
  // data à frente do nosso relógio (relógio da Meta adiantado) conta como dentro
  return n - t < windowMs;
}

function toInt(value: unknown): number | undefined {
  return typeof value === "number" && Number.isInteger(value) ? value : undefined;
}

function isObj(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
