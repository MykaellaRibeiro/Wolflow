// B11: links rastreados nos envios de grupo (disparo e campanha), trocados no envio pelo send.ts. Até MAX_LINKS links
// http/https do texto (ou da legenda), na ordem, viram <base>/<código>; os códigos vêm da register_wa_links (1 por link
// do envio, só da tentativa dona; repetir devolve os mesmos), que congela o destino com a UTM da B16/B16b. A enquete não
// muda. Qualquer falha (base inválida, RPC ausente, erro ou resposta fora do formato) manda o texto original e o log
// guarda só o código: nunca o link, o texto, telefone, JID ou nome. O banco guarda o texto como foi escrito. B11b: antes
// de registrar, o texto com os links trocados passa pelo teto da parte (fits, do send.ts); se não couber, sai o original.
// B11h (dona e tech lead, 13/11; revê a B11g, que mandava o link direto com a UTM): a base é a rota /l/ do front
// (secret MW_LINK_BASE_URL, padrão https://wolflowv1.lovable.app/l/), lida a cada envio: vale também para mensagens já
// agendadas. A página do front chama a mw-link em modo JSON, que grava o clique e devolve o destino.
// B39 (dona, 22/11; substitui o slug do domínio da B11i): o link é <base>/l/<slug da empresa>/<nome do link>, com o
// caminho que a register_wa_links_named devolve (um nome por link da mensagem, o mesmo em todos os grupos; a UTM fica só
// no destino). A base pública vem de MW_PUBLIC_BASE_URL (https, sem / no fim), lida a cada envio; sem ela, o
// MW_LINK_BASE_URL da B11h (que já termina em /l/) ou o padrão. B11b: o teto da parte é conferido antes (com o caminho
// mais curto possível, sem registrar) e depois, com o caminho de verdade; se não couber, sai o original.
export const MAX_LINKS = 5;
export const MAX_URL = 2048;
export const DEFAULT_LINK_BASE = "https://wolflowv1.lovable.app/l/";
const URL_RE = /https?:\/\/[^\s<>"'`]+/gi;
const CODE_RE = /^[A-Za-z0-9]{10}$/;
// B39: <slug da empresa>/<nome do link>, cada um em minúsculas, dígitos e hífen, até 40
const PART = "[a-z0-9]+(?:-[a-z0-9]+)*";
const PATH_RE = new RegExp(`^${PART}/${PART}$`);
const SHORTEST_PATH = "a/a";
const CLOSERS: Record<string, string> = { ")": "(", "]": "[", "}": "{" };

export type Found = { url: string; start: number; end: number };
type LinkIO = {
  rpc(fn: string, args: Record<string, unknown>): Promise<unknown>;
  log(level: "log" | "warn" | "error", entry: Record<string, unknown>): void;
};

// links http/https do texto, na ordem, até MAX_LINKS; pontuação do fim (e fecha-parêntese sem o abre) fica fora
export function findLinks(text: string): Found[] {
  const out: Found[] = [];
  for (const m of text.matchAll(URL_RE)) {
    if (out.length >= MAX_LINKS) break;
    let url = m[0];
    while (url.length > 0) {
      const last = url[url.length - 1];
      if (".,;:!?".includes(last)) url = url.slice(0, -1);
      else if (CLOSERS[last] && count(url, CLOSERS[last]) < count(url, last)) url = url.slice(0, -1);
      else break;
    }
    if (url.length > MAX_URL || !validUrl(url)) continue;
    out.push({ url, start: m.index ?? 0, end: (m.index ?? 0) + url.length });
  }
  return out;
}

// troca cada trecho achado pelo endereço rastreado do seu caminho (o resto do texto fica igual)
export function replaceLinks(text: string, found: Found[], paths: string[], base: string): string {
  let out = "";
  let at = 0;
  found.forEach((f, i) => {
    out += text.slice(at, f.start) + base + paths[i];
    at = f.end;
  });
  return out + text.slice(at);
}

// base dos links rastreados (B11h): o valor de MW_LINK_BASE_URL, ou o padrão se vazio; só https canônico, com o caminho
// terminando em "/", sem usuário, query nem #; inválida: null (não rastreia, sai o texto original)
export function linkBase(raw: string | undefined): string | null {
  const value = raw === undefined || raw.trim() === "" ? DEFAULT_LINK_BASE : raw.trim();
  try {
    const u = new URL(value);
    if (u.protocol !== "https:" || !u.pathname.endsWith("/") || u.search || u.hash || u.username || u.password) return null;
    return u.href === value ? value : null;
  } catch {
    return null;
  }
}

// B39: a base pública (MW_PUBLIC_BASE_URL): https canônico, sem usuário, query, # nem / no fim; inválida: null
export function publicBase(raw: string): string | null {
  const value = raw.trim();
  try {
    const u = new URL(value);
    if (u.protocol !== "https:" || u.search || u.hash || u.username || u.password) return null;
    const base = u.href.replace(/\/$/, "");
    return base === value.replace(/\/$/, "") ? base : null;
  } catch {
    return null;
  }
}

// o começo do link (termina em /l/), lido a cada envio (nunca guardado no módulo): MW_PUBLIC_BASE_URL + "/l/"; sem
// ele, o MW_LINK_BASE_URL da B11h ou o padrão
export function envLinkBase(): string | null {
  try {
    const pub = Deno.env.get("MW_PUBLIC_BASE_URL") ?? "";
    if (pub.trim() !== "") {
      const base = publicBase(pub);
      return base ? `${base}/l/` : null;
    }
    return linkBase(Deno.env.get("MW_LINK_BASE_URL"));
  } catch {
    return null;
  }
}

// o texto com os links rastreados; em qualquer falha, o texto original (o envio nunca trava por causa do rastreio)
export async function trackedText(
  io: LinkIO,
  text: string | null,
  sendId: number | null,
  token: string,
  base: string | null,
  logBase: Record<string, unknown>,
  fits: (tracked: string) => boolean = () => true,
): Promise<string | null> {
  if (!text || sendId === null) return text;
  const found = findLinks(text);
  if (found.length === 0) return text;
  const skip = (codigo: string) => {
    io.log("warn", { msg: "mw-wa-worker: links não rastreados", ...logBase, links: found.length, codigo });
    return text;
  };
  if (!base) return skip("sem_base");
  // B11b: nem com o caminho mais curto cabe no teto da parte: sem registrar
  if (!fits(replaceLinks(text, found, found.map(() => SHORTEST_PATH), base))) return skip("teto");
  let named: unknown;
  try {
    named = await io.rpc("register_wa_links_named", {
      p_send_id: sendId,
      p_attempt_token: token,
      p_urls: found.map((f) => f.url),
    });
  } catch (err) {
    return skip(codeOf(err));
  }
  const paths = Array.isArray(named) && named.length === found.length
    ? named.map((n) => {
      const r = typeof n === "object" && n !== null ? n as Record<string, unknown> : {};
      return typeof r.code === "string" && CODE_RE.test(r.code) && typeof r.caminho === "string" &&
          PATH_RE.test(r.caminho) && r.caminho.split("/").every((x) => x.length <= 40)
        ? r.caminho
        : null;
    })
    : [];
  if (paths.length === 0 || paths.some((p) => p === null)) return skip("resposta");
  const tracked = replaceLinks(text, found, paths as string[], base);
  return fits(tracked) ? tracked : skip("teto");
}

function validUrl(raw: string): boolean {
  try {
    const u = new URL(raw);
    return (u.protocol === "http:" || u.protocol === "https:") && u.hostname !== "";
  } catch {
    return false;
  }
}

function count(s: string, ch: string): number {
  return s.split(ch).length - 1;
}

// só o código do StepError do worker (letras, dígitos e _); qualquer outra coisa vira "desconhecido"
function codeOf(err: unknown): string {
  const c = typeof err === "object" && err !== null ? (err as Record<string, unknown>).codigo : undefined;
  return typeof c === "string" && /^[A-Za-z0-9_]{1,40}$/.test(c) ? c : "desconhecido";
}
