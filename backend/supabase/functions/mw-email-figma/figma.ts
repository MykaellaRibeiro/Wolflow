// Cliente da API do Figma (B4), só as duas chamadas da importação, sempre em https://api.figma.com com a chave e o nó
// que a RPC validou: GET /v1/files/:key/nodes?ids=:node (o frame) e GET /v1/images/:key?ids=...&format=png&scale=2
// (as imagens; B4f: escala 2 por padrão, a 1 só quando pedida, para a imagem que passa de 1 MB na 2; B26d: formato png
// ou jpg e escala entre 1 e 2, pela export-plan.ts; a URL nula, camada que o Figma não desenhou, vem null). O token
// (MW_FIGMA_TOKEN) vai só no header X-Figma-Token: nunca na URL, no resultado ou no log (auditoria 15/11: redirect
// "manual", o token nunca segue um redirecionamento; o 3xx vira invalid). Sem retry
// na chamada (a fila repete). Corpo lido com teto de bytes. Resultado só com um código de uma lista fechada:
// forbidden (403), not_found (404, 400 ou nó nulo), rate_limit (429), server (5xx), network, timeout, too_large,
// invalid (resposta fora do formato, outro status, id pedido ausente ou URL fora dos hosts aceitos).
import type { FigmaNode } from "./convert.ts";
import type { ImageFormat } from "./export-plan.ts";

export const API = "https://api.figma.com";
// o JSON do nó: até 5 MB
export const MAX_NODE_BYTES = 5_000_000;
// as imagens que o Figma devolve: só https nos domínios do Figma e no bucket de imagens do Figma na AWS (decisão da
// dona de 23/10: lista fechada, conferida aqui antes do safeFetch; auditoria 15/11: e passada ao safeFetch, que a
// confere também em cada redirecionamento, imageHostnameAllowed)
const IMAGE_HOSTS = ["figma-alpha-api.s3.us-west-2.amazonaws.com"];
const IMAGE_HOST_SUFFIX = ".figma.com";

export type FigmaCode = "forbidden" | "not_found" | "rate_limit" | "server" | "network" | "timeout" | "too_large" | "invalid";
// B26g: o que o 429 diz do limite: a espera em segundos (Retry-After, em segundos ou data), o tipo (low: assento de
// visualização ou colaboração; high: Dev ou Full) e o plano; null quando não vem ou vem fora do formato
export type RateInfo = { retryAfter: number | null; type: string | null; tier: string | null };
export type FigmaResult<T> = { ok: true; value: T } | { ok: false; code: FigmaCode; status: number | null; rate?: RateInfo };
export type FigmaClient = {
  node(fileKey: string, nodeId: string, ms: number): Promise<FigmaResult<FigmaNode>>;
  images(
    fileKey: string,
    ids: string[],
    ms: number,
    scale?: number,
    format?: ImageFormat,
  ): Promise<FigmaResult<Record<string, string | null>>>;
};

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);

// o documento do nó pedido na resposta de /nodes; null se nulo, ausente ou fora do formato
export function nodeFrom(body: unknown, nodeId: string): FigmaNode | null {
  const nodes = isObj(body) ? body.nodes : null;
  const entry = isObj(nodes) ? nodes[nodeId] : null;
  const doc = isObj(entry) ? entry.document : null;
  if (!isObj(doc) || typeof doc.id !== "string" || typeof doc.name !== "string" || typeof doc.type !== "string") return null;
  return doc as unknown as FigmaNode;
}

export function imageHostAllowed(raw: string): boolean {
  try {
    const url = new URL(raw);
    if (url.protocol !== "https:" || url.port !== "" || url.username !== "" || url.password !== "") return false;
    return imageHostnameAllowed(url.hostname);
  } catch {
    return false;
  }
}

// auditoria 15/11: o nome do host na lista (o allowHost do safeFetch, no 1º endereço e em cada redirecionamento)
export function imageHostnameAllowed(hostname: string): boolean {
  return IMAGE_HOSTS.includes(hostname) || hostname.endsWith(IMAGE_HOST_SUFFIX);
}

function statusCode(status: number): FigmaCode {
  if (status === 403) return "forbidden";
  if (status === 404 || status === 400) return "not_found";
  if (status === 429) return "rate_limit";
  if (status >= 500) return "server";
  return "invalid";
}

// corpo até `max` bytes; acima, cancela e devolve null
async function readCapped(res: Response, max: number): Promise<string | null> {
  if (!res.body) return "";
  const reader = res.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      reader.cancel().catch(() => {});
      return null;
    }
    chunks.push(value);
  }
  const all = new Uint8Array(size);
  let at = 0;
  for (const c of chunks) {
    all.set(c, at);
    at += c.byteLength;
  }
  return new TextDecoder().decode(all);
}

// B26g: os cabeçalhos do 429 (só valores curtos e simples; nada da requisição)
export function rateInfo(h: Headers, now: number): RateInfo {
  const raw = (h.get("retry-after") ?? "").trim();
  let retryAfter: number | null = null;
  if (/^[0-9]{1,9}$/.test(raw)) retryAfter = Number(raw);
  else if (raw !== "" && !/^-/.test(raw)) {
    const t = Date.parse(raw);
    if (Number.isFinite(t) && t >= now) retryAfter = Math.ceil((t - now) / 1000);
  }
  const word = (name: string) => {
    const v = (h.get(name) ?? "").trim().toLowerCase();
    return /^[a-z0-9_-]{1,20}$/.test(v) ? v : null;
  };
  return { retryAfter, type: word("x-figma-rate-limit-type"), tier: word("x-figma-plan-tier") };
}

export function createFigma(cfg: { token: string; fetch: typeof fetch; now?: () => number }): FigmaClient {
  const get = async (path: string, ms: number): Promise<FigmaResult<unknown>> => {
    let res: Response;
    try {
      res = await cfg.fetch(`${API}${path}`, {
        headers: { "X-Figma-Token": cfg.token },
        redirect: "manual",
        signal: AbortSignal.timeout(ms),
      });
    } catch (err) {
      const name = err instanceof DOMException ? err.name : "";
      return { ok: false, code: name === "TimeoutError" || name === "AbortError" ? "timeout" : "network", status: null };
    }
    if (res.status !== 200) {
      res.body?.cancel().catch(() => {});
      if (res.status === 429) {
        return { ok: false, code: "rate_limit", status: 429, rate: rateInfo(res.headers, (cfg.now ?? Date.now)()) };
      }
      return { ok: false, code: statusCode(res.status), status: res.status };
    }
    let text: string | null;
    try {
      text = await readCapped(res, MAX_NODE_BYTES);
    } catch (err) {
      const name = err instanceof DOMException ? err.name : "";
      return { ok: false, code: name === "TimeoutError" || name === "AbortError" ? "timeout" : "network", status: 200 };
    }
    if (text === null) return { ok: false, code: "too_large", status: 200 };
    try {
      return { ok: true, value: JSON.parse(text) as unknown };
    } catch {
      return { ok: false, code: "invalid", status: 200 };
    }
  };
  return {
    async node(fileKey, nodeId, ms) {
      const r = await get(`/v1/files/${encodeURIComponent(fileKey)}/nodes?ids=${encodeURIComponent(nodeId)}`, ms);
      if (!r.ok) return r;
      const doc = nodeFrom(r.value, nodeId);
      return doc ? { ok: true, value: doc } : { ok: false, code: "not_found", status: 200 };
    },
    async images(fileKey, ids, ms, scale = 2, format = "png") {
      const r = await get(
        `/v1/images/${encodeURIComponent(fileKey)}?ids=${encodeURIComponent(ids.join(","))}&format=${format}&scale=${scale}`,
        ms,
      );
      if (!r.ok) return r;
      const map = isObj(r.value) && isObj(r.value.images) ? r.value.images : null;
      const out: Record<string, string | null> = {};
      for (const id of ids) {
        const url = map && Object.hasOwn(map, id) ? map[id] : undefined;
        if (url === null) {
          out[id] = null;
          continue;
        }
        if (typeof url !== "string" || !imageHostAllowed(url)) return { ok: false, code: "invalid", status: 200 };
        out[id] = url;
      }
      return { ok: true, value: out };
    },
  };
}
