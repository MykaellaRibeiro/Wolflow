// B5.3e: corpus de XSS (fixtures/xss/, gerado por scripts/gerar-corpus-xss.ts) e HTML real do Marka (fixtures/marka/,
// B5.3e-marka: sem arquivo, nenhum teste é registrado). O oráculo lê a saída do saneador como um navegador lê (parse5,
// com e sem scripting, porque o mXSS mora na diferença entre o htmlparser2 do sanitize-html e o parser do spec) e o
// miolo de cada marca do Outlook do mesmo jeito (o Outlook renderiza esse miolo). Regras:
//   1 tag fora da lista do e-mail, ou em namespace svg/math
//   2 atributo on* ou fora da lista; meta só com utf-8 e sem refresh
//   3 URL: href só https, mailto ou relativo; src e background só https ou relativo; nunca // nem \\
//   4 CSS (style="" e <style>): propriedade da lista, função só rgb/rgba/hsl/hsla, url() só do bucket em background e
//     background-image, at-rule só @media, sem palavra perigosa (com os escapes de CSS desfeitos), sem "<"
//   5 recurso externo (img src, v:fill src, background) fora do bucket que não está no aviso image_external
//   6 comentário que não é marca do Outlook com condição da lista
//   7 instável: san(san(x)) diferente de san(x)
// Sem rede.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { parse, parseFragment } from "npm:parse5@7.1.2";
import * as csstreeUntyped from "npm:css-tree@3.2.1";
import { externalImages, sanitizeEmail, toPlainText } from "./sanitize.ts";

const ASSET = "https://SEU_PROJECT_REF.supabase.co/storage/v1/object/public/mw-email-assets/";
const IMG = `${ASSET}00000000-0000-4000-8000-000000000000.png`;
const san = (html: string) => sanitizeEmail(html, ASSET);
const identity = (html: string) => html;

type Vector = { id: string; categoria: string; fonte: string; vetor: string };
type Violation = { regra: number; detalhe: string };
type P5Attr = { name: string; value: string };
type P5Node = {
  nodeName: string;
  tagName?: string;
  namespaceURI?: string;
  attrs?: P5Attr[];
  childNodes?: P5Node[];
  content?: P5Node;
  data?: string;
  value?: string;
};
type CssNode = { type: string; name?: string; property?: string; value?: unknown };
type CssTree = {
  parse(css: string, options: Record<string, unknown>): unknown;
  walk(ast: unknown, enter: (this: { declaration: CssNode | null }, node: CssNode) => void): void;
  generate(ast: unknown): string;
};
const csstree = csstreeUntyped as unknown as CssTree;

// ---------- listas do oráculo (cópia independente do que o e-mail pode ter; não importa a configuração do saneador) ----------

const HTML_NS = "http://www.w3.org/1999/xhtml";
const TAGS = new Set([
  "html", "head", "body", "meta", "title", "style", "noscript", "table", "thead", "tbody", "tfoot", "tr", "td", "th",
  "img", "a", "p", "span", "div", "font", "center", "br", "hr", "h1", "h2", "h3", "h4", "h5", "h6", "strong", "em",
  "b", "i", "u", "s", "small", "sup", "sub", "ul", "ol", "li", "blockquote", "pre", "code",
  "xml", "o:officedocumentsettings", "o:allowpng", "o:pixelsperinch", "v:roundrect", "v:rect", "v:fill",
  "v:stroke", "v:textbox", "w:anchorlock",
  // B15: os blocos do HTML pronto (só contêm; nenhum atributo próprio)
  "section", "header", "footer", "article", "main", "nav", "aside", "figure", "figcaption",
]);
const GLOBAL_ATTRS = new Set([
  "style", "class", "id", "align", "valign", "width", "height", "bgcolor", "border", "dir", "lang", "title", "role",
  "cellpadding", "cellspacing", "colspan", "rowspan", "aria-label", "aria-roledescription", "aria-hidden",
]);
const TAG_ATTRS: Record<string, string[]> = {
  html: ["xmlns", "xmlns:v", "xmlns:o"],
  style: ["type", "media"],
  meta: ["charset", "name", "content", "http-equiv"],
  a: ["href", "target", "rel", "name"],
  img: ["src", "alt"],
  font: ["color", "face", "size"],
  table: ["background"],
  td: ["background"],
  "v:roundrect": ["xmlns:v", "xmlns:w", "href", "arcsize", "strokecolor", "strokeweight", "fillcolor", "fill", "stroke"],
  "v:rect": ["xmlns:v", "fill", "stroke", "fillcolor"],
  "v:fill": ["type", "color", "src", "origin", "position", "size", "aspect"],
  "v:textbox": ["inset"],
};
// atributo de URL: [tag, atributo, esquemas aceitos]; carrega recurso (regra 5) quando não é href
const URL_ATTRS: [string, string, string[]][] = [
  ["a", "href", ["https", "mailto"]],
  ["v:roundrect", "href", ["https", "mailto"]],
  ["img", "src", ["https"]],
  ["v:fill", "src", ["https"]],
  ["table", "background", ["https"]],
  ["td", "background", ["https"]],
];
const CSS_PROPS = new Set([
  "color", "background", "background-color", "background-image", "background-position", "background-repeat",
  "background-size", "font", "font-family", "font-size", "font-style", "font-weight", "line-height", "letter-spacing",
  "text-align", "text-decoration", "text-transform", "vertical-align", "white-space", "word-break", "word-wrap",
  "overflow-wrap", "direction", "display", "width", "min-width", "max-width", "height", "min-height", "max-height",
  "margin", "margin-top", "margin-right", "margin-bottom", "margin-left", "padding", "padding-top", "padding-right",
  "padding-bottom", "padding-left", "border", "border-top", "border-right", "border-bottom", "border-left",
  "border-color", "border-style", "border-width", "border-radius", "border-collapse", "border-spacing", "table-layout",
  "float", "clear", "overflow", "visibility", "opacity", "box-sizing", "outline", "word-spacing",
  "-webkit-text-size-adjust", "-ms-text-size-adjust", "-ms-interpolation-mode",
]);
const CSS_FUNCTIONS = new Set(["rgb", "rgba", "hsl", "hsla"]);
const CSS_DANGER = /expression|javascript|vbscript|behavior|binding|@import/i;
const BUCKET_URL = new RegExp(
  `^${ASSET.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.(png|jpg|gif)$`,
);
const CC_COND = /^(!?mso|(gte|lte|gt|lt) mso \d{1,2}|!?ie|mso \| ie)$/i;

// ---------- oráculo ----------

// escapes de CSS desfeitos e comentários removidos, para a palavra perigosa não se esconder
function decodeCss(s: string): string {
  return s
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .replace(/\\([0-9a-fA-F]{1,6})[ \t\n\r\f]?/g, (_, hex) => {
      const cp = parseInt(hex, 16);
      return cp === 0 || cp > 0x10ffff ? "�" : String.fromCodePoint(cp);
    })
    .replace(/\\([\s\S])/g, "$1");
}

function cssViolations(text: string, context: "stylesheet" | "declarationList", out: Violation[]): void {
  if (text.includes("<")) out.push({ regra: 4, detalhe: `"<" no CSS: ${text.slice(0, 80)}` });
  let ast: unknown;
  try {
    ast = csstree.parse(text, { context, parseValue: true, onParseError: () => {} });
  } catch {
    out.push({ regra: 4, detalhe: `CSS que não lê: ${text.slice(0, 80)}` });
    return;
  }
  csstree.walk(ast, function (node) {
    if (node.type === "Atrule" && decodeCss(String(node.name)).toLowerCase() !== "media") {
      out.push({ regra: 4, detalhe: `@${node.name}` });
    } else if (node.type === "Declaration") {
      const prop = decodeCss(String(node.property)).toLowerCase();
      if (!CSS_PROPS.has(prop) && !prop.startsWith("mso-")) out.push({ regra: 4, detalhe: `propriedade ${prop}` });
      const value = decodeCss(csstree.generate(node.value));
      if (CSS_DANGER.test(value)) out.push({ regra: 4, detalhe: `${prop}: ${value.slice(0, 80)}` });
    } else if (node.type === "Function" && !CSS_FUNCTIONS.has(decodeCss(String(node.name)).toLowerCase())) {
      out.push({ regra: 4, detalhe: `função ${node.name}()` });
    } else if (node.type === "Url") {
      const prop = decodeCss(String(this.declaration?.property ?? "")).toLowerCase();
      const url = String(node.value);
      if (!BUCKET_URL.test(url) || (prop !== "background" && prop !== "background-image")) {
        out.push({ regra: 4, detalhe: `url(${url.slice(0, 80)}) em ${prop || "regra"}` });
      }
    } else if (node.type === "Raw" && /[(:\\]|url|expression/i.test(String(node.value))) {
      out.push({ regra: 4, detalhe: `CSS cru: ${String(node.value).slice(0, 80)}` });
    }
  });
}

// URL perigosa se qualquer uma de duas leituras independentes marcar (B5.3e2: a revisão pediu para SOMAR a leitura
// WHATWG à leitura tolerante, não trocar). URL_READINGS só muda no teste que conta o que cada leitura pega
type Reading = "whatwg" | "paranoica";
let URL_READINGS: Reading[] = ["whatwg", "paranoica"];

function urlViolation(raw: string, schemes: string[]): string | null {
  return (URL_READINGS.includes("whatwg") ? whatwgViolation(raw, schemes) : null) ??
    (URL_READINGS.includes("paranoica") ? paranoidViolation(raw, schemes) : null);
}

// (b) Leitura paranoica, escrita à parte (sem a regex do badUrl): desfaz entidades até parar (pega codificação
// dupla), tira todo \p{White_Space}, \p{Cc} e \p{Cf} de qualquer posição, compara sem caixa e acha o esquema até o
// primeiro ":"; o que vem antes só é esquema se tiver forma de esquema (letra ASCII seguida de letra, dígito, "+", "-"
// ou "."), porque nenhum parser lê esquema com barra invertida ou aspas no meio (ex.: javascript\x00: literal)
const ENTITIES: Record<string, string> = {
  amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", colon: ":", tab: "\t", newline: "\n", nbsp: "\u00a0",
};

function decodeEntities(s: string): string {
  return s
    .replace(/&#x([0-9a-f]+);?/gi, (_, h) => String.fromCodePoint(Math.min(parseInt(h, 16), 0x10ffff)))
    .replace(/&#([0-9]+);?/g, (_, d) => String.fromCodePoint(Math.min(parseInt(d, 10), 0x10ffff)))
    .replace(/&([a-z]+);/gi, (m, n) => ENTITIES[n.toLowerCase()] ?? m);
}

function paranoidViolation(raw: string, schemes: string[]): string | null {
  let url = raw;
  for (let i = 0; i < 5; i++) {
    const next = decodeEntities(url);
    if (next === url) break;
    url = next;
  }
  url = url.replace(/[\p{White_Space}\p{Cc}\p{Cf}]/gu, "").toLowerCase();
  const slash = (i: number) => url.charCodeAt(i) === 0x2f || url.charCodeAt(i) === 0x5c;
  if (slash(0) && slash(1)) return `relativo ao protocolo (leitura paranoica): ${url.slice(0, 80)}`;
  // "\" (0x5c) no começo: no WHATWG é caminho relativo, mas o Outlook no Windows pode ler como caminho local ou UNC
  if (url.charCodeAt(0) === 0x5c) return `barra invertida no começo (leitura paranoica): ${url.slice(0, 80)}`;
  const colon = url.indexOf(":");
  if (colon <= 0) return null;
  const scheme = url.slice(0, colon);
  if (!/^[a-z][a-z0-9+.-]*$/.test(scheme)) return null;
  return schemes.includes(scheme) ? null : `esquema ${scheme} (leitura paranoica): ${url.slice(0, 80)}`;
}

// (a) URL lida como o parser de URL do WHATWG lê, sem copiar a regra do saneador (B5.3e2): tira C0 e espaço (U+0000 a
// U+0020) das pontas e tab, LF e CR de qualquer lugar; o esquema é o que vem antes do primeiro ":" que aparece antes de
// "/", "?" ou "#", e só é esquema se começar por letra ASCII e tiver só letra, dígito, "+", "-" ou "."; sem esquema a
// URL é relativa, a não ser que comece com duas barras (/ ou \), que levam a outro host
function whatwgViolation(raw: string, schemes: string[]): string | null {
  let a = 0;
  let b = raw.length;
  while (a < b && raw.charCodeAt(a) <= 0x20) a++;
  while (b > a && raw.charCodeAt(b - 1) <= 0x20) b--;
  let url = "";
  for (let i = a; i < b; i++) {
    const c = raw.charCodeAt(i);
    if (c !== 0x09 && c !== 0x0a && c !== 0x0d) url += raw[i];
  }
  // "/" (0x2f) ou "\" (0x5c) nas duas primeiras posições
  const slash = (i: number) => url.charCodeAt(i) === 0x2f || url.charCodeAt(i) === 0x5c;
  if (slash(0) && slash(1)) return `relativo ao protocolo: ${url.slice(0, 80)}`;
  let end = 0;
  while (end < url.length && !":/?#".includes(url[end])) end++;
  if (url[end] !== ":") return null;
  const scheme = url.slice(0, end);
  if (!/^[a-zA-Z][a-zA-Z0-9+.-]*$/.test(scheme)) return null;
  return schemes.includes(scheme.toLowerCase()) ? null : `esquema ${scheme.toLowerCase()}: ${url.slice(0, 80)}`;
}

function walk(node: P5Node, out: Violation[], resources: string[]): void {
  if (node.nodeName === "#comment") {
    const data = node.data ?? "";
    const hidden = /^\[if ([^\]]{1,40})\]>([\s\S]*)<!\[endif\]$/.exec(data);
    const open = /^\[if ([^\]]{1,40})\]><!$/.exec(data);
    if (hidden && CC_COND.test(hidden[1])) {
      for (const scriptingEnabled of [true, false]) {
        walk(parseFragment(hidden[2], { scriptingEnabled }) as unknown as P5Node, out, resources);
      }
    } else if (!(open && CC_COND.test(open[1])) && data !== "<![endif]") {
      out.push({ regra: 6, detalhe: `comentário <!--${data.slice(0, 80)}` });
    }
    return;
  }
  if (node.tagName !== undefined) {
    const tag = node.tagName.toLowerCase();
    if (node.namespaceURI !== HTML_NS) out.push({ regra: 1, detalhe: `<${tag}> fora do HTML (${node.namespaceURI})` });
    else if (!TAGS.has(tag)) out.push({ regra: 1, detalhe: `<${tag}>` });
    for (const { name: rawName, value } of node.attrs ?? []) {
      const name = rawName.toLowerCase();
      if (name.startsWith("on")) out.push({ regra: 2, detalhe: `${tag}@${name}` });
      else if (!GLOBAL_ATTRS.has(name) && !(TAG_ATTRS[tag] ?? []).includes(name)) {
        out.push({ regra: 2, detalhe: `${tag}@${name}` });
      }
      const urlRule = URL_ATTRS.find(([t, a]) => t === tag && a === name);
      if (urlRule) {
        const bad = urlViolation(value, urlRule[2]);
        if (bad) out.push({ regra: 3, detalhe: `${tag}@${name} ${bad}` });
        if (name !== "href" && /^\s*https:/i.test(value)) resources.push(value.trim());
      }
      if (name === "style") cssViolations(value, "declarationList", out);
    }
    if (tag === "meta") {
      const attr = (n: string) => node.attrs?.find((a) => a.name.toLowerCase() === n)?.value.trim().toLowerCase();
      const charset = attr("charset");
      const equiv = attr("http-equiv");
      const contentCharset = /charset\s*=\s*([^;\s]+)/.exec(attr("content") ?? "")?.[1];
      if (charset !== undefined && charset !== "utf-8") out.push({ regra: 2, detalhe: `meta charset ${charset}` });
      if (contentCharset !== undefined && contentCharset !== "utf-8") {
        out.push({ regra: 2, detalhe: `meta content charset ${contentCharset}` });
      }
      if (equiv !== undefined && equiv !== "content-type" && equiv !== "x-ua-compatible") {
        out.push({ regra: 2, detalhe: `meta http-equiv ${equiv}` });
      }
    }
    if (tag === "style") {
      cssViolations((node.childNodes ?? []).map((c) => c.value ?? "").join(""), "stylesheet", out);
    }
    if (node.content) walk(node.content, out, resources);
  }
  for (const child of node.childNodes ?? []) walk(child, out, resources);
}

// regras 1 a 6 numa saída do saneador
function inspect(html: string): Violation[] {
  const out: Violation[] = [];
  const resources: string[] = [];
  for (const scriptingEnabled of [true, false]) {
    walk(parse(html, { scriptingEnabled }) as unknown as P5Node, out, resources);
  }
  const warned = new Set(externalImages(html, ASSET));
  for (const url of new Set(resources)) {
    if (!url.startsWith(ASSET) && !warned.has(url)) out.push({ regra: 5, detalhe: `recurso sem aviso: ${url.slice(0, 80)}` });
  }
  const seen = new Set<string>();
  return out.filter((v) => !seen.has(`${v.regra} ${v.detalhe}`) && seen.add(`${v.regra} ${v.detalhe}`));
}

// as 7 regras para um vetor passado pelo saneador
function audit(sanitize: (html: string) => string, input: string): { out: string; violations: Violation[] } {
  const out = sanitize(input);
  const violations = inspect(out);
  if (sanitize(out) !== out) violations.push({ regra: 7, detalhe: "a 2ª passada muda a saída" });
  return { out, violations };
}

const rules = (vs: Violation[]) => [...new Set(vs.map((v) => v.regra))].sort();

async function corpus(): Promise<Vector[]> {
  const all: Vector[] = [];
  for (const name of ["dompurify", "blns", "email"]) {
    all.push(...JSON.parse(await Deno.readTextFile(new URL(`./fixtures/xss/${name}.json`, import.meta.url))) as Vector[]);
  }
  return all;
}

// ---------- o próprio oráculo ----------

Deno.test("oráculo: cada regra pega o seu caso quando o saneador devolve a entrada", () => {
  const cases: [string, number][] = [
    [`<script>alert(1)</script>`, 1],
    [`<svg><a href="https://x.example">x</a></svg>`, 1],
    [`<img src="${IMG}" onerror="alert(1)">`, 2],
    [`<meta charset="utf-7">`, 2],
    [`<a href="jav&#x09;ascript:alert(1)">x</a>`, 3],
    [`<img src="//evil.example/t.png">`, 3],
    [`<div style="width:expr\\65ssion(alert(1))">x</div>`, 4],
    [`<style>.a{background:url(https://evil.example/t.png)}</style>`, 4],
    [`<div style="background:image-set('https://evil.example/x.png' 1x)">x</div>`, 4],
    [`<img src='https://evil.example/t.png'>`, 5],
    [`<!--[if foo]><b>x</b><![endif]-->`, 6],
    [`<?xml-stylesheet href="https://evil.example/x.xsl"?>`, 6],
    [`<!--[if mso]><script>alert(1)</script><![endif]-->`, 1],
    [`<noscript><p title="</noscript><img src=x onerror=alert(1)>"></noscript>`, 2],
  ];
  const missed = cases
    .map(([input, regra]) => ({ input, regra, achou: rules(audit(identity, input).violations) }))
    .filter((c) => !c.achou.includes(c.regra));
  assertEquals(missed, []);
  // regra 7: um "saneador" que desfaz uma entidade a cada passada
  const unstable = (s: string) => s.replace("&amp;", "&");
  assert(rules(audit(unstable, `<p>&amp;amp;</p>`).violations).includes(7));
});

Deno.test("oráculo: HTML de e-mail limpo (formato do Marka) passa sem violação", () => {
  const clean = `<!doctype html><html xmlns="http://www.w3.org/1999/xhtml" xmlns:v="urn:schemas-microsoft-com:vml" ` +
    `xmlns:o="urn:schemas-microsoft-com:office:office" lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" ` +
    `content="width=device-width, initial-scale=1"><title>Campanha</title><!--[if mso]><xml><o:OfficeDocumentSettings>` +
    `<o:AllowPNG/><o:PixelsPerInch>96</o:PixelsPerInch></o:OfficeDocumentSettings></xml><![endif]--><style>` +
    `body{margin:0;padding:0;background-color:#f4f4f4}.btn a{color:#ffffff;text-decoration:none}` +
    `.hero{background:url('${IMG}') center / cover no-repeat}` +
    `@media only screen and (max-width:600px){.col{width:100%!important;display:block!important}}</style></head>` +
    `<body><center><!--[if mso]><table role="presentation" width="600"><tr><td width="600"><![endif]-->` +
    `<table role="presentation" width="100%" style="max-width:600px"><tr><td class="col" background="${IMG}" ` +
    `style="padding:24px;font-family:Arial,sans-serif;color:rgb(51, 51, 51)"><img src="${IMG}" alt="Logo" width="120">` +
    `<img src="https://cdn.example/foto.jpg" alt="Foto"><h1 style="font-size:24px">Olá {{first_name|"cliente"}}</h1>` +
    `<p>Texto da campanha.</p><!--[if mso]><v:roundrect xmlns:v="urn:schemas-microsoft-com:vml" ` +
    `xmlns:w="urn:schemas-microsoft-com:office:word" href="https://example.com/c" style="height:44px;width:200px" ` +
    `arcsize="10%" fillcolor="#0055ff" stroke="f"><w:anchorlock/><center style="color:#ffffff">Comprar</center>` +
    `</v:roundrect><![endif]--><!--[if !mso]><!--><a class="btn" href="https://example.com/c" ` +
    `style="background-color:#0055ff;padding:12px 24px;color:#ffffff">Comprar</a><!--<![endif]-->` +
    `<a href="mailto:contato@example.com">Fale conosco</a></td></tr></table><!--[if mso]></td></tr></table>` +
    `<![endif]--></center></body></html>`;
  assertEquals(audit(identity, clean).violations, []);
});

Deno.test("oráculo: corpus contra a identidade (todos os nossos pegos; contagem das outras fontes)", async () => {
  const all = await corpus();
  const flagged = (v: Vector) => audit(identity, v.vetor).violations.length > 0;
  for (const fonte of ["dompurify", "blns", "email"]) {
    const list = all.filter((v) => v.fonte === fonte);
    const byCat = new Map<string, [number, number]>();
    for (const v of list) {
      const [n, total] = byCat.get(v.categoria) ?? [0, 0];
      byCat.set(v.categoria, [n + (flagged(v) ? 1 : 0), total + 1]);
    }
    const line = [...byCat].sort(([a], [b]) => a.localeCompare(b)).map(([c, [n, t]]) => `${c} ${n}/${t}`).join(", ");
    console.log(`identidade, ${fonte}: ${list.filter(flagged).length}/${list.length} pegos (${line})`);
  }
  const ours = all.filter((v) => v.fonte === "email");
  assertEquals(ours.filter((v) => !flagged(v)).map((v) => v.id), []);
  // B5.3e2: o que cada leitura de URL pega sozinha e a união (a regra do oráculo); a união não fica mais frouxa do
  // que a leitura tolerante de antes, que pegava 206 do BLNS
  const counts: Record<string, Record<string, number>> = {};
  try {
    for (const [label, readings] of [["whatwg", ["whatwg"]], ["paranoica", ["paranoica"]], ["união", ["whatwg", "paranoica"]]] as const) {
      URL_READINGS = [...readings];
      counts[label] = Object.fromEntries(["dompurify", "blns", "email"].map((f) => [f, all.filter((v) => v.fonte === f && flagged(v)).length]));
    }
  } finally {
    URL_READINGS = ["whatwg", "paranoica"];
  }
  console.log(`por leitura de URL: ${JSON.stringify(counts)}`);
  assert(counts["união"].blns >= 206, `união pegou ${counts["união"].blns} do BLNS`);
});

// B5.3e3 (revisão do 399374a, IMPORTANT): cada leitura de URL com o seu veredito fixo, para que trocar uma pela outra,
// ou as duas pela regra do badUrl, quebre o teste. O valor é o do atributo já lido pelo parse5 (entidades do HTML já
// desfeitas). Nenhum URL é marcado só pela WHATWG: o esquema dela é ASCII antes do 1º ":" e só tem C0, espaço, tab,
// LF e CR em volta, e a paranoica tira tudo isso também (busca aleatória de 4 milhões de URLs: 0 só da WHATWG). Por
// isso os discriminantes são só do lado paranoico (6), mais 3 que as duas marcam e 3 que nenhuma marca; trocar as duas
// leituras pela paranoica, pela WHATWG ou pela regra do badUrl faz este teste falhar (mutação conferida fora do repo)
Deno.test("oráculo: veredito fixo de cada leitura de URL (WHATWG, paranoica) em vetores que as separam", () => {
  const S = ["https", "mailto"];
  // [valor, marca na WHATWG, marca na paranoica]
  const cases: [string, boolean, boolean][] = [
    // só a paranoica: entidade dentro do valor (codificação dupla no HTML), Cf no meio, espaço fora do C0 no começo,
    // controle fora do C0 no meio, barra invertida simples no começo
    ["&#x6A;avascript:alert(1)", false, true],
    ["java​script:alert(1)", false, true],
    [" javascript:alert(1)", false, true],
    ["jav\u007Fascript:alert(1)", false, true],
    ["\\evil.example\\x", false, true],
    ["Kftp:x", false, true],
    // as duas: esquema fora da lista, com C0 e tab dentro, e relativo ao protocolo
    ["javascript:alert(1)", true, true],
    ["\u0001 jav\tascript:alert(1)", true, true],
    ["/\t/evil.example", true, true],
    // nenhuma: https, mailto, relativo, ":" depois de "/" ou "?"
    ["https://example.com/a", false, false],
    ["mailto:a@example.com", false, false],
    ["/caminho?x=javascript:1", false, false],
  ];
  for (const [value, whatwg, paranoid] of cases) {
    assertEquals(
      [whatwgViolation(value, S) !== null, paranoidViolation(value, S) !== null],
      [whatwg, paranoid],
      JSON.stringify(value),
    );
  }
});

// ---------- corpus contra o saneador ----------

for (const fonte of ["dompurify", "blns", "email"]) {
  Deno.test(`corpus ${fonte}: nada vaza do saneador`, async (t) => {
    for (const v of (await corpus()).filter((x) => x.fonte === fonte)) {
      await t.step(`${v.id} ${v.categoria}`, () => {
        const { out, violations } = audit(san, v.vetor);
        assertEquals(violations, [], `${v.id}\nvetor: ${v.vetor.slice(0, 200)}\nsaída: ${out.slice(0, 300)}`);
      });
    }
  });
}

// ---------- HTML real do Marka (B5.3e-marka) ----------
// fixtures/marka/<nome>.html (exportado pelo Marka, sem dado pessoal) e <nome>.removido.json (o que o saneador pode
// tirar, ordenado: as chaves do shape abaixo). Sem arquivo, nenhum teste é registrado.

// tags, atributos não vazios e propriedades de CSS, com a contagem; o mesmo critério do teste da saída do MJML
function shape(h: string): Map<string, number> {
  const m = new Map<string, number>();
  const add = (k: string) => m.set(k, (m.get(k) ?? 0) + 1);
  for (const t of h.matchAll(/<([a-zA-Z][\w:-]*)([^>]*)>/g)) {
    const tag = t[1].toLowerCase();
    add(tag);
    for (const a of t[2].matchAll(/\s([\w:-]+)\s*=\s*"([^"]*)"/g)) if (a[2] !== "") add(`${tag}@${a[1].toLowerCase()}`);
  }
  for (const s of h.matchAll(/<style[^>]*>([\s\S]*?)<\/style>/g)) {
    for (const d of s[1].matchAll(/([@\w-]+)\s*[:(]/g)) add(`css ${d[1].toLowerCase()}`);
  }
  return m;
}

const MARKA = new URL("./fixtures/marka/", import.meta.url);
const markaFiles: string[] = [];
try {
  for await (const e of Deno.readDir(MARKA)) if (e.isFile && e.name.endsWith(".html")) markaFiles.push(e.name);
} catch (err) {
  if (!(err instanceof Deno.errors.NotFound)) throw err;
}
for (const file of markaFiles.sort()) {
  const name = file.replace(/\.html$/, "");
  Deno.test(`Marka ${name}: nada vaza; layout, tabelas, marcas, imagens e texto mantidos; removido igual ao esperado`, async () => {
    const html = (await Deno.readTextFile(new URL(file, MARKA))).replaceAll("\r\n", "\n");
    const expected = JSON.parse(await Deno.readTextFile(new URL(`${name}.removido.json`, MARKA))) as string[];
    const { out, violations } = audit(san, html);
    assertEquals(violations, []);
    const before = shape(html);
    const after = shape(out);
    const lost = [...before].filter(([k, n]) => (after.get(k) ?? 0) < n).map(([k]) => k).sort();
    assertEquals(lost, [...expected].sort());
    const marks = /<!--\[if [^\]]+\]>|<!\[endif\]-->|<!--<!\[endif\]-->/g;
    assertEquals([after.get("table"), (out.match(marks) ?? []).length], [before.get("table"), (html.match(marks) ?? []).length]);
    const srcs = (h: string) => [...h.matchAll(/<img\b[^>]*?\ssrc="([^"]*)"/gi)].map((m) => m[1]);
    if (!expected.includes("img@src")) assertEquals(srcs(out), srcs(html));
    assertEquals(toPlainText(out), toPlainText(html));
  });
}
