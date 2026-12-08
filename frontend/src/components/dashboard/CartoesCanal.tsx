// Os 3 cartões do painel (kpis_overview, 03-FLUXO seção 2): um por canal, com o mesmo peso. Cada um tem a pastilha do
// canal, o número principal grande e os números de apoio em linha embaixo (taxas com 1 casa). Canal desconectado:
// "Conecte [canal] para ver números aqui." e o botão para a tela onde se conecta.
import { Link } from "@tanstack/react-router";

import { BotaoSecundario, Esqueleto } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import type { KpisOverview } from "@/lib/api";
import { CANAIS, SUPERFICIE, type ChaveCanal } from "./canais";
import { taxasEmail } from "./formato";
import { Numeros, type ItemNumero } from "./Numeros";

type Cartao = { principal: ItemNumero; apoio: ItemNumero[] };

const NUMEROS: Record<ChaveCanal, (d: KpisOverview) => Cartao> = {
  instagram: ({ instagram: i }) => ({
    principal: { rotulo: "Fluxos iniciados", valor: i.gatilhos },
    apoio: [
      { rotulo: "DMs", valor: i.dms },
      { rotulo: "Cliques", valor: i.cliques },
      { rotulo: "Conversas", valor: i.conversas },
    ],
  }),
  whatsapp: ({ whatsapp: w }) => ({
    principal: { rotulo: "Mensagens enviadas", valor: w.enviados },
    // Entradas e saídas vêm 0 até o backend contar (L.38): aparecem mesmo assim.
    // A taxa de entrega fica nos totais do "Detalhe dos grupos".
    apoio: [
      { rotulo: "Grupos", valor: w.grupos },
      { rotulo: "Participantes", valor: w.participantes },
      { rotulo: "Entradas", valor: w.entradas },
      { rotulo: "Saídas", valor: w.saidas },
    ],
  }),
  email: ({ email: e }) => ({
    principal: { rotulo: "E-mails enviados", valor: e.enviados },
    apoio: [
      { rotulo: "Entregues", valor: e.entregues },
      { rotulo: "Taxa de abertura", valor: taxasEmail(e).abertura },
      { rotulo: "Taxa de clique", valor: taxasEmail(e).clique },
      { rotulo: "Descadastros", valor: e.descadastros },
    ],
  }),
};

const ORDEM: ChaveCanal[] = ["instagram", "whatsapp", "email"];
// 3 colunas a partir de lg (1 no celular): os números de 6 dígitos cabem no número principal (clamp).
const GRADE = "grid gap-4 lg:grid-cols-3";

export function CartoesCanal({ dados }: { dados: KpisOverview }) {
  return (
    <ul className={GRADE} aria-label="Números por canal">
      {ORDEM.map((chave) => {
        const c = CANAIS[chave];
        const conectado = dados[chave].conectado;
        const n = NUMEROS[chave](dados);
        return (
          <li key={chave} className="min-w-0">
            <section
              aria-labelledby={`canal-${chave}`}
              className={cn(SUPERFICIE, "flex h-full flex-col gap-5 p-4 xl:p-5")}
            >
              <h2
                id={`canal-${chave}`}
                className="flex items-center gap-2.5 text-[15px] font-semibold"
              >
                <span className={cn("grid size-9 place-items-center rounded-xl", c.pastilha)}>
                  <c.icone className="size-[18px]" strokeWidth={1.7} aria-hidden />
                </span>
                {c.titulo}
              </h2>
              {conectado ? (
                <>
                  <Numeros itens={[n.principal]} tamanho="principal" colunas="grid-cols-1" />
                  <Numeros
                    itens={n.apoio}
                    colunas={n.apoio.length === 3 ? "grid-cols-2 xl:grid-cols-3" : "grid-cols-2"}
                    className="gap-x-3 border-t pt-4"
                  />
                </>
              ) : (
                <div className="flex flex-1 flex-col items-start justify-center gap-3">
                  <p className="text-pretty text-[15px]">
                    Conecte {c.conectar.canal} para ver números aqui.
                  </p>
                  {/* Borda de controle a 3:1 (--input), como o trilho do Segmentado. */}
                  <BotaoSecundario asChild className="h-9 border-input px-3 text-[13px]">
                    <Link to={c.conectar.para}>{c.conectar.rotulo}</Link>
                  </BotaoSecundario>
                </div>
              )}
            </section>
          </li>
        );
      })}
    </ul>
  );
}

export function CartoesCanalEsqueleto() {
  return (
    <div className={GRADE} aria-hidden>
      {ORDEM.map((c) => (
        <Esqueleto key={c} className="h-[220px] rounded-card" />
      ))}
    </div>
  );
}
