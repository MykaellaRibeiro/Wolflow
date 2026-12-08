import { createFileRoute } from "@tanstack/react-router";

import { cabecaPublica } from "@/components/publico/cabeca";
import { PaginaResultados } from "@/components/resultados/PaginaResultados";

// Pública, sem login (fora do _app), como a /descadastro: noindex e sem referrer. O token do link vem no fragmento (#),
// que não vai ao servidor do app.
export const Route = createFileRoute("/resultados")({
  head: () => cabecaPublica({ titulo: "Resultados", noindex: true, semReferrer: true }),
  component: PaginaResultados,
});
