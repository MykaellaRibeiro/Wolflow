import { createFileRoute } from "@tanstack/react-router";

import { Privacidade } from "@/pages/Privacidade";

// Pública, sem login (fora do _app). Indexável: é a política exigida pela Meta.
export const Route = createFileRoute("/privacidade")({
  head: () => ({
    meta: [
      { title: "Política de Privacidade · WolFlow" },
      {
        name: "description",
        content:
          "Política de Privacidade do WolFlow: quais dados recebemos da Meta, para que usamos, onde ficam e como pedir a exclusão.",
      },
      { property: "og:title", content: "Política de Privacidade · WolFlow" },
      {
        property: "og:description",
        content:
          "Política de Privacidade do WolFlow: quais dados recebemos da Meta, para que usamos, onde ficam e como pedir a exclusão.",
      },
      { property: "og:type", content: "website" },
      { name: "twitter:card", content: "summary" },
    ],
  }),
  component: Privacidade,
});
