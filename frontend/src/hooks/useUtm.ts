// UTM automática (B16 + B16b): o padrão do workspace, a prévia do link e a troca por campanha. Sem polling.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import {
  campaignUtmSet,
  getCampaignUtm,
  utmPreview,
  utmSettingsGet,
  utmSettingsSet,
  type CanalUtm,
  type KindUtmCampanha,
  type UtmSettings,
  type UtmTroca,
} from "@/lib/api";

const PARADO = { retry: false, refetchOnWindowFocus: false } as const;

/** Mudar o padrão: só admin (é só UX; quem barra é a RPC). */
export function usePodeMudarPadraoUtm() {
  return useWorkspace().role === "admin";
}

/** Mudar a UTM de uma campanha: admin e editor. */
export function usePodeMudarUtmCampanha() {
  const { role } = useWorkspace();
  return role === "admin" || role === "editor";
}

export function useUtmSettings() {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  return useQuery({
    queryKey: ["utm-settings", ws],
    queryFn: () => utmSettingsGet(ws!),
    enabled: Boolean(ws),
    ...PARADO,
  });
}

export function useSalvarUtmSettings() {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (m: Partial<UtmSettings>) => utmSettingsSet(ws!, m),
    onSuccess: (novo) => {
      queryClient.setQueryData(["utm-settings", ws], novo);
      // As prévias do padrão dependem do que foi salvo.
      void queryClient.invalidateQueries({ queryKey: ["utm-preview", ws] });
    },
  });
}

/** Prévia do link. `versao` muda quando algo salvo pode mudar o resultado (relê). */
export function usePreviaUtm(
  kind: CanalUtm | KindUtmCampanha,
  id: string | null,
  url: string,
  versao: string,
) {
  const { active } = useWorkspace();
  const ws = active?.id ?? null;
  return useQuery({
    queryKey: ["utm-preview", ws, kind, id, url, versao],
    queryFn: () => utmPreview(ws!, kind, id, url),
    enabled: Boolean(ws),
    ...PARADO,
  });
}

export function useUtmCampanha(kind: KindUtmCampanha, id: string) {
  return useQuery({
    queryKey: ["utm-campanha", kind, id],
    queryFn: () => getCampaignUtm(kind, id),
    ...PARADO,
  });
}

export function useSalvarUtmCampanha(kind: KindUtmCampanha, id: string) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (utm: UtmTroca | null) => campaignUtmSet(kind, id, utm),
    onSuccess: (troca) => {
      queryClient.setQueryData(["utm-campanha", kind, id], troca);
      void queryClient.invalidateQueries({ queryKey: ["utm-preview"] });
    },
  });
}
