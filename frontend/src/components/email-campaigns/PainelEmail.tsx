// Painel da campanha de e-mail (B32; Manywolf docs/lovable-prompts/email-9.md, PASSO 2), o mesmo no detalhe e na
// página pública /resultados. Reaproveita o Numero e a ListaLinks do painel do WhatsApp (resultados/PainelRelatorio.tsx,
// whatsapp-6): 7 cartões (Enviados; Entregues, Abertos e Cliques com a taxa embaixo e um "i" com a definição;
// Descadastros, Devoluções e Marcados como spam), 2 por linha no celular e 4 a partir de sm; e os cliques por link, do
// mais clicado. Sem contato nenhum: o servidor não manda. Não importa o api.ts (a página pública não carrega a sessão).
import { useId, useState } from "react";
import { Info } from "lucide-react";

import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "@/components/ui/tooltip";
import { ListaLinks, Numero } from "@/components/resultados/PainelRelatorio";
import type { NumerosEmail } from "@/components/resultados/resultadosPublicos";
import { foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";

const inteiro = (n: number) => new Intl.NumberFormat("pt-BR").format(n);
const umaCasa = new Intl.NumberFormat("pt-BR", {
  minimumFractionDigits: 1,
  maximumFractionDigits: 1,
});
/** 42.5 → "42,5%"; null (sem denominador) → "sem dados". */
const porcento = (n: number | null) => (n === null ? "sem dados" : `${umaCasa.format(n)}%`);

const DEFINICAO = {
  entrega: "Entregues divididos pelos enviados.",
  abertura: "Contatos que abriram (cada um conta uma vez) divididos pelos entregues.",
  clique: "Contatos que clicaram divididos pelos entregues.",
} as const;

export function PainelEmail({ n }: { n: NumerosEmail }) {
  const idLinks = useId();
  return (
    <TooltipProvider delayDuration={150}>
      <div className="flex flex-col gap-6">
        <dl aria-label="Números da campanha" className="grid grid-cols-2 gap-3 sm:grid-cols-4">
          <Numero rotulo="Enviados" valor={inteiro(n.enviados)} />
          <Numero
            rotulo="Entregues"
            valor={inteiro(n.entregues)}
            abaixo={<Taxa nome="entrega" valor={n.taxaEntrega} />}
          />
          <Numero
            rotulo="Abertos"
            valor={inteiro(n.abertos)}
            abaixo={<Taxa nome="abertura" valor={n.taxaAbertura} />}
          />
          <Numero
            rotulo="Cliques"
            valor={inteiro(n.cliques)}
            abaixo={<Taxa nome="clique" valor={n.taxaClique} />}
          />
          <Numero rotulo="Descadastros" valor={inteiro(n.descadastros)} />
          <Numero rotulo="Devoluções" valor={inteiro(n.devolucoes)} />
          <Numero rotulo="Marcados como spam" valor={inteiro(n.spam)} />
        </dl>
        <section aria-labelledby={idLinks} className="flex flex-col gap-3">
          <h2 id={idLinks} className="text-[17px] font-semibold">
            Cliques por link
          </h2>
          {n.links.length > 0 ? (
            <ListaLinks links={n.links} mono />
          ) : (
            <p className="text-sm text-muted-foreground">Nenhum clique ainda.</p>
          )}
        </section>
      </div>
    </TooltipProvider>
  );
}

// "taxa de entrega 42,5%" e o "i": abre no foco, no hover e no toque (o clique abre; Esc ou tocar fora fecha).
function Taxa({ nome, valor }: { nome: keyof typeof DEFINICAO; valor: number | null }) {
  const [aberta, setAberta] = useState(false);
  return (
    // A quebra no celular fica entre o rótulo e o valor: o valor e o "i" seguem juntos.
    <span className="inline-flex flex-wrap items-center gap-x-1">
      <span>taxa de {nome}</span>{" "}
      <span className="inline-flex items-center gap-1 whitespace-nowrap">
        <span className={cn(valor !== null && "font-mono tabular-nums text-foreground")}>
          {porcento(valor)}
        </span>
        <Tooltip open={aberta} onOpenChange={setAberta}>
          <TooltipTrigger asChild>
            <button
              type="button"
              aria-label={`O que é a taxa de ${nome}`}
              onClick={(e) => {
                e.preventDefault();
                setAberta(true);
              }}
              className={cn(
                "-my-1 inline-grid size-6 place-items-center rounded-full text-subtle hover:text-foreground",
                foco,
              )}
            >
              <Info className="size-3.5" strokeWidth={1.6} aria-hidden />
            </button>
          </TooltipTrigger>
          <TooltipContent className="max-w-[240px] leading-snug">{DEFINICAO[nome]}</TooltipContent>
        </Tooltip>
      </span>
    </span>
  );
}
