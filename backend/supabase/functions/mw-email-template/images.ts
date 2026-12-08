// B15 (decisão da dona de 03/11: o HTML pronto é o caminho principal do e-mail na v1): no save de um modelo kind "html",
// as imagens do source, embutidas (data:) e de fora (http e https), são trazidas para as imagens do workspace (a mesma
// regra do upload-image: tipo pelos bytes, até 5 MB desde a B34, sha256, reserva com a cota) e o endereço vira o nosso. Onde: o src
// do <img>, o background de table e td e a url() de background e background-image no CSS. A de fora vem pelo
// safeFetch (só https na porta 443, nome DNS com todos os endereços públicos: nada interno); a http é tentada como
// https. A que não puder ser trazida sai do source (o <img> inteiro, o atributo ou a declaração) e vira aviso
// image_skipped com o motivo. No máximo MAX_IMPORTS endereços por save, IMPORT_PARALLEL de cada vez, cada um até
// IMPORT_STEP_MS e todos até IMPORT_BUDGET_MS. Puro, com a busca, a gravação e o relógio injetados.
import type { SafeFetchResult } from "../_shared/safe-fetch.ts";
import { sniffImage } from "./build.ts";

export const MAX_IMPORTS = 40;
export const IMPORT_PARALLEL = 6;
export const IMPORT_STEP_MS = 10_000;
export const IMPORT_BUDGET_MS = 30_000;
// B34 (15/11): até 5 MB (foto de modelo do Marka passava de 1 MB e saía do e-mail); acima de 1 MB entra com o aviso
// image_heavy
export const MAX_IMPORT_BYTES = 5_242_880;
export const HEAVY_IMAGE_BYTES = 1_048_576;

export const SKIPPED = {
  size: "A imagem passa de 5 MB.",
  type: "Tipo de imagem não aceito (use PNG, JPG ou GIF).",
  blocked: "Endereço não permitido.",
  unreachable: "O endereço não respondeu com a imagem.",
  quota: "O limite de 200 MB de imagens deste workspace foi atingido.",
  limit: `O modelo tem mais de ${MAX_IMPORTS} imagens: esta não foi trazida.`,
  time: "A busca das imagens passou do tempo: esta não foi trazida.",
  storage: "Não foi possível guardar a imagem agora. Salve de novo.",
} as const;
export type SkipReason = keyof typeof SKIPPED;
export type Stored = { ok: true; url: string } | { ok: false; reason: "quota" | "storage" };
export type ImportDeps = {
  assetBase: string;
  fetchImage(url: string, ms: number): Promise<SafeFetchResult>;
  // grava os bytes já conferidos (tipo e tamanho) pelo caminho do upload-image
  store(bytes: Uint8Array, contentType: string): Promise<Stored>;
  now(): number;
};
export type Skipped = { type: "image_skipped"; src: string; motivo: string };
// B34: imagem trazida acima de 1 MB (até 5 MB): entra, com o aviso; kb arredondado
export type Heavy = { type: "image_heavy"; src: string; kb: number; motivo: string };
export const heavyText = (kb: number) => `Imagem pesada (${kb} KB): o e-mail pode demorar a abrir no celular.`;

type Place = { kind: "img" | "bg" | "css"; text: string; raw: string };

const ATTR = (name: string) => new RegExp(`\\s${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s"'>]+))`, "i");
const CSS_URL = /background(?:-image)?\s*:[^;{}"<>]*?url\(\s*(["']?)([^"')\s]+)\1\s*\)[^;{}"<>]*;?/gi;

// os lugares de imagem do source, na ordem (o texto exato de cada um, para trocar ou tirar depois)
export function findImages(source: string): Place[] {
  const places: Place[] = [];
  for (const m of source.matchAll(/<img\b[^>]*>/gi)) {
    const a = ATTR("src").exec(m[0]);
    if (a) places.push({ kind: "img", text: m[0], raw: a[1] ?? a[2] ?? a[3] });
  }
  for (const m of source.matchAll(/<(?:table|td)\b[^>]*>/gi)) {
    const a = ATTR("background").exec(m[0]);
    if (a) places.push({ kind: "bg", text: m[0], raw: a[1] ?? a[2] ?? a[3] });
  }
  for (const m of source.matchAll(CSS_URL)) places.push({ kind: "css", text: m[0], raw: m[2] });
  return places;
}

const decodeAttr = (s: string) => s.trim().replaceAll("&amp;", "&");

// o que buscar: embutida ou de fora (http vira https); o resto (já nosso, relativo, cid:, javascript:...) fica para o
// saneador
function target(raw: string, assetBase: string): { data: string } | { url: string } | null {
  const v = decodeAttr(raw);
  if (v.startsWith(assetBase)) return null;
  if (/^data:/i.test(v)) return { data: v };
  if (/^https:\/\//i.test(v)) return { url: v };
  if (/^http:\/\//i.test(v)) return { url: `https://${v.slice(7)}` };
  return null;
}

// bytes de um data: (base64 ou texto); null quando não lê
function dataBytes(v: string): Uint8Array | null {
  const m = /^data:([^,]*?)(;base64)?,(.*)$/is.exec(v);
  if (!m) return null;
  try {
    if (m[2]) {
      const bin = atob(m[3].replace(/\s+/g, ""));
      return Uint8Array.from(bin, (c) => c.charCodeAt(0));
    }
    return new TextEncoder().encode(decodeURIComponent(m[3]));
  } catch {
    return null;
  }
}

// código do safeFetch → motivo do aviso
function fetchReason(codigo: string): SkipReason {
  if (codigo === "too_large") return "size";
  if (codigo === "blocked_host" || codigo === "invalid_url") return "blocked";
  if (codigo === "timeout") return "time";
  return "unreachable";
}

// rótulo do aviso: a URL (até 200 caracteres) ou "imagem embutida n" (o data: inteiro pode ter centenas de KB)
function label(raw: string, n: number): string {
  const v = decodeAttr(raw);
  return /^data:/i.test(v) ? `imagem embutida ${n}` : v.slice(0, 200);
}

export async function importImages(
  deps: ImportDeps,
  source: string,
): Promise<{ source: string; warnings: (Skipped | Heavy)[] }> {
  const places = findImages(source);
  const start = deps.now();
  // cada endereço uma vez, na ordem em que aparece
  const order: string[] = [];
  const kinds = new Map<string, { data: string } | { url: string }>();
  for (const p of places) {
    const t = target(p.raw, deps.assetBase);
    if (t && !kinds.has(p.raw)) {
      kinds.set(p.raw, t);
      order.push(p.raw);
    }
  }
  const result = new Map<string, { url: string; bytes: number } | { reason: SkipReason }>();
  let quota = false;
  const one = async (raw: string): Promise<void> => {
    const t = kinds.get(raw)!;
    if (quota) return void result.set(raw, { reason: "quota" });
    let bytes: Uint8Array | null;
    if ("data" in t) {
      bytes = dataBytes(t.data);
      if (bytes === null) return void result.set(raw, { reason: "type" });
    } else {
      const left = start + IMPORT_BUDGET_MS - deps.now();
      if (left <= 0) return void result.set(raw, { reason: "time" });
      const got = await deps.fetchImage(t.url, Math.min(IMPORT_STEP_MS, left));
      if (!got.ok) return void result.set(raw, { reason: fetchReason(got.codigo) });
      bytes = got.bytes;
    }
    if (bytes.byteLength > MAX_IMPORT_BYTES) return void result.set(raw, { reason: "size" });
    const type = sniffImage(bytes);
    if (!type) return void result.set(raw, { reason: "type" });
    const stored = await deps.store(bytes, type);
    if (!stored.ok && stored.reason === "quota") quota = true;
    result.set(raw, stored.ok ? { url: stored.url, bytes: bytes.byteLength } : { reason: stored.reason });
  };
  const allowed = order.slice(0, MAX_IMPORTS);
  for (const raw of order.slice(MAX_IMPORTS)) result.set(raw, { reason: "limit" });
  for (let i = 0; i < allowed.length; i += IMPORT_PARALLEL) {
    await Promise.all(allowed.slice(i, i + IMPORT_PARALLEL).map(one));
  }

  // troca o endereço pelo nosso; a que não veio sai (o <img> inteiro, o atributo background ou a declaração)
  let out = source;
  for (const p of places) {
    const r = result.get(p.raw);
    if (!r) continue;
    let next: string;
    if ("url" in r) next = p.text.replace(p.raw, () => r.url);
    else if (p.kind === "img") next = "";
    else if (p.kind === "bg") next = p.text.replace(ATTR("background"), "");
    else next = "";
    out = out.replace(p.text, () => next);
  }
  let n = 0;
  const warnings: (Skipped | Heavy)[] = [];
  for (const raw of order) {
    const isData = /^data:/i.test(decodeAttr(raw));
    if (isData) n++;
    const r = result.get(raw)!;
    if ("reason" in r) warnings.push({ type: "image_skipped", src: label(raw, n), motivo: SKIPPED[r.reason] });
    else if (r.bytes > HEAVY_IMAGE_BYTES) {
      const kb = Math.round(r.bytes / 1024);
      warnings.push({ type: "image_heavy", src: label(raw, n), kb, motivo: heavyText(kb) });
    }
  }
  return { source: out, warnings };
}
