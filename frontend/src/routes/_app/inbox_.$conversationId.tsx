import { createFileRoute } from "@tanstack/react-router";

import { ConversationPage } from "@/pages/Conversation";

// O "_" em inbox_ tira esta rota de dentro da lista (kanban) da caixa de entrada.
export const Route = createFileRoute("/_app/inbox_/$conversationId")({
  head: () => ({ meta: [{ title: "Conversa · WolFlow" }] }),
  component: ConversationRoute,
});

function ConversationRoute() {
  const { conversationId } = Route.useParams();
  return <ConversationPage key={conversationId} conversationId={conversationId} />;
}
