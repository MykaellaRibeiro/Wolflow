// "Criar com IA" na lista de campanhas (Manywolf docs/lovable-prompts/whatsapp-5.md; 03-FLUXO 8): um botão só, para
// admin e editor, que pergunta o que a pessoa quer criar. "Lançamento com live" troca a escolha pelo formulário do
// LancamentoIa; "Sequência de mensagens", pelo do GerarCampanhaIa. "Voltar" volta à escolha enquanto nada foi pedido.
// Fechar a janela começa do zero; durante o pedido (e o cancelamento do lançamento) ela não fecha.
import { useId, useState, type ElementType } from "react";
import { ArrowLeft, MessagesSquare, Rocket, Sparkles } from "lucide-react";

import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { GerarCampanhaIaConteudo } from "@/components/group-campaigns/GerarCampanhaIa";
import { LancamentoIaConteudo } from "@/components/group-campaigns/LancamentoIa";
import { BotaoSecundario, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useGerarCampanhaIa } from "@/hooks/useGerarCampanhaIa";
import { useLancamentoIa } from "@/hooks/useLancamentoIa";

type Escolha = "lancamento" | "sequencia";

const OPCOES: { valor: Escolha; titulo: string; texto: string; icone: ElementType }[] = [
  {
    valor: "lancamento",
    titulo: "Lançamento com live",
    texto:
      "Para um lançamento com live: a IA escreve o aquecimento, os dias antes da live, o dia da live e a oferta.",
    icone: Rocket,
  },
  {
    valor: "sequencia",
    titulo: "Sequência de mensagens",
    texto:
      "Para ofertas da semana, avisos ou reposição, sem live: a IA escreve de 1 a 30 mensagens.",
    icone: MessagesSquare,
  },
];
// Os títulos de cada formulário são os de antes do "Criar com IA".
const TITULO: Record<Escolha, string> = {
  lancamento: "Lançamento com IA",
  sequencia: "Gerar campanha com IA",
};
const JANELA =
  "max-h-[calc(100dvh-32px)] overflow-y-auto rounded-panel border-0 bg-card shadow-modal";

export function CriarComIa({ onMontarManual }: { onMontarManual: () => void }) {
  const [aberto, setAberto] = useState(false);
  const [escolha, setEscolha] = useState<Escolha | null>(null);
  const sequencia = useGerarCampanhaIa();
  const lancamento = useLancamentoIa();
  const ocupado =
    sequencia.estado.fase === "enviando" ||
    lancamento.estado.fase === "enviando" ||
    lancamento.cancelando;
  const ia = escolha === "lancamento" ? lancamento : escolha === "sequencia" ? sequencia : null;

  function abrirOuFechar(v: boolean) {
    if (ocupado) return;
    setAberto(v);
    if (!v) {
      setEscolha(null);
      sequencia.reiniciar();
      lancamento.reiniciar();
    }
  }

  function voltar() {
    ia?.reiniciar();
    setEscolha(null);
  }

  return (
    <Dialog open={aberto} onOpenChange={abrirOuFechar}>
      <DialogTrigger asChild>
        <BotaoSecundario className="gap-2">
          <Sparkles className="size-4" strokeWidth={1.7} aria-hidden />
          Criar com IA
        </BotaoSecundario>
      </DialogTrigger>
      <DialogContent
        className={cn(JANELA, escolha === "lancamento" ? "max-w-[640px]" : "max-w-[600px]")}
        aria-describedby={undefined}
      >
        <DialogHeader className="gap-2">
          {ia?.estado.fase === "parado" && (
            <button
              type="button"
              onClick={voltar}
              className={cn(
                "-ml-1.5 inline-flex h-8 items-center gap-1.5 self-start rounded-lg px-1.5 text-[13px] font-medium text-muted-foreground hover:text-foreground",
                foco,
              )}
            >
              <ArrowLeft className="size-4" strokeWidth={1.8} aria-hidden />
              Voltar
            </button>
          )}
          <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            {escolha ? TITULO[escolha] : "Criar com IA"}
          </DialogTitle>
        </DialogHeader>
        {escolha === "lancamento" ? (
          <LancamentoIaConteudo ia={lancamento} onFechar={() => abrirOuFechar(false)} />
        ) : escolha === "sequencia" ? (
          <GerarCampanhaIaConteudo
            ia={sequencia}
            onMontarManual={() => {
              abrirOuFechar(false);
              onMontarManual();
            }}
          />
        ) : (
          <div className="flex flex-col gap-3">
            {OPCOES.map((o) => (
              <Opcao key={o.valor} {...o} onEscolher={() => setEscolha(o.valor)} />
            ))}
          </div>
        )}
      </DialogContent>
    </Dialog>
  );
}

// Cartão clicável de verdade (button): o nome é o título; a frase vai como descrição.
function Opcao({
  titulo,
  texto,
  icone: Icone,
  onEscolher,
}: {
  titulo: string;
  texto: string;
  icone: ElementType;
  onEscolher: () => void;
}) {
  const ids = { titulo: useId(), texto: useId() };
  return (
    <button
      type="button"
      onClick={onEscolher}
      aria-labelledby={ids.titulo}
      aria-describedby={ids.texto}
      className={cn(
        "flex w-full min-w-0 items-start gap-4 rounded-xl border bg-card p-4 text-left transition-colors hover:border-primary",
        foco,
      )}
    >
      <span className="grid size-10 shrink-0 place-items-center rounded-lg bg-lavender text-primary">
        <Icone className="size-5" strokeWidth={1.7} aria-hidden />
      </span>
      <span className="flex min-w-0 flex-col gap-1">
        <span id={ids.titulo} className="text-[15px] font-semibold">
          {titulo}
        </span>
        <span id={ids.texto} className="text-[13px] text-muted-foreground">
          {texto}
        </span>
      </span>
    </button>
  );
}
