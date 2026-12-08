import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import { ApiError, createTag, deleteTag, listTags, renameTag } from "@/lib/api";
import { useWorkspace } from "@/hooks/useWorkspace";

// Tags do workspace ativo. Trocar de workspace muda a chave e a lista recarrega.
export function useTags() {
  const { active, loading: workspaceLoading } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const queryKey = ["tags", workspaceId];

  const query = useQuery({
    queryKey,
    queryFn: () => listTags(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });

  const refresh = () => queryClient.invalidateQueries({ queryKey });
  // P0002: a tag sumiu (apagada em outra aba ou por outra pessoa); a lista é recarregada.
  const onError = (error: Error) => {
    if (error instanceof ApiError && error.code === "P0002") void refresh();
  };

  const create = useMutation({
    mutationFn: (name: string) => createTag(workspaceId!, name),
    onSuccess: refresh,
    onError,
  });
  const rename = useMutation({
    mutationFn: ({ id, name }: { id: string; name: string }) => renameTag(id, name),
    onSuccess: refresh,
    onError,
  });
  const remove = useMutation({
    mutationFn: (id: string) => deleteTag(id),
    onSuccess: refresh,
    onError,
  });

  return {
    tags: query.data ?? [],
    loading: workspaceLoading || query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
    create,
    rename,
    remove,
  };
}
