import { createFileRoute } from "@tanstack/react-router";

import { ContactsPage } from "@/components/contacts/ContactsPage";

export const Route = createFileRoute("/_app/contacts")({
  head: () => ({ meta: [{ title: "Contatos · WolFlow" }] }),
  component: ContactsPage,
});
