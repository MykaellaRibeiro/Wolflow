import { Link } from "@tanstack/react-router";

import { BotaoSecundario, Esqueleto, MensagemErro } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useConversationList } from "@/hooks/useConversation";
import { ApiError } from "@/lib/api";
import { Avatar } from "./Avatar";
import { horaLista, nomeContato } from "./formato";

export function ConversationSidebarSkeleton() {
  return (
    <div className="flex flex-col gap-3 p-4" role="status" aria-label="Carregando conversas">
      {[0, 1, 2, 3, 4].map((i) => (
        <div key={i} className="flex gap-2.5">
          <Esqueleto className="size-9 rounded-full" />
          <div className="flex flex-1 flex-col gap-2">
            <Esqueleto className="h-3 w-3/5" />
            <Esqueleto className="h-2.5 w-4/5" />
          </div>
        </div>
      ))}
    </div>
  );
}

/** Coluna da esquerda no desktop: a primeira página da caixa, com a conversa aberta destacada. */
export function ConversationSidebar({ atualId }: { atualId: string }) {
  const lista = useConversationList();

  if (lista.isPending) return <ConversationSidebarSkeleton />;
  if (lista.error) {
    return (
      <div className="flex flex-col gap-2 p-4">
        <MensagemErro>
          {lista.error instanceof ApiError
            ? lista.error.message
            : "Não conseguimos carregar as conversas."}
        </MensagemErro>
        <BotaoSecundario
          className="h-8 self-start px-3 text-[13px]"
          onClick={() => void lista.refetch()}
        >
          Tentar de novo
        </BotaoSecundario>
      </div>
    );
  }
  if (lista.data.items.length === 0) {
    return (
      <p className="p-4 text-[13px] text-subtle">
        Nenhuma conversa na lista. Quando alguém mandar mensagem, ela aparece aqui.
      </p>
    );
  }

  return (
    <nav aria-label="Conversas">
      <ul>
        {lista.data.items.map((x) => {
          const nome = nomeContato({ name: x.contact_name, username: x.username });
          const atual = x.id === atualId;
          return (
            <li key={x.id}>
              <Link
                to="/inbox/$conversationId"
                params={{ conversationId: x.id }}
                aria-current={atual ? "page" : undefined}
                className={cn(
                  "flex items-center gap-2.5 border-b px-3.5 py-3 text-left outline-none hover:bg-lavender/60 focus-visible:bg-lavender focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring",
                  atual && "bg-lavender",
                )}
              >
                <Avatar nome={nome} url={x.avatar_url} />
                <span className="flex min-w-0 flex-1 flex-col">
                  <span className="flex justify-between gap-1.5">
                    <span className="truncate text-[13px] font-semibold">{nome}</span>
                    <span className="shrink-0 font-mono text-[11px] text-subtle">
                      {horaLista(x.last_message_at)}
                    </span>
                  </span>
                  <span className="truncate text-xs text-muted-foreground">
                    {x.last_message_preview ?? "Sem mensagens"}
                  </span>
                </span>
                {x.unread_count > 0 && !atual && (
                  <span className="size-2 shrink-0 rounded-full bg-flame">
                    <span className="sr-only">Não lida</span>
                  </span>
                )}
              </Link>
            </li>
          );
        })}
      </ul>
    </nav>
  );
}
