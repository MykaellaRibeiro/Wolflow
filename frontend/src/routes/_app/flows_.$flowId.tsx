import { createFileRoute } from "@tanstack/react-router";

import { FlowBuilderPage } from "@/pages/FlowBuilder";

// O "_" em flows_ tira esta rota de dentro da lista de fluxos.
export const Route = createFileRoute("/_app/flows_/$flowId")({
  head: () => ({ meta: [{ title: "Editor do fluxo · WolFlow" }] }),
  component: FlowBuilderRoute,
});

function FlowBuilderRoute() {
  const { flowId } = Route.useParams();
  return <FlowBuilderPage key={flowId} flowId={flowId} />;
}
