// Apagar um modelo de e-mail (B29; Manywolf docs/lovable-prompts/email-6.md): a confirmação, aberta pelo menu do cartão
// na lista ou pelo "Apagar" do editor. Só admin e editor chegam aqui (quem chama decide; quem barra é a RPC, 42501).
// "Cancelar" não chama nada; um pedido por vez (o ref barra o clique duplo antes de a tela redesenhar). Sucesso: o
// modelo sai da lista na hora (e a lista relê). Recusa do servidor: o texto como veio, dentro da confirmação; o 22023
// (modelo numa campanha que ainda vai sair) desliga o "Apagar" até a confirmação abrir de novo.
import { useEffect, useRef, useState } from "react";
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
import { ApiError, archiveEmailTemplate, messageFor } from "@/lib/api";

declare module "@tanstack/history" {
  interface HistoryState {
    /** Aviso na lista depois de apagar um modelo pelo editor. */
    modeloApagado?: boolean;
  }
}

export const MODELO_APAGADO = "Modelo apagado.";

export function ConfirmarApagarModelo({
  id,
  nome,
  aberto,
  onAberto,
  onApagado,
}: {
  id: string;
  nome: string;
  aberto: boolean;
  onAberto: (aberto: boolean) => void;
  onApagado: () => void;
}) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const apagar = useMutation({ mutationFn: () => archiveEmailTemplate(id) });
  const [erro, setErro] = useState<{ texto: string; travado: boolean } | null>(null);
  const trava = useRef(false);

  useEffect(() => {
    if (aberto) setErro(null);
  }, [aberto]);

  async function confirmar() {
    if (trava.current || erro?.travado) return;
    trava.current = true;
    setErro(null);
    try {
      await apagar.mutateAsync();
      // Sai da lista na hora, sem recarregar a página; a lista relê para confirmar.
      queryClient.setQueryData<{ id: string }[]>(["templates", workspaceId], (lista) =>
        lista?.filter((t) => t.id !== id),
      );
      void queryClient.invalidateQueries({ queryKey: ["templates", workspaceId] });
      queryClient.removeQueries({ queryKey: ["template", workspaceId, id] });
      onAberto(false);
      onApagado();
    } catch (err) {
      const e = err instanceof ApiError ? err : null;
      setErro({ texto: e ? e.message : messageFor(null), travado: e?.code === "22023" });
      // O modelo já não existe: a lista relê.
      if (e?.code === "P0002") {
        void queryClient.invalidateQueries({ queryKey: ["templates", workspaceId] });
      }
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
      <AlertDialogContent className="max-w-[440px] rounded-panel border-0 bg-card shadow-modal">
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em] [overflow-wrap:anywhere]">
            Apagar o modelo '{nome}'?
          </AlertDialogTitle>
          <AlertDialogDescription>
            Ele some da lista. Campanhas já enviadas não mudam.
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
