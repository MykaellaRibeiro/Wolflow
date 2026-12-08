import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import {
  Outlet,
  Link,
  createRootRouteWithContext,
  useRouter,
  HeadContent,
  Scripts,
  type ErrorComponentProps,
} from "@tanstack/react-router";
import { useEffect, type ReactNode } from "react";
import { SearchX } from "lucide-react";

import { CardWf, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";

import appCss from "../styles.css?url";
import { reportLovableError } from "../lib/lovable-error-reporting";

// Endereço que não existe: o mesmo cartão do descadastro (ícone em lavanda, título serifado) com o próximo passo e o
// link para o Painel. Fica fora da casca do app e segue o tema da página.
function NotFoundComponent() {
  return (
    <main className="flex min-h-dvh items-center justify-center bg-background px-4 py-[clamp(32px,8vh,96px)] text-foreground">
      <CardWf className="flex w-full max-w-[480px] flex-col items-center gap-5 rounded-panel px-6 py-[clamp(28px,6vw,48px)] text-center">
        <span className="grid size-12 place-items-center rounded-xl bg-lavender text-primary">
          <SearchX className="size-[22px]" strokeWidth={1.5} aria-hidden />
        </span>
        <h1 className="font-display text-[clamp(28px,6vw,34px)] font-normal leading-tight text-title">
          Página não encontrada.
        </h1>
        <p className="text-pretty text-[15px] text-muted-foreground">
          Volte para o{" "}
          <Link
            to="/dashboard"
            className={cn(
              "rounded-sm font-medium text-primary underline underline-offset-4 hover:no-underline",
              foco,
            )}
          >
            Painel
          </Link>
          .
        </p>
      </CardWf>
    </main>
  );
}

function ErrorComponent({ error, reset }: ErrorComponentProps) {
  console.error(error);
  const router = useRouter();
  useEffect(() => {
    reportLovableError(error, { boundary: "tanstack_root_error_component" });
  }, [error]);

  return (
    <div className="flex min-h-screen items-center justify-center bg-background px-4">
      <div className="max-w-md text-center">
        <h1 className="text-xl font-semibold tracking-tight text-foreground">
          Não foi possível carregar esta página.
        </h1>
        <div className="mt-6 flex flex-wrap justify-center gap-2">
          <button
            onClick={() => {
              router.invalidate();
              reset();
            }}
            className="inline-flex items-center justify-center rounded-md bg-primary px-4 py-2 text-sm font-medium text-primary-foreground transition-colors hover:bg-primary/90"
          >
            Tentar de novo
          </button>
          <a
            href="/"
            className="inline-flex items-center justify-center rounded-md border border-input bg-background px-4 py-2 text-sm font-medium text-foreground transition-colors hover:bg-accent"
          >
            Ir para o início
          </a>
        </div>
      </div>
    </div>
  );
}

export const Route = createRootRouteWithContext<{ queryClient: QueryClient }>()({
  // Links públicos /l/...: sem descrição nem cartão de rede social (og:, twitter:), para o WhatsApp e o Instagram não
  // montarem uma prévia com o texto do app; ficam só o título e o endereço. As demais páginas seguem como estavam.
  head: ({ matches }) => ({
    meta: [
      { charSet: "utf-8" },
      { name: "viewport", content: "width=device-width, initial-scale=1" },
      { title: "Lovable App" },
      ...(matches.some((m) => m.routeId.startsWith("/l/"))
        ? []
        : [
            { name: "description", content: "Lovable Generated Project" },
            { name: "author", content: "Lovable" },
            { property: "og:title", content: "Lovable App" },
            { property: "og:description", content: "Lovable Generated Project" },
            { property: "og:type", content: "website" },
            { name: "twitter:card", content: "summary_large_image" },
            { name: "twitter:site", content: "@Lovable" },
          ]),
    ],
    links: [
      {
        rel: "stylesheet",
        href: appCss,
      },
      // Fontes do docs/design/DESIGN.md: Inter 400 a 800 e JetBrains Mono 400 e 500; Newsreader 400 e 500
      // (normal e itálico) para os títulos, no lugar da Hardcover da marca.
      { rel: "preconnect", href: "https://fonts.googleapis.com" },
      { rel: "preconnect", href: "https://fonts.gstatic.com", crossOrigin: "anonymous" },
      {
        rel: "stylesheet",
        href: "https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700;800&family=JetBrains+Mono:wght@400;500&family=Newsreader:ital,opsz,wght@0,6..72,400;0,6..72,500;1,6..72,400;1,6..72,500&display=swap",
      },
      // Favicon: o símbolo da marca (public/brand); o .ico fica para navegador sem SVG.
      { rel: "icon", href: "/brand/wolflow-simbolo.svg", type: "image/svg+xml" },
      { rel: "alternate icon", href: "/favicon.ico", type: "image/x-icon" },
    ],
  }),
  shellComponent: RootShell,
  component: RootComponent,
  notFoundComponent: NotFoundComponent,
  errorComponent: ErrorComponent,
});

function RootShell({ children }: { children: ReactNode }) {
  return (
    <html lang="pt-BR">
      <head>
        <HeadContent />
      </head>
      <body>
        {children}
        <Scripts />
      </body>
    </html>
  );
}

function RootComponent() {
  const { queryClient } = Route.useRouteContext();

  return (
    <QueryClientProvider client={queryClient}>
      {/* Required: nested routes render here. Removing <Outlet /> breaks all child routes. */}
      <Outlet />
    </QueryClientProvider>
  );
}
