// Painel da resposta pública (F2.5; no pacote ficava no painel do gatilho, o contrato põe aqui).
// Contrato: variants, pelo menos 1, cada uma de 1 a 1000. Só tem efeito em fluxo de comentário.
// As mesmas variações aparecem no painel do gatilho, em "Responder o comentário".
import { Plus, Trash2 } from "lucide-react";

import { BotaoSecundario, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import type { NodeData } from "../flowGraph";
import { CampoTexto, Nota } from "./PanelBase";
import { erroTexto, gatilhoDo, lista, texto, type PanelProps } from "./painel";

export function PublicReplyPanel({ node, nodes, readOnly, onChange }: PanelProps) {
  const direct = gatilhoDo(nodes)?.data["kind"] === "ig_dm_keyword";

  return (
    <div className="flex flex-col gap-4">
      {direct && (
        <Nota>
          Este fluxo começa no direct, e lá não há comentário para responder: a resposta pública não
          é enviada e o fluxo segue para o próximo bloco.
        </Nota>
      )}
      <Variacoes data={node.data} readOnly={readOnly} onChange={onChange} />
    </div>
  );
}

/** Variações da resposta pública: adicionar, editar e remover, com contador e variáveis. */
export function Variacoes({
  data,
  readOnly,
  onChange,
}: {
  data: NodeData;
  readOnly: boolean;
  onChange: (data: NodeData) => void;
}) {
  const salvas = lista(data["variants"]).map(texto);
  // Bloco novo vem sem variação: o primeiro campo já aparece para escrever.
  const variacoes = salvas.length ? salvas : [""];
  const set = (v: string[]) => onChange({ ...data, variants: v });

  return (
    <div className="flex flex-col gap-4">
      <span className="text-xs text-subtle">Uma das variações é sorteada a cada comentário.</span>
      {variacoes.map((v, i) => (
        <div key={i} className="flex flex-col gap-1.5">
          <CampoTexto
            rotulo={`Variação ${String(i + 1).padStart(2, "0")}`}
            valor={v}
            max={1000}
            linhas={3}
            erro={erroTexto(v, 1000, "A variação")}
            readOnly={readOnly}
            onChange={(t) => set(variacoes.map((x, j) => (j === i ? t : x)))}
          />
          {!readOnly && variacoes.length > 1 && (
            <button
              type="button"
              onClick={() => set(variacoes.filter((_, j) => j !== i))}
              className={cn(
                "inline-flex items-center gap-1.5 self-end rounded-md px-1.5 py-1 text-xs text-muted-foreground hover:text-destructive",
                foco,
              )}
            >
              <Trash2 className="size-3.5" aria-hidden />
              Remover variação {String(i + 1).padStart(2, "0")}
            </button>
          )}
        </div>
      ))}
      {!readOnly && (
        <BotaoSecundario
          className="h-9 border-dashed text-primary"
          onClick={() => set([...variacoes, ""])}
        >
          <Plus className="size-4" aria-hidden />
          Variação
        </BotaoSecundario>
      )}
    </div>
  );
}
