import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import { listUnreadNotifications, markNotificationsRead } from "@/lib/api";

// Notificações não lidas do workspace ativo (sino). Trocar de workspace muda a chave e a lista recarrega.
export function useNotificacoes() {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const queryKey = ["notificacoes", workspaceId];

  const query = useQuery({
    queryKey,
    queryFn: () => listUnreadNotifications(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });

  // Marcar lida relê a lista: a notificação sai e o número do sino cai.
  const marcar = useMutation({
    mutationFn: (id: string) => markNotificationsRead(workspaceId!, [id]),
    onSuccess: () => queryClient.invalidateQueries({ queryKey }),
  });

  return {
    itens: query.data ?? [],
    loading: query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
    timeZone: active?.timezone ?? "America/Sao_Paulo",
    marcar,
  };
}
