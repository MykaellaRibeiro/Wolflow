// "Textos e links" (B26a; email-2.md:51): uma linha por editável na ordem do modelo, com o ícone do tipo, o texto
// resumido e o link (ou "Sem link"). Texto (B26f, email-7.md): o link só aparece quando tem; texto sem link fica sem a
// linha do link. Para quem edita, cada linha é um botão que abre o painel (o caminho de teclado da
// prévia). Os avisos ficam em cima, cada um clicável quando aponta um item.
import { useId } from "react";
import { Image, MousePointerClick, Type, type LucideIcon } from "lucide-react";

import { Aviso, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { nomeDoTipo, resumo, textoDoAviso } from "@/components/email-templates/rotulosEditaveis";
import type { AvisoEditavel, TemplateEditavel } from "@/lib/api";

const ICONE: Record<TemplateEditavel["tipo"], LucideIcon> = {
  texto: Type,
  botao: MousePointerClick,
  imagem: Image,
};

export function ListaEditaveis({
  items,
  avisos,
  onEscolher,
}: {
  items: TemplateEditavel[];
  avisos: AvisoEditavel[];
  /** Quem edita: a linha e o aviso abrem o painel. Sem isso, a lista só mostra. */
  onEscolher?: ((id: string) => void) | undefined;
}) {
  const titulo = useId();
  const existe = (id: string) => items.some((i) => i.id === id);
  return (
    <section className="flex min-w-0 flex-col gap-3" aria-labelledby={titulo}>
      <h2 id={titulo} className="text-[15px] font-semibold">
        Textos e links
      </h2>
      {avisos.length > 0 && (
        <ul className="flex flex-col gap-2" aria-label="Avisos do modelo">
          {avisos.map((a, i) => (
            <li key={`${a.type}-${a.id}-${i}`}>
              <Aviso tom="aviso">
                {onEscolher && a.id && existe(a.id) ? (
                  <button
                    type="button"
                    onClick={() => onEscolher(a.id)}
                    className={cn(
                      "rounded-sm text-left underline-offset-2 [overflow-wrap:anywhere] hover:underline",
                      foco,
                    )}
                  >
                    {textoDoAviso(a)}
                  </button>
                ) : (
                  <p className="[overflow-wrap:anywhere]">{textoDoAviso(a)}</p>
                )}
              </Aviso>
            </li>
          ))}
        </ul>
      )}
      {items.length === 0 ? (
        <p className="text-sm text-muted-foreground">
          Este modelo não tem texto, botão nem imagem para editar sem código.
        </p>
      ) : (
        <ol
          className="flex flex-col overflow-hidden rounded-card border"
          aria-label="Itens do modelo"
        >
          {items.map((item) => {
            const Icone = ICONE[item.tipo];
            const principal =
              item.tipo === "imagem"
                ? "Imagem"
                : item.texto?.trim()
                  ? resumo(item.texto)
                  : "Sem texto";
            const conteudo = (
              <>
                <Icone
                  className="mt-0.5 size-4 shrink-0 text-subtle"
                  strokeWidth={1.6}
                  aria-hidden
                />
                <span className="flex min-w-0 flex-col gap-0.5">
                  <span className="sr-only">{nomeDoTipo(item.tipo)}: </span>
                  <span className="text-sm [overflow-wrap:anywhere]">{principal}</span>
                  {(item.tipo !== "texto" || item.link) && (
                    <span className="font-mono text-xs text-subtle [overflow-wrap:anywhere]">
                      {item.link ?? "Sem link"}
                    </span>
                  )}
                </span>
              </>
            );
            return (
              <li key={item.id} className="border-b last:border-b-0">
                {onEscolher ? (
                  <button
                    type="button"
                    onClick={() => onEscolher(item.id)}
                    className={cn(
                      "flex w-full items-start gap-3 px-3.5 py-3 text-left hover:bg-primary/[0.04]",
                      foco,
                    )}
                  >
                    {conteudo}
                  </button>
                ) : (
                  <div className="flex items-start gap-3 px-3.5 py-3">{conteudo}</div>
                )}
              </li>
            );
          })}
        </ol>
      )}
    </section>
  );
}
