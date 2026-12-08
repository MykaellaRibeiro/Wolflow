// deno test supabase/functions/mw-sales-webhook/handler.test.ts: a Edge das vendas com o banco falso. Assinatura (certa,
// errada, vencida, futura, ausente, fora do formato, corpo alterado, fonte inexistente ou desligada), formato (cada
// campo, normalização do e-mail e do telefone pela importação), erros do banco, tamanho, método e caminho, e o log sem
// dado pessoal nem segredo.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { createHandler, type Deps, type Ingest, MAX_SALE_BYTES, parseSale, sign } from "./handler.ts";

const SOURCE = "11111111-2222-4333-8444-555555555555";
const SECRET = "a".repeat(64);
const NOW = Date.UTC(2026, 10, 4, 15, 0, 0);
const URL_OK = `http://local/functions/v1/mw-sales-webhook/${SOURCE}`;
const fixture = (name: string) =>
  Deno.readTextFileSync(new URL(`./fixtures/${name}`, import.meta.url));
const PAID = fixture("venda-paga.json");

type World = { calls: Ingest[]; secrets: number; logs: string[]; deps: Deps };
function world(o: { secret?: string | null; secretError?: unknown; ingest?: { data?: unknown; error?: unknown };
  ingestHang?: boolean } = {}): World {
  const w: World = { calls: [], secrets: 0, logs: [], deps: null as unknown as Deps };
  w.deps = {
    secret: () => {
      w.secrets++;
      if (o.secretError) return Promise.resolve({ data: null, error: o.secretError });
      const s = o.secret === undefined ? SECRET : o.secret;
      return Promise.resolve({ data: s === null ? [] : [{ workspace_id: "w", secret: s }], error: null });
    },
    ingest: (args, signal) => {
      w.calls.push(args);
      if (o.ingestHang) {
        return new Promise((_, reject) => signal.addEventListener("abort", () => reject(new DOMException("x", "AbortError"))));
      }
      return Promise.resolve({ data: o.ingest?.data ?? { status: "created", sale_id: "99999999-8888-4777-8666-555555555555" },
        error: o.ingest?.error ?? null });
    },
    log: (e) => w.logs.push(JSON.stringify(e)),
    now: () => NOW,
    dbCallMs: 20,
  };
  return w;
}

async function signed(body: string, o: { t?: number; secret?: string; header?: string; url?: string; method?: string;
  tamper?: (b: string) => string } = {}) {
  const t = String(o.t ?? Math.floor(NOW / 1000));
  const v1 = await sign(o.secret ?? SECRET, t, new TextEncoder().encode(body));
  const sent = o.tamper ? o.tamper(body) : body;
  return new Request(o.url ?? URL_OK, {
    method: o.method ?? "POST",
    headers: o.header === undefined ? { "x-mw-signature": `t=${t},v1=${v1}` } : o.header ? { "x-mw-signature": o.header } : {},
    body: o.method === "GET" ? undefined : sent,
  });
}

const call = async (w: World, req: Request) => {
  const res = await createHandler(w.deps)(req);
  return { status: res.status, body: await res.json() };
};

Deno.test("assinatura certa: 200 com o resultado do banco; a venda normalizada vai para a sales_ingest", async () => {
  const w = world();
  const r = await call(w, await signed(PAID));
  assertEquals(r, { status: 200, body: { status: "created", sale_id: "99999999-8888-4777-8666-555555555555" } });
  assertEquals(w.calls, [{
    p_source_id: SOURCE, p_event_id: "entrega-0001", p_order_id: "PED-0001", p_status: "paid", p_amount_minor: 19700,
    p_currency: "BRL", p_occurred_at: "2026-11-04T12:00:00.000Z", p_email: "compra.teste@example.com",
    p_phone: "+5581987654321", p_name: "Cliente Teste",
    p_utm: { source: "wolflow", medium: "email", campaign: "black-friday", content: "link-1" },
    p_tracking: { fbp: "fb.1.1700000000000.1234567890", page_url: "https://loja.example.com/obrigado" },
  }]);
  // o reembolso com fuso -03:00 vira UTC; sem customer, utm e tracking
  const w2 = world({ ingest: { data: { status: "updated", sale_id: "99999999-8888-4777-8666-555555555555" } } });
  const r2 = await call(w2, await signed(fixture("venda-reembolso.json")));
  assertEquals([r2.body.status, w2.calls[0].p_occurred_at, w2.calls[0].p_email, w2.calls[0].p_utm],
    ["updated", "2026-11-05T12:00:00.000Z", null, null]);
});

Deno.test("assinatura errada, vencida, futura, ausente, fora do formato, corpo alterado ou fonte sem segredo: 401 sem gravar", async () => {
  const now = Math.floor(NOW / 1000);
  const cases: [string, Request, World][] = [
    ["errada", await signed(PAID, { secret: "b".repeat(64) }), world()],
    ["vencida", await signed(PAID, { t: now - 301 }), world()],
    ["futura", await signed(PAID, { t: now + 301 }), world()],
    ["ausente", await signed(PAID, { header: "" }), world()],
    ["formato", await signed(PAID, { header: `t=${now},v1=${"A".repeat(64)}` }), world()],
    ["v1 curto", await signed(PAID, { header: `t=${now},v1=abc` }), world()],
    ["corpo alterado", await signed(PAID, { tamper: (b) => b.replace("19700", "19701") }), world()],
    ["fonte inexistente ou desligada", await signed(PAID), world({ secret: null })],
  ];
  for (const [name, req, w] of cases) {
    const r = await call(w, req);
    assertEquals([r.status, r.body.error, w.calls.length], [401, "Assinatura inválida.", 0], name);
  }
  // no limite da tolerância (5 min) ainda vale
  assertEquals((await call(world(), await signed(PAID, { t: now - 300 }))).status, 200);
  // cabeçalho inválido nem busca o segredo
  const w = world();
  await call(w, await signed(PAID, { header: "" }));
  assertEquals(w.secrets, 0);
});

Deno.test("formato: cada campo fora do formato dá 400 com o nome do campo (nunca o valor) e nada vai ao banco", async () => {
  const base = JSON.parse(PAID);
  const cases: [string, (p: Record<string, unknown>) => void][] = [
    ["event_id", (p) => delete p.event_id],
    ["event_id", (p) => (p.event_id = "com espaço")],
    ["order_id", (p) => (p.order_id = "")],
    ["order_id", (p) => (p.order_id = "x".repeat(201))],
    ["status", (p) => (p.status = "pago")],
    ["amount_minor", (p) => (p.amount_minor = 197.5)],
    ["amount_minor", (p) => (p.amount_minor = -1)],
    ["amount_minor", (p) => (p.amount_minor = "19700")],
    ["currency", (p) => (p.currency = "brl")],
    ["currency", (p) => (p.currency = "REAL")],
    ["occurred_at", (p) => (p.occurred_at = "2026-11-04 12:00")],
    ["occurred_at", (p) => (p.occurred_at = "2026-11-04T12:00:00")],
    ["occurred_at", (p) => (p.occurred_at = "1999-12-31T23:59:59Z")],
    ["occurred_at", (p) => (p.occurred_at = "2026-11-06T12:00:00Z")],
    ["customer", (p) => (p.customer = "x")],
    ["customer", (p) => ((p.customer as Record<string, unknown>).cpf = "1")],
    ["customer.email", (p) => ((p.customer as Record<string, unknown>).email = "sem-arroba")],
    ["customer.phone", (p) => ((p.customer as Record<string, unknown>).phone = "123")],
    ["customer.name", (p) => ((p.customer as Record<string, unknown>).name = "a\u0007b")],
    ["utm", (p) => (p.utm = { campanha: "x" })],
    ["utm", (p) => (p.utm = { source: 1 })],
    ["tracking", (p) => (p.tracking = { cookie: "x" })],
  ];
  for (const [campo, change] of cases) {
    const p = structuredClone(base);
    change(p);
    const w = world();
    const r = await call(w, await signed(JSON.stringify(p)));
    assertEquals([r.status, r.body.error, w.calls.length], [400, `Campo inválido: ${campo}.`, 0], campo);
  }
  for (const body of ["não é json", "[]", "null"]) {
    const w = world();
    const r = await call(w, await signed(body));
    assertEquals([r.status, w.calls.length], [400, 0], body);
  }
  // vazios e nulos opcionais passam; chave desconhecida no topo é ignorada
  const ok = parseSale(SOURCE, { ...base, customer: { email: "", phone: null }, utm: null, tracking: {}, extra: 1 }, NOW);
  assert(!("campo" in ok));
  assertEquals([ok.p_email, ok.p_phone, ok.p_name, ok.p_utm, ok.p_tracking], [null, null, null, null, null]);
});

Deno.test("B21: utm.id passa como veio (o código da campanha ou o de outra ferramenta) e só até 200 caracteres", async () => {
  const base = JSON.parse(PAID) as Record<string, unknown>;
  for (const id of ["e-1a2b3c4d", "spring_2026 (GA)", "x".repeat(200)]) {
    const w = world();
    const r = await call(w, await signed(JSON.stringify({ ...base, utm: { source: "whatsapp", campaign: "lancamento", id } })));
    assertEquals([r.status, w.calls.length, w.calls[0]?.p_utm], [200, 1, { source: "whatsapp", campaign: "lancamento", id }],
      id.slice(0, 20));
  }
  for (const id of ["x".repeat(201), "", 7]) {
    const w = world();
    const r = await call(w, await signed(JSON.stringify({ ...base, utm: { id } })));
    assertEquals([r.status, r.body.error, w.calls.length], [400, "Campo inválido: utm.", 0], String(id).slice(0, 20));
  }
});

Deno.test("banco: 22023 = 400, P0002 = 401, outro erro ou sem resposta = 503; segredo indisponível = 503; nunca 500", async () => {
  const r1 = await call(world({ ingest: { error: { code: "22023" } } }), await signed(PAID));
  const r2 = await call(world({ ingest: { error: { code: "P0002" } } }), await signed(PAID));
  const r3 = await call(world({ ingest: { error: { code: "08006" } } }), await signed(PAID));
  const r4 = await call(world({ ingestHang: true }), await signed(PAID));
  const r5 = await call(world({ secretError: { code: "PGRST301" } }), await signed(PAID));
  const r6 = await call(world({ ingest: { data: { status: "duplicate", sale_id: "x" } } }), await signed(PAID));
  assertEquals([r1.status, r2.status, r3.status, r4.status, r5.status], [400, 401, 503, 503, 503]);
  assertEquals(r6, { status: 200, body: { status: "duplicate", sale_id: null } });
});

Deno.test("tamanho, método e caminho: 413 acima de 64 KB, 405 fora do POST, 404 sem fonte válida no caminho", async () => {
  const big = JSON.stringify({ ...JSON.parse(PAID), extra: "x".repeat(MAX_SALE_BYTES) });
  const w = world();
  assertEquals((await call(w, await signed(big))).status, 413);
  assertEquals((await call(w, await signed(PAID, { method: "GET" }))).status, 405);
  assertEquals((await call(w, await signed(PAID, { url: "http://local/functions/v1/mw-sales-webhook/nao-e-uuid" }))).status, 404);
  assertEquals((await call(w, await signed(PAID, { url: "http://local/functions/v1/mw-sales-webhook" }))).status, 404);
  assertEquals([w.calls.length, w.secrets], [0, 0]);
});

Deno.test("log: só códigos; nunca o segredo, o e-mail, o telefone, o nome nem o pedido", async () => {
  const w = world();
  await call(w, await signed(PAID));
  await call(w, await signed(PAID, { secret: "b".repeat(64) }));
  const p = JSON.parse(PAID);
  p.customer.email = "isca@example.com";
  await call(w, await signed(JSON.stringify({ ...p, currency: "xx" })));
  const out = w.logs.join("\n");
  for (const bait of [SECRET, "compra.teste", "Compra.Teste", "98765", "Cliente", "PED-0001", "isca@", "entrega-0001"]) {
    assert(!out.includes(bait), bait);
  }
  assert(out.includes('"resultado":"created"') && out.includes('"codigo":"hmac"') && out.includes('"campo":"currency"'), out);
});
