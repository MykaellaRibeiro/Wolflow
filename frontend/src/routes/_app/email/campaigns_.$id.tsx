import { createFileRoute } from "@tanstack/react-router";

import { EmailCampaignDetailPage } from "@/pages/EmailCampaignDetail";

// O "_" em campaigns_ tira esta rota de dentro da lista de campanhas.
export const Route = createFileRoute("/_app/email/campaigns_/$id")({
  head: () => ({ meta: [{ title: "Campanha · WolFlow" }] }),
  component: EmailCampaignDetailRoute,
});

function EmailCampaignDetailRoute() {
  const { id } = Route.useParams();
  return <EmailCampaignDetailPage key={id} id={id} />;
}
