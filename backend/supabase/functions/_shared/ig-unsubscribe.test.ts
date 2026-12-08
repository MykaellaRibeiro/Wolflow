import { assert, assertEquals } from "jsr:@std/assert@1";
import { metaUnsubscribe } from "./ig-unsubscribe.ts";

const TOKEN = "token-secreto-da-conta";
const signal = new AbortController().signal;
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status });

Deno.test("metaUnsubscribe: DELETE na assinatura da conta com o token no header; success é cancelada", async () => {
  const requests: { url: string; init?: RequestInit }[] = [];
  const doFetch = ((url: string, init?: RequestInit) => {
    requests.push({ url, init });
    return Promise.resolve(json(200, { success: true }));
  }) as typeof fetch;
  assertEquals(await metaUnsubscribe(TOKEN, signal, doFetch, "v26.0"), { result: "cancelada" });
  assertEquals(requests[0].url, "https://graph.instagram.com/v26.0/me/subscribed_apps");
  assertEquals(requests[0].init?.method, "DELETE");
  assertEquals((requests[0].init?.headers as Record<string, string>).Authorization, `Bearer ${TOKEN}`);
  assert(!requests[0].url.includes(TOKEN));
});

Deno.test("metaUnsubscribe: 190 é token vencido; 5xx, 429, código 4 e rede são passageiras; 400 é definitiva", async () => {
  const run = (r: Response | Error) =>
    metaUnsubscribe(TOKEN, signal, (() => r instanceof Error ? Promise.reject(r) : Promise.resolve(r)) as typeof fetch, "v26.0");
  assertEquals(await run(json(401, { error: { code: 190 } })), { result: "token_vencido" });
  assertEquals((await run(json(500, {}))).result, "passageira");
  assertEquals((await run(json(429, {}))).result, "passageira");
  assertEquals((await run(json(400, { error: { code: 4 } }))).result, "passageira");
  assertEquals((await run(new TypeError("rede caiu"))).result, "passageira");
  assertEquals((await run(json(200, { success: false }))).result, "passageira");
  assertEquals(await run(json(400, { error: { code: 100, message: `segredo ${TOKEN}` } })),
    { result: "definitiva", code: "meta_400_100" });
  assertEquals((await run(json(400, { error: { code: 32 } }))).result, "passageira");
  assertEquals(await run(json(403, {})), { result: "definitiva", code: "meta_403" });
});

Deno.test("ig-unsubscribe do _shared não importa nada do motor de fluxo nem do envio", async () => {
  const src = await Deno.readTextFile(new URL("./ig-unsubscribe.ts", import.meta.url));
  assertEquals([...src.matchAll(/^import /gm)].length, 0);
});

