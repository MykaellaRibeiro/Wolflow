// Aguardar resposta (contrato: wait_reply). Saídas "reply" e "timeout", com rótulo, desenhadas na moldura.
import { memo } from "react";
import type { NodeProps } from "@xyflow/react";

import { minutesLabel, type BuilderNode } from "../flowGraph";
import { Apoio, NodeBase } from "./NodeBase";

export const WaitReplyNode = memo(function WaitReplyNode(props: NodeProps<BuilderNode>) {
  return (
    <NodeBase {...props}>
      <Apoio>
        Aguarda a resposta por até{" "}
        <span className="font-medium text-foreground">
          {minutesLabel(props.data["timeout_minutes"])}
        </span>
      </Apoio>
    </NodeBase>
  );
});
