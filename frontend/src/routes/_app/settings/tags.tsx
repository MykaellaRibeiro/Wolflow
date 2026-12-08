import { createFileRoute } from "@tanstack/react-router";

import { TagsPage } from "@/pages/settings/Tags";

export const Route = createFileRoute("/_app/settings/tags")({
  head: () => ({ meta: [{ title: "Tags · WolFlow" }] }),
  component: TagsPage,
});
