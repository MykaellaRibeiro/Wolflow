import { createFileRoute } from "@tanstack/react-router";

import { cabecaPublica } from "@/components/publico/cabeca";
import { scriptAbrirLinkRapido } from "@/lib/abrirLinkRapido";
import { AbrirLink } from "@/pages/AbrirLink";

// Link curto do WhatsApp (B11h, link-1): pública, sem login (fora do _app), como a /resultados. noindex e sem referrer:
// o destino não recebe o endereço /l/<código>.
export const Route = createFileRoute("/l/$code")({
  head: () =>
    cabecaPublica({
      titulo: "WolFlow",
      noindex: true,
      semReferrer: true,
      script: scriptAbrirLinkRapido,
    }),
  component: RotaLink,
});

function RotaLink() {
  const { code } = Route.useParams();
  return <AbrirLink code={code} />;
}
