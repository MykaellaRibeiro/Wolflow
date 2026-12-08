// Tags da audiência de e-mail (B28, email-4): só as que têm contato que recebe e-mail, com a contagem.
import { useQuery } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import { listEmailAudienceTags } from "@/lib/api";

export function useTagsEmail() {
  const { active, loading: workspaceLoading } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["tags-email", workspaceId],
    queryFn: () => listEmailAudienceTags(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });
  return {
    tags: query.data ?? [],
    loading: workspaceLoading || query.isPending,
    // Com a lista já na tela, o erro de uma releitura não derruba o formulário: quem releu decide.
    error: query.data ? null : query.error,
    retry: () => void query.refetch(),
    recarregar: () => query.refetch(),
  };
}
