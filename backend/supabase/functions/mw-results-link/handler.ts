// B22: resultados de uma campanha do WhatsApp para o cliente, por um link secreto (com o banco injetado para teste).
// Público (deploy com --no-verify-jwt): GET com o token em "Authorization: Bearer <token>" (a página pública do front
// guarda o token no fragmento do endereço, que não vai para servidor nenhum, e o manda só neste cabeçalho; assim ele
// não aparece em URL nem em log de acesso). A Edge calcula o sha256 do token e chama a wa_results_link_open com ele.
// - Token fora do formato, inexistente, vencido, desligado ou de campanha arquivada: o MESMO 404 (corpo e cabeçalhos).
// - Acima de 60 aberturas por minuto do mesmo link: 429 com Retry-After: 60 (o contador é do banco, por link).
// - Erro do banco: 503 genérico. Nunca 500.
// - Toda resposta: X-Robots-Tag: noindex, Referrer-Policy: no-referrer, Cache-Control: no-store e o CORS do _shared
//   (GET é método simples; o Authorization já está liberado).
// - O log só tem o resultado e o código do erro: nunca o token, o hash, a URL ou o corpo.
// - B22d: a foto do grupo vem do banco como foto_path (o objeto no bucket privado mw-group-pictures); aqui vira foto, a
//   URL assinada de curta duração (sign), e o caminho nunca sai. Sem foto, ou sem conseguir assinar, foto null (a
//   página mostra a inicial do nome); a assinatura que falha não derruba a página.
// - B39 (dona, 22/11): o link público /r/<slug>/<nome>-<código> manda "<slug>/<nome>-<código>" no mesmo cabeçalho; a
//   Edge calcula o sha256 do código (12, base62) e chama a wa_results_link_open_named, que só abre com a empresa, o
//   nome e o código certos (senão, o mesmo 404: não enumera). O código de 12 sozinho (o /resultados#<token> que a tela
//   de antes monta com o token novo) e o token de 43 de antes continuam pela wa_results_link_open.
// - B42 (auditoria W088): o link novo é /r/<slug>/<nome>#<código>: o código fica depois do # (não vai para servidor
//   nenhum, nem para o log de acesso do front). A página lê o código do fragmento e manda POST com o corpo JSON
//   { loja, nome, codigo } (até 1 MB pelo readJson; loja e nome como no caminho, código de 12 base62); a Edge chama a
//   mesma wa_results_link_open_named. O GET de antes (o cabeçalho com <slug>/<nome>-<código>, o código de 12 e o token
//   de 43) continua igual.
import { corsHeaders, errorInfo, isObj, json, readJson } from "../_shared/http.ts";

export type OpenResult = { status: "ok"; resultado: Record<string, unknown> } | { status: "limite" };
export type Deps = {
  // o resultado do link pelo sha256 do token; null = não encontrado (inexistente, vencido, desligado, arquivada)
  open(tokenHash: string): Promise<OpenResult | null>;
  // B39: o link público pelo slug da empresa, o nome e o sha256 do código; null = não encontrado
  openNamed?(slug: string, name: string, tokenHash: string): Promise<OpenResult | null>;
  // B22d: a URL assinada de cada objeto do bucket das fotos (o que não assinar fica de fora)
  sign(paths: string[]): Promise<Record<string, string>>;
  log(entry: Record<string, unknown>): void;
};

// o token de 43 (B22) ou o código de 12 (B39)
const TOKEN_RE = /^(?:[A-Za-z0-9_-]{43}|[A-Za-z0-9]{12})$/;
// B39: <slug>/<nome>-<código de 12>; slug e nome em minúsculas, dígitos e hífen, até 40
const PATH_RE = /^([a-z0-9]+(?:-[a-z0-9]+)*)\/([a-z0-9]+(?:-[a-z0-9]+)*)-([A-Za-z0-9]{12})$/;
// B42: loja e nome do corpo do POST e o código de 12
const NAME_RE = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const CODE_RE = /^[A-Za-z0-9]{12}$/;
export const NOT_FOUND = { erro: "Link não encontrado ou fora do prazo." };
export const LIMIT = { erro: "Muitos acessos agora. Tente de novo em 1 minuto." };
export const UNAVAILABLE = { erro: "Não foi possível carregar os resultados. Tente de novo." };
export const PRIVATE_HEADERS = {
  "X-Robots-Tag": "noindex",
  "Referrer-Policy": "no-referrer",
  "Cache-Control": "no-store",
};

export async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// a resposta do banco conferida: o que não é o contrato vira erro (503), nunca passa adiante
export function parseOpen(data: unknown): OpenResult | null {
  if (data === null || data === undefined) return null;
  if (!isObj(data)) throw new Error("resposta fora do contrato");
  if (data.status === "limite") return { status: "limite" };
  if (data.status === "ok" && isObj(data.resultado)) return { status: "ok", resultado: data.resultado };
  throw new Error("resposta fora do contrato");
}

// B22d: os caminhos das fotos (foto_path) em qualquer lugar do resultado
export function picturePaths(x: unknown, out: Set<string> = new Set()): Set<string> {
  if (Array.isArray(x)) for (const v of x) picturePaths(v, out);
  else if (isObj(x)) {
    for (const [k, v] of Object.entries(x)) {
      if (k === "foto_path") {
        if (typeof v === "string") out.add(v);
      } else picturePaths(v, out);
    }
  }
  return out;
}

// B22d: foto_path vira foto (a URL assinada, ou null); o caminho não sai
export function withPictures(x: unknown, urls: Record<string, string>): unknown {
  if (Array.isArray(x)) return x.map((v) => withPictures(v, urls));
  if (!isObj(x)) return x;
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(x)) {
    if (k === "foto_path") out.foto = typeof v === "string" ? urls[v] ?? null : null;
    else out[k] = withPictures(v, urls);
  }
  return out;
}

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const headers = { ...corsHeaders(req.headers.get("origin")), ...PRIVATE_HEADERS };
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers });
    if (req.method !== "GET" && req.method !== "POST") return json({ erro: "Método não permitido." }, 405, headers);
    // B42: POST { loja, nome, codigo } (o link novo com o código depois do #)
    let named: [string, string, string] | null = null;
    let token = "";
    if (req.method === "POST") {
      const body = await readJson(req);
      const v = body.status === 200 && isObj(body.value) ? body.value : null;
      if (
        v && typeof v.loja === "string" && v.loja.length <= 40 && NAME_RE.test(v.loja) && typeof v.nome === "string" &&
        v.nome.length <= 40 && NAME_RE.test(v.nome) && typeof v.codigo === "string" && CODE_RE.test(v.codigo)
      ) named = [v.loja, v.nome, v.codigo];
    } else {
      const auth = req.headers.get("authorization") ?? "";
      token = auth.startsWith("Bearer ") ? auth.slice(7) : "";
      const path = PATH_RE.exec(token);
      if (path && path[1].length <= 40 && path[2].length <= 40) named = [path[1], path[2], path[3]];
    }
    if ((named === null && (req.method === "POST" || !TOKEN_RE.test(token))) || (named && !deps.openNamed)) {
      deps.log({ msg: "mw-results-link", resultado: "nao_encontrado" });
      return json(NOT_FOUND, 404, headers);
    }
    let result: OpenResult | null;
    try {
      result = named
        ? await deps.openNamed!(named[0], named[1], await sha256Hex(named[2]))
        : await deps.open(await sha256Hex(token));
    } catch (err) {
      deps.log({ msg: "mw-results-link", resultado: "erro", ...errorInfo(err) });
      return json(UNAVAILABLE, 503, headers);
    }
    if (result === null) {
      deps.log({ msg: "mw-results-link", resultado: "nao_encontrado" });
      return json(NOT_FOUND, 404, headers);
    }
    if (result.status === "limite") {
      deps.log({ msg: "mw-results-link", resultado: "limite" });
      return json(LIMIT, 429, { ...headers, "Retry-After": "60" });
    }
    // B22d: as fotos dos grupos pela URL assinada
    const paths = [...picturePaths(result.resultado)];
    let urls: Record<string, string> = {};
    if (paths.length > 0) {
      try {
        urls = await deps.sign(paths);
      } catch (err) {
        deps.log({ msg: "mw-results-link", etapa: "foto", ...errorInfo(err) });
      }
    }
    deps.log({ msg: "mw-results-link", resultado: "ok", fotos: paths.length, assinadas: Object.keys(urls).length });
    return json({ resultado: withPictures(result.resultado, urls) }, 200, headers);
  };
}
