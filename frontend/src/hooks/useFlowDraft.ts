import { useCallback, useEffect, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  getFlowDraft,
  saveFlowDraft,
  type FlowGraph,
  type FlowValidationError,
  type PublishWarning,
} from "@/lib/api";

const DEBOUNCE_MS = 1500;
// Sem sessão, sem permissão, sem fluxo ou com conflito de revisão (409): salvar de novo sozinho não adianta.
const BLOQUEIA = new Set(["401", "403", "404", "409"]);

export type SaveState = {
  status: "saved" | "dirty" | "saving" | "error";
  savedAt: string | null;
  // validation_errors do último save (null = ainda não salvou nesta página)
  issues: number | null;
  // a lista do último save, para os blocos mostrarem o erro pelo node_id
  errors: FlowValidationError[];
  // avisos do último save que deu certo (não barram); o próximo save sem avisos limpa
  warnings: PublishWarning[];
  error: ApiError | null;
};

// Troca de workspace com o editor aberto: o seletor da casca (que continua montado) chama isto antes de trocar. Com
// save pendente ou em andamento, termina o save (flushNow); true = pode trocar, false = o save falhou ou deu
// conflito e quem chama pede confirmação. Sem editor aberto, sempre true.
let terminarSaveAntesDeTrocar: (() => Promise<boolean>) | null = null;
export function antesDeTrocarWorkspace(): Promise<boolean> {
  return terminarSaveAntesDeTrocar ? terminarSaveAntesDeTrocar() : Promise.resolve(true);
}
// Outro editor aberto (template de e-mail) registra a própria conferência; devolve o que desfaz o registro.
export function registrarAntesDeTrocar(conferir: () => Promise<boolean>): () => void {
  terminarSaveAntesDeTrocar = conferir;
  return () => {
    if (terminarSaveAntesDeTrocar === conferir) terminarSaveAntesDeTrocar = null;
  };
}

const INICIAL: SaveState = {
  status: "saved",
  savedAt: null,
  issues: null,
  errors: [],
  warnings: [],
  error: null,
};

// Rascunho do fluxo no workspace ativo e save com debounce pela Edge mw-flow-save.
// O grafo da tela é a verdade: falha de save não mexe nele; a próxima tentativa manda o mais novo.
// Um save de cada vez, sempre com a draft_revision mais nova desta tela (expected_revision): a lida ao abrir e, a cada
// save que deu certo, a da resposta. 409 (outra aba ou pessoa salvou antes) para o salvamento até recarregar.
// Sair do editor ou recarregar muda a geração: resposta de save de antes é descartada, sem mexer na tela nem na revisão.
export function useFlowDraft(flowId: string) {
  const { active, loading: workspaceLoading } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();

  const query = useQuery({
    queryKey: ["flow-draft", workspaceId, flowId],
    queryFn: () => getFlowDraft(workspaceId!, flowId),
    enabled: Boolean(workspaceId),
    retry: false,
    // O canvas monta uma vez com o que veio; sem releitura por foco e sem cache velho ao voltar.
    staleTime: Infinity,
    gcTime: 0,
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
  });

  const [save, setSave] = useState<SaveState>(INICIAL);
  const latest = useRef<FlowGraph | null>(null);
  const seq = useRef(0);
  // seq do último grafo que o servidor aceitou
  const savedSeq = useRef(0);
  const inFlight = useRef<Promise<boolean> | null>(null);
  const blocked = useRef(false);
  const timer = useRef<number | undefined>(undefined);
  const flushRef = useRef<() => void>(() => {});
  // draft_revision que o servidor tem do que esta tela salvou por último (null = ainda não lida)
  const revision = useRef<number | null>(null);
  const geracao = useRef(0);
  const ativo = useRef(true);

  // A revisão lida ao abrir (a do recarregar é posta pelo reload).
  useEffect(() => {
    if (query.data && revision.current === null) revision.current = query.data.draft_revision;
  }, [query.data]);

  // Resposta de uma geração antiga: ignorada. Se a tela já mudou de novo (depois do recarregar), o save dela sai no
  // intervalo de sempre; fora do editor, nada.
  const depoisDeTrocar = useCallback(() => {
    if (ativo.current && !blocked.current && latest.current && savedSeq.current < seq.current) {
      timer.current = window.setTimeout(() => flushRef.current(), DEBOUNCE_MS);
    }
    return false;
  }, []);

  // Resolve true quando o grafo enviado foi salvo, false quando o save falhou (ou está bloqueado).
  const flush = useCallback((): Promise<boolean> => {
    window.clearTimeout(timer.current);
    if (inFlight.current) return inFlight.current;
    const graph = latest.current;
    if (!ativo.current || blocked.current) return Promise.resolve(false);
    if (!graph) return Promise.resolve(true);
    const mine = seq.current;
    const minhaGeracao = geracao.current;
    setSave((s) => ({ ...s, status: "saving" }));
    const run = (async () => {
      try {
        const result = await saveFlowDraft(flowId, graph, revision.current);
        // Saiu do editor ou recarregou no meio: a resposta não vale mais para esta tela.
        if (geracao.current !== minhaGeracao) return depoisDeTrocar();
        revision.current = result.draft_revision;
        savedSeq.current = Math.max(savedSeq.current, mine);
        const more = seq.current !== mine;
        setSave({
          status: more ? "dirty" : "saved",
          savedAt: result.updated_at,
          issues: result.validation_errors.length,
          errors: result.validation_errors,
          warnings: result.warnings,
          error: null,
        });
        // Mudou durante o envio: manda o mais novo depois do mesmo intervalo, já com a revisão nova.
        if (more) timer.current = window.setTimeout(() => flushRef.current(), DEBOUNCE_MS);
        return true;
      } catch (err) {
        if (geracao.current !== minhaGeracao) return depoisDeTrocar();
        const error =
          err instanceof ApiError
            ? err
            : new ApiError(null, "Não foi possível salvar. Tente de novo em instantes.");
        if (error.code && BLOQUEIA.has(error.code)) blocked.current = true;
        setSave((s) => ({ ...s, status: "error", error }));
        return false;
      } finally {
        inFlight.current = null;
      }
    })();
    inFlight.current = run;
    return run;
  }, [flowId, depoisDeTrocar]);
  useEffect(() => {
    flushRef.current = () => void flush();
  }, [flush]);
  // Saiu do editor (ou trocou de fluxo): a fila acaba aqui; save que já saiu não mexe em mais nada.
  useEffect(() => {
    ativo.current = true;
    return () => {
      ativo.current = false;
      geracao.current += 1;
      window.clearTimeout(timer.current);
    };
  }, []);

  // Salva já o que falta e resolve quando o servidor tem o grafo da tela (antes de publicar).
  // false = o save falhou: a mensagem dele já está em save.error.
  const flushNow = useCallback(async (): Promise<boolean> => {
    for (;;) {
      if (inFlight.current) await inFlight.current;
      if (!latest.current || savedSeq.current >= seq.current) return true;
      if (!(await flush())) return false;
    }
  }, [flush]);

  const markChanged = useCallback((graph: FlowGraph) => {
    latest.current = graph;
    seq.current += 1;
    setSave((s) => (s.status === "error" || s.status === "saving" ? s : { ...s, status: "dirty" }));
    if (blocked.current) return;
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(() => flushRef.current(), DEBOUNCE_MS);
  }, []);

  const retrySave = useCallback(() => {
    blocked.current = false;
    void flush();
  }, [flush]);

  // Erros da validação do publicar (422): passam a ser os erros dos blocos até o próximo save.
  const showIssues = useCallback((errors: FlowValidationError[]) => {
    setSave((s) => ({ ...s, issues: errors.length, errors }));
  }, []);

  // Relê o rascunho do servidor (outra aba mudou): o que a tela tinha e não salvou é descartado, e a revisão passa a
  // ser a do servidor. O estado do save (e a faixa do conflito) só muda quando o rascunho novo chega, junto com a troca
  // da tela (trocarTela, no mesmo render): nada da edição não salva fica na tela sem a faixa.
  // Leitura que falha (rede, 5xx): nada muda (fila, revisão, bloqueio e faixa ficam como estavam) e devolve false.
  const reload = useCallback(
    async (trocarTela?: () => void): Promise<boolean> => {
      window.clearTimeout(timer.current);
      const bloqueadoAntes = blocked.current;
      blocked.current = true;
      const lido = await query.refetch();
      if (lido.isError || !lido.data) {
        blocked.current = bloqueadoAntes;
        if (!bloqueadoAntes && latest.current && savedSeq.current < seq.current) {
          timer.current = window.setTimeout(() => flushRef.current(), DEBOUNCE_MS);
        }
        return false;
      }
      geracao.current += 1;
      revision.current = lido.data.draft_revision;
      latest.current = null;
      savedSeq.current = seq.current;
      blocked.current = false;
      trocarTela?.();
      setSave(INICIAL);
      return true;
    },
    [query],
  );

  useEffect(() => {
    const terminar = async () => {
      const pendente =
        inFlight.current !== null || (latest.current !== null && savedSeq.current < seq.current);
      if (!pendente) return true;
      if (blocked.current) return false;
      return flushNow();
    };
    terminarSaveAntesDeTrocar = terminar;
    return () => {
      if (terminarSaveAntesDeTrocar === terminar) terminarSaveAntesDeTrocar = null;
    };
  }, [flushNow]);

  // Depois de salvar, a lista de fluxos mostra o horário novo ao voltar.
  useEffect(() => {
    if (save.status === "saved" && save.savedAt) {
      void queryClient.invalidateQueries({ queryKey: ["flows", workspaceId] });
    }
  }, [save.status, save.savedAt, queryClient, workspaceId]);

  return {
    flow: query.data ?? null,
    workspaceId,
    loading: workspaceLoading || query.isPending,
    // Só a primeira leitura derruba o editor; erro numa releitura (Recarregar) fica com os dados que já estavam.
    error: query.data === undefined ? query.error : null,
    retry: () => void query.refetch(),
    save,
    unsaved: save.status !== "saved",
    markChanged,
    retrySave,
    flushNow,
    showIssues,
    reload,
  };
}
