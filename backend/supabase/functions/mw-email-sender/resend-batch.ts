// Chamada de lote do Resend (B5.4b): POST /emails/batch com até 100 e-mails e Idempotency-Key do lote
// (resend.com/docs/api-reference/emails/send-batch-emails e /dashboard/emails/idempotency-keys, lidos em 14/10: a chave
// vale 24 h; mesma chave e mesmo corpo devolvem a resposta original sem reenviar; corpo diferente dá 409
// invalid_idempotent_request; chamada em andamento dá 409 concurrent_idempotent_requests). A chave do Resend só vai no
// header Authorization; nem a chave nem o corpo de resposta vão para log. Sem retry na chamada: o retry é do banco
// (email_campaign_batch_result), com a mesma chave e o mesmo corpo.
// Auditoria 15/11: x-batch-validation: strict explícito (1 endereço recusado recusa o lote todo; a B30 divide o lote).
import type { ResendResponse } from "../mw-email-domain/resend.ts";

export type BatchConfig = { apiKey: string; fetch: typeof fetch; timeoutMs: number; baseUrl?: string };
export type SendBatch = (idempotencyKey: string, body: string) => Promise<ResendResponse>;

const BASE_URL = "https://api.resend.com";
// User-Agent é obrigatório no Resend (sem ele, 403)
const USER_AGENT = "wolflow-mw-email-sender";

export function createBatchSender(cfg: BatchConfig): SendBatch {
  return async (idempotencyKey, body) => {
    if (!cfg.apiKey) throw new Error("MW_RESEND_API_KEY ausente");
    let res: Response;
    let text: string;
    try {
      res = await cfg.fetch(`${cfg.baseUrl ?? BASE_URL}/emails/batch`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${cfg.apiKey}`,
          "User-Agent": USER_AGENT,
          "content-type": "application/json",
          "Idempotency-Key": idempotencyKey,
          // auditoria 15/11: o modo de validação do lote explícito (o padrão do Resend; o SDK resend-node manda o mesmo)
          "x-batch-validation": "strict",
        },
        body,
        signal: AbortSignal.timeout(cfg.timeoutMs),
      });
      text = await res.text();
    } catch {
      // rede, timeout ou abort: resposta perdida (o lote repete com a mesma chave)
      return { status: null, body: null, retryAfter: null };
    }
    try {
      return { status: res.status, body: text ? JSON.parse(text) : null, retryAfter: null };
    } catch {
      return { status: res.status, body: null, retryAfter: null };
    }
  };
}
