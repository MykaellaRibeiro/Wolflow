import { useQuery } from "@tanstack/react-query";

import { listIgAccounts, startIgOauth } from "@/lib/api";
import { useWorkspace } from "@/hooks/useWorkspace";

// Contas do Instagram do workspace ativo. Trocar de workspace muda a chave e a lista recarrega.
export function useIgAccounts() {
  const { active, role, loading: workspaceLoading } = useWorkspace();
  const workspaceId = active?.id ?? null;

  const query = useQuery({
    queryKey: ["ig-accounts", workspaceId],
    queryFn: () => listIgAccounts(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });

  return {
    accounts: query.data ?? [],
    loading: workspaceLoading || query.isPending,
    error: query.error,
    reload: () => void query.refetch(),
    // Esconder "Conectar" para quem não é admin é só UX; quem barra é a Edge (403).
    isAdmin: role === "admin",
    startOauth: () => startIgOauth(workspaceId!),
  };
}
