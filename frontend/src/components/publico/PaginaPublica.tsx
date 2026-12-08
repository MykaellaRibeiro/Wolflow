// Layout de página pública (sem login): sem menu nem cabeçalho do app, conteúdo centralizado e rodapé discreto.
// Quem abre não é usuário do WolFlow, por isso a página é neutra. Segue o tema claro ou escuro do sistema da pessoa
// (a classe .dark só no contêiner da página, sem mexer no resto). Serve para páginas curtas (descadastro) e para
// textos longos (privacidade, exclusão de dados): com largura="leitura", a coluna tem largura de linha confortável
// e os títulos e listas do texto ganham o estilo de leitura. noindex e no-referrer ficam em cabecaPublica (cabeca.ts).
import { useSyncExternalStore, type ReactNode } from "react";

import { cn } from "@/components/wolflow/cn";

const ESCURO = "(prefers-color-scheme: dark)";

function assinarTema(aviso: () => void) {
  const m = window.matchMedia(ESCURO);
  m.addEventListener("change", aviso);
  return () => m.removeEventListener("change", aviso);
}
const temaEscuro = () => window.matchMedia(ESCURO).matches;

// Texto longo: títulos serifados, parágrafos e listas com entrelinha de leitura.
const LEITURA =
  "[&_h1]:font-display [&_h1]:text-[clamp(30px,4vw,40px)] [&_h1]:font-normal [&_h1]:leading-[1.1] [&_h1]:text-title [&_h2]:mt-10 [&_h2]:font-display [&_h2]:text-[24px] [&_h2]:font-normal [&_h2]:leading-tight [&_h2]:text-title [&_h3]:mt-6 [&_h3]:text-[17px] [&_h3]:font-semibold [&_p]:mt-4 [&_p]:text-[15px] [&_p]:leading-relaxed [&_ul]:mt-4 [&_ul]:list-disc [&_ul]:space-y-2 [&_ul]:pl-5 [&_ol]:mt-4 [&_ol]:list-decimal [&_ol]:space-y-2 [&_ol]:pl-5 [&_li]:text-[15px] [&_li]:leading-relaxed [&_a]:text-primary [&_a]:underline";

export function PaginaPublica({
  children,
  largura = "curta",
}: {
  children: ReactNode;
  /** curta: um cartão centralizado (até 480 px). leitura: coluna de texto longo (até 68 caracteres por linha). */
  largura?: "curta" | "leitura";
}) {
  const escuro = useSyncExternalStore(assinarTema, temaEscuro, () => false);
  return (
    <div
      className={cn(
        "flex min-h-dvh flex-col bg-background text-foreground [color-scheme:light]",
        escuro && "dark [color-scheme:dark]",
      )}
    >
      <main
        className={cn(
          "mx-auto flex w-full flex-1 flex-col px-4 py-[clamp(32px,8vh,96px)]",
          largura === "curta" ? "max-w-[480px] justify-center" : cn("max-w-[68ch]", LEITURA),
        )}
      >
        {children}
      </main>
      <footer className="px-4 pb-6 text-center text-xs text-muted-foreground">
        Made by WolfLabs
      </footer>
    </div>
  );
}
