import { createFileRoute } from "@tanstack/react-router";

import { Termos } from "@/pages/Termos";

// Pública, sem login (fora do _app). Indexável.
export const Route = createFileRoute("/termos")({
  head: () => ({
    meta: [
      { title: "Termos de Uso · WolFlow" },
      {
        name: "description",
        content:
          "Termos de Uso do WolFlow: serviço para empresas, responsabilidade pelo conteúdo, políticas da Meta e suspensão em caso de abuso.",
      },
      { property: "og:title", content: "Termos de Uso · WolFlow" },
      {
        property: "og:description",
        content:
          "Termos de Uso do WolFlow: serviço para empresas, responsabilidade pelo conteúdo, políticas da Meta e suspensão em caso de abuso.",
      },
      { property: "og:type", content: "website" },
      { name: "twitter:card", content: "summary" },
    ],
  }),
  component: Termos,
});
