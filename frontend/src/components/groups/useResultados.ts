// Leituras da tela Resultados dos grupos (B17a): o resumo (todo membro), as 2 listas de um grupo (admin e editor) e os
// grupos do filtro. Sem polling e sem releitura por foco: muda só quando o filtro muda.
import { useInfiniteQuery, useQuery } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  listGruposDoWorkspace,
  waGroupInteractions,
  waGroupMovements,
  waGroupResultsSummary,
} from "@/lib/api";

export type FiltroResultados = { de: string; ate: string; grupoId: string | null };

const PARADO = { retry: false, refetchOnWindowFocus: false, refetchOnReconnect: false } as const;

/** Dia (AAAA-MM-DD) de agora no fuso. */
export function hojeNoFuso(fuso: string): string {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: fuso,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date());
}

export function somarDias(dia: string, n: number): string {
  const d = new Date(`${dia}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}

export function usePodeVerNomes() {
  const { role } = useWorkspace();
  return role === "admin" || role === "editor";
}

/** busca filtra no banco pelo nome (Link para o cliente). */
export function useGruposDoWorkspace(busca = "") {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  return useQuery({
    queryKey: ["resultados-grupos", ws, busca],
    queryFn: () => listGruposDoWorkspace(ws!, busca),
    enabled: Boolean(ws),
    ...PARADO,
  });
}

export function useResumoResultados(f: FiltroResultados) {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  return useQuery({
    queryKey: ["resultados-resumo", ws, f.de, f.ate, f.grupoId],
    queryFn: ({ signal }) => waGroupResultsSummary(ws!, f.de, f.ate, f.grupoId, signal),
    enabled: Boolean(ws),
    ...PARADO,
  });
}

export function useMovimentos(f: FiltroResultados, acao: "add" | "remove" | null, ativo: boolean) {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  return useInfiniteQuery({
    queryKey: ["resultados-movimentos", ws, f.grupoId, f.de, f.ate, acao],
    queryFn: ({ pageParam, signal }) =>
      waGroupMovements(ws!, f.grupoId!, f.de, f.ate, acao, pageParam, signal),
    initialPageParam: null as string | null,
    getNextPageParam: (p) => p.next,
    enabled: Boolean(ws && f.grupoId) && ativo,
    ...PARADO,
  });
}

export function useInteracoes(f: FiltroResultados, ativo: boolean) {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  return useInfiniteQuery({
    queryKey: ["resultados-interacoes", ws, f.grupoId, f.de, f.ate],
    queryFn: ({ pageParam, signal }) =>
      waGroupInteractions(ws!, f.grupoId!, f.de, f.ate, pageParam, signal),
    initialPageParam: null as string | null,
    getNextPageParam: (p) => p.next,
    enabled: Boolean(ws && f.grupoId) && ativo,
    ...PARADO,
  });
}

/** Segundos em horas e minutos ("2 h 15 min", "45 min", "menos de 1 min"). Arredonda para minutos antes de separar as
 *  horas: 3599 s é "1 h", não "0 h 60 min". */
export function duracao(segundos: number): string {
  if (segundos < 60) return "menos de 1 min";
  const total = Math.round(segundos / 60);
  const h = Math.floor(total / 60);
  const min = total % 60;
  if (h === 0) return `${min} min`;
  return min ? `${h} h ${min} min` : `${h} h`;
}
