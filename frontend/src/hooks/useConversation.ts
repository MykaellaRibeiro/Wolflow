import { useCallback, useEffect, useRef, useState } from "react";
import { useInfiniteQuery, useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  addContactTag,
  getContact,
  getConversation,
  listContactFieldValues,
  listContactTagIds,
  listConversations,
  listMessages,
  markConversationRead,
  removeContactTag,
  sendManualMessage,
  setAutomationPaused,
  setConversationResolved,
  type Message,
} from "@/lib/api";

const PAGINA = 50;

// Chaves com o workspace: a conversa de um workspace nunca é servida do cache em outro. Usadas também pelo
// useInboxRealtime: ["conversation", workspaceId, id], ["messages", workspaceId, id], ["inbox", workspaceId, ...].
export const conversationKey = (workspaceId: string | null, id: string) =>
  ["conversation", workspaceId, id] as const;
export const messagesKey = (workspaceId: string | null, id: string) =>
  ["messages", workspaceId, id] as const;

/** Só admin e agent respondem, pausam, resolvem, marcam como lida e editam tags. A regra de verdade
 *  está na RPC. */
export const canAnswer = (role: string | null) => role === "admin" || role === "agent";

export function useConversation(conversationId: string) {
  const { role, active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();

  // Conversa de outro workspace: getConversation devolve null (o filtro inclui o workspace ativo).
  const conversation = useQuery({
    queryKey: conversationKey(workspaceId, conversationId),
    queryFn: () => getConversation(workspaceId!, conversationId),
    enabled: Boolean(workspaceId),
    retry: false,
  });
  const contactId = conversation.data?.contact_id ?? null;

  const contact = useQuery({
    queryKey: ["contact", workspaceId, contactId],
    queryFn: () => getContact(workspaceId!, contactId!),
    enabled: Boolean(workspaceId && contactId),
    retry: false,
  });

  // Página 0 = as 50 mais novas; cada página seguinte vem antes da mais antiga já lida.
  const messages = useInfiniteQuery({
    queryKey: messagesKey(workspaceId, conversationId),
    queryFn: ({ pageParam }) => listMessages(workspaceId!, conversationId, pageParam),
    initialPageParam: null as string | null,
    getNextPageParam: (last: Message[]) =>
      last.length < PAGINA ? undefined : (last[0]?.created_at ?? undefined),
    enabled: Boolean(conversation.data),
    retry: false,
  });

  // Da mais antiga para a mais nova, sem repetir id (uma página recarregada pode se sobrepor).
  const lista: Message[] = [];
  const vistos = new Set<string>();
  for (const page of [...(messages.data?.pages ?? [])].reverse()) {
    for (const m of page) {
      if (vistos.has(m.id)) continue;
      vistos.add(m.id);
      lista.push(m);
    }
  }

  // Marca como lida ao abrir e quando chega mensagem com a conversa aberta. 42501 (papel) não é
  // erro para a tela; qualquer falha aqui só deixa o contador como está.
  const unread = conversation.data?.unread_count ?? 0;
  const lastInbound = conversation.data?.last_inbound_at ?? null;
  const marcado = useRef<string | null>(null);
  useEffect(() => {
    if (!canAnswer(role) || unread <= 0) return;
    const marca = `${conversationId}:${lastInbound ?? ""}`;
    if (marcado.current === marca) return;
    marcado.current = marca;
    markConversationRead(conversationId).then(
      () => {
        void queryClient.invalidateQueries({
          queryKey: conversationKey(workspaceId, conversationId),
        });
        if (workspaceId) void queryClient.invalidateQueries({ queryKey: ["inbox", workspaceId] });
      },
      () => {},
    );
  }, [role, unread, lastInbound, conversationId, workspaceId, queryClient]);

  const pause = useMutation({
    mutationFn: (paused: boolean) => setAutomationPaused(conversationId, paused),
    onSettled: () => {
      void queryClient.invalidateQueries({
        queryKey: conversationKey(workspaceId, conversationId),
      });
      if (workspaceId) void queryClient.invalidateQueries({ queryKey: ["inbox", workspaceId] });
    },
  });

  // Resolver ou reabrir: selo, kanban e contadores vêm do banco na releitura (e pelo Realtime). A
  // mutação só termina depois da releitura da conversa: o botão não volta ao rótulo antigo no meio.
  const resolve = useMutation({
    mutationFn: (resolved: boolean) => setConversationResolved(conversationId, resolved),
    onSettled: () =>
      Promise.all([
        queryClient.invalidateQueries({ queryKey: conversationKey(workspaceId, conversationId) }),
        workspaceId && queryClient.invalidateQueries({ queryKey: ["inbox", workspaceId] }),
      ]),
  });

  const send = useMutation({
    mutationFn: ({ body, clientMessageId }: { body: string; clientMessageId: string }) =>
      sendManualMessage(conversationId, body, clientMessageId),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: messagesKey(workspaceId, conversationId) });
      void queryClient.invalidateQueries({
        queryKey: conversationKey(workspaceId, conversationId),
      });
      if (workspaceId) void queryClient.invalidateQueries({ queryKey: ["inbox", workspaceId] });
    },
    onError: (error) => {
      // Janela, conta ou papel mudaram no servidor: recarrega a conversa para a caixa refletir.
      if (error instanceof ApiError && error.code === "22023") {
        void queryClient.invalidateQueries({
          queryKey: conversationKey(workspaceId, conversationId),
        });
      }
    },
  });

  return {
    role,
    conversation,
    contact,
    messages: {
      list: lista,
      loading: messages.isPending,
      error: messages.error,
      retry: () => void messages.refetch(),
      hasOlder: messages.hasNextPage,
      loadingOlder: messages.isFetchingNextPage,
      loadOlder: () => void messages.fetchNextPage(),
    },
    pause,
    resolve,
    send,
  };
}

type OperacaoTag = { tipo: "add" | "remove"; tagId: string };

/** Tags do contato. Cada mudança no seletor vira operações (add/remove) numa fila que sai uma de cada vez, na ordem
 *  dos cliques; a tela mostra a escolha na hora e, no fim da fila, relê as tags do servidor (o estado real). */
export function useContactTags(contactId: string | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const queryKey = ["contact-tags", workspaceId, contactId];
  const query = useQuery({
    queryKey,
    queryFn: () => listContactTagIds(workspaceId!, contactId!),
    enabled: Boolean(workspaceId && contactId),
    retry: false,
  });

  const fila = useRef<OperacaoTag[]>([]);
  const rodando = useRef(false);
  const [ocupado, setOcupado] = useState(false);
  const [error, setError] = useState<Error | null>(null);
  const chave = useRef(queryKey);
  chave.current = queryKey;

  const rodar = useCallback(async () => {
    if (rodando.current || !contactId) return;
    rodando.current = true;
    setOcupado(true);
    let erro: Error | null = null;
    while (fila.current.length) {
      const op = fila.current.shift()!;
      try {
        if (op.tipo === "add") await addContactTag(contactId, op.tagId);
        else await removeContactTag(contactId, op.tagId);
      } catch (e) {
        erro ??= e instanceof Error ? e : new Error(String(e));
      }
    }
    rodando.current = false;
    setOcupado(false);
    if (erro) setError(erro);
    await queryClient.invalidateQueries({ queryKey: chave.current });
    void queryClient.invalidateQueries({ queryKey: ["inbox"] });
  }, [contactId, queryClient]);

  const save = {
    mutate: ({ antes, depois }: { antes: string[]; depois: string[] }) => {
      // Durante a fila, uma releitura não pode trocar a escolha na tela pelo estado de antes.
      void queryClient.cancelQueries({ queryKey: chave.current });
      for (const tagId of depois.filter((t) => !antes.includes(t))) {
        fila.current.push({ tipo: "add", tagId });
      }
      for (const tagId of antes.filter((t) => !depois.includes(t))) {
        fila.current.push({ tipo: "remove", tagId });
      }
      queryClient.setQueryData(chave.current, depois);
      void rodar();
    },
    reset: () => setError(null),
    error,
    isPending: ocupado,
  };

  return { ids: query.data ?? [], loading: query.isPending, error: query.error, save };
}

export function useContactFieldValues(contactId: string | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  return useQuery({
    queryKey: ["contact-fields", workspaceId, contactId],
    queryFn: () => listContactFieldValues(workspaceId!, contactId!),
    enabled: Boolean(workspaceId && contactId),
    retry: false,
  });
}

/** Coluna da esquerda: primeira página da caixa (realtime recarrega pela chave ["inbox", ...]). */
export function useConversationList() {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  return useQuery({
    queryKey: ["inbox", workspaceId, "conversa-aberta"],
    queryFn: () => listConversations(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });
}
