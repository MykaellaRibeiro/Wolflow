// Textos e regras da campanha de grupo (03-FLUXO 8 e o contrato da B9). Status e motivos vêm como código do banco;
// aqui viram frase. As regras de cada mensagem repetem as do wa_group_campaign_save, com os mesmos textos, para a
// tela não mandar ao banco uma mensagem que ele recusaria.
import { enqueteValida, type EnqueteRascunho } from "@/components/broadcasts/Enquete";
import type { Tom } from "@/components/wolflow/base";
import type { EtapaGrupo } from "@/lib/api";

const STATUS_CAMPANHA: Record<string, { rotulo: string; tom: Tom }> = {
  draft: { rotulo: "Rascunho", tom: "neutro" },
  scheduled: { rotulo: "Agendada", tom: "neutro" },
  running: { rotulo: "Rodando", tom: "flame" },
  paused: { rotulo: "Pausada", tom: "aviso" },
  done: { rotulo: "Concluída", tom: "sucesso" },
  canceled: { rotulo: "Cancelada", tom: "neutro" },
};
export const statusCampanhaGrupo = (s: string) =>
  STATUS_CAMPANHA[s] ?? { rotulo: "Situação desconhecida", tom: "neutro" as Tom };

const STATUS_ETAPA: Record<string, { rotulo: string; tom: Tom }> = {
  pending: { rotulo: "Na fila", tom: "neutro" },
  sent: { rotulo: "Enviada", tom: "sucesso" },
  partial: { rotulo: "Parcial", tom: "aviso" },
  failed: { rotulo: "Falhou", tom: "erro" },
  skipped: { rotulo: "Pulada", tom: "neutro" },
};
export const statusEtapa = (s: string) =>
  STATUS_ETAPA[s] ?? { rotulo: "Situação desconhecida", tom: "neutro" as Tom };

// Motivo da falha por grupo, pelo error_code do envio.
export const MOTIVO_FALHA_GRUPO: Record<string, string> = {
  not_member: "O número não está mais no grupo.",
  not_admin: "Só administradores podem enviar neste grupo.",
  // B42b (Manywolf docs/recados-front.md:1077-1081): o grupo pulado pela trava de teste vem com skipped_test_gate; os
  // disparos antigos seguem com out_of_filter, com o mesmo texto.
  skipped_test_gate: "Pulado: envio em modo teste",
  out_of_filter: "Pulado: envio em modo teste",
  media_invalid: "Mídia inválida.",
  account_disconnected: "Número desconectado.",
  provider_error: "O WhatsApp recusou o envio.",
  not_confirmed: "Não confirmado. Pode ter saído; não será reenviado.",
  canceled: "Cancelado.",
};

export type TipoEtapa = "text" | "image" | "video" | "audio" | "poll";
export const TIPOS: [TipoEtapa, string][] = [
  ["text", "Texto"],
  ["image", "Imagem"],
  ["video", "Vídeo"],
  ["audio", "Áudio"],
  ["poll", "Enquete"],
];
export const rotuloTipo = (k: string) => TIPOS.find(([t]) => t === k)?.[1] ?? k;

export const MAX_ETAPAS = 80;
export const LIMITE_ETAPAS = `A campanha pode ter até ${MAX_ETAPAS} mensagens.`;
export const MAX_GRUPOS = 50;
export const NOME_MAX = 120;
export const TEXTO_MAX = 4096;
export const LEGENDA_MAX = 1024;
export const HORARIO_PASSOU = "Horário já passou";
export const SEM_GRUPO_OU_MENSAGEM = "Escolha pelo menos um grupo e uma mensagem.";
const FOLGA_MS = 2 * 60_000;

/** Etapa travada: já tem disparo ou saiu de pending. Volta ao banco igual, com o mesmo id. */
export const travada = (e: EtapaGrupo) => e.broadcastId !== null || e.status !== "pending";

/** Horário antes de agora + 2 min (o banco recusa agendar e, fora do rascunho, salvar). */
export const passouHorario = (e: EtapaGrupo, agora: number) =>
  !travada(e) && (!e.sendAt || Date.parse(e.sendAt) < agora + FOLGA_MS);

export const enqueteDaEtapa = (e: EtapaGrupo): EnqueteRascunho => ({
  pergunta: e.pollQuestion ?? "",
  opcoes: e.pollOptions?.length ? e.pollOptions : ["", ""],
  multi: e.pollMulti,
});

const comArroba = (t: string) => t.includes("@all");

/** O que o banco recusaria nesta mensagem, com o texto dele; null = pode salvar. */
export function problemaEtapa(e: EtapaGrupo): string | null {
  if (!e.sendAt || Number.isNaN(Date.parse(e.sendAt))) {
    return "Informe o dia e o horário de cada mensagem.";
  }
  const body = e.body ?? "";
  const temTexto = body.trim().length > 0;
  if (e.kind === "text") {
    if (!temTexto || body.length > TEXTO_MAX) return "O texto precisa ter de 1 a 4096 caracteres.";
    if (e.mentionAll && !comArroba(body) && body.length > 4091) {
      return 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).';
    }
    return null;
  }
  if (e.kind === "poll") {
    return enqueteValida(enqueteDaEtapa(e))
      ? null
      : "A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.";
  }
  if (!e.mediaAssetId) return "Escolha o arquivo da mensagem.";
  if (e.mentionAll && temTexto && !comArroba(body)) {
    if (e.kind !== "audio" && body.length > 1019) {
      return 'Com imagem, vídeo ou PDF e "Marcar todos", o texto pode ter até 1019 caracteres (o sistema acrescenta " @all" no fim).';
    }
    if (e.kind === "audio" && body.length > 4091) {
      return 'Com "Marcar todos", o texto pode ter até 4091 caracteres (o sistema acrescenta " @all" no fim).';
    }
  }
  return null;
}
