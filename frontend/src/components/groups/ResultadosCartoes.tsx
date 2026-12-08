// Cartões do resumo (wa_group_results_summary, todo membro), no padrão dos cartões do Painel: rótulo em cima, número em
// mono tabular. Tempo médio só de quem entrou e saiu no período; sem estadia fechada, a frase no lugar do número.
import { numero } from "@/components/dashboard/formato";
import { CardWf, Esqueleto, EstadoErro, SemPermissao } from "@/components/wolflow/base";
import { ApiError, messageFor, type ResumoResultados } from "@/lib/api";
import { duracao, useResumoResultados, type FiltroResultados } from "./useResultados";

const NUMEROS: { rotulo: string; valor: (r: ResumoResultados) => number }[] = [
  { rotulo: "Entradas", valor: (r) => r.entradas },
  { rotulo: "Saídas", valor: (r) => r.saidas },
  { rotulo: "Ainda no grupo", valor: (r) => r.aindaNoGrupo },
  { rotulo: "Já estavam", valor: (r) => r.jaEstavam },
  { rotulo: "Pessoas que interagiram", valor: (r) => r.pessoasQueInteragiram },
  { rotulo: "Mensagens", valor: (r) => r.mensagens },
  { rotulo: "Votos", valor: (r) => r.votos },
];
const GRADE = "grid grid-cols-2 gap-x-4 gap-y-5 sm:grid-cols-4";

export function ResultadosCartoes({ filtro }: { filtro: FiltroResultados }) {
  const resumo = useResumoResultados(filtro);

  let corpo;
  if (resumo.isPending) {
    corpo = (
      <div className={GRADE} role="status" aria-busy="true" aria-label="Carregando o resumo">
        {Array.from({ length: 8 }).map((_, i) => (
          <Esqueleto key={i} className="h-[52px] rounded-lg" />
        ))}
      </div>
    );
  } else if (resumo.error instanceof ApiError && resumo.error.code === "42501") {
    corpo = <SemPermissao texto={messageFor("42501")} />;
  } else if (resumo.error) {
    corpo = (
      <EstadoErro
        texto={resumo.error instanceof ApiError ? resumo.error.message : messageFor(null)}
        onTentar={() => void resumo.refetch()}
      />
    );
  } else {
    const r = resumo.data;
    const vazio = r.entradas + r.saidas + r.pessoasQueInteragiram + r.mensagens + r.votos === 0;
    corpo = (
      <>
        <dl className={GRADE} aria-busy={resumo.isFetching || undefined}>
          {NUMEROS.slice(0, 2).map((n) => (
            <Numero key={n.rotulo} rotulo={n.rotulo} valor={numero(n.valor(r))} />
          ))}
          <div className="flex flex-col gap-1">
            <dt className="text-[13px] text-muted-foreground">Tempo médio no grupo</dt>
            <dd
              className={
                r.tempoMedioSegundos === null
                  ? "text-[13px] text-muted-foreground"
                  : // "2 h 15 min" não quebra: na coluna estreita do celular, o tamanho desce para caber.
                    "whitespace-nowrap font-mono text-[22px] font-semibold leading-none tracking-[-0.02em] tabular-nums sm:text-[26px]"
              }
            >
              {r.tempoMedioSegundos === null
                ? "Ninguém entrou e saiu no período."
                : duracao(r.tempoMedioSegundos)}
            </dd>
          </div>
          {NUMEROS.slice(2).map((n) => (
            <Numero key={n.rotulo} rotulo={n.rotulo} valor={numero(n.valor(r))} />
          ))}
        </dl>
        {vazio && (
          <p className="text-[13px] text-muted-foreground">
            Nenhuma entrada, saída ou interação no período. Escolha outro período ou outro grupo.
          </p>
        )}
      </>
    );
  }

  return (
    <CardWf role="region" aria-labelledby="resumo-titulo" className="flex flex-col gap-4 p-5">
      <h2 id="resumo-titulo" className="text-[15px] font-semibold">
        Resumo do período
      </h2>
      {corpo}
    </CardWf>
  );
}

function Numero({ rotulo, valor }: { rotulo: string; valor: string }) {
  return (
    <div className="flex flex-col gap-1">
      <dt className="text-[13px] text-muted-foreground">{rotulo}</dt>
      <dd className="font-mono text-[26px] font-semibold leading-none tracking-[-0.02em] tabular-nums">
        {valor}
      </dd>
    </div>
  );
}
