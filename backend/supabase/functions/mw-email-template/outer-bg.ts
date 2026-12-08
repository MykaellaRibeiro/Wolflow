// B35 (16/11): fundo de fora transparente no HTML pronto. Exportado do Marka, o HTML pinta de cinza o <body>, o <div>
// que envolve tudo e o <v:background> do Outlook; no Gmail os lados da peça (600 px) ficam cinza. No save do modelo
// "html", sai a cor de fundo só da parte de FORA da peça: background, background-color e bgcolor (e o atributo
// background) do <body> e dos wrappers de largura total (div, table, tbody, thead, tr, td, th ou center com width 100% ou
// sem width) que envolvem a peça, e o bloco <v:background> (VML). A peça é o 1º div, table, td ou th, na ordem do
// documento, com largura fixa entre 320 e 1000 px (atributo width ou width/max-width em px no style) e fundo próprio;
// nada dentro dela muda. Sem <body>, sem peça, peça sem fundo próprio (a cor de fora aparece nela) ou um wrapper fora
// da regra: não mexe (null). Pura, sem rede; o saneador roda depois, no build.
import { parseDocument } from "npm:htmlparser2@8.0.2";
import { MAX_NESTING } from "./sanitize.ts";

type Node = {
  type: string;
  name?: string;
  attribs?: Record<string, string>;
  children?: Node[];
  parent?: Node | null;
  startIndex?: number | null;
};

const PIECE = new Set(["div", "table", "td", "th"]);
const WRAPPER = new Set(["div", "table", "tbody", "thead", "tr", "td", "th", "center"]);
const SKIP = new Set(["head", "style", "script", "title"]);
const BG_ATTRS = new Set(["bgcolor", "background"]);
const BG_STYLES = new Set(["background", "background-color"]);
const VML_BG = /<v:background\b[^>]*?(?:\/>|>[\s\S]*?<\/v:background\s*>)/gi;

// o source com o fundo de fora tirado; null quando não muda nada
export function clearOuterBackground(source: string): string | null {
  const doc = parseDocument(source, { withStartIndices: true, withEndIndices: true }) as unknown as Node;
  const body = firstBody(doc);
  if (!body) return null;
  const piece = findPiece(body);
  if (!piece || !hasOwnBackground(piece)) return null;
  const chain: Node[] = [];
  for (let n = piece.parent ?? null; n && n !== body; n = n.parent ?? null) {
    if (!WRAPPER.has(n.name ?? "") || !fullWidth(n)) return null;
    chain.push(n);
  }
  // de trás para frente: as posições de antes continuam valendo
  const edits = [body, ...chain]
    .map((n) => ({ n, tag: openTag(source, n) }))
    .filter((e) => e.tag !== null)
    .sort((a, b) => b.tag!.start - a.tag!.start);
  let out = source;
  for (const { tag } of edits) out = out.slice(0, tag!.start) + tag!.text + out.slice(tag!.end);
  out = out.replace(VML_BG, "");
  return out === source ? null : out;
}

function firstBody(doc: Node): Node | null {
  const stack: Node[] = [doc];
  while (stack.length) {
    const n = stack.pop()!;
    if (n.type === "tag" && n.name === "body") return n;
    for (let k = (n.children ?? []).length - 1; k >= 0; k--) stack.push(n.children![k]);
  }
  return null;
}

// o 1º candidato na ordem do documento, num laço; acima do teto de aninhamento do saneador, nenhum (o build recusa depois)
function findPiece(body: Node): Node | null {
  const stack: { n: Node; depth: number }[] = (body.children ?? []).map((n) => ({ n, depth: 1 })).reverse();
  while (stack.length) {
    const { n, depth } = stack.pop()!;
    if (depth > MAX_NESTING) return null;
    if (n.type !== "tag" || SKIP.has(n.name ?? "")) continue;
    if (PIECE.has(n.name ?? "") && fixedWidth(n)) return n;
    for (let k = (n.children ?? []).length - 1; k >= 0; k--) stack.push({ n: n.children![k], depth: depth + 1 });
  }
  return null;
}

function fixedWidth(n: Node): boolean {
  const attr = /^\s*(\d{3,4})(?:px)?\s*$/i.exec(n.attribs?.width ?? "");
  const css = declarations(n.attribs?.style ?? "").filter(([p]) => p === "width" || p === "max-width")
    .map(([, v]) => /^(\d{3,4})px$/i.exec(v)).find((m) => m !== null);
  const px = Number((attr ?? css)?.[1] ?? NaN);
  return px >= 320 && px <= 1000;
}

function fullWidth(n: Node): boolean {
  const attr = (n.attribs?.width ?? "").trim();
  const css = declarations(n.attribs?.style ?? "").filter(([p]) => p === "width").map(([, v]) => v);
  return (attr === "" || attr === "100%") && css.every((v) => v === "100%");
}

function hasOwnBackground(n: Node): boolean {
  if ((n.attribs?.bgcolor ?? "").trim() !== "") return true;
  return declarations(n.attribs?.style ?? "").some(([p, v]) => BG_STYLES.has(p) && !/^(transparent|none|initial|inherit)$/i.test(v));
}

function declarations(style: string): [string, string][] {
  return style.split(";").map((d) => {
    const at = d.indexOf(":");
    return (at < 0 ? ["", ""] : [d.slice(0, at).trim().toLowerCase(), d.slice(at + 1).trim()]) as [string, string];
  }).filter(([p, v]) => p !== "" && v !== "");
}

// a tag de abertura refeita sem o fundo; null quando ela não tem fundo
function openTag(source: string, n: Node): { start: number; end: number; text: string } | null {
  const attribs = n.attribs ?? {};
  const style = declarations(attribs.style ?? "");
  const keptStyle = style.filter(([p]) => !BG_STYLES.has(p));
  if (!Object.keys(attribs).some((k) => BG_ATTRS.has(k)) && keptStyle.length === style.length) return null;
  const start = n.startIndex ?? 0;
  const end = openEnd(source, start);
  const parts: string[] = [];
  for (const [k, v] of Object.entries(attribs)) {
    if (BG_ATTRS.has(k)) continue;
    if (k === "style") {
      if (keptStyle.length) parts.push(`style="${escapeAttr(keptStyle.map(([p, val]) => `${p}:${val}`).join(";"))}"`);
      continue;
    }
    parts.push(`${k}="${escapeAttr(v)}"`);
  }
  const selfClosing = source.slice(start, end).endsWith("/>");
  return { start, end, text: `<${n.name}${parts.map((p) => ` ${p}`).join("")}${selfClosing ? " />" : ">"}` };
}

// fim da tag de abertura (o mesmo laço do editables.ts: ">" fora de aspas)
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

function escapeAttr(v: string): string {
  return v.replaceAll("&", "&amp;").replaceAll('"', "&quot;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");
}
