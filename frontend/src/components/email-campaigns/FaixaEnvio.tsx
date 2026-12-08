// Faixa do estado do envio de e-mail (B23, Manywolf docs/recados-front.md:561-570), no topo de Campanhas e de Templates.
// A liberação é da Wolf: a faixa só mostra o estado. Carregando: esqueleto da altura da faixa; erro da leitura (42501
// incluso): nada, só o registro no console (Manywolf docs/lovable-prompts/email-1.md:75), e a tela continua. Motivo sem
// frase conhecida não ganha texto inventado. B42 (Manywolf docs/recados-front.md:1026-1028): a empresa arquivada é a
// exceção; o erro com o hint workspace_archived aparece na faixa, com o texto do banco como veio.
import { useEffect } from "react";

import { Aviso, Esqueleto } from "@/components/wolflow/base";
import { MOTIVO_ENVIO, numero } from "@/components/email-campaigns/rotulos";
import { useStatusEnvio } from "@/hooks/useCampanhasEmail";
import { ApiError, type EmailSendStatus } from "@/lib/api";

function Conteudo({ s }: { s: EmailSendStatus }) {
  if (s.liberado && s.motivo === null) {
    return (
      <Aviso tom="sucesso" role="status">
        <p>
          Envio liberado · hoje{" "}
          <span className="font-mono tabular-nums">{numero(s.usadoHoje ?? 0)}</span> de{" "}
          <span className="font-mono tabular-nums">{numero(s.tetoHoje ?? 0)}</span>
        </p>
      </Aviso>
    );
  }
  const m = s.motivo ? MOTIVO_ENVIO[s.motivo] : undefined;
  if (!m) return null;
  return (
    <Aviso tom={m.tom} role="status">
      <p className="text-pretty">{m.texto}</p>
    </Aviso>
  );
}

export function FaixaEnvio() {
  const status = useStatusEnvio();
  useEffect(() => {
    if (status.error)
      console.error("Não foi possível ler o estado do envio de e-mail.", status.error);
  }, [status.error]);
  if (status.isPending) {
    return (
      <div role="status" aria-busy="true" aria-label="Carregando o estado do envio">
        <Esqueleto className="h-12 rounded-xl" />
      </div>
    );
  }
  if (status.error instanceof ApiError && status.error.code === "workspace_archived") {
    return (
      <Aviso tom="erro" role="alert">
        <p className="text-pretty">{status.error.message}</p>
      </Aviso>
    );
  }
  if (status.error || !status.data) return null;
  return <Conteudo s={status.data} />;
}
