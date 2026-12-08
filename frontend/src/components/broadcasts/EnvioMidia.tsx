// Mídia do disparo (Upload do 04-DESIGN, com barra de progresso): confere tipo e tamanho no front antes do reserve e,
// se passar, envia pela mw-flow-asset. Erro da Edge aparece com o texto que vier.
import { useRef, useState } from "react";
import { Paperclip, X } from "lucide-react";

import { Progress } from "@/components/ui/progress";
import { BotaoSecundario, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import {
  ApiError,
  MEDIA_LIMITE,
  mediaKind,
  uploadBroadcastMedia,
  messageFor,
  type MediaKind,
} from "@/lib/api";

export type MidiaEnviada = { assetId: string; nome: string; tipo: "image" | "video" | "audio" };

const ACEITOS =
  "image/png,image/jpeg,video/mp4,video/ogg,video/x-msvideo,video/quicktime,video/webm,audio/aac,audio/mp4,audio/x-m4a,audio/wav,audio/x-wav";

// aceitos, conferir e limite trocam as regras do disparo pelas da campanha de grupo; sem eles, nada muda.
export function EnvioMidia({
  workspaceId,
  midia,
  onMidia,
  onEnviando,
  aceitos = ACEITOS,
  conferir = mediaKind,
  limite = MEDIA_LIMITE,
  inputId = "midia-disparo",
}: {
  workspaceId: string;
  midia: MidiaEnviada | null;
  onMidia: (m: MidiaEnviada | null) => void;
  onEnviando: (enviando: boolean) => void;
  aceitos?: string;
  conferir?: (file: File) => MediaKind | null;
  limite?: string;
  inputId?: string;
}) {
  const input = useRef<HTMLInputElement>(null);
  const [progresso, setProgresso] = useState<number | null>(null);
  const [erro, setErro] = useState<string | null>(null);
  const [nome, setNome] = useState<string | null>(null);

  async function escolher(file: File | undefined) {
    if (!file) return;
    setErro(null);
    onMidia(null);
    const tipo = conferir(file);
    if (!tipo) {
      setErro(limite);
      return;
    }
    setNome(file.name);
    setProgresso(0);
    onEnviando(true);
    try {
      const assetId = await uploadBroadcastMedia(workspaceId, file, (f) =>
        setProgresso(Math.round(f * 100)),
      );
      onMidia({ assetId, nome: file.name, tipo });
    } catch (err) {
      setErro(err instanceof ApiError ? err.message : messageFor(null));
    } finally {
      setProgresso(null);
      onEnviando(false);
      if (input.current) input.current.value = "";
    }
  }

  return (
    <div className="flex flex-col gap-2">
      <input
        ref={input}
        id={inputId}
        type="file"
        accept={aceitos}
        className="sr-only"
        onChange={(e) => void escolher(e.target.files?.[0])}
      />
      {midia ? (
        <div className="flex items-center gap-2.5 rounded-lg border border-border-strong bg-card px-3 py-2">
          <Paperclip className="size-4 shrink-0 text-subtle" strokeWidth={1.6} aria-hidden />
          <span className="min-w-0 flex-1 truncate text-sm">{midia.nome}</span>
          <button
            type="button"
            onClick={() => {
              onMidia(null);
              setNome(null);
            }}
            aria-label={`Remover ${midia.nome}`}
            className={cn(
              "grid size-7 place-items-center rounded-md hover:bg-primary/[0.04]",
              foco,
            )}
          >
            <X className="size-4" strokeWidth={1.6} aria-hidden />
          </button>
        </div>
      ) : progresso !== null ? (
        <div className="flex flex-col gap-1.5" role="status" aria-live="polite">
          <span className="flex justify-between gap-3 text-[13px]">
            <span className="min-w-0 truncate">{nome}</span>
            <span className="font-mono tabular-nums text-subtle">{progresso}%</span>
          </span>
          <Progress value={progresso} aria-label={`Enviando ${nome ?? "arquivo"}`} />
        </div>
      ) : (
        <BotaoSecundario
          type="button"
          className="h-9 gap-1.5 self-start px-3 text-[13px]"
          onClick={() => input.current?.click()}
        >
          <Paperclip className="size-4" strokeWidth={1.6} aria-hidden />
          Escolher arquivo
        </BotaoSecundario>
      )}
      {erro && <MensagemErro alerta>{erro}</MensagemErro>}
      {!midia && progresso === null && <span className="text-xs text-subtle">{limite}</span>}
    </div>
  );
}
