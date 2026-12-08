// Coluna do kanban (docs/design/CaixaEntrada.tsx): ponto de cor, nome, total e não lidas no topo;
// cards rolam por dentro; "Carregar mais" pelo cursor. Total e não lidas vêm do inbox_counters.
// Mover: admin e agent arrastam o card (arraste nativo) ou usam "Mover para" no card. O card vai na hora
// para a coluna esperada (useKanbanMover) e o total da coluna acompanha até a releitura chegar.
import {
  createContext,
  useContext,
  useEffect,
  useId,
  useRef,
  useState,
  type DragEvent,
} from "react";
import { AlertCircle } from "lucide-react";

import { CardConversa } from "@/components/inbox/CardConversa";
import { BotaoSecundario, Esqueleto } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { canAnswer } from "@/hooks/useConversation";
import { useInboxColumn, type InboxFilters } from "@/hooks/useInbox";
import {
  AVISO_PROIBIDO,
  destinos,
  proibido,
  useMoverConversa,
  useMovidos,
  type Movido,
} from "@/hooks/useKanbanMover";
import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  messageFor,
  type ConversationItem,
  type InboxCount,
  type InboxCounters,
  type InboxTab,
} from "@/lib/api";

type Arrasto = { item: ConversationItem; de: InboxTab } | null;
const MoverContext = createContext<{
  podeMover: boolean;
  movidos: Record<string, Movido>;
  arrasto: Arrasto;
  iniciar: (a: Arrasto) => void;
  sobre: (tab: InboxTab | null) => void;
  terminar: (e: DragEvent) => void;
  mover: (item: ConversationItem, de: InboxTab, para: InboxTab) => void;
}>({
  podeMover: false,
  movidos: {},
  arrasto: null,
  iniciar: () => {},
  sobre: () => {},
  terminar: () => {},
  mover: () => {},
});

const COLUNAS: { id: InboxTab; nome: string; ponto: string }[] = [
  { id: "awaiting_lead", nome: "Novos", ponto: "bg-flame" },
  { id: "lead_replied", nome: "Responderam", ponto: "bg-primary" },
  { id: "in_service", nome: "Em atendimento", ponto: "bg-bubble-team" },
  { id: "resolved", nome: "Resolvidos", ponto: "bg-success" },
];

// Casca da coluna, igual no carregando e no sucesso.
const CASCA_COLUNA = "relative flex min-h-0 snap-start flex-col rounded-card bg-muted";
const GRADE_KANBAN =
  "grid h-full grid-cols-[repeat(4,84vw)] gap-3 p-4 md:grid-cols-[repeat(4,minmax(240px,1fr))]";

function CardsEsqueleto({ n = 3 }: { n?: number }) {
  return (
    <>
      {Array.from({ length: n }).map((_, i) => (
        <Esqueleto key={i} className="h-[104px] shrink-0 rounded-xl" />
      ))}
    </>
  );
}

function ColunaKanban({
  tab,
  nome,
  ponto,
  contagem,
  filters,
  filtrando,
}: {
  tab: InboxTab;
  nome: string;
  ponto: string;
  contagem: InboxCount | undefined;
  filters: InboxFilters;
  filtrando: boolean;
}) {
  const { items, loading, error, retry, hasMore, loadingMore, loadMore } = useInboxColumn(
    tab,
    filters,
  );
  const tituloId = useId();
  const { podeMover, movidos, arrasto, iniciar, sobre, terminar, mover } = useContext(MoverContext);
  // Lista do servidor + cards movidos para cá; sai o que foi movido para outra coluna.
  const doServidor = new Set(items.map((i) => i.id));
  const entrando = Object.values(movidos).filter(
    (m) => m.tab === tab && !doServidor.has(m.item.id),
  );
  const saindo = items.filter((i) => movidos[i.id] && movidos[i.id]!.tab !== tab).length;
  const cards = [
    ...entrando.map((m) => ({ item: m.item, pendente: m.pendente })),
    ...items
      .filter((i) => !movidos[i.id] || movidos[i.id]!.tab === tab)
      .map((i) => ({ item: movidos[i.id]?.item ?? i, pendente: movidos[i.id]?.pendente ?? false })),
  ];
  const total = Math.max(0, (contagem?.total ?? 0) + entrando.length - saindo);
  const naoLidas = contagem?.unread ?? 0;
  // Durante o arraste: permitida destacada, proibida esmaecida (cursor de proibido do navegador).
  const permitida = Boolean(arrasto && arrasto.de !== tab && !proibido(arrasto.de, tab));
  const proibida = Boolean(arrasto && proibido(arrasto.de, tab));

  return (
    <section
      aria-labelledby={tituloId}
      data-coluna={tab}
      onDragOver={(e) => {
        if (!arrasto) return;
        e.stopPropagation();
        sobre(tab);
        if (proibida) return;
        e.preventDefault();
        e.dataTransfer.dropEffect = "move";
      }}
      onDrop={(e) => {
        if (!arrasto) return;
        e.preventDefault();
        mover(arrasto.item, arrasto.de, tab);
      }}
      className={cn(
        CASCA_COLUNA,
        "transition-[opacity,box-shadow] motion-reduce:transition-none",
        permitida && "bg-lavender ring-2 ring-primary ring-offset-2 ring-offset-background",
        proibida && "cursor-not-allowed opacity-50",
      )}
    >
      <header className="flex items-center gap-2 px-3.5 py-3">
        <span aria-hidden className={cn("size-2 shrink-0 rounded-full", ponto)} />
        <h2 id={tituloId} className="flex-1 truncate text-[13px] font-semibold">
          {nome}
        </h2>
        <span className="font-mono text-[11px] text-subtle">
          {total.toLocaleString("pt-BR")}
          <span className="sr-only"> conversas</span>
        </span>
        {naoLidas > 0 && (
          <span className="font-mono text-[11px] text-flame-foreground">
            {naoLidas.toLocaleString("pt-BR")} não lidas
          </span>
        )}
      </header>

      <div
        className="rolagem-wf relative flex flex-1 flex-col gap-2 overflow-y-auto px-2 pb-2"
        aria-busy={loading || loadingMore || undefined}
      >
        {loading ? (
          <CardsEsqueleto />
        ) : error ? (
          <div role="alert" className="flex flex-col gap-2.5 rounded-xl bg-destructive-soft p-3">
            <span className="flex items-start gap-1.5 text-[13px]">
              <AlertCircle
                className="mt-0.5 size-3.5 shrink-0 text-destructive"
                strokeWidth={1.8}
                aria-hidden
              />
              {error instanceof ApiError ? error.message : messageFor(null)}
            </span>
            <BotaoSecundario className="h-8 self-start px-3 text-[13px]" onClick={retry}>
              Tentar de novo
            </BotaoSecundario>
          </div>
        ) : (
          <>
            {cards.length > 0 && (
              <ul className="flex flex-col gap-2">
                {cards.map(({ item: c, pendente }) => (
                  <li key={c.id} className="flex flex-col">
                    <CardConversa
                      c={c}
                      mover={
                        podeMover
                          ? {
                              pendente,
                              destinos: destinos(tab),
                              onMover: (para) => mover(c, tab, para),
                              onDragStart: () => iniciar({ item: c, de: tab }),
                              onDragEnd: terminar,
                            }
                          : null
                      }
                    />
                  </li>
                ))}
              </ul>
            )}
            {loadingMore && <CardsEsqueleto n={1} />}
            {hasMore && !loadingMore && (
              <BotaoSecundario className="h-9 shrink-0 text-[13px]" onClick={loadMore}>
                Carregar mais
              </BotaoSecundario>
            )}
            {cards.length === 0 && (
              <p className="grid min-h-11 shrink-0 place-items-center rounded-xl border-[1.5px] border-dashed border-border-strong px-3 py-2 text-center text-xs text-subtle">
                {filtrando ? "Nenhuma conversa com esses filtros." : "Nenhuma conversa nesta aba."}
              </p>
            )}
          </>
        )}
      </div>
    </section>
  );
}

// Celular: colunas de 84vw que rolam por dentro, com encaixe; a página não rola de lado.
export function Kanban({
  counters,
  filters,
  filtrando,
}: {
  counters: InboxCounters;
  filters: InboxFilters;
  filtrando: boolean;
}) {
  const { role } = useWorkspace();
  const movidos = useMovidos();
  const { mover, aviso, fecharAviso, avisar, anuncio } = useMoverConversa();
  const [arrasto, setArrasto] = useState<Arrasto>(null);
  // Última coluna sob o card: soltar numa proibida não chega ao drop, então o aviso sai no dragend.
  const alvo = useRef<InboxTab | null>(null);
  useEffect(() => {
    if (!aviso) return;
    const t = window.setTimeout(fecharAviso, 7000);
    return () => window.clearTimeout(t);
  }, [aviso, fecharAviso]);

  const contexto = {
    podeMover: canAnswer(role),
    movidos,
    arrasto,
    iniciar: (a: Arrasto) => {
      alvo.current = null;
      setArrasto(a);
    },
    sobre: (tab: InboxTab | null) => {
      alvo.current = tab;
    },
    terminar: (e: DragEvent) => {
      if (
        arrasto &&
        alvo.current &&
        e.dataTransfer.dropEffect === "none" &&
        proibido(arrasto.de, alvo.current)
      ) {
        avisar(AVISO_PROIBIDO);
      }
      alvo.current = null;
      setArrasto(null);
    },
    mover: (item: ConversationItem, de: InboxTab, para: InboxTab) => {
      setArrasto(null);
      void mover(item, de, para);
    },
  };

  return (
    <MoverContext.Provider value={contexto}>
      <div
        onDragOver={() => {
          // Fora das colunas: soltar ali não é proibido, só não move.
          if (arrasto) alvo.current = null;
        }}
        className="rolagem-wf relative min-w-0 flex-1 snap-x snap-mandatory overflow-x-auto overflow-y-hidden"
      >
        <div className={GRADE_KANBAN}>
          {COLUNAS.map((col) => (
            <ColunaKanban
              key={col.id}
              tab={col.id}
              nome={col.nome}
              ponto={col.ponto}
              contagem={counters.tabs[col.id]}
              filters={filters}
              filtrando={filtrando}
            />
          ))}
        </div>
      </div>
      {/* Anúncio para leitor de tela ao mover; o aviso visível fica embaixo, no centro. */}
      <span role="status" className="sr-only">
        {anuncio}
      </span>
      {aviso && (
        <div
          role={aviso.erro ? "alert" : "status"}
          className={cn(
            "fixed bottom-6 left-1/2 z-50 flex w-max max-w-[calc(100vw-32px)] -translate-x-1/2 items-start gap-2.5 rounded-xl bg-card px-4 py-3 text-[13px] shadow-modal sm:max-w-[460px]",
          )}
        >
          <span
            aria-hidden
            className={cn(
              "mt-1.5 size-2 shrink-0 rounded-full",
              aviso.erro ? "bg-destructive" : "bg-flame",
            )}
          />
          <span className="flex-1">{aviso.texto}</span>
          <button
            type="button"
            onClick={fecharAviso}
            className="shrink-0 rounded-md px-1.5 text-xs font-medium text-muted-foreground hover:text-foreground"
          >
            Fechar
          </button>
        </div>
      )}
    </MoverContext.Provider>
  );
}

export function KanbanEsqueleto() {
  return (
    <div
      role="status"
      aria-busy="true"
      aria-label="Carregando conversas"
      className="rolagem-wf relative min-w-0 flex-1 overflow-x-auto overflow-y-hidden"
    >
      <div className={GRADE_KANBAN}>
        {COLUNAS.map((c) => (
          <div key={c.id} className={cn(CASCA_COLUNA, "gap-2 p-2")}>
            <Esqueleto className="m-1.5 h-4 w-28" />
            <CardsEsqueleto />
          </div>
        ))}
      </div>
    </div>
  );
}
