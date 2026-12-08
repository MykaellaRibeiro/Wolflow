// Gatilho (contrato: trigger). Sem entrada; saída padrão. Prévia: onde escuta (qualquer post, post específico ou
// próximo post, com o horário de início em mono), modo e palavras-chave,
// e "Responde o comentário" quando há resposta pública ligada logo depois (painel do gatilho).
import { memo } from "react";
import { useStore, type NodeProps } from "@xyflow/react";
import { Reply } from "lucide-react";

import { dataHora, postModeOf, type BuilderNode } from "../flowGraph";
import { Apoio, NodeBase } from "./NodeBase";

// Até 6 palavras no bloco; o resto vira "+N" (o contrato aceita 20, de até 50 caracteres).
const VISIVEIS = 6;
const MODO: Record<string, string> = { contains: "Contém a palavra", exact: "Comentário exato" };

export const TriggerNode = memo(function TriggerNode(props: NodeProps<BuilderNode>) {
  const { data, id } = props;
  const direct = data["kind"] === "ig_dm_keyword";
  const responde = useStore((s) => {
    const saida = s.edges.find((e) => e.source === id && !e.sourceHandle);
    return Boolean(saida) && s.nodeLookup.get(saida!.target)?.type === "public_reply";
  });
  const modoPost = postModeOf(data);
  const desde = modoPost === "next" ? dataHora(data["armed_from"]) : null;
  const onde = direct
    ? "Mensagem no direct"
    : modoPost === "next"
      ? desde
        ? "Próximo post a partir de "
        : "Próximo post"
      : modoPost === "specific"
        ? "Post específico"
        : "Qualquer post";
  const keywords = (Array.isArray(data["keywords"]) ? data["keywords"] : []).filter(
    (k): k is string => typeof k === "string" && k.trim() !== "",
  );
  const modo =
    data["match_mode"] === "any"
      ? direct
        ? "Qualquer mensagem"
        : "Qualquer comentário"
      : MODO[String(data["match_mode"])];
  return (
    <NodeBase {...props}>
      <Apoio>
        {onde}
        {desde && <span className="font-mono">{desde}</span>}
        {modo && ` · ${modo}`}
      </Apoio>
      {keywords.length > 0 && (
        <div className="flex flex-wrap gap-1">
          {keywords.slice(0, VISIVEIS).map((k, i) => (
            <span
              key={i}
              className="inline-flex h-5 max-w-full items-center rounded-chip bg-muted px-1.5 font-mono text-[10.5px]"
            >
              <span className="truncate">{k}</span>
            </span>
          ))}
          {keywords.length > VISIVEIS && (
            <span className="inline-flex h-5 items-center px-1 text-[11px] text-muted-foreground">
              +{keywords.length - VISIVEIS}
            </span>
          )}
        </div>
      )}
      {responde && !direct && (
        <Apoio className="flex items-center gap-1.5">
          <Reply className="size-3.5" strokeWidth={1.7} aria-hidden />
          Responde o comentário
        </Apoio>
      )}
    </NodeBase>
  );
});
