// Leituras e ações do "Link para o cliente" (B22b): a lista dos links (todo papel), as campanhas que podem entrar e o
// criar. O token da resposta do criar nunca entra no cache: a janela guarda o endereço no próprio estado e some ao
// fechar.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  createClientReport,
  listCampanhasParaRelatorio,
  listClientReports,
  revokeResultsLink,
} from "@/lib/api";

const PARADO = { retry: false, refetchOnWindowFocus: false } as const;
const chaveLinks = (ws: string | null) => ["client-reports", ws] as const;

export function useLinksCliente() {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  return useQuery({
    queryKey: chaveLinks(ws),
    queryFn: () => listClientReports(ws!),
    enabled: Boolean(ws),
    ...PARADO,
  });
}

export function useCampanhasRelatorio(ativo: boolean) {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  return useQuery({
    queryKey: ["client-report-campaigns", ws],
    queryFn: () => listCampanhasParaRelatorio(ws!),
    enabled: Boolean(ws) && ativo,
    ...PARADO,
  });
}

/** Sem invalidar no sucesso: a lista relê quando a janela fecha (o endereço fica na tela até lá). gcTime 0: a resposta
 *  (com o token) sai do cache de mutations assim que a janela chama reset() (logo depois de guardar o endereço e ao
 *  fechar). */
export function useCriarLinkCliente() {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  return useMutation({
    mutationFn: (r: Parameters<typeof createClientReport>[1]) => createClientReport(ws!, r),
    gcTime: 0,
  });
}

export function useReleLinksCliente() {
  const { active } = useWorkspace();
  const queryClient = useQueryClient();
  return () => queryClient.invalidateQueries({ queryKey: chaveLinks(active?.id ?? null) });
}

export function useDesligarLinkCliente() {
  const rele = useReleLinksCliente();
  return useMutation({
    mutationFn: (linkId: string) => revokeResultsLink(linkId),
    onSettled: () => void rele(),
  });
}
