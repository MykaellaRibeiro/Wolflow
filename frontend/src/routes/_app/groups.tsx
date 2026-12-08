import { createFileRoute } from "@tanstack/react-router";

import { GroupsPage } from "@/pages/Groups";

export const Route = createFileRoute("/_app/groups")({
  head: () => ({ meta: [{ title: "Grupos · WolFlow" }] }),
  component: GroupsPage,
});
