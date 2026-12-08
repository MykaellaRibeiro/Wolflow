// Painel de aguardar resposta (F2.5). Contrato: timeout_minutes inteiro de 1 a 1440.
import { CampoDuracao } from "./PanelBase";
import type { PanelProps } from "./painel";

export function WaitReplyPanel({ node, readOnly, onChange }: PanelProps) {
  return (
    <div className="flex flex-col gap-4">
      <CampoDuracao
        rotulo="Aguardar a resposta por até"
        minutos={node.data["timeout_minutes"]}
        max={1440}
        unidades={["min", "h"]}
        erro="O prazo precisa ser de 1 minuto a 24 horas, em minutos inteiros."
        readOnly={readOnly}
        onChange={(m) => onChange({ ...node.data, timeout_minutes: m })}
      />
      <p className="text-[13px] text-muted-foreground">
        Se a pessoa responder no prazo, o fluxo segue por{" "}
        <b className="font-semibold text-foreground">Respondeu</b>. Se não, segue por{" "}
        <b className="font-semibold text-foreground">Sem resposta</b>. As duas saídas precisam estar
        ligadas.
      </p>
    </div>
  );
}
