import { createFileRoute } from "@tanstack/react-router";

import { EmailTemplatesPage } from "@/pages/EmailTemplates";

export const Route = createFileRoute("/_app/email/templates")({
  head: () => ({ meta: [{ title: "Modelos · WolFlow" }] }),
  component: EmailTemplatesPage,
});
