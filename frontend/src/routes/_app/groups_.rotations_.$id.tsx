import { createFileRoute } from "@tanstack/react-router";

import { RotationDetailPage } from "@/pages/RotationDetail";

// O "_" em groups_ e rotations_ tira o detalhe de dentro das telas de Grupos e da lista de grupos automáticos.
export const Route = createFileRoute("/_app/groups_/rotations_/$id")({
  head: () => ({ meta: [{ title: "Grupo automático · WolFlow" }] }),
  component: RotationDetailRoute,
});

function RotationDetailRoute() {
  const { id } = Route.useParams();
  return <RotationDetailPage key={id} id={id} />;
}
