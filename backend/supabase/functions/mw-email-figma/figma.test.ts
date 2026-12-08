// Cliente da API do Figma (B4) com fetch falso: o token só no header X-Figma-Token, host fixo, status → código, teto de
// bytes e os hosts aceitos para as imagens. O token é uma isca: nunca aparece no resultado.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { createFigma, imageHostAllowed, imageHostnameAllowed, MAX_NODE_BYTES, nodeFrom, type RateInfo } from "./figma.ts";

const TOKEN = "figd_isca_token_123";
const fixture = (name: string) => Deno.readTextFileSync(new URL(`./fixtures/figma/${name}.json`, import.meta.url));

function fakeFetch(respond: (url: URL) => Response | Promise<Response>) {
  const calls: { url: string; headers: Record<string, string> }[] = [];
  const fn = ((input: string | URL | Request, init?: RequestInit) => {
    const url = new URL(typeof input === "string" ? input : input instanceof URL ? input.href : input.url);
    calls.push({ url: url.href, headers: Object.fromEntries(new Headers(init?.headers).entries()) });
    return Promise.resolve(respond(url));
  }) as typeof fetch;
  return { fn, calls };
}

Deno.test("nó: só api.figma.com com a chave e o nó; token só no header; o documento volta", async () => {
  const f = fakeFetch(() => new Response(fixture("frame-ok"), { status: 200 }));
  const r = await createFigma({ token: TOKEN, fetch: f.fn }).node("AbCdEfGhIj12", "1:2", 5_000);
  assert(r.ok && r.value.name === "email/Boas-vindas");
  assertEquals(f.calls.length, 1);
  assertEquals(f.calls[0].url, "https://api.figma.com/v1/files/AbCdEfGhIj12/nodes?ids=1%3A2");
  assertEquals(f.calls[0].headers["x-figma-token"], TOKEN);
  assertEquals(f.calls[0].url.includes(TOKEN), false);
  assertEquals(JSON.stringify(r).includes(TOKEN), false);
});

Deno.test("nó: 403 sem acesso, 404 e nó nulo não existem, 429 limite, 5xx servidor, 400 não existe, resto inválido", async () => {
  const cases: [Response, string][] = [
    [new Response("{}", { status: 403 }), "forbidden"],
    [new Response("{}", { status: 404 }), "not_found"],
    [new Response(fixture("nodes-nulo"), { status: 200 }), "not_found"],
    [new Response("{}", { status: 400 }), "not_found"],
    [new Response("{}", { status: 429 }), "rate_limit"],
    [new Response("{}", { status: 503 }), "server"],
    [new Response("{}", { status: 302 }), "invalid"],
    [new Response("não é json", { status: 200 }), "invalid"],
  ];
  for (const [res, code] of cases) {
    const r = await createFigma({ token: TOKEN, fetch: fakeFetch(() => res).fn }).node("AbCdEfGhIj12", "1:2", 5_000);
    assertEquals(r.ok ? "ok" : r.code, code, String(res.status));
    assertEquals(JSON.stringify(r).includes(TOKEN), false);
  }
});

Deno.test("nó: rede e prazo viram network e timeout; corpo acima do teto vira too_large", async () => {
  const net = await createFigma({ token: TOKEN, fetch: (() => Promise.reject(new TypeError(`falhou ${TOKEN}`))) as typeof fetch })
    .node("AbCdEfGhIj12", "1:2", 5_000);
  assertEquals(net.ok ? "ok" : net.code, "network");
  const late = await createFigma({
    token: TOKEN,
    fetch: (() => Promise.reject(new DOMException("tempo", "TimeoutError"))) as typeof fetch,
  }).node("AbCdEfGhIj12", "1:2", 5_000);
  assertEquals(late.ok ? "ok" : late.code, "timeout");
  const big = await createFigma({
    token: TOKEN,
    fetch: fakeFetch(() => new Response("x".repeat(MAX_NODE_BYTES + 1), { status: 200 })).fn,
  }).node("AbCdEfGhIj12", "1:2", 5_000);
  assertEquals(big.ok ? "ok" : big.code, "too_large");
});

Deno.test("imagens: PNG com os ids pedidos; URL fora dos hosts aceitos ou id ausente é inválido", async () => {
  const f = fakeFetch(() => new Response(fixture("images"), { status: 200 }));
  const r = await createFigma({ token: TOKEN, fetch: f.fn }).images("AbCdEfGhIj12", ["1:5", "1:13", "1:14"], 5_000);
  assert(r.ok && !!r.value["1:5"]?.startsWith("https://figma-alpha-api.s3.us-west-2.amazonaws.com/"));
  // B4f: escala 2 por padrão
  assertEquals(f.calls[0].url, "https://api.figma.com/v1/images/AbCdEfGhIj12?ids=1%3A5%2C1%3A13%2C1%3A14&format=png&scale=2");
  assertEquals(f.calls[0].headers["x-figma-token"], TOKEN);
  // B26d: a URL nula (camada que o Figma não desenhou) não é mais inválida: vem null (teste abaixo)
  for (const images of [{ "1:5": "https://evil.com/a.png" }, {}, { "1:5": 5 }]) {
    const bad = await createFigma({
      token: TOKEN,
      fetch: fakeFetch(() => new Response(JSON.stringify({ err: null, images }), { status: 200 })).fn,
    }).images("AbCdEfGhIj12", ["1:5"], 5_000);
    assertEquals(bad.ok ? "ok" : bad.code, "invalid", JSON.stringify(images));
  }
});

Deno.test("B4f 4 imagens: PNG em escala 2 por padrão; escala 1 só quando pedida", async () => {
  const f = fakeFetch(() => new Response(fixture("images"), { status: 200 }));
  const figma = createFigma({ token: TOKEN, fetch: f.fn });
  await figma.images("AbCdEfGhIj12", ["1:5"], 5_000);
  await figma.images("AbCdEfGhIj12", ["1:5"], 5_000, 1);
  assertEquals(f.calls.map((c) => c.url), [
    "https://api.figma.com/v1/images/AbCdEfGhIj12?ids=1%3A5&format=png&scale=2",
    "https://api.figma.com/v1/images/AbCdEfGhIj12?ids=1%3A5&format=png&scale=1",
  ]);
});

Deno.test("B26d imagens: formato e escala na chamada; URL nula vem null, sem invalidar as outras", async () => {
  const f = fakeFetch(() =>
    new Response(JSON.stringify({ err: null, images: { "1:5": null, "1:13": "https://s3-alpha-sig.figma.com/img/b" } }), {
      status: 200,
    })
  );
  const figma = createFigma({ token: TOKEN, fetch: f.fn });
  const r = await figma.images("AbCdEfGhIj12", ["1:5", "1:13"], 5_000, 1.5, "jpg");
  assertEquals(r, { ok: true, value: { "1:5": null, "1:13": "https://s3-alpha-sig.figma.com/img/b" } });
  await figma.images("AbCdEfGhIj12", ["1:5"], 5_000, 1.25);
  assertEquals(f.calls.map((c) => c.url), [
    "https://api.figma.com/v1/images/AbCdEfGhIj12?ids=1%3A5%2C1%3A13&format=jpg&scale=1.5",
    "https://api.figma.com/v1/images/AbCdEfGhIj12?ids=1%3A5&format=png&scale=1.25",
  ]);
  // um host fora da lista continua invalidando a resposta inteira
  const bad = await createFigma({
    token: TOKEN,
    fetch: fakeFetch(() => new Response(JSON.stringify({ images: { "1:5": null, "1:13": "https://evil.com/a" } }), { status: 200 })).fn,
  }).images("AbCdEfGhIj12", ["1:5", "1:13"], 5_000);
  assertEquals(bad.ok ? "ok" : bad.code, "invalid");
});

// B26g: o 429 do Figma traz o tempo de espera e o tipo do limite (low: assento de visualização; high: Dev ou Full)
Deno.test("B26g 429: Retry-After (segundos ou data), X-Figma-Rate-Limit-Type e X-Figma-Plan-Tier no resultado, sem o token", async () => {
  const at = Date.parse("2026-11-15T15:53:00Z");
  const cases: [Record<string, string>, RateInfo][] = [
    [{ "retry-after": "172800", "x-figma-rate-limit-type": "low", "x-figma-plan-tier": "pro" },
      { retryAfter: 172800, type: "low", tier: "pro" }],
    [{ "retry-after": "Sun, 15 Nov 2026 15:55:00 GMT", "x-figma-rate-limit-type": "HIGH" }, { retryAfter: 120, type: "high", tier: null }],
    [{}, { retryAfter: null, type: null, tier: null }],
    [{ "retry-after": "-5", "x-figma-rate-limit-type": "x y <z>", "x-figma-plan-tier": TOKEN.repeat(3) },
      { retryAfter: null, type: null, tier: null }],
  ];
  for (const [headers, rate] of cases) {
    const f = fakeFetch(() => new Response("{}", { status: 429, headers }));
    const figma = createFigma({ token: TOKEN, fetch: f.fn, now: () => at });
    for (const r of [await figma.node("AbCdEfGhIj12", "1:2", 5_000), await figma.images("AbCdEfGhIj12", ["1:5"], 5_000)]) {
      assertEquals(r, { ok: false, code: "rate_limit", status: 429, rate }, JSON.stringify(headers));
      assertEquals(JSON.stringify(r).includes(TOKEN), false);
    }
  }
  // outro status: sem rate
  const r = await createFigma({ token: TOKEN, fetch: fakeFetch(() => new Response("{}", { status: 503 })).fn })
    .node("AbCdEfGhIj12", "1:2", 5_000);
  assertEquals(r, { ok: false, code: "server", status: 503 });
});

Deno.test("hosts das imagens: só https nos domínios do Figma e no bucket de imagens do Figma na AWS", () => {
  for (const ok of ["https://figma-alpha-api.s3.us-west-2.amazonaws.com/images/a", "https://s3-alpha-sig.figma.com/img/a"]) {
    assert(imageHostAllowed(ok), ok);
  }
  for (const bad of ["http://s3-alpha-sig.figma.com/img/a", "https://figma.com.evil.com/a", "https://evil.com/a",
    "https://evil.s3.us-west-2.amazonaws.com/a", "https://s3-alpha-sig.figma.com:8443/a", "https://u:p@s3-alpha-sig.figma.com/a",
    "não é url"]) {
    assertEquals(imageHostAllowed(bad), false, bad);
  }
});

Deno.test("nodeFrom: o documento do nó pedido; nulo, ausente ou fora do formato dá null", () => {
  assertEquals(nodeFrom(JSON.parse(fixture("frame-ok")), "1:2")?.id, "1:2");
  assertEquals(nodeFrom(JSON.parse(fixture("nodes-nulo")), "1:2"), null);
  assertEquals(nodeFrom(JSON.parse(fixture("frame-ok")), "9:9"), null);
  assertEquals(nodeFrom({ nodes: { "1:2": { document: { id: 1 } } } }, "1:2"), null);
});

Deno.test("auditoria 15/11: redirect manual (o token não segue redirecionamento) e o 3xx vira inválido; a lista de hosts por nome", async () => {
  const inits: RequestInit[] = [];
  const fetchFn = ((_input: string | URL | Request, init?: RequestInit) => {
    inits.push(init ?? {});
    return Promise.resolve(new Response(null, { status: 302, headers: { location: "https://outro.exemplo.com/x" } }));
  }) as typeof fetch;
  const figma = createFigma({ token: TOKEN, fetch: fetchFn });
  assertEquals(await figma.node("AbCdEfGhIj12", "1:2", 5_000), { ok: false, code: "invalid", status: 302 });
  assertEquals((await figma.images("AbCdEfGhIj12", ["1:5"], 5_000)).ok, false);
  assertEquals(inits.map((i) => i.redirect), ["manual", "manual"]);
  assertEquals(["s3-alpha.figma.com", "figma-alpha-api.s3.us-west-2.amazonaws.com", "figma.com.evil.com", "evilfigma.com",
    "outro.exemplo.com"].map(imageHostnameAllowed), [true, true, false, false, false]);
});
