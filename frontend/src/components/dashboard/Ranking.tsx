// Ranking dos blocos (fluxos, links e campanhas): uma lista em todas as larguras, o nome em cima e os números embaixo.
// Cabe na metade direita do bloco sem rolagem lateral (#323) e o leitor de tela ouve o tipo antes do nome (#303).
import type { ReactNode } from "react";

import { Numeros, type ItemNumero } from "./Numeros";

export type ItemRanking = {
  id: string;
  nome: ReactNode;
  /** Ao lado do nome (ex.: o status da campanha). */
  extra?: ReactNode;
  numeros: ItemNumero[];
};

export function Ranking({
  rotulo,
  tipo,
  colunas,
  itens,
}: {
  /** Nome da lista para o leitor de tela (o título da parte). */
  rotulo: string;
  /** O que cada item é ("Fluxo", "Link", "Campanha"), lido antes do nome. */
  tipo: string;
  colunas: string;
  itens: ItemRanking[];
}) {
  return (
    <ul aria-label={rotulo} className="flex flex-col divide-y divide-border rounded-xl border">
      {itens.map((i) => (
        <li key={i.id} className="flex min-w-0 flex-col gap-2.5 px-3.5 py-3">
          <div className="flex min-w-0 flex-wrap items-center justify-between gap-x-3 gap-y-1.5">
            <span className="min-w-0 text-sm font-medium [overflow-wrap:anywhere]">
              <span className="sr-only">{tipo}: </span>
              {i.nome}
            </span>
            {i.extra}
          </div>
          <Numeros itens={i.numeros} tamanho="lista" colunas={colunas} />
        </li>
      ))}
    </ul>
  );
}
