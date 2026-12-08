// Redirecionamento dos links rastreados dos envios de grupo (B11), com o banco injetado para teste. Público (deploy com
// --no-verify-jwt): GET ou HEAD em /mw-link/<código de 10 letras e dígitos>. Código fora do formato: 404 sem chamar o
// banco. open_wa_link grava o clique (pessoa ou robô) e devolve o destino gravado; o redirecionamento (302, sem cache)
// vai SEMPRE para esse destino, nunca para parâmetro da URL, e só se for http ou https (javascript:, data: e outros dão
// 404). Robô não conta como pessoa: HEAD, user-agent sem "Mozilla/", ou com bot, preview, WhatsApp ou
// facebookexternalhit. Nenhum IP ou user-agent é guardado; o log só tem o resultado, se foi robô e o código do erro:
// nunca o link, o user-agent ou o código do link.
// B19a: código de 12 é o link de entrada de um grupo automático (open_wa_entry_link: grava o clique, roda a virada e
// devolve o convite do grupo da vez). Só redireciona para https://chat.whatsapp.com/<convite>; cheio e indisponível têm
// texto próprio. O convite nunca vai para o log.
// B11h (dona e tech lead, 13/11): modo JSON para a rota /l/:code do front, que o link da mensagem abre. POST em /mw-link
// com {"code": "<10 letras e dígitos>"} (corpo até 1 KB): a mesma open_wa_link (o clique gravado pelos mesmos critérios
// de robô e o mesmo teto por bloco de 15 min) e 200 {"url": destino}; nada além do url. Código fora do formato,
// inexistente ou de link de entrada (12): 404 {}. Só com Origin permitida (deps.origins: o front publicado, o preview do
// Lovable e a origem do MW_LINK_BASE_URL); sem ela, 403 sem chamar o banco. OPTIONS responde o preflight. O GET com 302
// continua igual para os links já enviados.
// B11h2 (auditoria de 14/11): o destino sai sempre normalizado por new URL(destino).href (no location do 302 e no url do
// JSON): acento, espaço ou quebra de linha gravados no destino viram %XX em vez de derrubar a resposta; o corpo do POST é
// lido pelo reader até 1 KB em bytes e o resto não é lido (413).
// B39 (dona, 22/11): os links públicos com nome legível. O modo JSON aceita também { tipo: "l", loja, nome } (o link da
// loja: open_wa_link_by_name, o clique pelos mesmos critérios de robô e o destino com a UTM, só aqui; o nome também pode
// ser o código de 10 do link da B11i) e { tipo: "g", loja, nome } (a entrada no grupo automático: open_wa_entry_by_name;
// 200 só com o convite em https://chat.whatsapp.com, cheio e indisponível 503 com o texto do GET); loja e nome fora do
// formato: 404 {} sem chamar o banco. { acao: "base" }: a base pública de agora (MW_PUBLIC_BASE_URL), para a tela montar
// os links /g/ e /r/. As origens permitidas são lidas a cada pedido (trocar o secret vale sem deploy). O log não leva
// loja, nome, convite nem destino.
// B42 (auditoria W087): o IP vira um hash com sal (deps.ipHash; nunca o IP puro) e public_link_guard decide, antes de
// abrir: mais de 30 links não encontrados do IP em 10 min respondem 429; o mesmo IP no mesmo link no mesmo bloco de 15
// min conta como robô (não soma human_clicks, então o clique repetido não enche o grupo do rodízio). Link não
// encontrado grava 1 miss do IP. A guarda que falha não derruba o link (segue sem ela). W090: no link antigo da B11i
// (/l/<slug do domínio>/<código de 10>) o slug vale como era (com "--"), sem a regra nova de nome.
export type EntryResult = { result: "redirect"; url: string } | { result: "full" | "unavailable" | "not_found" };
export type Deps = {
  // destino gravado do código, depois de gravar o clique; null se o código não existe
  open(code: string, bot: boolean): Promise<string | null>;
  openEntry?(code: string, bot: boolean): Promise<EntryResult | null>;
  log(entry: Record<string, unknown>): void;
  // B11h: origens que podem chamar o modo JSON (comparação exata); B39: ou a função que as lê a cada pedido
  origins?: string[] | (() => string[]);
  // B39: os links públicos pelo nome (a empresa pelo slug atual ou antigo) e a base pública
  openNamed?(slug: string, name: string, bot: boolean): Promise<string | null>;
  openEntryNamed?(slug: string, name: string, bot: boolean): Promise<EntryResult | null>;
  base?(): string | null;
  // B42: o hash com sal do IP de quem abre (null sem IP); a guarda (blocked: 429; repeat: conta como robô; sem chave,
  // só o blocked) e o miss do link não encontrado
  ipHash?(req: Request): Promise<string | null>;
  guard?(ipHash: string, key: string | null): Promise<{ blocked: boolean; repeat: boolean }>;
  miss?(ipHash: string): Promise<void>;
};

const CODE_RE = /^[A-Za-z0-9]{10}$/;
const ENTRY_RE = /^[A-Za-z0-9]{12}$/;
const INVITE_URL_RE = /^https:\/\/chat\.whatsapp\.com\/[A-Za-z0-9]{16,32}$/;
const FULL_TEXT = "Este grupo está cheio. Tente de novo em alguns minutos.";
const UNAVAILABLE_TEXT = "Link indisponível agora. Tente de novo em instantes.";
const BOT_RE = /bot|preview|whatsapp|facebookexternalhit/i;
const TEXT_HEADERS = { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" };
const MAX_JSON_BODY = 1024;
// B39: slug e nome dos links públicos (minúsculas, dígitos e hífen, até 40)
const NAME_RE = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const isName = (v: unknown): v is string => typeof v === "string" && v.length <= 40 && NAME_RE.test(v);
// B42 (W090): o slug do domínio da B11i como era: minúsculas, dígitos e hífen (também "--"), sem hífen nas pontas
const LEGACY_SLUG_RE = /^[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?$/;
const isLegacySlug = (v: unknown): v is string => typeof v === "string" && LEGACY_SLUG_RE.test(v);
export const TOO_MANY_TEXT = "Muitas tentativas agora. Tente de novo em alguns minutos.";

type Guard = { ip: string | null; blocked: boolean; repeat: boolean };
// B42: a guarda antes de abrir; erro nela segue sem ela (o link não cai)
async function guardFor(deps: Deps, req: Request, key: string, bot: boolean): Promise<Guard> {
  let ip: string | null = null;
  try {
    ip = deps.ipHash ? await deps.ipHash(req) : null;
  } catch {
    ip = null;
  }
  if (!ip || !deps.guard) return { ip, blocked: false, repeat: false };
  try {
    const g = await deps.guard(ip, bot ? null : key);
    return { ip, blocked: g?.blocked === true, repeat: g?.repeat === true };
  } catch (err) {
    deps.log({ msg: "mw-link: erro", etapa: "guarda", codigo: errorCode(err) });
    return { ip, blocked: false, repeat: false };
  }
}

async function noteMiss(deps: Deps, g: Guard): Promise<void> {
  if (!g.ip || !deps.miss) return;
  try {
    await deps.miss(g.ip);
  } catch (err) {
    deps.log({ msg: "mw-link: erro", etapa: "miss", codigo: errorCode(err) });
  }
}

// B39: a base pública: MW_PUBLIC_BASE_URL; sem ela, o MW_LINK_BASE_URL da B11h sem o /l/ do fim; sem nenhum, o padrão.
// Só https canônico, sem usuário, query nem #; o / do fim sai. Inválida: null
export const DEFAULT_PUBLIC_BASE = "https://wolflowv1.lovable.app";
export function publicBase(pub: string | undefined, link: string | undefined): string | null {
  const raw = (pub ?? "").trim() !== "" ? (pub as string).trim()
    : (link ?? "").trim() !== "" ? (link as string).trim().replace(/\/l\/$/, "/")
    : DEFAULT_PUBLIC_BASE;
  try {
    const u = new URL(raw);
    if (u.protocol !== "https:" || u.search || u.hash || u.username || u.password) return null;
    const base = u.href.replace(/\/$/, "");
    return base === raw.replace(/\/$/, "") ? base : null;
  } catch {
    return null;
  }
}

export function isBot(req: Request): boolean {
  const ua = req.headers.get("user-agent") ?? "";
  return req.method === "HEAD" || !ua.includes("Mozilla/") || BOT_RE.test(ua);
}

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    if (req.method === "OPTIONS" || req.method === "POST") return await jsonMode(deps, req);
    if (req.method !== "GET" && req.method !== "HEAD") return page(405, "Método não permitido.");
    const parts = new URL(req.url).pathname.split("/").filter(Boolean);
    const at = parts.lastIndexOf("mw-link");
    const code = at >= 0 && at === parts.length - 2 ? parts[at + 1] : "";
    if (ENTRY_RE.test(code) && deps.openEntry) {
      const g = await guardFor(deps, req, `e:${code}`, isBot(req));
      if (g.blocked) return page(429, TOO_MANY_TEXT);
      const res = await entry(deps, code, isBot(req) || g.repeat);
      if (res.status === 404) await noteMiss(deps, g);
      return res;
    }
    if (!CODE_RE.test(code)) return page(404, "Link não encontrado.");
    const g = await guardFor(deps, req, `c:${code}`, isBot(req));
    if (g.blocked) return page(429, TOO_MANY_TEXT);
    const bot = isBot(req) || g.repeat;
    let target: string | null;
    try {
      target = await deps.open(code, bot);
    } catch (err) {
      deps.log({ msg: "mw-link: erro", resultado: "erro", robo: bot, codigo: errorCode(err) });
      return page(503, "Link indisponível agora. Tente de novo em instantes.");
    }
    const href = target ? httpHref(target) : null;
    if (!href) {
      deps.log({ msg: "mw-link: aberto", resultado: "nao_encontrado", robo: bot });
      await noteMiss(deps, g);
      return page(404, "Link não encontrado.");
    }
    deps.log({ msg: "mw-link: aberto", resultado: "redirecionado", robo: bot });
    return new Response(null, {
      status: 302,
      headers: { location: href, "cache-control": "no-store", "referrer-policy": "no-referrer" },
    });
  };
}

async function entry(deps: Deps, code: string, bot: boolean): Promise<Response> {
  let res: EntryResult | null;
  try {
    res = await (deps.openEntry as NonNullable<Deps["openEntry"]>)(code, bot);
  } catch (err) {
    deps.log({ msg: "mw-link: erro", tipo: "entrada", resultado: "erro", robo: bot, codigo: errorCode(err) });
    return page(503, UNAVAILABLE_TEXT);
  }
  if (res?.result === "redirect" && INVITE_URL_RE.test(res.url)) {
    deps.log({ msg: "mw-link: aberto", tipo: "entrada", resultado: "redirecionado", robo: bot });
    return new Response(null, {
      status: 302,
      headers: { location: res.url, "cache-control": "no-store", "referrer-policy": "no-referrer" },
    });
  }
  const resultado = res?.result === "full" ? "cheio" : res?.result === "unavailable" ? "indisponivel" : "nao_encontrado";
  deps.log({ msg: "mw-link: aberto", tipo: "entrada", resultado, robo: bot });
  if (resultado === "cheio") return page(503, FULL_TEXT);
  if (resultado === "indisponivel") return page(503, UNAVAILABLE_TEXT);
  return page(404, "Link não encontrado.");
}

// B11h: o modo JSON da rota /l/:code do front
async function jsonMode(deps: Deps, req: Request): Promise<Response> {
  const origin = req.headers.get("origin") ?? "";
  const origins = typeof deps.origins === "function" ? deps.origins() : deps.origins ?? [];
  const allowed = origin !== "" && origins.includes(origin);
  const cors: Record<string, string> = allowed
    ? { "access-control-allow-origin": origin, "vary": "Origin" }
    : { "vary": "Origin" };
  const json = (status: number, body: Record<string, string | null>) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...cors, "content-type": "application/json; charset=utf-8", "cache-control": "no-store",
        "referrer-policy": "no-referrer" },
    });
  if (req.method === "OPTIONS") {
    if (!allowed) return new Response(null, { status: 403, headers: cors });
    return new Response(null, {
      status: 204,
      headers: { ...cors, "access-control-allow-methods": "POST", "access-control-allow-headers": "content-type",
        "access-control-max-age": "600" },
    });
  }
  if (!allowed) {
    deps.log({ msg: "mw-link: json", resultado: "origem_recusada" });
    return json(403, {});
  }
  const parts = new URL(req.url).pathname.split("/").filter(Boolean);
  if (parts[parts.length - 1] !== "mw-link") return json(404, {});
  let code = "";
  let body: Record<string, unknown> | null = null;
  try {
    if (Number(req.headers.get("content-length") ?? "0") > MAX_JSON_BODY) return json(413, {});
    const raw = await readCapped(req, MAX_JSON_BODY);
    if (raw === null) return json(413, {});
    const parsed = JSON.parse(raw) as unknown;
    body = typeof parsed === "object" && parsed !== null && !Array.isArray(parsed) ? parsed as Record<string, unknown> : null;
    code = typeof body?.code === "string" ? body.code : "";
  } catch {
    return json(400, {});
  }
  // B39: a base pública de agora (a tela monta os links /g/ e /r/ com ela)
  if (body?.acao === "base") {
    const base = deps.base?.() ?? null;
    return base ? json(200, { base }) : json(503, {});
  }
  if (body?.tipo === "l" || body?.tipo === "g") {
    const tipo = body.tipo;
    const loja = body.loja;
    const nome = body.nome;
    const legacy = tipo === "l" && typeof nome === "string" && CODE_RE.test(nome);
    // W090: no link antigo (nome = código de 10) o slug vale como era
    if (!(isName(loja) || (legacy && isLegacySlug(loja))) || !(isName(nome) || legacy)) return json(404, {});
    const g = await guardFor(deps, req, `${tipo}:${loja}/${nome}`, isBot(req));
    if (g.blocked) return json(429, { erro: TOO_MANY_TEXT });
    const bot = isBot(req) || g.repeat;
    try {
      if (tipo === "l") {
        const href = deps.openNamed ? httpHref((await deps.openNamed(loja, nome as string, bot)) ?? "") : null;
        deps.log({ msg: "mw-link: aberto", modo: "json", tipo, resultado: href ? "devolvido" : "nao_encontrado", robo: bot });
        if (!href) await noteMiss(deps, g);
        return href ? json(200, { url: href }) : json(404, {});
      }
      const res = deps.openEntryNamed ? await deps.openEntryNamed(loja, nome as string, bot) : null;
      const resultado = res?.result === "redirect" && INVITE_URL_RE.test(res.url) ? "redirecionado"
        : res?.result === "full" ? "cheio" : res?.result === "unavailable" ? "indisponivel" : "nao_encontrado";
      deps.log({ msg: "mw-link: aberto", modo: "json", tipo, resultado, robo: bot });
      if (resultado === "redirecionado") return json(200, { url: (res as { url: string }).url });
      if (resultado === "cheio") return json(503, { erro: FULL_TEXT });
      if (resultado === "indisponivel") return json(503, { erro: UNAVAILABLE_TEXT });
      await noteMiss(deps, g);
      return json(404, {});
    } catch (err) {
      deps.log({ msg: "mw-link: erro", modo: "json", tipo, resultado: "erro", robo: bot, codigo: errorCode(err) });
      return json(503, {});
    }
  }
  if (!CODE_RE.test(code)) return json(404, {});
  const g = await guardFor(deps, req, `c:${code}`, isBot(req));
  if (g.blocked) return json(429, { erro: TOO_MANY_TEXT });
  const bot = isBot(req) || g.repeat;
  let target: string | null;
  try {
    target = await deps.open(code, bot);
  } catch (err) {
    deps.log({ msg: "mw-link: erro", modo: "json", resultado: "erro", robo: bot, codigo: errorCode(err) });
    return json(503, {});
  }
  const href = target ? httpHref(target) : null;
  if (!href) {
    deps.log({ msg: "mw-link: aberto", modo: "json", resultado: "nao_encontrado", robo: bot });
    await noteMiss(deps, g);
    return json(404, {});
  }
  deps.log({ msg: "mw-link: aberto", modo: "json", resultado: "devolvido", robo: bot });
  return json(200, { url: href });
}

// o destino normalizado (new URL().href) se for http ou https com host; senão null
function httpHref(raw: string): string | null {
  try {
    const u = new URL(raw);
    return (u.protocol === "http:" || u.protocol === "https:") && u.hostname !== "" ? u.href : null;
  } catch {
    return null;
  }
}

// B11h2: o corpo até max bytes, lido aos pedaços; passou do teto, para de ler e devolve null
async function readCapped(req: Request, max: number): Promise<string | null> {
  if (req.body === null) return "";
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(size);
  let at = 0;
  for (const c of chunks) {
    bytes.set(c, at);
    at += c.byteLength;
  }
  return new TextDecoder().decode(bytes);
}

function page(status: number, text: string): Response {
  return new Response(text, { status, headers: TEXT_HEADERS });
}

// código do erro por lista (SQLSTATE ou PostgREST, AbortError ou TimeoutError); nunca a mensagem
function errorCode(err: unknown): string {
  const o = typeof err === "object" && err !== null ? err as Record<string, unknown> : {};
  const code = typeof o.code === "string" ? o.code : "";
  if (/^[0-9A-Z]{5}$/.test(code) || /^PGRST[0-9]{3}$/.test(code)) return code;
  const name = typeof o.name === "string" ? o.name : "";
  return name === "AbortError" || name === "TimeoutError" ? name : "desconhecido";
}
