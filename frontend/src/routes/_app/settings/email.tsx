import { createFileRoute } from "@tanstack/react-router";

import { EmailConfigPage } from "@/components/email-config/EmailConfigPage";

export const Route = createFileRoute("/_app/settings/email")({
  head: () => ({ meta: [{ title: "E-mail · WolFlow" }] }),
  component: EmailConfigPage,
});
