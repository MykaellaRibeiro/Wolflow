import { useEffect, useLayoutEffect, useRef } from "react";
import { AlertCircle, Loader2, Paperclip, Zap } from "lucide-react";

import {
  Balao,
  BotaoSecundario,
  Esqueleto,
  EstadoErro,
  SemPermissao,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { ApiError, type Message } from "@/lib/api";
import { horaMensagem } from "./formato";
import { MidiaMensagem } from "./MidiaMensagem";

const ENVIADA = new Set(["sent", "delivered", "read"]);
// Falha sem motivo do banco (error_message vazio).
const NAO_ENTREGUE = "Não foi entregue.";

// Sem media_type e sem texto: como antes, "Arquivo".
const ARQUIVO = { rotulo: "Arquivo", icone: Paperclip };

type Autor = "contato" | "equipe" | "automacao";
// Equipe = saída com sent_by (quem respondeu); automação = saída sem sent_by. O run_id (legível desde a B24a) só é
// usado para a espera do run, abaixo.
const autorDe = (m: Message): Autor =>
  m.direction === "inbound" ? "contato" : m.sent_by ? "equipe" : "automacao";

function LinhaMensagem({
  m,
  userId,
  username,
}: {
  m: Message;
  userId: string | null;
  username: string | null;
}) {
  const autor = autorDe(m);
  const recebida = autor === "contato";
  const falhou = m.status === "failed";
  // B24: a mensagem do fluxo fica pending enquanto o run espera a resposta (waiting_input). Sem run ou com o run em
  // outro status, pending segue "Enviando". Na falha, o error_message vem pronto do banco (prazo vencido ou fluxo
  // pausado ou arquivado durante a espera) e aparece como veio.
  const aguardando = !recebida && m.status === "pending" && m.run?.status === "waiting_input";
  const enviando = !recebida && !aguardando && (m.status === "pending" || m.status === "sending");
  // Confirmada pelo provedor (messages_status_check: sent, delivered, read).
  const enviada = !recebida && ENVIADA.has(m.status);
  const motivo = m.error_message?.trim() || NAO_ENTREGUE;
  const texto = m.body?.trim() ? m.body : null;
  // media_type nulo e sem texto: "Arquivo", como antes. Com media_type, o cartão do anexo (MidiaMensagem).
  const arquivo = !m.media_type && !texto;
  const hora = horaMensagem(m.sent_at ?? m.created_at);
  const quem =
    autor === "automacao"
      ? "Automação"
      : autor === "equipe"
        ? m.sent_by && m.sent_by === userId
          ? "Você"
          : "Equipe"
        : null;

  return (
    <li
      className={cn(
        "flex max-w-[min(78%,520px)] flex-col gap-1",
        recebida ? "items-start self-start" : "items-end self-end",
      )}
    >
      <Balao autor={autor} className={cn(falhou && "opacity-60")}>
        {m.media_type && (
          <MidiaMensagem
            mediaType={m.media_type}
            attachments={m.attachments}
            username={username}
            enviada={!recebida}
          />
        )}
        {arquivo && (
          <span className="flex items-center gap-2 italic">
            <ARQUIVO.icone className="size-4" strokeWidth={1.5} aria-hidden />
            {ARQUIVO.rotulo}
          </span>
        )}
        {texto && (
          <span className={cn("block whitespace-pre-wrap", m.media_type && "mt-2.5")}>{texto}</span>
        )}
      </Balao>
      <span
        className={cn(
          "flex items-center gap-1 px-1.5 font-mono text-[11px]",
          autor === "automacao" ? "text-primary" : "text-subtle",
        )}
      >
        {autor === "automacao" && <Zap className="size-[11px]" strokeWidth={1.8} aria-hidden />}
        {quem ? `${quem} · ${hora}` : hora}
        {enviando && " · Enviando"}
        {aguardando && " · Aguardando a pessoa responder"}
        {enviada && " · Enviado"}
      </span>
      {falhou && (
        <span className="flex items-start gap-1 px-1.5 text-right text-xs text-destructive">
          <AlertCircle className="mt-px size-3 shrink-0" strokeWidth={2} aria-hidden />
          {/* O motivo vem do provedor e pode ser longo: duas linhas na tela, o texto inteiro no title. */}
          <span className="line-clamp-2 break-words" title={motivo}>
            {motivo}
          </span>
        </span>
      )}
    </li>
  );
}

const FORMAS = ["w-1/2 self-start", "w-2/5 self-end", "w-3/5 self-start", "w-1/3 self-end"];

export function MensagensEsqueleto() {
  return (
    <div className="flex flex-1 flex-col gap-4 p-5" role="status" aria-label="Carregando mensagens">
      {FORMAS.map((k) => (
        <Esqueleto key={k} className={cn("h-11 rounded-[18px]", k)} />
      ))}
    </div>
  );
}

export function MessageThread({
  mensagens,
  userId,
  username = null,
  loading,
  error,
  onRetry,
  hasOlder,
  loadingOlder,
  onLoadOlder,
}: {
  mensagens: Message[];
  userId: string | null;
  /** Username do contato: destino do "Abrir no Instagram" quando o anexo não traz link válido. */
  username?: string | null;
  loading: boolean;
  error: Error | null;
  onRetry: () => void;
  hasOlder: boolean;
  loadingOlder: boolean;
  onLoadOlder: () => void;
}) {
  const caixa = useRef<HTMLDivElement>(null);
  const noFim = useRef(true);
  const primeira = useRef<string | null>(null);
  const ultima = useRef<string | null>(null);
  const altura = useRef(0);

  // Mensagem nova no fim: desce se a pessoa já estava no fim. Antigas no começo: mantém a posição.
  useLayoutEffect(() => {
    const el = caixa.current;
    if (!el) return;
    const p = mensagens[0]?.id ?? null;
    const u = mensagens.at(-1)?.id ?? null;
    if (u !== ultima.current && (ultima.current === null || noFim.current)) {
      el.scrollTop = el.scrollHeight;
    } else if (p !== primeira.current && u === ultima.current) {
      el.scrollTop += el.scrollHeight - altura.current;
    }
    primeira.current = p;
    ultima.current = u;
    altura.current = el.scrollHeight;
  });

  // Imagem que termina de carregar cresce o balão: se a pessoa estava no fim, a última mensagem continua à vista.
  // O load da imagem não sobe pelo DOM; a captura no contêiner pega o de qualquer imagem da conversa.
  const temCaixa = !loading && !error;
  useEffect(() => {
    const el = caixa.current;
    if (!el) return;
    const carregou = (e: Event) => {
      if (!(e.target instanceof HTMLImageElement) || !noFim.current) return;
      el.scrollTop = el.scrollHeight;
      altura.current = el.scrollHeight;
    };
    el.addEventListener("load", carregou, true);
    return () => el.removeEventListener("load", carregou, true);
  }, [temCaixa]);

  if (loading) return <MensagensEsqueleto />;
  if (error instanceof ApiError && error.code === "42501") {
    return (
      <div className="flex-1 p-5">
        <SemPermissao texto={error.message} />
      </div>
    );
  }
  if (error) {
    return (
      <div className="flex-1 p-5">
        <EstadoErro
          texto={
            error instanceof ApiError
              ? error.message
              : "Não conseguimos carregar as mensagens desta conversa. Tente de novo."
          }
          onTentar={onRetry}
        />
      </div>
    );
  }

  return (
    <div
      ref={caixa}
      onScroll={(e) => {
        const el = e.currentTarget;
        noFim.current = el.scrollHeight - el.scrollTop - el.clientHeight < 80;
        altura.current = el.scrollHeight;
      }}
      className="rolagem-wf relative flex min-h-0 flex-1 flex-col overflow-y-auto px-4 py-5"
      data-testid="mensagens"
    >
      {hasOlder && (
        <BotaoSecundario
          className="mb-4 h-8 shrink-0 self-center px-3 text-[13px]"
          carregando={loadingOlder}
          onClick={onLoadOlder}
        >
          {loadingOlder && <Loader2 className="size-3.5 animate-spin" aria-hidden />}
          {loadingOlder ? "Carregando" : "Ver mensagens anteriores"}
        </BotaoSecundario>
      )}
      {mensagens.length === 0 ? (
        <p className="m-auto max-w-[320px] text-pretty text-center text-[13px] text-subtle">
          Nenhuma mensagem nesta conversa ainda. Quando o contato escrever, ela aparece aqui.
        </p>
      ) : (
        <ol className="flex flex-col gap-3.5" aria-label="Mensagens" aria-live="polite">
          {mensagens.map((m) => (
            <LinhaMensagem key={m.id} m={m} userId={userId} username={username} />
          ))}
        </ol>
      )}
    </div>
  );
}
