// Caixa de texto de comentário ou resposta (1 a 2.200 caracteres), com o botão de enviar e o erro da Edge como vem.
import { useState } from "react";

import { BotaoPrincipal, BotaoSecundario, MensagemErro, campo } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { ApiError } from "@/lib/api";

export const TEXTO_MAX = 2200;

export function CaixaDeTexto({
  rotulo,
  placeholder,
  enviar,
  onEnviado,
  onCancelar,
  textoBotao,
}: {
  rotulo: string;
  placeholder: string;
  enviar: (text: string) => Promise<unknown>;
  onEnviado: () => void;
  onCancelar?: () => void;
  textoBotao: string;
}) {
  const [texto, setTexto] = useState("");
  const [enviando, setEnviando] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  const vazio = texto.trim().length === 0;

  async function submeter() {
    if (enviando || vazio) return;
    setEnviando(true);
    setErro(null);
    try {
      await enviar(texto.trim());
      setTexto("");
      onEnviado();
    } catch (err) {
      setErro(err instanceof ApiError ? err.message : "Não deu para enviar. Tente de novo.");
    } finally {
      setEnviando(false);
    }
  }

  return (
    <div className="flex flex-col gap-2">
      <label className="text-[13px] font-medium">
        {rotulo}
        <textarea
          value={texto}
          maxLength={TEXTO_MAX}
          rows={2}
          placeholder={placeholder}
          disabled={enviando}
          onChange={(e) => setTexto(e.target.value)}
          className={cn(
            campo,
            "mt-1.5 min-h-[72px] w-full resize-y border px-3 py-2 text-sm font-normal",
          )}
        />
      </label>
      {erro && <MensagemErro alerta>{erro}</MensagemErro>}
      <div className="flex flex-wrap items-center justify-between gap-2">
        <span className="font-mono text-xs text-muted-foreground">
          {texto.length}/{TEXTO_MAX}
        </span>
        <span className="flex gap-2">
          {onCancelar && (
            <BotaoSecundario
              type="button"
              className="h-9 px-3 text-[13px]"
              onClick={onCancelar}
              disabled={enviando}
            >
              Cancelar
            </BotaoSecundario>
          )}
          <BotaoPrincipal
            type="button"
            className="h-9 px-4 text-[13px]"
            carregando={enviando}
            disabled={vazio || enviando}
            onClick={() => void submeter()}
          >
            {textoBotao}
          </BotaoPrincipal>
        </span>
      </div>
    </div>
  );
}
