import { useRef, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { useNavigate } from "@tanstack/react-router";

import { useLeituraRascunhoIa } from "@/hooks/useLeituraRascunhoIa";
import { useWorkspace } from "@/hooks/useWorkspace";
import {
  AI_FALHOU,
  ApiError,
  discardAiDraft,
  getAiLaunchDraft,
  kickAiFlowDraft,
  requestAiWaLaunch,
  type PedidoLancamentoIa,
} from "@/lib/api";

// B18c-2 (Manywolf docs/recados-front.md:590-602): a geração anda em etapas (1 a 5 minutos). Lê a cada 4 s, até 5 min.
const INTERVALO_MS = 4_000;
const PRAZO_MS = 300_000;

// A etapa pelo ai_plan: null = lendo o material; "ficha_pronta"; "fases" com N = a soma das listas em ai_plan.fases.
// ai_plan.retry (a IA refazendo um lote) não muda o texto.
export type EtapaLancamento =
  { etapa: "lendo" } | { etapa: "ficha" } | { etapa: "fases"; prontas: number };

export function etapaDoPlano(plano: unknown): EtapaLancamento {
  if (!plano || typeof plano !== "object" || Array.isArray(plano)) return { etapa: "lendo" };
  const p = plano as Record<string, unknown>;
  if (p["etapa"] === "fases") {
    const fases = p["fases"];
    const prontas =
      fases && typeof fases === "object" && !Array.isArray(fases)
        ? Object.values(fases).reduce<number>((n, l) => n + (Array.isArray(l) ? l.length : 0), 0)
        : 0;
    return { etapa: "fases", prontas };
  }
  if (p["etapa"] === "ficha_pronta") return { etapa: "ficha" };
  return { etapa: "lendo" };
}

export type GeracaoLancamento =
  | { fase: "parado"; erro: ApiError | null }
  | { fase: "enviando" }
  | { fase: "lendo"; draftId: string; etapa: EtapaLancamento }
  | { fase: "falhou"; mensagem: string }
  | { fase: "demorando"; draftId: string };

// Mesmo ciclo do "Gerar com IA" da campanha (useGerarCampanhaIa.ts): pede o draft, chama a mw-flow-ai sem esperar e lê
// o draft. done abre o editor da campanha; failed mostra o error_message como veio; passou de 5 min, a leitura para.
// Fechar a janela (reiniciar) e desmontar também param. "Cancelar geração" marca discarded.
export function useLancamentoIa() {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [estado, setEstado] = useState<GeracaoLancamento>({ fase: "parado", erro: null });
  const [cancelando, setCancelando] = useState(false);
  const [erroCancelar, setErroCancelar] = useState<string | null>(null);
  // Um pedido de cada vez: o ref barra o clique duplo antes de a tela redesenhar.
  const trava = useRef(false);

  async function gerar(pedido: PedidoLancamentoIa) {
    if (trava.current || !workspaceId) return;
    trava.current = true;
    setEstado({ fase: "enviando" });
    try {
      const draftId = await requestAiWaLaunch(workspaceId, pedido);
      void kickAiFlowDraft(draftId);
      setEstado({ fase: "lendo", draftId, etapa: { etapa: "lendo" } });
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
    (id) => getAiLaunchDraft(workspaceId!, id),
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
      const etapa = etapaDoPlano(d.ai_plan);
      setEstado((e) =>
        e.fase === "lendo" && e.draftId === d.id && !mesmaEtapa(e.etapa, etapa)
          ? { ...e, etapa }
          : e,
      );
      return false;
    },
    () => setEstado((e) => (e.fase === "lendo" ? { fase: "demorando", draftId: e.draftId } : e)),
    INTERVALO_MS,
  );

  function reiniciar() {
    setErroCancelar(null);
    setEstado({ fase: "parado", erro: null });
  }

  // Cancelar durante a geração (recados:602): discarded e fecha. Erro fica na espera, que continua.
  async function cancelar(fechar: () => void) {
    const id = estado.fase === "lendo" || estado.fase === "demorando" ? estado.draftId : null;
    if (!id || cancelando) return;
    setCancelando(true);
    setErroCancelar(null);
    try {
      await discardAiDraft(id);
      reiniciar();
      fechar();
    } catch {
      setErroCancelar("Não foi possível cancelar. Tente de novo em instantes.");
    } finally {
      setCancelando(false);
    }
  }

  return { estado, gerar, reiniciar, cancelar, cancelando, erroCancelar };
}

const mesmaEtapa = (a: EtapaLancamento, b: EtapaLancamento) =>
  a.etapa === b.etapa && (a.etapa !== "fases" || (b.etapa === "fases" && a.prontas === b.prontas));
