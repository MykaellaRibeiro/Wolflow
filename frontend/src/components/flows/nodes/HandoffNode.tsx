// Passar para a equipe (contrato: handoff). Bloco final: entrada, nenhuma saída.
import { memo } from "react";
import type { NodeProps } from "@xyflow/react";

import type { BuilderNode } from "../flowGraph";
import { Apoio, NodeBase } from "./NodeBase";

export const HandoffNode = memo(function HandoffNode(props: NodeProps<BuilderNode>) {
  return (
    <NodeBase {...props}>
      <Apoio>A conversa passa para a equipe e o fluxo termina aqui.</Apoio>
    </NodeBase>
  );
});
