// deno test supabase/functions/mw-email-sender/
import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import { createBatchSender } from "./resend-batch.ts";

const KEY = "re_isca_chave_secreta";

Deno.test("POST /emails/batch com a chave só no Authorization, a Idempotency-Key, o x-batch-validation strict e o corpo como veio", async () => {
  const seen: { url: string; init: RequestInit }[] = [];
  const fakeFetch = ((url: string, init: RequestInit) => {
    seen.push({ url, init });
    return Promise.resolve(new Response(JSON.stringify({ data: [{ id: "re_1" }] }), { status: 200 }));
  }) as typeof fetch;
  const send = createBatchSender({ apiKey: KEY, fetch: fakeFetch, timeoutMs: 1_000 });
  const res = await send("mw-camp-x-1", '[{"to":["a@b.com"]}]');
  assertEquals(res, { status: 200, body: { data: [{ id: "re_1" }] }, retryAfter: null });
  assertEquals(seen[0].url, "https://api.resend.com/emails/batch");
  assertEquals(seen[0].init.method, "POST");
  assertEquals(seen[0].init.body, '[{"to":["a@b.com"]}]');
  assertEquals(seen[0].init.headers, {
    Authorization: `Bearer ${KEY}`,
    "User-Agent": "wolflow-mw-email-sender",
    "content-type": "application/json",
    "Idempotency-Key": "mw-camp-x-1",
    "x-batch-validation": "strict",
  });
});

Deno.test("rede, timeout ou erro com a chave na mensagem: status null, sem lançar nem devolver o texto", async () => {
  const fakeFetch = (() => Promise.reject(new Error(`falhou com ${KEY}`))) as typeof fetch;
  const res = await createBatchSender({ apiKey: KEY, fetch: fakeFetch, timeoutMs: 1_000 })("k", "[]");
  assertEquals(res, { status: null, body: null, retryAfter: null });
  // timeout: o fetch respeita o signal e rejeita com TimeoutError
  const hang = ((_u: string, init: RequestInit) =>
    new Promise<Response>((_, reject) => init.signal!.addEventListener("abort", () => reject(init.signal!.reason)))) as
      typeof fetch;
  assertEquals(await createBatchSender({ apiKey: KEY, fetch: hang, timeoutMs: 30 })("k", "[]"),
    { status: null, body: null, retryAfter: null });
});

Deno.test("resposta sem JSON: status com body null; sem chave: lança antes de chamar", async () => {
  const fakeFetch = (() => Promise.resolve(new Response("<html>", { status: 502 }))) as typeof fetch;
  assertEquals(await createBatchSender({ apiKey: KEY, fetch: fakeFetch, timeoutMs: 1_000 })("k", "[]"),
    { status: 502, body: null, retryAfter: null });
  let called = false;
  const spy = (() => {
    called = true;
    return Promise.resolve(new Response("{}"));
  }) as typeof fetch;
  await assertRejects(() => createBatchSender({ apiKey: "", fetch: spy, timeoutMs: 1_000 })("k", "[]"));
  assertEquals(called, false);
});
