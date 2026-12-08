import { useEffect, useState } from "react";
import { keepPreviousData, useInfiniteQuery, useQuery } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  getInboxCounters,
  listConversations,
  listIgMedia,
  type ConversationItem,
  type IgMedia,
  type InboxTab,
} from "@/lib/api";

// Kanban da caixa de entrada. Chaves ["inbox", workspaceId, ...]: o useInboxRealtime invalida tudo
// que começa assim, então conversa nova ou mudada sobe sozinha nas colunas e nos contadores.

export type InboxFilters = {
  accountId: string | null;
  flowId: string | null;
  mediaId: string | null;
  tagIds: string[];
  search: string;
};

export function useInboxCounters(accountId: string | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["inbox", workspaceId, "counters", accountId],
    queryFn: () => getInboxCounters(workspaceId!, accountId),
    enabled: Boolean(workspaceId),
    retry: false,
    // Trocar de conta não apaga o kanban: os números antigos ficam até os novos chegarem. Trocar de workspace mostra
    // o carregando: os números de outro workspace nunca ficam na tela.
    placeholderData: (anterior, consulta) =>
      consulta?.queryKey[1] === workspaceId ? keepPreviousData(anterior) : undefined,
  });
  return {
    counters: query.data ?? null,
    loading: query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
  };
}

// Uma coluna: 30 por página pelo next_cursor. Ao juntar as páginas, o mesmo id aparece uma vez só
// (uma conversa que mudou entre uma página e outra pode vir de novo na seguinte).
export function useInboxColumn(tab: InboxTab, filters: InboxFilters) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useInfiniteQuery({
    queryKey: ["inbox", workspaceId, "list", tab, filters],
    queryFn: ({ pageParam }) =>
      listConversations(workspaceId!, {
        accountId: filters.accountId,
        tab,
        flowId: filters.flowId,
        mediaId: filters.mediaId,
        tagIds: filters.tagIds,
        search: filters.search,
        cursor: pageParam,
      }),
    initialPageParam: null as string | null,
    getNextPageParam: (last) => last.next_cursor,
    enabled: Boolean(workspaceId),
    retry: false,
  });

  const seen = new Set<string>();
  const items: ConversationItem[] = [];
  for (const page of query.data?.pages ?? []) {
    for (const item of page.items) {
      if (seen.has(item.id)) continue;
      seen.add(item.id);
      items.push(item);
    }
  }

  return {
    items,
    loading: query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
    hasMore: query.hasNextPage,
    loadingMore: query.isFetchingNextPage,
    loadMore: () => void query.fetchNextPage(),
  };
}

const MAX_MEDIA_PAGES = 5;

// Imagem e legenda das pastas "Por post": procura cada media_id nas páginas de posts das contas,
// até achar todos ou acabar (no máximo 5 páginas por conta). Fora do prefixo "inbox" de propósito:
// o realtime recarregaria os posts a cada mensagem; a chave já muda quando aparece pasta nova.
export function usePostFolderMedia(accountIds: string[], mediaIds: string[]) {
  const accounts = [...accountIds].sort();
  const wanted = [...new Set(mediaIds)].sort();
  const query = useQuery({
    queryKey: ["ig-media-lookup", accounts, wanted],
    queryFn: async () => {
      const found = new Map<string, IgMedia>();
      for (const accountId of accounts) {
        let cursor: string | null = null;
        for (let i = 0; i < MAX_MEDIA_PAGES; i++) {
          const page = await listIgMedia(accountId, cursor);
          for (const m of page.items) if (wanted.includes(m.media_id)) found.set(m.media_id, m);
          cursor = page.next_cursor;
          if (!cursor || wanted.every((id) => found.has(id))) break;
        }
        if (wanted.every((id) => found.has(id))) break;
      }
      return found;
    },
    enabled: accounts.length > 0 && wanted.length > 0,
    retry: false,
    staleTime: 5 * 60_000,
  });
  return query.data ?? new Map<string, IgMedia>();
}

export function useDebounced<T>(value: T, ms = 300): T {
  const [debounced, setDebounced] = useState(value);
  useEffect(() => {
    const t = setTimeout(() => setDebounced(value), ms);
    return () => clearTimeout(t);
  }, [value, ms]);
  return debounced;
}
