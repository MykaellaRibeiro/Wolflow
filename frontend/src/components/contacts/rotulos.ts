// Rótulos da tela de Contatos (valores do contrato da contacts_list e da mw-contact-import).
import type {
  ContactEmailStatus,
  ContactListItem,
  ImportEncoding,
  ImportIgnoredReason,
  ImportWarning,
} from "@/lib/api";

export const EMAIL_STATUS: Record<ContactEmailStatus, string> = {
  no_email: "Sem e-mail",
  suppressed: "Não recebe e-mails",
  phone_link_review: "E-mail a revisar",
  consented: "Autorizou e-mails",
  no_consent: "Sem autorização",
};
export const DICA_REVISAR =
  "Este e-mail chegou pela importação ligado a um contato pelo telefone. Confirme que é da mesma pessoa para ele entrar nas campanhas.";

export const ORIGEM: Record<ContactListItem["origin"], string> = {
  instagram: "Instagram",
  whatsapp: "WhatsApp",
  import: "Importação",
  unknown: "Não informada",
};

export const MOTIVO_IGNORADA: Record<ImportIgnoredReason, string> = {
  email_invalid: "E-mail inválido",
  duplicate_in_file: "E-mail repetido no arquivo",
  too_many_columns: "Linha com colunas a mais",
  blocked: "E-mail que pediu para não receber",
  phone_conflict: "Telefone já é de outro contato",
};

export const AVISO_LINHA: Record<ImportWarning, string> = {
  phone_invalid: "Telefone inválido, entra sem telefone",
  field_invalid: "Campo com valor inválido, entra sem ele",
  name_invalid: "Nome inválido, entra sem nome",
  tag_invalid: "Tag inválida, entra sem ela",
  tags_limit: "Passou de 50 tags novas, entra sem elas",
};

export const ENCODING: Record<ImportEncoding, string> = {
  "utf-8": "UTF-8",
  "windows-1252": "Windows-1252 (Excel antigo)",
};

export const dataCurta = (iso: string) => new Intl.DateTimeFormat("pt-BR").format(new Date(iso));

export const numero = (n: number) => new Intl.NumberFormat("pt-BR").format(n);

export const soma = (contagens: Partial<Record<string, number>>) =>
  Object.values(contagens).reduce<number>((total, n) => total + (n ?? 0), 0);
