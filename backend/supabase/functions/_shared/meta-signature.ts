// Valida X-Hub-Signature-256 da Meta: "sha256=" + HMAC-SHA256 hex do corpo cru.
// Regra: docs/instagram-integracao.md › Webhook, item 2.

const SIGNATURE_PREFIX = "sha256=";
const encoder = new TextEncoder();

// B10g: rawBody em bytes é conferido como chegou (o webhook passa os bytes lidos, antes de decodificar: BOM e UTF-8
// inválido não mudam o que é assinado); texto é codificado em UTF-8
export async function verifyMetaSignature(
  rawBody: string | Uint8Array,
  signatureHeader: string | null,
  secret: string,
): Promise<boolean> {
  if (!signatureHeader || !secret) return false;
  if (!signatureHeader.startsWith(SIGNATURE_PREFIX)) return false;

  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const bytes = typeof rawBody === "string" ? encoder.encode(rawBody) : rawBody;
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, bytes as Uint8Array<ArrayBuffer>));
  const expected = SIGNATURE_PREFIX + Array.from(mac, (b) => b.toString(16).padStart(2, "0")).join("");

  return timingSafeEqual(expected, signatureHeader);
}

function timingSafeEqual(a: string, b: string): boolean {
  const aBytes = encoder.encode(a);
  const bBytes = encoder.encode(b);
  if (aBytes.length !== bBytes.length) return false;
  let diff = 0;
  for (let i = 0; i < aBytes.length; i++) diff |= aBytes[i] ^ bBytes[i];
  return diff === 0;
}
