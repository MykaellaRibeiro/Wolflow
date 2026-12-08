// Regras e textos da UTM automática (B16 + B16b, Manywolf docs/recados-front.md:332-339 e :368-371; utm-1.md:14 e :28).
import type { UtmCanal, UtmTroca } from "@/lib/api";

export const VALOR_UTM = /^[a-z0-9._-]{1,100}$/;
export const ERRO_VALOR =
  "Use só letras minúsculas, números, ponto, hífen e sublinhado, até 100 caracteres.";
export const LINK_EXEMPLO = "https://exemplo.com/";
export const NOTA_UTM_ID =
  "O utm_id identifica esta campanha nos relatórios de venda e não pode ser trocado.";
export const NOTA_INSTAGRAM =
  "No Instagram, o padrão já pode ser salvo, mas só passa a valer quando os links do Instagram ganharem UTM.";

/** As regras do servidor, só como ajuda. */
export const REGRAS = [
  "Link que já tem utm_ não muda.",
  "Nossos links, wa.me, chat.whatsapp.com e encurtadores não recebem UTM.",
  "utm_campaign: o nome da campanha em minúsculas com hífen (disparo avulso: disparo-AAAA-MM-DD).",
  "utm_content: link-1, link-2 e assim por diante, na ordem dos links.",
  "O envio de teste do e-mail sai sem UTM.",
  "Todo link com UTM automática leva também o utm_id, o código da campanha (e- para e-mail, w- para campanha do WhatsApp, d- para disparo avulso), que liga a venda à campanha certa.",
];

/** O primeiro link http(s) de um texto de mensagem. */
export function primeiroLinkTexto(textos: (string | null | undefined)[]): string | null {
  for (const t of textos) {
    const m = t ? /https?:\/\/[^\s<>"')]+/i.exec(t) : null;
    if (m) return m[0];
  }
  return null;
}

/** O primeiro href http(s) do HTML do modelo de e-mail. */
export function primeiroLinkHtml(html: string | null | undefined): string | null {
  const m = html ? /href\s*=\s*["'](https?:\/\/[^"']+)["']/i.exec(html) : null;
  return m ? m[1]! : null;
}

export type CamposTroca = {
  enabled: boolean;
  source: string;
  medium: string;
  campaign: string;
  content: string;
};
export const CAMPOS_TEXTO = ["source", "medium", "campaign", "content"] as const;

export const camposDe = (t: UtmTroca | null): CamposTroca => ({
  enabled: t?.enabled !== false,
  source: t?.source ?? "",
  medium: t?.medium ?? "",
  campaign: t?.campaign ?? "",
  content: t?.content ?? "",
});

/** A troca guarda só o que difere do padrão do workspace; nada diferente = null (segue o padrão). Nunca "id".
 *  `padrao` é o do canal (utm_settings_get): source ou medium igual a ele não entra. campaign e content o servidor
 *  calcula, então só entram quando preenchidos. */
export function trocaDe(c: CamposTroca, padrao?: UtmCanal | null): UtmTroca | null {
  const t: UtmTroca = {};
  if (!c.enabled) t.enabled = false;
  for (const k of CAMPOS_TEXTO) {
    const v = c[k].trim();
    if (!v) continue;
    if ((k === "source" || k === "medium") && padrao && v === padrao[k]) continue;
    t[k] = v;
  }
  return Object.keys(t).length ? t : null;
}

/** Erros por campo (só os preenchidos; vazio = padrão do workspace). */
export function errosDe(c: CamposTroca): Partial<Record<(typeof CAMPOS_TEXTO)[number], string>> {
  const e: Partial<Record<(typeof CAMPOS_TEXTO)[number], string>> = {};
  for (const k of CAMPOS_TEXTO) {
    const v = c[k].trim();
    if (v && !VALOR_UTM.test(v)) e[k] = ERRO_VALOR;
  }
  return e;
}

export const mesmaTroca = (a: UtmTroca | null, b: UtmTroca | null) =>
  JSON.stringify(a ?? null) === JSON.stringify(b ?? null);
