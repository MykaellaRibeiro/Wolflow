// Lista CSV da campanha de e-mail (B28, email-4): a tag fixa que vai em todos os contatos do arquivo e os textos.

export const ORIGEM_LISTA = "importação CSV";
export const CONSENTIMENTO_LISTA = "Esses contatos autorizaram receber e-mail da marca";
export const LISTA_SEM_EMAIL =
  "Nenhum contato desta lista pode receber e-mail (bloqueado ou inválido).";
const NOME_MAX = 33;

/** "lista-<nome>-<AAAA-MM-DD>" (hoje no fuso do workspace), até 50 caracteres. O nome em minúsculas, sem acento, com
 *  espaços e símbolos virando "-", sem "-" repetido nem nas pontas e cortado em 33; sem nome, "campanha". */
export function tagDaLista(nome: string, timeZone: string, agora = new Date()) {
  const data = new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(agora);
  const slug = nome
    .normalize("NFD")
    .replace(/\p{M}/gu, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, NOME_MAX)
    .replace(/-+$/, "");
  return `lista-${slug || "campanha"}-${data}`;
}

/** Tag de uma lista CSV (B31): ganha "Apagar a lista" na audiência da campanha. */
export const ehLista = (nome: string) => nome.startsWith("lista-");
