// Saneador do HTML de e-mail (desenho §2.2, decisão 012; porta do scripts/spike-b5-3a.ts:95-164): sanitize-html 2.18.0
// com lista de tags e atributos, css-tree 3.2.1 no <style>, e a camada fina das marcas dos comentários condicionais do
// Outlook (cada marca vira token com nonce antes do sanitize-html e volta depois; condição fora da lista apaga o bloco
// com o miolo). Uma porta só: o HTML colado e a saída do MJML passam por aqui. url() de CSS só do bucket
// mw-email-assets (<uuid>.<png|jpg|gif>); <img src> https de fora fica e vira aviso (B5.3c, D3).
// Também a parte texto (html-to-text 10.0.1), com as variáveis literais.
import sanitizeHtmlUntyped from "npm:sanitize-html@2.18.0";
import * as csstreeUntyped from "npm:css-tree@3.2.1";
import { convert as convertUntyped } from "npm:html-to-text@10.0.1";

type CssNode = { type: string; name?: string; property?: string; value?: unknown; prelude?: CssNode };
type CssList = { remove(item: unknown): void };
type CssTree = {
  parse(css: string, options: Record<string, unknown>): unknown;
  walk(ast: unknown, options: { enter(node: CssNode, item: unknown, list: CssList | null): void }): void;
  generate(ast: unknown): string;
};
type Frame = { tag: string; attribs: Record<string, string> };
const sanitizeHtml = sanitizeHtmlUntyped as unknown as (html: string, options: Record<string, unknown>) => string;
const csstree = csstreeUntyped as unknown as CssTree;
const convert = convertUntyped as unknown as (html: string, options: Record<string, unknown>) => string;

// condições aceitas nas marcas do Outlook; qualquer outra apaga o bloco inteiro
const CC_COND = /^(!?mso|(gte|lte|gt|lt) mso \d{1,2}|!?ie|mso \| ie)$/i;
const STYLE_PROPS = new Set([
  "color", "background", "background-color", "background-image", "background-position", "background-repeat",
  "background-size", "font", "font-family", "font-size", "font-style", "font-weight", "line-height", "letter-spacing",
  "text-align", "text-decoration", "text-transform", "vertical-align", "white-space", "word-break", "word-wrap",
  "overflow-wrap", "direction", "display", "width", "min-width", "max-width", "height", "min-height", "max-height",
  "margin", "margin-top", "margin-right", "margin-bottom", "margin-left", "padding", "padding-top", "padding-right",
  "padding-bottom", "padding-left", "border", "border-top", "border-right", "border-bottom", "border-left",
  "border-color", "border-style", "border-width", "border-radius", "border-collapse", "border-spacing", "table-layout",
  "float", "clear", "overflow", "visibility", "opacity", "box-sizing", "outline", "word-spacing",
  "-webkit-text-size-adjust", "-ms-text-size-adjust", "-ms-interpolation-mode",
  // do Outlook usados em style="" (no <style> qualquer mso- passa pelo allowedProp)
  "mso-hide", "mso-line-height-rule", "mso-table-lspace", "mso-table-rspace", "mso-padding-alt", "mso-border-alt",
  "mso-font-width", "mso-text-raise", "mso-height-rule", "mso-ansi-font-size", "mso-bidi-font-size",
  "mso-fit-shape-to-text",
  // B15: layout e acabamento sem risco (o valor continua pela mesma regra: sem url(), sem função fora das de cor)
  "flex", "flex-direction", "flex-wrap", "flex-flow", "flex-grow", "flex-shrink", "flex-basis", "justify-content",
  "align-items", "align-self", "align-content", "gap", "row-gap", "column-gap", "order", "box-shadow", "text-shadow",
  "list-style", "list-style-type", "list-style-position", "text-indent", "text-overflow", "font-variant",
  "border-top-left-radius", "border-top-right-radius", "border-bottom-left-radius", "border-bottom-right-radius",
  "object-fit",
]);
const allowedProp = (p: string) => STYLE_PROPS.has(p) || p.startsWith("mso-");

// B15: toda retirada do saneador vira aviso (o que saiu e por quê); quem chama junta. Sem coletor, nada muda
export type Report = (item: string, motivo: string) => void;
export const REMOVED = {
  tag: "Elemento não permitido em e-mail (segurança).",
  link: "Folha de estilo ou fonte externa não é carregada no e-mail; vale a fonte de reserva.",
  event: "Código em evento (on...) não é permitido.",
  attr: "Atributo que o e-mail não usa.",
  url: "Endereço não permitido (só https e mailto).",
  dataImage: "Imagem embutida (data:): ao salvar, ela é trazida para as imagens do workspace.",
  styleProp: "Estilo que o e-mail não aceita.",
  styleValue: "Valor de estilo não permitido (imagem de fora, função ou código).",
  font: "Fonte da web não é carregada no e-mail; vale a fonte de reserva.",
  atrule: "Regra de CSS não usada em e-mail.",
  rule: "Regra de CSS ilegível.",
  styleBlock: "Bloco de estilo com conteúdo não permitido.",
  meta: "Meta não permitido (só utf-8).",
  cond: "Bloco condicional desconhecido.",
};

// as declarações de um style="" (leitura simples, só para o aviso; quem decide continua sendo o sanitize-html)
function styleDecls(style: string): [string, string][] {
  return style.split(";").map((d) => {
    const at = d.indexOf(":");
    return (at < 0 ? ["", ""] : [d.slice(0, at).trim().toLowerCase(), d.slice(at + 1).trim()]) as [string, string];
  }).filter(([p, v]) => p !== "" && v !== "");
}
const DANGER_WORDS = "expression|javascript|vbscript|behavior|binding";
const escapeRe = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
// B5.3c2 (SECURITY do Codex na B5.3c: image-set("data:...") e -webkit-image-set("https://...") passavam): o valor de
// CSS, no style="" e no <style>, só tem caracteres simples, texto entre aspas SEM ":" (nada de esquema: https:, data:,
// javascript:...) e funções de uma lista fechada, só de cor; nenhuma função de imagem (image-set, cross-fade, element,
// paint, gradientes) nem url(), fora a url() do bucket em background e background-image. A 1ª rodada do spike deixou
// passar expression(): as palavras perigosas continuam barradas em qualquer lugar do valor
const CSS_FUNCTIONS = ["rgb", "rgba", "hsl", "hsla"];
const CSS_STRING = `"[^"<>\\\\:]*"|'[^'<>\\\\:]*'`;
const CSS_FUNCTION = `(?<![\\w-])(?:${CSS_FUNCTIONS.join("|")})\\([#\\w\\s.,%\\/+-]*\\)`;
const BUCKET_PROPS = new Set(["background", "background-image"]);

// url() de imagem do bucket, com ou sem aspas
function bucketUrl(assetBase: string): string {
  const path = `${escapeRe(assetBase)}[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.(?:png|jpg|gif)`;
  return `url\\(\\s*(?:'${path}'|"${path}"|${path})\\s*\\)`;
}

// valor aceito; url é a url() do bucket, só para BUCKET_PROPS
function cssValue(url: string | null): RegExp {
  return new RegExp(
    `^(?!.*(${DANGER_WORDS}))(?:[#\\w\\s.,%!\\/+-]|${CSS_STRING}|${CSS_FUNCTION}${url ? `|${url}` : ""})*$`,
    "i",
  );
}

// B5.3e2 (revisão do bd3bd7d): o prelúdio do @media passa pela mesma regra de CSS; só os nós de media query legítima
// (as que o MJML gera, max-width, min-width, prefers-color-scheme, orientation, resolution, ratio e faixa como
// 400px <= width). Function, Url, String ou Raw (ex.: @media url(...), (x:image-set(...))) tiram o @media inteiro
const MEDIA_NODES = new Set([
  "AtrulePrelude", "MediaQueryList", "MediaQuery", "Condition", "Feature", "FeatureRange", "Identifier", "Number",
  "Dimension", "Ratio",
]);

function mediaPreludeOk(prelude: CssNode | undefined): boolean {
  if (!prelude) return true;
  let ok = true;
  csstree.walk(prelude, {
    enter(node) {
      if (!MEDIA_NODES.has(node.type)) ok = false;
    },
  });
  return ok;
}

// B5.3e3: cada erro de parse custa ~0,3 ms no css-tree (um SyntaxError com stack por erro, mesmo com onParseError):
// 1 MiB de <style><</style> levava 20,6 s e um único <style> de 1 MiB de "a{<}", 98 s. O orçamento conta os erros de
// todos os <style> do documento e aborta o parse no erro seguinte ao teto (CssErrorsError, 422); a stack fica desligada
// só durante a chamada ao css-tree (síncrona, não vaza para outra requisição). Modelos legítimos medidos: 0 erros
export const MAX_CSS_ERRORS = 100;
export class CssErrorsError extends Error {}

// B5.3e4 (Codex do 031bc59, terceira rodada com um caminho lento novo): orçamento de tempo global. Quem chama marca o
// início (o build da Edge, antes do MJML) e o saneador confere o tempo gasto nos pontos que rodam ao longo de todo o
// trabalho: preparo das marcas, ganchos onOpenTag e onCloseTag do sanitize-html, entre as chamadas ao css-tree e nos
// laços do restoreMarks. Passou de WORK_BUDGET_MS, BudgetError (422). O relógio é injetável (o teste prova o aborto
// com um relógio falso); o orçamento também leva a conta de erros de CSS do documento
export const WORK_BUDGET_MS = 1_500;
export class BudgetError extends Error {}
export type Budget = { now: () => number; deadline: number; cssErrors: number };

export function workBudget(now: () => number = () => performance.now(), ms = WORK_BUDGET_MS): Budget {
  return { now, deadline: now() + ms, cssErrors: 0 };
}

// B5.3e5: exportada para o build conferir também nas etapas fora do saneador (variáveis, parte texto)
export function spend(budget: Budget): void {
  if (budget.now() > budget.deadline) throw new BudgetError("orçamento de tempo esgotado");
}

// B5.3e4 (Codex do 031bc59, BUG): o css-tree é recursivo no parse, no walk e no generate; 2.000 "@media (width:1px){"
// ou 2.000 "rgb(" davam RangeError e 500. Antes de qualquer chamada, a profundidade de { ( [ do texto cru (sem ler
// strings nem comentários: erra para o lado de recusar); acima de MAX_CSS_DEPTH, CssDepthError (422). O CSS do MJML e
// da newsletter fica em 3
export const MAX_CSS_DEPTH = 64;
export class CssDepthError extends Error {}

// B5.3e5 (Codex do d12e2b5, BUG): a contagem crua contava delimitadores dentro de comentário, string e escape; um "}"
// num comentário baixava a profundidade (2.000 "@media (width:1px){/*}*/" voltavam a dar RangeError e 500) e 65 "["
// num comentário recusavam um modelo sem aninhamento. Agora com estados léxicos: comentário /* */ (sem fim, vai até o
// fim), string com aspas simples ou duplas (acaba na aspa ou na quebra de linha, como a bad-string do CSS) e escape com
// barra invertida (pula o caractere seguinte); fora deles, { ( [ empilham o fechamento esperado e o fechamento só
// desempilha o par certo (fechamento sem par não muda nada, como no CSS)
function cssDepthOk(css: string): boolean {
  const closers: number[] = [];
  let i = 0;
  while (i < css.length) {
    const c = css.charCodeAt(i);
    if (c === 0x5c) {
      i += 2;
    } else if (c === 0x2f && css.charCodeAt(i + 1) === 0x2a) {
      const end = css.indexOf("*/", i + 2);
      if (end === -1) return true;
      i = end + 2;
    } else if (c === 0x22 || c === 0x27) {
      for (i++; i < css.length; i++) {
        const d = css.charCodeAt(i);
        if (d === 0x5c) i++;
        else if (d === c) {
          i++;
          break;
        } else if (d === 0x0a || d === 0x0c || d === 0x0d) break;
      }
    } else {
      // { ( [ abrem com o seu fechamento; } ) ] fecham só o par certo
      if (c === 0x7b || c === 0x28 || c === 0x5b) {
        closers.push(c === 0x7b ? 0x7d : c === 0x28 ? 0x29 : 0x5d);
        if (closers.length > MAX_CSS_DEPTH) return false;
      } else if (closers.length > 0 && closers[closers.length - 1] === c) closers.pop();
      i++;
    }
  }
  return true;
}

// B5.3e5: além da contagem, qualquer RangeError (pilha estourada) do css-tree vira CssDepthError (422), nunca 500;
// outros erros inesperados seguem, porque seriam defeito de verdade. O postcss do style="" roda dentro de um try do
// próprio sanitize-html (sanitize-html 2.18.0 index.js:562-588), que tira o atributo em qualquer erro
function sanitizeCss(css: string, values: { plain: RegExp; bucket: RegExp }, budget: Budget, report: Report): string | null {
  if (!cssDepthOk(css)) throw new CssDepthError("CSS aninhado acima do teto");
  const stackLimit = Error.stackTraceLimit;
  Error.stackTraceLimit = 0;
  try {
    return sanitizeCssTree(css, values, budget, report);
  } catch (err) {
    if (err instanceof RangeError) throw new CssDepthError("pilha estourada no css-tree");
    throw err;
  } finally {
    Error.stackTraceLimit = stackLimit;
  }
}

function sanitizeCssTree(
  css: string,
  values: { plain: RegExp; bucket: RegExp },
  budget: Budget,
  report: Report,
): string | null {
  let ast;
  spend(budget);
  try {
    ast = csstree.parse(css, {
      parseValue: true,
      onParseError: () => {
        if (++budget.cssErrors > MAX_CSS_ERRORS) throw new CssErrorsError("erros de CSS acima do teto");
      },
    });
  } catch (err) {
    if (err instanceof CssErrorsError || err instanceof RangeError) throw err;
    report("bloco <style>", REMOVED.styleBlock);
    return null;
  }
  spend(budget);
  csstree.walk(ast, {
    enter(node, item, list) {
      if (!list) return;
      if (node.type === "Atrule" && (node.name !== "media" || !mediaPreludeOk(node.prelude))) {
        const name = String(node.name).toLowerCase();
        report(`CSS @${name}`, name === "font-face" || name === "import" ? REMOVED.font : REMOVED.atrule);
        list.remove(item);
      } else if (node.type === "Declaration") {
        spend(budget);
        const prop = String(node.property).toLowerCase();
        const value = csstree.generate(node.value);
        const rule = BUCKET_PROPS.has(prop) ? values.bucket : values.plain;
        if (!allowedProp(prop) || !rule.test(value)) {
          report(`estilo ${prop}`, allowedProp(prop) ? REMOVED.styleValue : REMOVED.styleProp);
          list.remove(item);
        }
      } else if (node.type === "Raw" || (node.type === "Rule" && node.prelude?.type === "Raw")) {
        // B5.3e (dompurify-084): regra com seletor que não lê sai inteira, com o miolo
        report("regra de CSS", REMOVED.rule);
        list.remove(item);
      }
    },
  });
  spend(budget);
  const out = csstree.generate(ast);
  if (out.includes("<")) {
    report("bloco <style>", REMOVED.styleBlock);
    return null;
  }
  return out;
}

// B5.3e (corpus da DOMPurify e do BLNS): o sanitize-html só tira U+0000 a U+0020 antes de ler o esquema, e
// "&#xA0;javascript:" (ou U+1680, U+180E, U+2000 a U+200A, U+2028, U+2029, U+202F, U+205F, U+3000, U+FEFF) passava como
// URL relativa. Aqui o esquema é lido sem nenhum espaço, controle ou caractere invisível; esquema fora da lista, "//",
// e "\" no começo tiram o atributo
function badUrl(value: string, schemes: string[]): boolean {
  // deno-lint-ignore no-control-regex
  const url = value.replace(/[\s\p{Cf}\u180E\u0000-\u0020]/gu, "");
  if (/^[\\/]{2}|^\\/.test(url)) return true;
  const scheme = /^([a-z][a-z0-9+.-]*):/i.exec(url)?.[1].toLowerCase();
  return scheme !== undefined && !schemes.includes(scheme);
}

// B5.3e (dompurify-060, -061, -076): meta só com utf-8 e http-equiv só content-type ou x-ua-compatible (o refresh sai)
function badMeta(a: Record<string, string>): boolean {
  const equiv = (a["http-equiv"] ?? "").trim().toLowerCase();
  const charset = a.charset?.trim().toLowerCase();
  const inContent = /charset\s*=\s*([^;\s]+)/i.exec(a.content ?? "")?.[1].toLowerCase();
  return (equiv !== "" && equiv !== "content-type" && equiv !== "x-ua-compatible") ||
    (charset !== undefined && charset !== "utf-8") || (inContent !== undefined && inContent !== "utf-8");
}

// B5.3e (email-033, email-044): a marca volta só em texto (token dentro de tag some) e só com o seu par; abertura sem
// fechamento esconderia o resto do e-mail, fechamento sem abertura fica solto. Bloco escondido dentro de bloco
// escondido não abre (o comentário de fora acaba no primeiro "-->"). B5.3e4 (Codex do 031bc59, SECURITY): o
// stack.some() a cada abertura escondida ficava quadrático com aberturas reveladas seguidas de blocos escondidos
// (1.048.555 B, ~4,9 s); agora um contador de blocos escondidos abertos na pilha, atualizado no push e no pop
function restoreMarks(s: string, token: RegExp, marks: string[], budget: Budget): string {
  // atributo que ficou vazio sai já (a 2ª passada do sanitize-html tiraria, e a saída não seria estável)
  const out = s.replace(/<[^>]*>/g, (tag) => {
    spend(budget);
    const clean = tag.replace(token, "");
    return clean === tag ? tag : clean.replace(/\s[\w:-]+=""/g, "");
  });
  const found = [...out.matchAll(token)].map((m) => marks[Number(m[1])]);
  const keep = new Set<number>();
  const stack: { at: number; close: string }[] = [];
  let hiddenOpen = 0;
  found.forEach((mark, at) => {
    spend(budget);
    if (mark.startsWith("<!--[if")) {
      const revealed = mark.endsWith("<!-->");
      if (revealed || hiddenOpen === 0) {
        stack.push({ at, close: revealed ? "<!--<![endif]-->" : "<![endif]-->" });
        if (!revealed) hiddenOpen++;
      }
    } else if (stack.length > 0 && stack[stack.length - 1].close === mark) {
      if (stack[stack.length - 1].close === "<![endif]-->") hiddenOpen--;
      keep.add(stack.pop()!.at);
      keep.add(at);
    }
  });
  let at = 0;
  return out.replace(token, (_, i) => {
    spend(budget);
    return keep.has(at++) ? marks[Number(i)] : "";
  });
}

// Bloco escondido fora do Outlook (<!--[if c]>...<![endif]-->), em tempo linear. B5.3e2: a regex preguiçosa varria
// até o fim a cada abertura sem fechamento (1 MiB de aberturas = tempo quadrático); aqui cada abertura procura o seu
// fechamento uma vez com indexOf, e sem fechamento nenhuma abertura seguinte fecha, então a varredura acaba. A saída é
// a mesma da regex: condição da lista vira token + miolo + token; fora da lista, o bloco inteiro sai
function hiddenBlocks(s: string, token: (mark: string) => string, budget: Budget, report: Report): string {
  const open = /<!--\[if ([^\]]{1,40})\]>/g;
  const close = "<![endif]-->";
  let out = "";
  let from = 0;
  for (let m = open.exec(s); m !== null; m = open.exec(s)) {
    spend(budget);
    const end = s.indexOf(close, open.lastIndex);
    if (end === -1) break;
    const inner = s.slice(open.lastIndex, end);
    if (!CC_COND.test(m[1])) report("bloco condicional", REMOVED.cond);
    out += s.slice(from, m.index) + (CC_COND.test(m[1]) ? token(`<!--[if ${m[1]}]>`) + inner + token(close) : "");
    from = open.lastIndex = end + close.length;
  }
  return out + s.slice(from);
}

// B5.3e3 (revisão substituta do 399374a, SECURITY): a profundidade é contada pelos eventos do PRÓPRIO parser do
// sanitize-html 2.18.0 (onOpenTag e onCloseTag, que disparam também para tag descartada e para fechamento implícito),
// e a passada é interrompida acima de MAX_NESTING com NestingError (o handler devolve 422). A contagem própria da
// B5.3e2 tratava </div> dentro de <style> como fechamento, mas o parser lê o miolo de style, script, textarea, title e
// comentários como texto cru: 1.048.554 B de "<div><style></div></style>" davam profundidade 2 e 16.800 ms no saneador.
// Os void do HTML não contam. Toda chamada ao sanitize-html passa por sanitizeGuarded; o miolo das marcas do Outlook vai
// na mesma passada, entre os tokens
export const MAX_NESTING = 2_000;
const VOID_TAGS = new Set([
  "area", "base", "br", "col", "embed", "hr", "img", "input", "keygen", "link", "meta", "param", "source", "track", "wbr",
]);

export class NestingError extends Error {}

// B5.3e3: teto de <style> pelo mesmo gancho (cada um vai ao css-tree); o maior modelo legítimo medido tem 7 (raw.mjml),
// teto = o maior entre 50 e 5 × 7. B5.3e4: 50 recusava um modelo modular legítimo de 51 blocos; sobe para 1.000 (1.000
// blocos simples válidos em 22 ms; 1.000 blocos de ~1 KiB válidos em 142 ms; com erro, o MAX_CSS_ERRORS corta em até
// 36 ms; medido em 14/10), com o orçamento de tempo por cima
export const MAX_STYLES = 1_000;
export class StylesError extends Error {}

// B5.3e3: o style="" não passa pelo css-tree, o sanitize-html o lê com postcss, e cada um com erro custa ~35 µs
// (1 MiB de <b style="<">x</b> levava ~2 s). Teto de atributos style por documento, em qualquer tag, inclusive as
// descartadas; o maior modelo legítimo medido tem 6.060 (a newsletter de ~1 MB, perto do teto de 1 MiB do source).
// Reconferir com os HTML do Marka (B5.3e-marka)
export const MAX_STYLE_ATTRS = 10_000;
export class StyleAttrsError extends Error {}

function sanitizeGuarded(
  html: string,
  options: Record<string, unknown>,
  budget: Budget,
  inspect: (name: string, attribs: Record<string, string>) => void = () => {},
): string {
  let depth = 0;
  let styles = 0;
  let styleAttrs = 0;
  return sanitizeHtml(html, {
    ...options,
    onOpenTag: (name: string, attribs: Record<string, string>) => {
      spend(budget);
      if (name === "style" && ++styles > MAX_STYLES) throw new StylesError("blocos de estilo acima do teto");
      if ("style" in attribs && ++styleAttrs > MAX_STYLE_ATTRS) throw new StyleAttrsError("atributos style acima do teto");
      if (!VOID_TAGS.has(name) && ++depth > MAX_NESTING) throw new NestingError("aninhamento acima do teto");
      inspect(name, attribs);
    },
    onCloseTag: (name: string) => {
      spend(budget);
      if (!VOID_TAGS.has(name)) depth--;
    },
  });
}

// assetBase: URL pública do bucket com a barra final (https://<projeto>.supabase.co/storage/v1/object/public/mw-email-assets/)
// budget: o orçamento de tempo de quem chama (o build marca o início); sem ele, conta desta chamada
const ALLOWED_TAGS = new Set([
  "html", "head", "body", "meta", "title", "style", "noscript", "table", "thead", "tbody", "tfoot", "tr", "td", "th",
  "img", "a", "p", "span", "div", "font", "center", "br", "hr", "h1", "h2", "h3", "h4", "h5", "h6", "strong", "em",
  "b", "i", "u", "s", "small", "sup", "sub", "ul", "ol", "li", "blockquote", "pre", "code",
  "xml", "o:officedocumentsettings", "o:allowpng", "o:pixelsperinch", "v:roundrect", "v:rect", "v:fill",
  "v:stroke", "v:textbox", "w:anchorlock",
  // B15: blocos de HTML pronto (exportado de editor) que antes saíam e levavam o estilo deles; sem risco (só contêm)
  "section", "header", "footer", "article", "main", "nav", "aside", "figure", "figcaption",
]);
const ALLOWED_ATTRIBUTES: Record<string, string[]> = {
  "*": ["style", "class", "id", "align", "valign", "width", "height", "bgcolor", "border", "dir", "lang", "title",
    "role", "cellpadding", "cellspacing", "colspan", "rowspan", "aria-label", "aria-roledescription", "aria-hidden"],
  html: ["xmlns", "xmlns:v", "xmlns:o", "lang"],
  style: ["type", "media"],
  meta: ["charset", "name", "content", "http-equiv"],
  a: ["href", "target", "rel", "name"],
  img: ["src", "alt", "width", "height", "border"],
  font: ["color", "face", "size"],
  // fundo de seção do MJML no Outlook (background-url): https, como o src da imagem
  table: ["background"],
  td: ["background"],
  "v:roundrect": ["xmlns:v", "xmlns:w", "href", "style", "arcsize", "strokecolor", "strokeweight", "fillcolor",
    "fill", "stroke"],
  "v:rect": ["xmlns:v", "style", "fill", "stroke", "fillcolor"],
  "v:fill": ["type", "color", "src", "origin", "position", "size", "aspect"],
  "v:textbox": ["inset", "style"],
};

// report (B15): recebe cada retirada (o que saiu e por quê); padrão, ninguém
export function sanitizeEmail(
  html: string,
  assetBase: string,
  budget: Budget = workBudget(),
  report: Report = () => {},
): string {
  // background e background-image: também a url() do bucket; o resto, só o valor simples
  const values = { plain: cssValue(null), bucket: cssValue(bucketUrl(assetBase)) };
  const styles = Object.fromEntries([...STYLE_PROPS].map((p) => [p, [BUCKET_PROPS.has(p) ? values.bucket : values.plain]]));
  const nonce = crypto.randomUUID().replaceAll("-", "");
  const marks: string[] = [];
  const token = (mark: string) => `mwcc${nonce}x${marks.push(mark) - 1}x`;
  let s = html
    // conteúdo visível fora do Outlook: só as marcas viram token
    .replace(/<!--\[if ([^\]]{1,40})\]><!-->/g, (_, c) => {
      spend(budget);
      if (!CC_COND.test(c)) report("bloco condicional", REMOVED.cond);
      return CC_COND.test(c) ? token(`<!--[if ${c}]><!-->`) : "";
    })
    .replace(/<!--<!\[endif\]-->/g, () => {
      spend(budget);
      return token("<!--<![endif]-->");
    });
  s = hiddenBlocks(s, token, budget, report);
  // B15: o aviso de cada tag, atributo e estilo que sai (a decisão continua com o sanitize-html, pelas mesmas listas)
  const inspect = (name: string, attribs: Record<string, string>) => {
    if (!ALLOWED_TAGS.has(name)) {
      report(`<${name}>`, name === "link" ? REMOVED.link : REMOVED.tag);
      return;
    }
    const allowed = new Set([...ALLOWED_ATTRIBUTES["*"], ...(ALLOWED_ATTRIBUTES[name] ?? [])]);
    for (const attr of Object.keys(attribs)) {
      if (/^on/i.test(attr)) report(`atributo ${attr.toLowerCase()}`, REMOVED.event);
      else if (!allowed.has(attr)) report(`atributo ${attr.toLowerCase()}`, REMOVED.attr);
    }
    if (typeof attribs.style === "string") {
      for (const [prop, value] of styleDecls(attribs.style)) {
        const rule = BUCKET_PROPS.has(prop) ? values.bucket : values.plain;
        if (!allowedProp(prop)) report(`estilo ${prop}`, REMOVED.styleProp);
        else if (!rule.test(value)) report(`estilo ${prop}`, REMOVED.styleValue);
      }
    }
  };
  s = sanitizeGuarded(s, {
    allowedTags: [...ALLOWED_TAGS],
    allowVulnerableTags: true,
    allowedAttributes: ALLOWED_ATTRIBUTES,
    allowedSchemes: ["https", "mailto"],
    allowedSchemesByTag: { img: ["https"], "v:fill": ["https"], table: ["https"], td: ["https"] },
    allowedSchemesAppliedToAttributes: ["href", "src", "cite", "background"],
    allowProtocolRelative: false,
    allowedStyles: { "*": styles },
    transformTags: {
      "*": (tagName: string, attribs: Record<string, string>) => {
        for (const name of ["href", "src", "background"]) {
          if (name in attribs && badUrl(attribs[name], name === "href" ? ["https", "mailto"] : ["https"])) {
            if (ALLOWED_TAGS.has(tagName)) {
              const data = /^\s*data:/i.test(attribs[name]);
              const scheme = /^\s*([a-z][a-z0-9+.-]*):/i.exec(attribs[name])?.[1].toLowerCase();
              report(data ? "imagem embutida (data:)" : `endereço ${scheme ? `${scheme}:` : "fora do padrão"}`,
                data ? REMOVED.dataImage : REMOVED.url);
            }
            delete attribs[name];
          }
        }
        return { tagName, attribs };
      },
    },
    exclusiveFilter: (f: Frame) => {
      const bad = f.tag === "meta" && badMeta(f.attribs);
      if (bad) report("<meta>", REMOVED.meta);
      return bad;
    },
  }, budget, inspect);
  // <style> já fechado pelo parser: o miolo de cada um passa pelo css-tree; com "<" depois de gerar, sai inteiro
  s = s.replace(/<style([^>]*)>([\s\S]*?)<\/style>/g, (_, attrs, css) => {
    const clean = sanitizeCss(css, values, budget, report);
    return clean === null ? "" : `<style${attrs}>${clean}</style>`;
  });
  // B5.3e (dompurify-193, -195, -198): <title> só com texto; com tags dentro, a 2ª passada mudava a saída (mXSS)
  s = s.replace(/<title([^>]*)>([\s\S]*?)<\/title>/g, (_, attrs, inner) => `<title${attrs}>${inner.replace(/<[^>]*>/g, "")}</title>`);
  return restoreMarks(s, new RegExp(`mwcc${nonce}x(\\d+)x`, "g"), marks, budget);
}

// <img src>, <v:fill src> e background de table e td https fora do bucket (aviso image_external), na ordem, sem repetir
export function externalImages(html: string, assetBase: string): string[] {
  const found = new Set<string>();
  for (const m of html.matchAll(/<(?:img|v:fill)\b[^>]*?\ssrc="([^"]*)"|<(?:table|td)\b[^>]*?\sbackground="([^"]*)"/gi)) {
    const src = (m[1] ?? m[2]).replaceAll("&amp;", "&");
    if (!src.startsWith(assetBase)) found.add(src);
  }
  return [...found];
}

// parte texto do HTML saneado, sem imagem; sem quebra de linha e títulos sem caixa alta, que estragariam as variáveis
export function toPlainText(html: string): string {
  const heading = (selector: string) => ({ selector, options: { uppercase: false } });
  return convert(html, {
    wordwrap: false,
    selectors: [
      { selector: "img", format: "skip" },
      { selector: "a", options: { hideLinkHrefIfSameAsText: true } },
      ...["h1", "h2", "h3", "h4", "h5", "h6"].map(heading),
    ],
  });
}
