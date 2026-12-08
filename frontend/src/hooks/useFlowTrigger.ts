import { useQuery } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import { getBoundMedia, getFlowTriggerState } from "@/lib/api";

// Estado do gatilho "No próximo post" na versão em vigor (flow_triggers) e o post vinculado (ig_media).
// Só lê com o fluxo ativo; o publicar recarrega pela chave ["flow-trigger", flowId].
export function useFlowTrigger(flowId: string, versionId: string | null, ativo: boolean) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const gatilho = useQuery({
    queryKey: ["flow-trigger", flowId, versionId],
    queryFn: () => getFlowTriggerState(workspaceId!, flowId, versionId!),
    enabled: ativo && Boolean(workspaceId && versionId),
    retry: false,
  });
  const vinculado = gatilho.data?.bound_media_id ?? null;
  const post = useQuery({
    queryKey: ["flow-trigger-media", workspaceId, vinculado],
    queryFn: () => getBoundMedia(workspaceId!, vinculado!),
    enabled: Boolean(workspaceId && vinculado),
    retry: false,
  });
  return { gatilho, post };
}
