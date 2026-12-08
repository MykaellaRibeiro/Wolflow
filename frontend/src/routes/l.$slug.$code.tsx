import { createFileRoute } from "@tanstack/react-router";

import { cabecaPublica } from "@/components/publico/cabeca";
import { scriptAbrirLinkRapido } from "@/lib/abrirLinkRapido";
import { AbrirLink } from "@/pages/AbrirLink";

// Link da loja com o nome da empresa: /l/<loja>/<nome> (B39, Manywolf docs/recados-front.md:925-928) e, no mesmo
// endereço, os links antigos /l/<loja>/<código> (B11i, link-2). Pública, sem login (fora do _app), noindex e sem
// referrer. Manda { tipo: "l", loja, nome }: o servidor acha pelo nome e, se não achar e for um código de 10, pelo
// código. A loja e o nome não aparecem na tela.
export const Route = createFileRoute("/l/$slug/$code")({
  head: () =>
    cabecaPublica({
      titulo: "WolFlow",
      noindex: true,
      semReferrer: true,
      script: scriptAbrirLinkRapido,
    }),
  component: RotaLinkComNome,
});

function RotaLinkComNome() {
  const { slug, code } = Route.useParams();
  return <AbrirLink tipo="l" loja={slug} nome={code} />;
}
