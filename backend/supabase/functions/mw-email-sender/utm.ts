// B16: UTM automática nos links do e-mail, com as mesmas regras do manywolf.utm_apply (20270122120000): link com
// qualquer utm_* (sem diferenciar caixa) não muda; só http/https; entra no fim da query, antes do #; acima de 2048
// caracteres sai o original; nunca em /functions/v1/, nos nossos (front e Edge de descadastro, "own"), nos hosts
// pulados (WhatsApp e encurtadores) nem nos que a UTM pedir (skip_hosts: o domínio de rastreio). utm_content é
// link-<posição> na ordem dos links da parte (HTML ou texto), salvo quando a campanha fixou outro. B16b: com o código da
// campanha (id, e-<8 hex do id> no e-mail, congelado no snapshot), utm_id=<id> depois do utm_content, como o utm_apply
// (20270128120000); o acréscimo conta no teto de 2048.
export type Utm = {
  source: string;
  medium: string;
  campaign: string;
  content: string | null;
  skipHosts: string[];
  id?: string;
};

const SKIP_HOSTS = ["wa.me", "chat.whatsapp.com", "api.whatsapp.com", "bit.ly", "tinyurl.com", "linktr.ee", "t.co",
  "ow.ly", "buff.ly", "is.gd", "cutt.ly", "rebrand.ly", "shorturl.at", "encurtador.com.br"];
const SLUG_RE = /^[a-z0-9._-]{1,100}$/;
// B16b: e (e-mail), w (campanha do WhatsApp), d (disparo avulso) e os 8 primeiros hex do id
const ID_RE = /^[edw]-[0-9a-f]{8}$/;
const HOST_RE = /^[a-z0-9.-]{1,253}$/;
const MAX_URL = 2048;
const HAS_UTM = /[?&;#]utm_/i;
const HTTP_RE = /^https?:\/\/[^\s/?#]+/i;
const HOST_OF = /^[A-Za-z]+:\/\/(?:[^/?#@]*@)?([^/?#:]+)/;
const PATH_OF = /^[A-Za-z]+:\/\/[^/?#]+(\/[^?#]*)/;
// <a ... href="..."> ou href='...'
const HREF_RE = /(<a\b[^>]*?\shref\s*=\s*)(["'])([^"']*)\2/gi;
const URL_RE = /https?:\/\/[^\s<>"'`]+/gi;
const CLOSERS: Record<string, string> = { ")": "(", "]": "[", "}": "{" };

// utm do payload do claim: ausente ou null = sem UTM; fora do contrato = undefined (o lote é recusado)
export function parseUtm(v: unknown): Utm | null | undefined {
  if (v === undefined || v === null) return null;
  if (typeof v !== "object" || Array.isArray(v)) return undefined;
  const o = v as Record<string, unknown>;
  const slug = (x: unknown) => typeof x === "string" && SLUG_RE.test(x);
  if (!slug(o.source) || !slug(o.medium) || !slug(o.campaign)) return undefined;
  const content = o.content === undefined || o.content === null ? null : slug(o.content) ? o.content as string : undefined;
  if (content === undefined) return undefined;
  const hosts = o.skip_hosts === undefined || o.skip_hosts === null ? [] : o.skip_hosts;
  if (!Array.isArray(hosts) || !hosts.every((h) => typeof h === "string" && HOST_RE.test(h.toLowerCase()))) return undefined;
  if (o.id !== undefined && o.id !== null && (typeof o.id !== "string" || !ID_RE.test(o.id))) return undefined;
  return {
    source: o.source as string,
    medium: o.medium as string,
    campaign: o.campaign as string,
    content,
    skipHosts: (hosts as string[]).map((h) => h.toLowerCase()),
    ...(typeof o.id === "string" ? { id: o.id } : {}),
  };
}

// a URL com a UTM; sep é o separador da query ("&" no texto, "&amp;" dentro de atributo HTML)
export function utmUrl(url: string, utm: Utm, position: number, own: string[], sep = "&"): string {
  if (!HTTP_RE.test(url) || HAS_UTM.test(url)) return url;
  if (own.some((o) => o !== "" && (url === o || url.startsWith(`${o}/`) || url.startsWith(`${o}?`)))) return url;
  const host = HOST_OF.exec(url)?.[1]?.toLowerCase();
  if (!host || [...SKIP_HOSTS, ...utm.skipHosts].some((s) => host === s || host.endsWith(`.${s}`))) return url;
  if ((PATH_OF.exec(url)?.[1] ?? "").startsWith("/functions/v1/")) return url;
  const i = url.indexOf("#");
  const base = i >= 0 ? url.slice(0, i) : url;
  const frag = i >= 0 ? url.slice(i) : "";
  const q = [`utm_source=${utm.source}`, `utm_medium=${utm.medium}`, `utm_campaign=${utm.campaign}`,
    `utm_content=${utm.content ?? `link-${position}`}`, ...(utm.id ? [`utm_id=${utm.id}`] : [])].join(sep);
  const join = !base.includes("?") ? "?" : base.endsWith("?") || base.endsWith("&") || base.endsWith("&amp;") ? "" : sep;
  const out = `${base}${join}${q}${frag}`;
  return out.replaceAll("&amp;", "&").length > MAX_URL ? url : out;
}

// os href http/https dos <a> do HTML, numerados na ordem (link-1, link-2, ...)
export function utmHtml(html: string, utm: Utm, own: string[]): string {
  let n = 0;
  return html.replace(HREF_RE, (all, head: string, quote: string, value: string) => {
    if (!HTTP_RE.test(value)) return all;
    n++;
    return `${head}${quote}${utmUrl(value, utm, n, own, "&amp;")}${quote}`;
  });
}

// os links da parte texto, numerados na ordem; a pontuação do fim (e o fecha-parêntese sem o abre) fica fora
export function utmText(text: string, utm: Utm, own: string[]): string {
  let n = 0;
  return text.replace(URL_RE, (raw: string) => {
    let url = raw;
    while (url.length > 0) {
      const last = url[url.length - 1];
      if (".,;:!?".includes(last)) url = url.slice(0, -1);
      else if (CLOSERS[last] && url.split(CLOSERS[last]).length < url.split(last).length) url = url.slice(0, -1);
      else break;
    }
    if (url === "") return raw;
    n++;
    return utmUrl(url, utm, n, own) + raw.slice(url.length);
  });
}

// teto do acréscimo da UTM em bytes num e-mail: cada link http/https das duas partes ganha no máximo a query inteira
// com "&amp;" (o valor do content fixado ou link-<até 4 dígitos>)
export function utmExtraBytes(html: string, text: string, utm: Utm): number {
  const links = (html.match(/https?:\/\//gi)?.length ?? 0) + (text.match(/https?:\/\//gi)?.length ?? 0);
  const q = `?utm_source=${utm.source}&amp;utm_medium=${utm.medium}&amp;utm_campaign=${utm.campaign}` +
    `&amp;utm_content=${utm.content ?? "link-9999"}${utm.id ? `&amp;utm_id=${utm.id}` : ""}`;
  return links * new TextEncoder().encode(q).length;
}
