import { useInfiniteQuery, useQueryClient, type InfiniteData } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  contactsList,
  type ContactChannel,
  type ContactListItem,
  type ContactPage,
} from "@/lib/api";

export type ContactListFilters = {
  channel: ContactChannel | null;
  search: string;
  tagIds: string[];
};

// Lista de contatos do workspace ativo pela contacts_list, página a página pelo next_cursor (o tamanho da página é
// do backend; a tela não conta itens). Ao juntar as páginas, o mesmo id aparece uma vez só (um contato criado entre
// uma página e outra pode repetir).
// Cada filtro (canal, busca e tags) é uma chave própria e começa sem cursor; o gcTime 0 descarta as páginas do filtro
// que saiu, então voltar a ele relê do início e nenhum next_cursor passa de um filtro a outro.
export function useContacts(filters: ContactListFilters) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();

  const { channel, search, tagIds } = filters;
  const queryKey = ["contacts", workspaceId, channel, search, tagIds];
  const query = useInfiniteQuery({
    queryKey,
    queryFn: ({ pageParam }) =>
      contactsList(workspaceId!, { channel, search, tagIds, cursor: pageParam }),
    initialPageParam: null as string | null,
    getNextPageParam: (last) => last.next_cursor,
    enabled: Boolean(workspaceId),
    retry: false,
    gcTime: 0,
  });

  const seen = new Set<string>();
  const items: ContactListItem[] = [];
  for (const page of query.data?.pages ?? []) {
    for (const item of page.items) {
      if (seen.has(item.id)) continue;
      seen.add(item.id);
      items.push(item);
    }
  }

  // Do início: descarta as páginas carregadas (cursor inválido, importação nova).
  const reset = () => queryClient.resetQueries({ queryKey: ["contacts", workspaceId] });

  // Relê um contato pela busca com o e-mail dele e troca o item no lugar, pelo id, sem recarregar a lista. Sem o
  // contato na releitura (ou com erro), recarrega do início. Devolve o contato relido, ou null.
  async function reler(c: ContactListItem): Promise<ContactListItem | null> {
    try {
      const page =
        workspaceId && c.email ? await contactsList(workspaceId, { search: c.email }) : null;
      const novo = page?.items.find((i) => i.id === c.id) ?? null;
      if (!novo) {
        void reset();
        return null;
      }
      queryClient.setQueryData<InfiniteData<ContactPage>>(queryKey, (data) =>
        data
          ? {
              ...data,
              pages: data.pages.map((p) => ({
                ...p,
                items: p.items.map((i) => (i.id === novo.id ? novo : i)),
              })),
            }
          : data,
      );
      return novo;
    } catch {
      void reset();
      return null;
    }
  }

  return {
    items,
    loading: query.isPending,
    // Erro da primeira página derruba a lista; erro do "Carregar mais" fica junto do botão.
    error: query.isFetchNextPageError ? null : query.error,
    moreError: query.isFetchNextPageError ? query.error : null,
    hasMore: query.hasNextPage,
    loadingMore: query.isFetchingNextPage,
    loadMore: () => void query.fetchNextPage(),
    retry: () => void query.refetch(),
    reset,
    reler,
  };
}
