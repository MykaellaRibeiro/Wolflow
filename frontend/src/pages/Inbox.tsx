// Caixa de entrada · kanban (docs/design/CaixaEntrada.tsx). Colunas por aba do inbox_counters, cards do
// conversations_list, pastas por fluxo e por post. Sem conta do Instagram, mostra o passo a passo.
import { useState, type ReactNode } from "react";
import { Link } from "@tanstack/react-router";
import { Inbox } from "lucide-react";

import { ConecteInstagram } from "@/components/channels/ConecteInstagram";
import { Kanban, KanbanEsqueleto } from "@/components/inbox/ColunaKanban";
import { FiltrosCaixa } from "@/components/inbox/FiltrosCaixa";
import { PastasCaixa, type Pasta } from "@/components/inbox/PastasCaixa";
import {
  BotaoPrincipal,
  CabecalhoPagina,
  Destaque,
  EstadoErro,
  EstadoVazio,
  SemPermissao,
} from "@/components/wolflow/base";
import { useIgAccounts } from "@/hooks/useIgAccounts";
import {
  useDebounced,
  useInboxCounters,
  usePostFolderMedia,
  type InboxFilters,
} from "@/hooks/useInbox";
import { useInboxRealtime } from "@/hooks/useInboxRealtime";
import { ApiError, messageFor } from "@/lib/api";

export function InboxPage() {
  useInboxRealtime();
  const { accounts, loading: loadingContas, error: erroContas, reload } = useIgAccounts();
  const [contaEscolhida, setContaEscolhida] = useState<string | null>(null);
  const [pasta, setPasta] = useState<Pasta>(null);
  const [tagIds, setTagIds] = useState<string[]>([]);
  const [busca, setBusca] = useState("");
  const buscaFinal = useDebounced(busca.trim(), 300);

  // Conta que saiu do workspace deixa de filtrar.
  const contaId = accounts.some((a) => a.id === contaEscolhida) ? contaEscolhida : null;
  const semConta = !loadingContas && !erroContas && accounts.length === 0;
  const { counters, loading, error, retry } = useInboxCounters(contaId);

  const contasDosPosts = contaId ? [contaId] : accounts.map((a) => a.id);
  const midias = usePostFolderMedia(
    semConta ? [] : contasDosPosts,
    counters?.post_folders.map((p) => p.media_id) ?? [],
  );

  const filters: InboxFilters = {
    accountId: contaId,
    flowId: pasta?.tipo === "fluxo" ? pasta.id : null,
    mediaId: pasta?.tipo === "post" ? pasta.id : null,
    tagIds,
    search: buscaFinal,
  };
  const filtrando = Boolean(contaId || pasta || tagIds.length || buscaFinal);
  const totalGeral = counters
    ? Object.values(counters.tabs).reduce((soma, t) => soma + t.total, 0)
    : 0;

  let corpo: ReactNode;
  let comFiltros = false;
  if (loadingContas) {
    corpo = <KanbanEsqueleto />;
  } else if (erroContas) {
    corpo = (
      <Bloco>
        <EstadoErro
          texto={erroContas instanceof ApiError ? erroContas.message : messageFor(null)}
          onTentar={reload}
        />
      </Bloco>
    );
  } else if (semConta) {
    corpo = (
      <Bloco>
        <ConecteInstagram />
      </Bloco>
    );
  } else if (loading) {
    corpo = <KanbanEsqueleto />;
  } else if (error || !counters) {
    const code = error instanceof ApiError ? error.code : null;
    corpo = (
      <Bloco>
        {/* 42501 e P0002: o texto vem do api.ts (frase do contrato ou o padrão do código). */}
        {error instanceof ApiError && (code === "42501" || code === "P0002") ? (
          <SemPermissao texto={error.message} />
        ) : (
          <EstadoErro
            texto="Não conseguimos carregar as conversas. Tente de novo."
            onTentar={retry}
          />
        )}
      </Bloco>
    );
  } else if (totalGeral === 0 && !filtrando) {
    corpo = (
      <Bloco>
        <EstadoVazio
          icone={Inbox}
          texto="Nenhuma conversa nesta aba."
          acao={
            <BotaoPrincipal asChild>
              <Link to="/flows">Ver fluxos</Link>
            </BotaoPrincipal>
          }
        />
      </Bloco>
    );
  } else {
    comFiltros = true;
    corpo = (
      <div className="flex min-h-0 flex-1">
        <PastasCaixa counters={counters} pasta={pasta} onPasta={setPasta} midias={midias} />
        <Kanban counters={counters} filters={filters} filtrando={filtrando} />
      </div>
    );
  }

  return (
    // A página ocupa a área toda do <main> (sem o padding dele): as colunas rolam por dentro.
    <div className="-m-[clamp(20px,4vw,40px)] flex h-[calc(100dvh-52px)] min-h-0 flex-col">
      <div className="flex flex-col gap-4 border-b px-[clamp(16px,3vw,32px)] pb-4 pt-5">
        <CabecalhoPagina
          rotulo="Atendimento"
          titulo={
            <>
              Caixa de <Destaque>entrada</Destaque>
            </>
          }
        />
        {comFiltros && (
          <FiltrosCaixa
            contas={accounts}
            contaId={contaId}
            onConta={(id) => {
              setContaEscolhida(id);
              setPasta(null);
            }}
            tagIds={tagIds}
            onTags={setTagIds}
            busca={busca}
            onBusca={setBusca}
          />
        )}
      </div>
      {corpo}
    </div>
  );
}

function Bloco({ children }: { children: ReactNode }) {
  return (
    <div className="relative min-h-0 flex-1 overflow-y-auto p-[clamp(16px,3vw,24px)]">
      {children}
    </div>
  );
}
