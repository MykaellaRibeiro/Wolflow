import { useQuery, useQueryClient } from "@tanstack/react-query";

import { ApiError, listFailedJobs, retryJob } from "@/lib/api";
import { useWorkspace } from "@/hooks/useWorkspace";

// Falhas do workspace ativo. Trocar de workspace muda a chave e a lista recarrega.
export function useFailedJobs() {
  const { active, loading: workspaceLoading } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const queryKey = ["falhas", workspaceId];

  const query = useQuery({
    queryKey,
    queryFn: () => listFailedJobs(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });

  // Depois de um retry certo a lista não é recarregada na hora: a linha fica com o resultado.
  // P0002 (a tarefa sumiu) recarrega a lista.
  async function retry(jobId: number) {
    try {
      return await retryJob(jobId);
    } catch (error) {
      if (error instanceof ApiError && error.code === "P0002") {
        void queryClient.invalidateQueries({ queryKey });
      }
      throw error;
    }
  }

  return {
    jobs: query.data ?? [],
    loading: workspaceLoading || query.isPending,
    error: query.error,
    reload: () => void query.refetch(),
    retry,
  };
}
