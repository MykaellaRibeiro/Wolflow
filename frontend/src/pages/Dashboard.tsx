// Painel (B7, 03-FLUXO seção 2): os números dos 3 canais (Instagram, grupos de WhatsApp e e-mail) em 7, 30 ou 90 dias,
// pelo kpis_overview, e o detalhe de cada canal conectado. O período é contado no fuso do workspace pelo backend.
// Qualquer membro lê. Visual: fundo com o gradiente do tema (--fundo-painel), cartões e blocos na superfície
// translúcida (--card-vidro) e a cor de cada canal (--canal-*), tokens do styles.css.
import { useState } from "react";

import { CartoesCanal, CartoesCanalEsqueleto } from "@/components/dashboard/CartoesCanal";
import { PainelDetalhado } from "@/components/dashboard/PainelDetalhado";
import { Segmentado } from "@/components/dashboard/Segmentado";
import { CabecalhoPagina, Destaque, EstadoErro, SemPermissao } from "@/components/wolflow/base";
import { usePainel } from "@/hooks/usePainel";
import { ApiError, messageFor, type PainelDias } from "@/lib/api";

const DIAS: { valor: PainelDias; rotulo: string }[] = [7, 30, 90].map((d) => ({
  valor: d as PainelDias,
  rotulo: `${d} dias`,
}));
const FALHOU = "Não foi possível carregar o painel. Tente de novo em instantes.";

export function DashboardPage() {
  const [dias, setDias] = useState<PainelDias>(30);
  const painel = usePainel(dias);

  let corpo;
  if (painel.loading) {
    corpo = (
      <div role="status" aria-busy="true" aria-label="Carregando o painel">
        <CartoesCanalEsqueleto />
      </div>
    );
  } else if (painel.error instanceof ApiError && painel.error.code === "42501") {
    corpo = <SemPermissao texto={messageFor("42501")} />;
  } else if (painel.error) {
    corpo = (
      <EstadoErro
        texto={painel.error instanceof ApiError ? painel.error.message : FALHOU}
        onTentar={painel.retry}
      />
    );
  } else if (painel.data) {
    // Os blocos detalhados vêm depois dos cartões e carregam por conta própria: não atrasam os cartões.
    corpo = (
      <>
        <CartoesCanal dados={painel.data} />
        <PainelDetalhado dados={painel.data} />
      </>
    );
  }

  return (
    <>
      {/* O fundo da página do painel: fixo atrás do conteúdo (o menu e o topo têm fundo próprio). */}
      <div
        aria-hidden
        className="pointer-events-none fixed inset-0 -z-10 [background:var(--fundo-painel)]"
      />
      <div className="mx-auto flex max-w-[1200px] flex-col gap-6">
        <CabecalhoPagina
          rotulo="Resultados"
          titulo={
            <>
              Seu <Destaque>painel</Destaque>
            </>
          }
          apoio="Instagram, grupos de WhatsApp e e-mail no período."
          acao={<Segmentado rotulo="Período" opcoes={DIAS} valor={dias} onValor={setDias} />}
        />
        {corpo}
        {painel.data?.periodo.fuso && (
          <p className="text-xs text-muted-foreground">
            Horários em <span className="font-mono">{painel.data.periodo.fuso}</span>
          </p>
        )}
      </div>
    </>
  );
}
