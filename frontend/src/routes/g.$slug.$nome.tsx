import { createFileRoute } from "@tanstack/react-router";

import { cabecaPublica } from "@/components/publico/cabeca";
import { AbrirLink } from "@/pages/AbrirLink";

// Entrada no grupo automático com o nome legível (B39, Manywolf docs/recados-front.md:919-924): /g/<loja>/<nome>. Como a
// l.$code.tsx: pública, sem login (fora do _app), noindex e sem referrer. A mw-link devolve o convite do grupo da vez e a
// página troca para ele; o convite nunca aparece na tela.
export const Route = createFileRoute("/g/$slug/$nome")({
  head: () => cabecaPublica({ titulo: "WolFlow", noindex: true, semReferrer: true }),
  component: RotaEntradaGrupo,
});

function RotaEntradaGrupo() {
  const { slug, nome } = Route.useParams();
  return <AbrirLink tipo="g" loja={slug} nome={nome} />;
}
