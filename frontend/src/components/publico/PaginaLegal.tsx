// Layout das páginas legais públicas (privacidade, termos, exclusão de dados): fora do layout com login, sem menu do
// app, como o descadastro. Sempre no tema claro, como /resultados: é texto para ler e para a revisão da Meta, e não
// muda com o modo escuro de quem abre. Cabeçalho com o logo, título, o resumo em inglês (exigido pela Meta), o texto em
// coluna de leitura e, no rodapé, os links entre as três páginas.
import type { ReactNode } from "react";
import { Link } from "@tanstack/react-router";

import { Logo } from "@/components/brand/Logo";
import { foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";

const LEITURA =
  "[&_h2]:mt-10 [&_h2]:font-display [&_h2]:text-[24px] [&_h2]:font-normal [&_h2]:leading-tight [&_h2]:text-title [&_p]:mt-4 [&_p]:text-[15px] [&_p]:leading-relaxed [&_ul]:mt-4 [&_ul]:list-disc [&_ul]:space-y-2 [&_ul]:pl-5 [&_ol]:mt-4 [&_ol]:list-decimal [&_ol]:space-y-2 [&_ol]:pl-5 [&_li]:text-[15px] [&_li]:leading-relaxed [&_a]:rounded-sm [&_a]:text-primary [&_a]:underline [&_a]:underline-offset-2 [&_a:focus-visible]:outline-none [&_a:focus-visible]:ring-2 [&_a:focus-visible]:ring-ring";

const PAGINAS = [
  { to: "/privacidade", rotulo: "Privacidade" },
  { to: "/termos", rotulo: "Termos de uso" },
  { to: "/exclusao-de-dados", rotulo: "Exclusão de dados" },
] as const;

export function PaginaLegal({
  titulo,
  resumoEn,
  children,
}: {
  titulo: string;
  /** Resumo em inglês, logo abaixo do título. */
  resumoEn: string;
  children: ReactNode;
}) {
  return (
    <div className="flex min-h-dvh flex-col bg-background text-foreground [color-scheme:light]">
      <header className="border-b bg-cabecalho">
        <div className="mx-auto flex h-14 w-full max-w-[68ch] items-center px-4">
          <Logo variante="conjunto" />
        </div>
      </header>
      <main
        className={cn("mx-auto w-full max-w-[68ch] flex-1 px-4 py-[clamp(32px,7vh,80px)]", LEITURA)}
      >
        <h1 className="font-display text-[clamp(30px,4vw,40px)] font-normal leading-[1.1] text-title">
          {titulo}
        </h1>
        <div
          lang="en"
          className="mt-6 rounded-xl border border-border bg-card p-4 text-[13px] leading-relaxed text-muted-foreground"
        >
          <span className="font-semibold text-foreground">English summary: </span>
          {resumoEn}
        </div>
        {children}
      </main>
      <footer className="flex flex-col items-center gap-3 border-t px-4 pb-6 pt-5 text-xs text-muted-foreground">
        <nav aria-label="Páginas legais">
          <ul className="flex flex-wrap justify-center gap-x-5 gap-y-2">
            {PAGINAS.map((p) => (
              <li key={p.to}>
                <Link
                  to={p.to}
                  className={cn("rounded-sm underline-offset-2 hover:underline", foco)}
                  activeProps={{ className: "font-medium text-foreground" }}
                >
                  {p.rotulo}
                </Link>
              </li>
            ))}
          </ul>
        </nav>
        <span>Made by WolfLabs</span>
      </footer>
    </div>
  );
}
