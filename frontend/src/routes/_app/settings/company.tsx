import { createFileRoute } from "@tanstack/react-router";

import { CompanyPage } from "@/pages/settings/Company";

export const Route = createFileRoute("/_app/settings/company")({
  head: () => ({ meta: [{ title: "Empresa · WolFlow" }] }),
  component: CompanyPage,
});
