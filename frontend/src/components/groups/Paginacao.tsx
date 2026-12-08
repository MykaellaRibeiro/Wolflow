import { ChevronLeft, ChevronRight } from "lucide-react";

import { BotaoSecundario } from "@/components/wolflow/base";

// Anterior / Página n / Próxima, como na lista de fluxos. Some quando só há uma página.
export function Paginacao({
  rotulo,
  page,
  hasMore,
  fetching,
  onPage,
}: {
  rotulo: string;
  page: number;
  hasMore: boolean;
  fetching: boolean;
  onPage: (page: number) => void;
}) {
  if (page === 0 && !hasMore) return null;
  return (
    <nav aria-label={rotulo} className="flex items-center justify-between gap-3">
      <BotaoSecundario
        className="h-8 gap-1 px-3 text-[13px]"
        disabled={page === 0 || fetching}
        onClick={() => onPage(page - 1)}
      >
        <ChevronLeft className="size-4" strokeWidth={1.6} aria-hidden />
        Anterior
      </BotaoSecundario>
      <span className="font-mono text-xs text-subtle" aria-live="polite">
        Página {page + 1}
      </span>
      <BotaoSecundario
        className="h-8 gap-1 px-3 text-[13px]"
        disabled={!hasMore || fetching}
        onClick={() => onPage(page + 1)}
      >
        Próxima
        <ChevronRight className="size-4" strokeWidth={1.6} aria-hidden />
      </BotaoSecundario>
    </nav>
  );
}
