// Um comentário (ou resposta) com as ações de moderação: Responder, Ocultar/Mostrar e Apagar. "Editar" aparece desligado, com
// o motivo: a API do Instagram não permite editar o texto de um comentário (só responder, ocultar e apagar).
import { useState } from "react";
import { EyeOff, MessageCircle, Pencil, Trash2 } from "lucide-react";

import { CaixaDeTexto } from "@/components/ig-comments/CaixaDeTexto";
import { BotaoSecundario, Etiqueta, MensagemErro } from "@/components/wolflow/base";
import { ApiError, type IgComment } from "@/lib/api";

export const SEM_EDITAR =
  "O Instagram não permite editar um comentário pela API. Oculte ou apague o comentário.";
const dataHora = (iso: string | null) =>
  iso
    ? new Intl.DateTimeFormat("pt-BR", { dateStyle: "medium", timeStyle: "short" }).format(
        new Date(iso),
      )
    : "";

export type AcoesComentario = {
  responder: (commentId: string, text: string) => Promise<unknown>;
  ocultar: (commentId: string, hidden: boolean) => Promise<unknown>;
  apagar: (commentId: string) => Promise<unknown>;
  aviso: (texto: string) => void;
};

export function ComentarioItem({
  c,
  acoes,
  resposta = false,
}: {
  c: IgComment;
  acoes: AcoesComentario;
  /** Resposta a outro comentário: não pode ser respondida de novo aqui. */
  resposta?: boolean;
}) {
  const [respondendo, setRespondendo] = useState(false);
  const [apagando, setApagando] = useState(false);
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState<string | null>(null);

  async function rodar(fazer: () => Promise<unknown>, aviso: string) {
    if (ocupado) return;
    setOcupado(true);
    setErro(null);
    try {
      await fazer();
      acoes.aviso(aviso);
      setApagando(false);
    } catch (err) {
      setErro(err instanceof ApiError ? err.message : "Não deu para concluir. Tente de novo.");
    } finally {
      setOcupado(false);
    }
  }

  return (
    <li className="flex flex-col gap-2 rounded-lg border p-3">
      <div className="flex flex-wrap items-center gap-x-2 gap-y-1 text-[13px]">
        <span className="font-semibold">@{c.username ?? "desconhecido"}</span>
        <span className="text-muted-foreground">{dataHora(c.timestamp)}</span>
        {c.hidden && <Etiqueta tom="aviso">Oculto</Etiqueta>}
      </div>
      <p className="text-sm [overflow-wrap:anywhere]">{c.text}</p>

      <div
        className="flex flex-wrap items-center gap-2"
        role="group"
        aria-label="Ações do comentário"
      >
        {!resposta && (
          <BotaoSecundario
            type="button"
            className="h-8 gap-1.5 px-3 text-[13px]"
            disabled={ocupado}
            onClick={() => setRespondendo((v) => !v)}
          >
            <MessageCircle className="size-3.5" aria-hidden /> Responder
          </BotaoSecundario>
        )}
        <BotaoSecundario
          type="button"
          className="h-8 gap-1.5 px-3 text-[13px]"
          disabled={ocupado}
          onClick={() =>
            void rodar(
              () => acoes.ocultar(c.id, !c.hidden),
              c.hidden ? "O comentário voltou a aparecer." : "Comentário ocultado.",
            )
          }
        >
          <EyeOff className="size-3.5" aria-hidden /> {c.hidden ? "Mostrar" : "Ocultar"}
        </BotaoSecundario>
        <BotaoSecundario
          type="button"
          className="h-8 gap-1.5 px-3 text-[13px]"
          disabled
          title={SEM_EDITAR}
          aria-label={`Editar (indisponível). ${SEM_EDITAR}`}
        >
          <Pencil className="size-3.5" aria-hidden /> Editar
        </BotaoSecundario>
        <BotaoSecundario
          type="button"
          className="h-8 gap-1.5 px-3 text-[13px]"
          disabled={ocupado}
          onClick={() => setApagando(true)}
        >
          <Trash2 className="size-3.5" aria-hidden /> Apagar
        </BotaoSecundario>
      </div>

      {apagando && (
        <div
          role="alertdialog"
          aria-label="Confirmar exclusão"
          className="flex flex-wrap items-center gap-2 rounded-md bg-sunken p-2.5 text-[13px]"
        >
          <span className="min-w-0 flex-1">
            Apagar este comentário do Instagram? Não dá para desfazer.
          </span>
          <BotaoSecundario
            type="button"
            className="h-8 px-3 text-[13px]"
            disabled={ocupado}
            onClick={() => setApagando(false)}
          >
            Manter
          </BotaoSecundario>
          <BotaoSecundario
            type="button"
            className="h-8 px-3 text-[13px]"
            disabled={ocupado}
            onClick={() => void rodar(() => acoes.apagar(c.id), "Comentário apagado.")}
          >
            Apagar comentário
          </BotaoSecundario>
        </div>
      )}
      {erro && <MensagemErro alerta>{erro}</MensagemErro>}

      {respondendo && (
        <CaixaDeTexto
          rotulo="Sua resposta"
          placeholder="Escreva uma resposta"
          textoBotao="Publicar resposta"
          enviar={(text) => acoes.responder(c.id, text)}
          onEnviado={() => {
            setRespondendo(false);
            acoes.aviso("Resposta publicada.");
          }}
          onCancelar={() => setRespondendo(false)}
        />
      )}

      {c.replies.length > 0 && (
        <ul className="mt-1 flex flex-col gap-2 border-l-2 pl-3" aria-label="Respostas">
          {c.replies.map((r) => (
            <ComentarioItem key={r.id} c={r} acoes={acoes} resposta />
          ))}
        </ul>
      )}
    </li>
  );
}
