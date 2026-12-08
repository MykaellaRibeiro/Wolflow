// Filtros da lista de contatos, no molde do FiltrosCaixa: busca e tags.
import { useState } from "react";
import { Check, Plus, Search, X } from "lucide-react";

import { Command, CommandInput, CommandItem, CommandList } from "@/components/ui/command";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { BotaoSecundario, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useTags } from "@/hooks/useTags";
import { ApiError, CONTACTS_SEARCH_MAX, messageFor } from "@/lib/api";

// A contacts_list aceita até 50 tags no filtro.
const MAX_TAGS = 50;
const LIMITE_TAGS = "Você pode filtrar por até 50 tags.";

export function FiltrosContatos({
  busca,
  onBusca,
  tagIds,
  onTags,
  filtrando,
  onLimpar,
}: {
  busca: string;
  onBusca: (texto: string) => void;
  tagIds: string[];
  onTags: (ids: string[]) => void;
  filtrando: boolean;
  onLimpar: () => void;
}) {
  return (
    <div className="flex flex-wrap items-center gap-2">
      <label className="flex h-9 min-w-0 flex-[1_1_240px] items-center gap-2 rounded-lg border border-input bg-card px-3 focus-within:border-primary">
        <Search className="size-[15px] shrink-0 text-subtle" strokeWidth={1.5} aria-hidden />
        <span className="sr-only">Buscar contato por nome, e-mail ou telefone</span>
        <input
          type="search"
          value={busca}
          maxLength={CONTACTS_SEARCH_MAX}
          onChange={(e) => onBusca(e.target.value.slice(0, CONTACTS_SEARCH_MAX))}
          placeholder="Buscar por nome, e-mail ou telefone"
          className="min-w-0 flex-1 bg-transparent text-[13px] outline-none placeholder:text-subtle [&::-webkit-search-cancel-button]:appearance-none"
        />
      </label>

      <div className="flex min-h-9 items-center gap-2" role="group" aria-label="Filtrar por tags">
        <span className="text-[13px] font-medium text-muted-foreground">Tags</span>
        <FiltroTags selected={tagIds} onChange={onTags} />
      </div>

      {filtrando && (
        <button
          type="button"
          onClick={onLimpar}
          className={cn(
            "h-9 cursor-pointer rounded-lg px-2.5 text-[13px] font-medium text-primary hover:bg-lavender",
            foco,
          )}
        >
          Limpar filtros
        </button>
      )}
    </div>
  );
}

// Seletor de tags só do filtro, no visual do TagPicker (chips lavanda com "×" e "+ Tag" tracejado), sem criar
// tag. Com 50 escolhidas, as outras ficam desabilitadas; tirar uma tag continua possível.
function FiltroTags({
  selected,
  onChange,
}: {
  selected: string[];
  onChange: (ids: string[]) => void;
}) {
  const { tags, loading, error, retry } = useTags();
  const [open, setOpen] = useState(false);
  const [search, setSearch] = useState("");

  const lower = search.trim().toLocaleLowerCase("pt-BR");
  const visible = lower
    ? tags.filter((t) => t.name.toLocaleLowerCase("pt-BR").includes(lower))
    : tags;
  const chosen = tags.filter((t) => selected.includes(t.id));
  const cheio = selected.length >= MAX_TAGS;

  const toggle = (id: string) => {
    if (selected.includes(id)) onChange(selected.filter((s) => s !== id));
    else if (!cheio) onChange([...selected, id]);
  };

  return (
    <div className="flex flex-wrap items-center gap-1.5">
      {chosen.length > 0 && (
        <ul className="flex flex-wrap gap-1.5" aria-label="Tags selecionadas">
          {chosen.map((tag) => (
            <li
              key={tag.id}
              className="inline-flex h-[26px] items-center gap-0.5 rounded-chip bg-lavender pl-2.5 pr-1 text-xs font-medium text-primary"
            >
              {tag.name}
              <button
                type="button"
                onClick={() => toggle(tag.id)}
                aria-label={`Tirar a tag ${tag.name}`}
                className={cn("grid size-5 cursor-pointer place-items-center rounded-sm", foco)}
              >
                <X className="size-3" aria-hidden />
              </button>
            </li>
          ))}
        </ul>
      )}

      <Popover
        open={open}
        onOpenChange={(next) => {
          setOpen(next);
          if (!next) setSearch("");
        }}
      >
        <PopoverTrigger asChild>
          <button
            type="button"
            disabled={loading}
            className={cn(
              "inline-flex h-[26px] cursor-pointer items-center gap-1 rounded-chip border border-dashed border-border-strong px-2.5 text-xs font-medium text-muted-foreground disabled:cursor-not-allowed disabled:opacity-50",
              foco,
            )}
          >
            <Plus className="size-3" aria-hidden />
            {chosen.length ? "Editar tags" : "Adicionar tags"}
          </button>
        </PopoverTrigger>
        <PopoverContent align="start" className="w-72 rounded-xl border-0 bg-card p-0 shadow-modal">
          <Command shouldFilter={false} label="Tags" className="rounded-xl bg-card">
            <CommandInput placeholder="Buscar tag" value={search} onValueChange={setSearch} />
            {cheio && (
              <p role="status" className="border-b px-3 py-2 text-[13px] text-muted-foreground">
                {LIMITE_TAGS}
              </p>
            )}
            <CommandList label="Tags disponíveis">
              {error && (
                <div role="alert" className="flex flex-col gap-2 p-3">
                  <MensagemErro>
                    {error instanceof ApiError ? error.message : messageFor(null)}
                  </MensagemErro>
                  <BotaoSecundario className="h-8 self-start px-3 text-[13px]" onClick={retry}>
                    Tentar de novo
                  </BotaoSecundario>
                </div>
              )}
              {visible.map((tag) => {
                const isOn = selected.includes(tag.id);
                return (
                  <CommandItem
                    key={tag.id}
                    value={tag.id}
                    disabled={cheio && !isOn}
                    onSelect={() => toggle(tag.id)}
                  >
                    <Check className={isOn ? "visible" : "invisible"} aria-hidden />
                    <span className="truncate">{tag.name}</span>
                    <span className="sr-only">{isOn ? ", selecionada" : ""}</span>
                  </CommandItem>
                );
              })}
              {!error && !lower && tags.length === 0 && (
                <p className="px-2 py-3 text-[13px] text-muted-foreground">Nenhuma tag ainda.</p>
              )}
            </CommandList>
          </Command>
        </PopoverContent>
      </Popover>
    </div>
  );
}
