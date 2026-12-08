// Filtros da caixa (docs/design/CaixaEntrada.tsx): conta, tags (TagPicker), busca e canal.
// WhatsApp e e-mail aparecem como "em breve".
import { Check, ChevronDown, Search } from "lucide-react";

import { TagPicker } from "@/components/contacts/TagPicker";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuRadioGroup,
  DropdownMenuRadioItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import type { IgAccount } from "@/lib/api";

export const BUSCA_MAX = 100;
const TODAS = "todas";

export function FiltrosCaixa({
  contas,
  contaId,
  onConta,
  tagIds,
  onTags,
  busca,
  onBusca,
}: {
  contas: IgAccount[];
  contaId: string | null;
  onConta: (id: string | null) => void;
  tagIds: string[];
  onTags: (ids: string[]) => void;
  busca: string;
  onBusca: (texto: string) => void;
}) {
  const conta = contas.find((c) => c.id === contaId) ?? null;

  return (
    <div className="flex flex-wrap items-center gap-2">
      <DropdownMenu>
        <DropdownMenuTrigger asChild>
          <button
            type="button"
            aria-label={`Conta do Instagram: ${conta ? `@${conta.username}` : "todas as contas"}`}
            className={cn(
              "flex h-9 max-w-full cursor-pointer items-center gap-2 rounded-lg border border-border-strong bg-card px-3 text-[13px] font-medium hover:border-primary",
              foco,
            )}
          >
            <span className="truncate">{conta ? `@${conta.username}` : "Todas as contas"}</span>
            <ChevronDown className="size-3.5 shrink-0" aria-hidden />
          </button>
        </DropdownMenuTrigger>
        <DropdownMenuContent
          align="start"
          className="min-w-[220px] rounded-xl border-0 bg-card p-1 shadow-modal"
        >
          <DropdownMenuRadioGroup
            value={contaId ?? TODAS}
            onValueChange={(v) => onConta(v === TODAS ? null : v)}
          >
            {[
              { id: TODAS, rotulo: "Todas as contas" },
              ...contas.map((c) => ({ id: c.id, rotulo: `@${c.username}` })),
            ].map((o) => (
              <DropdownMenuRadioItem
                key={o.id}
                value={o.id}
                className="cursor-pointer gap-2 rounded-md py-2 pl-2 text-[13px] focus:bg-lavender focus:text-foreground [&>span:first-child]:hidden"
              >
                <Check
                  className={cn("size-3.5", (contaId ?? TODAS) === o.id ? "visible" : "invisible")}
                  aria-hidden
                />
                <span className="truncate">{o.rotulo}</span>
              </DropdownMenuRadioItem>
            ))}
          </DropdownMenuRadioGroup>
        </DropdownMenuContent>
      </DropdownMenu>

      <div className="flex min-h-9 items-center gap-2" role="group" aria-label="Filtrar por tags">
        <span className="text-[13px] font-medium text-muted-foreground">Tags</span>
        <TagPicker selected={tagIds} onChange={onTags} />
      </div>

      <label className="flex h-9 min-w-0 flex-[1_1_200px] items-center gap-2 rounded-lg border border-input bg-card px-3 focus-within:border-primary">
        <Search className="size-[15px] shrink-0 text-subtle" strokeWidth={1.5} aria-hidden />
        <span className="sr-only">Buscar conversa por nome ou @</span>
        <input
          type="search"
          value={busca}
          maxLength={BUSCA_MAX}
          onChange={(e) => onBusca(e.target.value.slice(0, BUSCA_MAX))}
          placeholder="Buscar por nome ou @"
          className="min-w-0 flex-1 bg-transparent text-[13px] outline-none placeholder:text-subtle [&::-webkit-search-cancel-button]:appearance-none"
        />
      </label>

      <div className="flex gap-1 rounded-lg bg-muted p-[3px]" aria-label="Canal">
        <span className="flex h-[30px] items-center rounded-md bg-card px-2.5 text-xs font-medium shadow-card">
          Instagram
        </span>
        {["WhatsApp", "E-mail"].map((c) => (
          <span key={c} className="flex h-[30px] items-center gap-1.5 px-2.5 text-xs text-subtle">
            {c}
            <span className="font-mono text-[10px]">em breve</span>
          </span>
        ))}
      </div>
    </div>
  );
}
