// Vazios do painel detalhado: a lista ou o gráfico sem nada no período (com a tela onde se resolve, #292) e o bloco
// inteiro vazio (o EstadoVazio do sistema com o próximo passo).
import { Link } from "@tanstack/react-router";
import type { LucideIcon } from "lucide-react";

import { BotaoSecundario, EstadoVazio } from "@/components/wolflow/base";

/** Lista ou gráfico sem nada no período: a frase e, quando há, a tela onde se resolve (#292). */
export function SemItens({
  texto,
  acao,
}: {
  texto: string;
  acao?: { rotulo: string; para: "/flows" | "/groups/campaigns" | "/email/campaigns" };
}) {
  return (
    <div className="flex flex-col items-center gap-3 rounded-lg border border-dashed px-4 py-6 text-center">
      <p className="text-[13px] text-muted-foreground">{texto}</p>
      {acao && (
        <BotaoSecundario asChild className="h-8 border-input px-3 text-[13px]">
          <Link to={acao.para}>{acao.rotulo}</Link>
        </BotaoSecundario>
      )}
    </div>
  );
}

/** O bloco inteiro sem nada no período: o vazio do sistema com o próximo passo e a ação. */
export function Vazio({
  icone,
  texto,
  rotulo,
  para,
}: {
  icone: LucideIcon;
  texto: string;
  rotulo: string;
  para: "/flows";
}) {
  return (
    <EstadoVazio
      icone={icone}
      texto={texto}
      acao={
        <BotaoSecundario asChild className="h-9 border-input px-3 text-[13px]">
          <Link to={para}>{rotulo}</Link>
        </BotaoSecundario>
      }
    />
  );
}
