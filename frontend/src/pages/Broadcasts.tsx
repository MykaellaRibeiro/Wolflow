// Disparos (03-FLUXO 8b): uma linha por disparo com status e a contagem dos grupos por status, 30 por página pelo
// cursor created_at + id. O Realtime da wa_group_broadcasts atualiza as linhas enquanto a tela está aberta.
import { Link } from "@tanstack/react-router";
import { Plus, Send } from "lucide-react";

import { Paginacao } from "@/components/groups/Paginacao";
import {
  BotaoPrincipal,
  CabecalhoPagina,
  CardWf,
  Destaque,
  EstadoErro,
  EstadoVazio,
  Etiqueta,
  ListaEsqueleto,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import {
  MOTIVO_FALHA,
  MOTIVO_PAUSA,
  STATUS_GRUPO,
  dataHora,
  statusDisparo,
} from "@/components/broadcasts/rotulos";
import { useDisparos, useDisparosRealtime, usePodeDisparar } from "@/hooks/useDisparos";
import { usePaginasCursor } from "@/hooks/useGroups";
import { ApiError, messageFor, type BroadcastCursor, type BroadcastListItem } from "@/lib/api";

// Contagem dos grupos por status, na ordem em que aparece na linha.
const CONTAGENS: [keyof BroadcastListItem, string][] = [
  ["groups_sent", "sent"],
  ["groups_sending", "sending"],
  ["groups_pending", "pending"],
  ["groups_failed", "failed"],
  ["groups_unknown", "unknown"],
  ["groups_skipped", "skipped"],
  ["groups_canceled", "canceled"],
];

function NovoDisparo() {
  return (
    <BotaoPrincipal asChild>
      <Link to="/groups/broadcasts/new">
        <Plus className="size-4" strokeWidth={1.8} aria-hidden />
        Novo disparo
      </Link>
    </BotaoPrincipal>
  );
}

export function BroadcastsPage() {
  const pag = usePaginasCursor<BroadcastCursor>();
  const lista = useDisparos(pag.cursor);
  const pode = usePodeDisparar();
  useDisparosRealtime();

  let corpo;
  if (lista.loading) {
    corpo = <ListaEsqueleto rotulo="Carregando disparos" />;
  } else if (lista.error) {
    corpo =
      lista.error instanceof ApiError && lista.error.code === "42501" ? (
        <SemPermissao texto={messageFor("42501")} />
      ) : (
        <EstadoErro
          texto={lista.error instanceof ApiError ? lista.error.message : messageFor(null)}
          onTentar={lista.retry}
        />
      );
  } else if (lista.items.length === 0 && pag.page === 0) {
    corpo = (
      <EstadoVazio
        icone={Send}
        texto="Nenhum disparo. Crie um para enviar aos seus grupos."
        acao={pode && <NovoDisparo />}
      />
    );
  } else {
    corpo = (
      <>
        <CardWf className="overflow-hidden" aria-busy={lista.fetching || undefined}>
          <ul>
            {lista.items.map((b) => (
              <Linha key={b.id} b={b} timeZone={lista.timeZone} />
            ))}
          </ul>
        </CardWf>
        <Paginacao
          rotulo="Páginas de disparos"
          page={pag.page}
          hasMore={lista.next !== null}
          fetching={lista.fetching}
          onPage={(p) => (p > pag.page ? lista.next && pag.proxima(lista.next) : pag.anterior())}
        />
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1020px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Grupos VIP"
        titulo={
          <>
            Seus <Destaque>disparos</Destaque>
          </>
        }
        apoio="Mensagens enviadas de uma vez para vários grupos."
        acao={pode && !lista.loading && !lista.error && <NovoDisparo />}
      />
      {corpo}
    </div>
  );
}

function Linha({ b, timeZone }: { b: BroadcastListItem; timeZone: string }) {
  const st = statusDisparo(b.status);
  const motivo =
    (b.status === "paused" && b.pause_reason && MOTIVO_PAUSA[b.pause_reason]) ||
    (b.status === "failed" && b.failed_reason && MOTIVO_FALHA[b.failed_reason]) ||
    null;
  const resumo = b.text?.trim() || b.media_name || "Disparo sem texto";
  return (
    <li className="border-b last:border-b-0">
      <Link
        to="/groups/broadcasts/$id"
        params={{ id: b.id }}
        className={cn(
          "flex flex-wrap items-center gap-x-5 gap-y-2 px-5 py-4 hover:bg-primary/[0.03]",
          foco,
        )}
      >
        <div className="flex min-w-0 flex-[1_1_300px] flex-col gap-1">
          <span className="line-clamp-2 font-semibold [overflow-wrap:anywhere]">{resumo}</span>
          <span className="flex flex-wrap items-center gap-2.5 text-xs text-subtle">
            <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>
            {b.scheduled_at && (
              <time dateTime={b.scheduled_at} className="font-mono">
                {dataHora(b.scheduled_at, timeZone)}
              </time>
            )}
          </span>
          {motivo && <span className="text-[13px] text-muted-foreground">{motivo}</span>}
        </div>
        <ul
          className="flex flex-wrap gap-x-4 gap-y-1 font-mono text-xs"
          aria-label="Grupos por status"
        >
          <li>
            <span className="text-subtle">grupos </span>
            <span className="tabular-nums">{b.group_count}</span>
          </li>
          {CONTAGENS.filter(([campo]) => Number(b[campo]) > 0).map(([campo, status]) => (
            <li key={campo}>
              <span className="text-subtle">{STATUS_GRUPO[status]!.rotulo.toLowerCase()} </span>
              <span className="tabular-nums">{Number(b[campo])}</span>
            </li>
          ))}
        </ul>
      </Link>
    </li>
  );
}
