// B18: texto da página de captura para o prompt da campanha do WhatsApp. Lida pelo safeFetch (só https, nada interno,
// teto de 2 MB e prazo de 8 s, pela index.ts); aqui só vira texto: sem script, style, noscript, svg, template e
// comentários; tags viram espaço (blocos viram quebra de linha); entidades comuns decodificadas; espaços juntados; até
// PAGE_TEXT_MAX caracteres. O texto é DADO para a IA (vai entre <pagina> e </pagina>), nunca instrução.
export const PAGE_TEXT_MAX = 12_000;
export const PAGE_MAX_BYTES = 2_000_000;
export const PAGE_DEADLINE_MS = 8_000;

const DROP = /<(script|style|noscript|svg|template|iframe)\b[\s\S]*?<\/\1\s*>/gi;
const COMMENT = /<!--[\s\S]*?-->/g;
const BLOCK = /<\/?(p|div|br|li|ul|ol|h[1-6]|section|article|header|footer|tr|td|th|table|blockquote|hr)\b[^>]*>/gi;
const TAG = /<[^>]*>/g;
const NAMED: Record<string, string> = {
  amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", ndash: "-", mdash: "-", hellip: "...",
  aacute: "á", eacute: "é", iacute: "í", oacute: "ó", uacute: "ú", atilde: "ã", otilde: "õ", ccedil: "ç",
  acirc: "â", ecirc: "ê", ocirc: "ô", agrave: "à", Aacute: "Á", Eacute: "É", Iacute: "Í", Oacute: "Ó", Uacute: "Ú",
  Atilde: "Ã", Otilde: "Õ", Ccedil: "Ç", Acirc: "Â", Ecirc: "Ê", Ocirc: "Ô", Agrave: "À",
};

// HTML (ou texto) para texto corrido, no teto
export function pageText(raw: string, contentType: string | null): string {
  const isHtml = !contentType || /html/i.test(contentType);
  let text = raw;
  if (isHtml) {
    text = text.replace(DROP, " ").replace(COMMENT, " ").replace(BLOCK, "\n").replace(TAG, " ");
    text = text.replace(/&(#x[0-9a-f]{1,6}|#[0-9]{1,7}|[a-z]{2,8});/gi, (all, ent: string) => {
      if (ent[0] === "#") {
        const code = ent[1] === "x" || ent[1] === "X" ? parseInt(ent.slice(2), 16) : parseInt(ent.slice(1), 10);
        return Number.isFinite(code) && code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : " ";
      }
      return NAMED[ent] ?? all;
    });
  }
  text = text.replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, " ")
    .split("\n").map((l) => l.replace(/[ \t\r\f\v]+/g, " ").trim()).filter((l) => l !== "").join("\n");
  return [...text].slice(0, PAGE_TEXT_MAX).join("");
}

// só html ou texto puro viram material; o resto (imagem, pdf, binário) conta como página não lida
export function readableType(contentType: string | null): boolean {
  return contentType === null || /^\s*(text\/html|text\/plain|application\/xhtml\+xml)\b/i.test(contentType);
}
