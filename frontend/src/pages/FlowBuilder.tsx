import { useEffect, useMemo, useRef, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Link, useBlocker } from "@tanstack/react-router";
import { ReactFlowProvider, useReactFlow, type Edge } from "@xyflow/react";
import {
  AlertCircle,
  AlertTriangle,
  ChevronRight,
  GitBranch,
  Loader2,
  Sparkles,
  X,
} from "lucide-react";

import { FlowCanvas } from "@/components/flows/FlowCanvas";
import { FlowHeader, FlowHeaderSkeleton } from "@/components/flows/FlowHeader";
import {
  delayIssues,
  fromGraph,
  juntarErros,
  semMarcas,
  warningText,
  type BuilderNode,
} from "@/components/flows/flowGraph";
import { nodeTitle } from "@/components/flows/nodeLook";
import { useFocusFlowNode } from "@/components/flows/useFocusFlowNode";
import { FluxoAtualContext } from "@/components/flows/panels/painel";
import {
  BotaoSecundario,
  CabecalhoPagina,
  Destaque,
  Esqueleto,
  EstadoErro,
  EstadoVazio,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useFlowDraft } from "@/hooks/useFlowDraft";
import { useRascunhoIa } from "@/hooks/useGerarComIa";
import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  publishFlow,
  type FlowDraft,
  type FlowGraph,
  type FlowValidationError,
  type PublishWarning,
} from "@/lib/api";

const SEM_PERMISSAO = "Você não tem permissão para editar este fluxo.";
const ARQUIVADO = "Este fluxo está arquivado e não pode ser editado.";
const LER_FALHOU = "Não conseguimos abrir este fluxo. Tente de novo em instantes.";
const SAIR = "Há mudanças neste fluxo que ainda não foram salvas. Sair mesmo assim?";
const NAO_SALVAS = "Suas últimas alterações não foram salvas.";
const RECARREGAR_FALHOU = "Não deu para recarregar agora. Tente de novo.";
const PUBLICAR_FALHOU = "Não foi possível publicar. Tente de novo em instantes.";

// O canvas ocupa a área inteira do conteúdo: desfaz o respiro do <main> da casca.
const SANGRIA =
  "-m-[clamp(20px,4vw,40px)] flex h-[calc(100%_+_2*clamp(20px,4vw,40px))] min-h-0 flex-col";

export function FlowBuilderPage({ flowId }: { flowId: string }) {
  const { flow, loading, error, retry, ...draft } = useFlowDraft(flowId);

  if (loading) return <BuilderSkeleton />;
  if (error || !flow) {
    let body;
    if (!error) {
      body = (
        <EstadoVazio
          icone={GitBranch}
          texto="Esse fluxo não existe mais."
          acao={
            <Link
              to="/flows"
              className={cn(
                "text-[15px] font-medium text-primary underline underline-offset-4 dark:text-foreground",
                foco,
              )}
            >
              Voltar para Fluxos
            </Link>
          }
        />
      );
    } else if (error instanceof ApiError && error.code === "42501") {
      body = <SemPermissao texto={SEM_PERMISSAO} />;
    } else {
      body = <EstadoErro texto={LER_FALHOU} onTentar={retry} />;
    }
    return (
      <div className="mx-auto flex max-w-[1100px] flex-col gap-6">
        <CabecalhoPagina
          rotulo="Fluxos"
          titulo={
            <>
              Editor do <Destaque>fluxo</Destaque>
            </>
          }
        />
        {body}
      </div>
    );
  }
  return <Builder flow={flow} {...draft} />;
}

function Builder({
  flow,
  workspaceId,
  save,
  unsaved,
  markChanged,
  retrySave,
  flushNow,
  showIssues,
  reload,
}: { flow: FlowDraft } & Omit<
  ReturnType<typeof useFlowDraft>,
  "flow" | "loading" | "error" | "retry"
>) {
  const { role } = useWorkspace();
  const queryClient = useQueryClient();
  // Fluxo gerado por IA ainda não publicado: aviso até o primeiro Publicar com sucesso.
  const rascunhoIa = useRascunhoIa(flow.id);
  // Recarregar (conflito com outra aba) relê o rascunho e monta o canvas de novo.
  const [montagem, setMontagem] = useState(0);
  // O canvas monta uma vez com o rascunho lido; depois o grafo da tela é a verdade.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const initial = useMemo(() => fromGraph(flow.draft_graph), [flow.id, montagem]);
  // Atraso fora do limite (legado acima de 23 h, sem valor ou campo inválido): o bloco já mostra o erro sem
  // esperar o save, e o Publicar para na tela. O grafo da tela vem do onChange do canvas.
  const [grafo, setGrafo] = useState<FlowGraph | null>(null);
  const locais = useMemo(() => delayIssues(grafo?.nodes ?? initial.nodes), [grafo, initial]);
  const issues = useMemo(() => juntarErros(save.errors, locais), [save.errors, locais]);

  const [publicando, setPublicando] = useState(false);
  const publicarRef = useRef<HTMLButtonElement>(null);
  const [pendencias, setPendencias] = useState<FlowValidationError[] | null>(null);
  const [lista, setLista] = useState(false);
  // 409 do publicar: "Fluxo alterado em outra aba." (o api.ts mapeia pelo código).
  const [conflito, setConflito] = useState<string | null>(null);
  const [recarregando, setRecarregando] = useState(false);
  const [erroPublicar, setErroPublicar] = useState<ApiError | null>(null);
  // "Publicado · versão N" ou "Publicado com N avisos"; some sozinho (a lista dos avisos fica na faixa do topo).
  const [aviso, setAviso] = useState<string | null>(null);
  useEffect(() => {
    if (!aviso) return;
    const t = window.setTimeout(() => setAviso(null), 2600);
    return () => window.clearTimeout(t);
  }, [aviso]);
  // Avisos da faixa e dos blocos: os do último publicar até o próximo save terminar; depois, os do save (vazio limpa).
  const [publicado, setPublicado] = useState<{
    savedAt: string | null;
    avisos: PublishWarning[];
  } | null>(null);
  const avisos = publicado && publicado.savedAt === save.savedAt ? publicado.avisos : save.warnings;
  // savedAt atual, lido na hora: o publicar faz o flush antes, e o save desse flush muda o savedAt depois do render que
  // criou a função. Gravar o savedAt capturado no render faria os avisos do publicar sumirem na hora.
  const savedAtAtual = useRef(save.savedAt);
  savedAtAtual.current = save.savedAt;

  const publicar = async () => {
    if (publicando) return;
    // Erro de atraso na tela: o servidor recusaria (ou nem veria o valor do campo). A lista abre sem chamada.
    if (locais.length) {
      setErroPublicar(null);
      setConflito(null);
      setPendencias(issues);
      setLista(true);
      return;
    }
    setPublicando(true);
    setErroPublicar(null);
    setConflito(null);
    setLista(false);
    try {
      // O publicar lê o rascunho salvo: primeiro o servidor recebe o que está na tela.
      if (!(await flushNow())) return;
      const result = await publishFlow(flow.id);
      if (!result.ok) {
        setPendencias(result.issues);
        showIssues(result.issues);
        if (result.issues.length) setLista(true);
        else setErroPublicar(new ApiError(null, PUBLICAR_FALHOU));
        return;
      }
      setPendencias(null);
      queryClient.setQueryData<FlowDraft | null>(["flow-draft", workspaceId, flow.id], (old) =>
        old ? { ...old, status: "active", active_version_id: result.version_id } : old,
      );
      void queryClient.invalidateQueries({ queryKey: ["flows", workspaceId] });
      void queryClient.invalidateQueries({ queryKey: ["flow-trigger", flow.id] });
      const n = result.warnings.length;
      setAviso(
        n
          ? `Publicado com ${n} ${n === 1 ? "aviso" : "avisos"}`
          : `Publicado · versão ${result.version}`,
      );
      setPublicado({ savedAt: savedAtAtual.current, avisos: result.warnings });
      rascunhoIa.aceitar();
    } catch (err) {
      const error = err instanceof ApiError ? err : new ApiError(null, PUBLICAR_FALHOU);
      if (error.code === "409") setConflito(error.message);
      else setErroPublicar(error);
    } finally {
      setPublicando(false);
    }
  };

  // Um Recarregar de cada vez; só conclui com o rascunho do servidor. Se a leitura falha, nada muda no editor.
  const recarregarRef = useRef(false);
  const [recarregarFalhou, setRecarregarFalhou] = useState(false);
  const recarregar = async () => {
    if (recarregarRef.current) return;
    recarregarRef.current = true;
    setRecarregando(true);
    setRecarregarFalhou(false);
    // O canvas (e o painel aberto) é refeito no mesmo render em que a faixa sai.
    const ok = await reload(() => {
      setConflito(null);
      setPendencias(null);
      setGrafo(null);
      setMontagem((m) => m + 1);
    });
    if (!ok) setRecarregarFalhou(true);
    recarregarRef.current = false;
    setRecarregando(false);
  };

  useBlocker({
    shouldBlockFn: () => !window.confirm(SAIR),
    enableBeforeUnload: unsaved,
    disabled: !unsaved,
  });

  const archived = flow.status === "archived";
  const denied = (role !== "admin" && role !== "editor") || save.error?.code === "403";
  const readOnly = archived || denied;
  const motivo = archived ? ARQUIVADO : denied ? SEM_PERMISSAO : null;
  // 409 do save (outra aba ou pessoa salvou antes): faixa de conflito, salvamento parado e Publicar desabilitado.
  const conflitoSave =
    save.status === "error" && save.error?.code === "409" ? save.error.message : null;
  const saveError =
    save.status === "error" && save.error?.code !== "403" && !conflitoSave ? save.error : null;

  return (
    // O provider fica em volta do cabeçalho também: a lista do Publicar leva ao bloco no canvas.
    <ReactFlowProvider key={montagem}>
      <div className={SANGRIA}>
        <FlowHeader
          name={flow.name}
          status={flow.status}
          readOnly={readOnly}
          save={{
            ...save,
            savedAt: save.savedAt ?? flow.updated_at,
            errors: issues,
            issues: save.issues === null && !locais.length ? null : issues.length,
          }}
          canRetry={saveError !== null && saveError.code !== "401" && saveError.code !== "404"}
          onRetry={retrySave}
          publish={{
            busy: publicando,
            issues: pendencias,
            open: lista,
            onOpenChange: setLista,
            onPublish: () => void publicar(),
            buttonRef: publicarRef,
            disabled: conflitoSave !== null,
          }}
        />
        {rascunhoIa.aviso && (
          <div
            role="status"
            className="flex flex-wrap items-center gap-2.5 bg-lavender px-4 py-2.5 text-[13px]"
          >
            <Sparkles className="size-4 shrink-0 text-primary" strokeWidth={1.7} aria-hidden />
            <span className="flex-1">Rascunho gerado por IA. Revise antes de publicar.</span>
          </div>
        )}
        {motivo && (
          <div
            role="status"
            className="flex flex-wrap items-center gap-2.5 bg-warning-soft px-4 py-2.5 text-[13px]"
          >
            <AlertTriangle className="size-4 shrink-0 text-warning" strokeWidth={1.7} aria-hidden />
            <span className="flex-1">{motivo}</span>
          </div>
        )}
        {saveError && (
          <div
            role="alert"
            className="flex flex-wrap items-center gap-2.5 bg-destructive-soft px-4 py-2.5 text-[13px]"
          >
            <AlertCircle
              className="size-4 shrink-0 text-destructive"
              strokeWidth={1.7}
              aria-hidden
            />
            <span className="flex-1">{saveError.message}</span>
            {saveError.code === "401" && (
              <BotaoSecundario asChild className="h-[30px] px-3 text-[13px]">
                <Link to="/login">Entrar de novo</Link>
              </BotaoSecundario>
            )}
          </div>
        )}
        {(conflitoSave ?? conflito) && (
          <div
            role="alert"
            className="flex flex-wrap items-center gap-2.5 bg-warning-soft px-4 py-2.5 text-[13px]"
          >
            <AlertTriangle className="size-4 shrink-0 text-warning" strokeWidth={1.7} aria-hidden />
            <span className="flex min-w-0 flex-1 flex-col gap-0.5">
              <span>{conflitoSave ?? conflito}</span>
              {conflitoSave && <span className="text-muted-foreground">{NAO_SALVAS}</span>}
              {recarregarFalhou && <span className="text-destructive">{RECARREGAR_FALHOU}</span>}
            </span>
            <BotaoSecundario
              className="h-[30px] gap-1.5 px-3 text-[13px]"
              disabled={recarregando}
              carregando={recarregando}
              onClick={() => void recarregar()}
            >
              {recarregando && <Loader2 className="size-3.5 animate-spin" aria-hidden />}
              Recarregar
            </BotaoSecundario>
          </div>
        )}
        {avisos.length > 0 && <FaixaAvisos avisos={avisos} />}
        {erroPublicar && (
          <div
            role="alert"
            className="flex flex-wrap items-center gap-2.5 bg-destructive-soft px-4 py-2.5 text-[13px]"
          >
            <AlertCircle
              className="size-4 shrink-0 text-destructive"
              strokeWidth={1.7}
              aria-hidden
            />
            <span className="flex-1">{erroPublicar.message}</span>
            {erroPublicar.code === "401" && (
              <BotaoSecundario asChild className="h-[30px] px-3 text-[13px]">
                <Link to="/login">Entrar de novo</Link>
              </BotaoSecundario>
            )}
          </div>
        )}
        <FluxoAtualContext.Provider
          value={{ id: flow.id, status: flow.status, activeVersionId: flow.active_version_id }}
        >
          <FlowCanvas
            initial={initial}
            readOnly={readOnly}
            onChange={(g) => {
              markChanged(semMarcas(g));
              setGrafo(g);
            }}
            issues={issues}
            warnings={avisos}
          />
        </FluxoAtualContext.Provider>
      </div>
      {aviso && <AvisoPublicado texto={aviso} />}
    </ReactFlowProvider>
  );
}

// Publicado: "Publicado · versão N" ou, com avisos, "Publicado com N avisos" (a lista fica na faixa do topo). Some
// sozinho; o leitor de tela ouve o texto.
function AvisoPublicado({ texto }: { texto: string }) {
  // A região anunciada já existe vazia quando o texto chega: o leitor de tela anuncia a mudança.
  const [anuncio, setAnuncio] = useState("");
  useEffect(() => {
    const t = window.setTimeout(() => setAnuncio(texto), 150);
    return () => window.clearTimeout(t);
  }, [texto]);
  return (
    <div className="fixed bottom-6 left-1/2 z-50 flex w-max max-w-[calc(100vw-32px)] -translate-x-1/2 items-center gap-2.5 rounded-xl bg-card px-4 py-3 text-sm shadow-modal">
      <span role="status" className="sr-only">
        {anuncio}
      </span>
      <span className="size-2 shrink-0 rounded-full bg-success" aria-hidden />
      <span aria-hidden>{texto}</span>
    </div>
  );
}

// Avisos do último salvar ou publicar (fix-ig, Manywolf docs/recados-front.md:594-602): não barram nada. Cada aviso diz
// o bloco; o clique seleciona, centraliza e abre o painel, pelo mesmo caminho da lista "Corrija antes de publicar".
// node_id que não está no grafo aparece só aqui, sem botão.
function FaixaAvisos({ avisos }: { avisos: PublishWarning[] }) {
  const { getNodes } = useReactFlow<BuilderNode, Edge>();
  const irPara = useFocusFlowNode();
  const nodes = getNodes();
  const total = avisos.length;
  const contagem = `${total} ${total === 1 ? "aviso" : "avisos"}`;
  return (
    <div role="status" className="flex items-start gap-2.5 bg-warning-soft px-4 py-2.5 text-[13px]">
      <AlertTriangle
        className="mt-0.5 size-4 shrink-0 text-warning"
        strokeWidth={1.7}
        aria-hidden
      />
      <div className="flex min-w-0 flex-1 flex-col gap-1.5">
        <span>
          <b className="font-semibold">{contagem}</b> neste fluxo. Eles não impedem o fluxo de
          rodar.
        </span>
        <ul
          aria-label={`Avisos do fluxo: ${contagem}`}
          className="rolagem-wf -m-1 flex max-h-[132px] flex-col gap-1.5 overflow-y-auto p-1"
        >
          {avisos.map((a, i) => {
            const node = a.node_id ? nodes.find((n) => n.id === a.node_id) : undefined;
            const conteudo = (
              <span className="min-w-0 flex-1">
                {node && <b className="font-semibold">{nodeTitle(node.type!, node.data)}: </b>}
                {warningText(a)}
              </span>
            );
            return (
              <li key={`${a.code}-${a.node_id ?? ""}-${i}`} className="flex flex-col">
                {node ? (
                  <button
                    type="button"
                    onClick={() => irPara(node.id)}
                    className={cn(
                      "flex items-center gap-2 rounded-lg px-2 py-1.5 text-left hover:bg-card",
                      foco,
                    )}
                  >
                    {conteudo}
                    <ChevronRight className="size-4 shrink-0" aria-hidden />
                  </button>
                ) : (
                  <p className="flex items-center gap-2 px-2 py-1.5">{conteudo}</p>
                )}
              </li>
            );
          })}
        </ul>
      </div>
    </div>
  );
}

function BuilderSkeleton() {
  return (
    <div className={SANGRIA} role="status" aria-busy="true" aria-label="Carregando fluxo">
      <FlowHeaderSkeleton />
      <div className="flex min-h-0 flex-1 flex-col overflow-hidden xl:flex-row">
        <div className="flex shrink-0 gap-1.5 overflow-hidden border-b bg-background p-3.5 xl:w-[200px] xl:flex-col xl:border-b-0 xl:border-r">
          {Array.from({ length: 7 }).map((_, i) => (
            <Esqueleto key={i} className="h-[42px] w-[150px] shrink-0 rounded-lg xl:w-full" />
          ))}
        </div>
        <div className="relative min-h-[460px] flex-1 bg-sunken bg-[radial-gradient(hsl(var(--canvas-dot))_1px,transparent_1px)] bg-[length:20px_20px] xl:min-h-0">
          <Esqueleto className="absolute left-[12%] top-[18%] h-[104px] w-[240px] rounded-[14px]" />
          <Esqueleto className="absolute left-[40%] top-[30%] h-[88px] w-[260px] rounded-[14px]" />
          <Esqueleto className="absolute left-[64%] top-[48%] h-[124px] w-[260px] rounded-[14px]" />
        </div>
      </div>
    </div>
  );
}
