import { createFileRoute } from "@tanstack/react-router";

import { EmailCampaignNewPage } from "@/pages/EmailCampaignNew";

// O "_" em campaigns_ tira esta rota de dentro da lista de campanhas. ?rascunho=<id> abre o rascunho salvo para
// continuar editando (revisão atual, tirados e UTM gravada).
export const Route = createFileRoute("/_app/email/campaigns_/new")({
  head: () => ({ meta: [{ title: "Nova campanha · WolFlow" }] }),
  validateSearch: (s: Record<string, unknown>): { rascunho?: string } =>
    typeof s["rascunho"] === "string" && s["rascunho"] ? { rascunho: s["rascunho"] } : {},
  component: EmailCampaignNewRoute,
});

function EmailCampaignNewRoute() {
  const { rascunho } = Route.useSearch();
  return <EmailCampaignNewPage key={rascunho ?? "nova"} rascunho={rascunho ?? null} />;
}
