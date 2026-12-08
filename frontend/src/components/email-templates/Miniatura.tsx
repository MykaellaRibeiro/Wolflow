// Miniatura do template: o HTML salvo dentro de um iframe com sandbox vazio (sem allow-scripts, sem mesma origem),
// pelo srcdoc. Nunca entra HTML direto na página. Reduzida para caber no cartão e sem foco nem clique.
export function Miniatura({ html, titulo }: { html: string; titulo: string }) {
  return (
    <div
      className="pointer-events-none relative h-[180px] overflow-hidden rounded-lg bg-white"
      aria-hidden
    >
      <iframe
        title={`Miniatura de ${titulo}`}
        sandbox=""
        srcDoc={html}
        tabIndex={-1}
        loading="lazy"
        className="absolute left-0 top-0 h-[200%] w-[200%] origin-top-left scale-50 border-0"
      />
    </div>
  );
}
