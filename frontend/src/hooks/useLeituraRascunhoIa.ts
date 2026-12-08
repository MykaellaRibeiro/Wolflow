import { useEffect, useRef } from "react";

// Ciclo comum do "Gerar com IA" (fluxos, useGerarComIa.ts, e campanhas, useGerarCampanhaIa.ts), tirado de
// useGerarComIa.ts:55-87: com um draft, lê a cada `intervaloMs` (2 s; o "Lançamento com IA" usa 4 s) até o prazo. `decidir` diz se a leitura encerrou (done ou failed);
// leitura que falha não encerra, a próxima tenta de novo. Passou do prazo: `aoDemorar` e a leitura para. Trocar o draft
// (fechar a janela) e desmontar também param.
export const LER_RASCUNHO_MS = 2_000;

export function useLeituraRascunhoIa<D>(
  draftId: string | null,
  prazoMs: number,
  ler: (draftId: string) => Promise<D | null>,
  decidir: (d: D) => boolean,
  aoDemorar: () => void,
  intervaloMs: number = LER_RASCUNHO_MS,
) {
  // As funções mudam a cada render; a leitura usa a mais nova sem reiniciar o prazo.
  const fns = useRef({ ler, decidir, aoDemorar });
  fns.current = { ler, decidir, aoDemorar };

  useEffect(() => {
    if (!draftId) return;
    let vivo = true;
    let timer: number | undefined;
    const fim = Date.now() + prazoMs;
    const passo = async () => {
      if (Date.now() >= fim) {
        fns.current.aoDemorar();
        return;
      }
      const d = await fns.current.ler(draftId).catch(() => null);
      if (!vivo) return;
      if (d && fns.current.decidir(d)) return;
      timer = window.setTimeout(() => void passo(), intervaloMs);
    };
    timer = window.setTimeout(() => void passo(), intervaloMs);
    return () => {
      vivo = false;
      window.clearTimeout(timer);
    };
  }, [draftId, prazoMs, intervaloMs]);
}
