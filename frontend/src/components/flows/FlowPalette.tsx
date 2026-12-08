// Paleta do builder (EditorFluxo.tsx): arrastar para o canvas; Enter ou clique adiciona abaixo do último bloco.
import { cn } from "@/components/wolflow/cn";
import { foco } from "@/components/wolflow/base";
import type { FlowNodeType } from "@/lib/api";
import { DND_TYPE } from "./flowGraph";
import { NODE_ICON, NODE_TONE } from "./nodeLook";

// Ordem do pacote; "Esperar" (delay) entra do contrato. O gatilho é único e já vem no canvas.
const PALETA: { type: FlowNodeType; rotulo: string; descricao?: string }[] = [
  { type: "send_message", rotulo: "Mensagem" },
  { type: "public_reply", rotulo: "Resposta pública" },
  { type: "wait_reply", rotulo: "Aguardar resposta" },
  { type: "delay", rotulo: "Esperar" },
  { type: "condition", rotulo: "Condição" },
  { type: "action", rotulo: "Ação", descricao: "Etiqueta, campo, aviso à equipe ou pausa" },
  { type: "handoff", rotulo: "Passar para a equipe" },
];

export function FlowPalette({ onAdd }: { onAdd: (type: FlowNodeType) => void }) {
  return (
    <div
      role="group"
      aria-label="Blocos do fluxo"
      className="rolagem-wf relative flex shrink-0 gap-1.5 overflow-auto border-b bg-background p-3.5 xl:w-[200px] xl:flex-col xl:border-b-0 xl:border-r"
    >
      <span className="whitespace-nowrap px-1 pb-1.5 pt-0.5 font-mono text-[11px] text-subtle">
        [Arraste para o canvas]
        <span id="dica-paleta" className="sr-only">
          Arraste para o canvas, ou aperte Enter para adicionar abaixo do último bloco.
        </span>
      </span>
      {PALETA.map((p) => {
        const Icone = NODE_ICON[p.type];
        return (
          <button
            key={p.type}
            type="button"
            draggable
            aria-describedby="dica-paleta"
            onDragStart={(e) => {
              e.dataTransfer.setData(DND_TYPE, p.type);
              e.dataTransfer.effectAllowed = "move";
            }}
            onClick={() => onAdd(p.type)}
            className={cn(
              "flex shrink-0 cursor-grab items-center gap-2.5 whitespace-nowrap rounded-lg bg-card px-2.5 py-2 text-left shadow-card active:cursor-grabbing xl:whitespace-normal",
              foco,
            )}
          >
            <span
              className={cn(
                "grid size-[26px] shrink-0 place-items-center rounded-lg",
                NODE_TONE[p.type] ?? "bg-muted text-muted-foreground",
              )}
            >
              <Icone className="size-3.5" strokeWidth={1.7} aria-hidden />
            </span>
            <span className="flex flex-col">
              <span className="text-[13px] font-medium">{p.rotulo}</span>
              {p.descricao && (
                <span className="text-xs leading-snug text-muted-foreground">{p.descricao}</span>
              )}
            </span>
          </button>
        );
      })}
    </div>
  );
}
