// Rótulos dos números de WhatsApp (valores de wa_accounts.status e status_reason do contrato da B4.1 a B4.2j).
import type { Tom } from "@/components/wolflow/base";
import { ApiError } from "@/lib/api";

export const LIMITE_NUMEROS = 3;
export const FRASE_LIMITE =
  "Este workspace já tem 3 números de WhatsApp. Desconecte um para conectar outro.";
export const ERRO_ACAO = "Não deu para concluir agora. Tente de novo em instantes.";

export const STATUS_NUMERO: Record<string, { rotulo: string; tom: Tom }> = {
  pending_qr: { rotulo: "Aguardando leitura do QR", tom: "flame" },
  connected: { rotulo: "Conectado", tom: "sucesso" },
  disconnected: { rotulo: "Desconectado", tom: "erro" },
};

// O status_reason nunca aparece cru: estes viram frase; os dois de número em uso já vêm como frase.
const MOTIVOS: Record<string, string> = {
  qr_expired: "O QR Code expirou. Gere outro.",
  qr_limit: "Muitas tentativas de leitura. Gere outro QR Code.",
  "número já conectado em outro workspace": "número já conectado em outro workspace",
  "número já conectado neste workspace": "número já conectado neste workspace",
  manual_disconnect: "Desconectado pelo administrador.",
  // B4.2i (Manywolf docs/recados-front.md:542-544): o número saiu do servidor de conexão; o Reconectar é o de sempre.
  instance_missing: "Leia o QR Code de novo para reconectar.",
};
export const motivo = (reason: string | null) =>
  (reason && MOTIVOS[reason]) || "Desconectado. Leia o QR Code de novo para reconectar.";

/** O nome do perfil quando ele não é o próprio telefone (comparando só os dígitos): o número aparece uma vez só. */
export function perfilAlemDoTelefone(n: { phone: string | null; profile_name: string | null }) {
  const perfil = n.profile_name?.trim();
  if (!perfil) return null;
  const digitos = perfil.replace(/\D/g, "");
  return n.phone && digitos !== "" && digitos === n.phone.replace(/\D/g, "") ? null : perfil;
}

/** Só dígitos (8 a 15). Brasil com DDD: +55 11 91234-5678; o resto, + e os dígitos. */
export function telefone(digitos: string): string {
  const br = digitos.match(/^55(\d{2})(\d{4,5})(\d{4})$/);
  return br ? `+55 ${br[1]} ${br[2]}-${br[3]}` : `+${digitos}`;
}

/** Data e hora no fuso do workspace. */
export const dataHora = (iso: string, timeZone: string) =>
  new Intl.DateTimeFormat("pt-BR", { dateStyle: "short", timeStyle: "short", timeZone }).format(
    new Date(iso),
  );

export const mensagem = (err: unknown) => (err instanceof ApiError ? err.message : ERRO_ACAO);
