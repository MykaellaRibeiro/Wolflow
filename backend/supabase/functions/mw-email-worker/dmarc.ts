// DMARC do domínio de envio (B5.4f; desenho §3.7). Procura o TXT _dmarc.<domínio> e, sem ele, o do domínio
// organizacional (lista de sufixos públicos do tldts, versão exata 7.4.16, publicada em 2026-09-27; ex.:
// news.empresa.com.br → empresa.com.br). Um registro que começa com v=DMARC1 = ok; nenhum (ou mais de um, que a RFC 7489
// §6.6.3 manda ignorar) = missing; erro de DNS que não seja "não existe" = unknown. O resolvedor é injetado (o teste
// usa um falso; no ar, Deno.resolveDns com prazo). Nunca lança e nunca loga o nome.
// tldts-core preso na mesma versão (o tldts pede ^7.4.16, que sem isso pega a mais nova, de menos de 14 dias)
import "npm:tldts-core@7.4.16";
import { getDomain } from "npm:tldts@7.4.16";

export type DmarcStatus = "ok" | "missing" | "unknown";
// registros TXT do nome, cada um em pedaços (como o Deno.resolveDns devolve); lança Deno.errors.NotFound se não existe
export type ResolveTxt = (name: string) => Promise<string[][]>;

const DMARC_RE = /^v\s*=\s*DMARC1\s*(;|$)/;

export async function dmarcStatus(domain: string, resolve: ResolveTxt): Promise<DmarcStatus> {
  const own = await lookup(`_dmarc.${domain}`, resolve);
  if (own !== "missing") return own;
  const org = organizationalDomain(domain);
  if (!org || org === domain) return "missing";
  return await lookup(`_dmarc.${org}`, resolve);
}

// domínio organizacional pela lista de sufixos públicos (sem os privados); null quando não há
export function organizationalDomain(domain: string): string | null {
  try {
    return getDomain(domain, { allowPrivateDomains: false }) ?? null;
  } catch {
    return null;
  }
}

async function lookup(name: string, resolve: ResolveTxt): Promise<DmarcStatus> {
  let records: string[][];
  try {
    records = await resolve(name);
  } catch (err) {
    return isNotFound(err) ? "missing" : "unknown";
  }
  const dmarc = records.filter((chunks) => Array.isArray(chunks) && DMARC_RE.test(chunks.join("").trimStart()));
  return dmarc.length === 1 ? "ok" : "missing";
}

function isNotFound(err: unknown): boolean {
  try {
    return err instanceof Deno.errors.NotFound || (err instanceof Error && err.name === "NotFound");
  } catch {
    return false;
  }
}
