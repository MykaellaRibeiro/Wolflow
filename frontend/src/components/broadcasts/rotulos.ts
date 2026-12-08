// Textos e contas do disparo em grupo (03-FLUXO 8b e o contrato do backend de 21/10). Os status e motivos vêm como
// código do banco; aqui viram frase. Código sem frase conhecida não ganha texto inventado.
import type { Tom } from "@/components/wolflow/base";

export const STATUS_DISPARO: Record<string, { rotulo: string; tom: Tom }> = {
  scheduled: { rotulo: "Agendado", tom: "neutro" },
  sending: { rotulo: "Enviando", tom: "flame" },
  paused: { rotulo: "Pausado", tom: "aviso" },
  done: { rotulo: "Concluído", tom: "sucesso" },
  failed: { rotulo: "Falhou", tom: "erro" },
  canceled: { rotulo: "Cancelado", tom: "neutro" },
};
export const statusDisparo = (s: string) =>
  STATUS_DISPARO[s] ?? { rotulo: "Situação desconhecida", tom: "neutro" as Tom };

export const MOTIVO_PAUSA: Record<string, string> = {
  user: "Pausado por você",
  account_disconnected: "Número desconectado. Reconecte em Canais.",
  number_changed: "O número conectado mudou. Confira em Canais.",
  media_invalid: "Mídia inválida. Troque o arquivo e retome.",
  provider_error: "O WhatsApp recusou o envio. Tente retomar em alguns minutos.",
  failure_rate: "Pausado: mais de 20% dos grupos falharam. Confira o número antes de retomar.",
  // B38 (Manywolf docs/recados-front.md:894-895): a empresa arquivada pausa os disparos (avulsos e de campanha).
  archived: "Pausado: a empresa foi arquivada. Retome depois de restaurar.",
};
export const MOTIVO_FALHA: Record<string, string> = {
  late: "Não saiu: passou mais de 60 min do horário marcado.",
};

export const STATUS_GRUPO: Record<string, { rotulo: string; tom: Tom }> = {
  sent: { rotulo: "Enviado", tom: "sucesso" },
  pending: { rotulo: "Na fila", tom: "neutro" },
  sending: { rotulo: "Enviando", tom: "flame" },
  failed: { rotulo: "Falhou", tom: "erro" },
  unknown: { rotulo: "Não confirmado", tom: "aviso" },
  canceled: { rotulo: "Cancelado", tom: "neutro" },
  skipped: { rotulo: "Pulado", tom: "neutro" },
};
export const statusGrupo = (s: string) =>
  STATUS_GRUPO[s] ?? { rotulo: "Situação desconhecida", tom: "neutro" as Tom };

export const PAUSAR_NOTA = "O grupo que está saindo agora termina; nenhum grupo novo começa.";
export const AGORA_NOTA = "Sai em cerca de 2 min.";
export const TEXTO_MAX = 4096;
// O banco envia 1 grupo e espera de 60 a 180 s antes do próximo (claim_wa_group_send,
// mw_b9_group_campaigns_poll.sql:913), com teto de 200 envios por dia por número (:773).
export const TETO_DIA = 200;
export const TETO_DIA_NOTA = "Acima de 200 envios por dia, o restante sai no dia seguinte.";

type EtapaEnvio = { sendAt: string; kind: string; body: string | null; mentionAll: boolean };

/** Envios por grupo de uma mensagem (wa_group_step_parts, mw_b9_group_campaigns_poll.sql:163-174): texto 1;
 * imagem, vídeo e documento 1, com ou sem legenda; áudio 2 com texto ou "Marcar todos"; enquete 2 com "Marcar
 * todos". O texto em branco vai ao banco como nulo. */
export function envios(e: EtapaEnvio): number {
  if (e.kind === "audio") return e.body?.trim() || e.mentionAll ? 2 : 1;
  if (e.kind === "poll") return e.mentionAll ? 2 : 1;
  return 1;
}

/** true quando algum dia (send_at no fuso do workspace) soma mais de 200 envios: grupos × envios de cada mensagem. */
export function passaDoTeto(etapas: EtapaEnvio[], grupos: number, tz: string): boolean {
  const porDia = new Map<string, number>();
  for (const e of etapas) {
    const t = Date.parse(e.sendAt);
    if (Number.isNaN(t)) continue;
    const dia = localNoFuso(new Date(t), tz).slice(0, 10);
    const total = (porDia.get(dia) ?? 0) + grupos * envios(e);
    if (total > TETO_DIA) return true;
    porDia.set(dia, total);
  }
  return false;
}

/** Até 60 min: "33 min"; acima: "1 h 10", ou "10 h" na hora cheia. */
function duracao(min: number): string {
  if (min <= 60) return `${min} min`;
  const resto = min % 60;
  return `${Math.floor(min / 60)} h${resto ? ` ${String(resto).padStart(2, "0")}` : ""}`;
}

/** Ritmo estimado: "1 grupo na hora", "12 grupos em cerca de 11 a 33 min", "40 grupos em cerca de 39 min a 1 h 57". */
export function ritmo(grupos: number): string {
  if (grupos < 2) return `${grupos} grupo na hora`;
  const min = grupos - 1;
  const max = 3 * min;
  const faixa = max <= 60 ? `${min} a ${max} min` : `${duracao(min)} a ${duracao(max)}`;
  return `${grupos} grupos em cerca de ${faixa}`;
}

/** Prévia do texto com "Marcar todos": " @all" no fim, ou "@all" quando não há texto. */
export const previaTexto = (texto: string, marcarTodos: boolean) =>
  marcarTodos ? (texto.trim() ? `${texto} @all` : "@all") : texto;

/** Data e hora no fuso do workspace. */
export const dataHora = (iso: string, timeZone: string) =>
  new Intl.DateTimeFormat("pt-BR", { dateStyle: "short", timeStyle: "short", timeZone }).format(
    new Date(iso),
  );

/** Diferença (ms) entre a hora local do fuso e o UTC naquele instante. */
function deslocamento(instante: number, tz: string): number {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat("en-US", {
      timeZone: tz,
      hourCycle: "h23",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
    })
      .formatToParts(new Date(instante))
      .map((x) => [x.type, x.value]),
  );
  const n = (k: string) => Number(p[k]);
  const local = Date.UTC(n("year"), n("month") - 1, n("day"), n("hour"), n("minute"), n("second"));
  return local - Math.floor(instante / 1000) * 1000;
}

/** "AAAA-MM-DDTHH:mm" no fuso do workspace → instante ISO (UTC); null se o texto não for uma data. */
export function instanteNoFuso(local: string, tz: string): string | null {
  const m = local.match(/^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})$/);
  if (!m) return null;
  const base = Date.UTC(+m[1]!, +m[2]! - 1, +m[3]!, +m[4]!, +m[5]!);
  let t = base - deslocamento(base, tz);
  t = base - deslocamento(t, tz);
  return new Date(t).toISOString();
}

/** Instante → "AAAA-MM-DDTHH:mm" no fuso (valor do campo datetime-local). */
export function localNoFuso(instante: Date, tz: string): string {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat("en-CA", {
      timeZone: tz,
      hourCycle: "h23",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
    })
      .formatToParts(instante)
      .map((x) => [x.type, x.value]),
  );
  return `${p["year"]}-${p["month"]}-${p["day"]}T${p["hour"]}:${p["minute"]}`;
}
