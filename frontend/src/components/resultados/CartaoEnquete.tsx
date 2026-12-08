// Uma enquete no painel público (B22d, whatsapp-6): a pergunta, "N pessoas votaram" e uma barra por opção com o texto,
// os votos e a porcentagem (votos / votantes, arredondada; com 0 votantes, 0%). A opção mais votada (as empatadas no
// topo também) fica em destaque. Nenhum dado de quem votou vem do servidor.
import { CardWf } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import type { EnquetePublica } from "./resultadosPublicos";

const inteiro = (n: number) => new Intl.NumberFormat("pt-BR").format(n);
const porcentagem = (votos: number, votantes: number) =>
  votantes > 0 ? Math.round((votos / votantes) * 100) : 0;

export function CartaoEnquete({ e }: { e: EnquetePublica }) {
  const maior = Math.max(0, ...e.opcoes.map((o) => o.votos));
  return (
    <CardWf className="flex flex-col gap-4 p-5">
      <div className="flex flex-col gap-1">
        <p className="text-[15px] font-medium [overflow-wrap:anywhere]">{e.pergunta}</p>
        <p className="text-[13px] text-muted-foreground">
          {e.votantes === 1 ? "1 pessoa votou" : `${inteiro(e.votantes)} pessoas votaram`}
        </p>
      </div>
      <ul className="flex flex-col gap-3" aria-label={`Votos: ${e.pergunta}`}>
        {e.opcoes.map((o, i) => {
          const pct = porcentagem(o.votos, e.votantes);
          const destaque = maior > 0 && o.votos === maior;
          return (
            <li key={i} className="flex flex-col gap-1.5">
              <span className="flex items-baseline justify-between gap-3 text-sm">
                <span className={cn("[overflow-wrap:anywhere]", destaque && "font-semibold")}>
                  {o.opcao}
                </span>
                <span className="flex shrink-0 items-baseline gap-2 font-mono text-xs tabular-nums text-muted-foreground">
                  <span>{o.votos === 1 ? "1 voto" : `${inteiro(o.votos)} votos`}</span>
                  <span
                    className={cn(
                      "min-w-[4ch] text-right text-[13px]",
                      destaque && "font-semibold text-foreground",
                    )}
                  >
                    {pct}%
                  </span>
                </span>
              </span>
              <span className="h-2 overflow-hidden rounded-full bg-muted" aria-hidden>
                <span
                  className={cn(
                    "block h-full rounded-full",
                    destaque ? "bg-primary" : "bg-primary/45",
                  )}
                  style={{ width: `${pct}%` }}
                />
              </span>
            </li>
          );
        })}
      </ul>
    </CardWf>
  );
}
