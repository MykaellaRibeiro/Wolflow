// Laço do /commit da mw-contact-import, conforme o contrato do backend: chamar de novo com o mesmo import_id
// continua de onde parou, uma chamada de cada vez, até 200 por importação. O laço vive fora do componente (um por
// import_id): clique duplo, remontagem ou troca de tela e volta reaproveitam o mesmo, nunca abrem outro em paralelo.
// A importação começada fica guardada em memória por usuário e workspace (sem localStorage; some na recarga): quem
// volta à tela vê a barra (em curso) ou o relatório (concluída) até fechar o relatório. Se o laço para com erro, ela
// sai daqui. Ao sair da conta ou trocar de usuário na aba, tudo é apagado e o laço da conta anterior para; uma
// conclusão que chegue depois não volta.
import { useSyncExternalStore } from "react";

import {
  ApiError,
  IMPORT_TERMS_CHANGED,
  contactImportCommit,
  onAuthChange,
  type ImportCommitInput,
  type ImportPreview,
  type ImportReport,
} from "@/lib/api";

export const PARADA = "Não foi possível concluir a importação agora. Tente de novo.";
const GENERICO = "Não deu para importar agora. Tente de novo em instantes.";
const MAX_CHAMADAS = 200;
// Espera antes de cada nova tentativa depois de 500, erro de rede, 502, 504 ou 546 seguidos.
export const ESPERAS_MS = [2000, 4000, 8000];
const SEM_AVANCO_MAX = 3;
const TRANSITORIOS = [500, 502, 504, 546];

// 400 do consentimento: a pessoa corrige no passo 3, com a origem digitada.
const CONSENTIMENTO = [
  "Informe de onde vieram os contatos (de 3 a 200 caracteres).",
  "Confirme que os contatos autorizaram receber seus e-mails.",
  IMPORT_TERMS_CHANGED,
];
// Textos do backend que a tela mostra como vieram; qualquer outro vira o GENERICO.
const CONHECIDOS: Record<number, string[]> = {
  400: [
    ...CONSENTIMENTO,
    "Confirme a origem dos contatos antes de importar.",
    "Não foi possível ler o lote da importação.",
    "Requisição inválida.",
    "Dados inválidos.",
  ],
  403: [
    "Seu papel neste workspace não permite importar contatos.",
    "Você não tem permissão para isso.",
  ],
  404: ["Importação não encontrada.", "Workspace não encontrado."],
};

export type Progresso = { feitas: number; total: number };
export type FimCommit = { tipo: "done"; r: ImportReport } | { tipo: "erro"; texto: string };
export type Laco = { progresso: Progresso; fim: Promise<FimCommit> };
type PreviaImport = Extract<ImportPreview, { kind: "preview" }>;
export type Guardada = { previa: PreviaImport; origem: string; relatorio: ImportReport | null };

const lacos = new Map<string, Laco>();
// chave: usuário e workspace (chaveDe)
const guardadas = new Map<string, Guardada>();

// Usuário da sessão, pelo evento de sessão do api.ts. Cada troca (sair, entrar com outro) apaga a memória e muda a
// geração: laço de geração antiga para antes da próxima chamada e não guarda o que concluir.
let usuario: string | null = null;
let geracao = 0;
let vigiando = false;
function vigiarSessao() {
  if (vigiando) return;
  vigiando = true;
  onAuthChange((session) => {
    const novo = session?.user.id ?? null;
    if (novo === usuario) return;
    usuario = novo;
    geracao++;
    guardadas.clear();
    avisar();
  });
}
const chaveDe = (workspaceId: string) => `${usuario ?? ""}:${workspaceId}`;
const chamadas = new Map<string, number>();
const ouvintes = new Set<() => void>();
const avisar = () => ouvintes.forEach((o) => o());

const esperar = (ms: number) => new Promise((r) => setTimeout(r, ms));

function erroFinal(status: number | null, texto: string): FimCommit {
  if (status !== null && CONHECIDOS[status]?.includes(texto)) {
    return { tipo: "erro", texto };
  }
  return { tipo: "erro", texto: GENERICO };
}

async function rodar(
  workspaceId: string,
  input: ImportCommitInput,
  onProgresso: (p: Progresso) => void,
): Promise<FimCommit> {
  const id = input.import_id;
  const minha = geracao;
  // Sem avanço conta desde o progresso inicial (0): três running seguidos sem avanço, inclusive três com 0, param.
  let anterior = 0;
  let semAvanco = 0;
  let falhas = 0;
  for (;;) {
    if (geracao !== minha) return { tipo: "erro", texto: PARADA };
    const feitas = chamadas.get(id) ?? 0;
    if (feitas >= MAX_CHAMADAS) return { tipo: "erro", texto: PARADA };
    chamadas.set(id, feitas + 1);
    try {
      const r = await contactImportCommit(workspaceId, input);
      falhas = 0;
      if (r.status === "done") return { tipo: "done", r };
      onProgresso({ feitas: r.processed_rows, total: r.total_rows });
      semAvanco = r.processed_rows <= anterior ? semAvanco + 1 : 0;
      if (semAvanco >= SEM_AVANCO_MAX) return { tipo: "erro", texto: PARADA };
      anterior = r.processed_rows;
    } catch (err) {
      const status = err instanceof ApiError && err.code ? Number(err.code) : null;
      if (status === 408) continue;
      if (status === null || TRANSITORIOS.includes(status)) {
        if (falhas >= ESPERAS_MS.length) return { tipo: "erro", texto: PARADA };
        await esperar(ESPERAS_MS[falhas++]!);
        continue;
      }
      return erroFinal(status, err instanceof ApiError ? err.message : "");
    }
  }
}

/** Começa o laço da importação ou devolve o que já está em curso para ela. */
export function iniciarCommit(
  workspaceId: string,
  input: ImportCommitInput,
  previa: PreviaImport,
): Laco {
  vigiarSessao();
  const atual = lacos.get(input.import_id);
  if (atual) return atual;
  const chave = chaveDe(workspaceId);
  const minha = geracao;
  guardadas.set(chave, { previa, origem: input.consent_source, relatorio: null });
  const laco: Laco = {
    progresso: { feitas: 0, total: previa.total_rows },
    fim: rodar(workspaceId, input, (p) => {
      laco.progresso = p;
      avisar();
    })
      .then((fim) => {
        const g = guardadas.get(chave);
        if (geracao === minha && g?.previa.import_id === input.import_id) {
          if (fim.tipo === "done") guardadas.set(chave, { ...g, relatorio: fim.r });
          else guardadas.delete(chave);
        }
        return fim;
      })
      .finally(() => {
        lacos.delete(input.import_id);
        avisar();
      }),
  };
  lacos.set(input.import_id, laco);
  avisar();
  return laco;
}

export const commitEmCurso = (importId: string | null | undefined) =>
  importId ? (lacos.get(importId) ?? null) : null;

/** A importação guardada do usuário no workspace (em curso ou concluída e com o relatório aberto), ou null. */
export const importacaoGuardada = (workspaceId: string) =>
  guardadas.get(chaveDe(workspaceId)) ?? null;

/** Fechar o relatório: a próxima importação do workspace começa do zero. */
export function fecharImportacao(workspaceId: string) {
  guardadas.delete(chaveDe(workspaceId));
  avisar();
}

function assinar(o: () => void) {
  vigiarSessao();
  ouvintes.add(o);
  return () => void ouvintes.delete(o);
}

/** O laço em curso da importação (e o progresso dele), ou null. */
export function useCommitEmCurso(importId: string | null | undefined) {
  const ler = () => commitEmCurso(importId);
  const laco = useSyncExternalStore(assinar, ler, ler);
  const lerProgresso = () => laco?.progresso ?? null;
  const progresso = useSyncExternalStore(assinar, lerProgresso, lerProgresso);
  return { laco, progresso };
}

export function useImportacaoGuardada(workspaceId: string) {
  const ler = () => importacaoGuardada(workspaceId);
  return useSyncExternalStore(assinar, ler, ler);
}
