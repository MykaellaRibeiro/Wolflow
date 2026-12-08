// Gráfico dia a dia dos blocos: área com gradiente da cor da série, linhas retas entre os dias (#294), eixos discretos,
// tooltip com o dia e os valores, sem animação (respeita quem pede menos movimento). Para o leitor de tela é uma imagem
// só (#302): o rótulo leva os totais do período e o dia de pico; o desenho fica escondido dele.
import { useId } from "react";
import { Area, AreaChart, CartesianGrid, XAxis, YAxis } from "recharts";

import {
  ChartContainer,
  ChartLegend,
  ChartLegendContent,
  ChartTooltip,
  ChartTooltipContent,
  type ChartConfig,
} from "@/components/ui/chart";
import { diaMes } from "./formato";

export type Serie = { chave: string; rotulo: string; cor: string; principal?: boolean };

const EIXO = {
  tickLine: false,
  axisLine: false,
  tickMargin: 8,
  fontSize: 11,
  tick: { fill: "hsl(var(--muted-foreground))" },
} as const;

export function Grafico<T extends Record<string, unknown>>({
  dados,
  eixo,
  series,
  resumo,
}: {
  dados: T[];
  /** Chave do dia ("AAAA-MM-DD") em cada item. */
  eixo: keyof T & string;
  series: Serie[];
  resumo: string;
}) {
  const base = useId().replace(/:/g, "");
  const config = Object.fromEntries(
    series.map((s) => [s.chave, { label: s.rotulo, color: s.cor }]),
  ) satisfies ChartConfig;
  return (
    <div role="img" aria-label={resumo} className="min-w-0">
      <ChartContainer config={config} className="aspect-auto h-[240px] w-full" aria-hidden>
        <AreaChart data={dados} margin={{ left: 0, right: 16, top: 8, bottom: 0 }}>
          <defs>
            {series.map((s) => (
              <linearGradient key={s.chave} id={`${base}-${s.chave}`} x1="0" y1="0" x2="0" y2="1">
                <stop offset="0%" stopColor={s.cor} stopOpacity={s.principal ? 0.32 : 0.12} />
                <stop offset="100%" stopColor={s.cor} stopOpacity={0} />
              </linearGradient>
            ))}
          </defs>
          <CartesianGrid vertical={false} strokeOpacity={0.5} />
          <XAxis
            dataKey={eixo}
            tickFormatter={(v) => diaMes(String(v))}
            interval="preserveStartEnd"
            minTickGap={28}
            {...EIXO}
          />
          <YAxis allowDecimals={false} width={44} {...EIXO} />
          <ChartTooltip
            content={<ChartTooltipContent labelFormatter={(v) => diaMes(String(v))} />}
          />
          <ChartLegend content={<ChartLegendContent />} />
          {series.map((s) => (
            <Area
              key={s.chave}
              dataKey={s.chave}
              type="linear"
              stroke={s.cor}
              strokeWidth={s.principal ? 2.25 : 1.5}
              fill={`url(#${base}-${s.chave})`}
              dot={false}
              activeDot={{ r: 3 }}
              isAnimationActive={false}
            />
          ))}
        </AreaChart>
      </ChartContainer>
    </div>
  );
}
