import { useEffect, useRef } from "react";
import {
  useInfiniteQuery,
  useMutation,
  useQuery,
  useQueryClient,
  type InfiniteData,
} from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  changeWaGroupBroadcast,
  createWaGroupBroadcast,
  getWaGroupBroadcast,
  listWaGroupBroadcasts,
  listWaGroups,
  subscribeBroadcasts,
  type BroadcastCursor,
  type BroadcastListItem,
  type BroadcastRow,
  type NovoDisparo,
  type WaGroup,
  type WaGroupCursor,
  type WaPage,
} from "@/lib/api";

const RELEITURA_MS = 15_000;

// Papel: esconder criar, pausar, retomar e cancelar de agent e viewer é só UX; quem barra é a RPC (42501).
export function usePodeDisparar() {
  const { role } = useWorkspace();
  return role === "admin" || role === "editor";
}

// Lista de disparos do workspace ativo, uma página por vez (cursor created_at + id).
export function useDisparos(cursor: BroadcastCursor | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["disparos", workspaceId, cursor],
    queryFn: () => listWaGroupBroadcasts(workspaceId!, cursor),
    enabled: Boolean(workspaceId),
    placeholderData: (anterior, consulta) =>
      consulta?.queryKey[1] === workspaceId ? anterior : undefined,
    retry: false,
  });
  return {
    items: query.data?.items ?? [],
    next: query.data?.next ?? null,
    loading: !workspaceId || query.isPending,
    fetching: query.isFetching,
    error: query.error,
    retry: () => void query.refetch(),
    timeZone: active?.timezone ?? "America/Sao_Paulo",
  };
}

// Realtime da wa_group_broadcasts enquanto a tela está aberta: a cada evento, a linha da lista recebe status,
// pause_reason, failed_reason e horários; disparo novo (INSERT) relê a lista; o detalhe aberto chama o get de novo.
// A assinatura sai ao fechar a tela e ao trocar de workspace (a chave do efeito é o workspace).
export function useDisparosRealtime(detalheId?: string) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const detalhe = useRef(detalheId);
  detalhe.current = detalheId;

  useEffect(() => {
    if (!workspaceId) return;
    let vivo = true;
    let cancelar: (() => void) | null = null;
    const aplicar = (row: BroadcastRow) => {
      if (!row.id) return;
      let achou = false;
      queryClient.setQueriesData<{ items: BroadcastListItem[]; next: BroadcastCursor | null }>(
        { queryKey: ["disparos", workspaceId] },
        (data) =>
          data && {
            ...data,
            items: data.items.map((i) => {
              if (i.id !== row.id) return i;
              achou = true;
              return {
                ...i,
                ...(row.status !== undefined && { status: row.status }),
                ...(row.pause_reason !== undefined && { pause_reason: row.pause_reason ?? "" }),
                ...(row.failed_reason !== undefined && { failed_reason: row.failed_reason ?? "" }),
                ...(row.scheduled_at !== undefined && { scheduled_at: row.scheduled_at }),
                ...(row.started_at !== undefined && { started_at: row.started_at ?? "" }),
                ...(row.finished_at !== undefined && { finished_at: row.finished_at ?? "" }),
                ...(row.canceled_at !== undefined && { canceled_at: row.canceled_at ?? "" }),
              };
            }),
          },
      );
      // Disparo que a lista ainda não tem (criado agora) ou contagens novas: relê a lista.
      if (!achou) void queryClient.invalidateQueries({ queryKey: ["disparos", workspaceId] });
      if (detalhe.current && row.id === detalhe.current) {
        void queryClient.invalidateQueries({ queryKey: ["disparo", workspaceId, row.id] });
      }
    };
    void subscribeBroadcasts(workspaceId, aplicar).then((fn) => {
      if (vivo) cancelar = fn;
      else fn();
    });
    return () => {
      vivo = false;
      cancelar?.();
    };
  }, [workspaceId, queryClient]);
}

// Um disparo pelo id; enquanto estiver enviando, relê a cada 15 s.
export function useDisparo(id: string) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const queryKey = ["disparo", workspaceId, id];
  const query = useQuery({
    queryKey,
    // workspace_id do disparo diferente do ativo: P0002 (erro, sem data), então a releitura de 15 s nem começa.
    queryFn: () => getWaGroupBroadcast(workspaceId!, id),
    enabled: Boolean(workspaceId),
    refetchInterval: (q) => (q.state.data?.status === "sending" ? RELEITURA_MS : false),
    retry: false,
  });
  const acao = useMutation({
    mutationFn: (a: "pause" | "resume" | "cancel") => changeWaGroupBroadcast(a, id),
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey });
      void queryClient.invalidateQueries({ queryKey: ["disparos", workspaceId] });
    },
  });
  return {
    data: query.data ?? null,
    loading: !workspaceId || query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
    timeZone: active?.timezone ?? "America/Sao_Paulo",
    acao,
  };
}

// Grupos do número escolhido no novo disparo e na escolha de grupos das campanhas, página a página ("Carregar mais"),
// filtrados pela busca no banco. Trocar a busca recomeça da página 1: as páginas de outro termo do mesmo número saem do
// cache (só as que ninguém está lendo), então voltar a um termo não reaproveita cursor.
export function useGruposDoNumero(waAccountId: string | null, busca = "") {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  useEffect(() => {
    queryClient.removeQueries({
      queryKey: ["disparo-grupos", workspaceId, waAccountId],
      predicate: (q) => q.queryKey[3] !== busca && q.getObserversCount() === 0,
    });
  }, [queryClient, workspaceId, waAccountId, busca]);
  const query = useInfiniteQuery<
    WaPage<WaGroup, WaGroupCursor>,
    Error,
    InfiniteData<WaPage<WaGroup, WaGroupCursor>>,
    unknown[],
    WaGroupCursor | null
  >({
    queryKey: ["disparo-grupos", workspaceId, waAccountId, busca],
    queryFn: ({ pageParam }) => listWaGroups(workspaceId!, waAccountId!, pageParam, busca),
    initialPageParam: null,
    getNextPageParam: (ultima) => ultima.next,
    enabled: Boolean(workspaceId && waAccountId),
    retry: false,
  });
  return {
    grupos: query.data?.pages.flatMap((p) => p.items) ?? [],
    loading: query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
    hasMore: query.hasNextPage,
    loadingMore: query.isFetchingNextPage,
    loadMore: () => void query.fetchNextPage(),
  };
}

export function useCriarDisparo() {
  const { active } = useWorkspace();
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (d: Omit<NovoDisparo, "workspaceId">) =>
      createWaGroupBroadcast({ ...d, workspaceId: active!.id }),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["disparos", active?.id ?? null] }),
  });
}
