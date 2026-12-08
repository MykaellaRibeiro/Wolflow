// Ligação do canvas: a curva do xyflow e, ao passar o mouse ou selecionar, uma lixeira no meio da linha.
// Apagar passa pelo deleteElements do xyflow, então entra no Desfazer e no save como o Delete do teclado.
// Ligação que sai da condição: "Passou" em success e "Não passou" em destructive; as outras como vêm do canvas.
import {
  BaseEdge,
  EdgeLabelRenderer,
  getBezierPath,
  useInternalNode,
  useReactFlow,
  type EdgeProps,
} from "@xyflow/react";
import { Trash2 } from "lucide-react";

import { foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { CONDITION_TONE } from "./nodeLook";

export type LigacaoData = {
  /** Lixeira visível: mouse em cima ou ligação selecionada (e quem vê pode editar). */
  mostrarLixeira?: boolean;
  /** Mouse em cima da lixeira mantém ela aberta (a linha perde o hover quando o mouse sai dela). */
  onHover?: (id: string | null) => void;
};

export function LigacaoComLixeira({
  id,
  source,
  sourceHandleId,
  sourceX,
  sourceY,
  targetX,
  targetY,
  sourcePosition,
  targetPosition,
  style,
  markerEnd,
  interactionWidth,
  data,
}: EdgeProps & { data?: LigacaoData }) {
  const { deleteElements } = useReactFlow();
  const deCondicao = useInternalNode(source)?.type === "condition";
  const tom = deCondicao && sourceHandleId ? CONDITION_TONE[sourceHandleId] : undefined;
  const estilo = tom
    ? ({ ...style, "--xy-edge-stroke": `hsl(var(--${tom}))` } as typeof style)
    : style;
  const [path, x, y] = getBezierPath({
    sourceX,
    sourceY,
    targetX,
    targetY,
    sourcePosition,
    targetPosition,
  });
  return (
    <>
      <BaseEdge
        id={id}
        path={path}
        style={estilo}
        {...(markerEnd ? { markerEnd } : {})}
        {...(interactionWidth !== undefined ? { interactionWidth } : {})}
      />
      {data?.mostrarLixeira && (
        <EdgeLabelRenderer>
          <button
            type="button"
            aria-label="Apagar ligação"
            title="Apagar ligação"
            onClick={() => void deleteElements({ edges: [{ id }] })}
            onMouseEnter={() => data.onHover?.(id)}
            onMouseLeave={() => data.onHover?.(null)}
            style={{ transform: `translate(-50%, -50%) translate(${x}px, ${y}px)` }}
            className={cn(
              "nodrag nopan pointer-events-auto absolute grid size-7 place-items-center rounded-full bg-card text-destructive shadow-card hover:bg-destructive-soft",
              foco,
            )}
          >
            <Trash2 className="size-3.5" strokeWidth={1.8} aria-hidden />
          </button>
        </EdgeLabelRenderer>
      )}
    </>
  );
}
