// Esperar (contrato: delay). Saída padrão. O título já diz "Esperar": o corpo mostra só o valor.
import { memo } from "react";
import type { NodeProps } from "@xyflow/react";

import { delaySegundos, segundosLabel, type BuilderNode } from "../flowGraph";
import { NodeBase } from "./NodeBase";

// "30 segundos": o número em JetBrains Mono (04-DESIGN), a unidade em Inter.
function ValorEsperar({ texto }: { texto: string }) {
  const [numero, ...unidade] = texto.split(" ");
  return (
    <span className="text-[13px] font-medium text-foreground">
      <span className="font-mono tabular-nums">{numero}</span> {unidade.join(" ")}
    </span>
  );
}

export const DelayNode = memo(function DelayNode(props: NodeProps<BuilderNode>) {
  return (
    <NodeBase {...props}>
      <ValorEsperar texto={segundosLabel(delaySegundos(props.data))} />
    </NodeBase>
  );
});
