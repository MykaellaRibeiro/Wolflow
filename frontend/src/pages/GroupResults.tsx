// Resultados dos grupos (B17a, 03-FLUXO 7b): filtro de período (até 92 dias, padrão os últimos 30, no fuso do workspace)
// e de grupo; o resumo para todo papel; as 2 listas só com um grupo escolhido e só para admin e editor (é só UX: a RPC
// decide). Cada parte tem os próprios estados: o erro de uma não derruba as
// outras. Trocar de workspace remonta a tela (o filtro de grupo não vale em outro workspace). B22b: "Link para o
// cliente" no cabeçalho (admin e editor) e a lista dos links no fim (todo papel).
import { useId, useState } from "react";

import { LinkCliente } from "@/components/groups/LinkCliente";
import { LinksCliente } from "@/components/groups/LinksCliente";
import { ResultadosCartoes } from "@/components/groups/ResultadosCartoes";
import { ListaInteracoes, ListaMovimentos, SO_ADMIN } from "@/components/groups/ResultadosListas";
import {
  hojeNoFuso,
  somarDias,
  useGruposDoWorkspace,
  usePodeVerNomes,
  type FiltroResultados,
} from "@/components/groups/useResultados";
import { CabecalhoPagina, CardWf, Destaque, MensagemErro, campo } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, messageFor } from "@/lib/api";

// Recado da B17a (Manywolf docs/recados-front.md:243 e :269): período de 1 a 92 dias. Período fora disso não vai ao banco.
const MAX_DIAS = 92;
const PERIODO_INVALIDO = "Escolha um período de 1 a 92 dias.";
const diasNoPeriodo = (de: string, ate: string) =>
  Math.round((Date.parse(`${ate}T00:00:00Z`) - Date.parse(`${de}T00:00:00Z`)) / 86_400_000) + 1;

const NOTAS = [
  "Cliques em links não aparecem aqui: o link é o mesmo para todo o grupo.",
  "Entradas e saídas são registradas na sincronização dos grupos, alguns minutos depois.",
  "Tempo médio: só de quem entrou e saiu no período; quem já estava no grupo antes do início não entra na conta.",
];

export function GroupResultsPage() {
  const { active } = useWorkspace();
  if (!active) return null;
  return <Resultados key={active.id} fuso={active.timezone} />;
}

function Resultados({ fuso }: { fuso: string }) {
  const hoje = hojeNoFuso(fuso);
  const [filtro, setFiltro] = useState<FiltroResultados>({
    de: somarDias(hoje, -29),
    ate: hoje,
    grupoId: null,
  });
  const pode = usePodeVerNomes();
  const grupos = useGruposDoWorkspace();
  const ids = { de: useId(), ate: useId(), grupo: useId(), erro: useId() };
  const dias = diasNoPeriodo(filtro.de, filtro.ate);
  const periodoOk = dias >= 1 && dias <= MAX_DIAS;

  let listas;
  if (!periodoOk) {
    listas = null;
  } else if (!filtro.grupoId) {
    listas = (
      <CardWf className="p-5 text-sm text-muted-foreground">
        Escolha um grupo no filtro para ver quem entrou, saiu e interagiu.
      </CardWf>
    );
  } else if (!pode) {
    listas = <CardWf className="p-5 text-sm text-muted-foreground">{SO_ADMIN}</CardWf>;
  } else {
    listas = (
      <>
        <ListaMovimentos filtro={filtro} />
        <ListaInteracoes filtro={filtro} />
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1100px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Grupos VIP"
        titulo={
          <>
            Resultados dos <Destaque>grupos</Destaque>
          </>
        }
        apoio="Entradas, saídas e participação nos grupos de WhatsApp, no fuso do workspace."
        acao={pode && <LinkCliente de={filtro.de} ate={filtro.ate} fuso={fuso} />}
      />

      <CardWf
        role="search"
        aria-label="Filtros dos resultados"
        className="flex flex-wrap items-end gap-4 p-4"
      >
        <div className="flex flex-col gap-1.5">
          <label htmlFor={ids.de} className="text-[13px] font-medium">
            De
          </label>
          <input
            id={ids.de}
            type="date"
            value={filtro.de}
            min={somarDias(filtro.ate, -(MAX_DIAS - 1))}
            max={filtro.ate}
            aria-invalid={!periodoOk || undefined}
            aria-describedby={periodoOk ? undefined : ids.erro}
            onChange={(e) => e.target.value && setFiltro((f) => ({ ...f, de: e.target.value }))}
            className={cn(campo, "w-[160px] border px-3 font-mono text-sm")}
          />
        </div>
        <div className="flex flex-col gap-1.5">
          <label htmlFor={ids.ate} className="text-[13px] font-medium">
            Até
          </label>
          <input
            id={ids.ate}
            type="date"
            value={filtro.ate}
            min={filtro.de}
            max={hoje}
            aria-invalid={!periodoOk || undefined}
            aria-describedby={periodoOk ? undefined : ids.erro}
            onChange={(e) => e.target.value && setFiltro((f) => ({ ...f, ate: e.target.value }))}
            className={cn(campo, "w-[160px] border px-3 font-mono text-sm")}
          />
        </div>
        <div className="flex min-w-0 flex-[1_1_220px] flex-col gap-1.5">
          <label htmlFor={ids.grupo} className="text-[13px] font-medium">
            Grupo
          </label>
          <select
            id={ids.grupo}
            value={filtro.grupoId ?? ""}
            disabled={grupos.isPending}
            onChange={(e) => setFiltro((f) => ({ ...f, grupoId: e.target.value || null }))}
            className={cn(campo, "w-full border px-3 text-sm")}
          >
            <option value="">{grupos.isPending ? "Carregando grupos" : "Todos os grupos"}</option>
            {(grupos.data ?? []).map((g) => (
              <option key={g.id} value={g.id}>
                {g.subject ?? "Grupo sem nome"}
              </option>
            ))}
          </select>
        </div>
        {periodoOk ? (
          <p className="basis-full text-xs text-subtle">Período de até 92 dias.</p>
        ) : (
          <div className="basis-full">
            <MensagemErro id={ids.erro} alerta>
              {PERIODO_INVALIDO}
            </MensagemErro>
          </div>
        )}
        {grupos.error && (
          <div className="basis-full">
            <MensagemErro alerta>
              {grupos.error instanceof ApiError ? grupos.error.message : messageFor(null)}
            </MensagemErro>
          </div>
        )}
      </CardWf>

      {periodoOk && <ResultadosCartoes filtro={filtro} />}

      <ul
        className="flex flex-col gap-1 text-xs text-subtle"
        aria-label="Como os números são contados"
      >
        {NOTAS.map((n) => (
          <li key={n}>{n}</li>
        ))}
      </ul>

      {listas}

      {/* B22b: os links para o cliente, todo papel; desligar só admin e editor. */}
      <LinksCliente fuso={fuso} pode={pode} />
    </div>
  );
}
