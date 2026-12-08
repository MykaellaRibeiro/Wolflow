// Frame do Figma → MJML (B4; convenção do 02-TRD, só o corte nº 4 do 06-PLANO: texto, imagem, botão e o resto em
// imagem). Pura e sem rede:
// - raiz: FRAME, COMPONENT ou INSTANCE (senão "frame_type"), de 480 a 800 px de largura arredondada (senão "width"); o
//   mj-body usa essa largura. Nome do modelo = nome do frame como está, quebras de linha viram espaço, aparado, até 120
//   caracteres; vazio vira "Sem nome" (decisão da dona de 23/10: o nome do frame não muda no Figma);
// - filho direto com auto layout vertical vira mj-section com uma coluna; horizontal vira mj-section com até 3
//   mj-column (o resto vira imagem, "coluna além da 3ª"); qualquer outro filho, uma seção com ele;
// - texto vira mj-text (escapado; fonte, tamanho, peso, estilo, alinhamento, altura da linha e cor quando existem);
//   camada com preenchimento de imagem vira mj-image; camada com nome "botao | https://..." vira mj-button (rótulo do
//   1º texto dentro, cor do preenchimento sólido); botão sem link https literal (variável, http, vazio) vira imagem;
//   frame vertical dentro de uma coluna é achatado; qualquer outra camada vira imagem ("camada fora da convenção");
// - camada invisível sai; cada imagem é um marcador __MWIMG_<n>__ trocado depois pela URL do bucket (withImages); mais
//   de 40 imagens: "too_many_images" (auditoria 15/11: a conversão para na 41ª, sem ir até o fim). O nome da camada vai
//   para o aviso (fallback) e, sem chaves, para o alt;
// - auditoria 15/11: mais de MAX_NODES camadas no frame (todas, visíveis ou não, contadas antes de converter, sem
//   recursão): "too_many_nodes".
// B4f (opção (c3) do diagnóstico de 29/10, decisões do tech lead): (1) a cor sólida do frame raiz vai para o mj-body e
// a dos frames de seção e de coluna para cada mj-section e mj-column; (2) padding e itemSpacing do auto layout viram
// padding das seções e dos itens, no lugar do padrão do MJML; no raiz sem auto layout, o espaço sai da posição de cada
// filho; (3) font-family com a reserva Arial, Helvetica, sans-serif, e o estilo misto do mesmo texto
// (characterStyleOverrides) em span, menos quando cortaria uma variável; (4) mj-image com a largura do Figma; (5) raiz
// sem auto layout: filhos de cima para baixo e da esquerda para a direita; (6) retângulo de cor sólida vira mj-spacer, e
// frame ou grupo sem auto layout só com textos (e no máximo um retângulo de fundo que os cobre) vira os textos, com o
// fundo e o espaço pela posição.
// B4f2 (Codex na B4f, decisões do tech lead): (6) só vale para o nó visualmente simples (simple); o resto continua
// imagem, como antes da B4f; o padding sai na forma curta ("0", ou 1, 2 ou 4 valores).
// B26b (decisões da dona e do tech lead, 12/11; frames reais em C:/mw-previa/b26): (1) frame HORIZONTAL com textos
// (com ou sem vetor e linha) vira colunas de texto; o vetor (ícone) vira imagem pequena na coluna do texto seguinte;
// (2) LINE horizontal vira mj-divider com a cor e a espessura da linha; a vertical, entre colunas, sai; (3) frame
// HORIZONTAL com frames dentro vira colunas, cada uma convertida (até 3; além, imagem com o motivo); a linha
// horizontal com texto que está dentro de pilhas verticais sobe para uma seção própria, para virar colunas; dentro de
// uma coluna (sem como fazer colunas), os filhos ficam empilhados; (4) grupo só de vetores e retângulos continua imagem
// (logo, ícone). Mais: botão pelo nome "botao" ou "button" (link opcional depois do |; sem link, "#", e a B26a
// avisa "Botão sem link"); imagem com link pelo nome "imagem | https://..."; cartão de texto pode ter ícone (vetor) e
// fundo em degradê (a 1ª cor). Os ids da edição (B26a) saem do MJML pela ordem.
export type Color = { r: number; g: number; b: number; a?: number };
export type Paint = {
  type: string;
  visible?: boolean;
  opacity?: number;
  color?: Color;
  // B26b: a 1ª cor do degradê vira a cor da linha ou do fundo
  gradientStops?: { color?: Color }[];
};
export type TextStyle = {
  fontFamily?: string;
  fontSize?: number;
  fontWeight?: number;
  italic?: boolean;
  textDecoration?: string;
  textAlignHorizontal?: string;
  lineHeightPx?: number;
  fills?: Paint[];
};
export type Box = { x: number; y: number; width: number; height: number };
export type FigmaNode = {
  id: string;
  name: string;
  type: string;
  visible?: boolean;
  layoutMode?: string;
  paddingTop?: number;
  paddingRight?: number;
  paddingBottom?: number;
  paddingLeft?: number;
  itemSpacing?: number;
  absoluteBoundingBox?: Box;
  characters?: string;
  style?: TextStyle;
  characterStyleOverrides?: number[];
  styleOverrideTable?: Record<string, TextStyle>;
  fills?: Paint[];
  children?: FigmaNode[];
  // B4f2: o que tira o nó do caminho simples
  rotation?: number;
  relativeTransform?: number[][];
  opacity?: number;
  isMask?: boolean;
  effects?: { type: string; visible?: boolean }[];
  strokes?: Paint[];
  strokeWeight?: number;
  individualStrokeWeights?: Record<string, number>;
  cornerRadius?: number;
  rectangleCornerRadii?: number[];
  // B26d: o que decide JPG ou PNG na exportação (export-plan.ts)
  strokeAlign?: string;
  clipsContent?: boolean;
};
export type Fallback = { id: string; nome: string; motivo: string };
export type Converted =
  | { ok: true; name: string; mjml: string; images: string[]; fallback: Fallback[] }
  | { ok: false; reason: "frame_type" | "width" | "too_many_images" | "too_many_nodes" };

export const MAX_IMAGES = 40;
// auditoria 15/11: teto de camadas do frame, contado antes de converter
export const MAX_NODES = 5000;
export const MIN_WIDTH = 480;
export const MAX_WIDTH = 800;
const ROOT_TYPES = ["FRAME", "COMPONENT", "INSTANCE"];
const MAX_NAME = 120;
const MAX_COLUMNS = 3;
// B26b (a), decisão de 12/11: a linha só de textos aceita até 4 colunas (com frames, continua 3)
const MAX_TEXT_COLUMNS = 4;
const MOTIVO = {
  layer: "camada fora da convenção",
  button: "botão sem link https",
  column: "coluna além da 3ª",
  textColumn: "coluna além da 4ª",
};
const ALIGN: Record<string, string> = { LEFT: "left", CENTER: "center", RIGHT: "right", JUSTIFIED: "justify" };
const DECORATION: Record<string, string> = { UNDERLINE: "underline", STRIKETHROUGH: "line-through" };
// B4f: reserva segura para e-mail depois da fonte do Figma
const SAFE_FONTS = "Arial, Helvetica, sans-serif";
// B4f: teto de cada medida de espaço (px), contra valor absurdo no JSON
const MAX_PX = 2000;

const esc = (s: string) => s.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;");
const visible = (n: FigmaNode) => n.visible !== false;
const kids = (n: FigmaNode) => (n.children ?? []).filter(visible);
// B26b: "botao" ou "button" no começo do nome
const isButton = (n: FigmaNode) => /^(botao|button)\b/i.test(n.name);
const num = (v: unknown) => typeof v === "number" && Number.isFinite(v);
const px = (v: unknown) => (num(v) ? Math.min(MAX_PX, Math.max(0, v as number)) : 0);

const part = (v: number) => Math.round(Math.min(1, Math.max(0, num(v) ? v : 0)) * 255).toString(16).padStart(2, "0");
const colorHex = (c: Color) => `#${part(c.r)}${part(c.g)}${part(c.b)}`;

function hex(paints: Paint[] | undefined): string | null {
  const solid = (paints ?? []).find((p) =>
    p.type === "SOLID" && p.visible !== false && p.opacity !== 0 && p.color && p.color.a !== 0
  );
  if (!solid?.color) return null;
  return colorHex(solid.color);
}

// B26b: a cor sólida, ou a 1ª cor de um degradê linear ou radial
function hexOrGradient(paints: Paint[] | undefined): string | null {
  const solid = hex(paints);
  if (solid) return solid;
  const g = (paints ?? []).find((p) => p.type.startsWith("GRADIENT_") && p.visible !== false && p.opacity !== 0);
  const c = g?.gradientStops?.[0]?.color;
  return c ? colorHex(c) : null;
}

const hasImageFill = (n: FigmaNode) => (n.fills ?? []).some((p) => p.type === "IMAGE" && p.visible !== false);

// B4f2 (Codex, BUG 1): nó visualmente simples: sem giro, sem efeito visível, não é máscara nem está mascarado, sem
// borda visível, sem canto arredondado, opacidade 1 e nenhum preenchimento ou um só, sólido e opaco
const shown = (p: Paint) => p.visible !== false && p.opacity !== 0 && p.color?.a !== 0;
const zero = (v: unknown) => v === undefined || (num(v) && Math.abs(v as number) < 1e-3);
function simple(n: FigmaNode, masked: Set<string>): boolean {
  const t = n.relativeTransform;
  const straight = t === undefined ||
    (Array.isArray(t) && zero(t[0]?.[1]) && zero(t[1]?.[0]) && (t[0]?.[0] ?? 0) > 0 && (t[1]?.[1] ?? 0) > 0);
  const weights = Object.values(n.individualStrokeWeights ?? {});
  const stroked = (n.strokes ?? []).some(shown) && !(n.strokeWeight === 0 && weights.every((w) => w === 0));
  const fills = (n.fills ?? []).filter(shown);
  const opaque = fills.length === 0 ||
    (fills.length === 1 && fills[0].type === "SOLID" && (fills[0].opacity ?? 1) === 1 && (fills[0].color?.a ?? 1) === 1);
  return zero(n.rotation) && straight && (n.opacity ?? 1) === 1 && n.isMask !== true && !masked.has(n.id) &&
    !(n.effects ?? []).some((e) => e.visible !== false) && !stroked && zero(n.cornerRadius) &&
    (n.rectangleCornerRadii ?? []).every(zero) && opaque;
}

// os nós cobertos por uma máscara: os irmãos depois dela, com tudo o que têm dentro
function maskedIds(root: FigmaNode): Set<string> {
  const out = new Set<string>();
  const walk = (n: FigmaNode, under: boolean) => {
    let m = under;
    for (const c of n.children ?? []) {
      if (m) out.add(c.id);
      walk(c, m);
      if (c.isMask === true) m = true;
    }
  };
  walk(root, false);
  return out;
}

function box(n: FigmaNode): Box | null {
  const b = n.absoluteBoundingBox;
  return b && num(b.x) && num(b.y) && num(b.width) && num(b.height) && b.width >= 0 && b.height >= 0 ? b : null;
}

// B4f (5): de cima para baixo e da esquerda para a direita (sem posição, no fim, na ordem da lista)
function byPosition(nodes: FigmaNode[]): FigmaNode[] {
  const key = (n: FigmaNode) => box(n) ?? { x: Infinity, y: Infinity };
  return nodes.map((n, i) => ({ n, i, b: key(n) }))
    .sort((a, b) => (Math.round(a.b.y) - Math.round(b.b.y)) || (Math.round(a.b.x) - Math.round(b.b.x)) || (a.i - b.i))
    .map((x) => x.n);
}

// B26f (decisão de 14/11): botão sem nome de camada. Frame com fundo sólido ou degradê e um único filho texto curto (até
// 30 caracteres, uma linha), ou grupo de um retângulo assim com o texto por cima; o fundo e o rótulo
function autoButton(n: FigmaNode): { bg: FigmaNode; label: FigmaNode } | null {
  const short = (t: FigmaNode | undefined) => {
    const s = (t?.characters ?? "").trim();
    return t?.type === "TEXT" && s !== "" && [...s].length <= 30 && !/[\r\n\u2028\u2029]/.test(s);
  };
  const k = kids(n);
  // o frame abraça o texto (até a largura e a altura do texto mais o padding, com 8 px de folga): o cupom e a coluna com
  // fundo e um texto curto, mais largos que o texto (B26b), continuam texto
  const nb = box(n);
  const tb = k.length === 1 ? box(k[0]) : null;
  const hugs = nb !== null && tb !== null &&
    nb.width <= tb.width + px(n.paddingLeft) + px(n.paddingRight) + 8 &&
    nb.height <= tb.height + px(n.paddingTop) + px(n.paddingBottom) + 8;
  if (ROOT_TYPES.includes(n.type) && !hasImageFill(n) && hexOrGradient(n.fills) && k.length === 1 && short(k[0]) && hugs) {
    return { bg: n, label: k[0] };
  }
  if (n.type === "GROUP" && k.length === 2 && k[0].type === "RECTANGLE" && !hasImageFill(k[0]) && hexOrGradient(k[0].fills) &&
    short(k[1])) {
    const rb = box(k[0]);
    const tb = box(k[1]);
    if (rb && tb && inside(tb, rb)) return { bg: k[0], label: k[1] };
  }
  return null;
}
const buttonish = (n: FigmaNode) => isButton(n) || autoButton(n) !== null;

// B4f (1): fundo de frame de seção ou de coluna (B26f: o do botão sem nome é do botão)
const bgOf = (n: FigmaNode) => (ROOT_TYPES.includes(n.type) && !hasImageFill(n) && !buttonish(n) ? hex(n.fills) : null);

// B4f (2): padding [cima, direita, baixo, esquerda]; cada item recebe o seu ao ser escrito
type Pad = [number, number, number, number];
type Item = (pad: Pad) => string;
const ZERO: Pad = [0, 0, 0, 0];
const sum = (a: Pad, b: Pad): Pad => [a[0] + b[0], a[1] + b[1], a[2] + b[2], a[3] + b[3]];
// B4f2 (Codex, IMPORTANT): forma curta, com o zero sempre explícito (tira o padrão do MJML)
function padValue(p: Pad): string {
  const [t, r, b, l] = p.map((v) => Math.round(Math.min(MAX_PX, Math.max(0, v))));
  const u = (v: number) => (v === 0 ? "0" : `${v}px`);
  const vals = t === r && r === b && b === l ? [t] : t === b && r === l ? [t, r] : [t, r, b, l];
  return vals.map(u).join(" ");
}
const padAttr = (p: Pad) => ` padding="${padValue(p)}"`;
const framePad = (n: FigmaNode): Pad => [px(n.paddingTop), px(n.paddingRight), px(n.paddingBottom), px(n.paddingLeft)];

// grupos de itens empilhados: o padding de fora no 1º (em cima), no último (embaixo) e em todos (dos lados); o gap em
// cima de cada grupo depois do 1º
function stack(groups: Item[][], gap: number, pad: Pad): Item[] {
  const live = groups.filter((g) => g.length > 0);
  const out: Item[] = [];
  live.forEach((g, gi) =>
    g.forEach((it, ii) => {
      const first = gi === 0 && ii === 0;
      const last = gi === live.length - 1 && ii === g.length - 1;
      const top = first ? pad[0] : ii === 0 ? gap : 0;
      out.push((p) => it([p[0] + top, p[1] + pad[1], p[2] + (last ? pad[2] : 0), p[3] + pad[3]]));
    })
  );
  return out;
}

// B4f (3): a fonte do Figma (só letras, dígitos, espaço e hífen) seguida da reserva
function fontStack(family: unknown): string | null {
  if (typeof family !== "string") return null;
  const f = family.trim();
  if (!/^[A-Za-z0-9][A-Za-z0-9 -]{0,63}$/.test(f)) return null;
  return /^(arial|helvetica)$/i.test(f) ? SAFE_FONTS : `'${f}', ${SAFE_FONTS}`;
}

function textAttrs(n: FigmaNode): string {
  const s = n.style ?? {};
  const attrs: string[] = [];
  const font = fontStack(s.fontFamily);
  if (font) attrs.push(`font-family="${font}"`);
  if (typeof s.fontSize === "number" && s.fontSize > 0 && s.fontSize <= 200) attrs.push(`font-size="${Math.round(s.fontSize)}px"`);
  if (typeof s.fontWeight === "number" && s.fontWeight >= 100 && s.fontWeight <= 900) {
    attrs.push(`font-weight="${Math.round(s.fontWeight)}"`);
  }
  if (s.italic === true) attrs.push(`font-style="italic"`);
  if (s.textDecoration && DECORATION[s.textDecoration]) attrs.push(`text-decoration="${DECORATION[s.textDecoration]}"`);
  if (s.textAlignHorizontal && ALIGN[s.textAlignHorizontal]) attrs.push(`align="${ALIGN[s.textAlignHorizontal]}"`);
  if (typeof s.lineHeightPx === "number" && s.lineHeightPx > 0 && s.lineHeightPx <= 400) {
    attrs.push(`line-height="${Math.round(s.lineHeightPx)}px"`);
  }
  const color = hex(n.fills);
  if (color) attrs.push(`color="${color}"`);
  return attrs.length ? ` ${attrs.join(" ")}` : "";
}

// B4f (3): o estilo de um trecho (styleOverrideTable) como CSS do span
function spanCss(s: TextStyle | undefined): string {
  if (!s || typeof s !== "object") return "";
  const css: string[] = [];
  const font = fontStack(s.fontFamily);
  if (font) css.push(`font-family:${font}`);
  if (typeof s.fontSize === "number" && s.fontSize > 0 && s.fontSize <= 200) css.push(`font-size:${Math.round(s.fontSize)}px`);
  if (typeof s.fontWeight === "number" && s.fontWeight >= 100 && s.fontWeight <= 900) css.push(`font-weight:${Math.round(s.fontWeight)}`);
  if (s.italic === true) css.push("font-style:italic");
  if (s.textDecoration && DECORATION[s.textDecoration]) css.push(`text-decoration:${DECORATION[s.textDecoration]}`);
  const color = hex(s.fills);
  if (color) css.push(`color:${color}`);
  return css.join(";");
}

// B4f (3): texto escapado, com cada trecho de estilo próprio num span; se uma fronteira de estilo cair dentro de uma
// variável, o texto sai sem os trechos (a variável cortada seria recusada pelo editor)
function richText(n: FigmaNode): string {
  const chars = n.characters ?? "";
  const plain = (s: string) => esc(s).replace(/\r?\n/g, "<br />");
  const ids = Array.isArray(n.characterStyleOverrides) ? n.characterStyleOverrides : [];
  const table = n.styleOverrideTable && typeof n.styleOverrideTable === "object" ? n.styleOverrideTable : {};
  const idAt = (i: number) => (typeof ids[i] === "number" ? ids[i] : 0);
  const cuts: number[] = [];
  for (let i = 1; i < chars.length; i++) if (idAt(i) !== idAt(i - 1)) cuts.push(i);
  if (cuts.length === 0 && idAt(0) === 0) return plain(chars);
  for (const m of chars.matchAll(/\{\{[^{}]*\}\}/g)) {
    const at = m.index ?? 0;
    if (cuts.some((c) => c > at && c < at + m[0].length)) return plain(chars);
  }
  let out = "";
  let from = 0;
  for (const to of [...cuts, chars.length]) {
    const css = idAt(from) ? spanCss(table[String(idAt(from))]) : "";
    out += css ? `<span style="${css}">${plain(chars.slice(from, to))}</span>` : plain(chars.slice(from, to));
    from = to;
  }
  return out;
}

// link literal https de "botao | <link>" (ou "imagem | <link>"); null se não for
function buttonLink(name: string): string | null {
  const bar = name.indexOf("|");
  const link = bar < 0 ? "" : name.slice(bar + 1).trim();
  if (link.length > 2048 || !/^https:\/\/\S+$/.test(link)) return null;
  try {
    const url = new URL(link);
    return url.protocol === "https:" && url.hostname !== "" ? link : null;
  } catch {
    return null;
  }
}

function firstText(n: FigmaNode): FigmaNode | null {
  if (n.type === "TEXT" && typeof n.characters === "string") return n;
  for (const c of kids(n)) {
    const t = firstText(c);
    if (t !== null) return t;
  }
  return null;
}

// B26b: tem texto visível dentro (ele mesmo ou um descendente)
const hasText = (n: FigmaNode): boolean =>
  n.type === "TEXT" ? (n.characters ?? "").trim() !== "" : kids(n).some(hasText);
// B26b: linha vertical (entre colunas) e horizontal (divisor)
const vline = (n: FigmaNode) => n.type === "LINE" && (box(n)?.width ?? 1) < 1;
const hline = (n: FigmaNode) => n.type === "LINE" && (box(n)?.height ?? 1) < 1 && (box(n)?.width ?? 0) >= 1;
// B26b: ícone (vetor ou grupo só de vetores e retângulos, sem texto)
const isIcon = (n: FigmaNode): boolean =>
  n.type === "VECTOR" || n.type === "BOOLEAN_OPERATION" || n.type === "STAR" || n.type === "ELLIPSE" ||
  (n.type === "GROUP" && !hasText(n) && kids(n).every((k) => isIcon(k) || k.type === "RECTANGLE"));

const inside = (a: Box, b: Box) =>
  a.x >= b.x - 1 && a.y >= b.y - 1 && a.x + a.width <= b.x + b.width + 1 && a.y + a.height <= b.y + b.height + 1;

// B4f (5): no raiz sem auto layout, o espaço de cada filho pela posição (em cima: do fim do anterior; dos lados: até a
// borda do raiz; embaixo, só no último)
function geoPad(root: Box | null, child: FigmaNode, prev: FigmaNode | null, last: boolean): Pad {
  const b = box(child);
  if (!root || !b) return ZERO;
  const pb = prev ? box(prev) : null;
  return [
    b.y - (pb ? pb.y + pb.height : root.y),
    root.x + root.width - (b.x + b.width),
    last ? root.y + root.height - (b.y + b.height) : 0,
    b.x - root.x,
  ];
}

// auditoria 15/11: mais de `max` camadas (o raiz conta), sem recursão; para assim que passa
export function tooManyNodes(root: FigmaNode, max = MAX_NODES): boolean {
  const stack: FigmaNode[] = [root];
  let n = 0;
  while (stack.length > 0) {
    const node = stack.pop()!;
    if (++n > max) return true;
    for (const k of node.children ?? []) stack.push(k);
  }
  return false;
}

// auditoria 15/11: a 41ª imagem interrompe a conversão (capturado no convertFrame)
class TooManyImages extends Error {}

export function convertFrame(root: FigmaNode): Converted {
  if (!ROOT_TYPES.includes(root.type)) return { ok: false, reason: "frame_type" };
  const raw = root.absoluteBoundingBox?.width;
  const width = typeof raw === "number" && Number.isFinite(raw) ? Math.round(raw) : 0;
  if (width < MIN_WIDTH || width > MAX_WIDTH) return { ok: false, reason: "width" };
  if (tooManyNodes(root)) return { ok: false, reason: "too_many_nodes" };
  try {
    return convertChecked(root, width);
  } catch (err) {
    if (err instanceof TooManyImages) return { ok: false, reason: "too_many_images" };
    throw err;
  }
}

function convertChecked(root: FigmaNode, width: number): Converted {
  const name = [...(root.name ?? "").replace(/[\r\n]+/g, " ").trim()].slice(0, MAX_NAME).join("").trim() || "Sem nome";
  const images: string[] = [];
  const fallback: Fallback[] = [];
  const masked = maskedIds(root);
  const image = (n: FigmaNode, motivo: string | null): Item => {
    if (images.length >= MAX_IMAGES) throw new TooManyImages();
    images.push(n.id);
    const k = images.length - 1;
    if (motivo) fallback.push({ id: n.id, nome: n.name, motivo });
    // B4f (4): a largura do Figma (o MJML limita à coluna)
    const w = box(n)?.width ?? 0;
    const sized = w >= 1 ? ` width="${Math.round(Math.min(w, MAX_PX))}px"` : "";
    // B26b: "imagem | https://..." no nome vira o link da imagem
    const link = /^imagem\b/i.test(n.name) ? buttonLink(n.name) : null;
    const href = link ? ` href="${esc(link)}"` : "";
    return (p) => `<mj-image src="__MWIMG_${k}__" alt="${esc(n.name.replace(/[{}]/g, ""))}"${sized}${href}${padAttr(p)} />`;
  };
  // B26b (2): a linha horizontal vira divisor com a cor e a espessura do Figma (no mínimo 1 px)
  const divider = (n: FigmaNode): Item => {
    const color = hexOrGradient(n.strokes) ?? "#000000";
    const weight = Math.max(1, Math.round(Math.min(px(n.strokeWeight), 20)));
    const w = box(n)?.width ?? 0;
    return (p) =>
      `<mj-divider border-color="${color}" border-width="${weight}px" border-style="solid"` +
      `${w >= 1 ? ` width="${Math.round(Math.min(w, MAX_PX))}px"` : ""}${padAttr(p)} />`;
  };
  const textItem = (n: FigmaNode, bg: string | null = null): Item => (p) =>
    `<mj-text${textAttrs(n)}${bg ? ` container-background-color="${bg}"` : ""}${padAttr(p)}>${richText(n)}</mj-text>`;

  // B4f (6): frame ou grupo sem auto layout só com textos e no máximo um retângulo de cor que cobre todos: os textos na
  // ordem da posição, com o espaço pela posição dentro do frame; bg é a cor do retângulo (ou a do frame)
  const card = (n: FigmaNode): { bg: string | null; items: (itemBg: string | null) => Item[] } | null => {
    if (!(ROOT_TYPES.includes(n.type) || n.type === "GROUP") || (n.layoutMode && n.layoutMode !== "NONE")) return null;
    const nb = box(n);
    const all = kids(n);
    const texts = all.filter((k) => k.type === "TEXT" && typeof k.characters === "string" && box(k));
    const rects = all.filter((k) => k.type === "RECTANGLE");
    // B26b: o ícone (vetor) dentro do cartão vira imagem pequena, na ordem da posição
    const icons = all.filter((k) => isIcon(k) && k.type !== "GROUP" || k.type === "GROUP" && isIcon(k));
    if (
      !nb || hasImageFill(n) || texts.length === 0 || texts.length + rects.length + icons.length !== all.length ||
      rects.length > 1
    ) {
      return null;
    }
    // B26b: o retângulo de fundo pode ser degradê (vira a 1ª cor); os textos e o resto seguem a regra do nó simples
    const gradientRect = (k: FigmaNode) =>
      k.type === "RECTANGLE" && (k.fills ?? []).some((p) => p.type.startsWith("GRADIENT_")) && !hasImageFill(k);
    if (![n, ...all].every((k) => icons.includes(k) || gradientRect(k) || simple(k, masked))) return null;
    let bg = bgOf(n);
    if (rects.length === 1) {
      const rb = box(rects[0]);
      const color = hasImageFill(rects[0]) ? null : hexOrGradient(rects[0].fills);
      if (!rb || !color || !texts.every((t) => inside(box(t)!, rb))) return null;
      bg = color;
    }
    if (icons.length > 0) {
      const ordered = byPosition([...texts, ...icons]);
      return { bg, items: (itemBg) => ordered.map((k) => (icons.includes(k) ? image(k, null) : textItem(k, itemBg))) };
    }
    const sorted = byPosition(texts);
    const pads = sorted.map((t, i): Pad => {
      const b = box(t)!;
      const prev = i === 0 ? nb.y : box(sorted[i - 1])!.y + box(sorted[i - 1])!.height;
      const last = i === sorted.length - 1;
      return [b.y - prev, nb.x + nb.width - (b.x + b.width), last ? nb.y + nb.height - (b.y + b.height) : 0, b.x - nb.x];
    });
    return { bg, items: (itemBg) => sorted.map((t, i) => (p: Pad) => textItem(t, itemBg)(sum(p, pads[i]))) };
  };

  // B26f: o botão sem nome com a cor e o raio do fundo, a fonte e a cor do texto, a largura e a altura do Figma e o padding
  // de dentro (o do frame, ou a posição do texto no retângulo); o link pendente ("#", com o aviso "Botão sem link")
  const autoButtonItem = (n: FigmaNode, b: { bg: FigmaNode; label: FigmaNode }): Item => {
    const s = b.label.style ?? {};
    const attrs = [`href="#"`, `background-color="${hexOrGradient(b.bg.fills)}"`];
    const radius = Math.round(Math.min(px(b.bg.cornerRadius ?? b.bg.rectangleCornerRadii?.[0]), 100));
    if (radius > 0) attrs.push(`border-radius="${radius}px"`);
    const font = fontStack(s.fontFamily);
    if (font) attrs.push(`font-family="${font}"`);
    if (typeof s.fontSize === "number" && s.fontSize > 0 && s.fontSize <= 200) attrs.push(`font-size="${Math.round(s.fontSize)}px"`);
    if (typeof s.fontWeight === "number" && s.fontWeight >= 100 && s.fontWeight <= 900) {
      attrs.push(`font-weight="${Math.round(s.fontWeight)}"`);
    }
    if (s.italic === true) attrs.push(`font-style="italic"`);
    if (typeof s.lineHeightPx === "number" && s.lineHeightPx > 0 && s.lineHeightPx <= 400) {
      attrs.push(`line-height="${Math.round(s.lineHeightPx)}px"`);
    }
    const color = hex(b.label.fills);
    if (color) attrs.push(`color="${color}"`);
    const nb = box(n);
    if (nb && nb.width >= 1) attrs.push(`width="${Math.round(Math.min(nb.width, MAX_PX))}px"`);
    if (nb && nb.height >= 1) attrs.push(`height="${Math.round(Math.min(nb.height, MAX_PX))}px"`);
    const rb = box(b.bg);
    const tb = box(b.label);
    const inner: Pad = b.bg === n
      ? framePad(n)
      : rb && tb
      ? [tb.y - rb.y, rb.x + rb.width - (tb.x + tb.width), rb.y + rb.height - (tb.y + tb.height), tb.x - rb.x]
      : ZERO;
    attrs.push(`inner-padding="${padValue(inner)}"`);
    return (p) => `<mj-button ${attrs.join(" ")}${padAttr(p)}>${esc((b.label.characters ?? "").trim())}</mj-button>`;
  };

  // conteúdo de uma coluna
  const leaf = (n: FigmaNode): Item[] => {
    if (isButton(n)) {
      // B26b: sem link https literal no nome, o botão sai com "#" (a B26a avisa "Botão sem link" e a dona põe o link)
      const link = buttonLink(n.name) ?? "#";
      const color = hex(n.fills);
      const label = firstText(n);
      const font = fontStack(label?.style?.fontFamily);
      return [(p) =>
        `<mj-button href="${esc(link)}"${color ? ` background-color="${color}"` : ""}${font ? ` font-family="${font}"` : ""}` +
        `${padAttr(p)}>${esc(label?.characters ?? "")}</mj-button>`];
    }
    const auto = autoButton(n);
    if (auto) return [autoButtonItem(n, auto)];
    if (n.type === "TEXT" && typeof n.characters === "string") return [textItem(n)];
    if (hasImageFill(n)) return [image(n, null)];
    // B26b (2): divisor; a linha vertical (entre colunas) sai
    if (hline(n)) return [divider(n)];
    // B26b: grupo ou frame sem fundo, sem auto layout e com um filho só é só um invólucro: vale o filho
    const only = kids(n);
    if ((n.type === "GROUP" || n.type === "FRAME") && only.length === 1 && !bgOf(n) && !hex(n.fills) &&
      (!n.layoutMode || n.layoutMode === "NONE") && hasText(n)) {
      return leaf(only[0]);
    }
    if (vline(n)) return [];
    if (n.layoutMode === "VERTICAL" && n.children) return stack(kids(n).map(leaf), px(n.itemSpacing), framePad(n));
    // B26b (1) e (3) dentro de uma coluna: o MJML não faz colunas dentro de coluna; a linha horizontal com texto fica
    // empilhada, com o fundo do frame nos textos
    if (n.layoutMode === "HORIZONTAL" && hasText(n)) {
      const bg = bgOf(n);
      return stack(kids(n).map((k) => (k.type === "TEXT" && typeof k.characters === "string" ? [textItem(k, bg)] : leaf(k))),
        px(n.itemSpacing), framePad(n));
    }
    // B4f (6): retângulo de cor sólida vira faixa da cor, com a altura do Figma
    const color = n.type === "RECTANGLE" && simple(n, masked) ? hex(n.fills) : null;
    const h = box(n)?.height ?? 0;
    if (color && h >= 1) {
      return [(p) => `<mj-spacer height="${Math.round(Math.min(h, MAX_PX))}px" container-background-color="${color}"${padAttr(p)} />`];
    }
    const c = card(n);
    if (c) return c.items(c.bg);
    return [image(n, MOTIVO.layer)];
  };
  // B26f: as colunas de uma linha alinhadas em cima (top)
  const column = (items: Item[], bg: string | null, top = false) =>
    `<mj-column${bg ? ` background-color="${bg}"` : ""}${top ? ` vertical-align="top"` : ""}>` +
    `${items.map((it) => it(ZERO)).join("")}</mj-column>`;
  const section = (content: string, pad: Pad, bg: string | null = null) =>
    `<mj-section${bg ? ` background-color="${bg}"` : ""}${padAttr(pad)}>${content}</mj-section>`;

  // B26b (1) e (3): as colunas de uma linha horizontal: as linhas verticais saem; o ícone fica na coluna do texto que
  // vem depois dele; até 3 colunas (além, imagem com o motivo)
  const rowColumns = (row: FigmaNode): FigmaNode[][] => {
    const cols: FigmaNode[][] = [];
    let pending: FigmaNode[] = [];
    // auditoria 15/11: uma vez por linha, não por filho
    const textual = hasText(row);
    for (const k of kids(row)) {
      if (vline(k)) continue;
      if (isIcon(k) && textual) {
        pending.push(k);
        continue;
      }
      cols.push([...pending, k]);
      pending = [];
    }
    if (pending.length) cols.push(pending);
    return cols;
  };
  // B26f: inherited é o fundo do frame de fora (a linha sem fundo próprio dentro de um frame com fundo fica com ele)
  const rowSection = (row: FigmaNode, outer: Pad, inherited: string | null = null): string[] => {
    const cols = rowColumns(row);
    const gap = px(row.itemSpacing);
    const onlyText = cols.every((c) => c.length === 1 && c[0].type === "TEXT");
    const limit = onlyText ? MAX_TEXT_COLUMNS : MAX_COLUMNS;
    const shown = cols.slice(0, limit);
    const bgs = shown.map((c) => (c.length === 1 ? bgOf(c[0]) : null));
    // B26f: colunas com o mesmo fundo que cobrem a linha inteira: o fundo vai para a seção (as colunas com a mesma altura)
    const rb = box(row);
    const widths = shown.map((c) => (c.length === 1 ? box(c[0])?.width ?? 0 : 0));
    const shared = shown.length >= 2 && bgs[0] !== null && bgs.every((b) => b === bgs[0]) && rb !== null &&
        widths.reduce((a, w) => a + w, 0) >= rb.width - 1
      ? bgs[0]
      : null;
    const content = shown.map((c, k) => {
      const items = c.flatMap((n) => (n.type === "TEXT" && typeof n.characters === "string" ? [textItem(n, bgOf(row))] : leaf(n)));
      return column(stack([items], 0, [0, 0, 0, k === 0 ? 0 : gap]), shared ? null : bgs[k], true);
    }).join("");
    const out = [section(content, sum(outer, framePad(row)), shared ?? bgOf(row) ?? inherited)];
    const motivo = onlyText ? MOTIVO.textColumn : MOTIVO.column;
    for (const extra of cols.slice(limit).flat()) out.push(section(column([image(extra, motivo)], null), ZERO));
    return out;
  };
  // B26b: linha horizontal com texto e mais de um filho (fora as linhas verticais): vira colunas
  const isRow = (n: FigmaNode) =>
    n.layoutMode === "HORIZONTAL" && !isButton(n) && !hasImageFill(n) && hasText(n) && rowColumns(n).length >= 2;
  const hasRow = (n: FigmaNode): boolean =>
    isRow(n) || (n.layoutMode === "VERTICAL" && !isButton(n) && !hasImageFill(n) && kids(n).some(hasRow));
  // B26b: uma pilha vertical com uma linha com texto dentro vira várias seções: os itens antes, a linha (colunas) e os
  // itens depois; as pilhas verticais de dentro que também têm linha são abertas do mesmo jeito
  const verticalSections = (n: FigmaNode, outer: Pad, bg: string | null): string[] => {
    const out: string[] = [];
    let items: Item[] = [];
    const flush = () => {
      if (items.length) out.push(section(column(stack([items], 0, ZERO), null), ZERO, bg));
      items = [];
    };
    const walk = (v: FigmaNode) => {
      for (const k of kids(v)) {
        if (isRow(k)) {
          flush();
          out.push(...rowSection(k, ZERO, bg));
        } else if (k.layoutMode === "VERTICAL" && !isButton(k) && !hasImageFill(k) && hasRow(k)) walk(k);
        else items.push(...leaf(k));
      }
    };
    walk(n);
    flush();
    // o padding de fora vai na 1ª e na última seção
    if (out.length) {
      out[0] = out[0].replace(/^<mj-section([^>]*?) padding="[^"]*"/, (_m, a) => `<mj-section${a}${padAttr(sum(outer, framePad(n)))}`);
    }
    return out;
  };

  // B4f (2) e (5): com auto layout vertical, a ordem da lista e o padding e itemSpacing do raiz; sem, a posição
  const vertical = root.layoutMode === "VERTICAL";
  const children = vertical ? kids(root) : byPosition(kids(root));
  const rootPad = framePad(root);
  const spacing = px(root.itemSpacing);
  const sections: string[] = [];
  children.forEach((child, i) => {
    const last = i === children.length - 1;
    const outer: Pad = vertical
      ? [i === 0 ? rootPad[0] : spacing, rootPad[1], last ? rootPad[2] : 0, rootPad[3]]
      : geoPad(box(root), child, i === 0 ? null : children[i - 1], last);
    if (child.layoutMode === "HORIZONTAL" && !buttonish(child)) {
      sections.push(...rowSection(child, outer));
    } else if (child.layoutMode === "VERTICAL" && !buttonish(child) && !hasImageFill(child) && hasRow(child)) {
      sections.push(...verticalSections(child, outer, bgOf(child)));
    } else if (child.layoutMode === "VERTICAL" && !buttonish(child) && !hasImageFill(child)) {
      const items = stack(kids(child).map(leaf), px(child.itemSpacing), ZERO);
      sections.push(section(column(items, null), sum(outer, framePad(child)), bgOf(child)));
    } else {
      const c = buttonish(child) ? null : card(child);
      sections.push(c ? section(column(c.items(null), null), outer, c.bg) : section(column(leaf(child), null), outer));
    }
  });
  const rootBg = hasImageFill(root) ? null : hex(root.fills);
  return {
    ok: true,
    name,
    mjml: `<mjml><mj-body width="${width}px"${rootBg ? ` background-color="${rootBg}"` : ""}>${sections.join("")}</mj-body></mjml>`,
    images,
    fallback,
  };
}

// troca cada marcador __MWIMG_<n>__ pela URL da imagem n (escapada para o atributo); B26d: URL null tira o mj-image
// inteiro (a camada que o Figma não desenhou; o alt vem escapado, sem ">")
export function withImages(mjml: string, urls: (string | null)[]): string {
  return mjml.replace(/<mj-image src="__MWIMG_(\d+)__"[^>]*\/>/g, (all, n: string) => urls[Number(n)] === null ? "" : all)
    .replace(/__MWIMG_(\d+)__/g, (all, n: string) => {
      const url = urls[Number(n)];
      return typeof url === "string" ? esc(url) : all;
    });
}
