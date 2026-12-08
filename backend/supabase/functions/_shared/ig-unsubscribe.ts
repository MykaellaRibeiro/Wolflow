// Cancelamento da assinatura dos webhooks de uma conta do Instagram no Meta (B42c, W100 e W108). Módulo próprio, sem
// nada do motor de fluxo: usado pelo job ig_unsubscribe do mw-job-worker (Desconectar) e pela mw-workspace-purge (passo
// instagram_meta da exclusão de empresa).
// Uma chamada DELETE graph.instagram.com/<v>/me/subscribed_apps com o token da conta no header, sem retry na chamada
// (quem repete é a fila). Só a assinatura da conta do cliente: nenhuma configuração do app muda. A chamada não está na
// documentação do Meta para o login pelo Instagram (docs/pendencias-tecnicas.md, B42c): o resultado real fica em
// ig_accounts.meta_unsubscribe_result.
// Resultado: cancelada (2xx com success) | token_vencido (código 190: o Meta já não entrega com esse token) |
// passageira (rede, prazo, 429, 5xx, códigos 1, 2, 4, 17, 32 e 613, 2xx sem success) | definitiva (o resto).
// Nunca devolve nem loga o token ou a mensagem do Meta: só o status e o código numérico.

const GRAPH_URL = "https://graph.instagram.com";
const DEFAULT_GRAPH_VERSION = "v26.0";
const TRANSIENT_CODES = new Set([1, 2, 4, 17, 32, 613]);

export type UnsubscribeResult =
  | { result: "cancelada" | "token_vencido" }
  | { result: "passageira" | "definitiva"; code: string };

export async function metaUnsubscribe(
  token: string,
  signal: AbortSignal,
  doFetch: typeof fetch,
  version = Deno.env.get("MW_META_GRAPH_VERSION") || DEFAULT_GRAPH_VERSION,
): Promise<UnsubscribeResult> {
  let res: Response;
  try {
    res = await doFetch(`${GRAPH_URL}/${version}/me/subscribed_apps`, {
      method: "DELETE",
      headers: { Authorization: `Bearer ${token}` },
      signal,
    });
  } catch {
    // rede ou prazo: a mensagem do erro não vai para log
    return { result: "passageira", code: "meta_rede" };
  }
  let body: unknown = null;
  try {
    body = await res.json();
  } catch {
    body = null;
  }
  if (res.ok) {
    const ok = isObj(body) && body.success === true;
    return ok ? { result: "cancelada" } : { result: "passageira", code: "meta_sem_success" };
  }
  const error = isObj(body) && isObj(body.error) ? body.error : {};
  const code = typeof error.code === "number" && Number.isInteger(error.code) ? error.code : undefined;
  if (code === 190) return { result: "token_vencido" };
  const status = Number.isInteger(res.status) && res.status >= 100 && res.status <= 599 ? res.status : 0;
  const label = `meta_${status}${code === undefined ? "" : `_${code}`}`.slice(0, 40);
  if ((code !== undefined && TRANSIENT_CODES.has(code)) || status === 429 || status >= 500) {
    return { result: "passageira", code: label };
  }
  return { result: "definitiva", code: label };
}

function isObj(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}
