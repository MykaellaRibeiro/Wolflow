// Condição (contrato: condition). Saídas "true" e "false", com rótulo, desenhadas na moldura.
// Prévia: cada regra com o nome da tag (o grafo guarda o id; o nome vem das tags do workspace).
import { memo } from "react";
import type { NodeProps } from "@xyflow/react";

import type { BuilderNode } from "../flowGraph";
import { Apoio, NodeBase, NomeTag } from "./NodeBase";

export const ConditionNode = memo(function ConditionNode(props: NodeProps<BuilderNode>) {
  const rules = (Array.isArray(props.data["rules"]) ? props.data["rules"] : []) as {
    field?: unknown;
    op?: unknown;
    value?: unknown;
  }[];
  return (
    <NodeBase {...props}>
      {rules.slice(0, 3).map((r, i) =>
        r.field === "follows_account" ? (
          <Apoio key={i}>{r.op === "is_not" ? "Não segue a conta" : "Segue a conta"}</Apoio>
        ) : (
          <Apoio key={i} className="flex flex-wrap items-center gap-1">
            {r.op === "not_has" ? "Não tem a tag" : "Tem a tag"}
            <span className="inline-flex h-5 max-w-[150px] items-center truncate rounded-chip bg-muted px-1.5 text-[11px]">
              <NomeTag id={r.value} />
            </span>
          </Apoio>
        ),
      )}
      {rules.length > 3 && <Apoio>e mais {rules.length - 3}</Apoio>}
      {rules.length > 1 && <Apoio>Todas precisam passar.</Apoio>}
    </NodeBase>
  );
});
