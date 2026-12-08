// B26d (decisões de 14/11, tech lead e dona): o formato e as escalas de cada imagem exportada do Figma. Puro.
// - JPG só quando a camada é frame ou retângulo (o preenchimento de vetor, elipse, texto ou grupo cobre só o desenho),
//   tem uma cor ou um degradê opaco por baixo de tudo e cobre a própria caixa (sem canto arredondado, sombra, máscara,
//   giro, opacidade, borda para fora nem filho fora da borda). O resto
//   (logo, selo, foto sem fundo: o bitmap pode ter transparência que o JSON não mostra) continua PNG. A API do Figma
//   não aceita qualidade do JPG: sai a padrão dele.
// - Escala: a maior múltipla de 0,25 que deixa a imagem com até 1200 px de largura (2x de 600), entre 1 e 2; a que
//   passa de 1 MB é pedida de novo na metade do caminho até 1 e, por fim, em 1x; só então a importação recusa.
import type { FigmaNode, Paint } from "./convert.ts";

export type ImageFormat = "png" | "jpg";
export type ExportItem = { id: string; idx: number; nome: string; format: ImageFormat; scales: number[]; level: number };

export const MAX_EXPORT_PX = 1200;
const MAX_LAYER_NAME = 40;
// o preenchimento cobre a caixa inteira só nestes tipos
const BOX_TYPES = ["FRAME", "COMPONENT", "INSTANCE", "RECTANGLE"];

const num = (v: unknown) => typeof v === "number" && Number.isFinite(v);
const zero = (v: unknown) => v === undefined || (num(v) && Math.abs(v as number) < 1e-3);
const floorQuarter = (v: number) => Math.floor(v * 4) / 4;
const opaquePaint = (p: Paint) => {
  if ((p.opacity ?? 1) !== 1) return false;
  if (p.type === "SOLID") return !!p.color && (p.color.a ?? 1) === 1;
  if (p.type.startsWith("GRADIENT_")) {
    const stops = p.gradientStops ?? [];
    return stops.length > 0 && stops.every((s) => !!s.color && (s.color.a ?? 1) === 1);
  }
  return false;
};

export function opaqueBackground(n: FigmaNode): boolean {
  if (!BOX_TYPES.includes(n.type) || (n.opacity ?? 1) !== 1 || n.isMask === true) return false;
  if ((n.effects ?? []).some((e) => e.visible !== false)) return false;
  const t = n.relativeTransform;
  const straight = t === undefined ||
    (Array.isArray(t) && zero(t[0]?.[1]) && zero(t[1]?.[0]) && (t[0]?.[0] ?? 0) > 0 && (t[1]?.[1] ?? 0) > 0);
  if (!zero(n.rotation) || !straight || !zero(n.cornerRadius) || !(n.rectangleCornerRadii ?? []).every(zero)) return false;
  const weights = Object.values(n.individualStrokeWeights ?? {});
  const stroked = (n.strokes ?? []).some((p) => p.visible !== false && p.opacity !== 0) &&
    !(n.strokeWeight === 0 && weights.every((w) => w === 0));
  if (stroked && n.strokeAlign !== "INSIDE") return false;
  if ((n.children ?? []).length > 0 && n.clipsContent !== true) return false;
  const base = (n.fills ?? []).find((p) => p.visible !== false);
  return !!base && opaquePaint(base);
}

export function scalesFor(n: FigmaNode): number[] {
  const w = n.absoluteBoundingBox?.width;
  const first = num(w) && (w as number) > 0 ? Math.min(2, Math.max(1, floorQuarter(MAX_EXPORT_PX / (w as number)))) : 2;
  return [...new Set([first, Math.max(1, floorQuarter((first + 1) / 2)), 1])];
}

export function layerName(raw: string): string {
  const clean = [...(raw ?? "").replace(/\p{Cc}+/gu, " ").replace(/\s+/g, " ").trim()]
    .slice(0, MAX_LAYER_NAME).join("").trim();
  return clean || "sem nome";
}

function index(n: FigmaNode, map: Map<string, FigmaNode>) {
  map.set(n.id, n);
  for (const c of n.children ?? []) index(c, map);
}

// high: a escala acima de 1 vale (1ª tentativa com o frame lido a tempo, B4f3); senão, só 1x, como a B4
export function exportPlan(root: FigmaNode, ids: string[], high: boolean): ExportItem[] {
  const map = new Map<string, FigmaNode>();
  index(root, map);
  const items: ExportItem[] = ids.map((id, idx) => {
    const n = map.get(id);
    return {
      id,
      idx,
      nome: layerName(n?.name ?? ""),
      format: n && opaqueBackground(n) ? "jpg" : "png",
      scales: high && n ? scalesFor(n) : high ? [2, 1.5, 1] : [1],
      level: 0,
    };
  });
  // B26g: 1 GET images por formato (cada chamada gasta o limite da conta no Figma): todas as imagens do formato com as
  // escalas da que pede a menor (nenhuma passa de 1200 px)
  for (const format of ["png", "jpg"] as const) {
    const same = items.filter((it) => it.format === format);
    const least = same.reduce<ExportItem | null>((a, it) => (a === null || it.scales[0] < a.scales[0] ? it : a), null);
    if (least) for (const it of same) it.scales = least.scales;
  }
  return items;
}
