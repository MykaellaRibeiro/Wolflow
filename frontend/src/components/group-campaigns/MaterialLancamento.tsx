// Material opcional do "Lançamento com IA" (B18c-2, Manywolf docs/recados-front.md:577-580; whatsapp-1.md:76):
// transcrição (colar, ou um .txt/.vtt/.srt de até 1 MB lido no navegador; o banco limpa as marcas de tempo), PDF (até
// 10 MB, pela mw-flow-asset) e até 20 mídias já enviadas (imagem, vídeo ou áudio, pelas regras da mídia do disparo),
// cada uma com descrição de 1 a 200. Os envios mostram o progresso; o Gerar espera todos terminarem.
import { useId, useRef, useState, type Dispatch, type SetStateAction } from "react";
import { FileAudio, FileText, FileVideo, Image as ImageIcon, Paperclip, X } from "lucide-react";

import { Input } from "@/components/ui/input";
import { Progress } from "@/components/ui/progress";
import { Textarea } from "@/components/ui/textarea";
import { BotaoSecundario, MensagemErro, campo, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { MAX_DESCRICAO, descricaoValida } from "@/components/group-campaigns/descricaoMidia";
import {
  ApiError,
  MEDIA_LIMITE,
  PDF_LIMITE,
  mediaKind,
  messageFor,
  pdfValido,
  uploadBroadcastMedia,
  uploadLaunchPdf,
  type MediaKind,
} from "@/lib/api";

export const MAX_MIDIAS = 20;
const MAX_TRANSCRICAO_BYTES = 1_000_000;
const ACEITOS_MIDIA =
  "image/png,image/jpeg,video/mp4,video/ogg,video/x-msvideo,video/quicktime,video/webm,audio/aac,audio/mp4,audio/x-m4a,audio/wav,audio/x-wav";
export const ERRO_TRANSCRICAO = "Escolha um arquivo .txt, .vtt ou .srt de até 1 MB.";
export const ERRO_DESCRICAO = "Descreva a mídia em 1 a 200 caracteres.";
const ERRO_MIDIAS = `Escolha até ${MAX_MIDIAS} mídias.`;

export type Envio = {
  chave: string;
  nome: string;
  progresso: number | null;
  assetId: string | null;
  erro: string | null;
};
export type MidiaLancamento = Envio & { tipo: MediaKind; descricao: string };

const textoErro = (e: unknown) => (e instanceof ApiError ? e.message : messageFor(null));
const chaveNova = () => crypto.randomUUID();

const ICONE: Record<MediaKind, typeof ImageIcon> = {
  image: ImageIcon,
  video: FileVideo,
  audio: FileAudio,
};

export function MaterialLancamento({
  workspaceId,
  transcricao,
  onTranscricao,
  pdf,
  onPdf,
  midias,
  onMidias,
  tentou,
}: {
  workspaceId: string;
  transcricao: string;
  onTranscricao: (v: string) => void;
  pdf: Envio | null;
  onPdf: Dispatch<SetStateAction<Envio | null>>;
  midias: MidiaLancamento[];
  onMidias: Dispatch<SetStateAction<MidiaLancamento[]>>;
  tentou: boolean;
}) {
  const id = useId();
  const arquivoTranscricao = useRef<HTMLInputElement>(null);
  const arquivoPdf = useRef<HTMLInputElement>(null);
  const arquivoMidia = useRef<HTMLInputElement>(null);
  const [erroTranscricao, setErroTranscricao] = useState<string | null>(null);
  const [erroMidias, setErroMidias] = useState<string | null>(null);

  async function lerTranscricao(file: File | undefined) {
    if (!file) return;
    setErroTranscricao(null);
    const ok = /\.(txt|vtt|srt)$/i.test(file.name) && file.size <= MAX_TRANSCRICAO_BYTES;
    if (arquivoTranscricao.current) arquivoTranscricao.current.value = "";
    if (!ok) {
      setErroTranscricao(ERRO_TRANSCRICAO);
      return;
    }
    try {
      onTranscricao(await file.text());
    } catch {
      setErroTranscricao(ERRO_TRANSCRICAO);
    }
  }

  async function enviarPdf(file: File | undefined) {
    if (arquivoPdf.current) arquivoPdf.current.value = "";
    if (!file) return;
    const chave = chaveNova();
    if (!pdfValido(file)) {
      onPdf({ chave, nome: file.name, progresso: null, assetId: null, erro: PDF_LIMITE });
      return;
    }
    onPdf({ chave, nome: file.name, progresso: 0, assetId: null, erro: null });
    const mudar = (m: Partial<Envio>) => onPdf((p) => (p?.chave === chave ? { ...p, ...m } : p));
    try {
      const assetId = await uploadLaunchPdf(workspaceId, file, (f) =>
        mudar({ progresso: Math.round(f * 100) }),
      );
      mudar({ assetId, progresso: null });
    } catch (e) {
      mudar({ erro: textoErro(e), progresso: null });
    }
  }

  function enviarMidias(lista: FileList | null) {
    const files = [...(lista ?? [])];
    if (arquivoMidia.current) arquivoMidia.current.value = "";
    setErroMidias(null);
    if (files.length === 0) return;
    const cabem = MAX_MIDIAS - midias.length;
    if (files.length > cabem) setErroMidias(ERRO_MIDIAS);
    for (const file of files.slice(0, Math.max(0, cabem))) {
      const chave = chaveNova();
      const tipo = mediaKind(file);
      if (!tipo) {
        setErroMidias(`${file.name}: ${MEDIA_LIMITE}`);
        continue;
      }
      onMidias((ms) => [
        ...ms,
        { chave, nome: file.name, tipo, progresso: 0, assetId: null, erro: null, descricao: "" },
      ]);
      const mudar = (m: Partial<MidiaLancamento>) =>
        onMidias((ms) => ms.map((x) => (x.chave === chave ? { ...x, ...m } : x)));
      uploadBroadcastMedia(workspaceId, file, (f) => mudar({ progresso: Math.round(f * 100) }))
        .then((assetId) => mudar({ assetId, progresso: null }))
        .catch((e: unknown) => mudar({ erro: textoErro(e), progresso: null }));
    }
  }

  const caracteresTranscricao = [...transcricao].length;

  return (
    <div className="flex flex-col gap-5">
      <div className="flex flex-col gap-1.5">
        <label
          htmlFor={`${id}-transcricao`}
          className="flex justify-between gap-3 text-[13px] font-medium"
        >
          Transcrição
          <span className="font-mono text-[11px] text-subtle">
            {caracteresTranscricao.toLocaleString("pt-BR")} caracteres
          </span>
        </label>
        <span id={`${id}-transcricao-ajuda`} className="text-xs text-subtle">
          Cole o texto ou escolha um arquivo .txt, .vtt ou .srt de até 1 MB. As marcas de tempo saem
          sozinhas; ficam até 60.000 caracteres.
        </span>
        <Textarea
          id={`${id}-transcricao`}
          rows={4}
          value={transcricao}
          onChange={(e) => onTranscricao(e.target.value)}
          aria-describedby={`${id}-transcricao-ajuda`}
          className="rounded-lg border-input bg-card text-sm"
        />
        <input
          ref={arquivoTranscricao}
          type="file"
          accept=".txt,.vtt,.srt,text/plain,text/vtt"
          className="sr-only"
          tabIndex={-1}
          aria-hidden
          onChange={(e) => void lerTranscricao(e.target.files?.[0])}
        />
        <div className="flex flex-wrap gap-2">
          <BotaoSecundario
            type="button"
            className="h-9 gap-1.5 px-3 text-[13px]"
            onClick={() => arquivoTranscricao.current?.click()}
          >
            <FileText className="size-4" strokeWidth={1.6} aria-hidden />
            Ler de um arquivo
          </BotaoSecundario>
          {transcricao !== "" && (
            <BotaoSecundario
              type="button"
              className="h-9 px-3 text-[13px] text-muted-foreground"
              onClick={() => onTranscricao("")}
            >
              Limpar
            </BotaoSecundario>
          )}
        </div>
        {erroTranscricao && <MensagemErro alerta>{erroTranscricao}</MensagemErro>}
      </div>

      <div className="flex flex-col gap-1.5">
        <span id={`${id}-pdf`} className="text-[13px] font-medium">
          PDF do material
        </span>
        <input
          ref={arquivoPdf}
          type="file"
          accept="application/pdf"
          className="sr-only"
          tabIndex={-1}
          aria-hidden
          onChange={(e) => void enviarPdf(e.target.files?.[0])}
        />
        {pdf && (pdf.assetId || pdf.progresso !== null) ? (
          <LinhaEnvio envio={pdf} icone={FileText} onRemover={() => onPdf(null)} />
        ) : (
          <BotaoSecundario
            type="button"
            aria-describedby={`${id}-pdf`}
            className="h-9 gap-1.5 self-start px-3 text-[13px]"
            onClick={() => arquivoPdf.current?.click()}
          >
            <Paperclip className="size-4" strokeWidth={1.6} aria-hidden />
            Escolher PDF
          </BotaoSecundario>
        )}
        {pdf?.erro && <MensagemErro alerta>{pdf.erro}</MensagemErro>}
        {!pdf?.assetId && pdf?.progresso == null && (
          <span className="text-xs text-subtle">Até 10 MB.</span>
        )}
      </div>

      <div className="flex flex-col gap-2">
        <span className="flex justify-between gap-3 text-[13px] font-medium">
          Mídias
          <span className="font-mono text-[11px] text-subtle">
            {midias.length} de {MAX_MIDIAS}
          </span>
        </span>
        <span className="text-xs text-subtle">
          Imagens, vídeos ou áudios que a IA pode usar nas mensagens, cada um com uma descrição.{" "}
          {MEDIA_LIMITE}
        </span>
        <input
          ref={arquivoMidia}
          type="file"
          multiple
          accept={ACEITOS_MIDIA}
          className="sr-only"
          tabIndex={-1}
          aria-hidden
          onChange={(e) => enviarMidias(e.target.files)}
        />
        {midias.length > 0 && (
          <ul aria-label="Mídias do lançamento" className="flex flex-col gap-3">
            {midias.map((m) => {
              const erroDescricao =
                tentou && m.assetId && !descricaoValida(m.descricao) ? ERRO_DESCRICAO : null;
              return (
                <li key={m.chave} className="flex flex-col gap-2 rounded-lg bg-sunken p-3">
                  <LinhaEnvio
                    envio={m}
                    icone={ICONE[m.tipo]}
                    onRemover={() => onMidias((ms) => ms.filter((x) => x.chave !== m.chave))}
                  />
                  {m.erro && <MensagemErro alerta>{m.erro}</MensagemErro>}
                  {m.assetId && (
                    <>
                      <Input
                        value={m.descricao}
                        maxLength={MAX_DESCRICAO + 50}
                        placeholder="O que aparece nesta mídia"
                        aria-label={`Descrição de ${m.nome}`}
                        aria-invalid={erroDescricao ? true : undefined}
                        onChange={(e) =>
                          onMidias((ms) =>
                            ms.map((x) =>
                              x.chave === m.chave ? { ...x, descricao: e.target.value } : x,
                            ),
                          )
                        }
                        className={cn(campo, "h-10 bg-card text-sm")}
                      />
                      {erroDescricao && <MensagemErro>{erroDescricao}</MensagemErro>}
                    </>
                  )}
                </li>
              );
            })}
          </ul>
        )}
        {midias.length < MAX_MIDIAS && (
          <BotaoSecundario
            type="button"
            className="h-9 gap-1.5 self-start px-3 text-[13px]"
            onClick={() => arquivoMidia.current?.click()}
          >
            <Paperclip className="size-4" strokeWidth={1.6} aria-hidden />
            Adicionar mídias
          </BotaoSecundario>
        )}
        {erroMidias && <MensagemErro alerta>{erroMidias}</MensagemErro>}
      </div>
    </div>
  );
}

function LinhaEnvio({
  envio,
  icone: Icone,
  onRemover,
}: {
  envio: Envio;
  icone: typeof ImageIcon;
  onRemover: () => void;
}) {
  if (envio.progresso !== null) {
    return (
      <div className="flex flex-col gap-1.5" role="status" aria-live="polite">
        <span className="flex justify-between gap-3 text-[13px]">
          <span className="min-w-0 truncate">{envio.nome}</span>
          <span className="font-mono tabular-nums text-subtle">{envio.progresso}%</span>
        </span>
        <Progress value={envio.progresso} aria-label={`Enviando ${envio.nome}`} />
      </div>
    );
  }
  return (
    <div className="flex items-center gap-2.5 rounded-lg border border-border-strong bg-card px-3 py-2">
      <Icone className="size-4 shrink-0 text-subtle" strokeWidth={1.6} aria-hidden />
      <span className="min-w-0 flex-1 truncate text-sm">{envio.nome}</span>
      <button
        type="button"
        onClick={onRemover}
        aria-label={`Remover ${envio.nome}`}
        className={cn("grid size-7 place-items-center rounded-md hover:bg-primary/[0.04]", foco)}
      >
        <X className="size-4" strokeWidth={1.6} aria-hidden />
      </button>
    </div>
  );
}
