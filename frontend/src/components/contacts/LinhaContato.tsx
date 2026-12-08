// Linha da lista de contatos. Da largura lg para cima é uma linha da grade (cabeçalho em CabecalhoLista);
// abaixo disso vira cartão: nome, e-mail e telefone, tags e uma faixa com canais, origem e data. E-mail a revisar
// (L.19) fica embaixo do e-mail, com a dica e o "Confirmar e-mail".
import { Info, Instagram, Loader2, Mail, Phone } from "lucide-react";

import { Avatar } from "@/components/inbox/conversation/Avatar";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { BotaoSecundario, ChipTag, Etiqueta, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import type { ContactListItem } from "@/lib/api";
import { nomeContato } from "@/components/inbox/conversation/formato";
import { DICA_REVISAR, EMAIL_STATUS, ORIGEM, dataCurta } from "./rotulos";

export const GRADE =
  "lg:grid lg:grid-cols-[minmax(0,1.5fr)_minmax(0,1.5fr)_76px_minmax(0,1.1fr)_92px_84px] lg:items-center lg:gap-4";

const CANAIS = {
  instagram: { rotulo: "Instagram", icone: Instagram },
  whatsapp: { rotulo: "WhatsApp", icone: Phone },
  email: { rotulo: "E-mail", icone: Mail },
} as const;

const MAX_TAGS = 2;

export function CabecalhoLista() {
  return (
    <div
      aria-hidden
      className={cn("hidden border-b px-5 py-2.5 font-mono text-[11px] text-subtle lg:grid", GRADE)}
    >
      <span>contato</span>
      <span>e-mail e telefone</span>
      <span>canais</span>
      <span>tags</span>
      <span>origem</span>
      <span>criado em</span>
    </div>
  );
}

// "E-mail a revisar" com a dica num popover: abre no clique, no toque e pelo teclado (Enter ou espaço).
function SituacaoRevisar() {
  return (
    <Popover>
      <PopoverTrigger asChild>
        <button type="button" className={cn("max-w-full cursor-pointer rounded-full", foco)}>
          <Etiqueta tom="aviso" className="max-w-full">
            <span className="truncate">{EMAIL_STATUS.phone_link_review}</span>
            <Info className="size-3 shrink-0" aria-hidden />
            <span className="sr-only">, ver o que fazer</span>
          </Etiqueta>
        </button>
      </PopoverTrigger>
      <PopoverContent
        align="start"
        className="w-[min(320px,calc(100vw-32px))] rounded-xl border-0 bg-card p-3 text-[13px] text-pretty shadow-modal"
      >
        {DICA_REVISAR}
      </PopoverContent>
    </Popover>
  );
}

// Prefixo do id do nome de cada contato (alvo do foco depois de confirmar, em ContactsPage).
export const NOME_ID = "contato-nome-";

/** confirmar: só para admin e editor (é só UX; a RPC decide). */
export function LinhaContato({
  c,
  confirmar,
}: {
  c: ContactListItem;
  confirmar?: { onConfirmar: () => void; confirmando: boolean } | undefined;
}) {
  const nome = nomeContato(c);
  const extras = c.tags.length - MAX_TAGS;

  return (
    <li
      className={cn(
        "flex flex-wrap items-center gap-x-3 gap-y-2 border-b px-4 py-3.5 last:border-b-0 lg:px-5 lg:py-3",
        GRADE,
      )}
    >
      <div className="flex w-full min-w-0 items-center gap-3 lg:w-auto">
        <Avatar nome={nome} url={c.avatar_url} />
        <div className="flex min-w-0 flex-col">
          {/* Alvo do foco depois de confirmar o e-mail (ContactsPage). */}
          <span
            id={NOME_ID + c.id}
            tabIndex={-1}
            className={cn("truncate rounded-sm text-sm font-medium outline-none", foco)}
          >
            {nome}
          </span>
          {c.instagram_username && nome !== `@${c.instagram_username}` && (
            <span className="truncate text-[13px] text-muted-foreground">
              @{c.instagram_username}
            </span>
          )}
        </div>
      </div>

      <div className="flex w-full min-w-0 flex-col pl-12 text-[13px] lg:w-auto lg:pl-0">
        {c.email && <span className="truncate [overflow-wrap:anywhere]">{c.email}</span>}
        {c.phone && <span className="truncate font-mono text-xs">{c.phone}</span>}
        {!c.email && !c.phone && (
          <span className="text-subtle">
            <span className="sr-only">E-mail e telefone: </span>sem e-mail e telefone
          </span>
        )}
        {c.email_status === "phone_link_review" && (
          <div className="mt-1 flex flex-col items-start gap-1">
            <SituacaoRevisar />
            {confirmar && (
              <BotaoSecundario
                className="h-8 gap-1.5 px-3 text-xs"
                carregando={confirmar.confirmando}
                onClick={confirmar.onConfirmar}
              >
                {confirmar.confirmando && <Loader2 className="size-3.5 animate-spin" aria-hidden />}
                Confirmar e-mail
              </BotaoSecundario>
            )}
          </div>
        )}
      </div>

      <ul
        aria-label="Canais"
        className="order-3 flex items-center gap-1.5 pl-12 lg:order-none lg:pl-0"
      >
        {c.channels.map((canal) => {
          const { rotulo, icone: Icone } = CANAIS[canal];
          return (
            <li
              key={canal}
              title={rotulo}
              className="grid size-6 place-items-center rounded-md bg-muted text-muted-foreground"
            >
              <Icone className="size-3.5" strokeWidth={1.6} aria-hidden />
              <span className="sr-only">{rotulo}</span>
            </li>
          );
        })}
      </ul>

      <div
        className={cn(
          "order-2 flex w-full min-w-0 flex-wrap gap-1 pl-12 lg:order-none lg:w-auto lg:pl-0",
          c.tags.length === 0 && "hidden lg:flex",
        )}
      >
        <span className="sr-only">Tags: </span>
        {c.tags.slice(0, MAX_TAGS).map((t) => (
          <ChipTag key={t.id} className="max-w-[140px]">
            <span className="truncate">{t.name}</span>
          </ChipTag>
        ))}
        {extras > 0 && (
          <ChipTag>
            <span className="sr-only">e mais </span>+{extras}
          </ChipTag>
        )}
        {c.tags.length === 0 && <span className="text-[13px] text-subtle">sem tags</span>}
      </div>

      <span className="order-5 text-[13px] text-muted-foreground lg:order-none">
        <span className="lg:sr-only">Origem: </span>
        {ORIGEM[c.origin]}
      </span>

      <span className="order-6 text-[13px] text-muted-foreground lg:order-none">
        <span className="lg:sr-only">Criado em </span>
        <time dateTime={c.created_at} className="font-mono text-xs">
          {dataCurta(c.created_at)}
        </time>
      </span>
    </li>
  );
}
