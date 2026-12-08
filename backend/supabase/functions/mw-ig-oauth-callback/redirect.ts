// Volta para o front (B3.8): <origem do state>/settings/channels?ig=<outcome>. Só a origem assinada no state e ainda
// na lista do CORS (_shared/http.ts); sem ela, o callback responde a página de texto. Nunca token, id ou nome na URL.
import { corsHeaders } from "../_shared/http.ts";
import type { OAuthState } from "../_shared/oauth-state.ts";

export type Outcome =
  | "connected"
  | "reconnected"
  | "denied"
  | "invalid"
  | "forbidden"
  | "already_connected"
  | "not_professional"
  | "failed"
  | "limit_reached"
  // B42: a empresa do state foi arquivada
  | "workspace_archived";

export function frontOrigin(state: OAuthState | null): string | null {
  const origin = state?.origin;
  if (!origin || corsHeaders(origin)["Access-Control-Allow-Origin"] !== origin) return null;
  return origin;
}

export function redirectToFront(origin: string, outcome: Outcome): Response {
  return new Response(null, {
    status: 303,
    headers: {
      location: `${origin}/settings/channels?ig=${outcome}`,
      "cache-control": "no-store",
      "referrer-policy": "no-referrer",
    },
  });
}
