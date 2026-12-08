// "Entradas e saídas por dia" do painel público (B22d, whatsapp-6): barras agrupadas por dia (entradas em --success,
// saídas em --flame), eixo DD/MM, tooltip com os 2 números, sem animação. Todos os dias do período vêm do servidor
// (com 0). Para o leitor de tela é uma imagem só: o rótulo leva os totais e o dia de pico; o desenho fica escondido.
// Com mais de 14 dias, no celular o gráfico rola na horizontal dentro do próprio cartão (a página não).
import type { CSSProperties } from "react";
import { Bar, BarChart, CartesianGrid, XAxis, YAxis } from "recharts";

import {
  ChartContainer,
  ChartLegend,
  ChartLegendContent,
  ChartTooltip,
  ChartTooltipContent,
  type ChartConfig,
} from "@/components/ui/chart";
import type { DiaMovimento } from "./resultadosPublicos";

const CONFIG = {
  entradas: { label: "Entradas", color: "hsl(var(--success))" },
  saidas: { label: "Saídas", color: "hsl(var(--flame))" },
} satisfies ChartConfig;
const EIXO = {
  tickLine: false,
  axisLine: false,
  tickMargin: 8,
  fontSize: 11,
  tick: { fill: "hsl(var(--muted-foreground))" },
} as const;
const diaMes = (dia: string) => `${dia.slice(8, 10)}/${dia.slice(5, 7)}`;
const inteiro = (n: number) => new Intl.NumberFormat("pt-BR").format(n);
const plural = (n: number, um: string, varios: string) => `${inteiro(n)} ${n === 1 ? um : varios}`;

/** O rótulo da imagem: totais do período e o dia com mais entradas (o primeiro, se empatar). */
function resumoMovimento(dias: DiaMovimento[]) {
  if (dias.length === 0) return "Entradas e saídas por dia: sem dias no período.";
  const entradas = dias.reduce((s, d) => s + d.entradas, 0);
  const saidas = dias.reduce((s, d) => s + d.saidas, 0);
  const faixa = `de ${diaMes(dias[0]!.dia)} a ${diaMes(dias[dias.length - 1]!.dia)}`;
  if (entradas === 0 && saidas === 0) {
    return `Entradas e saídas por dia, ${faixa}: ninguém entrou nem saiu.`;
  }
  const pico = dias.reduce((m, d) => (d.entradas > m.entradas ? d : m), dias[0]!);
  const picoTexto =
    pico.entradas > 0
      ? ` Pico de entradas em ${diaMes(pico.dia)}, com ${plural(pico.entradas, "entrada", "entradas")}.`
      : "";
  return `Entradas e saídas por dia, ${faixa}: ${plural(entradas, "entrada", "entradas")} e ${plural(saidas, "saída", "saídas")}.${picoTexto}`;
}

export function GraficoMovimento({ dias }: { dias: DiaMovimento[] }) {
  // No celular, 28 px por dia acima de 14 dias; a partir de sm, a largura do cartão.
  const largura = { "--largura-min": `${dias.length * 28}px` } as CSSProperties;
  return (
    <div role="img" aria-label={resumoMovimento(dias)} className="min-w-0 overflow-x-auto">
      <div
        style={largura}
        className={dias.length > 14 ? "min-w-[var(--largura-min)] sm:min-w-0" : undefined}
      >
        <ChartContainer config={CONFIG} className="aspect-auto h-[240px] w-full" aria-hidden>
          <BarChart data={dias} margin={{ left: 0, right: 8, top: 8, bottom: 0 }} barGap={2}>
            <CartesianGrid vertical={false} strokeOpacity={0.5} />
            <XAxis
              dataKey="dia"
              tickFormatter={(v) => diaMes(String(v))}
              interval="preserveStartEnd"
              minTickGap={20}
              {...EIXO}
            />
            <YAxis allowDecimals={false} width={36} {...EIXO} />
            <ChartTooltip
              cursor={{ fill: "hsl(var(--muted))" }}
              content={<ChartTooltipContent labelFormatter={(v) => diaMes(String(v))} />}
            />
            <ChartLegend content={<ChartLegendContent />} />
            <Bar
              dataKey="entradas"
              fill="var(--color-entradas)"
              radius={[3, 3, 0, 0]}
              isAnimationActive={false}
            />
            <Bar
              dataKey="saidas"
              fill="var(--color-saidas)"
              radius={[3, 3, 0, 0]}
              isAnimationActive={false}
            />
          </BarChart>
        </ChartContainer>
      </div>
    </div>
  );
}
