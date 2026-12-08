// OAuth state assinado: base64url(JSON{workspace_id, user_id, origin?, ts}) + "." + base64url(HMAC-SHA256).
// Regra: docs/instagram-integracao.md › OAuth state. Validade de 10 min. origin (B3.8): front que pediu, opcional.

export type OAuthState = { workspace_id: string; user_id: string; origin?: string; ts: number };

export const STATE_MAX_AGE_MS = 10 * 60 * 1000;
// Tolerância para relógio adiantado entre instâncias.
const CLOCK_SKEW_MS = 60 * 1000;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const encoder = new TextEncoder();

export async function signOAuthState(
  payload: { workspace_id: string; user_id: string; origin?: string },
  secret: string,
  now: number = Date.now(),
): Promise<string> {
  if (!secret) throw new Error("oauth-state: secret ausente");
  const body = toBase64Url(encoder.encode(JSON.stringify({ ...payload, ts: now })));
  return `${body}.${await hmac(body, secret)}`;
}

export async function verifyOAuthState(
  state: string | null,
  secret: string,
  now: number = Date.now(),
): Promise<OAuthState | null> {
  if (!state || !secret) return null;
  const parts = state.split(".");
  if (parts.length !== 2 || !parts[0] || !parts[1]) return null;
  const [body, signature] = parts;

  if (!timingSafeEqual(await hmac(body, secret), signature)) return null;

  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder().decode(fromBase64Url(body)));
  } catch {
    return null;
  }
  if (typeof parsed !== "object" || parsed === null) return null;
  const { workspace_id, user_id, origin, ts } = parsed as Record<string, unknown>;
  if (typeof workspace_id !== "string" || !UUID_RE.test(workspace_id)) return null;
  if (typeof user_id !== "string" || !UUID_RE.test(user_id)) return null;
  if (origin !== undefined && typeof origin !== "string") return null;
  if (typeof ts !== "number" || !Number.isFinite(ts)) return null;

  const age = now - ts;
  if (age > STATE_MAX_AGE_MS || age < -CLOCK_SKEW_MS) return null;
  return origin === undefined ? { workspace_id, user_id, ts } : { workspace_id, user_id, origin, ts };
}

async function hmac(data: string, secret: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return toBase64Url(new Uint8Array(await crypto.subtle.sign("HMAC", key, encoder.encode(data))));
}

function timingSafeEqual(a: string, b: string): boolean {
  const aBytes = encoder.encode(a);
  const bBytes = encoder.encode(b);
  if (aBytes.length !== bBytes.length) return false;
  let diff = 0;
  for (let i = 0; i < aBytes.length; i++) diff |= aBytes[i] ^ bBytes[i];
  return diff === 0;
}

function toBase64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function fromBase64Url(value: string): Uint8Array {
  if (!/^[A-Za-z0-9_-]+$/.test(value)) throw new Error("base64url inválido");
  const base64 = value.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(value.length / 4) * 4, "=");
  return Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
}
