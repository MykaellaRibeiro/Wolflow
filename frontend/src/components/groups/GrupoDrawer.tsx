import { useEffect } from "react";
import * as SheetPrimitive from "@radix-ui/react-dialog";
import { X } from "lucide-react";

import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  ChipTag,
  Esqueleto,
  EstadoErro,
  Etiqueta,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { dataHora, telefone } from "@/components/whatsapp/rotulos";
import { Paginacao } from "@/components/groups/Paginacao";
import {
  useGroupEvents,
  useGroupParticipants,
  usePaginasCursor,
  useWaGroup,
} from "@/hooks/useGroups";
import {
  ApiError,
  messageFor,
  type WaEventCursor,
  type WaGroup,
  type WaParticipantCursor,
} from "@/lib/api";

// Valores do contrato (wa_group_events_action_check): só add e remove chegam da consulta.
const ACAO: Record<string, { rotulo: string; tom: "sucesso" | "neutro" }> = {
  add: { rotulo: "Entrou", tom: "sucesso" },
  remove: { rotulo: "Saiu", tom: "neutro" },
};

const textoErro = (error: unknown) =>
  error instanceof ApiError ? error.message : messageFor(null);
const quem = (phone: string | null) => (phone ? telefone(phone) : "Número oculto");

// Drawer lateral de 360 px (DESIGN.md), mesmo fundo e mesma gaveta do Sheet do shadcn, com o fechar em pt-BR.
export function GrupoDrawer({
  grupo: clicado,
  timeZone,
  onClose,
}: {
  grupo: WaGroup;
  timeZone: string;
  onClose: () => void;
}) {
  // Cabeçalho pelo id do grupo (relido no fim do Sincronizar); até a leitura chegar, ou sem a linha, o grupo clicado.
  const grupo = useWaGroup(clicado.id) ?? clicado;
  return (
    <SheetPrimitive.Root open onOpenChange={(aberto) => !aberto && onClose()}>
      <SheetPrimitive.Portal>
        <SheetPrimitive.Overlay className="fixed inset-0 z-50 bg-black/80 data-[state=open]:animate-in data-[state=open]:fade-in-0" />
        <SheetPrimitive.Content
          aria-describedby={undefined}
          className="fixed inset-y-0 right-0 z-50 flex h-full w-full max-w-[360px] flex-col gap-4 overflow-y-auto border-l bg-background p-5 shadow-lg data-[state=open]:animate-in data-[state=open]:slide-in-from-right data-[state=open]:duration-300"
        >
          <div className="flex items-start justify-between gap-3 pr-1">
            <div className="flex min-w-0 flex-col gap-1">
              <SheetPrimitive.Title className="break-words text-lg font-semibold">
                {grupo.subject ?? "Grupo sem nome"}
              </SheetPrimitive.Title>
              <span className="font-mono text-xs text-subtle">
                {grupo.size === null
                  ? "Participantes sem dado"
                  : `${grupo.size.toLocaleString("pt-BR")} participantes`}
              </span>
            </div>
            <SheetPrimitive.Close
              aria-label="Fechar"
              className={cn("grid size-8 shrink-0 place-items-center rounded-lg", foco)}
            >
              <X className="size-4" strokeWidth={1.6} aria-hidden />
            </SheetPrimitive.Close>
          </div>
          <Tabs defaultValue="participantes" className="flex flex-col gap-3">
            <TabsList className="grid w-full grid-cols-2">
              <TabsTrigger value="participantes">Participantes</TabsTrigger>
              <TabsTrigger value="eventos">Eventos</TabsTrigger>
            </TabsList>
            <TabsContent value="participantes" className="mt-0">
              <Participantes groupId={grupo.id} timeZone={timeZone} />
            </TabsContent>
            <TabsContent value="eventos" className="mt-0">
              <Eventos groupId={grupo.id} timeZone={timeZone} />
            </TabsContent>
          </Tabs>
        </SheetPrimitive.Content>
      </SheetPrimitive.Portal>
    </SheetPrimitive.Root>
  );
}

// Página depois da primeira que ficou vazia (a sincronização tirou as linhas dela): volta uma página.
function useVoltaSeVazia(
  page: number,
  q: { items: unknown[]; fetching: boolean; error: unknown },
  anterior: () => void,
) {
  const vazia = page > 0 && !q.fetching && !q.error && q.items.length === 0;
  useEffect(() => {
    if (vazia) anterior();
  }, [vazia, anterior]);
}

// Carregando, erro ou vazio da aba; null = mostrar a lista.
function estadoDaLista({
  loading,
  error,
  vazio,
  textoVazio,
  rotulo,
  retry,
}: {
  loading: boolean;
  error: unknown;
  vazio: boolean;
  textoVazio: string;
  rotulo: string;
  retry: () => void;
}) {
  if (loading) {
    return (
      <div role="status" aria-busy="true" aria-label={rotulo} className="flex flex-col gap-3 py-1">
        {Array.from({ length: 6 }).map((_, i) => (
          <Esqueleto key={i} className="h-[38px] rounded-lg" />
        ))}
      </div>
    );
  }
  if (error) {
    return error instanceof ApiError && error.code === "42501" ? (
      <SemPermissao texto={textoErro(error)} />
    ) : (
      <EstadoErro texto={textoErro(error)} onTentar={retry} />
    );
  }
  if (vazio) return <p className="py-6 text-center text-sm text-muted-foreground">{textoVazio}</p>;
  return null;
}

function Participantes({ groupId, timeZone }: { groupId: string; timeZone: string }) {
  const pag = usePaginasCursor<WaParticipantCursor>();
  const q = useGroupParticipants(groupId, pag.cursor);
  useVoltaSeVazia(pag.page, q, pag.anterior);
  const estado = estadoDaLista({
    ...q,
    vazio: q.items.length === 0 && pag.page === 0,
    textoVazio: "Nenhum participante ainda. Os membros chegam logo depois da sincronização.",
    rotulo: "Carregando participantes",
  });
  if (estado) return estado;
  return (
    <div className="flex flex-col gap-3">
      <ul className="flex flex-col" aria-busy={q.fetching || undefined}>
        {q.items.map((p) => (
          <li
            key={p.participant_jid}
            className="flex items-center justify-between gap-3 border-b py-2.5 last:border-b-0"
          >
            <div className="flex min-w-0 flex-col">
              <span className="font-mono text-[13px]">{quem(p.phone)}</span>
              {p.joined_at && (
                <span className="text-xs text-subtle">
                  Entrou em <span className="font-mono">{dataHora(p.joined_at, timeZone)}</span>
                </span>
              )}
            </div>
            {p.is_admin && <ChipTag>Admin</ChipTag>}
          </li>
        ))}
      </ul>
      <Paginacao
        rotulo="Páginas de participantes"
        page={pag.page}
        hasMore={q.next !== null}
        fetching={q.fetching}
        onPage={(p) => (p > pag.page ? q.next && pag.proxima(q.next) : pag.anterior())}
      />
    </div>
  );
}

function Eventos({ groupId, timeZone }: { groupId: string; timeZone: string }) {
  const pag = usePaginasCursor<WaEventCursor>();
  const q = useGroupEvents(groupId, pag.cursor);
  useVoltaSeVazia(pag.page, q, pag.anterior);
  const estado = estadoDaLista({
    ...q,
    vazio: q.items.length === 0 && pag.page === 0,
    textoVazio: "Ninguém entrou nem saiu desde que o número foi conectado.",
    rotulo: "Carregando eventos",
  });
  if (estado) return estado;
  return (
    <div className="flex flex-col gap-3">
      <ul className="flex flex-col" aria-busy={q.fetching || undefined}>
        {q.items.map((e) => {
          const acao = ACAO[e.action] ?? { rotulo: e.action, tom: "neutro" as const };
          return (
            <li
              key={e.id}
              className="flex items-center justify-between gap-3 border-b py-2.5 last:border-b-0"
            >
              <div className="flex min-w-0 flex-col">
                <span className="font-mono text-[13px]">{quem(e.phone)}</span>
                <time dateTime={e.occurred_at} className="font-mono text-xs text-subtle">
                  {dataHora(e.occurred_at, timeZone)}
                </time>
              </div>
              <Etiqueta tom={acao.tom}>{acao.rotulo}</Etiqueta>
            </li>
          );
        })}
      </ul>
      <Paginacao
        rotulo="Páginas de eventos"
        page={pag.page}
        hasMore={q.next !== null}
        fetching={q.fetching}
        onPage={(p) => (p > pag.page ? q.next && pag.proxima(q.next) : pag.anterior())}
      />
    </div>
  );
}
