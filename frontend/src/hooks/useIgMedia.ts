import { useInfiniteQuery } from "@tanstack/react-query";

import { listIgMedia } from "@/lib/api";

// Posts de uma conta do Instagram, página a página pelo next_cursor ("Carregar mais").
export function useIgMedia(accountId: string | null) {
  const query = useInfiniteQuery({
    queryKey: ["ig-media", accountId],
    queryFn: ({ pageParam }) => listIgMedia(accountId!, pageParam),
    initialPageParam: null as string | null,
    getNextPageParam: (last) => last.next_cursor,
    enabled: Boolean(accountId),
    retry: false,
  });

  return {
    posts: query.data?.pages.flatMap((p) => p.items) ?? [],
    loading: query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
    hasMore: query.hasNextPage,
    loadingMore: query.isFetchingNextPage,
    loadMore: () => void query.fetchNextPage(),
  };
}
