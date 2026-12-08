import type { Json } from "@/lib/types";

const HORA = new Intl.DateTimeFormat("pt-BR", { hour: "2-digit", minute: "2-digit" });
const DIA = new Intl.DateTimeFormat("pt-BR", { day: "2-digit", month: "2-digit" });
const DATA = new Intl.DateTimeFormat("pt-BR", {
  day: "2-digit",
  month: "2-digit",
  year: "numeric",
});
const NUMERO = new Intl.NumberFormat("pt-BR");

const mesmoDia = (a: Date, b: Date) => a.toDateString() === b.toDateString();

/** Hora da mensagem: só HH:MM hoje; "05/10 14:32" em outro dia. */
export function horaMensagem(iso: string): string {
  const d = new Date(iso);
  return mesmoDia(d, new Date()) ? HORA.format(d) : `${DIA.format(d)} ${HORA.format(d)}`;
}

/** Hora na lista: HH:MM hoje, dia/mês antes disso. */
export function horaLista(iso: string | null): string {
  if (!iso) return "";
  const d = new Date(iso);
  return mesmoDia(d, new Date()) ? HORA.format(d) : DIA.format(d);
}

export const dataCurta = (iso: string) => DATA.format(new Date(iso));

export function iniciais(nome: string): string {
  const partes = nome.replace(/^@/, "").trim().split(/\s+/).filter(Boolean);
  return (
    partes
      .slice(0, 2)
      .map((p) => p[0]?.toLocaleUpperCase("pt-BR") ?? "")
      .join("") || "?"
  );
}

/** O nome do contato em todo lugar (lista de Contatos, painel do contato e caixa de entrada): o nome; senão o @ do
 *  Instagram; senão o telefone mascarado só com o final ("telefone final 1234", nunca o número inteiro); senão
 *  "Contato sem nome". Cada tela passa só as colunas que já lê. */
export function nomeContato(c: {
  name: string | null;
  first_name?: string | null;
  username?: string | null;
  instagram_username?: string | null;
  phone?: string | null;
}): string {
  const nome = c.name?.trim() || c.first_name?.trim();
  if (nome) return nome;
  const arroba = c.username?.trim() || c.instagram_username?.trim();
  if (arroba) return `@${arroba}`;
  const digitos = (c.phone ?? "").replace(/\D/g, "");
  if (digitos.length >= 4) return `telefone final ${digitos.slice(-4)}`;
  return "Contato sem nome";
}

export const arroba = (username: string | null) => (username ? `@${username}` : null);

const H = 3_600_000;
const MIN = 60_000;
export const JANELA_MS = 24 * H;

/** Quanto falta da janela de 24 h, ou null se fechou (ou o contato nunca mandou DM). */
export function restanteJanela(lastInboundAt: string | null, agora: number): number | null {
  if (!lastInboundAt) return null;
  const resta = new Date(lastInboundAt).getTime() + JANELA_MS - agora;
  return resta > 0 ? resta : null;
}

export function textoJanela(resta: number): string {
  const h = Math.floor(resta / H);
  const m = Math.floor((resta % H) / MIN);
  if (h === 0 && m === 0) return "Janela aberta por menos de 1 min";
  if (h === 0) return `Janela aberta por mais ${m} min`;
  if (m === 0) return `Janela aberta por mais ${h} h`;
  return `Janela aberta por mais ${h} h ${m} min`;
}

/** Valor de campo personalizado já pronto para ler, pelo field_type (text, number, date, boolean). */
export function valorCampo(tipo: string, valor: Json | null | undefined): string | null {
  if (valor === null || valor === undefined || valor === "") return null;
  if (tipo === "boolean") {
    if (valor === true || valor === "true") return "Sim";
    if (valor === false || valor === "false") return "Não";
  }
  if (tipo === "number") {
    const n = typeof valor === "number" ? valor : Number(valor);
    if (Number.isFinite(n)) return NUMERO.format(n);
  }
  if (tipo === "date" && typeof valor === "string") {
    const so = /^(\d{4})-(\d{2})-(\d{2})$/.exec(valor);
    if (so) return `${so[3]}/${so[2]}/${so[1]}`;
    const d = new Date(valor);
    if (!Number.isNaN(d.getTime())) return DATA.format(d);
  }
  return typeof valor === "string" ? valor : JSON.stringify(valor);
}
