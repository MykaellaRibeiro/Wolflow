import { useQuery } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  dashboardKpis,
  emailCampaignRanking,
  emailDailyReport,
  kpisOverview,
  waDailyReport,
  waLinkRanking,
  type DiasDoPainel,
  type KpisOverview,
  type OrdemCampanhas,
  type PainelDias,
} from "@/lib/api";

type Periodo = KpisOverview["periodo"];

// Cache do painel: 1 min sem reler e sem releitura ao voltar à janela. Enquanto a leitura nova chega, o dado anterior
// fica na tela (esqueleto só quando não há dado anterior), mas só do mesmo workspace: o de outro nunca aparece.
const CACHE = { staleTime: 60_000, refetchOnWindowFocus: false, retry: false } as const;
const doMesmoWorkspace =
  (posicao: number, workspaceId: string | null) =>
  <T>(anterior: T | undefined, consulta: { queryKey: readonly unknown[] } | undefined) =>
    consulta?.queryKey[posicao] === workspaceId ? anterior : undefined;

// Painel dos 3 canais do workspace ativo (kpis_overview). O período (7, 30 ou 90 dias) é contado pelo backend no fuso
// do workspace; a tela só escolhe os dias.
export function usePainel(dias: PainelDias) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["painel", workspaceId, dias],
    queryFn: () => kpisOverview(workspaceId!, dias),
    enabled: Boolean(workspaceId),
    placeholderData: doMesmoWorkspace(1, workspaceId),
    ...CACHE,
  });
  return {
    data: query.data ?? null,
    loading: !workspaceId || query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
  };
}

// Os blocos detalhados usam o período devolvido pelo kpis_overview (de, até e fuso, lidos dentro da leitura): a chave
// é o bloco, o workspace e os dias (e a ordem, no ranking de campanhas), porque o "ate" do kpis_overview é o now() de
// cada leitura. Começam depois do kpis_overview, em paralelo entre si, cada um com o próprio carregando e erro; trocar
// de período cancela a leitura que ficou para trás (signal).
function useBloco<T>(
  nome: string,
  periodo: Periodo | null,
  ler: (ws: string, p: Periodo, signal: AbortSignal) => Promise<T>,
  ...extra: unknown[]
) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["painel", nome, workspaceId, periodo?.dias, ...extra],
    queryFn: ({ signal }) => ler(workspaceId!, periodo!, signal),
    enabled: Boolean(workspaceId && periodo),
    placeholderData: doMesmoWorkspace(2, workspaceId),
    ...CACHE,
  });
  return {
    data: query.data ?? null,
    loading: query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
  };
}

export function usePainelInstagram(periodo: Periodo | null) {
  return useBloco("instagram", periodo, dashboardKpis);
}

/** Dia do instante no fuso, em AAAA-MM-DD. */
const diaNoFuso = (iso: string, fuso: string) =>
  new Intl.DateTimeFormat("en-CA", {
    timeZone: fuso,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date(iso));

/** AAAA-MM-DD somado de n dias (conta no calendário, sem fuso). */
const somarDias = (dia: string, n: number) => {
  const d = new Date(`${dia}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
};

/** Dias das consultas da B14: p_to = hoje no fuso do workspace, p_from = hoje − (dias − 1). */
export function diasDoPainel(periodo: Periodo): DiasDoPainel {
  const ate = diaNoFuso(periodo.ate, periodo.fuso);
  return { de: somarDias(ate, -(periodo.dias - 1)), ate };
}

// Grupos: a série de envios e o ranking de links, cada um com o próprio estado.
export function usePainelGruposSerie(periodo: Periodo | null) {
  return useBloco("grupos-serie", periodo, (ws, p, signal) =>
    waDailyReport(ws, diasDoPainel(p), signal),
  );
}

export function usePainelLinks(periodo: Periodo | null) {
  return useBloco("grupos-links", periodo, (ws, p, signal) =>
    waLinkRanking(ws, diasDoPainel(p), signal),
  );
}

// E-mail: a série e o ranking de campanhas; trocar a ordem relê só o ranking (a ordem entra só na chave dele).
export function usePainelEmailSerie(periodo: Periodo | null) {
  return useBloco("email-serie", periodo, (ws, p, signal) =>
    emailDailyReport(ws, diasDoPainel(p), signal),
  );
}

export function usePainelCampanhas(periodo: Periodo | null, ordem: OrdemCampanhas) {
  return useBloco(
    "email-campanhas",
    periodo,
    (ws, p, signal) => emailCampaignRanking(ws, diasDoPainel(p), ordem, signal),
    ordem,
  );
}
