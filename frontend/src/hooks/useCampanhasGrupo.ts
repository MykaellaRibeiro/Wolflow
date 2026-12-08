import { useEffect, useRef } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  archiveGroupCampaign,
  controlGroupCampaign,
  getGroupCampaignReport,
  listGroupCampaigns,
  messageFor,
  saveGroupCampaign,
  scheduleGroupCampaign,
  subscribeGroupCampaigns,
  type AcaoCampanhaGrupo,
  type CampanhaGrupo,
  type CampanhaGrupoParaSalvar,
  type GroupCampaignCursor,
} from "@/lib/api";

const RELEITURA_MS = 15_000;

// Campanhas de grupo do workspace ativo, uma página por vez (cursor created_at + id).
export function useCampanhasGrupo(cursor: GroupCampaignCursor | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["campanhas-grupo", workspaceId, cursor],
    queryFn: () => listGroupCampaigns(workspaceId!, cursor),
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

// Uma campanha pelo report. Campanha de outro workspace (o usuário é membro dos dois) conta como não encontrada.
// Rodando, o report relê a cada 15 s (o resultado por grupo não gera evento).
export function useCampanhaGrupo(id: string) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["campanha-grupo", workspaceId, id],
    queryFn: async (): Promise<CampanhaGrupo> => {
      const c = await getGroupCampaignReport(id);
      if (c.workspaceId !== workspaceId) throw new ApiError("P0002", messageFor("P0002"));
      return c;
    },
    enabled: Boolean(workspaceId),
    refetchInterval: (q) => (q.state.data?.status === "running" ? RELEITURA_MS : false),
    retry: false,
  });
  return { query, workspaceId, timeZone: active?.timezone ?? "America/Sao_Paulo" };
}

// Realtime das campanhas enquanto a tela está aberta: a lista relê; no editor, evento da campanha aberta (draft_revision
// novo), das etapas dela ou dos disparos dela relê o report. Sai ao fechar a tela e ao trocar de workspace.
export function useCampanhasGrupoRealtime(detalheId?: string) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const detalhe = useRef(detalheId);
  detalhe.current = detalheId;

  useEffect(() => {
    if (!workspaceId) return;
    let vivo = true;
    let cancelar: (() => void) | null = null;
    void subscribeGroupCampaigns(workspaceId, ({ tabela, linha }) => {
      void queryClient.invalidateQueries({ queryKey: ["campanhas-grupo", workspaceId] });
      const id = detalhe.current;
      if (!id) return;
      const chave = ["campanha-grupo", workspaceId, id];
      const atual = queryClient.getQueryData<CampanhaGrupo>(chave);
      const daCampanha =
        (tabela === "wa_group_campaigns" &&
          linha["id"] === id &&
          (typeof linha["draft_revision"] !== "number" ||
            !atual ||
            linha["draft_revision"] !== atual.draftRevision)) ||
        (tabela === "wa_group_campaign_steps" && linha["campaign_id"] === id) ||
        (tabela === "wa_group_broadcasts" &&
          Boolean(atual?.etapas.some((e) => e.broadcastId && e.broadcastId === linha["id"])));
      if (daCampanha) void queryClient.invalidateQueries({ queryKey: chave });
    }).then((fn) => {
      if (vivo) cancelar = fn;
      else fn();
    });
    return () => {
      vivo = false;
      cancelar?.();
    };
  }, [workspaceId, queryClient]);
}

// Nova campanha: cria com nome, número e grupos, sem mensagens (o editor monta a sequência).
export function useCriarCampanhaGrupo() {
  const { active } = useWorkspace();
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (c: { name: string; waAccountId: string; groupIds: string[] }) =>
      saveGroupCampaign(
        null,
        {
          workspace_id: active!.id,
          name: c.name,
          wa_account_id: c.waAccountId,
          group_ids: c.groupIds,
          steps: [],
        },
        null,
      ),
    onSuccess: () =>
      queryClient.invalidateQueries({ queryKey: ["campanhas-grupo", active?.id ?? null] }),
  });
}

// Apagar (arquivar) uma campanha: a lista relê e a campanha sai dela (a leitura filtra as arquivadas).
export function useApagarCampanhaGrupo() {
  const { active } = useWorkspace();
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (id: string) => archiveGroupCampaign(id),
    onSettled: () =>
      queryClient.invalidateQueries({ queryKey: ["campanhas-grupo", active?.id ?? null] }),
  });
}

// Ações do editor sobre uma campanha: salvar (com o draft_revision mais recente), agendar e controlar.
export function useAcoesCampanhaGrupo(id: string) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const reler = () => {
    void queryClient.invalidateQueries({ queryKey: ["campanha-grupo", workspaceId, id] });
    void queryClient.invalidateQueries({ queryKey: ["campanhas-grupo", workspaceId] });
  };
  return {
    salvar: (payload: CampanhaGrupoParaSalvar, rev: number) => saveGroupCampaign(id, payload, rev),
    agendar: useMutation({ mutationFn: () => scheduleGroupCampaign(id), onSettled: reler }),
    controlar: useMutation({
      mutationFn: (acao: AcaoCampanhaGrupo) => controlGroupCampaign(id, acao),
      onSettled: reler,
    }),
    reler,
  };
}
