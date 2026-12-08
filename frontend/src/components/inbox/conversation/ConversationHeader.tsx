import { CheckCircle2, ChevronLeft, Pause, Play, RotateCcw, UserRound } from "lucide-react";
import { Link } from "@tanstack/react-router";

import { BotaoSecundario, Etiqueta, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { Avatar } from "./Avatar";

export function ConversationHeader({
  nome,
  username,
  avatarUrl,
  resolvida,
  pausada,
  podePausar,
  pausando,
  erroPausa,
  onPausar,
  podeResolver,
  resolvendo,
  avisoResolver,
  erroResolver,
  onResolver,
  onVerContato,
}: {
  nome: string;
  username: string | null;
  avatarUrl: string | null;
  resolvida: boolean;
  pausada: boolean;
  podePausar: boolean;
  pausando: boolean;
  erroPausa: string | null;
  onPausar: () => void;
  podeResolver: boolean;
  /** Chamada em curso: true resolvendo, false reabrindo, null parado. */
  resolvendo: boolean | null;
  /** O banco devolveu false: já estava nesse estado ou o contato escreveu agora. */
  avisoResolver: boolean;
  erroResolver: string | null;
  onResolver: () => void;
  onVerContato: () => void;
}) {
  // Ocupado: o rótulo muda e o clique não chama de novo, sem esmaecer e sem perder o foco.
  const ocupado = resolvendo !== null;
  const reabrir = ocupado ? !resolvendo : resolvida;
  return (
    <div className="shrink-0 border-b">
      <div className="flex flex-wrap items-center gap-2.5 px-4 py-2.5">
        <Link
          to="/inbox"
          aria-label="Voltar à caixa de entrada"
          className={cn("grid size-9 shrink-0 place-items-center rounded-lg", foco)}
        >
          <ChevronLeft className="size-[18px]" aria-hidden />
        </Link>
        <Avatar nome={nome} url={avatarUrl} />
        <button
          type="button"
          onClick={onVerContato}
          className={cn("flex min-w-0 flex-col rounded-md text-left", foco)}
        >
          <span className="truncate font-display text-[19px] font-medium leading-tight text-title tracking-[-0.01em]">
            {nome}
          </span>
          {username && <span className="truncate text-xs text-subtle">{username}</span>}
        </button>
        <Etiqueta tom={resolvida ? "neutro" : "sucesso"}>
          {resolvida ? "Resolvida" : "Aberta"}
        </Etiqueta>
        <div className="ml-auto flex flex-wrap items-center gap-1.5">
          {podePausar && (
            <BotaoSecundario
              className="h-[34px] gap-1.5 px-3 text-[13px]"
              carregando={pausando}
              aria-pressed={pausada}
              onClick={onPausar}
            >
              {pausada ? (
                <Play className="size-3.5" aria-hidden />
              ) : (
                <Pause className="size-3.5" aria-hidden />
              )}
              {pausada ? "Voltar à automação" : "Pausar automação"}
            </BotaoSecundario>
          )}
          {podeResolver && (
            <BotaoSecundario
              className="h-[34px] gap-1.5 px-3 text-[13px]"
              aria-busy={ocupado || undefined}
              onClick={() => !ocupado && onResolver()}
            >
              {reabrir ? (
                <RotateCcw className="size-3.5" aria-hidden />
              ) : (
                <CheckCircle2 className="size-3.5" aria-hidden />
              )}
              {ocupado
                ? reabrir
                  ? "Reabrindo"
                  : "Resolvendo"
                : reabrir
                  ? "Reabrir"
                  : "Marcar como resolvida"}
            </BotaoSecundario>
          )}
          <BotaoSecundario
            aria-label="Ver contato"
            className="size-[34px] px-0 lg:hidden"
            onClick={onVerContato}
          >
            <UserRound className="size-4" strokeWidth={1.6} aria-hidden />
          </BotaoSecundario>
        </div>
      </div>
      {pausada && (
        <div className="bg-lavender px-4 py-2 text-xs font-medium text-primary">
          Automação pausada nesta conversa. A equipe responde até alguém voltar à automação.
        </div>
      )}
      {erroPausa && (
        <div className="px-4 py-2">
          <MensagemErro alerta>{erroPausa}</MensagemErro>
        </div>
      )}
      {erroResolver && (
        <div className="px-4 py-2">
          <MensagemErro alerta>{erroResolver}</MensagemErro>
        </div>
      )}
      {avisoResolver && (
        <p role="status" className="px-4 py-2 text-xs text-muted-foreground">
          Essa conversa já estava nesse estado ou recebeu uma mensagem agora e continua aberta.
        </p>
      )}
    </div>
  );
}
