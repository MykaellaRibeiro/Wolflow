import { useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useNavigate } from "@tanstack/react-router";

import { useLeituraRascunhoIa } from "@/hooks/useLeituraRascunhoIa";
import { useWorkspace } from "@/hooks/useWorkspace";
import {
  AI_FALHOU,
  ApiError,
  acceptAiFlowDraft,
  getAiFlowDraft,
  getDoneAiDraftOfFlow,
  kickAiFlowDraft,
  requestAiFlowDraft,
  type AiFlowSource,
} from "@/lib/api";

const PRAZO_MS = 60_000;

export type Geracao =
  | { fase: "parado"; erro: ApiError | null }
  | { fase: "enviando" }
  | { fase: "lendo"; draftId: string }
  | { fase: "demorando" };

// Gerar com IA: pede o draft, chama a Edge sem esperar e lê o draft a cada 2 s por até 60 s. done abre o builder;
// failed volta ao formulário com o motivo; passou de 60 s, a leitura para. Reiniciar (fechar a janela) e desmontar
// também param a leitura.
export function useGerarComIa() {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [estado, setEstado] = useState<Geracao>({ fase: "parado", erro: null });
  // Um pedido de cada vez: o ref barra o clique duplo antes de a tela redesenhar.
  const trava = useRef(false);

  async function gerar(origem: AiFlowSource) {
    if (trava.current || !workspaceId) return;
    trava.current = true;
    setEstado({ fase: "enviando" });
    try {
      const draftId = await requestAiFlowDraft(workspaceId, origem);
      void kickAiFlowDraft(draftId);
      setEstado({ fase: "lendo", draftId });
    } catch (err) {
      const erro = err instanceof ApiError ? err : new ApiError(null, AI_FALHOU);
      setEstado({ fase: "parado", erro });
    } finally {
      trava.current = false;
    }
  }

  const draftId = estado.fase === "lendo" && workspaceId ? estado.draftId : null;
  useLeituraRascunhoIa(
    draftId,
    PRAZO_MS,
    (id) => getAiFlowDraft(workspaceId!, id),
    (d) => {
      if (d.status === "done" && d.flow_id) {
        void queryClient.invalidateQueries({ queryKey: ["flows", workspaceId] });
        void navigate({ to: "/flows/$flowId", params: { flowId: d.flow_id } });
        return true;
      }
      if (d.status === "failed") {
        setEstado({
          fase: "parado",
          erro: new ApiError(null, d.error_message?.trim() || AI_FALHOU),
        });
        return true;
      }
      return false;
    },
    () => setEstado({ fase: "demorando" }),
  );

  return {
    estado,
    gerar,
    reiniciar: () => setEstado({ fase: "parado", erro: null }),
  };
}

// Aviso do builder: o fluxo veio da IA (draft done com este flow_id). Publicar marca aceito e tira o aviso; se a
// marca falhar, a publicação continua valendo e o erro vai só para o console.
export function useRascunhoIa(flowId: string) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const queryKey = ["ai-draft-of-flow", workspaceId, flowId];
  const query = useQuery({
    queryKey,
    queryFn: () => getDoneAiDraftOfFlow(workspaceId!, flowId),
    enabled: Boolean(workspaceId),
    retry: false,
  });
  const draft = query.data ?? null;

  return {
    aviso: draft !== null,
    aceitar: () => {
      if (!draft) return;
      queryClient.setQueryData(queryKey, null);
      acceptAiFlowDraft(draft.id).catch((err: unknown) =>
        console.error("Não foi possível marcar o rascunho da IA como aceito.", err),
      );
    },
  };
}
