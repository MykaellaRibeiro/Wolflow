// deno test --allow-env=MW_ALLOWED_ORIGINS supabase/functions/mw-ig-oauth-callback/redirect.test.ts
// Do state assinado no start à resposta do callback (B3.8): origem válida volta para o front; fora da lista, ausente
// ou state adulterado, null (o callback responde a página de texto).
import { assertEquals } from "jsr:@std/assert@1";
import { signOAuthState, verifyOAuthState } from "../_shared/oauth-state.ts";
import { frontOrigin, type Outcome, redirectToFront } from "./redirect.ts";

const SECRET = "test-state-secret";
const PAYLOAD = {
  workspace_id: "11111111-1111-4111-8111-111111111111",
  user_id: "22222222-2222-4222-8222-222222222222",
};
const OUTCOMES: Outcome[] = [
  "connected",
  "reconnected",
  "denied",
  "invalid",
  "forbidden",
  "already_connected",
  "not_professional",
  "failed",
  "limit_reached",
];

async function originOf(origin: string | undefined): Promise<string | null> {
  return frontOrigin(await verifyOAuthState(await signOAuthState({ ...PAYLOAD, origin }, SECRET), SECRET));
}

Deno.test("origem válida: 303 para /settings/channels com o ig de cada resultado", async () => {
  for (const front of ["http://localhost:8080", "http://localhost:5173",
    "https://id-preview--SEU_PROJECT_ID.lovable.app"]) {
    const origin = await originOf(front);
    assertEquals(origin, front);
    for (const outcome of OUTCOMES) {
      const res = redirectToFront(origin!, outcome);
      assertEquals(res.status, 303);
      assertEquals(res.headers.get("location"), `${front}/settings/channels?ig=${outcome}`);
      assertEquals(res.headers.get("cache-control"), "no-store");
      assertEquals(res.headers.get("referrer-policy"), "no-referrer");
      assertEquals(await res.text(), "");
    }
  }
});

Deno.test("origem de MW_ALLOWED_ORIGINS volta; fora dela, não", async () => {
  Deno.env.set("MW_ALLOWED_ORIGINS", "https://app.example");
  try {
    assertEquals(await originOf("https://app.example"), "https://app.example");
  } finally {
    Deno.env.delete("MW_ALLOWED_ORIGINS");
  }
  // a lista mudou depois do start: o callback confere de novo
  assertEquals(await originOf("https://app.example"), null);
});

Deno.test("origem fora da lista, mesmo assinada: página de texto", async () => {
  for (const front of ["https://evil.example", "http://localhost:8080/", "http://localhost:8080/x",
    "https://localhost:8080", "null", "*"]) {
    assertEquals(await originOf(front), null, front);
  }
});

Deno.test("origem ausente: página de texto", async () => {
  assertEquals(await originOf(undefined), null);
  assertEquals(await originOf(""), null);
  assertEquals(frontOrigin(null), null);
});

Deno.test("state adulterado com origem trocada: inválido, página de texto", async () => {
  const state = await signOAuthState({ ...PAYLOAD, origin: "http://localhost:8080" }, SECRET);
  const [body, sig] = state.split(".");
  const evil = await signOAuthState({ ...PAYLOAD, origin: "https://evil.example" }, SECRET);
  const tampered = [`${evil.split(".")[0]}.${sig}`, `${body}.${sig.slice(0, -1)}${sig.endsWith("A") ? "B" : "A"}`];
  for (const t of tampered) {
    const verified = await verifyOAuthState(t, SECRET);
    assertEquals(verified, null);
    assertEquals(frontOrigin(verified), null);
  }
  assertEquals(frontOrigin(await verifyOAuthState(state, "outro-secret")), null);
});
