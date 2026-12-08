import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import {
  ApiError,
  createFlow,
  listFlows,
  setFlowStatus,
  type FlowListFilters,
  type FlowStatus,
} from "@/lib/api";
import { useWorkspace } from "@/hooks/useWorkspace";

// Fluxos do workspace ativo, uma página por vez (sem filtros: a lista não é lida, só as ações). Trocar de
// workspace muda a chave e a lista recarrega.
export function useFlows(filters?: FlowListFilters) {
  const { active, loading: workspaceLoading } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const queryKey = ["flows", workspaceId];

  const query = useQuery({
    queryKey: [...queryKey, filters],
    queryFn: () => listFlows(workspaceId!, filters!),
    enabled: Boolean(workspaceId && filters),
    // Trocar de página ou de filtro mantém a página anterior na tela até a nova chegar; de outro workspace, nunca.
    placeholderData: (anterior, consulta) =>
      consulta?.queryKey[1] === workspaceId ? anterior : undefined,
    retry: false,
  });

  const refresh = () => queryClient.invalidateQueries({ queryKey });
  // P0002 recarrega a lista: tira da tela a linha do fluxo que sumiu.
  const onError = (error: Error) => {
    if (error instanceof ApiError && error.code === "P0002") void refresh();
  };

  const create = useMutation({
    mutationFn: (name: string) => createFlow(workspaceId!, name),
    onSuccess: refresh,
    onError,
  });
  const changeStatus = useMutation({
    mutationFn: ({ id, status }: { id: string; status: FlowStatus }) => setFlowStatus(id, status),
    onSuccess: refresh,
    onError,
  });

  return {
    flows: query.data?.items ?? [],
    hasMore: query.data?.hasMore ?? false,
    loading: workspaceLoading || query.isPending,
    fetching: query.isFetching,
    error: query.error,
    retry: () => void query.refetch(),
    create,
    changeStatus,
  };
}
