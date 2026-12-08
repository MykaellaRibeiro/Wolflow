import { createFileRoute } from "@tanstack/react-router";

import { GroupResultsPage } from "@/pages/GroupResults";

// O "_" em groups_ tira esta rota de dentro da tela de Grupos (como groups_.campaigns.tsx).
export const Route = createFileRoute("/_app/groups_/results")({
  head: () => ({ meta: [{ title: "Resultados · WolFlow" }] }),
  component: GroupResultsPage,
});
