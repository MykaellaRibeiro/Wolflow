import { useEffect, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  getEmailTemplate,
  getFigmaImport,
  listEmailTemplates,
  requestFigmaImport,
  saveEmailTemplate,
  startFigmaImport,
  type EmailTemplate,
  type SaveTemplateInput,
} from "@/lib/api";

// Papel: esconder Novo, Salvar e Enviar teste de agent e viewer é só UX; quem barra é a Edge (403).
export function usePodeEditarTemplate() {
  const { role } = useWorkspace();
  return role === "admin" || role === "editor";
}

// Templates do workspace ativo. Trocar de workspace muda a chave e a lista recarrega.
export function useTemplates() {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["templates", workspaceId],
    queryFn: () => listEmailTemplates(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });
  return {
    items: query.data ?? [],
    loading: !workspaceId || query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
    timeZone: active?.timezone ?? "America/Sao_Paulo",
  };
}

// Um template pelo id (null = não existe neste workspace); id null = template novo, sem leitura.
export function useTemplate(id: string | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const query = useQuery({
    queryKey: ["template", workspaceId, id],
    queryFn: () => getEmailTemplate(workspaceId!, id!),
    enabled: Boolean(workspaceId && id),
    retry: false,
  });
  // O Salvar leva o workspace em que o editor abriu, nunca o ativo na hora da resposta.
  const salvar = useMutation({
    mutationFn: ({ workspaceId: ws, ...t }: SaveTemplateInput & { workspaceId: string }) =>
      saveEmailTemplate(ws, t),
    onSuccess: (r, { workspaceId: ws, name, source }) => {
      // O detalhe guardado passa a ter a revision nova: reabrir e salvar de novo não dá conflito.
      queryClient.setQueryData<EmailTemplate | null>(
        ["template", ws, r.id],
        (antigo) => antigo && { ...antigo, name, source, revision: r.revision },
      );
      void queryClient.invalidateQueries({ queryKey: ["templates", ws] });
    },
  });
  return {
    data: query.data ?? null,
    loading: id !== null && (!workspaceId || query.isPending),
    error: query.error,
    retry: () => void query.refetch(),
    salvar,
  };
}

const LEITURA_MS = 2_000;
const LIMITE_MS = 60_000;
const terminou = (status: string | undefined) => status === "done" || status === "failed";

// Importar do Figma: a RPC cria a importação, a Edge é chamada sem esperar e a tela lê a importação a cada 2 s por até
// 60 s. A leitura fica presa ao workspace em que começou; desmontar (fechar a janela, sair da tela) para a consulta.
export function useImportarFigma() {
  const { active } = useWorkspace();
  const queryClient = useQueryClient();
  const [importacao, setImportacao] = useState<{ ws: string; id: string } | null>(null);
  const [passouDoLimite, setPassouDoLimite] = useState(false);
  const iniciar = useMutation({
    mutationFn: async (link: string) => {
      const ws = active!.id;
      const id = await requestFigmaImport(ws, link);
      startFigmaImport(id);
      return { ws, id };
    },
    onSuccess: (nova) => {
      setPassouDoLimite(false);
      setImportacao(nova);
    },
  });
  const query = useQuery({
    queryKey: ["figma-import", importacao?.ws, importacao?.id],
    queryFn: () => getFigmaImport(importacao!.ws, importacao!.id),
    enabled: importacao !== null && !passouDoLimite,
    refetchInterval: (q) => (terminou(q.state.data?.status) ? false : LEITURA_MS),
    retry: false,
    gcTime: 0,
  });
  useEffect(() => {
    if (!importacao) return;
    const t = window.setTimeout(() => setPassouDoLimite(true), LIMITE_MS);
    return () => window.clearTimeout(t);
  }, [importacao]);
  const status = query.data?.status;
  // Pronto: a lista mostra o template novo ao voltar.
  useEffect(() => {
    if (status === "done" && importacao) {
      void queryClient.invalidateQueries({ queryKey: ["templates", importacao.ws] });
    }
  }, [status, importacao, queryClient]);
  return {
    iniciar,
    resultado: importacao ? (query.data ?? null) : null,
    acompanhando: importacao !== null && !terminou(status) && !passouDoLimite,
    demorando: importacao !== null && !terminou(status) && passouDoLimite,
    erroLeitura: query.error,
  };
}
