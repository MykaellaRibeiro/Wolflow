// Bloco dos grupos (wa_daily_report e wa_link_ranking, B14): os totais, o dia a dia de enviadas e falhas e os links mais
// clicados. As 2 leituras são independentes: a lista com erro não derruba o gráfico.
import { dataHora } from "@/components/broadcasts/rotulos";
import { usePainelGruposSerie, usePainelLinks } from "@/hooks/usePainel";
import type { KpisOverview } from "@/lib/api";
import { CANAIS } from "./canais";
import { Bloco, ESQUELETO_LISTA, ESQUELETO_SERIE, Estado, Parte } from "./comum";
import { SemItens } from "./Vazios";
import { diaMes, numero, taxaEntregaGrupos, pico } from "./formato";
import { Grafico } from "./Grafico";
import { Numeros } from "./Numeros";
import { Ranking } from "./Ranking";

function resumo(
  dias: { dia: string; enviados: number; falhas: number }[],
  totais: { enviados: number; falhas: number },
) {
  const p = pico(dias, (x) => x.enviados);
  return (
    `Por dia no período: ${numero(totais.enviados)} mensagens enviadas e ${numero(totais.falhas)} falhas` +
    (p ? `; pico de envios em ${diaMes(p.dia)}, com ${numero(p.enviados)}.` : ".")
  );
}

const SERIES = [
  { chave: "enviados", rotulo: "Mensagens enviadas", cor: CANAIS.whatsapp.cor, principal: true },
  { chave: "falhas", rotulo: "Falhas", cor: "hsl(var(--flame))" },
];

export function BlocoGrupos({ periodo }: { periodo: KpisOverview["periodo"] }) {
  const serie = usePainelGruposSerie(periodo);
  const links = usePainelLinks(periodo);
  return (
    <Bloco id="detalhe-grupos" canal="whatsapp" titulo="Detalhe dos grupos">
      <div className="grid gap-6 xl:grid-cols-[minmax(0,7fr)_minmax(0,5fr)]">
        <Parte id="detalhe-grupos-dias" titulo="Dia a dia">
          <Estado rotulo="os envios dos grupos" leitura={serie} esqueleto={ESQUELETO_SERIE}>
            {() => {
              const d = serie.data!;
              return (
                <>
                  <Numeros
                    colunas="grid-cols-3"
                    itens={[
                      { rotulo: "Mensagens enviadas", valor: d.totais.enviados },
                      { rotulo: "Falhas", valor: d.totais.falhas },
                      {
                        rotulo: "Taxa de entrega",
                        valor: taxaEntregaGrupos(d.totais.enviados, d.totais.falhas),
                      },
                    ]}
                  />
                  {/* Sem nenhum envio no período, o gráfico não aparece (#289). */}
                  {d.dias.every((x) => !x.enviados && !x.falhas) ? (
                    <SemItens
                      texto="Nenhuma mensagem enviada aos grupos no período."
                      acao={{ rotulo: "Ir para Campanhas", para: "/groups/campaigns" }}
                    />
                  ) : (
                    <Grafico
                      dados={d.dias}
                      eixo="dia"
                      series={SERIES}
                      resumo={resumo(d.dias, d.totais)}
                    />
                  )}
                </>
              );
            }}
          </Estado>
        </Parte>
        <Parte id="detalhe-grupos-links" titulo="Links mais clicados">
          <Estado rotulo="os links mais clicados" leitura={links} esqueleto={ESQUELETO_LISTA}>
            {() => {
              const { links: lista, cliquesAproximados: aprox } = links.data!;
              if (lista.length === 0) {
                return (
                  <SemItens
                    texto="Nenhum link clicado no período."
                    acao={{ rotulo: "Ir para Campanhas", para: "/groups/campaigns" }}
                  />
                );
              }
              return (
                <Ranking
                  rotulo="Links mais clicados"
                  tipo="Link"
                  colunas="grid-cols-[auto_auto_minmax(0,1fr)]"
                  itens={lista.map((l) => ({
                    id: l.url,
                    nome: (
                      <span className="block truncate font-mono text-[13px]" title={l.url}>
                        {l.url}
                      </span>
                    ),
                    numeros: [
                      { rotulo: "Cliques", valor: l.cliques, aprox },
                      { rotulo: "Disparos", valor: l.disparos },
                      {
                        rotulo: "Último envio",
                        valor: l.ultimoDisparo
                          ? dataHora(l.ultimoDisparo.em, periodo.fuso)
                          : "sem envio confirmado",
                      },
                    ],
                  }))}
                />
              );
            }}
          </Estado>
        </Parte>
      </div>
    </Bloco>
  );
}
