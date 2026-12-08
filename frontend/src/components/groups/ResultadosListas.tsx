// As 2 listas de um grupo (B17a): "Entradas e saídas" (wa_group_movements) e "Quem interagiu" (wa_group_interactions),
// 50 por página com "Carregar mais" pelo next_cursor. Só admin e editor (a regra é da RPC: 42501). Abaixo de sm, cada
// linha vira um cartão. O número vem como a RPC devolve; sem número (so_lid), "Número não disponível".
import { useState } from "react";

import { dataHora } from "@/components/broadcasts/rotulos";
import { numero } from "@/components/dashboard/formato";
import {
  BotaoSecundario,
  CardWf,
  EstadoErro,
  ListaEsqueleto,
  MensagemErro,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { telefone } from "@/components/whatsapp/rotulos";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, messageFor, type InteracaoGrupo, type MovimentoGrupo } from "@/lib/api";
import { duracao, useInteracoes, useMovimentos, type FiltroResultados } from "./useResultados";

export const SO_ADMIN = "Só admin e editor veem nomes e números.";
const SEM_NUMERO = "Número não disponível";

const textoErro = (e: unknown) =>
  e instanceof ApiError && e.code === "42501"
    ? SO_ADMIN
    : e instanceof ApiError
      ? e.message
      : messageFor(null);
const numeroDe = (phone: string | null, soLid: boolean) =>
  soLid || !phone ? SEM_NUMERO : /^\d{8,15}$/.test(phone) ? telefone(phone) : phone;

type Lista = ReturnType<typeof useMovimentos> | ReturnType<typeof useInteracoes>;

// Estados comuns das 2 listas: carregando, erro (da 1ª página ou do Carregar mais), vazio e as linhas.
function Corpo<T>({
  lista,
  itens,
  rotulo,
  vazio,
  linhas,
}: {
  lista: Lista;
  itens: T[];
  rotulo: string;
  vazio: string;
  linhas: (itens: T[]) => React.ReactNode;
}) {
  if (lista.isPending) return <ListaEsqueleto linhas={3} rotulo={`Carregando ${rotulo}`} />;
  if (lista.error && itens.length === 0) {
    if (lista.error instanceof ApiError && lista.error.code === "42501") {
      return <p className="text-[13px] text-muted-foreground">{SO_ADMIN}</p>;
    }
    return <EstadoErro texto={textoErro(lista.error)} onTentar={() => void lista.refetch()} />;
  }
  if (itens.length === 0) {
    return <CardWf className="p-5 text-sm text-muted-foreground">{vazio}</CardWf>;
  }
  return (
    <>
      {linhas(itens)}
      {lista.error && <MensagemErro alerta>{textoErro(lista.error)}</MensagemErro>}
      {lista.hasNextPage && (
        <BotaoSecundario
          className="h-9 self-start px-3 text-[13px]"
          carregando={lista.isFetchingNextPage}
          onClick={() => void lista.fetchNextPage()}
        >
          Carregar mais
        </BotaoSecundario>
      )}
    </>
  );
}

const ACOES: { valor: "add" | "remove" | null; rotulo: string }[] = [
  { valor: null, rotulo: "Todos" },
  { valor: "add", rotulo: "Entradas" },
  { valor: "remove", rotulo: "Saídas" },
];

export function ListaMovimentos({ filtro }: { filtro: FiltroResultados }) {
  const { active } = useWorkspace();
  const fuso = active?.timezone ?? "America/Sao_Paulo";
  const [acao, setAcao] = useState<"add" | "remove" | null>(null);
  const lista = useMovimentos(filtro, acao, true);
  const itens = lista.data?.pages.flatMap((p) => p.items) ?? [];
  return (
    <section aria-labelledby="movimentos-titulo" className="flex flex-col gap-3">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h2 id="movimentos-titulo" className="text-[17px] font-semibold">
          Entradas e saídas
        </h2>
        <div className="flex gap-1.5" role="group" aria-label="Mostrar">
          {ACOES.map((a) => (
            <button
              key={a.rotulo}
              type="button"
              aria-pressed={acao === a.valor}
              onClick={() => setAcao(a.valor)}
              className={cn(
                "h-8 rounded-full border px-3 text-[13px] font-medium",
                acao === a.valor
                  ? "border-primary bg-lavender"
                  : "border-border-strong text-muted-foreground",
                foco,
              )}
            >
              {a.rotulo}
            </button>
          ))}
        </div>
      </div>
      <Corpo
        lista={lista}
        itens={itens}
        rotulo="entradas e saídas"
        vazio="Ninguém entrou nem saiu no período."
        linhas={(ms: MovimentoGrupo[]) => (
          <CardWf className="overflow-hidden" aria-busy={lista.isFetching || undefined}>
            <table className="hidden w-full text-sm sm:table" aria-label="Entradas e saídas">
              <thead>
                <tr className="border-b text-left text-xs text-subtle">
                  <th className="px-4 py-2.5 font-medium">Data e hora</th>
                  <th className="px-4 py-2.5 font-medium">Movimento</th>
                  <th className="px-4 py-2.5 font-medium">Nome</th>
                  <th className="px-4 py-2.5 font-medium">Número</th>
                  <th className="px-4 py-2.5 text-right font-medium">Tempo no grupo</th>
                </tr>
              </thead>
              <tbody>
                {ms.map((m, i) => (
                  <tr key={`${m.occurredAt}-${i}`} className="border-b last:border-b-0">
                    <td className="px-4 py-3 font-mono text-[13px]">
                      {dataHora(m.occurredAt, fuso)}
                    </td>
                    <td className="px-4 py-3">{m.action === "add" ? "Entrou" : "Saiu"}</td>
                    <td className="px-4 py-3 [overflow-wrap:anywhere]">{m.name ?? "Sem nome"}</td>
                    <td className="px-4 py-3 font-mono text-[13px]">
                      {numeroDe(m.phone, m.soLid)}
                    </td>
                    <td className="px-4 py-3 text-right font-mono text-[13px] tabular-nums">
                      {m.action === "remove" && m.staySeconds !== null
                        ? duracao(m.staySeconds)
                        : ""}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            <ul className="sm:hidden" aria-label="Entradas e saídas">
              {ms.map((m, i) => (
                <li
                  key={`${m.occurredAt}-${i}`}
                  className="flex flex-col gap-1 border-b px-4 py-3 last:border-b-0"
                >
                  <span className="flex flex-wrap items-baseline justify-between gap-2">
                    <span className="font-medium">{m.action === "add" ? "Entrou" : "Saiu"}</span>
                    <span className="font-mono text-xs text-subtle">
                      {dataHora(m.occurredAt, fuso)}
                    </span>
                  </span>
                  <span className="[overflow-wrap:anywhere]">{m.name ?? "Sem nome"}</span>
                  <span className="font-mono text-[13px] text-muted-foreground">
                    {numeroDe(m.phone, m.soLid)}
                  </span>
                  {m.action === "remove" && m.staySeconds !== null && (
                    <span className="text-[13px] text-muted-foreground">
                      Ficou <span className="font-mono">{duracao(m.staySeconds)}</span>
                    </span>
                  )}
                </li>
              ))}
            </ul>
          </CardWf>
        )}
      />
    </section>
  );
}

export function ListaInteracoes({ filtro }: { filtro: FiltroResultados }) {
  const { active } = useWorkspace();
  const fuso = active?.timezone ?? "America/Sao_Paulo";
  const lista = useInteracoes(filtro, true);
  const itens = lista.data?.pages.flatMap((p) => p.items) ?? [];
  return (
    <section aria-labelledby="interacoes-titulo" className="flex flex-col gap-3">
      <h2 id="interacoes-titulo" className="text-[17px] font-semibold">
        Quem interagiu
      </h2>
      <Corpo
        lista={lista}
        itens={itens}
        rotulo="quem interagiu"
        vazio="Ninguém mandou mensagem nem votou no período."
        linhas={(is: InteracaoGrupo[]) => (
          <CardWf className="overflow-hidden" aria-busy={lista.isFetching || undefined}>
            <table className="hidden w-full text-sm sm:table" aria-label="Quem interagiu">
              <thead>
                <tr className="border-b text-left text-xs text-subtle">
                  <th className="px-4 py-2.5 font-medium">Nome</th>
                  <th className="px-4 py-2.5 font-medium">Número</th>
                  <th className="px-4 py-2.5 text-right font-medium">Mensagens</th>
                  <th className="px-4 py-2.5 text-right font-medium">Votos</th>
                  <th className="px-4 py-2.5 font-medium">Última vez</th>
                </tr>
              </thead>
              <tbody>
                {is.map((p, i) => (
                  <tr key={`${p.phone ?? ""}-${i}`} className="border-b last:border-b-0">
                    <td className="px-4 py-3 [overflow-wrap:anywhere]">{p.name ?? "Sem nome"}</td>
                    <td className="px-4 py-3 font-mono text-[13px]">
                      {numeroDe(p.phone, p.soLid)}
                    </td>
                    <td className="px-4 py-3 text-right font-mono tabular-nums">
                      {numero(p.messages)}
                    </td>
                    <td className="px-4 py-3 text-right font-mono tabular-nums">
                      {numero(p.votes)}
                    </td>
                    <td className="px-4 py-3 font-mono text-[13px]">
                      {p.lastAt ? dataHora(p.lastAt, fuso) : ""}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            <ul className="sm:hidden" aria-label="Quem interagiu">
              {is.map((p, i) => (
                <li
                  key={`${p.phone ?? ""}-${i}`}
                  className="flex flex-col gap-1 border-b px-4 py-3 last:border-b-0"
                >
                  <span className="font-medium [overflow-wrap:anywhere]">
                    {p.name ?? "Sem nome"}
                  </span>
                  <span className="font-mono text-[13px] text-muted-foreground">
                    {numeroDe(p.phone, p.soLid)}
                  </span>
                  <span className="text-[13px] text-muted-foreground">
                    <span className="font-mono">{numero(p.messages)}</span> mensagens ·{" "}
                    <span className="font-mono">{numero(p.votes)}</span> votos
                    {p.lastAt && (
                      <>
                        {" "}
                        · última vez <span className="font-mono">{dataHora(p.lastAt, fuso)}</span>
                      </>
                    )}
                  </span>
                </li>
              ))}
            </ul>
          </CardWf>
        )}
      />
    </section>
  );
}
