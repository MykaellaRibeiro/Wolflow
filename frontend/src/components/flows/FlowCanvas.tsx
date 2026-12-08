// Canvas do builder com @xyflow/react: paleta, nós, ligações, zoom e mini mapa no visual do EditorFluxo.tsx.
// O canvas guarda o grafo; a cada mudança de conteúdo (não de seleção) entrega o grafo inteiro em onChange.
import "@xyflow/react/dist/style.css";

import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type CSSProperties,
  type DragEvent,
  type KeyboardEvent,
} from "react";
import {
  addEdge,
  Background,
  BackgroundVariant,
  MiniMap,
  Panel,
  ReactFlow,
  useEdgesState,
  useNodesState,
  useReactFlow,
  useUpdateNodeInternals,
  useViewport,
  type Connection,
  type Edge,
  type EdgeChange,
  type FitViewOptions,
  type IsValidConnection,
  type NodeChange,
  type OnSelectionChangeParams,
} from "@xyflow/react";
import { Maximize, Minus, Plus, Undo2 } from "lucide-react";

import { foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useTags } from "@/hooks/useTags";
import type { FlowGraph, FlowNodeType, FlowValidationError, PublishWarning } from "@/lib/api";
import { FlowPalette } from "./FlowPalette";
import { LigacaoComLixeira } from "./LigacaoComLixeira";
import { FlowPanel } from "./panels/FlowPanel";
import {
  canConnect,
  DND_TYPE,
  isNodeType,
  issueItems,
  makeNode,
  newId,
  NodeIssuesContext,
  NodeWarningsContext,
  nodeSummary,
  outputsOf,
  respostaDoGatilho,
  toGraph,
  warningText,
  type BuilderNode,
  type NodeData,
} from "./flowGraph";
import { nodeTitle, nodeWidth } from "./nodeLook";
import { ActionNode } from "./nodes/ActionNode";
import { ConditionNode } from "./nodes/ConditionNode";
import { DelayNode } from "./nodes/DelayNode";
import { HandoffNode } from "./nodes/HandoffNode";
import { PublicReplyNode } from "./nodes/PublicReplyNode";
import { SendMessageNode } from "./nodes/SendMessageNode";
import { TriggerNode } from "./nodes/TriggerNode";
import { WaitReplyNode } from "./nodes/WaitReplyNode";

// Um bloco por tipo do contrato (docs/flow-graph-contract.md).
const edgeTypes = { lixeira: LigacaoComLixeira };
const nodeTypes = {
  trigger: TriggerNode,
  send_message: SendMessageNode,
  wait_reply: WaitReplyNode,
  delay: DelayNode,
  condition: ConditionNode,
  action: ActionNode,
  public_reply: PublicReplyNode,
  handoff: HandoffNode,
};
const MIN_ZOOM = 0.4;
const MAX_ZOOM = 1.4;
// Respiro maior embaixo: o mini mapa e o zoom não cobrem nó depois do ajuste. Abaixo de 70% o texto
// do nó fica ilegível (celular); o resto do fluxo fica a um arrasto de distância.
const FIT: FitViewOptions<BuilderNode> = {
  padding: { top: "48px", right: "48px", bottom: "112px", left: "48px" },
  maxZoom: 1,
  minZoom: 0.7,
};
const HISTORICO = 50;
// Cores do canvas pelos tokens; as variáveis do xyflow cobrem o que ele desenha sozinho.
const VARIAVEIS = {
  "--xy-connectionline-stroke": "hsl(var(--primary))",
  "--xy-connectionline-stroke-width": "1.6",
  "--xy-edge-stroke-selected": "hsl(var(--foreground))",
  "--xy-selection-background-color": "hsl(var(--lavender))",
  "--xy-selection-border": "1px dashed hsl(var(--primary))",
} as CSSProperties;
// Leitor de tela em pt-BR (o padrão do xyflow é em inglês).
const ROTULOS = {
  "node.a11yDescription.default":
    "Aperte Enter ou espaço para selecionar o bloco. Delete apaga; as setas movem.",
  "node.a11yDescription.keyboardDisabled": "Aperte Enter ou espaço para selecionar o bloco.",
  "node.a11yDescription.ariaLiveMessage": ({
    direction,
    x,
    y,
  }: {
    direction: string;
    x: number;
    y: number;
  }) =>
    `Bloco movido para ${direction === "left" ? "a esquerda" : direction === "right" ? "a direita" : direction === "up" ? "cima" : "baixo"}. Posição ${x}, ${y}.`,
  "edge.a11yDescription.default":
    "Aperte Enter ou espaço para selecionar a ligação. Delete apaga a ligação.",
  "minimap.ariaLabel": "Mini mapa do fluxo",
  "handle.ariaLabel": "Porta de ligação",
};

type Snapshot = { nodes: BuilderNode[]; edges: Edge[] };
type Props = {
  initial: Snapshot;
  readOnly: boolean;
  onChange: (graph: FlowGraph) => void;
  // validation_errors da última validação (save ou publicar); o bloco mostra o texto de produto
  issues?: FlowValidationError[];
  // avisos do último salvar ou publicar (não barram); só os de bloco que existe no grafo marcam o bloco
  warnings?: PublishWarning[];
};

// O ReactFlowProvider fica na página (FlowBuilder.tsx): o cabeçalho também usa o canvas (ir ao bloco).
export function FlowCanvas(props: Props) {
  return <CanvasBody {...props} />;
}

// Seleção e medidas não mudam o grafo; o resto (mover, criar, apagar) muda.
const mudaNo = (c: NodeChange<BuilderNode>) =>
  c.type === "add" ||
  c.type === "remove" ||
  c.type === "replace" ||
  (c.type === "position" && !c.dragging);
const mudaLigacao = (c: EdgeChange) =>
  c.type === "add" || c.type === "remove" || c.type === "replace";

function CanvasBody({ initial, readOnly, onChange, issues, warnings }: Props) {
  const [nodes, setNodes, applyNodes] = useNodesState<BuilderNode>(initial.nodes);
  const [edges, setEdges, applyEdges] = useEdgesState<Edge>(initial.edges);
  const { screenToFlowPosition, getNodes, getEdges, setCenter, getZoom } = useReactFlow<
    BuilderNode,
    Edge
  >();
  const changed = useRef(false);
  const onChangeRef = useRef(onChange);
  useEffect(() => {
    onChangeRef.current = onChange;
  });

  // Desfazer e refazer: cada mudança de conteúdo guarda o grafo anterior (até 50).
  const committed = useRef<Snapshot>(initial);
  const past = useRef<Snapshot[]>([]);
  const future = useRef<Snapshot[]>([]);
  const restoring = useRef(false);
  const [, setHistoryVersion] = useState(0);

  useEffect(() => {
    if (!changed.current) return;
    changed.current = false;
    if (!restoring.current) {
      past.current = [...past.current.slice(1 - HISTORICO), committed.current];
      future.current = [];
    }
    restoring.current = false;
    committed.current = { nodes, edges };
    setHistoryVersion((v) => v + 1);
    onChangeRef.current(toGraph(nodes, edges));
  }, [nodes, edges]);

  const restore = useCallback(
    (from: { current: Snapshot[] }, to: { current: Snapshot[] }) => {
      const snap = from.current.pop();
      if (!snap) return;
      to.current.push(committed.current);
      restoring.current = true;
      changed.current = true;
      setNodes(snap.nodes);
      setEdges(snap.edges);
    },
    [setNodes, setEdges],
  );
  const undo = useCallback(() => restore(past, future), [restore]);
  const redo = useCallback(() => restore(future, past), [restore]);
  const onKeyDown = (e: KeyboardEvent) => {
    // Enter num bloco: o painel dele abre (pela seleção) e o foco entra nele, mesmo se já estava aberto.
    if (e.key === "Enter" && (e.target as HTMLElement).classList.contains("react-flow__node")) {
      requestAnimationFrame(() =>
        requestAnimationFrame(() =>
          document.querySelector<HTMLElement>("aside[aria-labelledby] h2")?.focus(),
        ),
      );
    }
  };
  // Desfazer e refazer valem na página toda do builder: depois de apagar pela lixeira, o botão some com
  // o bloco e o foco cai no body. Dentro de um campo, Ctrl+Z é o desfazer do próprio texto.
  useEffect(() => {
    if (readOnly) return;
    const atalho = (e: globalThis.KeyboardEvent) => {
      if (!(e.ctrlKey || e.metaKey) || e.defaultPrevented) return;
      const alvo = e.target as HTMLElement | null;
      if (alvo?.closest?.("input, textarea, select, [contenteditable=true]")) return;
      const key = e.key.toLowerCase();
      if (key !== "z" && key !== "y") return;
      e.preventDefault();
      if (key === "y" || e.shiftKey) redo();
      else undo();
    };
    document.addEventListener("keydown", atalho);
    return () => document.removeEventListener("keydown", atalho);
  }, [readOnly, undo, redo]);

  const onNodesChange = useCallback(
    (changes: NodeChange<BuilderNode>[]) => {
      // Posição final em pixel inteiro: o rascunho guarda layout limpo.
      const next = changes.map((c) =>
        c.type === "position" && c.position && !c.dragging
          ? { ...c, position: { x: Math.round(c.position.x), y: Math.round(c.position.y) } }
          : c,
      );
      if (next.some(mudaNo)) changed.current = true;
      applyNodes(next);
    },
    [applyNodes],
  );
  const onEdgesChange = useCallback(
    (changes: EdgeChange[]) => {
      if (changes.some(mudaLigacao)) changed.current = true;
      applyEdges(changes);
    },
    [applyEdges],
  );
  const onConnect = useCallback(
    (c: Connection) => {
      changed.current = true;
      setEdges((es) => addEdge({ ...c, id: newId("ligacao") }, es));
    },
    [setEdges],
  );
  const isValidConnection: IsValidConnection = useCallback(
    (c) => canConnect(c, getNodes(), getEdges()),
    [getNodes, getEdges],
  );

  const add = (type: FlowNodeType, at: { x: number; y: number }) => {
    const node = makeNode(type, { x: at.x - nodeWidth(type) / 2, y: at.y - 22 });
    changed.current = true;
    setNodes((ns) => [...ns.map((n) => ({ ...n, selected: false })), { ...node, selected: true }]);
    return node;
  };
  // Teclado (ou clique): o bloco entra abaixo do mais baixo, já ligado na saída padrão dele quando
  // o contrato deixa, e a vista vai até o bloco novo.
  // Painel do bloco selecionado (um só): abre ao selecionar, pelo clique ou pelo Enter no bloco.
  const [aberto, setAberto] = useState<string | null>(null);
  const updateNodeInternals = useUpdateNodeInternals();
  const onSelectionChange = useCallback(({ nodes: sel }: OnSelectionChangeParams<BuilderNode>) => {
    setAberto(sel.length === 1 ? sel[0]!.id : null);
  }, []);
  // Mudança do painel vai para o grafo (e para o save). Opção removida leva junto a ligação dela.
  const updateData = (id: string, data: NodeData) => {
    const node = nodes.find((n) => n.id === id);
    if (!node || readOnly) return;
    const saidas = outputsOf(node.type!, data).map((o) => o.id);
    changed.current = true;
    setNodes((ns) => ns.map((n) => (n.id === id ? { ...n, data } : n)));
    setEdges((es) => es.filter((e) => e.source !== id || saidas.includes(e.sourceHandle ?? null)));
    requestAnimationFrame(() => updateNodeInternals(id));
  };
  // Blocos e ligações trocados juntos (resposta no comentário pelo gatilho): uma entrada no Desfazer.
  const setGraph = (g: Snapshot) => {
    if (readOnly) return;
    changed.current = true;
    setNodes(g.nodes);
    setEdges(g.edges);
  };
  const fechar = () => {
    const id = aberto;
    setNodes((ns) => ns.map((n) => (n.selected ? { ...n, selected: false } : n)));
    setAberto(null);
    if (id) {
      requestAnimationFrame(() =>
        document
          .querySelector<HTMLElement>(`.react-flow__node[data-id="${CSS.escape(id)}"]`)
          ?.focus(),
      );
    }
  };
  const noAberto = nodes.find((n) => n.id === aberto);

  const addBelow = (type: FlowNodeType) => {
    const last = nodes.reduce<BuilderNode | null>(
      (low, n) => (!low || n.position.y > low.position.y ? n : low),
      null,
    );
    const x = last ? last.position.x + (last.measured?.width ?? nodeWidth(last.type!)) / 2 : 0;
    const y = last ? last.position.y + (last.measured?.height ?? 100) + 82 : 0;
    const node = add(type, { x, y });
    if (last && outputsOf(last.type!, last.data).some((o) => o.id === null)) {
      const link = { source: last.id, target: node.id, sourceHandle: null, targetHandle: null };
      if (canConnect(link, [...nodes, node], edges)) {
        setEdges((es) => addEdge({ ...link, id: newId("ligacao") }, es));
      }
    }
    void setCenter(x, y + 40, { zoom: getZoom(), duration: 200 });
  };
  const onDragOver = (e: DragEvent) => {
    if (readOnly || !e.dataTransfer.types.includes(DND_TYPE)) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = "move";
  };
  const onDrop = (e: DragEvent) => {
    const type = e.dataTransfer.getData(DND_TYPE);
    if (readOnly || !isNodeType(type) || type === "trigger") return;
    e.preventDefault();
    add(type, screenToFlowPosition({ x: e.clientX, y: e.clientY }));
  };

  const issuesByNode = useMemo(() => {
    const map = new Map<string, string[]>();
    for (const i of issueItems(issues ?? [], nodes, edges)) {
      if (i.nodeId) map.set(i.nodeId, [...(map.get(i.nodeId) ?? []), i.text]);
    }
    return map;
  }, [issues, nodes, edges]);
  // Avisos por bloco, no mesmo padrão dos erros; node_id que não está no grafo fica só na faixa do editor.
  const warningsByNode = useMemo(() => {
    const ids = new Set(nodes.map((n) => n.id));
    const map = new Map<string, string[]>();
    for (const w of warnings ?? []) {
      if (!w.node_id || !ids.has(w.node_id)) continue;
      const texto = warningText(w);
      const atuais = map.get(w.node_id) ?? [];
      if (!atuais.includes(texto)) map.set(w.node_id, [...atuais, texto]);
    }
    return map;
  }, [warnings, nodes]);
  // Nome do bloco para o leitor de tela: tipo, resumo, saídas (ligadas ou não) e erro.
  // As variáveis são lidas por extenso, não soletradas.
  const { tags, loading: tagsLoading } = useTags();
  const namedNodes = useMemo(() => {
    const tagName = (id: unknown) =>
      tags.find((t) => t.id === id)?.name ?? (tagsLoading ? "carregando" : "apagada");
    const responde = respostaDoGatilho({ nodes, edges }) ? ", responde o comentário" : "";
    return nodes.map((n) => {
      const erro = issuesByNode.get(n.id);
      const aviso = warningsByNode.get(n.id);
      const saidas = outputsOf(n.type!, n.data).map((o) => {
        const ligada = edges.some((e) => e.source === n.id && (e.sourceHandle ?? null) === o.id);
        return `${o.label ?? "saída"} ${ligada ? "ligada" : "sem ligação"}`;
      });
      const nome = [
        `${nodeTitle(n.type!, n.data)}: ${nodeSummary(n.type!, n.data, tagName)}${n.type === "trigger" && n.data["kind"] !== "ig_dm_keyword" ? responde : ""}`,
        saidas.length ? `Saídas: ${saidas.join(", ")}` : "Sem saída",
        erro && `Erro: ${erro.join(" ")}`,
        aviso && `Aviso: ${aviso.join(" ")}`,
      ]
        .filter(Boolean)
        .join(". ")
        .replace(/{{first_name}}/g, "primeiro nome")
        .replace(/{{username}}/g, "nome de usuário");
      return { ...n, ariaLabel: nome };
    });
  }, [nodes, edges, tags, tagsLoading, issuesByNode, warningsByNode]);
  // Ligação de botão em flame, a que sai do gatilho em subtle (pacote: border-strong, abaixo de 3:1),
  // as outras em primary. A cor vai pela variável do xyflow para o foco e a seleção trocarem a cor.
  // Ligação com o mouse em cima: mostra a lixeira no meio da linha.
  const [ligacaoHover, setLigacaoHover] = useState<string | null>(null);
  const styledEdges = useMemo(() => {
    const byId = new Map(nodes.map((n) => [n.id, n]));
    const titulo = (id: string) => {
      const n = byId.get(id);
      return n ? nodeTitle(n.type!, n.data) : "bloco";
    };
    return edges.map((e) => {
      const from = byId.get(e.source)?.type;
      const tone =
        from === "send_message" && e.sourceHandle
          ? "flame"
          : from === "trigger"
            ? "subtle"
            : "primary";
      const style = {
        "--xy-edge-stroke": `hsl(var(--${tone}))`,
        strokeWidth: e.selected ? 2.6 : 1.6,
      } as CSSProperties;
      // Nome em pt-BR, pelos blocos (o padrão do xyflow é em inglês e usa os ids).
      const saida = byId.get(e.source)
        ? outputsOf(from!, byId.get(e.source)!.data).find((o) => o.id === (e.sourceHandle ?? null))
        : undefined;
      const ariaLabel = `Ligação de ${titulo(e.source)}${saida?.label ? ` (${saida.label})` : ""} para ${titulo(e.target)}`;
      const data = {
        ...e.data,
        mostrarLixeira: !readOnly && (e.selected || ligacaoHover === e.id),
        onHover: setLigacaoHover,
      };
      return { ...e, type: "lixeira", style, ariaLabel, data };
    });
  }, [nodes, edges, readOnly, ligacaoHover]);

  const soGatilho = nodes.every((n) => n.type === "trigger");

  return (
    <div
      onKeyDown={onKeyDown}
      className="relative flex min-h-0 flex-1 flex-col overflow-auto xl:flex-row xl:overflow-hidden"
    >
      {!readOnly && <FlowPalette onAdd={addBelow} />}
      <div className="relative min-h-[460px] min-w-0 flex-1 xl:min-h-0">
        {/* Antes do canvas no DOM: o Tab chega no zoom sem passar por todos os blocos. */}
        <Controles
          podeDesfazer={!readOnly && past.current.length > 0}
          onDesfazer={readOnly ? null : undo}
        />
        <NodeIssuesContext.Provider value={issuesByNode}>
          <NodeWarningsContext.Provider value={warningsByNode}>
            <ReactFlow<BuilderNode, Edge>
              nodes={namedNodes}
              edges={styledEdges}
              nodeTypes={nodeTypes}
              edgeTypes={edgeTypes}
              onEdgeMouseEnter={(_, e) => setLigacaoHover(e.id)}
              onEdgeMouseLeave={() => setLigacaoHover(null)}
              onNodesChange={onNodesChange}
              onEdgesChange={onEdgesChange}
              onConnect={onConnect}
              onSelectionChange={onSelectionChange}
              isValidConnection={isValidConnection}
              onDragOver={onDragOver}
              onDrop={onDrop}
              nodesDraggable={!readOnly}
              nodesConnectable={!readOnly}
              deleteKeyCode={readOnly ? null : ["Delete", "Backspace"]}
              fitView
              fitViewOptions={FIT}
              minZoom={MIN_ZOOM}
              maxZoom={MAX_ZOOM}
              proOptions={{ hideAttribution: true }}
              ariaLabelConfig={ROTULOS}
              style={VARIAVEIS}
              aria-label="Canvas do fluxo"
            >
              <Background
                variant={BackgroundVariant.Dots}
                gap={20}
                size={2}
                color="hsl(var(--canvas-dot))"
                bgColor="hsl(var(--sunken))"
              />
              {soGatilho && (
                <Panel position="top-center" style={{ margin: 16 }}>
                  <p className="rounded-xl bg-card px-4 py-2.5 text-center text-[13px] shadow-card">
                    {readOnly
                      ? "Este fluxo ainda não tem blocos depois do gatilho."
                      : "Arraste um bloco para começar o fluxo."}
                  </p>
                </Panel>
              )}
              {/* Mini mapa: só em telas largas */}
              <MiniMap<BuilderNode>
                className="hidden overflow-hidden rounded-[10px] shadow-card lg:block"
                style={{ width: 168, height: 76, margin: 12 }}
                bgColor="hsl(var(--card))"
                nodeColor={(n) =>
                  n.selected ? "hsl(var(--primary))" : "hsl(var(--border-strong))"
                }
                nodeStrokeWidth={0}
                nodeBorderRadius={2}
                maskColor="hsl(var(--card) / 0.55)"
                maskStrokeColor="hsl(var(--flame) / 0.6)"
                maskStrokeWidth={1.5}
              />
            </ReactFlow>
          </NodeWarningsContext.Provider>
        </NodeIssuesContext.Provider>
      </div>
      {noAberto && (
        <FlowPanel
          node={noAberto}
          nodes={nodes}
          edges={edges}
          readOnly={readOnly}
          onChange={(data) => updateData(noAberto.id, data)}
          onChangeNode={updateData}
          onGraph={setGraph}
          onClose={fechar}
        />
      )}
    </div>
  );
}

function Controles({
  podeDesfazer,
  onDesfazer,
}: {
  podeDesfazer: boolean;
  onDesfazer: (() => void) | null;
}) {
  const { zoomTo, fitView } = useReactFlow();
  const { zoom } = useViewport();
  const ir = (z: number) => zoomTo(Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, z)), { duration: 150 });
  const botao = cn(
    "grid size-8 place-items-center rounded-lg hover:bg-muted disabled:opacity-40",
    foco,
  );
  return (
    <div className="absolute bottom-3 left-3 z-10 flex gap-1 rounded-xl bg-card p-1 shadow-card">
      <button
        type="button"
        aria-label="Diminuir zoom"
        disabled={zoom <= MIN_ZOOM + 0.001}
        onClick={() => void ir(Math.round((zoom - 0.1) * 10) / 10)}
        className={botao}
      >
        <Minus className="size-4" aria-hidden />
      </button>
      <span className="grid min-w-12 place-items-center font-mono text-xs">
        {Math.round(zoom * 100)}%
      </span>
      <button
        type="button"
        aria-label="Aumentar zoom"
        disabled={zoom >= MAX_ZOOM - 0.001}
        onClick={() => void ir(Math.round((zoom + 0.1) * 10) / 10)}
        className={botao}
      >
        <Plus className="size-4" aria-hidden />
      </button>
      <button
        type="button"
        aria-label="Ajustar à tela"
        onClick={() => void fitView({ ...FIT, duration: 200 })}
        className={botao}
      >
        <Maximize className="size-4" aria-hidden />
      </button>
      {onDesfazer && (
        <button
          type="button"
          aria-label="Desfazer (Ctrl+Z)"
          title="Desfazer (Ctrl+Z)"
          disabled={!podeDesfazer}
          onClick={onDesfazer}
          className={botao}
        >
          <Undo2 className="size-4" aria-hidden />
        </button>
      )}
    </div>
  );
}
