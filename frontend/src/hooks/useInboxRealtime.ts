import { useEffect } from "react";
import { useQueryClient, type InfiniteData } from "@tanstack/react-query";

import { moverPeloRealtime } from "@/hooks/useKanbanMover";
import { useWorkspace } from "@/hooks/useWorkspace";
import { subscribeInbox, type Message } from "@/lib/api";

// Do UPDATE de messages só entram status, error_message e sent_at, e só os que vieram na linha; o resto da mensagem
// (inclusive o run embutido, que o payload não traz) fica como estava.
function atualizarMensagem(
  m: Message,
  row: Partial<Pick<Message, "status" | "error_message" | "sent_at">>,
): Message {
  return {
    ...m,
    ...(row.status !== undefined && { status: row.status }),
    ...(row.error_message !== undefined && { error_message: row.error_message }),
    ...(row.sent_at !== undefined && { sent_at: row.sent_at }),
  };
}

// Realtime da caixa de entrada no workspace ativo. Convenção das chaves do react-query:
// ["inbox", workspaceId, ...] (contadores e listas do kanban), ["conversation", workspaceId, id] e
// ["messages", workspaceId, id]. Quando o canal volta a SUBSCRIBED depois de uma queda, relê listas, contadores e a
// conversa aberta (o que chegou durante a queda não veio pelo canal).
// Mudança de conversa ou mensagem nova recarrega o que depende dela. A linha de conversations que chega
// já põe o card na coluna certa (status, pausa, atribuição e lead_engaged_at) antes da releitura. Mensagem que muda
// (B24, #334: pending que vira sent ou failed) atualiza só aquela linha no cache da conversa, sem reler.
export function useInboxRealtime() {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();

  useEffect(() => {
    if (!workspaceId) return;
    let vivo = true;
    let sair = () => {};
    void subscribeInbox(workspaceId, {
      onConversation: (row) => {
        moverPeloRealtime(queryClient, workspaceId, row);
        void queryClient.invalidateQueries({ queryKey: ["inbox", workspaceId] });
        if (row.id) {
          void queryClient.invalidateQueries({ queryKey: ["conversation", workspaceId, row.id] });
        }
      },
      onMessage: (row) => {
        void queryClient.invalidateQueries({ queryKey: ["inbox", workspaceId] });
        if (row.conversation_id) {
          void queryClient.invalidateQueries({
            queryKey: ["messages", workspaceId, row.conversation_id],
          });
          void queryClient.invalidateQueries({
            queryKey: ["conversation", workspaceId, row.conversation_id],
          });
        }
      },
      // Conversa que não está no cache (nem aberta nem lida antes): nada muda.
      onMessageUpdate: (row) => {
        if (!row.id || !row.conversation_id) return;
        queryClient.setQueryData<InfiniteData<Message[]>>(
          ["messages", workspaceId, row.conversation_id],
          (antes) =>
            antes && {
              ...antes,
              pages: antes.pages.map((page) =>
                page.map((m) => (m.id === row.id ? atualizarMensagem(m, row) : m)),
              ),
            },
        );
      },
      onReconectar: () => {
        void queryClient.invalidateQueries({ queryKey: ["inbox", workspaceId] });
        void queryClient.invalidateQueries({ queryKey: ["conversation", workspaceId] });
        void queryClient.invalidateQueries({ queryKey: ["messages", workspaceId] });
      },
    }).then((f) => {
      if (vivo) sair = f;
      else f();
    });
    return () => {
      vivo = false;
      sair();
    };
  }, [workspaceId, queryClient]);
}
