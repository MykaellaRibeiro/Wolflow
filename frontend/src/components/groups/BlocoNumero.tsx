import { useState } from "react";
import { RefreshCw, UsersRound } from "lucide-react";

import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  BotaoPrincipal,
  CardWf,
  EstadoErro,
  Etiqueta,
  ListaEsqueleto,
  MensagemErro,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import {
  STATUS_NUMERO,
  dataHora,
  perfilAlemDoTelefone,
  telefone,
} from "@/components/whatsapp/rotulos";
import { VazioBusca } from "@/components/groups/BuscaGrupo";
import { GrupoDrawer } from "@/components/groups/GrupoDrawer";
import { Paginacao } from "@/components/groups/Paginacao";
import { useGroupSync, usePaginasCursor, useWaGroups } from "@/hooks/useGroups";
import { ApiError, messageFor, type WaAccount, type WaGroup, type WaGroupCursor } from "@/lib/api";

const textoErro = (error: unknown) =>
  error instanceof ApiError ? error.message : messageFor(null);

// Um bloco por número: cabeçalho com o número e o Sincronizar, a tabela de grupos (30 por página) e o drawer.
export function BlocoNumero({
  conta,
  timeZone,
  canSync,
  busca,
  onLimparBusca,
}: {
  conta: WaAccount;
  timeZone: string;
  canSync: boolean;
  busca: string;
  onLimparBusca: () => void;
}) {
  // Busca nova volta à página 1 sem cursor da anterior (a busca é a chave da pilha).
  const pag = usePaginasCursor<WaGroupCursor>(busca);
  const lista = useWaGroups(conta.id, pag.cursor, busca);
  const sync = useGroupSync(conta.id, pag.reiniciar);
  const [aberto, setAberto] = useState<WaGroup | null>(null);
  const st = STATUS_NUMERO[conta.status] ?? { rotulo: "Situação desconhecida", tom: "neutro" };
  const nome = conta.phone ? telefone(conta.phone) : (conta.profile_name ?? "Número sem telefone");
  const vazio = !lista.loading && !lista.error && pag.page === 0 && lista.groups.length === 0;
  const semGrupos = vazio && busca === "";

  const sincronizar = canSync && (
    <BotaoPrincipal carregando={sync.syncing} onClick={() => void sync.start()}>
      {!sync.syncing && <RefreshCw className="size-4" strokeWidth={1.6} aria-hidden />}
      Sincronizar
    </BotaoPrincipal>
  );

  let corpo;
  if (lista.loading) {
    corpo = <ListaEsqueleto rotulo={`Carregando grupos de ${nome}`} />;
  } else if (lista.error) {
    corpo =
      lista.error instanceof ApiError && lista.error.code === "42501" ? (
        <SemPermissao texto={textoErro(lista.error)} />
      ) : (
        <EstadoErro texto={textoErro(lista.error)} onTentar={lista.retry} />
      );
  } else if (vazio && !semGrupos) {
    corpo = <VazioBusca onLimpar={onLimparBusca} />;
  } else if (semGrupos) {
    corpo = (
      <CardWf className="flex flex-col items-center gap-4 rounded-panel px-6 py-10 text-center">
        <span className="grid size-12 place-items-center rounded-xl bg-lavender text-primary">
          <UsersRound className="size-[22px]" strokeWidth={1.5} aria-hidden />
        </span>
        <p className="text-[15px]">Nenhum grupo. Sincronize.</p>
        {/* agent e viewer não têm o botão: a nota diz quem pode. */}
        {sincronizar || (
          <span className="text-[13px] text-subtle">
            Só administradores e editores podem sincronizar.
          </span>
        )}
      </CardWf>
    );
  } else {
    corpo = (
      <>
        <CardWf className="overflow-hidden" aria-busy={lista.fetching || undefined}>
          <Table className="table-fixed">
            <TableHeader>
              <TableRow className="hover:bg-transparent">
                <TableHead className="h-10 px-4">Grupo</TableHead>
                <TableHead className="h-10 w-[128px] px-4 text-right sm:w-[140px]">
                  Participantes
                </TableHead>
                <TableHead className="hidden h-10 w-[176px] px-4 sm:table-cell">
                  Última sincronização
                </TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {lista.groups.map((g) => (
                <TableRow key={g.id}>
                  <TableCell className="px-4 py-3">
                    <button
                      type="button"
                      onClick={() => setAberto(g)}
                      className={cn(
                        "block max-w-full break-words rounded-sm text-left font-medium hover:text-primary",
                        foco,
                      )}
                    >
                      {g.subject ?? "Grupo sem nome"}
                    </button>
                    {/* No celular a coluna da sincronização some; a data vai para baixo do nome. */}
                    <span className="mt-0.5 block font-mono text-xs text-subtle sm:hidden">
                      {g.synced_at ? dataHora(g.synced_at, timeZone) : "Nunca sincronizado"}
                    </span>
                  </TableCell>
                  <TableCell className="px-4 py-3 text-right font-mono text-[13px] tabular-nums">
                    {g.size === null ? (
                      <span className="text-subtle">sem dado</span>
                    ) : (
                      g.size.toLocaleString("pt-BR")
                    )}
                  </TableCell>
                  <TableCell className="hidden px-4 py-3 font-mono text-[13px] text-muted-foreground sm:table-cell">
                    {g.synced_at ? (
                      <time dateTime={g.synced_at}>{dataHora(g.synced_at, timeZone)}</time>
                    ) : (
                      "Nunca"
                    )}
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        </CardWf>
        <Paginacao
          rotulo={`Páginas de grupos de ${nome}`}
          page={pag.page}
          hasMore={lista.next !== null}
          fetching={lista.fetching}
          onPage={(p) => (p > pag.page ? lista.next && pag.proxima(lista.next) : pag.anterior())}
        />
      </>
    );
  }

  return (
    <section aria-labelledby={`numero-${conta.id}`} className="flex flex-col gap-3">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex min-w-0 flex-wrap items-center gap-2.5">
          <h2 id={`numero-${conta.id}`} className="font-mono text-[15px] font-medium">
            {nome}
          </h2>
          {conta.phone && perfilAlemDoTelefone(conta) && (
            <span className="truncate text-sm text-muted-foreground">
              {perfilAlemDoTelefone(conta)}
            </span>
          )}
          <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>
        </div>
        {!semGrupos && sincronizar}
      </div>
      {sync.error != null && <MensagemErro alerta>{textoErro(sync.error)}</MensagemErro>}
      {corpo}
      {aberto && <GrupoDrawer grupo={aberto} timeZone={timeZone} onClose={() => setAberto(null)} />}
    </section>
  );
}
