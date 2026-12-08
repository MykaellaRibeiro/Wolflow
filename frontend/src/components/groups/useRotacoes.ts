// Leituras e ações dos grupos automáticos (B19a), por workspace. Esconder Editar e Pausar de agent e viewer é só UX:
// quem barra é a RPC (42501).
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  getRotation,
  listRotations,
  pauseRotation,
  saveRotation,
  type RotacaoParaSalvar,
} from "@/lib/api";

export function usePodeConfigurarRotacao() {
  const { role } = useWorkspace();
  return role === "admin" || role === "editor";
}

export function useRotacoes() {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  return useQuery({
    queryKey: ["rotacoes", workspaceId],
    queryFn: () => listRotations(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });
}

export function useRotacao(id: string) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  return useQuery({
    queryKey: ["rotacao", workspaceId, id],
    queryFn: () => getRotation(workspaceId!, id),
    enabled: Boolean(workspaceId),
    retry: false,
  });
}

function useReler() {
  const { active } = useWorkspace();
  const queryClient = useQueryClient();
  const workspaceId = active?.id ?? null;
  return (id: string) =>
    Promise.all([
      queryClient.invalidateQueries({ queryKey: ["rotacoes", workspaceId] }),
      queryClient.invalidateQueries({ queryKey: ["rotacao", workspaceId, id] }),
    ]);
}

export function useSalvarRotacao() {
  const { active } = useWorkspace();
  const reler = useReler();
  return useMutation({
    mutationFn: (r: RotacaoParaSalvar) => saveRotation(active!.id, r),
    onSuccess: (id) => reler(id),
  });
}

export function usePausarRotacao(id: string) {
  const { active } = useWorkspace();
  const reler = useReler();
  return useMutation({
    mutationFn: (pausar: boolean) => pauseRotation(active!.id, id, pausar),
    onSettled: () => reler(id),
  });
}
