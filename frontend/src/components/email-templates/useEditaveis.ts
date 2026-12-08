// Leituras e a troca da edição sem código (B26a): os editáveis do modelo salvo, a prévia marcada (pela revisão) e o
// "edit". O sucesso põe a lista nova no cache e relê o modelo (a aba Código abre com a versão nova).
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import {
  editTemplate,
  listTemplateEditables,
  previewTemplateMarcado,
  type Editaveis,
} from "@/lib/api";

const chaveEditaveis = (ws: string, id: string) => ["template-editaveis", ws, id] as const;

export function useEditaveis(workspaceId: string, templateId: string) {
  return useQuery({
    queryKey: chaveEditaveis(workspaceId, templateId),
    queryFn: () => listTemplateEditables(workspaceId, templateId),
    retry: false,
    refetchOnWindowFocus: false,
  });
}

export function usePreviaMarcada(workspaceId: string, templateId: string, revisao: number | null) {
  return useQuery({
    queryKey: ["template-previa-marcada", workspaceId, templateId, revisao],
    queryFn: () => previewTemplateMarcado(workspaceId, templateId),
    enabled: revisao !== null,
    retry: false,
    refetchOnWindowFocus: false,
    staleTime: Infinity,
  });
}

export function useEditarModelo(workspaceId: string, templateId: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (v: {
      revision: number;
      edits: { id: string; texto?: string; link?: string | null }[];
    }) => editTemplate(workspaceId, templateId, v.revision, v.edits),
    onSuccess: (novos: Editaveis) => {
      queryClient.setQueryData(chaveEditaveis(workspaceId, templateId), novos);
      void queryClient.invalidateQueries({ queryKey: ["template", workspaceId, templateId] });
      // A miniatura da lista de modelos muda junto.
      void queryClient.invalidateQueries({ queryKey: ["templates", workspaceId] });
    },
  });
}

/** 409 "Recarregar": relê a lista (e, pela revisão nova, a prévia marcada). */
export function useRecarregarEditaveis(workspaceId: string, templateId: string) {
  const queryClient = useQueryClient();
  return () =>
    Promise.all([
      queryClient.invalidateQueries({ queryKey: chaveEditaveis(workspaceId, templateId) }),
      queryClient.invalidateQueries({ queryKey: ["template", workspaceId, templateId] }),
    ]);
}
