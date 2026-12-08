import { useEffect, useRef, useState } from "react";
import { Link, useNavigate } from "@tanstack/react-router";
import { MessageSquareOff } from "lucide-react";

import { Composer } from "@/components/inbox/conversation/Composer";
import { ContactPanel, ContactPanelSkeleton } from "@/components/inbox/conversation/ContactPanel";
import { ConversationHeader } from "@/components/inbox/conversation/ConversationHeader";
import {
  ConversationSidebar,
  ConversationSidebarSkeleton,
} from "@/components/inbox/conversation/ConversationSidebar";
import { arroba, nomeContato } from "@/components/inbox/conversation/formato";
import { MensagensEsqueleto, MessageThread } from "@/components/inbox/conversation/MessageThread";
import { BotaoPrincipal, EstadoErro, EstadoVazio, SemPermissao } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { canAnswer, useConversation } from "@/hooks/useConversation";
import { useInboxRealtime } from "@/hooks/useInboxRealtime";
import { useSession } from "@/hooks/useSession";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError } from "@/lib/api";

// As três colunas ocupam a área inteira do conteúdo: desfaz o respiro do <main> da casca.
const SANGRIA =
  "-m-[clamp(20px,4vw,40px)] flex h-[calc(100%_+_2*clamp(20px,4vw,40px))] min-h-0 flex-col";

const codigo = (e: unknown) => (e instanceof ApiError ? e.code : null);

function Esqueleto3Colunas() {
  return (
    <div className={SANGRIA} aria-busy="true">
      <div className="flex h-full min-h-0">
        <div className="hidden w-[290px] shrink-0 border-r md:block">
          <ConversationSidebarSkeleton />
        </div>
        <div className="flex min-w-0 flex-1 flex-col">
          <MensagensEsqueleto />
        </div>
        <div className="hidden w-[300px] shrink-0 border-l lg:block">
          <ContactPanelSkeleton />
        </div>
      </div>
    </div>
  );
}

export function ConversationPage({ conversationId }: { conversationId: string }) {
  useInboxRealtime();
  const { loading: carregandoWorkspace, active } = useWorkspace();
  const navigate = useNavigate();
  // Workspace em que a conversa foi aberta: trocar de workspace com ela aberta leva para a caixa.
  const workspaceDaConversa = useRef<string | null>(null);
  useEffect(() => {
    if (!active) return;
    workspaceDaConversa.current ??= active.id;
    if (workspaceDaConversa.current !== active.id) void navigate({ to: "/inbox", replace: true });
  }, [active, navigate]);
  const { user } = useSession();
  const { role, conversation, contact, messages, pause, resolve, send } =
    useConversation(conversationId);
  // Só no celular e entre md e lg: o chat ou o contato, um por vez.
  const [vista, setVista] = useState<"chat" | "contato">("chat");
  // Clique duplo antes do React redesenhar: a trava síncrona impede a segunda chamada.
  const resolvendo = useRef(false);

  if (carregandoWorkspace || conversation.isPending) return <Esqueleto3Colunas />;

  if (conversation.error instanceof ApiError && conversation.error.code === "42501") {
    return <SemPermissao texto={conversation.error.message} />;
  }
  if (codigo(conversation.error) === "P0002" || (!conversation.error && !conversation.data)) {
    return (
      <EstadoVazio
        icone={MessageSquareOff}
        texto="Essa conversa não existe mais."
        acao={
          <BotaoPrincipal asChild>
            <Link to="/inbox">Voltar à caixa de entrada</Link>
          </BotaoPrincipal>
        }
      />
    );
  }
  if (conversation.error || !conversation.data) {
    return (
      <EstadoErro
        texto={
          conversation.error instanceof ApiError
            ? conversation.error.message
            : "Não foi possível carregar a conversa. Tente de novo em instantes."
        }
        onTentar={() => void conversation.refetch()}
      />
    );
  }

  const c = conversation.data;
  // Sem permissão para ler as mensagens: nada de responder, pausar, resolver ou mexer nas tags (a regra está na RPC).
  const semLeitura = messages.error instanceof ApiError && messages.error.code === "42501";
  const podeResponder = canAnswer(role) && !semLeitura;
  const nome = contact.data ? nomeContato(contact.data) : "Contato";
  const usuario = arroba(contact.data?.username ?? null);
  const pausaErro = pause.error
    ? pause.error instanceof ApiError
      ? pause.error.message
      : "Não foi possível mudar a automação. Tente de novo em instantes."
    : null;
  const resolverErro = resolve.error
    ? resolve.error instanceof ApiError
      ? resolve.error.message
      : "Não foi possível concluir. Tente de novo em instantes."
    : null;
  const resolver = () => {
    if (resolvendo.current) return;
    resolvendo.current = true;
    resolve.mutate(c.status !== "closed", {
      onSettled: () => {
        resolvendo.current = false;
      },
    });
  };

  return (
    <div className={SANGRIA}>
      <div className="flex h-full min-h-0">
        <div className="rolagem-wf relative hidden w-[290px] shrink-0 flex-col overflow-y-auto border-r md:flex">
          <ConversationSidebar atualId={c.id} />
        </div>

        <section
          aria-label={`Conversa com ${nome}`}
          className={cn("min-w-0 flex-1 flex-col md:flex", vista === "chat" ? "flex" : "hidden")}
        >
          <ConversationHeader
            nome={nome}
            username={usuario === nome ? null : usuario}
            avatarUrl={contact.data?.avatar_url ?? null}
            resolvida={c.status === "closed"}
            pausada={c.automation_paused}
            podePausar={podeResponder}
            pausando={pause.isPending}
            erroPausa={pausaErro}
            onPausar={() => pause.mutate(!c.automation_paused)}
            podeResolver={podeResponder}
            resolvendo={resolve.isPending ? (resolve.variables ?? null) : null}
            avisoResolver={resolve.data === false}
            erroResolver={resolverErro}
            onResolver={resolver}
            onVerContato={() => setVista("contato")}
          />
          <MessageThread
            mensagens={messages.list}
            userId={user?.id ?? null}
            username={contact.data?.username ?? null}
            loading={messages.loading}
            error={messages.error}
            onRetry={messages.retry}
            hasOlder={messages.hasOlder}
            loadingOlder={messages.loadingOlder}
            onLoadOlder={messages.loadOlder}
          />
          {!semLeitura && (
            <Composer
              lastInboundAt={c.last_inbound_at}
              podeResponder={podeResponder}
              enviando={send.isPending}
              onEnviar={(body, clientMessageId) => send.mutateAsync({ body, clientMessageId })}
            />
          )}
        </section>

        <aside
          aria-label="Contato"
          className={cn(
            "rolagem-wf relative w-full shrink-0 overflow-y-auto border-l bg-background md:w-[300px] lg:block",
            vista === "contato" ? "block" : "hidden",
          )}
        >
          <ContactPanel
            contact={contact.data}
            loading={contact.isPending}
            error={contact.error}
            onRetry={() => void contact.refetch()}
            podeEditar={podeResponder}
            onVoltar={() => setVista("chat")}
          />
        </aside>
      </div>
    </div>
  );
}
