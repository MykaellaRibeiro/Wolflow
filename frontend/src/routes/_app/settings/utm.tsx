import { createFileRoute } from "@tanstack/react-router";

import { UtmPage } from "@/pages/settings/Utm";

export const Route = createFileRoute("/_app/settings/utm")({
  head: () => ({ meta: [{ title: "UTM automática · WolFlow" }] }),
  component: UtmPage,
});
