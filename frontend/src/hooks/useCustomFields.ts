import { useQuery } from "@tanstack/react-query";

import { listCustomFields } from "@/lib/api";
import { useWorkspace } from "@/hooks/useWorkspace";

// Campos personalizados do workspace ativo (ação "Preencher campo" do fluxo).
export function useCustomFields() {
  const { active, loading: workspaceLoading } = useWorkspace();
  const workspaceId = active?.id ?? null;

  const query = useQuery({
    queryKey: ["custom-fields", workspaceId],
    queryFn: () => listCustomFields(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });

  return {
    fields: query.data ?? [],
    loading: workspaceLoading || query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
  };
}
