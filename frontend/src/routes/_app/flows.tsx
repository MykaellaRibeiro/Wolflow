import { createFileRoute } from "@tanstack/react-router";

import { FlowsPage } from "@/pages/Flows";

export const Route = createFileRoute("/_app/flows")({
  head: () => ({ meta: [{ title: "Fluxos · WolFlow" }] }),
  component: FlowsPage,
});
