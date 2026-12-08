// Rotas públicas dos links (03-FLUXO 15): pede à Edge mw-link o destino e devolve só a URL http ou https, sem mexer nela
// (as utm_ já vêm prontas e nunca aparecem na tela). Fetch direto, fora do api.ts, como o resultadosPublicos.ts: a
// página não carrega a sessão do app nem manda Authorization, cookie ou apikey. Nada do endereço (código, loja, nome)
// nem o destino vão para log ou armazenamento.
// - /l/:code (B11h, link-1): { code }; qualquer falha é "Link não encontrado." (como sempre).
// - /l/:slug/:nome e /g/:slug/:nome (B39, Manywolf docs/recados-front.md:919-928): { tipo, loja, nome }. O servidor acha
//   o link da loja pelo nome e, se não achar e for um código de 10 (os links da B11i), pelo código: a tela não distingue.
//   /g devolve o convite do grupo da vez; 503 com { erro } (cheio, indisponível) mostra o texto como veio.
import { SUPABASE_URL } from "@/lib/config";

const CODIGO = /^[A-Za-z0-9]{10}$/;
// O formato que a mw-link aceita para loja e nome (minúsculas, dígitos e hífen, até 40); fora dele, 404 sem chamar.
const NOME = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const ehNome = (v: string) => v.length <= 40 && NOME.test(v);
const PRAZO_MS = 8_000;

export type ResultadoLink =
  | { url: string }
  | { falha: "nao_encontrado" }
  | { falha: "rede" }
  | { falha: "texto"; texto: string };

const obj = (v: unknown) =>
  v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null;

function destinoHttp(url: unknown): string | null {
  if (typeof url !== "string") return null;
  try {
    const protocolo = new URL(url).protocol;
    return protocolo === "http:" || protocolo === "https:" ? url : null;
  } catch {
    return null;
  }
}

async function pedir(corpo: Record<string, string>): Promise<ResultadoLink> {
  const controle = new AbortController();
  const prazo = setTimeout(() => controle.abort(), PRAZO_MS);
  try {
    const res = await fetch(`${SUPABASE_URL}/functions/v1/mw-link`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(corpo),
      credentials: "omit",
      cache: "no-store",
      referrerPolicy: "no-referrer",
      signal: controle.signal,
    });
    if (res.status === 404) return { falha: "nao_encontrado" };
    const json = obj(await res.json().catch(() => null));
    if (res.status === 503) {
      const texto = json?.["erro"];
      return typeof texto === "string" && texto.trim()
        ? { falha: "texto", texto }
        : { falha: "rede" };
    }
    if (res.status !== 200) return { falha: "rede" };
    const url = destinoHttp(json?.["url"]);
    return url ? { url } : { falha: "nao_encontrado" };
  } catch {
    return { falha: "rede" };
  } finally {
    clearTimeout(prazo);
  }
}

/** /l/:code: o destino, ou null (código fora do formato, 404, 403, 429, 503, rede, prazo, resposta sem url http/https). */
export async function abrirLink(code: string): Promise<string | null> {
  if (!CODIGO.test(code)) return null;
  const r = await pedir({ code });
  return "url" in r ? r.url : null;
}

/** /l/:slug/:nome e /g/:slug/:nome (B39): o destino ou o motivo da falha. Fora do formato: não encontrado, sem chamar. */
export async function abrirLinkPorNome(
  tipo: "l" | "g",
  loja: string,
  nome: string,
): Promise<ResultadoLink> {
  const nomeOk = ehNome(nome) || (tipo === "l" && CODIGO.test(nome));
  if (!ehNome(loja) || !nomeOk) return { falha: "nao_encontrado" };
  const r = await pedir({ tipo, loja, nome });
  // No /l, o 503 é sempre o texto de rede (a mw-link não manda erro nele).
  return tipo === "l" && "falha" in r && r.falha === "texto" ? { falha: "rede" } : r;
}
