// Mensagem (contrato: send_message). Prévia: o texto no balão recebido, cortado em 2 linhas, com as
// variáveis destacadas. Cada botão ou quick reply é uma saída própria (desenhada na moldura).
import { memo } from "react";
import type { NodeProps } from "@xyflow/react";
import { ImageIcon } from "lucide-react";

import type { BuilderNode } from "../flowGraph";
import { Apoio, ComVariaveis, NodeBase } from "./NodeBase";

export const SendMessageNode = memo(function SendMessageNode(props: NodeProps<BuilderNode>) {
  const { data } = props;
  const texto = typeof data["text"] === "string" ? data["text"].trim() : "";
  return (
    <NodeBase {...props}>
      {/* O corte fica no texto, não no balão: sem pedaço da 3ª linha no respiro de baixo. */}
      <div className="rounded-[12px_12px_12px_4px] bg-bubble-in px-2.5 py-1.5 text-xs leading-[1.4] text-bubble-in-foreground [overflow-wrap:anywhere]">
        <p className="line-clamp-2">
          <ComVariaveis texto={texto} />
        </p>
      </div>
      {typeof data["image_url"] === "string" && data["image_url"] && (
        <Apoio className="flex items-center gap-1.5">
          <ImageIcon className="size-3.5" strokeWidth={1.7} aria-hidden />
          Com imagem
        </Apoio>
      )}
    </NodeBase>
  );
});
