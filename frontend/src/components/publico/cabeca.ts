// Head das páginas públicas (head da rota): título e as opções de privacidade do layout público.
// - noindex: buscadores não indexam a página.
// - semReferrer: o endereço da página (que pode levar um token, como o do descadastro) não vai para outros sites.
export function cabecaPublica({
  titulo,
  noindex = false,
  semReferrer = false,
  script,
}: {
  titulo: string;
  noindex?: boolean;
  semReferrer?: boolean;
  /** Script inline no head (só o redirecionamento rápido dos links /l/). */
  script?: string;
}) {
  return {
    meta: [
      { title: titulo },
      ...(noindex ? [{ name: "robots", content: "noindex, nofollow" }] : []),
      ...(semReferrer ? [{ name: "referrer", content: "no-referrer" }] : []),
    ],
    ...(script ? { scripts: [{ children: script }] } : {}),
  };
}
