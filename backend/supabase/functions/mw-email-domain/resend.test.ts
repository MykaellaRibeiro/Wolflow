import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import { createResend, isDomainLimit, isRegisteredAlready, parseDomain, parseList } from "./resend.ts";

const KEY = "re_test_SEGREDO";

type Seen = { url: string; init: RequestInit };

function fakeFetch(seen: Seen[], response: () => Response | Promise<Response>): typeof fetch {
  return ((url: string | URL | Request, init?: RequestInit) => {
    seen.push({ url: String(url), init: init ?? {} });
    return Promise.resolve(response());
  }) as typeof fetch;
}

function client(seen: Seen[], response: () => Response | Promise<Response>, timeoutMs = 10_000) {
  return createResend({ apiKey: KEY, fetch: fakeFetch(seen, response), timeoutMs });
}

const DOMAIN = {
  object: "domain",
  id: "4dd369bc-aa82-4ff3-97de-514ae3000ee0",
  name: "news.cliente.com.br",
  status: "not_started",
  region: "sa-east-1",
  records: [
    { record: "SPF", name: "send", type: "MX", ttl: "Auto", status: "not_started", value: "feedback-smtp", priority: 10 },
    { record: "DKIM", name: "resend._domainkey", type: "TXT", ttl: "Auto", status: "not_started", value: "p=abc" },
  ],
};

Deno.test("create: POST /domains com nome, sa-east-1, chave e User-Agent", async () => {
  const seen: Seen[] = [];
  const res = await client(seen, () => new Response(JSON.stringify(DOMAIN), { status: 200 })).create("news.cliente.com.br");
  assertEquals(res.status, 200);
  assertEquals(seen[0].url, "https://api.resend.com/domains");
  assertEquals(seen[0].init.method, "POST");
  // B3d: todo domínio novo nasce com o subdomínio de rastreio "links" e com abertura e clique ligados
  assertEquals(JSON.parse(String(seen[0].init.body)), {
    name: "news.cliente.com.br",
    region: "sa-east-1",
    tracking_subdomain: "links",
    open_tracking: true,
    click_tracking: true,
  });
  const headers = seen[0].init.headers as Record<string, string>;
  assertEquals(headers.Authorization, `Bearer ${KEY}`);
  assertEquals(headers["User-Agent"], "wolflow-mw-email-domain");
  assertEquals(headers["content-type"], "application/json");
  assertEquals(seen[0].init.signal instanceof AbortSignal, true);
});

Deno.test("list, get, verify e remove: caminhos e métodos", async () => {
  const seen: Seen[] = [];
  const c = client(seen, () => new Response("{}", { status: 200 }));
  await c.list(null);
  await c.list("abc/1");
  await c.get("d-1");
  await c.verify("d-1");
  await c.remove("d-1");
  assertEquals(seen.map((s) => `${s.init.method} ${s.url}`), [
    "GET https://api.resend.com/domains?limit=100",
    "GET https://api.resend.com/domains?limit=100&after=abc%2F1",
    "GET https://api.resend.com/domains/d-1",
    "POST https://api.resend.com/domains/d-1/verify",
    "DELETE https://api.resend.com/domains/d-1",
  ]);
  assertEquals(seen.every((s) => s.init.body === undefined), true);
});

Deno.test("retryAfter: retry-after, depois ratelimit-reset, senão null", async () => {
  const seen: Seen[] = [];
  const a = await client(seen, () => new Response("{}", { status: 429, headers: { "retry-after": "7" } })).list(null);
  const b = await client(seen, () => new Response("{}", { status: 429, headers: { "ratelimit-reset": "3" } })).list(null);
  const c = await client(seen, () => new Response("{}", { status: 429, headers: { "retry-after": "amanhã" } })).list(null);
  assertEquals([a.retryAfter, b.retryAfter, c.retryAfter], [7, 3, null]);
});

Deno.test("rede, timeout e corpo que não é JSON", async () => {
  const seen: Seen[] = [];
  const net = await client(seen, () => Promise.reject(new TypeError("rede"))).get("d-1");
  assertEquals(net, { status: null, body: null, retryAfter: null });
  const slow = createResend({
    apiKey: KEY,
    timeoutMs: 20,
    fetch: ((_url: string, init?: RequestInit) =>
      new Promise((_resolve, reject) => {
        init?.signal?.addEventListener("abort", () => reject(new DOMException("timeout", "TimeoutError")));
      })) as typeof fetch,
  });
  assertEquals(await slow.get("d-1"), { status: null, body: null, retryAfter: null });
  const html = await client(seen, () => new Response("<html>", { status: 502 })).get("d-1");
  assertEquals(html, { status: 502, body: null, retryAfter: null });
});

Deno.test("sem chave: lança antes de chamar", async () => {
  let called = false;
  const c = createResend({ apiKey: "", timeoutMs: 10, fetch: (() => (called = true, Promise.resolve(new Response()))) as typeof fetch });
  await assertRejects(() => c.get("d-1"), Error, "MW_RESEND_API_KEY ausente");
  assertEquals(called, false);
});

Deno.test("parseDomain: campos usados, status fora da lista, registros demais e campo errado", () => {
  assertEquals(parseDomain(DOMAIN), {
    id: DOMAIN.id,
    name: DOMAIN.name,
    status: "not_started",
    records: DOMAIN.records,
    tracking: { subdomain: null, open: null, click: null },
  });
  assertEquals(parseDomain({ ...DOMAIN, status: "creating" }), null);
  assertEquals(parseDomain({ ...DOMAIN, status: "novo" }), null);
  assertEquals(parseDomain({ ...DOMAIN, records: Array(21).fill(DOMAIN.records[1]) }), null);
  assertEquals(parseDomain({ ...DOMAIN, records: [{ ...DOMAIN.records[1], value: 1 }] }), null);
  assertEquals(parseDomain({ ...DOMAIN, records: [{ ...DOMAIN.records[1], value: "x".repeat(2049) }] }), null);
  assertEquals(parseDomain({ ...DOMAIN, id: "" }), null);
  assertEquals(parseDomain(null), null);
});

Deno.test("parseList: id, nome e has_more", () => {
  assertEquals(parseList({ object: "list", has_more: true, data: [{ id: "a", name: "x.com", status: "pending" }] }), {
    data: [{ id: "a", name: "x.com" }],
    hasMore: true,
  });
  assertEquals(parseList({ data: [] }), null);
  assertEquals(parseList({ has_more: false, data: [{ id: "a" }] }), null);
});

Deno.test("nome repetido e limite de domínios", () => {
  const repeated = { status: 403, body: { name: "validation_error", message: "The `x.com` domain has been registered already." }, retryAfter: null };
  assertEquals(isRegisteredAlready(repeated), true);
  assertEquals(isDomainLimit(repeated), false);
  const limit = { status: 403, body: { name: "validation_error", message: "You have reached the domain limit of your plan." }, retryAfter: null };
  assertEquals(isDomainLimit(limit), true);
  assertEquals(isDomainLimit({ status: 422, body: { name: "domain_limit_exceeded", message: "" }, retryAfter: null }), true);
  // 429 é rate limit, explicação não é plano, e 5xx não é recusa
  assertEquals(isDomainLimit({ status: 429, body: { name: "rate_limit_exceeded", message: "limit" }, retryAfter: 1 }), false);
  assertEquals(isDomainLimit({ status: 400, body: { name: "validation_error", message: "explanation" }, retryAfter: null }), false);
  assertEquals(isDomainLimit({ status: 500, body: { name: "application_error", message: "limit" }, retryAfter: null }), false);
});

// ---------- B3d: rastreio de aberturas e cliques ----------

// resposta do GET montada a partir do exemplo da documentação do Resend (get-domain e tracking, lidas em 20/10)
const TRACKED = JSON.parse(Deno.readTextFileSync(new URL("./fixtures/resend/get-domain-tracking.json", import.meta.url)));

Deno.test("parseDomain: subdomínio, abertura e clique do GET, e o registro Tracking nos registros", () => {
  const d = parseDomain(TRACKED);
  assertEquals(d?.tracking, { subdomain: "links", open: true, click: false });
  assertEquals(d?.records.find((x) => x.record === "Tracking"), {
    record: "Tracking",
    name: "links.example.com",
    type: "CNAME",
    ttl: "Auto",
    status: "not_started",
    value: "links1.resend-dns.com",
  });
});

Deno.test("parseDomain: rastreio fora do formato vira nulo, sem recusar o domínio", () => {
  for (const sub of ["Links", "a.links", "-links", "links-", "x".repeat(64), "", 7, null]) {
    assertEquals(parseDomain({ ...TRACKED, tracking_subdomain: sub })?.tracking.subdomain, null, String(sub));
  }
  assertEquals(parseDomain({ ...TRACKED, tracking_subdomain: "a".repeat(63) })?.tracking.subdomain, "a".repeat(63));
  assertEquals(parseDomain({ ...TRACKED, open_tracking: "true", click_tracking: 1 })?.tracking, {
    subdomain: "links",
    open: null,
    click: null,
  });
});

Deno.test("cliente sem PATCH: só create, list, get, verify e remove; nenhuma chamada muda o rastreio", async () => {
  const seen: Seen[] = [];
  const c = client(seen, () => new Response("{}", { status: 200 }));
  assertEquals(Object.keys(c).sort(), ["create", "get", "list", "remove", "verify"]);
  await c.create("news.cliente.com.br");
  await c.list(null);
  await c.get("d-1");
  await c.verify("d-1");
  await c.remove("d-1");
  assertEquals(seen.some((s) => s.init.method === "PATCH"), false);
});
