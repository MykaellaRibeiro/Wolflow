// Card do kanban (docs/design/CaixaEntrada.tsx): avatar ou iniciais, nome e @, hora, prévia da última
// mensagem, tags e não lidas. Clique abre a conversa. Quem pode mover (admin e agent) arrasta o card
// (arrastar não abre) ou usa "Mover para", o caminho do teclado e do celular.
import { useState, type DragEvent } from "react";
import { Link } from "@tanstack/react-router";
import { ArrowRightLeft, GitBranch, Image as ImageIcon, Loader2, PauseCircle } from "lucide-react";

import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { ChipTag, foco } from "@/components/wolflow/base";
import { nomeContato } from "@/components/inbox/conversation/formato";
import { cn } from "@/components/wolflow/cn";
import { NOME_COLUNA } from "@/hooks/useKanbanMover";
import type { ConversationItem, InboxTab } from "@/lib/api";

export type MoverCard = {
  pendente: boolean;
  /** Só as colunas permitidas para este card. */
  destinos: InboxTab[];
  onMover: (para: InboxTab) => void;
  onDragStart: () => void;
  onDragEnd: (e: DragEvent) => void;
};

const DIA = 86_400_000;

// Hoje: HH:MM. Ontem: "ontem". Na semana: dia da semana. Antes: dd/mm.
function quando(iso: string | null, agora = new Date()): string | null {
  if (!iso) return null;
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return null;
  const inicioHoje = new Date(agora.getFullYear(), agora.getMonth(), agora.getDate()).getTime();
  const t = d.getTime();
  if (t >= inicioHoje) {
    return new Intl.DateTimeFormat("pt-BR", { hour: "2-digit", minute: "2-digit" }).format(d);
  }
  if (t >= inicioHoje - DIA) return "ontem";
  if (t >= inicioHoje - 6 * DIA) {
    return new Intl.DateTimeFormat("pt-BR", { weekday: "short" }).format(d).replace(".", "");
  }
  return new Intl.DateTimeFormat("pt-BR", { day: "2-digit", month: "2-digit" }).format(d);
}

function iniciais(nome: string) {
  const partes = nome.replace(/^@/, "").trim().split(/\s+/).filter(Boolean);
  if (partes.length >= 2) return (partes[0]![0]! + partes[1]![0]!).toUpperCase();
  return (partes[0] ?? "?").slice(0, 2).toUpperCase();
}

function Avatar({ url, nome }: { url: string | null; nome: string }) {
  const [falhou, setFalhou] = useState(false);
  if (url && !falhou) {
    return (
      <img
        src={url}
        alt=""
        onError={() => setFalhou(true)}
        className="size-[34px] shrink-0 rounded-full bg-muted object-cover"
      />
    );
  }
  return (
    <span
      aria-hidden
      className="grid size-[34px] shrink-0 place-items-center rounded-full bg-primary text-xs font-semibold text-primary-foreground"
    >
      {iniciais(nome)}
    </span>
  );
}

export function CardConversa({ c, mover }: { c: ConversationItem; mover: MoverCard | null }) {
  const arroba = c.username ? `@${c.username}` : null;
  const nome = nomeContato({ name: c.contact_name, username: c.username });
  const hora = quando(c.last_message_at);
  const naoLidas = c.unread_count > 0;
  const origem = c.origin;

  return (
    <div className="relative" aria-busy={mover?.pendente || undefined}>
      <Link
        to="/inbox/$conversationId"
        params={{ conversationId: c.id }}
        draggable={Boolean(mover)}
        onDragStart={(e) => {
          if (!mover) return;
          e.dataTransfer.effectAllowed = "move";
          e.dataTransfer.setData("application/x-wolflow-conversa", c.id);
          mover.onDragStart();
        }}
        onDragEnd={(e) => mover?.onDragEnd(e)}
        className={cn(
          "relative flex flex-col gap-2 rounded-xl bg-card p-3 shadow-card transition-transform hover:-translate-y-px motion-reduce:transition-none",
          mover && "cursor-grab active:cursor-grabbing",
          foco,
        )}
      >
        <div className={cn("flex items-center gap-2.5", mover && "pr-8")}>
          <Avatar url={c.avatar_url} nome={nome} />
          <div className="flex min-w-0 flex-1 flex-col">
            <span className="truncate text-[13px] font-semibold">{nome}</span>
            {arroba && nome !== arroba && (
              <span className="truncate text-xs text-subtle">{arroba}</span>
            )}
          </div>
          {hora && c.last_message_at && (
            <time
              dateTime={c.last_message_at}
              className="self-start font-mono text-[11px] text-subtle"
            >
              {hora}
            </time>
          )}
        </div>

        {c.last_message_preview ? (
          <span
            className={cn(
              "line-clamp-2 text-[13px] [overflow-wrap:anywhere]",
              naoLidas ? "font-medium text-foreground" : "text-muted-foreground",
            )}
          >
            {c.last_message_preview}
          </span>
        ) : (
          <span className="text-[13px] italic text-subtle">Sem mensagens ainda</span>
        )}

        {origem && (origem.flow_name || origem.media_id) && (
          <span className="flex min-w-0 items-center gap-1.5 text-xs text-subtle">
            {origem.flow_name ? (
              <>
                <GitBranch className="size-3.5 shrink-0" strokeWidth={1.5} aria-hidden />
                <span className="truncate">Fluxo {origem.flow_name}</span>
              </>
            ) : (
              <>
                <ImageIcon className="size-3.5 shrink-0" strokeWidth={1.5} aria-hidden />
                <span className="truncate">Comentou num post</span>
              </>
            )}
          </span>
        )}

        {(c.tags.length > 0 || naoLidas || c.automation_paused) && (
          <div className="flex flex-wrap items-center gap-1">
            {c.tags.map((t) => (
              <ChipTag key={t.id}>{t.name}</ChipTag>
            ))}
            {c.automation_paused && (
              <span className="inline-flex h-5 items-center gap-1 rounded-chip bg-warning-soft px-2 text-[11px] text-warning">
                <PauseCircle className="size-3" strokeWidth={1.8} aria-hidden />
                Automação pausada
              </span>
            )}
            {naoLidas && (
              <span className="ml-auto inline-flex items-center gap-1.5">
                <span className="font-mono text-[11px] text-flame-foreground" aria-hidden>
                  {c.unread_count}
                </span>
                <span aria-hidden className="size-2 rounded-full bg-flame" />
                <span className="sr-only">
                  {c.unread_count === 1
                    ? "1 mensagem não lida"
                    : `${c.unread_count} mensagens não lidas`}
                </span>
              </span>
            )}
          </div>
        )}
      </Link>
      {mover && (
        <div className="absolute right-2 top-2 flex items-center gap-1">
          {mover.pendente && (
            <Loader2
              className="size-3.5 animate-spin text-subtle motion-reduce:animate-none"
              strokeWidth={1.8}
              aria-label="Movendo"
            />
          )}
          <DropdownMenu>
            <DropdownMenuTrigger
              aria-label={`Mover conversa com ${arroba ?? nome}`}
              disabled={mover.pendente}
              className={cn(
                "grid size-7 place-items-center rounded-lg text-muted-foreground hover:bg-muted hover:text-foreground disabled:opacity-40",
                foco,
              )}
            >
              <ArrowRightLeft className="size-3.5" strokeWidth={1.8} aria-hidden />
            </DropdownMenuTrigger>
            <DropdownMenuContent align="end" className="min-w-[180px]">
              <DropdownMenuLabel className="text-xs font-medium text-subtle">
                Mover para
              </DropdownMenuLabel>
              {mover.destinos.map((t) => (
                <DropdownMenuItem key={t} onSelect={() => mover.onMover(t)}>
                  {NOME_COLUNA[t]}
                </DropdownMenuItem>
              ))}
            </DropdownMenuContent>
          </DropdownMenu>
        </div>
      )}
    </div>
  );
}
