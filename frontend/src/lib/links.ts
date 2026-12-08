// Validação de links que vêm de dado externo (Meta/Instagram) antes de virar href ou src na tela.
// Só passa https, sem espaço nas pontas, sem porta explícita (nem :443) e sem credencial, com host da lista.

const INSTAGRAM = ["instagram.com", "www.instagram.com"];
const CDN_META = [".cdninstagram.com", ".fbcdn.net"];

function urlSegura(valor: unknown): URL | null {
  if (typeof valor !== "string" || valor !== valor.trim() || !valor) return null;
  // O parser normaliza ":443" para porta vazia: porta explícita é recusada no texto.
  if (/^https:\/\/[^/?#]*:\d*(?:[/?#]|$)/i.test(valor)) return null;
  let url: URL;
  try {
    url = new URL(valor);
  } catch {
    return null;
  }
  if (url.protocol !== "https:" || url.port || url.username || url.password) return null;
  return url;
}

/** Link de anexo do Instagram: host instagram.com, www.instagram.com, *.cdninstagram.com ou *.fbcdn.net. */
export function linkMidiaInstagram(valor: unknown): string | null {
  const url = urlSegura(valor);
  if (!url) return null;
  const host = url.hostname.toLowerCase();
  return INSTAGRAM.includes(host) || CDN_META.some((s) => host.endsWith(s)) ? url.href : null;
}

/** Link de post ou perfil: só instagram.com ou www.instagram.com. */
export function linkInstagram(valor: unknown): string | null {
  const url = urlSegura(valor);
  if (!url) return null;
  return INSTAGRAM.includes(url.hostname.toLowerCase()) ? url.href : null;
}
