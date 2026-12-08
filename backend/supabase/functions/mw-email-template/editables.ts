// B26a: o que a dona edita sem mexer em código (pura, sem rede). Os itens editáveis de um modelo saem do source pela
// ordem em que aparecem, com ids por tipo: t<n> (texto), b<n> (botão ou link com texto) e i<n> (imagem). Os ids valem
// para a revisão lida (trocar o modelo muda a revisão: quem edita com a revisão velha recebe o 409 de sempre).
// - blocks (MJML): mj-text vira texto; mj-button vira botão (rótulo e href); mj-image vira imagem (href opcional).
// - html (HTML pronto): <a href> vira botão (texto, se só tiver texto dentro, e link); <img> vira imagem (o link é o do
//   <a> em volta, ou um <a> novo em volta dela); um elemento com texto direto (fora de <a>) vira texto.
// As trocas são feitas pelas posições no source (o resto fica igual, byte a byte), de trás para frente; texto entra
// escapado (quebra de linha vira <br />); link só https, até 2.048, sem espaço, aspas nem < >. O resultado passa depois
// pelo MESMO caminho do salvar (build.ts: MJML, saneador, variáveis), quem chama faz isso.
// Avisos: link ou imagem com "..." (endereço cortado, não responde), imagem fora do workspace e botão sem link.
// Prévia: markSource põe a classe mw-e-<id> em cada editável (só na prévia; nunca é gravada).
// Auditoria de 15/11: texto só é o elemento com conteúdo todo inline (senão, só o 1º nó de texto direto); atributos
// pelas posições do parser (sem aspas, aspas simples, href="..." dentro de outro atributo); o MJML lido por indexOf (o
// <mj-text/> autofechado fica de fora) e o HTML num laço com o teto de aninhamento do saneador (NestingError, que a
// Edge devolve como 422); link e src só saem para o front quando passam no LINK_RE.
import { parseDocument } from "npm:htmlparser2@8.0.2";
import { MAX_NESTING, NestingError } from "./sanitize.ts";

export type Kind = "blocks" | "html";
export type ItemType = "texto" | "botao" | "imagem";
export type Item = { id: string; tipo: ItemType; texto?: string; link?: string | null; src?: string };
export type EditWarning =
  | { type: "link_truncated"; id: string; link: string }
  | { type: "image_truncated"; id: string; src: string }
  | { type: "image_not_ours"; id: string; src: string }
  | { type: "button_no_link"; id: string; rotulo: string };
export type Edit = { id: string; texto?: string; link?: string };
export type EditError =
  | "not_found" | "no_text" | "no_link" | "text_invalid" | "text_long" | "link_invalid" | "overlap" | "empty" | "too_many";

export const EDIT_MSG: Record<EditError, string> = {
  not_found: "Item não encontrado no modelo. Recarregue e tente de novo.",
  no_text: "Este item não tem texto para editar.",
  no_link: "Este item não tem link.",
  text_invalid: "Texto inválido.",
  text_long: "O texto pode ter até 5.000 caracteres.",
  link_invalid: "O link precisa começar com https:// e ter até 2.048 caracteres.",
  overlap: "Duas trocas no mesmo trecho do modelo.",
  empty: "Nenhuma troca para salvar.",
  too_many: "Até 200 trocas por vez.",
};
export const MAX_TEXT = 5_000;
export const MAX_EDITS = 200;
// sem espaço, aspas, < >, barra invertida, caractere de controle nem de formatação (zero-width, direção do texto)
// deno-lint-ignore no-control-regex
const LINK_RE = /^https:\/\/[^\s"'<>\\\u0000-\u001f\u007f\p{Cf}]{1,2040}$/u;
const TRUNCATED_RE = /\.\.\.|…/;

// um item com as posições no source
type Located = Item & {
  // o trecho do rótulo ou do texto (o que a troca de texto substitui); ausente quando não há texto editável
  inner?: [number, number];
  // a tag de abertura onde mora o href (ou onde ele entra)
  tag?: [number, number];
  // imagem do HTML sem <a> em volta: o elemento inteiro (a troca de link embrulha num <a>)
  whole?: [number, number];
  // HTML: a tag de abertura do elemento (para a classe da prévia); MJML: a mesma tag
  mark?: [number, number];
  markAttr?: "class" | "css-class";
  // B26f: texto com link: a tag de abertura do <a class="mw-link"> e o trecho dentro dele; a cor e o sublinhado do
  // bloco (o estilo do <a> novo)
  linkTag?: [number, number];
  linkInner?: [number, number];
  color?: string | null;
  deco?: string | null;
};
// B26f: o <a> que o "Editar sem código" põe em volta do texto (a marca separa do <a> do próprio HTML, que é botão)
const LINK_CLASS = "mw-link";
const hasLinkClass = (cls: string | null | undefined) => (cls ?? "").split(/\s+/).includes(LINK_CLASS);
const styleProp = (style: string | null | undefined, prop: string) =>
  new RegExp(`(?:^|;)\\s*${prop}\\s*:\\s*([^;]+)`, "i").exec(style ?? "")?.[1].trim() ?? null;

const ESC: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
export const escapeHtml = (s: string) => s.replace(/[&<>"']/g, (c) => ESC[c]);
const decode = (s: string) =>
  s.replace(/<br\s*\/?>/gi, "\n").replace(/<[^>]*>/g, "").replace(/&nbsp;/g, " ").replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&amp;/g, "&");

// os atributos de uma tag de abertura, pelas posições, como o parser lê: valor com aspas duplas, simples ou sem aspas;
// from inclui o espaço antes do nome; value null = atributo sem valor
type Attr = { name: string; value: string | null; from: number; to: number };
const isWs = (c: string | undefined) => c === " " || c === "\t" || c === "\n" || c === "\r" || c === "\f";
export function attrsOf(tag: string): Attr[] {
  const out: Attr[] = [];
  let k = 1;
  while (k < tag.length && !isWs(tag[k]) && tag[k] !== "/" && tag[k] !== ">") k++;
  while (k < tag.length) {
    const from = k;
    while (k < tag.length && isWs(tag[k])) k++;
    if (k >= tag.length || tag[k] === ">") break;
    if (tag[k] === "/") {
      k++;
      continue;
    }
    const ns = k;
    while (k < tag.length && !isWs(tag[k]) && tag[k] !== "=" && tag[k] !== ">" && !(tag[k] === "/" && tag[k + 1] === ">")) {
      k++;
    }
    if (k === ns) k++;
    const name = tag.slice(ns, k).toLowerCase();
    let j = k;
    while (j < tag.length && isWs(tag[j])) j++;
    let value: string | null = null;
    if (tag[j] === "=") {
      j++;
      while (j < tag.length && isWs(tag[j])) j++;
      const q = tag[j];
      if (q === '"' || q === "'") {
        const e = tag.indexOf(q, j + 1);
        value = tag.slice(j + 1, e < 0 ? tag.length : e);
        k = e < 0 ? tag.length : e + 1;
      } else {
        const vs = j;
        while (j < tag.length && !isWs(tag[j]) && tag[j] !== ">") j++;
        value = tag.slice(vs, j);
        k = j;
      }
    }
    out.push({ name, value, from, to: k });
  }
  return out;
}

// o valor do 1º atributo com o nome (o que o navegador lê); sem o atributo, null
function attr(tag: string, name: string): string | null {
  const a = attrsOf(tag).find((x) => x.name === name.toLowerCase());
  return a ? a.value ?? "" : null;
}

// a tag com o atributo trocado (ou acrescentado; value null tira); toda ocorrência do nome sai
export function setAttr(tag: string, name: string, value: string | null): string {
  let without = tag;
  for (const a of attrsOf(tag).filter((x) => x.name === name.toLowerCase()).reverse()) {
    without = without.slice(0, a.from) + without.slice(a.to);
  }
  if (value === null) return without;
  const end = without.endsWith("/>") ? without.length - 2 : without.length - 1;
  const head = without.slice(0, end);
  const ws = head.match(/\s*$/)![0];
  return `${head.slice(0, head.length - ws.length)} ${name}="${escapeHtml(value)}"${ws}${without.slice(end)}`;
}

// ---------- MJML ----------
// o 1º fechamento </name> (só espaço até o >) depois de from: [início, fim]; null sem fechamento
function closeOf(lower: string, name: string, from: number): [number, number] | null {
  for (let k = lower.indexOf(`</${name}`, from); k >= 0; k = lower.indexOf(`</${name}`, k + 1)) {
    let e = k + name.length + 2;
    while (e < lower.length && isWs(lower[e])) e++;
    if (lower[e] === ">") return [k, e + 1];
  }
  return null;
}

// auditoria de 15/11: por indexOf, sem regex (linear no tamanho); <mj-text/> e <mj-button/> sem conteúdo ficam de fora
function locateMjml(source: string): Located[] {
  const out: Located[] = [];
  const count = { t: 0, b: 0, i: 0 };
  const lower = source.toLowerCase();
  let start = lower.indexOf("<mj-");
  while (start >= 0) {
    let e = start + 1;
    while (e < lower.length && /[a-z0-9-]/.test(lower[e])) e++;
    const name = lower.slice(start + 1, e);
    if (name !== "mj-text" && name !== "mj-button" && name !== "mj-image") {
      start = lower.indexOf("<mj-", start + 1);
      continue;
    }
    const open = openEnd(source, start);
    const tag = source.slice(start, open);
    const close = name === "mj-image" || /\/\s*>$/.test(tag) ? null : closeOf(lower, name, open);
    if (name !== "mj-image" && !close) {
      start = lower.indexOf("<mj-", start + 1);
      continue;
    }
    const innerEnd = close ? close[0] : open;
    if (name === "mj-text") {
      // B26f: o conteúdo inteiro dentro de um <a class="mw-link"> (um só) é o link do texto
      const inner = source.slice(open, innerEnd);
      const a = /^<a\b[^>]*>/i.exec(inner);
      const wrapped = a !== null && hasLinkClass(attr(a[0], "class")) && attr(a[0], "href") !== null &&
        /<\/a>$/i.test(inner) && !/<a\b|<\/a>/i.test(inner.slice(a[0].length, -4));
      out.push({ id: `t${++count.t}`, tipo: "texto", texto: decode(inner).trim(),
        inner: [open, innerEnd], mark: [start, open], markAttr: "css-class",
        link: wrapped ? attr(a![0], "href") : null,
        linkTag: wrapped ? [open, open + a![0].length] : undefined,
        linkInner: wrapped ? [open + a![0].length, innerEnd - 4] : undefined,
        color: attr(tag, "color"), deco: attr(tag, "text-decoration") });
    } else if (name === "mj-button") {
      out.push({ id: `b${++count.b}`, tipo: "botao", texto: decode(source.slice(open, innerEnd)).trim(),
        link: attr(tag, "href"), inner: [open, innerEnd], tag: [start, open], mark: [start, open], markAttr: "css-class" });
    } else {
      out.push({ id: `i${++count.i}`, tipo: "imagem", src: attr(tag, "src") ?? "", link: attr(tag, "href"),
        tag: [start, open], mark: [start, open], markAttr: "css-class" });
    }
    // o próximo bloco depois do fechamento deste (o de dentro de um mj-text não é outro bloco)
    start = lower.indexOf("<mj-", close ? close[1] : open);
  }
  return out;
}

// ---------- HTML ----------
type Node = {
  type: string;
  name?: string;
  data?: string;
  attribs?: Record<string, string>;
  children?: Node[];
  parent?: Node | null;
  startIndex: number | null;
  endIndex: number | null;
};
const SKIP = new Set(["script", "style", "head", "title", "template", "noscript", "svg"]);
const VOID = new Set(["img", "br", "hr", "meta", "link", "input", "col", "area", "base", "wbr", "source"]);

// fim da tag de abertura (o > fora de aspas)
function openEnd(source: string, start: number): number {
  let q: string | null = null;
  for (let k = start; k < source.length; k++) {
    const c = source[k];
    if (q) {
      if (c === q) q = null;
    } else if (c === '"' || c === "'") q = c;
    else if (c === ">") return k + 1;
  }
  return source.length;
}

// o texto do elemento, num laço (sem recursão)
function textOf(n: Node): string {
  let out = "";
  const stack: Node[] = [n];
  while (stack.length) {
    const c = stack.pop()!;
    if (c.type === "text") out += c.data ?? "";
    else if (c.name === "br") out += "\n";
    else for (let k = (c.children ?? []).length - 1; k >= 0; k--) stack.push(c.children![k]);
  }
  return out;
}
const INLINE = new Set(["b", "strong", "i", "em", "u", "span", "br", "small", "sup", "sub", "font"]);
// todo o conteúdo é texto e formatação, num laço (sem recursão)
function onlyInline(n: Node): boolean {
  const stack: Node[] = [...(n.children ?? [])];
  while (stack.length) {
    const c = stack.pop()!;
    if (c.type === "text") continue;
    if (c.type !== "tag" || !INLINE.has(c.name ?? "")) return false;
    stack.push(...(c.children ?? []));
  }
  return true;
}

// B37 (reconferência da [C], 16/11): antes do parser, uma varredura linear conta a profundidade das tags com uma pilha
// (abre empilha; fecha desempilha até a mesma; p, li, td, th, tr, option, dt e dd fecham a irmã aberta; void e "/>" não
// contam; comentário e o miolo de script, style, textarea e title são pulados). Acima do teto do saneador, NestingError
// sem chamar o parser: o parseDocument com 253 KB de "<a href=x>y" levava ~2,5 s até o NestingError do laço abaixo
const RAW = new Set(["script", "style", "textarea", "title"]);
const SIBLING = new Set(["p", "li", "td", "th", "tr", "option", "dt", "dd"]);
// sticky: só na posição do "<" (sem varrer adiante a cada "<" solto)
const TAG_RE = /<(\/?)([a-zA-Z][a-zA-Z0-9:-]*)/y;
export function nestingTooDeep(source: string): boolean {
  const stack: string[] = [];
  const open = new Map<string, number>();
  const pop = () => {
    const n = stack.pop()!;
    open.set(n, open.get(n)! - 1);
  };
  let at = 0;
  while (at < source.length) {
    const lt = source.indexOf("<", at);
    if (lt < 0) break;
    if (source.startsWith("<!--", lt)) {
      const end = source.indexOf("-->", lt + 4);
      if (end < 0) break;
      at = end + 3;
      continue;
    }
    TAG_RE.lastIndex = lt;
    const m = TAG_RE.exec(source);
    if (!m) {
      at = lt + 1;
      continue;
    }
    const name = m[2].toLowerCase();
    const end = openEnd(source, lt);
    if (m[1] === "/") {
      if ((open.get(name) ?? 0) > 0) while (stack.length && stack[stack.length - 1] !== name) pop();
      if (stack.length && stack[stack.length - 1] === name) pop();
    } else if (!VOID_HTML.has(name) && source[end - 2] !== "/") {
      if (SIBLING.has(name) && stack[stack.length - 1] === name) pop();
      stack.push(name);
      open.set(name, (open.get(name) ?? 0) + 1);
      if (stack.length > MAX_NESTING) return true;
      if (RAW.has(name)) {
        // o fecho do miolo cru, procurado a partir daqui (sem copiar o source inteiro)
        const close = new RegExp(`</${name}`, "gi");
        close.lastIndex = end;
        if (!close.exec(source)) break;
        at = close.lastIndex - name.length - 2;
        continue;
      }
    }
    at = end;
  }
  return false;
}
const VOID_HTML = new Set(["area", "base", "br", "col", "embed", "hr", "img", "input", "keygen", "link", "meta", "param",
  "source", "track", "wbr"]);

function locateHtml(source: string): Located[] {
  if (nestingTooDeep(source)) throw new NestingError("aninhamento acima do teto");
  const doc = parseDocument(source, { withStartIndices: true, withEndIndices: true }) as unknown as Node;
  const out: Located[] = [];
  const count = { t: 0, b: 0, i: 0 };
  // o texto já é o elemento de fora (o <b> dentro do <p> faz parte do texto do <p>, não é outro item)
  const texts = new Set<Node>();
  // B26f: o <a class="mw-link"> que é o único conteúdo de um texto (só texto e formatação dentro): o link do texto
  const wrappers = new Set<Node>();
  const wrapperOf = (n: Node): Node | null => {
    const sig = (n.children ?? []).filter((c) => !(c.type === "text" && (c.data ?? "").trim() === ""));
    const a = sig.length === 1 ? sig[0] : null;
    return a && a.type === "tag" && a.name === "a" && a.attribs?.href !== undefined && hasLinkClass(a.attribs?.class) &&
        onlyInline(a) && !(a.children ?? []).some((c) => c.name === "img")
      ? a
      : null;
  };
  // auditoria de 15/11: em laço, na mesma ordem (o pai antes dos filhos), com o <a> mais perto, se está dentro de um
  // texto e a profundidade; acima do teto do saneador, NestingError
  type Frame = { n: Node; depth: number; anchor: Node | null; inText: boolean };
  const stack: Frame[] = [{ n: doc, depth: 0, anchor: null, inText: false }];
  while (stack.length) {
    const { n, depth, anchor, inText } = stack.pop()!;
    if (depth > MAX_NESTING) throw new NestingError("aninhamento acima do teto");
    let childInText = inText;
    if (n.type === "tag" || n.type === "script" || n.type === "style") {
      const name = (n.name ?? "").toLowerCase();
      if (SKIP.has(name)) continue;
      const start = n.startIndex ?? 0;
      const open = openEnd(source, start);
      const end = (n.endIndex ?? source.length - 1) + 1;
      const innerEnd = VOID.has(name) ? open : source.lastIndexOf("</", end - 1);
      if (name === "a" && wrappers.has(n)) {
        // B26f: o link de um texto, já no item do texto
      } else if (name === "a" && n.attribs?.href !== undefined) {
        const simple = onlyInline(n) && !(n.children ?? []).some((c) => c.name === "img");
        const texto = textOf(n).trim();
        out.push({ id: `b${++count.b}`, tipo: "botao", texto: simple ? texto : undefined, link: n.attribs.href,
          inner: simple && innerEnd > open ? [open, innerEnd] : undefined, tag: [start, open], mark: [start, open],
          markAttr: "class" });
      } else if (name === "img") {
        const a = anchor;
        const aStart = a?.startIndex ?? null;
        out.push({ id: `i${++count.i}`, tipo: "imagem", src: n.attribs?.src ?? "", link: a ? a.attribs?.href ?? null : null,
          tag: aStart !== null ? [aStart, openEnd(source, aStart)] : undefined,
          whole: aStart === null ? [start, end] : undefined, mark: [start, open], markAttr: "class" });
      } else if (anchor === null && !inText && name !== "a" && name !== "html" && name !== "body" && name !== "table" &&
        name !== "tbody" && name !== "tr" &&
        ((n.children ?? []).some((c) => c.type === "text" && (c.data ?? "").trim() !== "") || wrapperOf(n) !== null) &&
        innerEnd > open && !onlyInline(n) && wrapperOf(n) === null) {
        // auditoria de 15/11: com tabela, parágrafo, link ou outro bloco dentro, o item é só o 1º nó de texto direto
        // (trocar o texto não apaga o resto); os de dentro continuam itens
        const t = (n.children ?? []).find((c) => c.type === "text" && (c.data ?? "").trim() !== "")!;
        const raw = source.slice(t.startIndex ?? 0, (t.endIndex ?? 0) + 1);
        const from = (t.startIndex ?? 0) + raw.length - raw.trimStart().length;
        const to = (t.endIndex ?? 0) + 1 - (raw.length - raw.trimEnd().length);
        out.push({ id: `t${++count.t}`, tipo: "texto", texto: (t.data ?? "").trim(), inner: [from, to],
          mark: [start, open], markAttr: "class", link: null, color: styleProp(n.attribs?.style, "color"),
          deco: styleProp(n.attribs?.style, "text-decoration") });
      } else if (anchor === null && !inText && name !== "a" && name !== "html" && name !== "body" && name !== "table" &&
        name !== "tbody" && name !== "tr" &&
        ((n.children ?? []).some((c) => c.type === "text" && (c.data ?? "").trim() !== "") || wrapperOf(n) !== null) &&
        innerEnd > open) {
        texts.add(n);
        childInText = true;
        const a = wrapperOf(n);
        if (a) wrappers.add(a);
        const aStart = a?.startIndex ?? null;
        const aOpen = aStart !== null ? openEnd(source, aStart) : null;
        const aEnd = a ? (a.endIndex ?? source.length - 1) + 1 : null;
        out.push({ id: `t${++count.t}`, tipo: "texto", texto: textOf(n).replace(/\s+\n/g, "\n").trim(),
          inner: [open, innerEnd], mark: [start, open], markAttr: "class",
          link: a ? a.attribs?.href ?? null : null,
          linkTag: aStart !== null && aOpen !== null ? [aStart, aOpen] : undefined,
          linkInner: aOpen !== null && aEnd !== null ? [aOpen, source.lastIndexOf("</", aEnd - 1)] : undefined,
          color: styleProp(n.attribs?.style, "color"), deco: styleProp(n.attribs?.style, "text-decoration") });
      }
    }
    const nextAnchor = n.type === "tag" && (n.name ?? "").toLowerCase() === "a" ? n : anchor;
    const kids = n.children ?? [];
    for (let k = kids.length - 1; k >= 0; k--) {
      stack.push({ n: kids[k], depth: depth + 1, anchor: nextAnchor, inText: childInText });
    }
  }
  return out;
}

function locate(kind: Kind, source: string): Located[] {
  return kind === "blocks" ? locateMjml(source) : locateHtml(source);
}

// auditoria de 15/11: link e src só saem para o front quando passam no LINK_RE (o resto: link null, src vazio)
const shown = (v: string | null | undefined): string | null => v && LINK_RE.test(v) ? v : null;
const publicItem = (l: Located): Item => {
  const it: Item = { id: l.id, tipo: l.tipo };
  if (l.texto !== undefined) it.texto = l.texto;
  // B26f: o texto mostra o link quando tem
  const link = shown(l.link);
  if (l.tipo !== "texto") it.link = link;
  else if (link) it.link = link;
  if (l.src !== undefined) it.src = shown(l.src) ?? "";
  return it;
};

export function listEditables(kind: Kind, source: string, assetBase: string): { items: Item[]; warnings: EditWarning[] } {
  const located = locate(kind, source);
  const warnings: EditWarning[] = [];
  for (const l of located) {
    if (l.link && TRUNCATED_RE.test(l.link)) warnings.push({ type: "link_truncated", id: l.id, link: shown(l.link) ?? "" });
    if (l.tipo === "imagem" && l.src !== undefined) {
      if (TRUNCATED_RE.test(l.src)) warnings.push({ type: "image_truncated", id: l.id, src: shown(l.src) ?? "" });
      else if (!l.src.startsWith(assetBase)) warnings.push({ type: "image_not_ours", id: l.id, src: shown(l.src) ?? "" });
    }
    if (l.tipo === "botao" && (!l.link || !/^https?:\/\//i.test(l.link) || l.link.trim() === "#")) {
      warnings.push({ type: "button_no_link", id: l.id, rotulo: l.texto ?? "" });
    }
  }
  return { items: located.map(publicItem), warnings };
}

// o texto da troca: escapado, quebra de linha vira <br />; ou o erro
function textHtml(texto: unknown): string | { error: EditError } {
  if (typeof texto !== "string") return { error: "text_invalid" };
  if ([...texto].length > MAX_TEXT) return { error: "text_long" };
  // deno-lint-ignore no-control-regex
  if (/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(texto)) return { error: "text_invalid" };
  return escapeHtml(texto.replace(/\r\n?/g, "\n").trim()).replace(/\n/g, "<br />");
}

// B26f: a troca de um texto, com o link no mesmo item (uma troca só, no conteúdo do bloco): texto e link mudam juntos ou
// um de cada vez; link https põe (ou troca) o <a class="mw-link"> em volta do conteúdo, com a cor do bloco e sem
// sublinhado; link null tira o <a> (o conteúdo volta como estava dentro dele)
const CSS_COLOR = /^(#[0-9a-f]{3,8}|[a-z]{3,20}|rgba?\([0-9., %]{5,40}\))$/i;
const CSS_DECO = /^[a-z -]{1,40}$/i;
function textEdit(source: string, l: Located, e: Record<string, unknown>): { from: number; to: number; text: string } | {
  error: EditError;
} {
  if (e.texto === undefined && e.link === undefined) return { error: "empty" };
  if (!l.inner) return { error: "no_text" };
  if (e.link !== undefined && e.link !== null && (typeof e.link !== "string" || !LINK_RE.test(e.link))) {
    return { error: "link_invalid" };
  }
  if (e.link === null && !l.linkTag) return { error: "no_link" };
  let text = source.slice(...(l.linkInner ?? l.inner));
  if (e.texto !== undefined) {
    const t = textHtml(e.texto);
    if (typeof t !== "string") return t;
    text = t;
  }
  const link = e.link === undefined ? l.link ?? null : e.link as string | null;
  let open = "";
  if (link !== null && l.linkTag) {
    // o <a> que já existe: só o href muda, e só quando o link vem na troca
    open = source.slice(...l.linkTag);
    if (typeof e.link === "string") {
      // auditoria de 15/11: o href pelas posições (sem aspas, aspas simples ou dentro de outro atributo)
      const h = attrsOf(open).find((x) => x.name === "href");
      if (h) open = `${open.slice(0, h.from)} href="${escapeHtml(link)}"${open.slice(h.to)}`;
    }
  } else if (link !== null) {
    const color = l.color && CSS_COLOR.test(l.color.trim()) ? l.color.trim() : "inherit";
    const deco = l.deco && CSS_DECO.test(l.deco.trim()) ? l.deco.trim() : "none";
    open = `<a href="${escapeHtml(link)}" class="${LINK_CLASS}" style="${escapeHtml(`color:${color};text-decoration:${deco}`)}">`;
  }
  return { from: l.inner[0], to: l.inner[1], text: open ? `${open}${text}</a>` : text };
}

// confere as trocas e devolve o source novo, ou o erro (lista fechada)
export function applyEdits(kind: Kind, source: string, edits: unknown): { source: string } | { error: EditError } {
  if (!Array.isArray(edits) || edits.length === 0) return { error: "empty" };
  if (edits.length > MAX_EDITS) return { error: "too_many" };
  const located = new Map(locate(kind, source).map((l) => [l.id, l]));
  const changes: { from: number; to: number; text: string }[] = [];
  for (const raw of edits) {
    if (typeof raw !== "object" || raw === null) return { error: "not_found" };
    const e = raw as Record<string, unknown>;
    const l = typeof e.id === "string" ? located.get(e.id) : undefined;
    if (!l) return { error: "not_found" };
    if (l.tipo === "texto") {
      const r = textEdit(source, l, e);
      if ("error" in r) return r;
      changes.push(r);
      continue;
    }
    if (e.texto !== undefined) {
      const html = textHtml(e.texto);
      if (typeof html !== "string") return html;
      if (!l.inner) return { error: "no_text" };
      changes.push({ from: l.inner[0], to: l.inner[1], text: html });
    }
    if (e.link !== undefined) {
      if (typeof e.link !== "string" || !LINK_RE.test(e.link)) return { error: "link_invalid" };
      // texto não tem tag de link nem elemento para embrulhar: cai no no_link abaixo
      if (l.tag) {
        changes.push({ from: l.tag[0], to: l.tag[1], text: setAttr(source.slice(l.tag[0], l.tag[1]), "href", e.link) });
      } else if (l.whole) {
        changes.push({ from: l.whole[0], to: l.whole[1],
          text: `<a href="${escapeHtml(e.link)}">${source.slice(l.whole[0], l.whole[1])}</a>` });
      } else return { error: "no_link" };
    }
    if (e.texto === undefined && e.link === undefined) return { error: "empty" };
  }
  changes.sort((a, b) => b.from - a.from);
  for (let k = 1; k < changes.length; k++) {
    if (changes[k].to > changes[k - 1].from) return { error: "overlap" };
  }
  let out = source;
  for (const c of changes) out = out.slice(0, c.from) + c.text + out.slice(c.to);
  return { source: out };
}

// a prévia clicável: a classe mw-e-<id> na tag de cada editável (o source salvo não muda)
export function markSource(kind: Kind, source: string): string {
  const located = locate(kind, source).filter((l) => l.mark).sort((a, b) => b.mark![0] - a.mark![0]);
  let out = source;
  for (const l of located) {
    const [from, to] = l.mark!;
    const tag = out.slice(from, to);
    const name = l.markAttr!;
    const cur = attr(tag, name);
    out = out.slice(0, from) + setAttr(tag, name, `${cur ? `${cur} ` : ""}mw-e-${l.id}`) + out.slice(to);
  }
  return out;
}
