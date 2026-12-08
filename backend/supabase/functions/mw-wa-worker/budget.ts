// B4.2a2d (achado do Codex na B4.2a2b e B4.2a2c, 7959284): prazo ABSOLUTO por invocação do mw-wa-worker, contado da
// entrada. Cada chamada (banco, Evolution, Storage) recebe só o tempo que sobra, menos a reserva do que ainda tem de vir
// depois dela (gravar o resultado e o finish_job); o que não cabe não começa e o job é devolvido (reagendado ou com as
// partes de volta para pending), nunca cortado no meio. O finish_job sempre roda (é o que tira o job de running).
//   140 s de invocação (10 s abaixo dos 150 s do cron e da Edge no plano Free)
//   banco: até 10 s por chamada (statement_timeout de 8 s do PostgREST + rede); reserva de 20 s = resultado + finish
//   leitura na Evolution (connectionState, findGroupInfos, fetchInstances, fetchProfile, delete): pode ser encurtada,
//     com pelo menos 2 s; fetchAllGroups (lista inteira): pelo menos 60 s ou o padrão, se menor
//   envio (sendText, sendMedia, sendWhatsAppAudio): nunca encurtado; sem o prazo inteiro, não começa
export const INVOCATION_MS = 140_000;
export const DB_CALL_MS = 10_000;
export const MIN_DB_MS = 1_000;
export const RESULT_RESERVE_MS = 2 * DB_CALL_MS;
export const MIN_READ_MS = 2_000;
export const MIN_LIST_MS = 60_000;

// tempo de uma chamada: o padrão dela, limitado ao que sobra menos a reserva; null = não cabe (não começa). O mínimo
// nunca passa do próprio padrão
export function callMs(left: number, defaultMs: number, reserveMs: number, minMs: number): number | null {
  const ms = Math.min(defaultMs, left - reserveMs);
  return ms >= Math.min(minMs, defaultMs) && ms > 0 ? ms : null;
}
