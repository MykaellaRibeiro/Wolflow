import { useState } from "react";
import { Check, Plus, X } from "lucide-react";

import { Command, CommandInput, CommandItem, CommandList } from "@/components/ui/command";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { BotaoSecundario, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useTags } from "@/hooks/useTags";
import { ApiError, messageFor } from "@/lib/api";

// Escolhe tags do workspace ativo. Só devolve a seleção (ids); não grava vínculo com contato.
// Visual dos chips do docs/design/Conversa.tsx: lavanda com "×" e "+ Tag" tracejado.
export function TagPicker({
  selected,
  onChange,
}: {
  selected: string[];
  onChange: (ids: string[]) => void;
}) {
  const { tags, loading, error: listError, retry, create } = useTags();
  const [open, setOpen] = useState(false);
  const [search, setSearch] = useState("");
  const [error, setError] = useState<string | null>(null);

  const term = search.trim();
  const lower = term.toLocaleLowerCase("pt-BR");
  const visible = lower
    ? tags.filter((t) => t.name.toLocaleLowerCase("pt-BR").includes(lower))
    : tags;
  const exists = tags.some((t) => t.name.toLocaleLowerCase("pt-BR") === lower);
  const chosen = tags.filter((t) => selected.includes(t.id));

  const toggle = (id: string) =>
    onChange(selected.includes(id) ? selected.filter((s) => s !== id) : [...selected, id]);

  async function createAndSelect() {
    setError(null);
    try {
      const id = await create.mutateAsync(term);
      onChange([...selected, id]);
      setSearch("");
    } catch (err) {
      setError(
        err instanceof ApiError
          ? err.message
          : "Não foi possível salvar. Tente de novo em instantes.",
      );
    }
  }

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
          if (!next) {
            setSearch("");
            setError(null);
          }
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
            <CommandInput
              placeholder="Buscar ou criar tag"
              value={search}
              onValueChange={(value) => {
                setSearch(value);
                setError(null);
              }}
            />
            <CommandList label="Tags disponíveis">
              {listError && (
                <div role="alert" className="flex flex-col gap-2 p-3">
                  <MensagemErro>
                    {listError instanceof ApiError ? listError.message : messageFor(null)}
                  </MensagemErro>
                  <BotaoSecundario className="h-8 self-start px-3 text-[13px]" onClick={retry}>
                    Tentar de novo
                  </BotaoSecundario>
                </div>
              )}
              {visible.map((tag) => {
                const isOn = selected.includes(tag.id);
                return (
                  <CommandItem key={tag.id} value={tag.id} onSelect={() => toggle(tag.id)}>
                    <Check className={isOn ? "visible" : "invisible"} aria-hidden />
                    <span className="truncate">{tag.name}</span>
                    <span className="sr-only">{isOn ? ", selecionada" : ""}</span>
                  </CommandItem>
                );
              })}
              {!listError && term && !exists && (
                <CommandItem
                  value={`criar:${term}`}
                  onSelect={createAndSelect}
                  disabled={create.isPending}
                >
                  <Plus aria-hidden />
                  <span className="truncate">Criar tag "{term}"</span>
                </CommandItem>
              )}
              {!listError && !term && tags.length === 0 && (
                <p className="px-2 py-3 text-[13px] text-muted-foreground">
                  Nenhuma tag ainda. Digite um nome para criar.
                </p>
              )}
            </CommandList>
          </Command>
          {error && (
            <div className="border-t p-3">
              <MensagemErro alerta>{error}</MensagemErro>
            </div>
          )}
        </PopoverContent>
      </Popover>
    </div>
  );
}
