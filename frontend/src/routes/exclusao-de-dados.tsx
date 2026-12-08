import { createFileRoute } from "@tanstack/react-router";

import { ExclusaoDados } from "@/pages/ExclusaoDados";

// Pública, sem login (fora do _app). Indexável: é a página de exclusão exigida pela Meta.
export const Route = createFileRoute("/exclusao-de-dados")({
  head: () => ({
    meta: [
      { title: "Exclusão de dados · WolFlow" },
      {
        name: "description",
        content:
          "Como pedir a exclusão dos seus dados do WolFlow: por e-mail, desconectando a conta ou removendo o app no Instagram.",
      },
      { property: "og:title", content: "Exclusão de dados · WolFlow" },
      {
        property: "og:description",
        content:
          "Como pedir a exclusão dos seus dados do WolFlow: por e-mail, desconectando a conta ou removendo o app no Instagram.",
      },
      { property: "og:type", content: "website" },
      { name: "twitter:card", content: "summary" },
    ],
  }),
  component: ExclusaoDados,
});
