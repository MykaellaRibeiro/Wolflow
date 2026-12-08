// Rótulos das configurações de e-mail (valores do contrato da mw-email-domain e de email_domains).
import type { Tom } from "@/components/wolflow/base";
import type { EmailDomainStatus } from "@/lib/api";

export const STATUS_DOMINIO: Record<EmailDomainStatus, { rotulo: string; tom: Tom }> = {
  creating: { rotulo: "Cadastrando", tom: "neutro" },
  not_started: { rotulo: "Aguardando verificação", tom: "neutro" },
  pending: { rotulo: "Verificando", tom: "neutro" },
  verified: { rotulo: "Verificado", tom: "sucesso" },
  partially_verified: { rotulo: "Verificado em parte", tom: "aviso" },
  partially_failed: { rotulo: "Falhou em parte", tom: "erro" },
  failed: { rotulo: "Falhou", tom: "erro" },
  temporary_failure: { rotulo: "Falha temporária", tom: "aviso" },
  removing: { rotulo: "Removendo", tom: "aviso" },
};

/** Status do domínio ou de um registro; valor fora da lista aparece como "Verificando" (neutro). */
export const statusDominio = (s: string) =>
  STATUS_DOMINIO[s as EmailDomainStatus] ?? STATUS_DOMINIO.pending;

// last_error: só a frase que o backend grava para a tela (email_domain_mark_missing). Qualquer outro texto não aparece.
export const ERRO_DOMINIO_SUMIU = "O domínio não existe mais no provedor.";

export const avisoDmarc = (nome: string) =>
  `O domínio de envio ${nome} não tem DMARC. Sem ele, Gmail e Yahoo podem recusar ou mandar para spam os e-mails das campanhas. Peça a quem cuida do DNS para criar o registro _dmarc.`;

/** Data e hora no fuso do workspace. */
export const dataHora = (iso: string, timeZone: string) =>
  new Intl.DateTimeFormat("pt-BR", { dateStyle: "short", timeStyle: "short", timeZone }).format(
    new Date(iso),
  );
