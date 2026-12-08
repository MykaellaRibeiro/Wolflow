// Números do painel, uma fonte só (#299): inteiros em pt-BR, taxas sempre com 1 casa (#294) e as fórmulas das taxas
// que aparecem nos cartões e nos blocos.
const PCT = new Intl.NumberFormat("pt-BR", {
  style: "percent",
  minimumFractionDigits: 1,
  maximumFractionDigits: 1,
});

export const numero = (n: number) => n.toLocaleString("pt-BR");
export const MONO = "font-mono tabular-nums";
// "AAAA-MM-DD" -> "dd/mm" no eixo e no rótulo dos gráficos.
export const diaMes = (dia: string) => `${dia.slice(8, 10)}/${dia.slice(5, 7)}`;

/** Taxa sem divisor ou com a parte maior que o total. Na tela, o Valor (Numeros.tsx) dá um texto ao leitor de tela. */
export const SEM_TAXA = "—";
// "—" com divisor 0 e com parte maior que o total: o dashboard_kpis conta concluídas por finished_at e iniciadas por
// created_at (mw_b3_10_dashboard_kpis.sql:146-170), então uma taxa acima de 100% não teria sentido na tela.
export const taxa = (parte: number, total: number) =>
  total === 0 || parte > total ? SEM_TAXA : PCT.format(parte / total);

/** E-mail: entrega = entregues ÷ enviados; abertura e clique sobre os entregues (03-FLUXO seção 2). */
export const taxasEmail = (n: {
  enviados: number;
  entregues: number;
  aberturas: number;
  cliques: number;
}) => ({
  entrega: taxa(n.entregues, n.enviados),
  abertura: taxa(n.aberturas, n.entregues),
  clique: taxa(n.cliques, n.entregues),
});

/** Grupos: entrega = enviados ÷ (enviados + falhas). A falha é o complemento e não aparece como taxa (#291). */
export const taxaEntregaGrupos = (enviados: number, falhas: number) =>
  taxa(enviados, enviados + falhas);

// Rótulo do gráfico para o leitor de tela: os totais do período e o dia de pico.
export const soma = <T>(lista: T[], valor: (x: T) => number) =>
  lista.reduce((t, x) => t + valor(x), 0);
export function pico<T>(lista: T[], valor: (x: T) => number): T | null {
  return lista.reduce<T | null>((m, x) => (valor(x) > (m ? valor(m) : 0) ? x : m), null);
}
