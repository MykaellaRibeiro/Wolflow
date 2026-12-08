// Ação (contrato: action). Saída padrão. Título e ícone pela ação; prévia do que ela faz.
import { memo } from "react";
import type { NodeProps } from "@xyflow/react";
import { Bell, PauseCircle, PenLine, Tag, type LucideIcon } from "lucide-react";

import type { BuilderNode } from "../flowGraph";
import { Apoio, NodeBase, NomeTag } from "./NodeBase";

const ICONE: Record<string, LucideIcon> = {
  add_tag: Tag,
  remove_tag: Tag,
  set_field: PenLine,
  pause_automation: PauseCircle,
  notify: Bell,
};

export const ActionNode = memo(function ActionNode(props: NodeProps<BuilderNode>) {
  const { data } = props;
  const kind = String(data["kind"]);
  let previa;
  if (kind === "add_tag" || kind === "remove_tag") {
    previa = (
      <Apoio>
        Tag: <NomeTag id={data["tag_id"]} />
      </Apoio>
    );
  } else if (kind === "set_field") {
    previa = (
      <Apoio className="[overflow-wrap:anywhere]">
        <span className="font-mono text-foreground">{String(data["field_key"])}</span> recebe{" "}
        <span className="font-mono text-foreground">{String(data["value"] ?? "")}</span>
      </Apoio>
    );
  } else if (kind === "notify") {
    previa = <Apoio className="line-clamp-2">{String(data["message"])}</Apoio>;
  } else {
    previa = <Apoio>Pausa as automações para este contato.</Apoio>;
  }
  return (
    <NodeBase {...props} icone={ICONE[kind] ?? Tag}>
      {previa}
    </NodeBase>
  );
});
