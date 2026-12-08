import { createFileRoute } from "@tanstack/react-router";

import { RotationsPage } from "@/pages/Rotations";

// O "_" em groups_ tira esta rota de dentro da tela de Grupos.
export const Route = createFileRoute("/_app/groups_/rotations")({
  head: () => ({ meta: [{ title: "Grupos automáticos · WolFlow" }] }),
  component: RotationsPage,
});
