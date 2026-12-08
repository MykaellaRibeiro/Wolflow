import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import { signOAuthState, STATE_MAX_AGE_MS, verifyOAuthState } from "./oauth-state.ts";

const SECRET = "test-state-secret";
const PAYLOAD = {
  workspace_id: "11111111-1111-4111-8111-111111111111",
  user_id: "22222222-2222-4222-8222-222222222222",
};
const NOW = 1_700_000_000_000;

Deno.test("state válido", async () => {
  const state = await signOAuthState(PAYLOAD, SECRET, NOW);
  assertEquals(await verifyOAuthState(state, SECRET, NOW + 1000), { ...PAYLOAD, ts: NOW });
});

Deno.test("assinatura adulterada", async () => {
  const state = await signOAuthState(PAYLOAD, SECRET, NOW);
  const [body, sig] = state.split(".");
  const tampered = `${body}.${sig.slice(0, -1)}${sig.endsWith("A") ? "B" : "A"}`;
  assertEquals(await verifyOAuthState(tampered, SECRET, NOW), null);
  assertEquals(await verifyOAuthState(state, "outro-secret", NOW), null);
});

Deno.test("payload adulterado", async () => {
  const state = await signOAuthState(PAYLOAD, SECRET, NOW);
  const [, sig] = state.split(".");
  const other = await signOAuthState({ ...PAYLOAD, workspace_id: "33333333-3333-4333-8333-333333333333" }, SECRET, NOW);
  const [otherBody] = other.split(".");
  assertEquals(await verifyOAuthState(`${otherBody}.${sig}`, SECRET, NOW), null);
});

Deno.test("expirado", async () => {
  const state = await signOAuthState(PAYLOAD, SECRET, NOW);
  assertEquals(await verifyOAuthState(state, SECRET, NOW + STATE_MAX_AGE_MS + 1), null);
  assertEquals((await verifyOAuthState(state, SECRET, NOW + STATE_MAX_AGE_MS))?.ts, NOW);
});

Deno.test("ts no futuro além da tolerância", async () => {
  const state = await signOAuthState(PAYLOAD, SECRET, NOW + 5 * 60 * 1000);
  assertEquals(await verifyOAuthState(state, SECRET, NOW), null);
});

Deno.test("formato inválido", async () => {
  for (const bad of [null, "", "abc", "a.b.c", ".sig", "body.", "!!!.???"]) {
    assertEquals(await verifyOAuthState(bad, SECRET, NOW), null);
  }
});

Deno.test("origin vai assinado e volta igual; ausente ou undefined não aparece", async () => {
  const origin = "http://localhost:8080";
  const withOrigin = await signOAuthState({ ...PAYLOAD, origin }, SECRET, NOW);
  assertEquals(await verifyOAuthState(withOrigin, SECRET, NOW), { ...PAYLOAD, origin, ts: NOW });
  const undef = await signOAuthState({ ...PAYLOAD, origin: undefined }, SECRET, NOW);
  assertEquals(Object.keys((await verifyOAuthState(undef, SECRET, NOW)) ?? {}), ["workspace_id", "user_id", "ts"]);
});

Deno.test("origin trocada sem assinar de novo e origin que não é texto", async () => {
  const state = await signOAuthState({ ...PAYLOAD, origin: "http://localhost:8080" }, SECRET, NOW);
  const [, sig] = state.split(".");
  const evil = await signOAuthState({ ...PAYLOAD, origin: "https://evil.example" }, SECRET, NOW);
  assertEquals(await verifyOAuthState(`${evil.split(".")[0]}.${sig}`, SECRET, NOW), null);
  // assinado com o secret certo, mas origin fora do formato: state inválido
  for (const origin of [null, 42, ["http://localhost:8080"], { o: 1 }]) {
    const odd = await signOAuthState({ ...PAYLOAD, origin } as unknown as typeof PAYLOAD, SECRET, NOW);
    assertEquals(await verifyOAuthState(odd, SECRET, NOW), null);
  }
});

Deno.test("sem secret não assina nem valida", async () => {
  await assertRejects(() => signOAuthState(PAYLOAD, "", NOW));
  const state = await signOAuthState(PAYLOAD, SECRET, NOW);
  assertEquals(await verifyOAuthState(state, "", NOW), null);
});
