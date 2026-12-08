import { useEffect, useId, useRef, useState, type FormEvent } from "react";
import { Link, useNavigate } from "@tanstack/react-router";
import * as DialogPrimitive from "@radix-ui/react-dialog";
import { ChevronLeft, ChevronRight, GitBranch, Plus, Search } from "lucide-react";

import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Aviso,
  BotaoConfirmar,
  BotaoPrincipal,
  BotaoSecundario,
  CabecalhoPagina,
  Destaque,
  CardWf,
  EstadoErro,
  EstadoVazio,
  Etiqueta,
  ListaEsqueleto,
  MensagemErro,
  SemPermissao,
  campo,
  foco,
  type Tom,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { ConecteInstagram } from "@/components/channels/ConecteInstagram";
import { GerarComIa } from "@/components/flows/GerarComIa";
import { useFlows } from "@/hooks/useFlows";
import { useIgAccounts } from "@/hooks/useIgAccounts";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, messageFor, type FlowStatus, type FlowSummary } from "@/lib/api";

// Valores da constraint flows_status_check do backend (no types.ts o status é só texto).
const STATUS_LABELS: Record<FlowStatus, string> = {
  draft: "Rascunho",
  active: "Ativo",
  paused: "Pausado",
  archived: "Arquivado",
};
const STATUS_TOM: Record<FlowStatus, Tom> = {
  draft: "neutro",
  active: "sucesso",
  paused: "aviso",
  archived: "erro",
};

type Filter = "todos" | FlowStatus;
const FILTROS: { id: Filter; rotulo: string }[] = [
  { id: "todos", rotulo: "Todos" },
  { id: "draft", rotulo: "Rascunho" },
  { id: "active", rotulo: "Ativo" },
  { id: "paused", rotulo: "Pausado" },
  { id: "archived", rotulo: "Arquivado" },
];

// Janela do pacote (Fluxos.tsx): raio 20, fundo do card, sombra de modal; fundo atrás igual ao do shadcn.
const JANELA = "max-w-[440px] rounded-panel border-0 bg-card shadow-modal";

const number = (n: number | null) => (n ?? 0).toLocaleString("pt-BR");
const dayAndTime = (iso: string) => {
  const d = new Date(iso);
  return {
    day: new Intl.DateTimeFormat("pt-BR").format(d),
    time: new Intl.DateTimeFormat("pt-BR", { hour: "2-digit", minute: "2-digit" }).format(d),
  };
};
const errorMessage = (error: unknown) =>
  error instanceof ApiError
    ? error.message
    : "Não foi possível concluir. Tente de novo em instantes.";
// P0002: o fluxo sumiu e a linha sai com a lista recarregada; o aviso fica acima da lista. 42501 fica junto da linha.
const isGone = (error: unknown) => error instanceof ApiError && error.code === "P0002";

export function FlowsPage() {
  const [search, setSearch] = useState("");
  // A busca vai ao banco 300 ms depois da última tecla; filtro e busca novos voltam para a primeira página.
  const [busca, setBusca] = useState("");
  const [filter, setFilter] = useState<Filter>("todos");
  const [page, setPage] = useState(0);
  useEffect(() => {
    const t = window.setTimeout(() => {
      setBusca(search.trim());
      setPage(0);
    }, 300);
    return () => window.clearTimeout(t);
  }, [search]);
  // "Todos" deixa os arquivados de fora; eles aparecem no filtro "Arquivado".
  const { flows, hasMore, loading, fetching, error, retry, changeStatus } = useFlows({
    status: filter,
    search: busca,
    page,
  });
  const contas = useIgAccounts();
  // Esconder Pausar e Arquivar de agent e viewer é só UX; quem barra é o set_flow_status (42501).
  const { role } = useWorkspace();
  const podeMudarStatus = role === "admin" || role === "editor";
  // Workspace sem conta do Instagram: as boas-vindas tomam o lugar da lista.
  const semConta = !contas.loading && !contas.error && contas.accounts.length === 0;
  const [rowError, setRowError] = useState<{ id: string; message: string } | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

  // A página ficou vazia (o último fluxo dela foi arquivado): volta uma.
  useEffect(() => {
    if (!loading && !fetching && !error && page > 0 && flows.length === 0) setPage((p) => p - 1);
  }, [loading, fetching, error, page, flows.length]);

  async function change(flow: FlowSummary, status: FlowStatus): Promise<string | null> {
    setRowError(null);
    setNotice(null);
    try {
      await changeStatus.mutateAsync({ id: flow.id!, status });
      // O botão que abriu a janela some com o status novo; o foco vai para o próximo lugar útil.
      return status === "archived" ? "busca-fluxos" : `arquivar-${flow.id}`;
    } catch (err) {
      if (isGone(err)) setNotice(errorMessage(err));
      else setRowError({ id: flow.id!, message: errorMessage(err) });
      return null;
    }
  }

  // Sem filtro, sem busca e na primeira página, lista vazia: antes de dizer que não há fluxo, confere os arquivados
  // (ficam fora do "Todos"); com algum, a lista fica com os filtros para chegar ao "Arquivado".
  const candidatoVazio =
    !loading && !error && flows.length === 0 && filter === "todos" && !busca && page === 0;
  const arquivados = useFlows(
    candidatoVazio ? { status: "archived", search: "", page: 0 } : undefined,
  );
  const vazio = candidatoVazio && !arquivados.loading && arquivados.flows.length === 0;
  const sucesso = !loading && !error && !vazio;
  // "Gerar com IA" só para admin e editor (só UX; quem barra é o request_ai_flow_draft).
  const criar = (
    <div className="flex flex-wrap justify-center gap-2">
      {podeMudarStatus && <GerarComIa />}
      <NewFlowDialog />
    </div>
  );

  let body;
  if (semConta) {
    body = <ConecteInstagram />;
  } else if (loading || (candidatoVazio && arquivados.loading)) {
    body = <ListaEsqueleto rotulo="Carregando fluxos" />;
  } else if (error) {
    const texto = error instanceof ApiError ? error.message : messageFor(null);
    body =
      error instanceof ApiError && error.code === "42501" ? (
        <SemPermissao texto={texto} />
      ) : (
        <EstadoErro texto={texto} onTentar={retry} />
      );
  } else if (vazio) {
    body = (
      <EstadoVazio
        icone={GitBranch}
        texto="Nenhum fluxo. Crie um ou gere com IA a partir de um post."
        acao={criar}
      />
    );
  } else {
    body = (
      <>
        <div className="flex flex-wrap items-center gap-2.5">
          <label className="flex h-10 flex-[1_1_240px] items-center gap-2 rounded-lg border border-input bg-card px-3 focus-within:border-primary">
            <Search className="size-4 text-subtle" strokeWidth={1.5} aria-hidden />
            <span className="sr-only">Buscar fluxo</span>
            <input
              id="busca-fluxos"
              type="search"
              value={search}
              onChange={(e) => setSearch(e.target.value)}
              placeholder="Buscar fluxo"
              className="min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-subtle [&::-webkit-search-cancel-button]:appearance-none"
            />
          </label>
          <div className="flex flex-wrap gap-1.5" role="group" aria-label="Filtrar por status">
            {FILTROS.map((s) => (
              <button
                key={s.id}
                type="button"
                aria-pressed={filter === s.id}
                onClick={() => {
                  setFilter(s.id);
                  setPage(0);
                }}
                className={cn(
                  "h-8 rounded-full border px-3 text-[13px] font-medium",
                  filter === s.id
                    ? "border-primary bg-lavender"
                    : "border-border-strong text-muted-foreground",
                  foco,
                )}
              >
                {s.rotulo}
              </button>
            ))}
          </div>
        </div>

        {notice && (
          <Aviso tom="aviso" role="status">
            <span>{notice}</span>
          </Aviso>
        )}

        <CardWf className="overflow-hidden" aria-busy={fetching || undefined}>
          <ul>
            {flows.map((flow) => (
              <FlowRow
                key={flow.id}
                flow={flow}
                podeMudarStatus={podeMudarStatus}
                error={rowError?.id === flow.id ? rowError.message : null}
                onChange={(status) => change(flow, status)}
              />
            ))}
            {flows.length === 0 && (
              <li className="px-5 py-8 text-center text-muted-foreground">
                Nenhum fluxo encontrado com esses filtros.
              </li>
            )}
          </ul>
        </CardWf>

        {(page > 0 || hasMore) && (
          <nav aria-label="Páginas de fluxos" className="flex items-center justify-between gap-3">
            <BotaoSecundario
              className="h-8 gap-1 px-3 text-[13px]"
              disabled={page === 0 || fetching}
              onClick={() => setPage((p) => p - 1)}
            >
              <ChevronLeft className="size-4" strokeWidth={1.6} aria-hidden />
              Anterior
            </BotaoSecundario>
            <span className="font-mono text-xs text-subtle" aria-live="polite">
              Página {page + 1}
            </span>
            <BotaoSecundario
              className="h-8 gap-1 px-3 text-[13px]"
              disabled={!hasMore || fetching}
              onClick={() => setPage((p) => p + 1)}
            >
              Próxima
              <ChevronRight className="size-4" strokeWidth={1.6} aria-hidden />
            </BotaoSecundario>
          </nav>
        )}
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1020px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Automação"
        titulo={
          <>
            Seus <Destaque>fluxos</Destaque>
          </>
        }
        apoio="Automações que respondem comentários e mensagens do Instagram."
        acao={sucesso && !semConta && criar}
      />
      {body}
    </div>
  );
}

function FlowRow({
  flow,
  podeMudarStatus,
  error,
  onChange,
}: {
  flow: FlowSummary;
  podeMudarStatus: boolean;
  error: string | null;
  onChange: (status: FlowStatus) => Promise<string | null>;
}) {
  const status = flow.status as FlowStatus;
  const name = flow.name ?? "";
  const updated = flow.updated_at ? dayAndTime(flow.updated_at) : null;

  return (
    <li className="flex flex-wrap items-center gap-x-5 gap-y-3 border-b px-5 py-4 last:border-b-0">
      <div className="flex min-w-0 flex-[1_1_260px] flex-col gap-1">
        <Link
          to="/flows/$flowId"
          params={{ flowId: flow.id! }}
          className={cn(
            "self-start rounded-sm text-left text-[15px] font-semibold hover:text-primary",
            foco,
          )}
        >
          {name}
        </Link>
        <div className="flex flex-wrap items-center gap-2.5">
          <Etiqueta tom={STATUS_TOM[status] ?? "neutro"}>
            {STATUS_LABELS[status] ?? flow.status}
          </Etiqueta>
          {updated && (
            <span className="text-xs text-subtle">
              Atualizado em{" "}
              <time dateTime={flow.updated_at!}>
                <span className="font-mono">{updated.day}</span> às{" "}
                <span className="font-mono">{updated.time}</span>
              </time>
            </span>
          )}
        </div>
      </div>
      <div className="flex gap-6 font-mono">
        <div className="flex min-w-[84px] flex-col">
          <span className="text-[17px]">{number(flow.runs_7d)}</span>
          <span className="text-[11px] text-subtle">execuções 7d</span>
        </div>
        <div className="flex min-w-[84px] flex-col">
          <span className="text-[17px]">{number(flow.completed_7d)}</span>
          <span className="text-[11px] text-subtle">concluídas 7d</span>
        </div>
      </div>

      {status !== "archived" && podeMudarStatus && (
        <div className="flex gap-1.5">
          {status === "active" && (
            <ConfirmAction
              id={`pausar-${flow.id}`}
              label="Pausar"
              flowName={name}
              title="Pausar o fluxo?"
              description="O fluxo para de responder até ser publicado de novo."
              onConfirm={() => onChange("paused")}
            />
          )}
          <ConfirmAction
            id={`arquivar-${flow.id}`}
            label="Arquivar"
            flowName={name}
            title="Arquivar o fluxo?"
            description="O fluxo sai da lista e para de responder. Não dá para desfazer."
            destructive
            onConfirm={() => onChange("archived")}
          />
        </div>
      )}

      {error && (
        <div className="basis-full">
          <MensagemErro alerta>{error}</MensagemErro>
        </div>
      )}
    </li>
  );
}

function ConfirmAction({
  id,
  label,
  flowName,
  title,
  description,
  destructive = false,
  onConfirm,
}: {
  id: string;
  label: string;
  flowName: string;
  title: string;
  description: string;
  destructive?: boolean;
  onConfirm: () => Promise<string | null>;
}) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const nextFocus = useRef<string | null>(null);

  async function confirm() {
    setBusy(true);
    nextFocus.current = await onConfirm();
    setBusy(false);
    setOpen(false);
  }

  return (
    <AlertDialog open={open} onOpenChange={(next) => !busy && setOpen(next)}>
      <AlertDialogTrigger asChild>
        <BotaoSecundario
          id={id}
          aria-label={`${label} o fluxo ${flowName}`}
          className={cn(
            "h-8 px-3 text-[13px]",
            destructive && "text-muted-foreground hover:border-destructive hover:text-destructive",
          )}
        >
          {label}
        </BotaoSecundario>
      </AlertDialogTrigger>
      <AlertDialogContent
        className={JANELA}
        onCloseAutoFocus={(event) => {
          // Cancelar e Esc devolvem o foco ao gatilho (padrão do Radix); depois da ação, ao próximo lugar útil.
          const target = nextFocus.current;
          nextFocus.current = null;
          if (target) {
            event.preventDefault();
            // Se a linha saiu da vista (ex.: filtro "Ativo" depois de pausar), o foco vai para a busca.
            requestAnimationFrame(() =>
              (document.getElementById(target) ?? document.getElementById("busca-fluxos"))?.focus(),
            );
          }
        }}
      >
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            {title}
          </AlertDialogTitle>
          <AlertDialogDescription>{description}</AlertDialogDescription>
          <p className="font-medium">{flowName}</p>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel className="rounded-lg" disabled={busy}>
            Cancelar
          </AlertDialogCancel>
          {/* Sem AlertDialogAction: ele fecharia a janela antes de a mudança terminar. */}
          <BotaoConfirmar destrutivo={destructive} onClick={confirm} carregando={busy}>
            {label}
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}

function NewFlowDialog() {
  const { create } = useFlows();
  const navigate = useNavigate();
  const [open, setOpen] = useState(false);
  const [name, setName] = useState("");
  const [error, setError] = useState<string | null>(null);
  const inputRef = useRef<HTMLInputElement>(null);
  const fieldId = useId();
  const errorId = useId();

  useEffect(() => {
    if (error) inputRef.current?.focus();
  }, [error]);

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError(null);
    try {
      const id = await create.mutateAsync(name.trim());
      navigate({ to: "/flows/$flowId", params: { flowId: id } });
    } catch (err) {
      setError(errorMessage(err));
    }
  }

  return (
    <DialogPrimitive.Root
      open={open}
      onOpenChange={(next) => {
        if (create.isPending) return;
        setOpen(next);
        if (!next) {
          setName("");
          setError(null);
        }
      }}
    >
      <DialogPrimitive.Trigger asChild>
        <BotaoPrincipal>
          <Plus className="size-4" strokeWidth={1.8} aria-hidden />
          Novo fluxo
        </BotaoPrincipal>
      </DialogPrimitive.Trigger>
      <DialogPrimitive.Portal>
        {/* Mesmo fundo e mesma janela do AlertDialog do shadcn usado pelo pacote. */}
        <DialogPrimitive.Overlay className="fixed inset-0 z-50 bg-black/80 data-[state=open]:animate-in data-[state=closed]:animate-out data-[state=closed]:fade-out-0 data-[state=open]:fade-in-0" />
        <DialogPrimitive.Content
          aria-describedby={undefined}
          className={cn(
            "fixed left-[50%] top-[50%] z-50 grid w-full translate-x-[-50%] translate-y-[-50%] gap-4 p-6 duration-200 focus:outline-none data-[state=open]:animate-in data-[state=closed]:animate-out data-[state=closed]:fade-out-0 data-[state=open]:fade-in-0 data-[state=closed]:zoom-out-95 data-[state=open]:zoom-in-95",
            JANELA,
          )}
        >
          <DialogPrimitive.Title className="text-[22px] font-bold tracking-[-0.03em]">
            Novo fluxo
          </DialogPrimitive.Title>
          <form method="post" noValidate onSubmit={handleSubmit}>
            <fieldset disabled={create.isPending} className="flex min-w-0 flex-col gap-1.5">
              <Label htmlFor={fieldId} className="text-[13px] font-medium">
                Nome do fluxo
              </Label>
              <Input
                ref={inputRef}
                id={fieldId}
                autoFocus
                maxLength={120}
                value={name}
                onChange={(e) => setName(e.target.value)}
                aria-invalid={Boolean(error)}
                aria-describedby={error ? errorId : undefined}
                className={campo}
              />
              {error && <MensagemErro id={errorId}>{error}</MensagemErro>}
            </fieldset>
            <div className="mt-6 flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
              <DialogPrimitive.Close asChild>
                <BotaoSecundario type="button" disabled={create.isPending}>
                  Cancelar
                </BotaoSecundario>
              </DialogPrimitive.Close>
              <BotaoPrincipal type="submit" carregando={create.isPending}>
                Criar
              </BotaoPrincipal>
            </div>
          </form>
        </DialogPrimitive.Content>
      </DialogPrimitive.Portal>
    </DialogPrimitive.Root>
  );
}
