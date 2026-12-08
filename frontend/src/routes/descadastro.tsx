import { createFileRoute } from "@tanstack/react-router";

import { Descadastro } from "@/components/descadastro/Descadastro";
import { cabecaPublica } from "@/components/publico/cabeca";

// Pública, sem login (fora do _app): noindex e sem referrer, porque o endereço leva o token do descadastro.
export const Route = createFileRoute("/descadastro")({
  head: () => cabecaPublica({ titulo: "Descadastro", noindex: true, semReferrer: true }),
  component: Descadastro,
});
