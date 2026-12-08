// Textos das campanhas de e-mail (03-FLUXO 10, decisões da dona de 27/10). Os status e motivos vêm como código do
// banco; aqui viram frase. Código sem frase conhecida não ganha texto inventado.
import type { Tom } from "@/components/wolflow/base";

const STATUS_CAMPANHA: Record<string, { rotulo: string; tom: Tom }> = {
  draft: { rotulo: "Rascunho", tom: "neutro" },
  scheduled: { rotulo: "Agendada", tom: "neutro" },
  sending: { rotulo: "Enviando", tom: "flame" },
  paused: { rotulo: "Pausada", tom: "aviso" },
  done: { rotulo: "Enviada", tom: "sucesso" },
  canceled: { rotulo: "Cancelada", tom: "neutro" },
  failed: { rotulo: "Falhou", tom: "erro" },
};
export const statusCampanha = (s: string) =>
  STATUS_CAMPANHA[s] ?? { rotulo: "Situação desconhecida", tom: "neutro" as Tom };

export const MOTIVO_PAUSA_CAMPANHA: Record<string, string> = {
  manual: "Pausada por você",
  domain_unverified: "Pausada: domínio não verificado. Verifique em Configurações › E-mail.",
  quota: "Pausada: limite de envios atingido.",
  // B23 (Manywolf docs/recados-front.md:576-577).
  not_released: "Pausada: e-mail em liberação pela Wolf",
  reputation: "Pausada pela Wolf: devoluções ou reclamações acima do limite",
  // B38 (Manywolf docs/recados-front.md:895-896).
  archived: "Pausada: a empresa foi arquivada. Retome depois de restaurar.",
};

// Estado do envio (B23, Manywolf docs/recados-front.md:561-570): a faixa em Campanhas e Templates e o cartão em Canais.
export const MOTIVO_ENVIO: Record<string, { tom: "aviso" | "erro"; texto: string }> = {
  em_liberacao: {
    tom: "aviso",
    texto: "E-mail em liberação: a equipe da Wolf confere o domínio e libera o envio.",
  },
  freio: { tom: "aviso", texto: "Envios de e-mail pausados pela Wolf." },
  reputacao: {
    tom: "erro",
    texto:
      "Envios pausados pela Wolf: devoluções ou reclamações acima do limite hoje. A Wolf confere antes de liberar de novo.",
  },
};
export const numero = (n: number) => n.toLocaleString("pt-BR");

const STATUS_CONTATO: Record<string, { rotulo: string; tom: Tom }> = {
  queued: { rotulo: "Na fila", tom: "neutro" },
  sending: { rotulo: "Enviando", tom: "flame" },
  sent: { rotulo: "Enviado", tom: "sucesso" },
  skipped_consent: { rotulo: "Sem consentimento", tom: "neutro" },
  skipped_suppressed: { rotulo: "Bloqueado", tom: "neutro" },
  skipped_review: { rotulo: "A revisar", tom: "aviso" },
  // B30: e-mail de teste ou de domínio reservado, pulado antes do envio.
  skipped_invalid: { rotulo: "E-mail inválido", tom: "neutro" },
  unknown: { rotulo: "Não confirmado", tom: "aviso" },
  failed: { rotulo: "Falhou", tom: "erro" },
  bounced: { rotulo: "Voltou", tom: "erro" },
  complained: { rotulo: "Marcou como spam", tom: "erro" },
};
export const statusContato = (s: string) =>
  STATUS_CONTATO[s] ?? { rotulo: "Situação desconhecida", tom: "neutro" as Tom };

export const DOMINIO_NAO_VERIFICADO = "Verifique o domínio em Configurações › E-mail.";
export const AGORA_NOTA_EMAIL = "Sai em cerca de 5 min.";
// "Agora": o banco exige pelo menos 5 min contados pelo relógio dele; a folga de 30 s cobre a viagem e o relógio.
export const AGORA_EMAIL_MS = 330_000;

/** Instante → "AAAA-MM-DDTHH:mm:ss" no fuso (o p_local do agendamento). */
export function localComSegundos(instante: Date, tz: string): string {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat("en-CA", {
      timeZone: tz,
      hourCycle: "h23",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
    })
      .formatToParts(instante)
      .map((x) => [x.type, x.value]),
  );
  return `${p["year"]}-${p["month"]}-${p["day"]}T${p["hour"]}:${p["minute"]}:${p["second"]}`;
}
