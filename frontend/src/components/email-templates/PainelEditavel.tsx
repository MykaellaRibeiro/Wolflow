// Painel lateral de um editável (B26a; email-2.md:52-57): texto (até 5.000, com contador, as variáveis e a nota do
// estilo), botão (texto quando tem e link) ou imagem (miniatura e link). Confere antes de mandar (link https:// sem
// espaço, até 2.048; texto até 5.000) e manda só o que mudou, com a revisão lida. 409: a mensagem e "Recarregar"; o
// resto (422, 413, 404, 403): a mensagem como veio, no painel.
// B26f (Manywolf docs/lovable-prompts/email-7.md): o texto também tem "Link (opcional)". Campo vazio num texto que tinha
// link tira o link (link: null); vazio num texto sem link não muda nada. "Tirar link" manda { id, link: null } (com o
// texto junto, se ele também mudou).
import { useId, useState } from "react";
import * as Painel from "@radix-ui/react-dialog";
import { X } from "lucide-react";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import {
  BotaoPrincipal,
  BotaoSecundario,
  MensagemErro,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { Variaveis } from "@/components/email-templates/Variaveis";
import {
  ERRO_LINK,
  ERRO_TEXTO,
  NOTA_TEXTO,
  TEXTO_MAX,
  linkValido,
  nomeDoTipo,
} from "@/components/email-templates/rotulosEditaveis";
import { ApiError, messageFor, type TemplateEditavel } from "@/lib/api";

const NADA_MUDOU = "Nenhuma troca para salvar.";
// B26e (Manywolf docs/lovable-prompts/email-5.md): o texto desenhado na imagem (como no HTML do Marka) não se edita aqui.
const NOTA_IMAGEM =
  "Se esta imagem tem texto, ele faz parte dela e não muda por aqui. Para mudar o texto, troque a imagem no modelo (aba Código) ou no programa em que ela foi feita.";
const AJUDA_LINK_TEXTO = "Com link, o texto inteiro fica clicável, com a mesma cor.";

export function PainelEditavel({
  item,
  salvando,
  onSalvar,
  onRecarregar,
  onFechar,
}: {
  item: TemplateEditavel;
  salvando: boolean;
  onSalvar: (edit: { id: string; texto?: string; link?: string | null }) => Promise<void>;
  onRecarregar: () => void;
  onFechar: () => void;
}) {
  const ids = { texto: useId(), link: useId(), ajudaLink: useId(), erro: useId() };
  const temTexto = item.tipo === "texto" || (item.tipo === "botao" && item.texto !== null);
  const ehTexto = item.tipo === "texto";
  const [texto, setTexto] = useState(item.texto ?? "");
  const [link, setLink] = useState(item.link ?? "");
  const [tentou, setTentou] = useState(false);
  const [erro, setErro] = useState<{ texto: string; recarregar: boolean } | null>(null);

  const mudouTexto = temTexto && texto !== (item.texto ?? "");
  // Espaço no começo ou no fim do link não conta como troca: compara e manda o link aparado.
  const linkAparado = link.trim();
  const linkAntes = (item.link ?? "").trim();
  const mudouLink = linkAparado !== linkAntes;
  // Texto que tinha link com o campo vazio: tirar o link.
  const tiraLink = ehTexto && linkAparado === "" && linkAntes !== "";
  const erroTexto = mudouTexto && texto.length > TEXTO_MAX ? ERRO_TEXTO : null;
  const erroLink = mudouLink && !tiraLink && !linkValido(linkAparado) ? ERRO_LINK : null;

  async function enviar(edit: { id: string; texto?: string; link?: string | null }) {
    try {
      await onSalvar(edit);
    } catch (err) {
      setErro({
        texto: err instanceof ApiError ? err.message : messageFor(null),
        recarregar: err instanceof ApiError && err.code === "409",
      });
    }
  }

  async function salvar() {
    setTentou(true);
    setErro(null);
    if (!mudouTexto && !mudouLink) return setErro({ texto: NADA_MUDOU, recarregar: false });
    if (erroTexto || erroLink) return;
    await enviar({
      id: item.id,
      ...(mudouTexto ? { texto } : {}),
      ...(mudouLink ? { link: tiraLink ? null : linkAparado } : {}),
    });
  }

  async function tirarLink() {
    setTentou(true);
    setErro(null);
    if (erroTexto) return;
    await enviar({ id: item.id, ...(mudouTexto ? { texto } : {}), link: null });
  }

  const rotuloTexto = item.tipo === "botao" ? "Texto do botão" : "Texto";
  const rotuloLink =
    item.tipo === "imagem" ? "Link da imagem" : ehTexto ? "Link (opcional)" : "Link";

  return (
    <Painel.Root open onOpenChange={(aberto) => !aberto && onFechar()}>
      <Painel.Portal>
        <Painel.Overlay className="fixed inset-0 z-50 bg-black/60 data-[state=open]:animate-in data-[state=open]:fade-in-0 motion-reduce:animate-none" />
        <Painel.Content
          aria-describedby={undefined}
          className="fixed inset-y-0 right-0 z-50 flex h-full w-full max-w-[420px] flex-col gap-5 overflow-y-auto border-l bg-background p-5 shadow-lg data-[state=open]:animate-in data-[state=open]:slide-in-from-right data-[state=open]:duration-300 motion-reduce:animate-none"
        >
          <div className="flex items-start justify-between gap-3">
            <Painel.Title className="text-lg font-semibold">{nomeDoTipo(item.tipo)}</Painel.Title>
            <Painel.Close
              aria-label="Fechar"
              className={cn(
                "grid size-8 place-items-center rounded-md hover:bg-primary/[0.04]",
                foco,
              )}
            >
              <X className="size-4" strokeWidth={1.6} aria-hidden />
            </Painel.Close>
          </div>

          {item.tipo === "imagem" && item.src && (
            <img
              src={item.src}
              alt="Imagem do modelo"
              className="max-h-48 w-full rounded-lg border bg-white object-contain"
            />
          )}
          {item.tipo === "imagem" && <p className="text-xs text-subtle">{NOTA_IMAGEM}</p>}

          {temTexto && (
            <div className="flex flex-col gap-1.5">
              <label htmlFor={ids.texto} className="text-[13px] font-medium">
                {rotuloTexto}{" "}
                <span className="font-mono text-xs font-normal tabular-nums text-subtle">
                  {texto.length}/{TEXTO_MAX}
                </span>
              </label>
              {item.tipo === "texto" ? (
                <Textarea
                  id={ids.texto}
                  value={texto}
                  onChange={(e) => setTexto(e.target.value)}
                  aria-invalid={tentou && erroTexto ? true : undefined}
                  className="min-h-[160px] rounded-lg bg-sunken text-sm"
                />
              ) : (
                <Input
                  id={ids.texto}
                  value={texto}
                  onChange={(e) => setTexto(e.target.value)}
                  aria-invalid={tentou && erroTexto ? true : undefined}
                  className={campo}
                />
              )}
              {tentou && erroTexto && <MensagemErro>{erroTexto}</MensagemErro>}
              {item.tipo === "texto" && <p className="text-xs text-subtle">{NOTA_TEXTO}</p>}
            </div>
          )}

          <div className="flex flex-col gap-1.5">
            <div className="flex min-h-8 items-center justify-between gap-3">
              <label htmlFor={ids.link} className="text-[13px] font-medium">
                {rotuloLink}
              </label>
              {ehTexto && item.link && (
                <Button
                  type="button"
                  variant="link"
                  size="sm"
                  disabled={salvando}
                  onClick={() => void tirarLink()}
                  className="h-8 px-1"
                >
                  Tirar link
                </Button>
              )}
            </div>
            <Input
              id={ids.link}
              type="url"
              inputMode="url"
              placeholder="https://"
              value={link}
              onChange={(e) => setLink(e.target.value)}
              aria-invalid={tentou && erroLink ? true : undefined}
              aria-describedby={ehTexto ? ids.ajudaLink : undefined}
              className={cn(campo, "font-mono text-[13px]")}
            />
            {tentou && erroLink && <MensagemErro>{erroLink}</MensagemErro>}
            {ehTexto && (
              <p id={ids.ajudaLink} className="text-xs text-subtle">
                {AJUDA_LINK_TEXTO}
              </p>
            )}
          </div>

          {item.tipo === "texto" && <Variaveis />}

          {erro && (
            <div className="flex flex-wrap items-center gap-3">
              <MensagemErro id={ids.erro} alerta>
                {erro.texto}
              </MensagemErro>
              {erro.recarregar && (
                <BotaoSecundario type="button" onClick={onRecarregar}>
                  Recarregar
                </BotaoSecundario>
              )}
            </div>
          )}

          <div className="mt-auto flex flex-wrap justify-end gap-2">
            <Painel.Close asChild>
              <BotaoSecundario type="button">Cancelar</BotaoSecundario>
            </Painel.Close>
            <BotaoPrincipal type="button" carregando={salvando} onClick={() => void salvar()}>
              Salvar
            </BotaoPrincipal>
          </div>
        </Painel.Content>
      </Painel.Portal>
    </Painel.Root>
  );
}
