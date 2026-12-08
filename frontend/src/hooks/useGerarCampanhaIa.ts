import { useRef, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useNavigate } from "@tanstack/react-router";

import { useLeituraRascunhoIa } from "@/hooks/useLeituraRascunhoIa";
import { useWorkspace } from "@/hooks/useWorkspace";
import {
  AI_FALHOU,
  ApiError,
  acceptAiFlowDraft,
  discardAiDraft,
  getAiCampaignDraft,
  getDoneAiDraftOfCampaign,
  kickAiFlowDraft,
  requestAiWaCampaign,
  type PedidoCampanhaIa,
} from "@/lib/api";

// B18 (Manywolf docs/recados-front.md:205-206): a cada 2 s, até 120 s (costuma levar uns 25 s).
const PRAZO_MS = 120_000;

export type GeracaoCampanha =
  | { fase: "parado"; erro: ApiError | null }
  | { fase: "enviando" }
  | { fase: "lendo"; draftId: string }
  | { fase: "falhou"; mensagem: string }
  | { fase: "demorando" };

// "Gerar com IA" da campanha de grupo, no mesmo ciclo do de fluxos (useGerarComIa.ts): pede o draft, chama a mw-flow-ai
// sem esperar e lê o draft (useLeituraRascunhoIa). done abre o editor da campanha (wa_campaign_id); failed mostra o
// error_message como veio; passou de 120 s, a leitura para. Reiniciar (fechar a janela) e desmontar também param.
export function useGerarCampanhaIa() {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [estado, setEstado] = useState<GeracaoCampanha>({ fase: "parado", erro: null });
  // Um pedido de cada vez: o ref barra o clique duplo antes de a tela redesenhar.
  const trava = useRef(false);

  async function gerar(pedido: PedidoCampanhaIa) {
    if (trava.current || !workspaceId) return;
    trava.current = true;
    setEstado({ fase: "enviando" });
    try {
      const draftId = await requestAiWaCampaign(workspaceId, pedido);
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
    (id) => getAiCampaignDraft(workspaceId!, id),
    (d) => {
      if (d.status === "done" && d.wa_campaign_id) {
        void queryClient.invalidateQueries({ queryKey: ["campanhas-grupo", workspaceId] });
        void navigate({ to: "/groups/campaigns/$id", params: { id: d.wa_campaign_id } });
        return true;
      }
      if (d.status === "failed") {
        setEstado({ fase: "falhou", mensagem: d.error_message?.trim() || AI_FALHOU });
        return true;
      }
      return false;
    },
    () => setEstado({ fase: "demorando" }),
  );

  return {
    estado,
    gerar,
    // "Tentar de novo" volta ao formulário preenchido; fechar a janela também zera.
    reiniciar: () => setEstado({ fase: "parado", erro: null }),
  };
}

// Faixa do editor: a campanha veio da IA (draft done com este wa_campaign_id; accepted e discarded não aparecem mais) e
// o page_status do link. Manter e Descartar usam a mesma RPC do aceite do fluxo gerado por IA (set_ai_flow_draft_status,
// acceptAiFlowDraft, que o Publicar do builder chama pelo useRascunhoIa.aceitar). Manter: accepted e a faixa some.
// Descartar (Manywolf docs/recados-front.md:227): discarded; o banco arquiva a campanha em rascunho, e a tela volta à lista.
export function useCampanhaDaIa(campaignId: string) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const navigate = useNavigate();
  const queryKey = ["ai-draft-of-campaign", workspaceId, campaignId];
  const query = useQuery({
    queryKey,
    queryFn: () => getDoneAiDraftOfCampaign(workspaceId!, campaignId),
    enabled: Boolean(workspaceId),
    retry: false,
  });
  const draft = query.data ?? null;
  const manter = useMutation({
    mutationFn: () => acceptAiFlowDraft(draft!.id),
    onSuccess: () => queryClient.setQueryData(queryKey, null),
  });
  const descartar = useMutation({
    mutationFn: () => discardAiDraft(draft!.id),
    onSuccess: async () => {
      queryClient.setQueryData(queryKey, null);
      await queryClient.invalidateQueries({ queryKey: ["campanhas-grupo", workspaceId] });
      void navigate({ to: "/groups/campaigns" });
    },
  });
  return {
    daIa: draft !== null,
    paginaNaoLida: draft?.page_status === "nao_lida",
    manter,
    descartar,
  };
}
