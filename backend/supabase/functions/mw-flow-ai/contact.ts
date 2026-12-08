// B18c-6: dado de contato achado pelo código (achado ALTO do Codex no pedido 14: a proibição estava só no pedido à IA).
// Acha e-mail, telefone do Brasil (com ou sem 55 e DDD, celular local com hífen, 0800) e de fora (com +), e link ou
// endereço do WhatsApp, tel: e mailto:. Os links do formulário (live e oferta) não contam: saem do texto antes da busca.
// Funções puras; nenhuma devolve o trecho achado (o contato nunca vai para o log).

const EMAIL = /[a-z0-9._%+-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}/gi;
const WHATSAPP = /(?<![\w.-])(?:https?:\/\/)?(?:www\.)?(?:wa\.me|(?:api|web|chat)\.whatsapp\.com|whatsapp\.com)\/?[^\s<>"'`]*/gi;
const SCHEME = /\b(?:tel|mailto|whatsapp|sms):[^\s<>"'`]+/gi;
// Brasil: 55 opcional, DDD (com ou sem parênteses), 8 ou 9 dígitos com separador opcional
const PHONE_BR = /(?<![\d+])(?:\+?55[\s.-]?)?\(?\d{2}\)?[\s.-]?9?\d{4}[\s.-]?\d{4}(?!\d)/g;
// celular sem DDD (9xxxx-xxxx) e 0800
const PHONE_LOCAL = /(?<![\d+])(?:9\d{4}[\s-]\d{4}|0[3589]00[\s.-]?\d{3}[\s.-]?\d{4})(?!\d)/g;
// de fora: + e de 8 a 15 dígitos com separadores; número grande com ponto de milhar (+1.000.000) não é telefone
const PHONE_PLUS = /(?<![\w+])\+\d[\d\s().-]{5,22}\d(?!\d)/g;
const THOUSANDS = /^\+\d{1,3}(?:\.\d{3})+$/;

// o erro de contato para a nova chamada à IA (o mesmo nos 2 geradores: lançamento e Gerar com IA, B18d)
export const CONTACT_ERROR_TEXT =
  "dado de contato (telefone, e-mail ou link do WhatsApp) no texto, na pergunta ou nas opções; tire o contato";

type Span = [number, number];

function spans(text: string): Span[] {
  const out: Span[] = [];
  for (const re of [WHATSAPP, SCHEME, EMAIL, PHONE_BR, PHONE_LOCAL]) {
    for (const m of text.matchAll(re)) out.push([m.index!, m.index! + m[0].length]);
  }
  for (const m of text.matchAll(PHONE_PLUS)) {
    const digits = m[0].replace(/\D/g, "").length;
    if (digits >= 8 && digits <= 15 && !THOUSANDS.test(m[0])) out.push([m.index!, m.index! + m[0].length]);
  }
  return out.sort((a, b) => a[0] - b[0]);
}

// os links permitidos (os do formulário) trocados por espaço antes da busca
function withoutAllowed(text: string, allowed: Iterable<string>): string {
  let t = text;
  for (const url of allowed) if (url) t = t.split(url).join(" ");
  return t;
}

// há dado de contato no texto (fora dos links permitidos)?
export function hasContact(text: string, allowed: Iterable<string> = []): boolean {
  return spans(withoutAllowed(text, allowed)).length > 0;
}

// o texto sem os trechos de contato (espaços e pontuação arrumados) e quantos trechos saíram
export function stripContacts(text: string): { text: string; removed: number } {
  const found = spans(text);
  if (found.length === 0) return { text, removed: 0 };
  let out = "";
  let at = 0;
  let removed = 0;
  for (const [from, to] of found) {
    if (to <= at) continue;
    // trechos que se sobrepõem (o mesmo telefone por 2 regras) contam 1 vez
    if (from >= at) removed++;
    out += text.slice(at, Math.max(at, from)) + " ";
    at = to;
  }
  out += text.slice(at);
  const tidy = out.replace(/\(\s*\)|\[\s*\]/g, " ").replace(/[ \t]{2,}/g, " ").replace(/\s+([,.;:!?)])/g, "$1")
    .replace(/[\s:,;-]+$/g, "").trim();
  return { text: tidy, removed };
}
