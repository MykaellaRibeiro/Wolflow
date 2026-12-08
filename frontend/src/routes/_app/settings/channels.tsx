import { useCallback } from "react";
import { createFileRoute, useNavigate } from "@tanstack/react-router";

import { ChannelsPage } from "@/pages/settings/Channels";

// ?ig= traz o resultado da conexão do Instagram; a página mostra o aviso e o parâmetro sai da URL.
export const Route = createFileRoute("/_app/settings/channels")({
  validateSearch: (search: Record<string, unknown>): { ig?: string } =>
    typeof search["ig"] === "string" && search["ig"] ? { ig: search["ig"] } : {},
  head: () => ({ meta: [{ title: "Canais · WolFlow" }] }),
  component: ChannelsRoute,
});

function ChannelsRoute() {
  const { ig } = Route.useSearch();
  const navigate = useNavigate();
  const clear = useCallback(
    () => navigate({ to: "/settings/channels", search: {}, replace: true }),
    [navigate],
  );
  return <ChannelsPage igResult={ig} onIgResultRead={clear} />;
}
