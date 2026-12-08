// Painel detalhado (03-FLUXO seção 2): abaixo dos 3 cartões, um bloco por canal no período do kpis_overview. Instagram
// pelo dashboard_kpis; grupos pela wa_daily_report e o ranking wa_link_ranking; e-mail pela email_daily_report e o
// ranking email_campaign_ranking (B14). Canal desconectado não tem bloco (nem leitura): o cartão já mostra o "Conecte
// [canal]". Cada bloco em arquivo próprio (#298); as peças comuns em comum.tsx, Grafico.tsx, Ranking.tsx e Numeros.tsx.
import type { KpisOverview } from "@/lib/api";
import { BlocoEmail } from "./BlocoEmail";
import { BlocoGrupos } from "./BlocoGrupos";
import { BlocoInstagram } from "./BlocoInstagram";

export function PainelDetalhado({ dados }: { dados: KpisOverview }) {
  return (
    <div className="flex flex-col gap-5">
      {dados.instagram.conectado && <BlocoInstagram periodo={dados.periodo} />}
      {dados.whatsapp.conectado && <BlocoGrupos periodo={dados.periodo} />}
      {dados.email.conectado && <BlocoEmail periodo={dados.periodo} />}
    </div>
  );
}
