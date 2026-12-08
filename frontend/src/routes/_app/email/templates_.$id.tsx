import { createFileRoute } from "@tanstack/react-router";

import { EmailTemplateEditorPage } from "@/pages/EmailTemplateEditor";

// O "_" em templates_ tira o editor de dentro da lista. "novo" abre um modelo novo; ?aba=codigo abre o modelo salvo
// na aba Código (sem ela, em "Editar sem código").
export const Route = createFileRoute("/_app/email/templates_/$id")({
  head: () => ({ meta: [{ title: "Modelo · WolFlow" }] }),
  validateSearch: (s: Record<string, unknown>): { aba?: "codigo" } =>
    s["aba"] === "codigo" ? { aba: "codigo" } : {},
  component: EmailTemplateEditorRoute,
});

function EmailTemplateEditorRoute() {
  const { id } = Route.useParams();
  const { aba } = Route.useSearch();
  return <EmailTemplateEditorPage key={id} id={id} aba={aba} />;
}
