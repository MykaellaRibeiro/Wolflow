import { createFileRoute } from "@tanstack/react-router";

import { EmailCampaignsPage } from "@/pages/EmailCampaigns";

export const Route = createFileRoute("/_app/email/campaigns")({
  head: () => ({ meta: [{ title: "Campanhas · WolFlow" }] }),
  component: EmailCampaignsPage,
});
