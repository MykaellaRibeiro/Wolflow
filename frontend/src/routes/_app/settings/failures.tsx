import { createFileRoute } from "@tanstack/react-router";

import { FailuresPage } from "@/pages/settings/Failures";

export const Route = createFileRoute("/_app/settings/failures")({
  head: () => ({ meta: [{ title: "Falhas · WolFlow" }] }),
  component: FailuresPage,
});
