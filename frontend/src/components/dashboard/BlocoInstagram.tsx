// Bloco do Instagram (dashboard_kpis): os totais, o dia a dia de comentários, fluxos iniciados e leads e os fluxos que
// mais rodaram. Nada no período: o bloco inteiro vira o vazio com "Ir para Fluxos".
import { GitBranch, Instagram } from "lucide-react";

import { usePainelInstagram } from "@/hooks/usePainel";
import type { KpisOverview } from "@/lib/api";
import { CANAIS } from "./canais";
import { Bloco, ESQUELETO_LISTA, ESQUELETO_SERIE, Estado, Parte } from "./comum";
import { SemItens, Vazio } from "./Vazios";
import { diaMes, numero, taxa, pico, soma } from "./formato";
import { Grafico } from "./Grafico";
import { Numeros } from "./Numeros";
import { Ranking } from "./Ranking";

type Dia = { data: string; comentarios: number; iniciados: number; leads: number };

function resumo(dias: Dia[]) {
  const p = pico(dias, (x) => x.comentarios);
  return (
    `Por dia no período: ${numero(soma(dias, (x) => x.comentarios))} comentários recebidos, ` +
    `${numero(soma(dias, (x) => x.iniciados))} fluxos iniciados e ` +
    `${numero(soma(dias, (x) => x.leads))} leads engajados` +
    (p ? `; pico de comentários em ${diaMes(p.data)}, com ${numero(p.comentarios)}.` : ".")
  );
}

const SERIES = [
  {
    chave: "comentarios",
    rotulo: "Comentários recebidos",
    cor: CANAIS.instagram.cor,
    principal: true,
  },
  { chave: "iniciados", rotulo: "Fluxos iniciados", cor: "hsl(var(--primary))" },
  { chave: "leads", rotulo: "Leads engajados", cor: "hsl(var(--success))" },
];

export function BlocoInstagram({ periodo }: { periodo: KpisOverview["periodo"] }) {
  const ig = usePainelInstagram(periodo);
  return (
    <Bloco id="detalhe-instagram" canal="instagram" titulo="Detalhe do Instagram">
      <Estado rotulo="o detalhe do Instagram" leitura={ig} esqueleto={ESQUELETO_SERIE}>
        {() => {
          const d = ig.data!;
          const semNada =
            d.comentarios === 0 &&
            d.topFluxos.length === 0 &&
            d.dias.every((x) => !x.comentarios && !x.iniciados && !x.leads);
          if (semNada) {
            return (
              <Vazio
                icone={Instagram}
                texto="Nenhum gatilho no período. Publique um fluxo com palavra-chave."
                rotulo="Ir para Fluxos"
                para="/flows"
              />
            );
          }
          return (
            <>
              <div className="grid gap-6 xl:grid-cols-[minmax(0,7fr)_minmax(0,5fr)]">
                <Parte id="detalhe-instagram-dias" titulo="Dia a dia">
                  <Numeros
                    colunas="grid-cols-2 sm:grid-cols-3"
                    itens={[
                      { rotulo: "Comentários recebidos", valor: d.comentarios },
                      { rotulo: "Conversas resolvidas", valor: d.resolvidas },
                    ]}
                  />
                  {/* Sem nenhum evento no período, o gráfico não aparece (#289). */}
                  {d.dias.every((x) => !x.comentarios && !x.iniciados && !x.leads) ? (
                    <SemItens texto="Nenhum comentário, fluxo ou lead no período." />
                  ) : (
                    <Grafico dados={d.dias} eixo="data" series={SERIES} resumo={resumo(d.dias)} />
                  )}
                </Parte>
                <Parte id="detalhe-instagram-fluxos" titulo="Fluxos que mais rodaram">
                  {d.topFluxos.length === 0 ? (
                    <Vazio
                      icone={GitBranch}
                      texto="Nenhum fluxo executado. Ative um fluxo."
                      rotulo="Ir para Fluxos"
                      para="/flows"
                    />
                  ) : (
                    <Ranking
                      rotulo="Fluxos que mais rodaram"
                      tipo="Fluxo"
                      colunas="grid-cols-3"
                      itens={d.topFluxos.map((f) => ({
                        id: f.id,
                        nome: f.nome,
                        numeros: [
                          { rotulo: "Iniciados", valor: f.iniciadas },
                          { rotulo: "Concluídos", valor: f.concluidas },
                          { rotulo: "Taxa de conclusão", valor: taxa(f.concluidas, f.iniciadas) },
                        ],
                      }))}
                    />
                  )}
                </Parte>
              </div>
            </>
          );
        }}
      </Estado>
    </Bloco>
  );
}
