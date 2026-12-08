// Grupos automáticos (03-FLUXO 7c, B19a): uma linha por grupo automático com status, grupos, pessoas, o grupo da vez
// e "Copiar link" (o link de entrada único). "Novo grupo automático" (admin e editor) abre o formulário; ao salvar, o
// detalhe. Todo papel lê.
import { useState } from "react";
import { Link, useNavigate } from "@tanstack/react-router";
import { Plus, Repeat, Smartphone } from "lucide-react";

import {
  BotaoPrincipal,
  CabecalhoPagina,
  CardWf,
  Destaque,
  EstadoErro,
  EstadoVazio,
  Etiqueta,
  ListaEsqueleto,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { BuscaGrupo, VazioBusca } from "@/components/groups/BuscaGrupo";
import { comparavel, useBuscaGrupo } from "@/components/groups/useBuscaGrupo";
import { CopiarLink } from "@/components/groups/CopiarLink";
import { FormularioRotacao } from "@/components/groups/FormularioRotacao";
import { statusRotacao } from "@/components/groups/rotulosRotacao";
import { usePodeConfigurarRotacao, useRotacoes } from "@/components/groups/useRotacoes";
import { useWaNumbers } from "@/hooks/useGroups";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, messageFor, type RotacaoItem } from "@/lib/api";

const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));
const numero = (n: number) => n.toLocaleString("pt-BR");

// Trocar de workspace remonta a tela: o formulário aberto não passa para o outro.
export function RotationsPage() {
  const { active } = useWorkspace();
  return <Lista key={active?.id ?? ""} />;
}

function Lista() {
  const lista = useRotacoes();
  const numeros = useWaNumbers();
  const pode = usePodeConfigurarRotacao();
  const navigate = useNavigate();
  const [criando, setCriando] = useState(false);
  const { termo, setTermo, busca, limpar } = useBuscaGrupo();

  const novo = (
    <BotaoPrincipal type="button" onClick={() => setCriando(true)}>
      <Plus className="size-4" strokeWidth={1.8} aria-hidden />
      Novo grupo automático
    </BotaoPrincipal>
  );

  let corpo;
  if (criando && pode) {
    const conectados = numeros.accounts.filter((a) => a.status === "connected");
    corpo = numeros.loading ? (
      <ListaEsqueleto linhas={3} rotulo="Carregando números" />
    ) : numeros.error ? (
      <EstadoErro texto={textoErro(numeros.error)} onTentar={numeros.retry} />
    ) : conectados.length === 0 ? (
      <EstadoVazio
        icone={Smartphone}
        texto="Conecte um número em Canais."
        acao={
          <BotaoPrincipal asChild>
            <Link to="/settings/channels">Ir para Canais</Link>
          </BotaoPrincipal>
        }
      />
    ) : (
      <FormularioRotacao
        numeros={numeros.accounts}
        onCancelar={() => setCriando(false)}
        onSalvo={(id) => void navigate({ to: "/groups/rotations/$id", params: { id } })}
      />
    );
  } else if (lista.isPending) {
    corpo = <ListaEsqueleto rotulo="Carregando grupos automáticos" />;
  } else if (lista.error) {
    corpo =
      lista.error instanceof ApiError && lista.error.code === "42501" ? (
        <SemPermissao texto={lista.error.message} />
      ) : (
        <EstadoErro texto={textoErro(lista.error)} onTentar={() => void lista.refetch()} />
      );
  } else if (lista.data.length === 0) {
    corpo = (
      <EstadoVazio
        icone={Repeat}
        texto="Nenhum grupo automático. Crie um link de entrada que leva sempre ao grupo da vez e abre o próximo quando ele enche."
        acao={pode && novo}
      />
    );
  } else {
    // wa_rotation_list vem inteira (sem página): a busca filtra aqui, sem acento e sem maiúscula.
    const alvo = comparavel(busca);
    const visiveis = alvo
      ? lista.data.filter((r) => comparavel(r.nome).includes(alvo))
      : lista.data;
    corpo = (
      <>
        <BuscaGrupo valor={termo} onMudar={setTermo} />
        {visiveis.length === 0 ? (
          <VazioBusca onLimpar={limpar} />
        ) : (
          <CardWf className="overflow-hidden" aria-busy={lista.isFetching || undefined}>
            <ul aria-label="Grupos automáticos">
              {visiveis.map((r) => (
                <Linha key={r.id} r={r} />
              ))}
            </ul>
          </CardWf>
        )}
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1020px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Grupos VIP"
        titulo={
          <>
            Grupos <Destaque>automáticos</Destaque>
          </>
        }
        apoio="Um link de entrada único que leva sempre ao grupo da vez; quando ele enche, o próximo é criado."
        acao={
          pode &&
          !criando &&
          !lista.isPending &&
          !lista.error &&
          (lista.data?.length ?? 0) > 0 &&
          novo
        }
      />
      {corpo}
    </div>
  );
}

function Linha({ r }: { r: RotacaoItem }) {
  const st = statusRotacao(r.status);
  return (
    <li className="flex flex-wrap items-center gap-x-3 gap-y-2 border-b pr-5 last:border-b-0 hover:bg-primary/[0.03]">
      <Link
        to="/groups/rotations/$id"
        params={{ id: r.id }}
        className={cn("flex min-w-0 flex-[1_1_320px] flex-col gap-1.5 px-5 py-4", foco)}
      >
        <span className="flex flex-wrap items-center gap-x-3 gap-y-1">
          <span className="font-semibold [overflow-wrap:anywhere]">{r.nome}</span>
          <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>
        </span>
        <span className="flex flex-wrap gap-x-4 gap-y-1 text-xs text-subtle">
          <span>
            <span className="font-mono tabular-nums">{numero(r.grupos)}</span>{" "}
            {r.grupos === 1 ? "grupo" : "grupos"}
          </span>
          <span>
            <span className="font-mono tabular-nums">{numero(r.pessoas)}</span>{" "}
            {r.pessoas === 1 ? "pessoa" : "pessoas"}
          </span>
          {r.grupoDaVez !== null && (
            <span>
              Grupo da vez: <span className="font-mono tabular-nums">{r.grupoDaVez}</span>
            </span>
          )}
        </span>
      </Link>
      <span className="pb-4 pl-5 sm:pb-0 sm:pl-0">
        <CopiarLink rotationId={r.id} nome={r.nome} />
      </span>
    </li>
  );
}
