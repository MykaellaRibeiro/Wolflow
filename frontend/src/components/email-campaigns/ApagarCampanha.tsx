// Apagar uma campanha de e-mail em rascunho (B33; Manywolf docs/recados-front.md, bloco 25): a confirmação, aberta pelo
// menu da linha do rascunho na lista e pelo "Apagar rascunho" do detalhe. Só admin e editor chegam aqui (quem chama decide; quem barra é a RPC, 42501).
// "Cancelar" não chama nada; um pedido por vez (o ref barra o clique duplo antes de a tela redesenhar). Sucesso: a
// campanha sai da lista na hora (e a lista relê). Recusa do servidor: o texto como veio, dentro da confirmação; a lista
// relê (revisão nova, campanha que já começou ou que já não existe), e o PT409 e o P0002 desligam o "Apagar" até a
// confirmação abrir de novo, já com a revisão relida.
import { useEffect, useRef, useState, type RefObject } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";

import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { BotaoConfirmar, MensagemErro } from "@/components/wolflow/base";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, deleteEmailCampaign, messageFor, type EmailCampaignItem } from "@/lib/api";

export const CAMPANHA_APAGADA = "Campanha apagada.";

declare module "@tanstack/history" {
  interface HistoryState {
    /** Apagada no detalhe: a lista mostra "Campanha apagada." ao chegar. */
    campanhaApagada?: boolean;
  }
}

export function ConfirmarApagarCampanha({
  id,
  nome,
  revision,
  aberto,
  onAberto,
  onApagada,
  origem,
}: {
  id: string;
  nome: string;
  revision: number;
  aberto: boolean;
  onAberto: (aberto: boolean) => void;
  onApagada: () => void;
  /** O botão que abriu a confirmação: o foco volta para ele ao fechar (sem Trigger, o Radix não sabe qual é). */
  origem: RefObject<HTMLButtonElement | null>;
}) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const apagar = useMutation({ mutationFn: () => deleteEmailCampaign(id, revision) });
  const [erro, setErro] = useState<{ texto: string; travado: boolean } | null>(null);
  const trava = useRef(false);

  useEffect(() => {
    if (aberto) setErro(null);
  }, [aberto]);

  // A lista e, quando a confirmação vem do detalhe, a própria campanha (a revisão nova para a próxima tentativa).
  const reler = () => {
    void queryClient.invalidateQueries({ queryKey: ["campanhas-email", workspaceId] });
    void queryClient.invalidateQueries({ queryKey: ["campanha-email", workspaceId, id] });
  };

  async function confirmar() {
    if (trava.current || erro?.travado) return;
    trava.current = true;
    setErro(null);
    try {
      await apagar.mutateAsync();
      // Sai da lista na hora, em todas as páginas guardadas; a lista relê para confirmar.
      queryClient.setQueriesData<{ items: EmailCampaignItem[]; next: unknown }>(
        { queryKey: ["campanhas-email", workspaceId] },
        (pagina) =>
          pagina ? { ...pagina, items: pagina.items.filter((c) => c.id !== id) } : pagina,
      );
      void queryClient.invalidateQueries({ queryKey: ["campanhas-email", workspaceId] });
      queryClient.removeQueries({ queryKey: ["campanha-email", workspaceId, id] });
      queryClient.removeQueries({ queryKey: ["campanha-email-rascunho", workspaceId, id] });
      onAberto(false);
      onApagada();
    } catch (err) {
      const e = err instanceof ApiError ? err : null;
      setErro({
        texto: e ? e.message : messageFor(null),
        travado: e?.code === "PT409" || e?.code === "P0002",
      });
      if (e?.code === "PT409" || e?.code === "P0002") reler();
    } finally {
      trava.current = false;
    }
  }

  return (
    <AlertDialog
      open={aberto}
      onOpenChange={(v) => {
        if (!apagar.isPending) onAberto(v);
      }}
    >
      <AlertDialogContent
        className="max-w-[440px] rounded-panel border-0 bg-card shadow-modal"
        onCloseAutoFocus={(e) => {
          e.preventDefault();
          origem.current?.focus();
        }}
      >
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em] [overflow-wrap:anywhere]">
            Apagar a campanha '{nome}'?
          </AlertDialogTitle>
          <AlertDialogDescription>
            O rascunho some da lista, com os contatos que você tirou dele. Não dá para desfazer.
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
            {apagar.isPending ? "Apagando…" : "Apagar"}
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
