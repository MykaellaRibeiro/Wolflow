import { Navigate, createFileRoute } from "@tanstack/react-router";

// Disparo avulso fora do menu (F9): o endereço antigo leva às campanhas. As páginas de disparo ficam no código.
export const Route = createFileRoute("/_app/groups_/broadcasts_/$id")({
  component: () => <Navigate to="/groups/campaigns" replace />,
});
