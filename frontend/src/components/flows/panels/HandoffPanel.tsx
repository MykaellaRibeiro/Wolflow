// Painel de passar para a equipe (F2.5). Contrato: handoff não tem campos e é o bloco final.
import type { PanelProps } from "./painel";

export function HandoffPanel(_props: PanelProps) {
  return (
    <div className="flex flex-col gap-3 text-[13px] text-muted-foreground">
      <p>
        A conversa passa para a equipe na caixa de entrada, e a automação para aqui para este
        contato.
      </p>
      <p>Este bloco termina o fluxo: ele não tem saída e não precisa de configuração.</p>
    </div>
  );
}
