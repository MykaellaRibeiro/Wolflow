import { useEffect, useId, useRef, useState } from "react";
import { Lock, Send } from "lucide-react";

import { Textarea } from "@/components/ui/textarea";
import { BotaoPrincipal, MensagemErro } from "@/components/wolflow/base";
import { ApiError } from "@/lib/api";
import { restanteJanela, textoJanela } from "./formato";

const LIMITE = 1000;
const FECHADA = "A janela de 24 h fechou. Aguarde o contato responder.";
const SEM_PAPEL =
  "Só administradores e atendentes respondem conversas. Peça a um administrador para mudar seu papel.";

function Bloqueio({ children }: { children: string }) {
  return (
    <div className="flex gap-2.5 rounded-xl bg-muted p-3 text-[13px] text-muted-foreground">
      <Lock className="mt-0.5 size-4 shrink-0" strokeWidth={1.6} aria-hidden />
      <span>{children}</span>
    </div>
  );
}

/** Hora atual que anda a cada 30 s, para o contador da janela. */
function useAgora() {
  const [agora, setAgora] = useState(() => Date.now());
  useEffect(() => {
    const t = window.setInterval(() => setAgora(Date.now()), 30_000);
    return () => window.clearInterval(t);
  }, []);
  return agora;
}

export function Composer({
  lastInboundAt,
  podeResponder,
  enviando,
  onEnviar,
}: {
  lastInboundAt: string | null;
  podeResponder: boolean;
  enviando: boolean;
  onEnviar: (body: string, clientMessageId: string) => Promise<unknown>;
}) {
  const agora = useAgora();
  const [texto, setTexto] = useState("");
  const [erro, setErro] = useState<string | null>(null);
  // Identificador preso ao texto exato da tentativa: reenviar o mesmo texto depois de uma falha (ou clique duplo)
  // manda o mesmo id e o servidor devolve a mesma mensagem (existed); texto diferente ganha id novo. O texto só
  // sai do campo quando o servidor confirma o envio daquele texto.
  const tentativa = useRef<{ texto: string; id: string } | null>(null);
  const ocupado = useRef(false);
  const idErro = useId();
  const idContador = useId();

  const resta = restanteJanela(lastInboundAt, agora);

  if (!podeResponder) {
    return (
      <div className="shrink-0 border-t px-4 pb-4 pt-3">
        <Bloqueio>{SEM_PAPEL}</Bloqueio>
      </div>
    );
  }
  if (resta === null) {
    return (
      <div className="shrink-0 border-t px-4 pb-4 pt-3">
        <Bloqueio>{FECHADA}</Bloqueio>
      </div>
    );
  }

  async function enviar() {
    const body = texto.trim();
    if (!body || ocupado.current) return;
    ocupado.current = true;
    if (tentativa.current?.texto !== body)
      tentativa.current = { texto: body, id: crypto.randomUUID() };
    const { id } = tentativa.current;
    setErro(null);
    try {
      await onEnviar(body, id);
      tentativa.current = null;
      setTexto((atual) => (atual.trim() === body ? "" : atual));
    } catch (e) {
      setErro(
        e instanceof ApiError ? e.message : "Não foi possível enviar. Tente de novo em instantes.",
      );
    } finally {
      ocupado.current = false;
    }
  }

  return (
    <div className="flex shrink-0 flex-col gap-2 border-t px-4 pb-4 pt-3">
      <div className="flex items-end gap-2">
        <Textarea
          value={texto}
          maxLength={LIMITE}
          rows={2}
          readOnly={enviando}
          aria-label="Sua resposta"
          aria-invalid={erro ? true : undefined}
          aria-describedby={erro ? `${idContador} ${idErro}` : idContador}
          placeholder="Escreva sua resposta"
          onChange={(e) => {
            const v = e.target.value;
            setTexto(v);
            setErro(null);
          }}
          onKeyDown={(e) => {
            if (e.key === "Enter" && !e.shiftKey && !e.nativeEvent.isComposing) {
              e.preventDefault();
              void enviar();
            }
          }}
          className="min-w-0 flex-1 resize-none rounded-xl border-input bg-card"
        />
        <BotaoPrincipal
          aria-label={enviando ? "Enviando" : "Enviar"}
          carregando={enviando}
          textoCarregando=""
          disabled={!texto.trim() && !enviando}
          onClick={() => void enviar()}
          className="size-11 shrink-0 px-0"
        >
          <Send className="size-[18px]" strokeWidth={1.7} aria-hidden />
        </BotaoPrincipal>
      </div>
      <div
        id={idContador}
        className="flex flex-wrap justify-between gap-2 font-mono text-[11px] text-subtle"
      >
        <span className="text-flame-foreground">{textoJanela(resta)}</span>
        <span aria-label={`${texto.length} de ${LIMITE} caracteres`}>
          {texto.length}/{LIMITE}
        </span>
      </div>
      {erro && (
        <MensagemErro id={idErro} alerta>
          {erro}
        </MensagemErro>
      )}
    </div>
  );
}
