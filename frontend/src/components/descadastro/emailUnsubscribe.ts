// Descadastro de e-mail (B5.4c): POST na Edge pública mw-email-unsubscribe com o token da URL na query, por fetch,
// sem cabeçalho de login, sem apikey e sem corpo. Nunca GET (405). Fica fora do src/lib/api.ts de propósito: importar
// o api.ts cria o cliente Supabase, que lê e renova a sessão do WolFlow guardada no navegador (POST /auth/v1/token);
// a página pública não pode carregar a sessão do app. Só a URL vem da configuração (config.ts, a mesma do cliente).
// O token não vai para log, tela nem armazenamento; sem referrer.
import { SUPABASE_URL } from "@/lib/config";

export type EmailUnsubscribeResult =
  { tipo: "feito"; de: string | null } | { tipo: "invalido" } | { tipo: "erro" };

export async function emailUnsubscribe(token: string): Promise<EmailUnsubscribeResult> {
  let res: Response;
  try {
    res = await fetch(
      `${SUPABASE_URL}/functions/v1/mw-email-unsubscribe?t=${encodeURIComponent(token)}`,
      { method: "POST", credentials: "omit", cache: "no-store", referrerPolicy: "no-referrer" },
    );
  } catch {
    return { tipo: "erro" };
  }
  // invalid, 400 e 413: o link não vale; 500, 408 ou qualquer outro status: tentar de novo.
  if (res.status === 400 || res.status === 413) return { tipo: "invalido" };
  if (res.status !== 200) return { tipo: "erro" };
  const body = (await res.json().catch(() => null)) as Record<string, unknown> | null;
  if (body?.["resultado"] === "invalid") return { tipo: "invalido" };
  if (body?.["resultado"] === "ok" || body?.["resultado"] === "already") {
    const de = body["from_name"];
    return { tipo: "feito", de: typeof de === "string" && de.trim() ? de : null };
  }
  return { tipo: "erro" };
}
