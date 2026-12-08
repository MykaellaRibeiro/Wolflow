import { createFileRoute } from "@tanstack/react-router";

import { GroupCampaignEditorPage } from "@/pages/GroupCampaignEditor";

// O "_" em groups_ e campaigns_ tira esta rota de dentro das telas de Grupos e da lista de campanhas.
export const Route = createFileRoute("/_app/groups_/campaigns_/$id")({
  head: () => ({ meta: [{ title: "Campanha · WolFlow" }] }),
  component: GroupCampaignEditorRoute,
});

function GroupCampaignEditorRoute() {
  const { id } = Route.useParams();
  return <GroupCampaignEditorPage key={id} id={id} />;
}
