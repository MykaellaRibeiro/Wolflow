// Resposta pública (contrato: public_reply). Saída padrão. Prévia: quantas variações e a primeira,
// com as variáveis destacadas.
import { memo } from "react";
import type { NodeProps } from "@xyflow/react";

import type { BuilderNode } from "../flowGraph";
import { Apoio, ComVariaveis, NodeBase } from "./NodeBase";

export const PublicReplyNode = memo(function PublicReplyNode(props: NodeProps<BuilderNode>) {
  const variants = (Array.isArray(props.data["variants"]) ? props.data["variants"] : []).filter(
    (v): v is string => typeof v === "string",
  );
  const n = variants.length;
  return (
    <NodeBase {...props}>
      <Apoio>
        {n} {n === 1 ? "variação" : "variações"} · sorteada a cada comentário
      </Apoio>
      <p className="line-clamp-2 text-xs [overflow-wrap:anywhere]">
        “<ComVariaveis texto={(variants[0] ?? "").trim()} />”
      </p>
    </NodeBase>
  );
});
