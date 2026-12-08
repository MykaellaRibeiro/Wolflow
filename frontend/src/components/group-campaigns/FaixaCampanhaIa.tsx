// Faixa do editor da campanha gerada por IA (B18, Manywolf docs/recados-front.md:209-212): aparece enquanto o rascunho
// da IA está done (nem aceito nem descartado); com o link que não pôde ser lido, a segunda frase. "Manter" e
// "Descartar" (recados:225-228): manter marca accepted e a faixa some; descartar pede confirmação, marca discarded (o
// banco arquiva a campanha se ainda estiver em rascunho) e volta à lista. Erro da RPC fica na faixa; o editor continua.
import { useState } from "react";
import { Sparkles } from "lucide-react";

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
import { useCampanhaDaIa } from "@/hooks/useGerarCampanhaIa";
import { ApiError } from "@/lib/api";

export const FAIXA_IA = "Campanha gerada por IA. Revise antes de agendar.";
export const PAGINA_NAO_LIDA =
  "Não conseguimos ler a página do link. As mensagens foram feitas só com o briefing.";
const JANELA = "max-w-[440px] rounded-panel border-0 bg-card shadow-modal";
// 22023 (texto do banco), P0002 e 42501 vêm prontos; o resto não é falha de geração, então não usa o texto do aiError.
const MARCAR_FALHOU = "Não foi possível concluir. Tente de novo em instantes.";
const textoErro = (e: unknown) =>
  e instanceof ApiError && ["22023", "P0002", "42501"].includes(e.code ?? "")
    ? e.message
    : MARCAR_FALHOU;

export function FaixaCampanhaIa({ campanhaId }: { campanhaId: string }) {
  const { daIa, paginaNaoLida, manter, descartar } = useCampanhaDaIa(campanhaId);
  const [confirmar, setConfirmar] = useState(false);
  if (!daIa) return null;
  const ocupado = manter.isPending || descartar.isPending;
  const erro = manter.error ?? descartar.error;

  return (
    <div className="flex flex-col gap-3 rounded-xl bg-lavender px-4 py-3 text-sm sm:flex-row sm:items-start">
      <div role="status" className="flex min-w-0 flex-1 items-start gap-2.5">
        <Sparkles className="mt-0.5 size-4 shrink-0 text-primary" strokeWidth={1.7} aria-hidden />
        <span className="flex flex-col gap-1">
          <span>{FAIXA_IA}</span>
          {paginaNaoLida && <span className="text-muted-foreground">{PAGINA_NAO_LIDA}</span>}
          {erro && <MensagemErro alerta>{textoErro(erro)}</MensagemErro>}
        </span>
      </div>
      <div className="flex shrink-0 gap-2 pl-6 sm:pl-0">
        <BotaoSecundario
          type="button"
          className="h-8 px-3 text-[13px]"
          carregando={manter.isPending}
          disabled={descartar.isPending}
          onClick={() => {
            descartar.reset();
            manter.mutate();
          }}
        >
          Manter
        </BotaoSecundario>
        <AlertDialog
          open={confirmar}
          onOpenChange={(v) => {
            if (descartar.isPending) return;
            setConfirmar(v);
          }}
        >
          <AlertDialogTrigger asChild>
            <BotaoSecundario
              type="button"
              disabled={ocupado}
              className="h-8 px-3 text-[13px] text-muted-foreground hover:border-destructive hover:text-destructive"
            >
              Descartar
            </BotaoSecundario>
          </AlertDialogTrigger>
          <AlertDialogContent className={JANELA}>
            <AlertDialogHeader>
              <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
                Descartar a campanha gerada?
              </AlertDialogTitle>
              <AlertDialogDescription>
                A campanha em rascunho é arquivada e sai da lista. Se já estiver agendada, ela fica
                como está.
              </AlertDialogDescription>
            </AlertDialogHeader>
            <AlertDialogFooter>
              <AlertDialogCancel className="rounded-lg" disabled={descartar.isPending}>
                Voltar
              </AlertDialogCancel>
              {/* Sem AlertDialogAction: ele fecharia a janela antes de a chamada terminar. */}
              <BotaoConfirmar
                destrutivo
                carregando={descartar.isPending}
                onClick={() => {
                  manter.reset();
                  descartar.mutate(undefined, { onSettled: () => setConfirmar(false) });
                }}
              >
                Descartar
              </BotaoConfirmar>
            </AlertDialogFooter>
          </AlertDialogContent>
        </AlertDialog>
      </div>
    </div>
  );
}
