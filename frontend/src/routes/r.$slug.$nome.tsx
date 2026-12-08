import { useEffect, useMemo, useState } from "react";
import { createFileRoute } from "@tanstack/react-router";

import { cabecaPublica } from "@/components/publico/cabeca";
import { PaginaResultados } from "@/components/resultados/PaginaResultados";

// Relatório do cliente com o nome legível. Dois formatos (Manywolf docs/recados-front.md:1041-1061):
// - B42: /r/<loja>/<nome>#<código>. O código vem do # (que não vai ao servidor), é lido uma vez, fica só na memória
//   desta página e segue no corpo do POST na mw-results-link; o # sai da barra de endereço logo ao abrir.
// - B39: /r/<loja>/<nome>-<código de 12> (sem #), como antes: o GET com "<loja>/<nome>-<código>" no Authorization.
// - Sem código (nem # nem -<código de 12>): "Link incompleto. Peça um link novo para quem te enviou.", sem chamar.
// Pública, sem login (fora do _app), noindex e sem referrer. Nada do código vai para log, armazenamento ou outra URL.
export const Route = createFileRoute("/r/$slug/$nome")({
  head: () => cabecaPublica({ titulo: "Resultados", noindex: true, semReferrer: true }),
  component: RotaRelatorio,
});

// O código de 12 (base62) no fim do nome do formato antigo, como a mw-results-link confere (handler.ts, PATH_RE).
const COM_CODIGO_ANTIGO = /-[A-Za-z0-9]{12}$/;
const codigoDoFragmento = () =>
  typeof window === "undefined" ? "" : window.location.hash.replace(/^#/, "").trim();

function RotaRelatorio() {
  const { slug, nome } = Route.useParams();
  // Lido na 1ª renderização (sem efeito colateral); o # sai da barra no efeito, sem navegar nem guardar histórico.
  // Outro link com # colado na mesma aba (só o # muda, sem recarregar): lê o código e relê, mesmo se for o mesmo.
  const [lido, setLido] = useState(() => ({ codigo: codigoDoFragmento() }));
  useEffect(() => {
    const tirarDaBarra = () =>
      window.history.replaceState(
        window.history.state,
        "",
        window.location.pathname + window.location.search,
      );
    if (window.location.hash) tirarDaBarra();
    const aoMudar = () => {
      const novo = codigoDoFragmento();
      if (!novo) return;
      setLido({ codigo: novo });
      tirarDaBarra();
    };
    window.addEventListener("hashchange", aoMudar);
    return () => window.removeEventListener("hashchange", aoMudar);
  }, []);
  const rota = useMemo(
    () => (lido.codigo ? { loja: slug, nome, codigo: lido.codigo } : undefined),
    [lido, slug, nome],
  );
  if (rota) return <PaginaResultados rota={rota} />;
  if (COM_CODIGO_ANTIGO.test(nome)) return <PaginaResultados credencial={`${slug}/${nome}`} />;
  return <PaginaResultados incompleto />;
}
