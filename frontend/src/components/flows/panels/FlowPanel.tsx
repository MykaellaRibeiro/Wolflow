// Painel do bloco selecionado: um por tipo do contrato, dentro da moldura comum. Ao abrir, o foco vai
// para o título do painel; Esc ou "Fechar painel" devolvem o foco ao bloco (FlowCanvas).
import { useEffect, useRef, type ComponentType } from "react";

import type { FlowNodeType } from "@/lib/api";
import { nodeTitle } from "../nodeLook";
import { ActionPanel } from "./ActionPanel";
import { ConditionPanel } from "./ConditionPanel";
import { DelayPanel } from "./DelayPanel";
import { HandoffPanel } from "./HandoffPanel";
import { PainelShell } from "./PanelBase";
import { PublicReplyPanel } from "./PublicReplyPanel";
import { SendMessagePanel } from "./SendMessagePanel";
import { TriggerPanel } from "./TriggerPanel";
import { WaitReplyPanel } from "./WaitReplyPanel";
import type { PanelProps } from "./painel";

const PAINEIS: Record<FlowNodeType, ComponentType<PanelProps>> = {
  trigger: TriggerPanel,
  send_message: SendMessagePanel,
  wait_reply: WaitReplyPanel,
  delay: DelayPanel,
  condition: ConditionPanel,
  action: ActionPanel,
  public_reply: PublicReplyPanel,
  handoff: HandoffPanel,
};

// Rótulo de seção do pacote: Gatilho, Mensagem, Ação...
const ROTULO: Record<FlowNodeType, string> = {
  trigger: "Gatilho",
  send_message: "Mensagem",
  wait_reply: "Aguardar",
  delay: "Esperar",
  condition: "Condição",
  action: "Ação",
  public_reply: "Resposta pública",
  handoff: "Equipe",
};

export function FlowPanel(props: PanelProps & { onClose: () => void }) {
  const { node, readOnly, onClose } = props;
  const titulo = useRef<HTMLHeadingElement>(null);
  useEffect(() => {
    titulo.current?.focus();
  }, [node.id]);
  const Painel = PAINEIS[node.type as FlowNodeType];
  return (
    <PainelShell
      ref={titulo}
      rotulo={ROTULO[node.type as FlowNodeType]}
      titulo={nodeTitle(node.type as FlowNodeType, node.data)}
      readOnly={readOnly}
      onClose={onClose}
    >
      <Painel key={node.id} {...props} />
    </PainelShell>
  );
}
