import { createFileRoute } from "@tanstack/react-router";

import { GroupCampaignsPage } from "@/pages/GroupCampaigns";

// O "_" em groups_ tira esta rota de dentro da tela de Grupos.
export const Route = createFileRoute("/_app/groups_/campaigns")({
  head: () => ({ meta: [{ title: "Campanhas · WolFlow" }] }),
  component: GroupCampaignsPage,
});
