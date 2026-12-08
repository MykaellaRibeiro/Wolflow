import {
  createContext,
  createElement,
  useContext,
  useEffect,
  useRef,
  useState,
  type ReactNode,
} from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";

import {
  fecharCanaisRealtime,
  listEmpresas,
  listMyMemberships,
  listWorkspacesByIds,
  workspaceEnter,
  type EmpresaDaLista,
  type Workspace,
} from "@/lib/api";

export type Role = "admin" | "editor" | "agent" | "viewer";

export type MyWorkspace = Workspace & { role: string };

export const ROLE_LABELS: Record<Role, string> = {
  admin: "Administrador",
  editor: "Editor",
  agent: "Atendente",
  viewer: "Leitor",
};

export function roleLabel(role: string): string {
  return ROLE_LABELS[role as Role] ?? role;
}

// Rótulo da empresa no seletor (B38, recados-front.md:871-872): "DONO" e "EQUIPE WOLF" como vêm; o papel do membro
// comum como "Admin", "Editor", "Atendente" e "Leitor".
const ROTULO_PAPEL: Record<string, string> = {
  admin: "Admin",
  editor: "Editor",
  agent: "Atendente",
  viewer: "Leitor",
};
export const rotuloEmpresa = (label: string) => ROTULO_PAPEL[label] ?? label;

type WorkspaceState = {
  /** As empresas em que a pessoa é membro (com o fuso e o papel). */
  workspaces: MyWorkspace[];
  /** A lista do seletor (workspaces_list, ativas): a equipe vê todas. */
  empresas: EmpresaDaLista[];
  /** Equipe Wolf verificada. */
  equipe: boolean;
  active: MyWorkspace | null;
  role: string | null;
  /** Equipe entra antes (workspace_enter) quando ainda não é membro; troca limpa o cache das telas. */
  switchTo: (id: string) => Promise<void>;
  /** Relê a lista e as participações (depois de criar ou restaurar). */
  recarregar: () => Promise<void>;
  loading: boolean;
  error: Error | null;
  retry: () => void;
};

const STORAGE_KEY = "wolflow:workspace-ativo";
// O que a troca de empresa não apaga do cache: quem é a pessoa e as listas do seletor.
const MANTER = new Set(["meus-workspaces", "empresas", "empresas-arquivadas", "equipe-wolf"]);

function readStored(): string | null {
  try {
    return window.localStorage.getItem(STORAGE_KEY);
  } catch {
    return null;
  }
}

function writeStored(id: string) {
  try {
    window.localStorage.setItem(STORAGE_KEY, id);
  } catch {
    // Sem armazenamento (aba privada, bloqueio): a troca vale só nesta página.
  }
}

async function loadMyWorkspaces(userId: string): Promise<MyWorkspace[]> {
  const memberships = await listMyMemberships(userId);
  if (memberships.length === 0) return [];
  const roles = new Map(memberships.map((m) => [m.workspace_id, m.role]));
  const workspaces = await listWorkspacesByIds([...roles.keys()]);
  return workspaces
    .map((w) => ({ ...w, role: roles.get(w.id) ?? "viewer" }))
    .sort((a, b) => a.name.localeCompare(b.name, "pt-BR"));
}

const WorkspaceContext = createContext<WorkspaceState | null>(null);

// Lê as empresas só com o usuário da sessão carregada (userId nulo = não dispara leitura). A empresa aberta é a última
// escolhida (localStorage, só o id) se ainda estiver na lista de ativas; senão, a primeira da lista. A equipe que
// ainda não é membro dela entra (workspace_enter) antes de abrir.
export function WorkspaceProvider({
  userId,
  equipe = false,
  children,
}: {
  userId: string | null;
  equipe?: boolean;
  children: ReactNode;
}) {
  const queryClient = useQueryClient();
  const membros = useQuery({
    queryKey: ["meus-workspaces", userId],
    queryFn: () => loadMyWorkspaces(userId!),
    enabled: Boolean(userId),
    retry: false,
  });
  const lista = useQuery({
    queryKey: ["empresas", userId],
    queryFn: () => listEmpresas(false),
    enabled: Boolean(userId),
    retry: false,
  });
  const [chosenId, setChosenId] = useState<string | null>(() =>
    typeof window === "undefined" ? null : readStored(),
  );
  const [erroEntrar, setErroEntrar] = useState<Error | null>(null);
  const entrando = useRef<string | null>(null);

  const workspaces = membros.data ?? [];
  const empresas = lista.data ?? [];
  const alvo = empresas.find((e) => e.id === chosenId) ?? empresas[0] ?? null;
  const active = (alvo && workspaces.find((w) => w.id === alvo.id)) ?? null;
  // A equipe abrindo uma empresa de que ainda não é membro: entra primeiro.
  const precisaEntrar = equipe && alvo !== null && membros.isSuccess && !active;

  useEffect(() => {
    if (!precisaEntrar || !alvo || erroEntrar || entrando.current === alvo.id) return;
    entrando.current = alvo.id;
    workspaceEnter(alvo.id)
      .then(() => membros.refetch())
      .catch((e: Error) => setErroEntrar(e))
      .finally(() => {
        entrando.current = null;
      });
  }, [precisaEntrar, alvo, erroEntrar, membros]);

  async function switchTo(id: string) {
    // As participações mais novas do cache (criar e restaurar releem antes de trocar).
    const atuais =
      queryClient.getQueryData<MyWorkspace[]>(["meus-workspaces", userId]) ?? workspaces;
    if (!atuais.some((w) => w.id === id)) {
      await workspaceEnter(id);
      await membros.refetch();
    }
    // Nenhum dado da empresa anterior fica: antes da troca, o cache das telas sai e os canais de Realtime fecham.
    const dasTelas = (q: { queryKey: readonly unknown[] }) => !MANTER.has(String(q.queryKey[0]));
    await queryClient.cancelQueries({ predicate: dasTelas });
    queryClient.removeQueries({ predicate: dasTelas });
    await fecharCanaisRealtime();
    setErroEntrar(null);
    setChosenId(id);
    writeStored(id);
  }

  const value: WorkspaceState = {
    workspaces,
    empresas,
    equipe,
    active,
    role: active?.role ?? null,
    switchTo,
    recarregar: async () => {
      await Promise.all([lista.refetch(), membros.refetch()]);
    },
    loading:
      !userId || membros.isPending || lista.isPending || (precisaEntrar && erroEntrar === null),
    error: membros.error ?? lista.error ?? erroEntrar,
    retry: () => {
      setErroEntrar(null);
      void membros.refetch();
      void lista.refetch();
    },
  };

  return createElement(WorkspaceContext.Provider, { value }, children);
}

export function useWorkspace(): WorkspaceState {
  const state = useContext(WorkspaceContext);
  if (!state) throw new Error("useWorkspace precisa estar dentro do WorkspaceProvider.");
  return state;
}
