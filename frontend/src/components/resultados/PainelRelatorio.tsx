// Painel dos resultados públicos (B22d e B22e; Manywolf docs/lovable-prompts/whatsapp-6.md, PASSO 2), o mesmo para o
// link da campanha e o link para o cliente. Sem lista de mensagens e sem dado de pessoa (o servidor não manda; o que
// vier redigido, como "[oculto]", aparece como veio). Quem aparece:
// - 1 grupo e nenhuma campanha: o bloco desse grupo, com a foto e o nome no topo;
// - 1 campanha e nenhum grupo (o link da campanha): o bloco dela, com o nome e a foto e o nome de cada grupo no topo;
// - o resto: uma seção por campanha; depois, com 2 ou mais grupos, o total ("Todos os grupos") e uma seção menor por
//   grupo; com 1 grupo, a seção dele.
// O título da página é sempre "Resultados"; o nome da campanha é um subtítulo (Newsreader, 18 px no celular e 20 px a
// partir de sm), acima do período. Cada foto de grupo vem com o nome ao lado, numa linha (reticências, completo no title).
// Cada bloco: 4 cartões (Entraram, Saíram, No grupo hoje, Tempo médio), o gráfico por dia, as enquetes e os cliques.
import { useId, type ReactNode } from "react";
import { Link2 } from "lucide-react";

import { CardWf } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { AvatarGrupo } from "./AvatarGrupo";
import { CartaoEnquete } from "./CartaoEnquete";
import { GraficoMovimento } from "./GraficoMovimento";
import type { Bloco, GrupoPublico, RelatorioPublico } from "./resultadosPublicos";

const inteiro = (n: number) => new Intl.NumberFormat("pt-BR").format(n);
/** "AAAA-MM-DD" para "DD/MM/AAAA". */
const dia = (v: string) => `${v.slice(8, 10)}/${v.slice(5, 7)}/${v.slice(0, 4)}`;
/** "AAAA-MM-DDTHH:MM" (no fuso do workspace) para "DD/MM/AAAA HH:MM". */
function dataHora(v: string) {
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/.exec(v);
  return m ? `${m[3]}/${m[2]}/${m[1]} ${m[4]}:${m[5]}` : v;
}
function tempoMedio(segundos: number) {
  const minutos = Math.floor(segundos / 60);
  if (minutos < 1) return "Menos de 1 min";
  const h = Math.floor(minutos / 60);
  const min = minutos % 60;
  return h ? `${h} h ${min} min` : `${min} min`;
}

type Nivel = "h2" | "h3";
const TITULO_SECAO = "text-[22px] font-semibold tracking-[-0.02em] [overflow-wrap:anywhere]";
// Exportados para a página do e-mail (B32; PaginaResultados): o mesmo título, subtítulo, data e rodapé.
export const TITULO_RESULTADOS =
  "font-display text-[clamp(30px,6vw,44px)] font-normal leading-[1.08] tracking-[-0.02em] text-title";
export const SUBTITULO_CAMPANHA =
  "font-display text-[18px] font-normal leading-tight text-title [overflow-wrap:anywhere] sm:text-[20px]";

export function DataHora({ valor }: { valor: string }) {
  return <span className="font-mono tabular-nums">{dataHora(valor)}</span>;
}

export function RodapeResultados({ venceEm, rotulo }: { venceEm: string; rotulo: string }) {
  return (
    <div className="flex flex-col gap-1 border-t pt-5 text-[13px] text-muted-foreground">
      <p>Relatório gerado pelo WolFlow</p>
      {venceEm && (
        <p>
          {rotulo} <DataHora valor={venceEm} />
        </p>
      )}
    </div>
  );
}

export function PainelRelatorio({ rel }: { rel: RelatorioPublico }) {
  const umGrupo = rel.grupos.length === 1 && rel.campanhas.length === 0 ? rel.grupos[0]! : null;
  const umaCampanha =
    rel.campanhas.length === 1 && rel.grupos.length === 0 ? rel.campanhas[0]! : null;
  const nada = rel.grupos.length === 0 && rel.campanhas.length === 0;

  return (
    <>
      <div className="flex flex-col gap-4">
        <div className="flex flex-col gap-1.5">
          <h1 className={TITULO_RESULTADOS}>Resultados</h1>
          {umaCampanha && <p className={SUBTITULO_CAMPANHA}>{umaCampanha.nome}</p>}
          <p className="text-[15px] text-muted-foreground">
            De <span className="font-mono tabular-nums">{dia(rel.periodo.de)}</span> a{" "}
            <span className="font-mono tabular-nums">{dia(rel.periodo.ate)}</span>
          </p>
        </div>
        {umGrupo && <ListaGrupos grupos={[umGrupo]} />}
        {umaCampanha && umaCampanha.grupos.length > 0 && (
          <ListaGrupos grupos={umaCampanha.grupos} />
        )}
      </div>

      {nada && (
        <CardWf className="rounded-panel p-6 text-[15px] text-muted-foreground">
          Nada para mostrar neste link ainda.
        </CardWf>
      )}

      {umGrupo ? (
        <ConteudoBloco b={umGrupo} nivel="h2" />
      ) : umaCampanha ? (
        <ConteudoBloco b={umaCampanha} nivel="h2" />
      ) : (
        <>
          {rel.campanhas.map((c, i) => (
            <Secao
              key={`c${i}`}
              titulo={c.nome}
              classeTitulo={SUBTITULO_CAMPANHA}
              abaixo={c.grupos.length > 0 && <ListaGrupos grupos={c.grupos} />}
            >
              <ConteudoBloco b={c} nivel="h3" />
            </Secao>
          ))}
          {rel.grupos.length >= 2 && rel.total && (
            <Secao titulo="Todos os grupos" abaixo={<ListaGrupos grupos={rel.grupos} />}>
              <ConteudoBloco b={rel.total} nivel="h3" />
            </Secao>
          )}
          {rel.grupos.map((g, i) => (
            <Secao
              key={`g${i}`}
              titulo={g.nome}
              cabeca={<AvatarGrupo nome={g.nome} foto={g.foto} />}
              umaLinha
              compacta={rel.grupos.length >= 2}
            >
              <ConteudoBloco b={g} nivel="h3" compacto={rel.grupos.length >= 2} />
            </Secao>
          ))}
        </>
      )}

      <RodapeResultados venceEm={rel.venceEm} rotulo="Vale até" />
    </>
  );
}

function Secao({
  titulo,
  classeTitulo,
  cabeca,
  abaixo,
  umaLinha,
  compacta,
  children,
}: {
  titulo: string;
  classeTitulo?: string;
  /** Ao lado do título (a foto do grupo). */
  cabeca?: ReactNode;
  /** Logo abaixo do título (a lista de grupos). */
  abaixo?: ReactNode;
  /** Título numa linha só, com reticências e o nome completo no title (o nome do grupo ao lado da foto). */
  umaLinha?: boolean;
  compacta?: boolean | undefined;
  children: ReactNode;
}) {
  const id = useId();
  return (
    <section
      aria-labelledby={id}
      className={cn("flex flex-col border-t", compacta ? "gap-5 pt-6" : "gap-6 pt-8")}
    >
      <div className="flex flex-col gap-3">
        <div className="flex min-w-0 items-center gap-3">
          {cabeca}
          <h2
            id={id}
            title={umaLinha ? titulo : undefined}
            className={cn(
              classeTitulo ?? cn(TITULO_SECAO, compacta && "text-[19px]"),
              umaLinha && "min-w-0 truncate",
            )}
          >
            {titulo}
          </h2>
        </div>
        {abaixo}
      </div>
      {children}
    </section>
  );
}

// Os grupos: a foto e o nome ao lado, numa linha (reticências, o nome completo no title), quebrando em linhas.
function ListaGrupos({ grupos }: { grupos: GrupoPublico[] }) {
  return (
    <ul aria-label="Grupos" className="flex flex-wrap gap-x-6 gap-y-3">
      {grupos.map((g, i) => (
        <li
          key={i}
          title={g.nome}
          className="flex min-w-0 max-w-full items-center gap-3 sm:max-w-[280px]"
        >
          <AvatarGrupo nome={g.nome} foto={g.foto} />
          <span className="min-w-0 truncate text-[15px] font-medium">{g.nome}</span>
        </li>
      ))}
    </ul>
  );
}

function ConteudoBloco({
  b,
  nivel: H,
  compacto,
}: {
  b: Bloco;
  nivel: Nivel;
  compacto?: boolean | undefined;
}) {
  const ids = { grafico: useId(), enquetes: useId(), cliques: useId() };
  const subtitulo = H === "h2" ? TITULO_SECAO : "text-[17px] font-semibold";
  return (
    <div className="flex flex-col gap-6">
      <dl className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <Numero rotulo="Entraram" valor={inteiro(b.entradas)} compacto={compacto} />
        <Numero rotulo="Saíram" valor={inteiro(b.saidas)} compacto={compacto} />
        <Numero rotulo="No grupo hoje" valor={inteiro(b.noGrupoHoje)} compacto={compacto} />
        <Numero
          rotulo="Tempo médio"
          valor={b.tempoMedioSegundos === null ? null : tempoMedio(b.tempoMedioSegundos)}
          compacto={compacto}
        />
      </dl>

      <section aria-labelledby={ids.grafico} className="flex flex-col gap-3">
        <H id={ids.grafico} className={subtitulo}>
          Entradas e saídas por dia
        </H>
        <CardWf className="p-4">
          <GraficoMovimento dias={b.porDia} />
        </CardWf>
      </section>

      {b.enquetes.length > 0 && (
        <section aria-labelledby={ids.enquetes} className="flex flex-col gap-3">
          <H id={ids.enquetes} className={subtitulo}>
            Enquetes
          </H>
          <div className="grid gap-3 sm:grid-cols-2">
            {b.enquetes.map((e, i) => (
              <CartaoEnquete key={i} e={e} />
            ))}
          </div>
        </section>
      )}

      <section aria-labelledby={ids.cliques} className="flex flex-col gap-3">
        <div className="flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1">
          <H id={ids.cliques} className={subtitulo}>
            Cliques nos links
          </H>
          {(b.cliques.total > 0 || b.cliques.links.length > 0 || b.cliques.nota) && (
            <span className="font-mono text-[15px] tabular-nums">
              {b.cliques.total === 1 ? "1 clique" : `${inteiro(b.cliques.total)} cliques`}
            </span>
          )}
        </div>
        <Cliques c={b.cliques} />
      </section>
    </div>
  );
}

function Cliques({ c }: { c: Bloco["cliques"] }) {
  if (c.total === 0 && c.links.length === 0 && !c.nota) {
    return <p className="text-sm text-muted-foreground">Nenhum clique no período.</p>;
  }
  return (
    <>
      {c.links.length > 0 && <ListaLinks links={c.links} />}
      {c.nota && <p className="text-[13px] text-muted-foreground">{c.nota}</p>}
    </>
  );
}

/** Um cartão por link, do mais clicado, com o número à direita. Também no painel do e-mail (PainelEmail, B32), com o
 *  link em fonte mono. */
export function ListaLinks({
  links,
  mono,
}: {
  links: { link: string; cliques: number }[];
  mono?: boolean | undefined;
}) {
  const ordem = [...links].sort((a, b) => b.cliques - a.cliques);
  return (
    <ul aria-label="Cliques por link" className="flex flex-col gap-2">
      {ordem.map((l, i) => (
        <li key={i}>
          <CardWf className="flex items-start justify-between gap-4 px-4 py-3">
            <span
              className={cn(
                "flex min-w-0 items-start gap-2 text-[13px] [overflow-wrap:anywhere]",
                mono && "font-mono",
              )}
            >
              <Link2 className="mt-0.5 size-4 shrink-0 text-subtle" strokeWidth={1.6} aria-hidden />
              {l.link}
            </span>
            <span className="shrink-0 font-mono text-[15px] tabular-nums">
              {inteiro(l.cliques)}
            </span>
          </CardWf>
        </li>
      ))}
    </ul>
  );
}

/** Um cartão de número (dentro de um <dl>). Também no painel do e-mail (PainelEmail, B32), com a taxa embaixo. */
export function Numero({
  rotulo,
  valor,
  vazio = "sem saídas no período",
  abaixo,
  compacto,
}: {
  rotulo: string;
  /** null: o texto de `vazio` no lugar do número (no relatório, só o tempo médio sem saídas). */
  valor: string | null;
  vazio?: string;
  /** Uma linha abaixo do número (a taxa, no e-mail). */
  abaixo?: ReactNode;
  compacto?: boolean | undefined;
}) {
  return (
    <CardWf className={cn("flex flex-col gap-1.5", compacto ? "p-3" : "p-4")}>
      <dt className="text-[13px] text-muted-foreground">{rotulo}</dt>
      <dd
        className={cn(
          valor === null
            ? "text-[13px] text-muted-foreground"
            : cn(
                "font-mono font-medium tabular-nums",
                compacto ? "text-[17px] sm:text-[18px]" : "text-[20px] sm:text-[24px]",
              ),
        )}
      >
        {valor ?? vazio}
      </dd>
      {abaixo && <dd className="text-[13px] text-muted-foreground">{abaixo}</dd>}
    </CardWf>
  );
}
