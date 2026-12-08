import { useCallback, useRef, useState } from "react";
import { useQuery, useQueryClient, type QueryClient } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  moveConversation,
  type ConversationItem,
  type ConversationPage,
  type InboxTab,
  type MoveAction,
} from "@/lib/api";

// Mover conversa entre colunas do kanban. Na lista, o card vai para a coluna do tab do item (B3.16). Ao
// mover e no UPDATE do Realtime (a linha não traz tab), a coluna sai dos campos da conversa com a mesma
// regra do conversation_tab do backend, sem reler a conversa. Até a releitura das colunas chegar, o card
// fica em "movidos" (por conversa: coluna e card); depois sai de lá e vale a lista do servidor.

export const NOME_COLUNA: Record<InboxTab, string> = {
  awaiting_lead: "Novos",
  lead_replied: "Responderam",
  in_service: "Em atendimento",
  resolved: "Resolvidos",
};

type CamposColuna = {
  status?: string | null;
  automation_paused?: boolean | null;
  assigned_to?: string | null;
  lead_engaged_at?: string | null;
};

/** 1. closed: Resolvidos · 2. pausada ou atribuída: Em atendimento · 3. lead_engaged_at: Responderam · 4. Novos. */
export function colunaDa(c: CamposColuna): InboxTab {
  if (c.status === "closed") return "resolved";
  if (c.automation_paused || c.assigned_to) return "in_service";
  if (c.lead_engaged_at) return "lead_replied";
  return "awaiting_lead";
}

/** Novos e Responderam não trocam entre si: Responderam muda sozinho quando a pessoa responde. */
export const proibido = (de: InboxTab, para: InboxTab) =>
  (de === "awaiting_lead" && para === "lead_replied") ||
  (de === "lead_replied" && para === "awaiting_lead");

/** Destinos do menu "Mover para": todas as outras colunas, menos a proibida. */
export const destinos = (de: InboxTab): InboxTab[] =>
  (["awaiting_lead", "lead_replied", "in_service", "resolved"] as InboxTab[]).filter(
    (t) => t !== de && !proibido(de, t),
  );

function acaoDe(de: InboxTab, para: InboxTab): MoveAction {
  if (para === "resolved") return { rpc: "resolve", value: true };
  if (de === "resolved") return { rpc: "resolve", value: false };
  return { rpc: "pause", value: para === "in_service" };
}

export const AVISO_PROIBIDO =
  "Responderam muda sozinho quando a pessoa responde ou toca num botão de resposta.";
const AVISO_FALSE =
  "Essa conversa já estava nesse estado ou recebeu uma mensagem agora e continua aberta.";
const AVISO_ATRIBUIDA = "Esta conversa está atribuída a alguém e continua em atendimento.";
const MOVER_FALHOU = "Não foi possível concluir. Tente de novo em instantes.";

export type Movido = { tab: InboxTab; item: ConversationItem; pendente: boolean };
type Movidos = Record<string, Movido>;
const chaveMovidos = (workspaceId: string | null) => ["kanban-movidos", workspaceId] as const;

/** Cards movidos ainda sem a releitura das colunas (fora do prefixo "inbox": a invalidação não apaga). */
export function useMovidos(): Movidos {
  const { active } = useWorkspace();
  const { data } = useQuery({
    queryKey: chaveMovidos(active?.id ?? null),
    queryFn: () => ({}) as Movidos,
    initialData: {} as Movidos,
    staleTime: Infinity,
  });
  return data;
}

function marcar(qc: QueryClient, ws: string, id: string, m: Movido | null) {
  qc.setQueryData<Movidos>(chaveMovidos(ws), (old = {}) => {
    const novo = { ...old };
    if (m) novo[id] = m;
    else delete novo[id];
    return novo;
  });
}

/** Relê colunas e contadores; quando chegam, o card sai de "movidos" (se ninguém o moveu de novo). */
async function reler(qc: QueryClient, ws: string, id: string, m: Movido) {
  await qc.invalidateQueries({ queryKey: ["inbox", ws] });
  const atual = qc.getQueryData<Movidos>(chaveMovidos(ws))?.[id];
  if (atual === m) marcar(qc, ws, id, null);
}

/** Card de uma conversa em qualquer coluna já carregada. */
function acharCard(qc: QueryClient, ws: string, id: string): ConversationItem | undefined {
  for (const [, data] of qc.getQueriesData<{ pages: ConversationPage[] }>({
    queryKey: ["inbox", ws, "list"],
  })) {
    for (const page of data?.pages ?? []) {
      const achado = page.items.find((i) => i.id === id);
      if (achado) return achado;
    }
  }
  return undefined;
}

/** UPDATE de conversations pelo Realtime: o card vai para a coluna da linha nova, sem esperar a lista. */
export function moverPeloRealtime(
  qc: QueryClient,
  ws: string,
  row: CamposColuna & { id?: string },
) {
  if (!row.id || row.status === undefined) return;
  const card =
    qc.getQueryData<Movidos>(chaveMovidos(ws))?.[row.id]?.item ?? acharCard(qc, ws, row.id);
  if (!card) return;
  const m: Movido = {
    tab: colunaDa(row),
    item: {
      ...card,
      status: row.status ?? card.status,
      automation_paused: Boolean(row.automation_paused),
      assigned_to: row.assigned_to ?? null,
      lead_engaged_at: row.lead_engaged_at ?? null,
    },
    pendente: false,
  };
  marcar(qc, ws, row.id, m);
  void reler(qc, ws, row.id, m);
}

const nomeAnuncio = (c: ConversationItem) =>
  c.username ? `@${c.username}` : c.contact_name?.trim() || "o contato";

export function useMoverConversa() {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  const qc = useQueryClient();
  const [aviso, setAviso] = useState<{ texto: string; erro: boolean } | null>(null);
  const [anuncio, setAnuncio] = useState("");
  const ocupados = useRef(new Set<string>());

  const mover = useCallback(
    async (item: ConversationItem, de: InboxTab, para: InboxTab) => {
      if (!ws || de === para || ocupados.current.has(item.id)) return;
      if (proibido(de, para)) {
        setAviso({ texto: AVISO_PROIBIDO, erro: false });
        return;
      }
      ocupados.current.add(item.id);
      setAviso(null);
      const acao = acaoDe(de, para);
      // O item já traz os campos da coluna: a coluna nova sai deles com a mudança aplicada (reabrir vai
      // para Em atendimento, Responderam ou Novos; voltar à automação atribuída fica em Em atendimento).
      const novo: ConversationItem =
        acao.rpc === "resolve"
          ? { ...item, status: acao.value ? "closed" : "open" }
          : { ...item, automation_paused: acao.value };
      const final = colunaDa(novo);
      let m: Movido = { tab: final, item: novo, pendente: true };
      marcar(qc, ws, item.id, m);
      try {
        const mudou = await moveConversation(item.id, acao);
        // false: nada mudou no banco; o card fica com os campos de antes (o Realtime corrige, se for o caso).
        m = mudou
          ? { tab: final, item: novo, pendente: false }
          : { tab: colunaDa(item), item, pendente: false };
        marcar(qc, ws, item.id, m);
        if (!mudou) setAviso({ texto: AVISO_FALSE, erro: false });
        else if (acao.rpc === "pause" && !acao.value && item.assigned_to) {
          setAviso({ texto: AVISO_ATRIBUIDA, erro: false });
        }
        if (mudou)
          setAnuncio(`Conversa com ${nomeAnuncio(item)} movida para ${NOME_COLUNA[final]}`);
      } catch (e) {
        // Erro: o card volta para a coluna dos próprios campos, como estavam antes de soltar.
        m = { tab: colunaDa(item), item, pendente: false };
        marcar(qc, ws, item.id, m);
        setAviso({ texto: e instanceof ApiError ? e.message : MOVER_FALHOU, erro: true });
      } finally {
        ocupados.current.delete(item.id);
        void reler(qc, ws, item.id, m);
      }
    },
    [ws, qc],
  );

  return {
    mover,
    aviso,
    fecharAviso: () => setAviso(null),
    avisar: (texto: string) => setAviso({ texto, erro: false }),
    anuncio,
  };
}
