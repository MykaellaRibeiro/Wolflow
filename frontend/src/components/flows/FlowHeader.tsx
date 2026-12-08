// Cabeçalho do builder (EditorFluxo.tsx): voltar, nome, situação, indicador de salvamento e Publicar.
import { useRef, type Ref } from "react";
import { Link } from "@tanstack/react-router";
import { useReactFlow, type Edge } from "@xyflow/react";
import { AlertCircle, ChevronLeft, ChevronRight, Eye } from "lucide-react";

import { Popover, PopoverAnchor, PopoverContent } from "@/components/ui/popover";
import {
  BotaoPrincipal,
  BotaoSecundario,
  Esqueleto,
  Etiqueta,
  foco,
  type Tom,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import type { FlowStatus, FlowValidationError } from "@/lib/api";
import type { SaveState } from "@/hooks/useFlowDraft";
import { issueItems, type BuilderNode } from "./flowGraph";
import { nodeTitle } from "./nodeLook";
import { useFocusFlowNode } from "./useFocusFlowNode";

// Valores da constraint flows_status_check do backend, como na lista de fluxos.
const STATUS: Record<FlowStatus, { rotulo: string; tom: Tom }> = {
  draft: { rotulo: "Rascunho", tom: "neutro" },
  active: { rotulo: "Ativo", tom: "sucesso" },
  paused: { rotulo: "Pausado", tom: "aviso" },
  archived: { rotulo: "Arquivado", tom: "erro" },
};

const hora = (iso: string) =>
  new Intl.DateTimeFormat("pt-BR", { hour: "2-digit", minute: "2-digit" }).format(new Date(iso));

const pontos = (n: number) => `${n} ${n === 1 ? "ponto" : "pontos"} para revisar antes de publicar`;

export type PublishControl = {
  busy: boolean;
  // validation_errors do último publicar recusado (422); null = sem lista
  issues: FlowValidationError[] | null;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onPublish: () => void;
  // O botão Publicar, para a página devolver o foco a ele (Esc na lista de avisos do publicar)
  buttonRef?: Ref<HTMLButtonElement>;
  // Conflito de revisão no save: publicar só depois de recarregar
  disabled?: boolean;
};

export function FlowHeader({
  name,
  status,
  readOnly,
  save,
  canRetry,
  onRetry,
  publish,
}: {
  name: string;
  status: string;
  readOnly: boolean;
  save: SaveState;
  canRetry: boolean;
  onRetry: () => void;
  publish: PublishControl;
}) {
  const situacao = STATUS[status as FlowStatus] ?? { rotulo: status, tom: "neutro" as Tom };
  const naoSalvo = save.status === "dirty" || save.status === "error";
  return (
    <div className="relative flex flex-wrap items-center gap-x-3.5 gap-y-2.5 border-b bg-surface px-4 py-2.5">
      <Link
        to="/flows"
        aria-label="Voltar para fluxos"
        className={cn("grid size-9 place-items-center rounded-lg hover:bg-lavender", foco)}
      >
        <ChevronLeft className="size-[18px]" aria-hidden />
      </Link>
      <h1
        className="max-w-[320px] truncate font-display text-[19px] font-medium leading-tight text-title tracking-[-0.01em]"
        title={name}
      >
        {name}
      </h1>
      {/* No escuro o neutro (muted) tem a cor do cabeçalho (surface) e sumiria: vai para o card. No claro o
          cabeçalho é branco e o neutro já aparece. */}
      <Etiqueta tom={situacao.tom} className={situacao.tom === "neutro" ? "dark:bg-card" : ""}>
        {situacao.rotulo}
      </Etiqueta>
      {!readOnly && (
        <span className="flex flex-wrap items-center gap-x-3 gap-y-1">
          <span
            role="status"
            className={cn(
              "flex items-center gap-1.5 font-mono text-xs",
              naoSalvo ? "text-flame-foreground" : "text-subtle",
            )}
          >
            <span className="size-1.5 rounded-full bg-current" aria-hidden />
            {save.status === "saving"
              ? "Salvando"
              : naoSalvo || !save.savedAt
                ? "Não salvo"
                : `Salvo às ${hora(save.savedAt)}`}
          </span>
          {save.status === "error" && canRetry && (
            <BotaoSecundario className="h-7 px-2.5 text-xs" onClick={onRetry}>
              Tentar de novo
            </BotaoSecundario>
          )}
          {save.issues !== null && save.issues > 0 && <Pontos errors={save.errors} />}
        </span>
      )}
      <div className="ml-auto flex items-center gap-2">
        {readOnly ? (
          <span className="inline-flex h-7 items-center gap-1.5 rounded-full bg-lavender px-3 text-xs font-semibold text-primary">
            <Eye className="size-3.5" aria-hidden />
            Modo leitura
          </span>
        ) : (
          <Publicar {...publish} />
        )}
      </div>
    </div>
  );
}

// Conta os pontos como a lista do Publicar e os blocos: o mesmo texto no mesmo bloco conta uma vez.
function Pontos({ errors }: { errors: FlowValidationError[] }) {
  const { getNodes, getEdges } = useReactFlow<BuilderNode, Edge>();
  const n = issueItems(errors, getNodes(), getEdges()).length;
  if (!n) return null;
  return <span className="text-xs text-muted-foreground">{pontos(n)}</span>;
}

// Publicar sempre valida de novo no servidor. Recusado (422): o botão mostra quantos pontos faltam e a
// lista "Corrija antes de publicar" abre; cada item seleciona o bloco, centraliza e abre o painel dele.
function Publicar({
  busy,
  issues,
  open,
  onOpenChange,
  onPublish,
  buttonRef,
  disabled,
}: PublishControl) {
  const { getNodes, getEdges, getInternalNode } = useReactFlow<BuilderNode, Edge>();
  const focar = useFocusFlowNode();
  const escolheu = useRef(false);
  const nodes = getNodes();
  const itens = issues ? issueItems(issues, nodes, getEdges()) : [];

  const irPara = (id: string) => {
    if (!getInternalNode(id)) return;
    escolheu.current = true;
    onOpenChange(false);
    focar(id);
  };

  return (
    <Popover open={open && itens.length > 0} onOpenChange={onOpenChange}>
      <PopoverAnchor asChild>
        <BotaoPrincipal
          ref={buttonRef}
          disabled={disabled}
          carregando={busy}
          textoCarregando="Publicando"
          onClick={onPublish}
        >
          Publicar
          {itens.length > 0 && (
            <span className="font-mono text-[11px] opacity-80">· {itens.length}</span>
          )}
        </BotaoPrincipal>
      </PopoverAnchor>
      <PopoverContent
        align="end"
        aria-label="Corrija antes de publicar"
        onCloseAutoFocus={(e) => {
          // Item escolhido: o foco vai para o painel do bloco, não volta ao botão.
          if (escolheu.current) e.preventDefault();
          escolheu.current = false;
        }}
        className="flex max-h-[min(480px,calc(100dvh-120px))] w-[min(360px,calc(100vw-32px))] flex-col gap-2.5 overflow-y-auto rounded-card border-0 bg-card p-4 shadow-modal"
      >
        <div className="flex items-center gap-2">
          <AlertCircle className="size-[18px] shrink-0 text-destructive" aria-hidden />
          <span className="font-semibold">Corrija antes de publicar</span>
        </div>
        {itens.map((item) => {
          const node = item.nodeId ? nodes.find((n) => n.id === item.nodeId) : undefined;
          const conteudo = (
            <span className="flex-1">
              <b className="font-semibold">{node ? nodeTitle(node.type!, node.data) : "Fluxo"}</b>:{" "}
              {item.text}
            </span>
          );
          return node ? (
            <button
              key={`${node.id}-${item.text}`}
              type="button"
              onClick={() => irPara(node.id)}
              className={cn(
                "flex items-center gap-2.5 rounded-lg border bg-sunken px-3 py-2.5 text-left text-[13px] hover:border-destructive",
                foco,
              )}
            >
              {conteudo}
              <ChevronRight className="size-4 shrink-0" aria-hidden />
            </button>
          ) : (
            <p
              key={`fluxo-${item.text}`}
              className="flex items-center gap-2.5 rounded-lg border bg-sunken px-3 py-2.5 text-[13px]"
            >
              {conteudo}
            </p>
          );
        })}
      </PopoverContent>
    </Popover>
  );
}

export function FlowHeaderSkeleton() {
  return (
    <div className="flex items-center gap-3.5 border-b bg-surface px-4 py-2.5">
      <Esqueleto className="size-9 rounded-lg" />
      <Esqueleto className="h-4 w-40" />
      <Esqueleto className="h-[22px] w-20 rounded-full" />
      <Esqueleto className="h-3 w-24" />
      <Esqueleto className="ml-auto h-10 w-28 rounded-lg" />
    </div>
  );
}
