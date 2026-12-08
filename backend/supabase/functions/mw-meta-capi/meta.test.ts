// deno test supabase/functions/mw-meta-capi/meta.test.ts: o Purchase da API de Conversões sem rede. Normalização e
// SHA-256 (e-mail, telefone, id do contato) contra vetores fixos; rastreio só no formato; action_source; event_time
// nunca no futuro; valor pelas casas da moeda; a chamada (URL, token no cabeçalho, test_event_code) e cada resposta do
// Meta no resultado certo, sem o texto do Meta.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { buildEvent, eventValue, graphVersion, type SaleEvent, sendPurchase } from "./meta.ts";

const NOW = Date.UTC(2026, 10, 4, 15, 0, 0);
const SALE: SaleEvent = {
  event_id: "11111111-2222-4333-8444-555555555555",
  event_time: "2026-11-04T14:00:00Z",
  email: "  Cliente@Example.COM ",
  phone: "+5581987654321",
  contact_id: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
  fbc: "fb.1.1700000000000.IwAR0abc",
  fbp: "fb.1.1700000000000.1234567890",
  ip: "203.0.113.9",
  user_agent: null,
  page_url: null,
  amount_minor: 19790,
  currency: "BRL",
  order_id: "PED-9",
};
const EM = "13e2c3f390a91763c2b83e0e6222dfc3c967ef82fc86c3648b00a90d977490de";
const PH = "3312f620d9355fe65943c32f2a51532b8fe2f28c9f5baa8efd8f9f3e0cc939a0";
const XID = "feaccd25ce867dc960f61b94779548561495698b66009d74b0ce5893b8383858";

Deno.test("evento: e-mail, telefone e contato em SHA-256 normalizados; rastreio cru; system_generated sem navegador", async () => {
  const ev = await buildEvent(SALE, NOW);
  assertEquals(ev, {
    event_name: "Purchase",
    event_time: Date.UTC(2026, 10, 4, 14, 0, 0) / 1000,
    event_id: SALE.event_id,
    action_source: "system_generated",
    user_data: {
      em: [EM],
      ph: [PH],
      external_id: [XID],
      fbc: SALE.fbc,
      fbp: SALE.fbp,
      client_ip_address: "203.0.113.9",
    },
    custom_data: { value: 197.9, currency: "BRL", order_id: "PED-9" },
  });
  const text = JSON.stringify(ev);
  assert(!text.toLowerCase().includes("cliente@example.com") && !text.includes("5581987654321"));
});

Deno.test("evento: website só com navegador e página; rastreio torto sai; sem dado nenhum; data futura vira agora", async () => {
  const web = await buildEvent({ ...SALE, user_agent: "Mozilla/5.0", page_url: "https://loja.example.com/obrigado" }, NOW);
  assertEquals(web.action_source, "website");
  assertEquals(web.event_source_url, "https://loja.example.com/obrigado");
  assertEquals((web.user_data as Record<string, unknown>).client_user_agent, "Mozilla/5.0");
  const semPagina = await buildEvent({ ...SALE, user_agent: "Mozilla/5.0", page_url: "javascript:alert(1)" }, NOW);
  assertEquals(semPagina.action_source, "system_generated");
  assert(!("event_source_url" in semPagina));
  const torto = await buildEvent({ ...SALE, fbc: "fbc qualquer", fbp: "fb.1.x.y", ip: "999.1.1.1" }, NOW);
  const u = torto.user_data as Record<string, unknown>;
  assertEquals([u.fbc, u.fbp, u.client_ip_address], [undefined, undefined, undefined]);
  const v6 = await buildEvent({ ...SALE, ip: "2001:db8::1" }, NOW);
  assertEquals((v6.user_data as Record<string, unknown>).client_ip_address, "2001:db8::1");
  const vazio = await buildEvent({ ...SALE, email: null, phone: null, contact_id: null, fbc: null, fbp: null, ip: null },
    NOW);
  assertEquals(vazio.user_data, {});
  const futuro = await buildEvent({ ...SALE, event_time: "2026-11-05T15:00:00Z" }, NOW);
  assertEquals(futuro.event_time, NOW / 1000);
});

Deno.test("valor pelas casas da moeda", () => {
  assertEquals(eventValue(19790, "BRL"), 197.9);
  assertEquals(eventValue(5, "USD"), 0.05);
  assertEquals(eventValue(500, "JPY"), 500);
  assertEquals(eventValue(1234, "KWD"), 1.234);
  assertEquals(eventValue(100, "XYZ"), 1);
});

type Call = { url: string; init: RequestInit };
function fakeFetch(status: number, body: unknown, calls: Call[]): typeof fetch {
  return (input, init) => {
    calls.push({ url: String(input), init: init ?? {} });
    return Promise.resolve(new Response(typeof body === "string" ? body : JSON.stringify(body), { status }));
  };
}
const P = { pixelId: "1234567890", token: "EAAtokenDeTeste123456", testEventCode: "TEST123", event: { event_id: "x" } };
const signal = new AbortController().signal;

Deno.test("chamada: URL do pixel, token no cabeçalho, test_event_code no corpo; 200 com 1 recebido = sent", async () => {
  const calls: Call[] = [];
  const out = await sendPurchase(P, { fetch: fakeFetch(200, { events_received: 1, fbtrace_id: "AbC_1-x" }, calls),
    version: "v26.0", signal });
  assertEquals(out, { result: "sent", fbtraceId: "AbC_1-x" });
  assertEquals(calls.length, 1);
  assertEquals(calls[0].url, "https://graph.facebook.com/v26.0/1234567890/events");
  assertEquals(calls[0].init.method, "POST");
  assertEquals((calls[0].init.headers as Record<string, string>).Authorization, "Bearer EAAtokenDeTeste123456");
  assertEquals(JSON.parse(String(calls[0].init.body)), { data: [{ event_id: "x" }], test_event_code: "TEST123" });
  assert(!calls[0].url.includes(P.token) && !String(calls[0].init.body).includes(P.token));
  const sem = await sendPurchase({ ...P, testEventCode: null }, { fetch: fakeFetch(200, { events_received: 1 }, calls),
    signal });
  assertEquals(sem, { result: "sent", fbtraceId: null });
  assertEquals(JSON.parse(String(calls[1].init.body)), { data: [{ event_id: "x" }] });
  assertEquals(graphVersion("v99"), "v26.0");
  assertEquals(graphVersion("v27.0"), "v27.0");
});

Deno.test("respostas do Meta: 190 pausa; 4, 17, 613, 1, 2 e 5xx repetem; 100 e o resto falham; sem o texto do Meta", async () => {
  const meta = (status: number, code?: number, subcode?: number) =>
    sendPurchase(P, { fetch: fakeFetch(status, { error: { message: "Texto do Meta com e-mail x@y.com", code,
      error_subcode: subcode, fbtrace_id: "z" } }, []), signal });
  assertEquals(await meta(400, 190, 463), { result: "paused", code: "meta:auth:190:463:http_400" });
  assertEquals(await meta(400, 4), { result: "retry", code: "meta:rate_limit:4:-:http_400" });
  assertEquals(await meta(400, 17), { result: "retry", code: "meta:rate_limit:17:-:http_400" });
  assertEquals(await meta(400, 613), { result: "retry", code: "meta:rate_limit:613:-:http_400" });
  assertEquals(await meta(500, 1), { result: "retry", code: "meta:transient:1:-:http_500" });
  assertEquals(await meta(503, 2), { result: "retry", code: "meta:transient:2:-:http_503" });
  assertEquals(await meta(502), { result: "retry", code: "meta:transient:-:-:http_502" });
  assertEquals(await meta(500, 9999), { result: "retry", code: "meta:unknown:9999:-:http_500" });
  assertEquals(await meta(400, 100, 2804003), { result: "failed", code: "meta:invalid_param:100:2804003:http_400" });
  assertEquals(await meta(403, 10), { result: "failed", code: "meta:permission:10:-:http_403" });
  assertEquals(await meta(400), { result: "failed", code: "meta:unknown:-:-:http_400" });
  const html = await sendPurchase(P, { fetch: fakeFetch(502, "<html>erro</html>", []), signal });
  assertEquals(html, { result: "retry", code: "meta:transient:-:-:http_502" });
  const nada = await sendPurchase(P, { fetch: fakeFetch(200, { events_received: 0 }, []), signal });
  assertEquals(nada, { result: "failed", code: "meta:sem_recebimento:http_200" });
});

Deno.test("rede e prazo repetem; pixel fora do formato falha sem chamar; sem token pausa", async () => {
  const boom = (err: Error): typeof fetch => () => Promise.reject(err);
  assertEquals(await sendPurchase(P, { fetch: boom(new TypeError("dns de x@y.com")), signal }),
    { result: "retry", code: "rede:falha" });
  assertEquals(await sendPurchase(P, { fetch: boom(new DOMException("t", "TimeoutError")), signal }),
    { result: "retry", code: "rede:prazo" });
  assertEquals(await sendPurchase(P, { fetch: boom(new DOMException("a", "AbortError")), signal }),
    { result: "retry", code: "rede:abort" });
  const calls: Call[] = [];
  assertEquals(await sendPurchase({ ...P, pixelId: "12/../me" }, { fetch: fakeFetch(200, {}, calls), signal }),
    { result: "failed", code: "config:pixel" });
  assertEquals(await sendPurchase({ ...P, token: "" }, { fetch: fakeFetch(200, {}, calls), signal }),
    { result: "paused", code: "config:token" });
  assertEquals(calls.length, 0);
});
