// "Apagar a lista" na audiência da campanha nova de e-mail (B31, Manywolf docs/lovable-prompts/email-8.md Parte 2): o
// ícone na tag "lista-..." e a confirmação no padrão do ApagarModelo (email-templates/ApagarModelo.tsx). Sai só a
// tag; os contatos ficam. Só admin e editor chegam à campanha nova (quem barra é a delete_tag, 42501). Um pedido por
// vez (o ref barra o clique duplo antes de a tela redesenhar). Recusa do servidor: o texto como veio, dentro da
// confirmação, sem fechar; o 22023 (tag de campanha agendada ou em envio) desliga o "Apagar lista" até abrir de novo.
import { useRef, useState } from "react";
import { useMutation } from "@tanstack/react-query";
import { Trash2 } from "lucide-react";

import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { BotaoConfirmar, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { ApiError, deleteEmailListTag, messageFor } from "@/lib/api";

export function ApagarLista({
  tag,
  onApagada,
}: {
  tag: { id: string; name: string };
  /** Apagada (ou já sumida no servidor): a audiência relê e desmarca a tag. */
  onApagada: () => void;
}) {
  const [aberto, setAberto] = useState(false);
  const apagar = useMutation({ mutationFn: () => deleteEmailListTag(tag.id) });
  const [erro, setErro] = useState<{ texto: string; travado: boolean; sumiu: boolean } | null>(
    null,
  );
  const trava = useRef(false);

  async function confirmar() {
    if (trava.current || erro?.travado) return;
    trava.current = true;
    setErro(null);
    try {
      await apagar.mutateAsync();
      setAberto(false);
      onApagada();
    } catch (err) {
      const e = err instanceof ApiError ? err : null;
      setErro({
        texto: e ? e.message : messageFor(null),
        travado: e?.code === "22023" || e?.code === "P0002",
        sumiu: e?.code === "P0002",
      });
    } finally {
      trava.current = false;
    }
  }

  return (
    <>
      <button
        type="button"
        aria-label={`Apagar a lista ${tag.name}`}
        onClick={() => {
          setErro(null);
          setAberto(true);
        }}
        className={cn(
          "grid size-8 shrink-0 cursor-pointer place-items-center rounded-md text-subtle hover:bg-destructive-soft hover:text-destructive",
          foco,
        )}
      >
        <Trash2 className="size-4" strokeWidth={1.6} aria-hidden />
      </button>
      <AlertDialog
        open={aberto}
        onOpenChange={(v) => {
          if (apagar.isPending) return;
          setAberto(v);
          // A tag já não existia: ao fechar, a audiência relê.
          if (!v && erro?.sumiu) onApagada();
        }}
      >
        <AlertDialogContent className="max-w-[440px] rounded-panel border-0 bg-card shadow-modal">
          <AlertDialogHeader>
            <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
              Apagar a lista?
            </AlertDialogTitle>
            <AlertDialogDescription className="[overflow-wrap:anywhere]">
              A tag <span className="font-mono text-[13px] text-foreground">{tag.name}</span> sai de
              todos os contatos. Os contatos continuam em Contatos.
            </AlertDialogDescription>
          </AlertDialogHeader>
          {erro && <MensagemErro alerta>{erro.texto}</MensagemErro>}
          <AlertDialogFooter>
            <AlertDialogCancel className="rounded-lg" disabled={apagar.isPending}>
              Cancelar
            </AlertDialogCancel>
            <BotaoConfirmar
              destrutivo
              carregando={apagar.isPending}
              disabled={erro?.travado}
              onClick={() => void confirmar()}
            >
              {apagar.isPending ? "Apagando…" : "Apagar lista"}
            </BotaoConfirmar>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
