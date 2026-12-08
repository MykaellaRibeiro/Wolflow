import { assertEquals } from "jsr:@std/assert@1";
import { verifyMetaSignature } from "./meta-signature.ts";

const SECRET = "test-secret";
const BODY = '{"object":"instagram","entry":[]}';
// HMAC-SHA256(BODY, SECRET) calculado fora do Deno (.NET HMACSHA256).
const VALID_HEX = "fd560cdf8633c797205dabdc729d4b0c41c1d9f10a87b152c2559ec3676f4488";

Deno.test("assinatura válida", async () => {
  assertEquals(await verifyMetaSignature(BODY, `sha256=${VALID_HEX}`, SECRET), true);
});

Deno.test("assinatura inválida", async () => {
  const wrong = `sha256=${"0".repeat(64)}`;
  assertEquals(await verifyMetaSignature(BODY, wrong, SECRET), false);
  assertEquals(await verifyMetaSignature(BODY, `sha256=${VALID_HEX}`, "outro-secret"), false);
  assertEquals(await verifyMetaSignature(`${BODY} `, `sha256=${VALID_HEX}`, SECRET), false);
});

Deno.test("header ausente", async () => {
  assertEquals(await verifyMetaSignature(BODY, null, SECRET), false);
  assertEquals(await verifyMetaSignature(BODY, "", SECRET), false);
});

Deno.test("header sem prefixo sha256=", async () => {
  assertEquals(await verifyMetaSignature(BODY, VALID_HEX, SECRET), false);
  assertEquals(await verifyMetaSignature(BODY, `sha1=${VALID_HEX}`, SECRET), false);
});

Deno.test("B10g: bytes conferidos como chegaram (BOM conta; texto igual ao decodificado não vale)", async () => {
  const bytes = new Uint8Array([0xef, 0xbb, 0xbf, ...new TextEncoder().encode(BODY)]);
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, bytes));
  const sig = "sha256=" + Array.from(mac, (b) => b.toString(16).padStart(2, "0")).join("");
  assertEquals(await verifyMetaSignature(bytes, sig, SECRET), true);
  // a assinatura do texto sem o BOM (o que o TextDecoder deixaria) não vale para os bytes com BOM
  assertEquals(await verifyMetaSignature(bytes, `sha256=${VALID_HEX}`, SECRET), false);
  assertEquals(await verifyMetaSignature(new TextEncoder().encode(BODY), `sha256=${VALID_HEX}`, SECRET), true);
});
