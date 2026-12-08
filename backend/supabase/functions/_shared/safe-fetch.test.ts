// deno test supabase/functions/_shared/safe-fetch.test.ts (sem rede: resolvedor e fetch injetados)
import { assertEquals } from "jsr:@std/assert@1";
import { type Resolver, safeFetch, type SafeFetchResult } from "./safe-fetch.ts";

const PUBLIC_V4 = "93.184.216.34";

type Call = { url: string; init: RequestInit };

function resolverOf(map: Record<string, string[]>, calls: string[] = []): Resolver {
  return (host) => {
    calls.push(host);
    const found = map[host];
    return found ? Promise.resolve(found) : Promise.reject(new Error("NXDOMAIN"));
  };
}

// fetch falso: uma resposta por URL; registra a URL e o init de cada chamada
function fetchOf(responses: Record<string, () => Response>, calls: Call[] = []): typeof fetch {
  return ((input: string | URL | Request, init?: RequestInit) => {
    const url = String(input);
    calls.push({ url, init: init ?? {} });
    const make = responses[url];
    return make ? Promise.resolve(make()) : Promise.reject(new TypeError("conexão recusada"));
  }) as typeof fetch;
}

const redirect = (to: string, status = 302) => () => new Response(null, { status, headers: { location: to } });
const okBytes = (bytes: number[], type = "image/png") => () =>
  new Response(new Uint8Array(bytes), { status: 200, headers: { "content-type": type } });

function codeOf(r: SafeFetchResult): string {
  return r.ok ? "ok" : r.codigo;
}

Deno.test("IP literal em qualquer forma: blocked_host sem resolver nem buscar", async () => {
  const urls = [
    "https://127.0.0.1/x.png", "https://2130706433/x", "https://0177.0.0.1/x", "https://0x7f.0.0.1/x",
    "https://0x7f000001/x", "https://127.1/x", "https://%31%32%37.0.0.1/x", "https://8.8.8.8/x",
    "https://169.254.169.254/latest/meta-data", "https://[::1]/x", "https://[::ffff:127.0.0.1]/x",
    "https://[::ffff:7f00:1]/x", "https://[2606:2800:220:1::1]/x", "https://1.2.3.4./x",
  ];
  for (const url of urls) {
    const dns: string[] = [];
    const calls: Call[] = [];
    const r = await safeFetch(url, { resolve: resolverOf({}, dns), fetch: fetchOf({}, calls) });
    assertEquals([codeOf(r), dns.length, calls.length], ["blocked_host", 0, 0], url);
  }
});

Deno.test("localhost, *.localhost e nome de uma parte só: blocked_host sem resolver", async () => {
  for (const url of ["https://localhost/x.png", "https://a.localhost/x", "https://LOCALHOST./x", "https://intranet/x"]) {
    const dns: string[] = [];
    const r = await safeFetch(url, { resolve: resolverOf({}, dns), fetch: fetchOf({}) });
    assertEquals([codeOf(r), dns.length], ["blocked_host", 0], url);
  }
});

Deno.test("só https, porta 443 e sem credenciais: o resto é invalid_url", async () => {
  const urls = [
    "http://exemplo", "http://exemplo.com/x.png", "ftp://exemplo.com/x", "https://user:senha@exemplo.com/x",
    "https://user@exemplo.com/x", "https://exemplo.com:8443/x", "https://exemplo.com:80/x", "não é url",
    `https://exemplo.com/${"a".repeat(2100)}`,
  ];
  for (const url of urls) {
    const calls: Call[] = [];
    const r = await safeFetch(url, { resolve: resolverOf({ "exemplo.com": [PUBLIC_V4] }), fetch: fetchOf({}, calls) });
    assertEquals([codeOf(r), calls.length], ["invalid_url", 0], url);
  }
  // :443 é a porta padrão do https
  const r = await safeFetch("https://exemplo.com:443/x.png", {
    resolve: resolverOf({ "exemplo.com": [PUBLIC_V4] }),
    fetch: fetchOf({ "https://exemplo.com/x.png": okBytes([1, 2, 3]) }),
  });
  assertEquals(codeOf(r), "ok");
});

Deno.test("nome que resolve para faixa privada ou reservada: blocked_host, inclusive com um só dos endereços", async () => {
  const blocked = [
    "0.0.0.0", "0.255.1.1", "10.1.2.3", "100.64.0.1", "100.127.255.255", "127.0.0.1", "169.254.169.254", "172.16.0.1",
    "172.31.255.255", "192.0.0.1", "192.0.2.10", "192.88.99.1", "192.168.1.1", "198.18.0.1", "198.19.255.255",
    "198.51.100.1", "203.0.113.9", "224.0.0.1", "239.255.255.255", "240.0.0.1", "255.255.255.255", "::", "::1",
    "fc00::1", "fd12:3456::1", "fe80::1", "ff02::1", "::ffff:10.0.0.1", "::ffff:a00:1", "::ffff:127.0.0.1",
    "::127.0.0.1", "64:ff9b::a00:1", "2001:db8::1", "2001::1", "2002:a00:1::1", "100::1", "fe80::1%eth0", "lixo",
  ];
  for (const address of blocked) {
    const calls: Call[] = [];
    const r = await safeFetch("https://alvo.exemplo.com/x", {
      resolve: resolverOf({ "alvo.exemplo.com": [address] }),
      fetch: fetchOf({}, calls),
    });
    assertEquals([codeOf(r), calls.length], ["blocked_host", 0], address);
  }
  const mixed = await safeFetch("https://alvo.exemplo.com/x", {
    resolve: resolverOf({ "alvo.exemplo.com": [PUBLIC_V4, "2606:2800:220:1::1", "10.0.0.7"] }),
    fetch: fetchOf({}),
  });
  assertEquals(codeOf(mixed), "blocked_host");
  // bordas públicas
  for (const address of [PUBLIC_V4, "172.32.0.1", "172.15.255.255", "100.128.0.1", "2606:2800:220:1::1", "::ffff:93.184.216.34"]) {
    const r = await safeFetch("https://alvo.exemplo.com/x", {
      resolve: resolverOf({ "alvo.exemplo.com": [address] }),
      fetch: fetchOf({ "https://alvo.exemplo.com/x": okBytes([7]) }),
    });
    assertEquals(codeOf(r), "ok", address);
  }
});

Deno.test("redirecionamento: para http, para nome privado e para IP recusados; o 4º recusado; até 3 seguem", async () => {
  const dns = { "a.exemplo.com": [PUBLIC_V4], "b.exemplo.com": [PUBLIC_V4], "interno.exemplo.com": ["10.0.0.5"] };
  const cases: [string, Record<string, () => Response>, string][] = [
    ["para http", { "https://a.exemplo.com/1": redirect("http://b.exemplo.com/x") }, "invalid_url"],
    ["para nome privado", { "https://a.exemplo.com/1": redirect("https://interno.exemplo.com/x") }, "blocked_host"],
    ["para IP", { "https://a.exemplo.com/1": redirect("https://169.254.169.254/latest/meta-data", 307) }, "blocked_host"],
    ["sem Location", { "https://a.exemplo.com/1": () => new Response(null, { status: 302 }) }, "http_error"],
    ["4 redirecionamentos", {
      "https://a.exemplo.com/1": redirect("/2"),
      "https://a.exemplo.com/2": redirect("https://b.exemplo.com/3", 301),
      "https://b.exemplo.com/3": redirect("https://a.exemplo.com/4", 308),
      "https://a.exemplo.com/4": redirect("https://a.exemplo.com/5", 303),
      "https://a.exemplo.com/5": okBytes([1]),
    }, "too_many_redirects"],
    ["3 redirecionamentos", {
      "https://a.exemplo.com/1": redirect("/2"),
      "https://a.exemplo.com/2": redirect("https://b.exemplo.com/3"),
      "https://b.exemplo.com/3": redirect("https://a.exemplo.com/4"),
      "https://a.exemplo.com/4": okBytes([1, 2]),
    }, "ok"],
  ];
  for (const [label, responses, expected] of cases) {
    const r = await safeFetch("https://a.exemplo.com/1", { resolve: resolverOf(dns), fetch: fetchOf(responses) });
    assertEquals(codeOf(r), expected, label);
  }
});

Deno.test("só User-Agent e Accept fixos, redirect manual e GET: nada do pedido original vai junto", async () => {
  const calls: Call[] = [];
  const r = await safeFetch("https://a.exemplo.com/1", {
    resolve: resolverOf({ "a.exemplo.com": [PUBLIC_V4] }),
    fetch: fetchOf({ "https://a.exemplo.com/1": redirect("/2"), "https://a.exemplo.com/2": okBytes([1]) }, calls),
  });
  assertEquals(codeOf(r), "ok");
  for (const call of calls) {
    const headers = new Headers(call.init.headers);
    assertEquals([...headers.keys()].sort(), ["accept", "user-agent"]);
    assertEquals([call.init.method, call.init.redirect, call.init.credentials ?? "omit"], ["GET", "manual", "omit"]);
  }
});

Deno.test("200: devolve status, content-type e os bytes; 404 e erro de rede viram código", async () => {
  const dns = resolverOf({ "a.exemplo.com": [PUBLIC_V4] });
  const r = await safeFetch("https://a.exemplo.com/x.png", {
    resolve: dns,
    fetch: fetchOf({ "https://a.exemplo.com/x.png": okBytes([0x89, 0x50, 0x4e, 0x47]) }),
  });
  assertEquals(r.ok && { status: r.status, type: r.contentType, bytes: [...r.bytes] },
    { status: 200, type: "image/png", bytes: [0x89, 0x50, 0x4e, 0x47] });
  const notFound = await safeFetch("https://a.exemplo.com/x.png", {
    resolve: dns,
    fetch: fetchOf({ "https://a.exemplo.com/x.png": () => new Response("não", { status: 404 }) }),
  });
  assertEquals(codeOf(notFound), "http_error");
  assertEquals(codeOf(await safeFetch("https://a.exemplo.com/x.png", { resolve: dns, fetch: fetchOf({}) })), "network_error");
  assertEquals(codeOf(await safeFetch("https://nada.exemplo.com/x", { resolve: dns, fetch: fetchOf({}) })), "dns_failed");
  const empty = await safeFetch("https://a.exemplo.com/x", { resolve: () => Promise.resolve([]), fetch: fetchOf({}) });
  assertEquals(codeOf(empty), "dns_failed");
});

// corpo que registra quantos pedaços foram puxados e se foi cancelado
function countingBody(chunk: number, count: number, stallAfter = Infinity) {
  let pulls = 0;
  let cancelled = false;
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (pulls >= stallAfter) return new Promise<void>(() => {});
      if (pulls >= count) return controller.close();
      pulls++;
      controller.enqueue(new Uint8Array(chunk));
    },
    cancel() {
      cancelled = true;
    },
  }, { highWaterMark: 0 });
  return { body, state: () => ({ pulls, cancelled }) };
}

Deno.test("acima do teto: too_large pelo Content-Length sem ler, ou no meio da leitura sem ler tudo", async () => {
  const dns = resolverOf({ "a.exemplo.com": [PUBLIC_V4] });
  const declared = countingBody(1000, 10);
  const r1 = await safeFetch("https://a.exemplo.com/x", {
    maxBytes: 2500,
    resolve: dns,
    fetch: fetchOf({
      "https://a.exemplo.com/x": () => new Response(declared.body, { headers: { "content-length": "10000" } }),
    }),
  });
  assertEquals([codeOf(r1), declared.state().pulls], ["too_large", 0]);
  const big = countingBody(1000, 1000);
  const r2 = await safeFetch("https://a.exemplo.com/x", {
    maxBytes: 2500,
    resolve: dns,
    fetch: fetchOf({ "https://a.exemplo.com/x": () => new Response(big.body) }),
  });
  assertEquals(codeOf(r2), "too_large");
  assertEquals(big.state().cancelled, true);
  assertEquals(big.state().pulls <= 4, true, String(big.state().pulls));
  // exatamente no teto passa
  const exact = countingBody(1000, 3);
  const r3 = await safeFetch("https://a.exemplo.com/x", {
    maxBytes: 3000,
    resolve: dns,
    fetch: fetchOf({ "https://a.exemplo.com/x": () => new Response(exact.body) }),
  });
  assertEquals(r3.ok && r3.bytes.byteLength, 3000);
});

Deno.test("prazo absoluto: corpo lento, DNS lento e conexão lenta viram timeout no prazo, com cancel", async () => {
  const dns = resolverOf({ "a.exemplo.com": [PUBLIC_V4] });
  const slow = countingBody(10, 100, 2);
  let start = Date.now();
  const r1 = await safeFetch("https://a.exemplo.com/x", {
    deadlineMs: 50,
    resolve: dns,
    fetch: fetchOf({ "https://a.exemplo.com/x": () => new Response(slow.body) }),
  });
  assertEquals([codeOf(r1), slow.state().cancelled, Date.now() - start < 1000], ["timeout", true, true]);

  const hang = (signal: AbortSignal) =>
    new Promise<never>((_, reject) => signal.addEventListener("abort", () => reject(new DOMException("x", "AbortError"))));
  start = Date.now();
  const r2 = await safeFetch("https://a.exemplo.com/x", { deadlineMs: 50, resolve: (_h, s) => hang(s), fetch: fetchOf({}) });
  assertEquals([codeOf(r2), Date.now() - start < 1000], ["timeout", true]);

  start = Date.now();
  const r3 = await safeFetch("https://a.exemplo.com/x", {
    deadlineMs: 50,
    resolve: dns,
    fetch: ((_u: string, init?: RequestInit) => hang(init!.signal!)) as unknown as typeof fetch,
  });
  assertEquals([codeOf(r3), Date.now() - start < 1000], ["timeout", true]);
});

Deno.test("o prazo vale para a soma: redirecionamentos lentos somados passam do prazo e dão timeout", async () => {
  const dns: Resolver = (host) => new Promise((r) => setTimeout(() => r(host === "a.exemplo.com" ? [PUBLIC_V4] : []), 30));
  const r = await safeFetch("https://a.exemplo.com/1", {
    deadlineMs: 80,
    resolve: dns,
    fetch: fetchOf({
      "https://a.exemplo.com/1": redirect("/2"),
      "https://a.exemplo.com/2": redirect("/3"),
      "https://a.exemplo.com/3": okBytes([1]),
    }),
  });
  assertEquals(codeOf(r), "timeout");
});

Deno.test("auditoria 15/11 allowHost: fora da lista recusa no 1º endereço e no redirecionamento, sem resolver nem buscar o destino; sem allowHost, igual", async () => {
  const dns = { "img.figma.com": [PUBLIC_V4], "outro.exemplo.com": [PUBLIC_V4] };
  const allowHost = (h: string) => h.endsWith(".figma.com");
  const cases: [string, string, Record<string, () => Response>, string, number, number][] = [
    ["fora da lista", "https://outro.exemplo.com/x", { "https://outro.exemplo.com/x": okBytes([1]) }, "blocked_host", 0, 0],
    ["redireciona para fora", "https://img.figma.com/1", {
      "https://img.figma.com/1": redirect("https://outro.exemplo.com/x"),
      "https://outro.exemplo.com/x": okBytes([1]),
    }, "blocked_host", 1, 1],
    ["redireciona dentro", "https://img.figma.com/1", {
      "https://img.figma.com/1": redirect("/2"),
      "https://img.figma.com/2": okBytes([1]),
    }, "ok", 2, 2],
  ];
  for (const [label, url, responses, expected, nDns, nFetch] of cases) {
    const resolved: string[] = [];
    const calls: Call[] = [];
    const r = await safeFetch(url, { allowHost, resolve: resolverOf(dns, resolved), fetch: fetchOf(responses, calls) });
    assertEquals([codeOf(r), resolved.length, calls.length], [expected, nDns, nFetch], label);
  }
  // sem allowHost, o redirecionamento para outro host público segue (os outros chamadores não mudam)
  const r = await safeFetch("https://img.figma.com/1", {
    resolve: resolverOf(dns),
    fetch: fetchOf({ "https://img.figma.com/1": redirect("https://outro.exemplo.com/x"), "https://outro.exemplo.com/x": okBytes([1]) }),
  });
  assertEquals(codeOf(r), "ok");
});
