import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  emailSendStatus,
  estimateEmailCampaign,
  getCampaignUtm,
  getEmailCampaign,
  getEmailCampaignExclusions,
  getEmailCampaignReport,
  getEmailDomain,
  listEmailCampaigns,
  saveEmailCampaign,
  scheduleEmailCampaign,
  type CampanhaParaSalvar,
  type DestinatarioEmail,
  type EmailCampaign,
  type EmailCampaignCursor,
  type UtmTroca,
} from "@/lib/api";

export type RascunhoEmail = {
  campanha: EmailCampaign;
  tirados: DestinatarioEmail[];
  utm: UtmTroca | null;
};

// Rascunho para continuar editando (?rascunho=<id>): a campanha com a revisão atual, os tirados e a UTM gravada,
// lidos de novo a cada abertura (sem cache). null = não existe neste workspace; fora de rascunho, sem tirados nem UTM.
export function useRascunhoEmail(id: string | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  return useQuery({
    queryKey: ["campanha-email-rascunho", workspaceId, id],
    queryFn: async (): Promise<RascunhoEmail | null> => {
      const campanha = await getEmailCampaign(workspaceId!, id!);
      if (!campanha || campanha.status !== "draft") {
        return campanha && { campanha, tirados: [], utm: null };
      }
      const [tirados, utm] = await Promise.all([
        getEmailCampaignExclusions(campanha.id),
        getCampaignUtm("email_campaign", campanha.id),
      ]);
      return { campanha, tirados, utm };
    },
    enabled: Boolean(workspaceId && id),
    retry: false,
    gcTime: 0,
  });
}

// Papel: esconder criar e agendar de agent e viewer é só UX; quem barra é a RPC (42501).
export function usePodeCriarCampanha() {
  const { role } = useWorkspace();
  return role === "admin" || role === "editor";
}

// Campanhas do workspace ativo, uma página por vez (cursor created_at + id).
export function useCampanhas(cursor: EmailCampaignCursor | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["campanhas-email", workspaceId, cursor],
    queryFn: () => listEmailCampaigns(workspaceId!, cursor),
    enabled: Boolean(workspaceId),
    placeholderData: (anterior, consulta) =>
      consulta?.queryKey[1] === workspaceId ? anterior : undefined,
    retry: false,
  });
  return {
    items: query.data?.items ?? [],
    next: query.data?.next ?? null,
    loading: !workspaceId || query.isPending,
    fetching: query.isFetching,
    error: query.error,
    retry: () => void query.refetch(),
    timeZone: active?.timezone ?? "America/Sao_Paulo",
  };
}

const RELEITURA_MS = 15_000;
const andando = (status: string | undefined) => status === "scheduled" || status === "sending";

// Uma campanha pelo id (null = não existe neste workspace) e uma página do relatório (cursor "proximo"). Agendada ou
// enviando, as duas releem a cada 15 s (o status e os totais andam sozinhos).
export function useCampanha(id: string, after: string | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const campanha = useQuery({
    queryKey: ["campanha-email", workspaceId, id],
    queryFn: () => getEmailCampaign(workspaceId!, id),
    enabled: Boolean(workspaceId),
    refetchInterval: (q) => (andando(q.state.data?.status) ? RELEITURA_MS : false),
    retry: false,
  });
  const relatorio = useQuery({
    queryKey: ["campanha-email-relatorio", workspaceId, id, after],
    queryFn: () => getEmailCampaignReport(workspaceId!, id, after),
    enabled: Boolean(workspaceId && campanha.data),
    refetchInterval: andando(campanha.data?.status) ? RELEITURA_MS : false,
    placeholderData: (anterior, consulta) =>
      consulta?.queryKey[1] === workspaceId && consulta?.queryKey[2] === id ? anterior : undefined,
    retry: false,
  });
  return {
    campanha,
    relatorio,
    timeZone: active?.timezone ?? "America/Sao_Paulo",
  };
}

// Domínio de envio (mesma chave da seção de domínio em Configurações › E-mail): o bloqueio aparece antes de agendar.
export function useDominioEmail() {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  return useQuery({
    queryKey: ["email-domain", workspaceId],
    queryFn: () => getEmailDomain(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });
}

// Estado do envio de e-mail (B23): lido de novo a cada abertura da tela (staleTime 0) e depois de agendar
// (invalidação no useConfirmarCampanha); sem Realtime.
export function useStatusEnvio() {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  return useQuery({
    queryKey: ["email-send-status", workspaceId],
    queryFn: () => emailSendStatus(workspaceId!),
    enabled: Boolean(workspaceId),
    staleTime: 0,
    retry: false,
  });
}

// Contagem ao vivo da audiência pelas tags escolhidas. Trocar as tags não reaproveita a contagem de outra seleção:
// enquanto a nova carrega, a tela mostra o carregando.
export function useEstimativa(tagAny: string[]) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const tags = [...tagAny].sort();
  return useQuery({
    queryKey: ["campanha-email-estimativa", workspaceId, tags],
    queryFn: () => estimateEmailCampaign(workspaceId!, tags),
    enabled: Boolean(workspaceId) && tags.length > 0,
    retry: false,
  });
}

// Confirmar: salva o rascunho (cria ou atualiza) e agenda. O workspace é o do formulário.
export function useConfirmarCampanha(workspaceId: string) {
  const queryClient = useQueryClient();
  const salvar = useMutation({
    mutationFn: (c: CampanhaParaSalvar) => saveEmailCampaign(workspaceId, c),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["campanhas-email", workspaceId] }),
  });
  const agendar = useMutation({
    mutationFn: (a: { id: string; revision: number; local: string; timeZone: string }) =>
      scheduleEmailCampaign(a.id, a.revision, a.local, a.timeZone),
    onSuccess: () =>
      Promise.all([
        queryClient.invalidateQueries({ queryKey: ["campanhas-email", workspaceId] }),
        queryClient.invalidateQueries({ queryKey: ["email-send-status", workspaceId] }),
      ]),
  });
  // Recarregar depois do conflito de revisão: relê a campanha salva (a revisão e o status atuais).
  const reler = useMutation({
    mutationFn: (id: string) =>
      queryClient.fetchQuery({
        queryKey: ["campanha-email", workspaceId, id],
        queryFn: () => getEmailCampaign(workspaceId, id),
        staleTime: 0,
      }),
  });
  return { salvar, agendar, reler };
}
