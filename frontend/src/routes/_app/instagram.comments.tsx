import { createFileRoute } from "@tanstack/react-router";

import { InstagramCommentsPage } from "@/pages/InstagramComments";

export const Route = createFileRoute("/_app/instagram/comments")({
  head: () => ({ meta: [{ title: "Instagram comments · WolFlow" }] }),
  component: InstagramCommentsPage,
});
