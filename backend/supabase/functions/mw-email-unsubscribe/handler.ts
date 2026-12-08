// Descadastro de e-mail (B5.4c), com o banco injetado para teste. Pública (deploy --no-verify-jwt), só POST: o
// one-click da RFC 8058 (Gmail e Outlook, corpo "List-Unsubscribe=One-Click" em formulário) e o botão da página
// pública do front (sem corpo ou com JSON vazio). GET nunca descadastra (robô de segurança abre links): 405.
// - O token vem na query ?t= (o one-click não manda outro dado): o HMAC-SHA256 em hex da B5.4a, 64 caracteres
//   minúsculos. A Edge calcula o sha256 dele e chama email_unsubscribe(p_token_hash) com service_role.
// - O corpo é lido até o fim pelo readBody (1 MB, drenagem, prazo absoluto de 60 s desde a entrada, 408) e não é usado:
//   o que autoriza é o token; o formato do formulário varia (a RFC 8058 aceita multipart/form-data e
//   x-www-form-urlencoded), e recusar uma variante deixaria a pessoa na lista.
// - Token fora do formato, repetido na query ou desconhecido: a MESMA resposta (200 { resultado: "invalid" }).
// - Resposta: 200 { resultado: "ok" | "already", from_name } ou { resultado: "invalid" }; nunca o e-mail. O front
//   mostra o from_name; para o one-click o corpo não importa.
// - Log só em erro, com requestId e o código por lista permitida: nunca o token, o hash, a URL nem o e-mail.
// - CORS só para as origens do _shared/http.ts (fixas e MW_ALLOWED_ORIGINS); o one-click não depende de CORS.
import { BODY_DEADLINE_MS, corsHeaders, errorInfo, isObj, json, readBody } from "../_shared/http.ts";

export type DbError = { code?: string; message: string };
export type RpcResult = { data: unknown; error: DbError | null };
export type Deps = {
  // service_role: só a email_unsubscribe
  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult>;
  log: (entry: Record<string, unknown>) => void;
  // relógio do prazo de leitura do corpo (o teste injeta); padrão Date.now
  now?: () => number;
};
export type Outcome = { resultado: "ok" | "already"; from_name?: string } | { resultado: "invalid" };

export const MSG = {
  method: "Método não permitido.",
  invalid: "Requisição inválida.",
  slow: "A requisição demorou demais.",
  tooLarge: "A requisição passa de 1 MB.",
  internal: "Não foi possível concluir agora. Tente de novo.",
};
const TOKEN_RE = /^[0-9a-f]{64}$/;
const INVALID: Outcome = { resultado: "invalid" };

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const now = deps.now ?? Date.now;
    // o prazo do corpo conta desde a entrada do pedido
    const deadlineAt = now() + BODY_DEADLINE_MS;
    const cors = corsHeaders(req.headers.get("origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: MSG.method }, 405, { ...cors, Allow: "POST, OPTIONS" });

    const requestId = crypto.randomUUID();
    try {
      const body = await readBody(req, Math.max(0, deadlineAt - now()));
      if (body.status === 408) return json({ error: MSG.slow }, 408, cors);
      if (body.status === 413) return json({ error: MSG.tooLarge }, 413, cors);
      if (body.status === 400) return json({ error: MSG.invalid }, 400, cors);

      const tokens = new URL(req.url).searchParams.getAll("t");
      if (tokens.length !== 1 || !TOKEN_RE.test(tokens[0])) return json(INVALID, 200, cors);
      const res = await deps.rpc("email_unsubscribe", { p_token_hash: await sha256Hex(tokens[0]) });
      if (res.error) throw res.error;
      const outcome = parseOutcome(res.data);
      if (!outcome) throw new Error("email_unsubscribe sem resultado");
      return json(outcome, 200, cors);
    } catch (err) {
      deps.log({ msg: "mw-email-unsubscribe: erro", requestId, ...errorInfo(err) });
      return json({ error: MSG.internal }, 500, cors);
    }
  };
}

// só os campos do contrato, montados de novo: nada que o banco mande a mais chega à resposta
function parseOutcome(data: unknown): Outcome | null {
  if (!isObj(data)) return null;
  const resultado = data.resultado;
  if (resultado === "invalid") return INVALID;
  if (resultado !== "ok" && resultado !== "already") return null;
  const fromName = data.from_name;
  if (fromName === undefined) return { resultado };
  if (typeof fromName !== "string" || fromName.length === 0 || fromName.length > 100) return null;
  return { resultado, from_name: fromName };
}

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}
