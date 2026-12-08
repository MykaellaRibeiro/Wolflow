// Condição "segue a conta" (B45): pergunta à Meta se o contato segue a conta profissional do fluxo.
// GET graph.instagram.com/<v>/<IGSID>?fields=is_user_follow_business, token no header (nunca na URL).
// Resultado: true (segue), false (não segue) ou null (a Meta não informou, ou a chamada falhou). O motor trata null como
// "segue" (fail open, decisão do plano em docs/instagram-integracao.md): é melhor entregar o material a quem talvez
// não siga do que travar o fluxo por uma falha da Meta. Uma chamada, sem retry.
const GRAPH_URL = "https://graph.instagram.com";
// mesma versão de _shared/ig-send.ts (DEFAULT_GRAPH_VERSION)
const GRAPH_VERSION = "v26.0";
const TIMEOUT_MS = 8_000;
const ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;

export async function checkFollowsAccount(
  p: { token: string; igsid: string | null },
  deps: { fetch: typeof fetch; signal?: AbortSignal },
): Promise<boolean | null> {
  if (!p.igsid || !ID_PATTERN.test(p.igsid) || !p.token) return null;
  const signals = [AbortSignal.timeout(TIMEOUT_MS), ...(deps.signal ? [deps.signal] : [])];
  try {
    const res = await deps.fetch(`${GRAPH_URL}/${GRAPH_VERSION}/${p.igsid}?fields=is_user_follow_business`, {
      method: "GET",
      headers: { Authorization: `Bearer ${p.token}` },
      signal: AbortSignal.any(signals),
    });
    if (!res.ok) return null;
    const body: unknown = await res.json();
    const v = typeof body === "object" && body !== null ? (body as Record<string, unknown>).is_user_follow_business : null;
    return typeof v === "boolean" ? v : null;
  } catch {
    return null;
  }
}
