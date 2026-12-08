// Prévia clicável da edição sem código (B26a; email-2.md:50): o modelo salvo com a classe mw-e-<id> em cada editável,
// num iframe com sandbox="allow-same-origin" e SEM allow-scripts (nada roda dentro do e-mail). Sem scripts, o iframe não
// executa nem os ouvintes postos pela página: uma camada transparente por cima recebe o clique e o mouse, acha o
// elemento no ponto (elementFromPoint, só DOM) e o mw-e-<id> mais próximo abre aquele id; o contorno vai no elemento sob
// o mouse (só para quem edita). A camada só existe para quem edita com ponteiro fino (mouse): no toque, e para agent e
// viewer, não há camada e o e-mail rola no próprio iframe; a edição no toque é pela lista "Textos e links", que também é
// o caminho de teclado. Sem a camada, um <base target="_blank"> faz o link virar janela nova, que o sandbox (sem
// allow-popups) barra: a prévia nunca navega. O e-mail é desenhado na largura (600 ou 375) e reduzido por escala.
import { useEffect, useRef, useState, type MouseEvent } from "react";

import { CardWf } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";

const ALTURA = 600;
const SOBRE = "mw-e-sobre";
const ESTILO = `[class*="mw-e-"]{cursor:pointer}.${SOBRE}{outline:2px dashed #6b4ef6;outline-offset:2px}`;

export function PreviaEditavel({
  html,
  largura,
  onEscolher,
}: {
  html: string;
  largura: number;
  /** Quem edita: o clique num editável abre o painel dele. Sem isso, a prévia só mostra (sem contorno). */
  onEscolher?: ((id: string) => void) | undefined;
}) {
  const caixa = useRef<HTMLDivElement>(null);
  const quadro = useRef<HTMLIFrameElement>(null);
  const sobre = useRef<Element | null>(null);
  const [mouse, setMouse] = useState(false);
  const editavel = Boolean(onEscolher) && mouse;
  const [disponivel, setDisponivel] = useState<number | null>(null);
  const [naMao, setNaMao] = useState(false);
  useEffect(() => {
    const consulta = window.matchMedia("(pointer: fine)");
    const ler = () => setMouse(consulta.matches);
    ler();
    consulta.addEventListener("change", ler);
    return () => consulta.removeEventListener("change", ler);
  }, []);
  useEffect(() => {
    const el = caixa.current;
    if (!el) return;
    const observador = new ResizeObserver(([e]) => setDisponivel(e?.contentRect.width ?? null));
    observador.observe(el);
    return () => observador.disconnect();
  }, []);
  const escala = disponivel ? Math.min(1, disponivel / largura) : 1;

  function aoCarregar() {
    sobre.current = null;
    const doc = quadro.current?.contentDocument;
    if (!doc?.head) return;
    if (!editavel) {
      const base = doc.createElement("base");
      base.target = "_blank";
      doc.head.prepend(base);
      return;
    }
    const estilo = doc.createElement("style");
    estilo.textContent = ESTILO;
    doc.head.appendChild(estilo);
  }

  /** O editável (elemento com mw-e-<id>) no ponto do mouse, pelas coordenadas do iframe (com a escala). */
  function editavelNoPonto(e: MouseEvent) {
    const iframe = quadro.current;
    const doc = iframe?.contentDocument;
    if (!iframe || !doc) return null;
    const r = iframe.getBoundingClientRect();
    const alvo = doc.elementFromPoint((e.clientX - r.left) / escala, (e.clientY - r.top) / escala);
    return alvo?.closest('[class*="mw-e-"]') ?? null;
  }

  function marcar(el: Element | null) {
    if (sobre.current === el) return;
    sobre.current?.classList.remove(SOBRE);
    el?.classList.add(SOBRE);
    sobre.current = el;
    setNaMao(Boolean(el));
  }

  return (
    <CardWf className="h-[600px] overflow-hidden p-0">
      <div ref={caixa} className="relative h-full w-full">
        <iframe
          // Trocar de mouse para toque (ou o contrário) recarrega o e-mail: o estilo ou o <base> certo entra no onLoad.
          key={editavel ? "mouse" : "toque"}
          ref={quadro}
          title="Prévia do modelo sem código"
          sandbox="allow-same-origin"
          srcDoc={html}
          onLoad={aoCarregar}
          style={{
            width: largura,
            height: ALTURA / escala,
            transform: escala < 1 ? `scale(${escala})` : undefined,
            transformOrigin: "top left",
          }}
          className={cn("block border-0 bg-white", escala < 1 ? "" : "mx-auto")}
        />
        {editavel && onEscolher && (
          <div
            aria-hidden
            className={cn("absolute inset-0", naMao && "cursor-pointer")}
            onClick={(e) => {
              const el = editavelNoPonto(e);
              const id = el
                ? [...el.classList].find((c) => c.startsWith("mw-e-") && c !== SOBRE)
                : null;
              if (id) onEscolher(id.slice(5));
            }}
            onMouseMove={(e) => marcar(editavelNoPonto(e))}
            onMouseLeave={() => marcar(null)}
            onWheel={(e) => quadro.current?.contentWindow?.scrollBy(e.deltaX, e.deltaY)}
          />
        )}
      </div>
    </CardWf>
  );
}
