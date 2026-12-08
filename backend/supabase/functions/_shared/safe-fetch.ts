// Download de um link externo sem SSRF (B3.20b2; reusado pela B5.3d da pasta do e-mail): só https na porta 443, sem
// usuário e senha, host por nome DNS (IP literal recusado em qualquer forma), todos os endereços A e AAAA do nome
// públicos, redirecionamento manual (até 3, cada destino conferido de novo), prazo ABSOLUTO desde a entrada e teto de
// bytes. Nenhum cabeçalho do pedido original vai junto: só User-Agent e Accept fixos (sem cookie nem Authorization).
// Devolve os bytes ou um código de uma lista fechada; nunca a URL, o host ou a mensagem do erro (é o que pode ir para
// o log).
// Limitação conhecida (DNS rebinding): o fetch do Deno resolve o nome de novo ao conectar, e o nome pode passar a
// apontar para outro IP entre a conferência e a conexão. O fetch não aceita fixar o IP conferido (o Deno.createHttpClient
// não tem opção de resolução); fixar exigiria Deno.connect no IP + Deno.startTls com o nome e um cliente HTTP/1.1
// próprio.
// Auditoria 15/11 (e-mail): allowHost opcional, a lista de hosts de quem chama, conferida no 1º endereço e em cada
// redirecionamento (fora dela: blocked_host, sem resolver o nome nem conectar). Sem allowHost, nada muda.
// Leitura do corpo sem Promise.race por leitura (como o readJson do _shared/http.ts): o timer só marca o prazo, aborta o
// fetch e dispara o cancel do leitor sem esperar por ele.

export type SafeFetchCode =
  | "invalid_url"
  | "blocked_host"
  | "dns_failed"
  | "too_many_redirects"
  | "timeout"
  | "too_large"
  | "http_error"
  | "network_error";
export type SafeFetchResult =
  | { ok: true; status: number; contentType: string | null; bytes: Uint8Array<ArrayBuffer> }
  | { ok: false; codigo: SafeFetchCode };
// todos os endereços (A e AAAA) do nome; lista vazia = nome sem endereço
export type Resolver = (hostname: string, signal: AbortSignal) => Promise<string[]>;
export type SafeFetchOptions = {
  // teto de bytes do corpo (padrão 25.000.000)
  maxBytes?: number;
  // prazo absoluto desde a entrada, para DNS, conexões, redirecionamentos e o corpo inteiro (padrão 15 s)
  deadlineMs?: number;
  // auditoria 15/11: só estes hosts (o nome já em minúsculas, sem o ponto final), também nos redirecionamentos
  allowHost?: (hostname: string) => boolean;
  // injetáveis para os testes
  resolve?: Resolver;
  fetch?: typeof fetch;
};

const USER_AGENT = "WolFlow-Import/1.0";
const MAX_REDIRECTS = 3;
const MAX_URL_LENGTH = 2048;
const REDIRECT_STATUS = new Set([301, 302, 303, 307, 308]);

export async function safeFetch(rawUrl: string, options: SafeFetchOptions = {}): Promise<SafeFetchResult> {
  const maxBytes = options.maxBytes ?? 25_000_000;
  const resolve = options.resolve ?? resolveWithDeno;
  const fetchFn = options.fetch ?? fetch;
  const controller = new AbortController();
  let expired = false;
  let reader: ReadableStreamDefaultReader<Uint8Array> | null = null;
  const timer = setTimeout(() => {
    expired = true;
    controller.abort();
    if (reader) cancelWithoutWaiting(reader);
  }, options.deadlineMs ?? 15_000);
  const no = (codigo: SafeFetchCode): SafeFetchResult => ({ ok: false, codigo });
  try {
    let current = rawUrl;
    for (let redirects = 0;; redirects++) {
      const target = parseTarget(current);
      if (!target.ok) return no(target.codigo);
      if (options.allowHost && !options.allowHost(target.hostname)) return no("blocked_host");
      let addresses: string[];
      try {
        addresses = await resolve(target.hostname, controller.signal);
      } catch {
        return no(expired ? "timeout" : "dns_failed");
      }
      if (expired) return no("timeout");
      if (addresses.length === 0) return no("dns_failed");
      if (addresses.some(isBlockedAddress)) return no("blocked_host");

      let res: Response;
      try {
        res = await fetchFn(target.href, {
          method: "GET",
          redirect: "manual",
          headers: { "user-agent": USER_AGENT, accept: "*/*" },
          signal: controller.signal,
        });
      } catch {
        return no(expired ? "timeout" : "network_error");
      }
      if (expired) {
        discard(res);
        return no("timeout");
      }
      if (REDIRECT_STATUS.has(res.status)) {
        discard(res);
        const location = res.headers.get("location");
        if (!location) return no("http_error");
        if (redirects >= MAX_REDIRECTS) return no("too_many_redirects");
        try {
          current = new URL(location, target.href).href;
        } catch {
          return no("invalid_url");
        }
        continue;
      }
      if (res.status < 200 || res.status > 299) {
        discard(res);
        return no("http_error");
      }
      const declared = Number(res.headers.get("content-length"));
      if (res.headers.has("content-length") && Number.isFinite(declared) && declared > maxBytes) {
        discard(res);
        return no("too_large");
      }
      const chunks: Uint8Array[] = [];
      let size = 0;
      if (res.body) {
        reader = res.body.getReader();
        if (expired) {
          cancelWithoutWaiting(reader);
          return no("timeout");
        }
        try {
          while (true) {
            const { done, value } = await reader.read();
            if (expired) return no("timeout");
            if (done) break;
            size += value.byteLength;
            if (size > maxBytes) {
              cancelWithoutWaiting(reader);
              return no("too_large");
            }
            chunks.push(value);
          }
        } catch {
          return no(expired ? "timeout" : "network_error");
        }
      }
      const bytes = new Uint8Array(size);
      let offset = 0;
      for (const chunk of chunks) {
        bytes.set(chunk, offset);
        offset += chunk.byteLength;
      }
      return { ok: true, status: res.status, contentType: res.headers.get("content-type"), bytes };
    }
  } finally {
    clearTimeout(timer);
  }
}

// https, porta 443, sem credenciais, host por nome DNS público (não IP, não localhost, não nome de uma parte só)
function parseTarget(raw: string): { ok: true; href: string; hostname: string } | { ok: false; codigo: SafeFetchCode } {
  if (typeof raw !== "string" || raw.length > MAX_URL_LENGTH) return { ok: false, codigo: "invalid_url" };
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return { ok: false, codigo: "invalid_url" };
  }
  if (url.protocol !== "https:" || url.username !== "" || url.password !== "" || url.port !== "") {
    return { ok: false, codigo: "invalid_url" };
  }
  const host = url.hostname.toLowerCase().replace(/\.$/, "");
  // o parser de URL já converte IPv4 decimal, octal, hexa e abreviado em a.b.c.d; IPv6 fica entre colchetes. Último
  // rótulo só com dígitos ou 0x é IPv4 para o parser: recusado também
  const last = host.split(".").pop() ?? "";
  if (host.startsWith("[") || host.includes(":") || /^(\d+|0x[0-9a-f]*)$/.test(last)) {
    return { ok: false, codigo: "blocked_host" };
  }
  if (host === "" || !host.includes(".") || host === "localhost" || host.endsWith(".localhost")) {
    return { ok: false, codigo: "blocked_host" };
  }
  return { ok: true, href: url.href, hostname: host };
}

async function resolveWithDeno(hostname: string, signal: AbortSignal): Promise<string[]> {
  const found: string[] = [];
  for (const type of ["A", "AAAA"] as const) {
    try {
      found.push(...await Deno.resolveDns(hostname, type, { signal }));
    } catch (err) {
      // sem registro desse tipo; qualquer outro erro derruba a resolução
      if (!(err instanceof Deno.errors.NotFound)) throw err;
    }
  }
  return found;
}

// IPv4 privado ou reservado; endereço que não dá para ler também conta como bloqueado
const BLOCKED_V4_CIDRS: [string, number][] = [
  ["0.0.0.0", 8], ["10.0.0.0", 8], ["100.64.0.0", 10], ["127.0.0.0", 8], ["169.254.0.0", 16], ["172.16.0.0", 12],
  ["192.0.0.0", 24], ["192.0.2.0", 24], ["192.88.99.0", 24], ["192.168.0.0", 16], ["198.18.0.0", 15],
  ["198.51.100.0", 24], ["203.0.113.0", 24], ["224.0.0.0", 4], ["240.0.0.0", 4],
];
const BLOCKED_V4: [number, number][] = BLOCKED_V4_CIDRS.map(([base, bits]) => [v4(base)!, bits]);

function isBlockedAddress(address: string): boolean {
  return address.includes(":") ? blockedV6(address) : blockedV4(address);
}

function blockedV4(address: string): boolean {
  const n = v4(address);
  if (n === null) return true;
  return BLOCKED_V4.some(([base, bits]) => (n >>> (32 - bits)) === (base >>> (32 - bits)));
}

function v4(address: string): number | null {
  const parts = address.split(".");
  if (parts.length !== 4 || !parts.every((p) => /^\d{1,3}$/.test(p) && Number(p) <= 255)) return null;
  return parts.reduce((acc, p) => acc * 256 + Number(p), 0) >>> 0;
}

// IPv6: só unicast global (2000::/3), fora de 2001::/23 (IETF, Teredo), 2001:db8::/32 (documentação) e 2002::/16
// (6to4, que embute um IPv4); IPv4 mapeado (::ffff:0:0/96) segue a regra do IPv4. Fica de fora ::, ::1, fc00::/7,
// fe80::/10, ff00::/8, 64:ff9b::/96 e o resto do espaço reservado
function blockedV6(address: string): boolean {
  const g = v6(address);
  if (g === null) return true;
  if (g.slice(0, 5).every((x) => x === 0) && g[5] === 0xffff) {
    return blockedV4(`${g[6] >> 8}.${g[6] & 255}.${g[7] >> 8}.${g[7] & 255}`);
  }
  if ((g[0] & 0xe000) !== 0x2000) return true;
  if ((g[0] === 0x2001 && g[1] < 0x0200) || (g[0] === 0x2001 && g[1] === 0x0db8) || g[0] === 0x2002) return true;
  return false;
}

// 8 grupos de 16 bits; aceita :: e IPv4 no fim; zona (%) ou formato inválido → null
function v6(address: string): number[] | null {
  if (address.includes("%")) return null;
  let text = address.toLowerCase();
  let tail: number[] = [];
  const lastColon = text.lastIndexOf(":");
  if (lastColon < 0) return null;
  const end = text.slice(lastColon + 1);
  if (end.includes(".")) {
    const n = v4(end);
    if (n === null) return null;
    tail = [n >>> 16, n & 0xffff];
    // tira o IPv4 e o ":" que o separa, mantendo o "::" quando ele vem logo antes ("::ffff:1.2.3.4" → "::ffff")
    text = text.slice(0, lastColon + 1);
    if (!text.endsWith("::")) text = text.slice(0, -1);
  }
  const halves = text.split("::");
  if (halves.length > 2) return null;
  const parse = (s: string) => (s === "" ? [] : s.split(":"));
  const head = parse(halves[0]);
  const rest = halves.length === 2 ? parse(halves[1]) : [];
  if (![...head, ...rest].every((x) => /^[0-9a-f]{1,4}$/.test(x))) return null;
  const known = head.length + rest.length + tail.length;
  if (halves.length === 1 ? known !== 8 : known > 7) return null;
  const zeros = new Array(8 - known).fill(0);
  return [...head.map((x) => parseInt(x, 16)), ...(halves.length === 2 ? zeros : []), ...rest.map((x) => parseInt(x, 16)), ...tail];
}

function discard(res: Response): void {
  res.body?.cancel().catch(() => {});
}

// o cancel pode nunca resolver: a resposta não espera por ele
function cancelWithoutWaiting(reader: ReadableStreamDefaultReader<Uint8Array>): void {
  reader.cancel().catch(() => {});
}
