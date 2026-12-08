import { useCallback, useEffect, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";

import {
  getWaGroup,
  lastWaGroupSync,
  listWaAccounts,
  listWaGroupEvents,
  listWaGroupParticipants,
  listWaGroups,
  requestWaGroupSync,
  type WaEventCursor,
  type WaGroupCursor,
  type WaParticipantCursor,
} from "@/lib/api";
import { useWorkspace } from "@/hooks/useWorkspace";

const CONSULTA_MS = 5_000;
const LIMITE_MS = 120_000;

// Trocar de página mantém a anterior na tela; de outro workspace, número, grupo ou busca, nunca.
const mesmaLista = (
  chave: readonly unknown[] | undefined,
  workspaceId: string | null,
  id: string,
  busca = "",
) => chave?.[1] === workspaceId && chave?.[2] === id && (chave?.[3] ?? "") === busca;

type Pilha<C> = { chave: unknown; cursores: (C | null)[] };
const daChave = <C>(p: Pilha<C>, chave: unknown): (C | null)[] =>
  Object.is(p.chave, chave) ? p.cursores : [null];

// Pilha de cursores: a página n abre com cursores[n] (a primeira, com null); Anterior volta ao cursor guardado, então
// o número da página continua valendo. Chave nova (outra busca) volta à página 1 já neste render: nenhum cursor de
// outra chave vai na consulta.
export function usePaginasCursor<C>(chave: unknown = null) {
  const [pilha, setPilha] = useState<Pilha<C>>({ chave, cursores: [null] });
  // Grava o recomeço: voltar à chave antiga (limpar a busca) não traz a pilha de antes.
  if (!Object.is(pilha.chave, chave)) setPilha({ chave, cursores: [null] });
  const cursores = daChave(pilha, chave);
  const page = cursores.length - 1;
  const proxima = useCallback(
    (c: C) => setPilha((p) => ({ chave, cursores: [...daChave(p, chave), c] })),
    [chave],
  );
  const anterior = useCallback(
    () =>
      setPilha((p) => {
        const cs = daChave(p, chave);
        return { chave, cursores: cs.length > 1 ? cs.slice(0, -1) : cs };
      }),
    [chave],
  );
  const reiniciar = useCallback(() => setPilha({ chave, cursores: [null] }), [chave]);
  return { page, cursor: cursores[page] ?? null, proxima, anterior, reiniciar };
}

// Números do workspace ativo (mesma chave da seção de WhatsApp em Canais) e quem pode sincronizar.
export function useWaNumbers() {
  const { active, role, loading: workspaceLoading } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["wa-accounts", workspaceId],
    queryFn: () => listWaAccounts(workspaceId!),
    enabled: Boolean(workspaceId),
    retry: false,
  });
  return {
    accounts: query.data ?? [],
    loading: workspaceLoading || query.isPending,
    error: query.error,
    retry: () => void query.refetch(),
    timeZone: active?.timezone ?? "America/Sao_Paulo",
    // Esconder Sincronizar de agent e viewer é só UX; quem barra é a RPC (42501).
    canSync: role === "admin" || role === "editor",
  };
}

// Grupos de um número, uma página por vez (cursor da página; null = a primeira), filtrados pela busca no banco.
export function useWaGroups(waAccountId: string, cursor: WaGroupCursor | null, busca = "") {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["wa-groups", workspaceId, waAccountId, busca, cursor],
    queryFn: () => listWaGroups(workspaceId!, waAccountId, cursor, busca),
    enabled: Boolean(workspaceId),
    placeholderData: (anterior, consulta) =>
      mesmaLista(consulta?.queryKey, workspaceId, waAccountId, busca) ? anterior : undefined,
    retry: false,
  });
  return {
    groups: query.data?.items ?? [],
    next: query.data?.next ?? null,
    loading: query.isPending,
    fetching: query.isFetching,
    error: query.error,
    retry: () => void query.refetch(),
  };
}

// Sincronizar: pede a fila e consulta o maior synced_at do número a cada 5 s até passar do clique (e do valor de
// antes, caso o relógio do navegador esteja atrasado). Os 2 min contam desde o clique num timer próprio, mesmo com a
// RPC ou a consulta pendentes: ao passar, para e recarrega do mesmo jeito. Cada clique é uma rodada; resposta que
// chega depois do fim da rodada (ou da saída da tela) é descartada. aoTerminar roda no fim (a lista volta à página 1).
export function useGroupSync(waAccountId: string, aoTerminar: () => void) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const [syncing, setSyncing] = useState(false);
  const [error, setError] = useState<unknown>(null);
  const timer = useRef<number | undefined>(undefined);
  const prazo = useRef<number | undefined>(undefined);
  const rodada = useRef(0);

  useEffect(
    () => () => {
      rodada.current += 1;
      window.clearTimeout(timer.current);
      window.clearTimeout(prazo.current);
    },
    [],
  );

  async function start() {
    if (!workspaceId || syncing) return;
    const minha = ++rodada.current;
    const ativa = () => rodada.current === minha;
    const encerrar = () => {
      rodada.current += 1;
      window.clearTimeout(timer.current);
      window.clearTimeout(prazo.current);
    };
    const fim = () => {
      if (!ativa()) return;
      encerrar();
      setSyncing(false);
      aoTerminar();
      // Grupos do número e também participantes e eventos: o drawer aberto relê o dado novo sem fechar.
      void queryClient.invalidateQueries({ queryKey: ["wa-groups", workspaceId, waAccountId] });
      void queryClient.invalidateQueries({ queryKey: ["wa-group", workspaceId] });
      void queryClient.invalidateQueries({ queryKey: ["wa-group-participants", workspaceId] });
      void queryClient.invalidateQueries({ queryKey: ["wa-group-events", workspaceId] });
    };

    setError(null);
    setSyncing(true);
    const clique = Date.now();
    let limite = clique;
    prazo.current = window.setTimeout(fim, LIMITE_MS);
    try {
      const antes = await lastWaGroupSync(workspaceId, waAccountId);
      if (antes) limite = Math.max(limite, Date.parse(antes));
      // false = já havia sincronização na fila: segue igual.
      await requestWaGroupSync(waAccountId);
    } catch (err) {
      if (!ativa()) return;
      encerrar();
      setSyncing(false);
      setError(err);
      return;
    }
    if (!ativa()) return;

    const consultar = async () => {
      if (!ativa()) return;
      const ultimo = await lastWaGroupSync(workspaceId, waAccountId).catch(() => null);
      if (!ativa()) return;
      if (ultimo && Date.parse(ultimo) > limite) return fim();
      timer.current = window.setTimeout(consultar, CONSULTA_MS);
    };
    timer.current = window.setTimeout(consultar, CONSULTA_MS);
  }

  return { syncing, error, start };
}

// O grupo aberto no drawer, lido pelo próprio id (não depende da página da lista).
export function useWaGroup(groupId: string) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["wa-group", workspaceId, groupId],
    queryFn: () => getWaGroup(workspaceId!, groupId),
    enabled: Boolean(workspaceId),
    retry: false,
  });
  return query.data ?? null;
}

export function useGroupParticipants(groupId: string, cursor: WaParticipantCursor | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["wa-group-participants", workspaceId, groupId, cursor],
    queryFn: () => listWaGroupParticipants(workspaceId!, groupId, cursor),
    enabled: Boolean(workspaceId),
    placeholderData: (anterior, consulta) =>
      mesmaLista(consulta?.queryKey, workspaceId, groupId) ? anterior : undefined,
    retry: false,
  });
  return {
    items: query.data?.items ?? [],
    next: query.data?.next ?? null,
    loading: query.isPending,
    fetching: query.isFetching,
    error: query.error,
    retry: () => void query.refetch(),
  };
}

export function useGroupEvents(groupId: string, cursor: WaEventCursor | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const query = useQuery({
    queryKey: ["wa-group-events", workspaceId, groupId, cursor],
    queryFn: () => listWaGroupEvents(workspaceId!, groupId, cursor),
    enabled: Boolean(workspaceId),
    placeholderData: (anterior, consulta) =>
      mesmaLista(consulta?.queryKey, workspaceId, groupId) ? anterior : undefined,
    retry: false,
  });
  return {
    items: query.data?.items ?? [],
    next: query.data?.next ?? null,
    loading: query.isPending,
    fetching: query.isFetching,
    error: query.error,
    retry: () => void query.refetch(),
  };
}
