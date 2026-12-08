// "Desconectar" da conta do Instagram (B27, Manywolf docs/recados-front.md:690-693), só admin: confirmação com o texto
// do recado, "Cancelar" e "Desconectar" (perigo). Um pedido de cada vez (o ref barra o clique duplo antes de a tela
// redesenhar). Erro fica na janela; sucesso fecha e devolve a data da exclusão para o cartão.
import { useRef, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";

import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import { BotaoConfirmar, BotaoSecundario, MensagemErro } from "@/components/wolflow/base";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, disconnectIgAccount } from "@/lib/api";

const JANELA = "max-w-[460px] rounded-panel border-0 bg-card shadow-modal";
const FALHOU = "Não foi possível desconectar agora. Tente de novo em instantes.";

export function DesconectarInstagram({
  accountId,
  username,
  onDesconectada,
}: {
  accountId: string;
  username: string;
  /** purge_after da resposta (null se não vier). */
  onDesconectada: (purgeAfter: string | null) => void;
}) {
  const { active } = useWorkspace();
  const queryClient = useQueryClient();
  const [aberto, setAberto] = useState(false);
  const [enviando, setEnviando] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  const trava = useRef(false);

  async function desconectar() {
    if (trava.current) return;
    trava.current = true;
    setEnviando(true);
    setErro(null);
    try {
      const r = await disconnectIgAccount(accountId);
      onDesconectada(r.purgeAfter);
      setAberto(false);
      // O status disconnected já é lido da tabela: relê a lista para o cartão mudar sem recarregar a página.
      void queryClient.invalidateQueries({ queryKey: ["ig-accounts", active?.id ?? null] });
    } catch (err) {
      setErro(err instanceof ApiError ? err.message : FALHOU);
    } finally {
      trava.current = false;
      setEnviando(false);
    }
  }

  return (
    <AlertDialog
      open={aberto}
      onOpenChange={(v) => {
        if (enviando) return;
        setAberto(v);
        if (!v) setErro(null);
      }}
    >
      <AlertDialogTrigger asChild>
        <BotaoSecundario
          className="h-8 self-start px-3 text-[13px] text-muted-foreground hover:border-destructive hover:text-destructive"
          aria-label={`Desconectar @${username}`}
        >
          Desconectar
        </BotaoSecundario>
      </AlertDialogTrigger>
      <AlertDialogContent className={JANELA}>
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em] [overflow-wrap:anywhere]">
            Desconectar @{username}?
          </AlertDialogTitle>
          <AlertDialogDescription>
            O WolFlow para de enviar e receber por esta conta agora. As conversas, mensagens,
            comentários e contatos só desta conta são apagados em 30 dias. Se reconectar antes
            disso, nada é apagado.
          </AlertDialogDescription>
        </AlertDialogHeader>
        {erro && <MensagemErro alerta>{erro}</MensagemErro>}
        <AlertDialogFooter>
          <AlertDialogCancel className="rounded-lg" disabled={enviando}>
            Cancelar
          </AlertDialogCancel>
          {/* Sem AlertDialogAction: ele fecharia a janela antes de a chamada terminar. */}
          <BotaoConfirmar destrutivo carregando={enviando} onClick={() => void desconectar()}>
            Desconectar
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
