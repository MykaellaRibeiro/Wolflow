// Bloco do e-mail (email_daily_report e email_campaign_ranking, B14): os totais, o dia a dia de enviados, aberturas e
// cliques e as campanhas do período por envios ou por cliques (trocar a ordem relê só a lista).
import { useState } from "react";
import { Link } from "@tanstack/react-router";

import { statusCampanha } from "@/components/email-campaigns/rotulos";
import { Etiqueta, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { usePainelCampanhas, usePainelEmailSerie } from "@/hooks/usePainel";
import type { KpisOverview, OrdemCampanhas } from "@/lib/api";
import { CANAIS } from "./canais";
import { Bloco, ESQUELETO_LISTA, ESQUELETO_SERIE, Estado, Parte } from "./comum";
import { SemItens } from "./Vazios";
import { diaMes, numero, taxasEmail, pico } from "./formato";
import { Grafico } from "./Grafico";
import { Numeros } from "./Numeros";
import { Ranking } from "./Ranking";
import { Segmentado } from "./Segmentado";

function resumo(
  dias: { dia: string; enviados: number }[],
  totais: { enviados: number; aberturas: number; cliques: number },
  aprox: boolean,
) {
  const p = pico(dias, (x) => x.enviados);
  return (
    `Por dia no período: ${numero(totais.enviados)} e-mails enviados, ${numero(totais.aberturas)} aberturas` +
    `${aprox ? " aproximadas" : ""} e ${numero(totais.cliques)} cliques${aprox ? " aproximados" : ""}` +
    (p ? `; pico de envios em ${diaMes(p.dia)}, com ${numero(p.enviados)}.` : ".")
  );
}

const SERIES = [
  { chave: "enviados", rotulo: "Enviados", cor: CANAIS.email.cor, principal: true },
  { chave: "aberturas", rotulo: "Aberturas", cor: "hsl(var(--primary))" },
  { chave: "cliques", rotulo: "Cliques", cor: "hsl(var(--flame))" },
];

const ORDENS: { valor: OrdemCampanhas; rotulo: string }[] = [
  { valor: "sent", rotulo: "Por envios" },
  { valor: "clicks", rotulo: "Por cliques" },
];

export function BlocoEmail({ periodo }: { periodo: KpisOverview["periodo"] }) {
  const serie = usePainelEmailSerie(periodo);
  const [ordem, setOrdem] = useState<OrdemCampanhas>("sent");
  const campanhas = usePainelCampanhas(periodo, ordem);
  return (
    <Bloco id="detalhe-email" canal="email" titulo="Detalhe do e-mail">
      <div className="grid gap-6 xl:grid-cols-[minmax(0,7fr)_minmax(0,5fr)]">
        <Parte id="detalhe-email-dias" titulo="Dia a dia">
          <Estado rotulo="os envios de e-mail" leitura={serie} esqueleto={ESQUELETO_SERIE}>
            {() => {
              const d = serie.data!;
              const aprox = d.aberturasAproximadas;
              return (
                <>
                  <Numeros
                    colunas="grid-cols-2 sm:grid-cols-3"
                    itens={[
                      { rotulo: "Enviados", valor: d.totais.enviados },
                      { rotulo: "Entregues", valor: d.totais.entregues },
                      { rotulo: "Aberturas", valor: d.totais.aberturas, aprox },
                      { rotulo: "Cliques", valor: d.totais.cliques, aprox },
                      { rotulo: "Bounces", valor: d.totais.bounces },
                      { rotulo: "Descadastros", valor: d.totais.descadastros },
                    ]}
                  />
                  {/* Sem nenhum envio no período, o gráfico não aparece (#289). */}
                  {d.dias.every((x) => !x.enviados && !x.aberturas && !x.cliques) ? (
                    <SemItens
                      texto="Nenhum e-mail enviado no período."
                      acao={{ rotulo: "Ir para Campanhas", para: "/email/campaigns" }}
                    />
                  ) : (
                    <Grafico
                      dados={d.dias}
                      eixo="dia"
                      series={SERIES}
                      resumo={resumo(d.dias, d.totais, aprox)}
                    />
                  )}
                </>
              );
            }}
          </Estado>
        </Parte>
        <Parte
          id="detalhe-email-campanhas"
          titulo="Campanhas do período"
          acao={
            <Segmentado
              rotulo="Ordenar campanhas"
              opcoes={ORDENS}
              valor={ordem}
              onValor={setOrdem}
            />
          }
        >
          <Estado rotulo="as campanhas do período" leitura={campanhas} esqueleto={ESQUELETO_LISTA}>
            {() => {
              const { campanhas: lista, aberturasAproximadas: aprox } = campanhas.data!;
              if (lista.length === 0) {
                return (
                  <SemItens
                    texto="Nenhuma campanha com envio no período."
                    acao={{ rotulo: "Ir para Campanhas", para: "/email/campaigns" }}
                  />
                );
              }
              return (
                <>
                  <Ranking
                    rotulo="Campanhas do período"
                    tipo="Campanha"
                    colunas="grid-cols-3"
                    itens={lista.map((c) => {
                      const st = statusCampanha(c.status);
                      const t = taxasEmail(c);
                      return {
                        id: c.id,
                        nome: (
                          // O detalhe da campanha existe (src/routes/_app/email/campaigns_.$id.tsx).
                          <Link
                            to="/email/campaigns/$id"
                            params={{ id: c.id }}
                            className={cn("text-primary underline-offset-4 hover:underline", foco)}
                          >
                            {c.nome}
                          </Link>
                        ),
                        extra: <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>,
                        numeros: [
                          { rotulo: "Enviados", valor: c.enviados },
                          { rotulo: "Entregues", valor: c.entregues },
                          { rotulo: "Aberturas", valor: c.aberturas, aprox },
                          { rotulo: "Cliques", valor: c.cliques, aprox },
                          { rotulo: "Bounces", valor: c.bounces },
                          { rotulo: "Descadastros", valor: c.descadastros },
                          { rotulo: "Taxa de entrega", valor: t.entrega },
                          { rotulo: "Taxa de abertura", valor: t.abertura },
                          { rotulo: "Taxa de clique", valor: t.clique },
                        ],
                      };
                    })}
                  />
                  <p className="text-[13px] text-muted-foreground">
                    Conta só os e-mails enviados no período. O relatório da campanha pode mostrar
                    mais.
                  </p>
                </>
              );
            }}
          </Estado>
        </Parte>
      </div>
    </Bloco>
  );
}
