import { useEffect, useId, useRef, useState, type KeyboardEvent } from "react";
import { Pencil, Plus, Search, Tag as TagIcon, Trash2 } from "lucide-react";

import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Input } from "@/components/ui/input";
import {
  Aviso,
  BotaoConfirmar,
  BotaoPrincipal,
  BotaoSecundario,
  CabecalhoPagina,
  Destaque,
  CardWf,
  EstadoErro,
  EstadoVazio,
  ListaEsqueleto,
  MensagemErro,
  SemPermissao,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useTags } from "@/hooks/useTags";
import { ApiError, messageFor, type Tag } from "@/lib/api";

const formatDate = (iso: string) => new Intl.DateTimeFormat("pt-BR").format(new Date(iso));
const errorMessage = (error: unknown) =>
  error instanceof ApiError
    ? error.message
    : "Não foi possível salvar. Tente de novo em instantes.";
const isGone = (error: unknown) => error instanceof ApiError && error.code === "P0002";

const ICONE = "grid size-8 place-items-center rounded-lg text-muted-foreground";

export function TagsPage() {
  const { tags, loading, error, retry, create, rename, remove } = useTags();
  const [search, setSearch] = useState("");
  const [creating, setCreating] = useState(false);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [toDelete, setToDelete] = useState<Tag | null>(null);
  const [rowError, setRowError] = useState<{ id: string; message: string } | null>(null);
  const [focusTarget, setFocusTarget] = useState<string | null>(null);
  // P0002: a linha some com a lista recarregada, então o aviso fica acima da lista.
  const [notice, setNotice] = useState<string | null>(null);
  // Botão "Apagar" que abriu a janela: recebe o foco de volta ao cancelar ou fechar com Esc.
  const deleteOpener = useRef<HTMLButtonElement | null>(null);

  // Devolve o foco ao botão de onde a edição saiu (teclado não perde o lugar).
  useEffect(() => {
    if (!focusTarget) return;
    document.getElementById(focusTarget)?.focus();
    setFocusTarget(null);
  }, [focusTarget]);

  const term = search.trim().toLocaleLowerCase("pt-BR");
  const visible = term
    ? tags.filter((t) => t.name.toLocaleLowerCase("pt-BR").includes(term))
    : tags;

  function startCreate() {
    setEditingId(null);
    setRowError(null);
    setNotice(null);
    setCreating(true);
  }

  async function confirmDelete() {
    if (!toDelete) return;
    const tag = toDelete;
    setRowError(null);
    setNotice(null);
    try {
      await remove.mutateAsync(tag.id);
      deleteOpener.current = null;
      setToDelete(null);
      setFocusTarget("busca-tags");
    } catch (err) {
      setToDelete(null);
      if (isGone(err)) {
        deleteOpener.current = null;
        setNotice(errorMessage(err));
        setFocusTarget("busca-tags");
      } else setRowError({ id: tag.id, message: errorMessage(err) });
    }
  }

  const listing = !loading && !error && (tags.length > 0 || creating);

  let body;
  if (loading) {
    body = <ListaEsqueleto linhas={4} rotulo="Carregando tags" />;
  } else if (error) {
    const texto = error instanceof ApiError ? error.message : messageFor(null);
    body =
      error instanceof ApiError && error.code === "42501" ? (
        <SemPermissao texto={texto} />
      ) : (
        <EstadoErro texto={texto} onTentar={retry} />
      );
  } else if (!listing) {
    body = (
      <EstadoVazio
        icone={TagIcon}
        texto="Nenhuma tag ainda. Crie a primeira para organizar seus contatos."
        acao={
          <BotaoPrincipal id="nova-tag" onClick={startCreate}>
            <Plus className="size-4" aria-hidden />
            Nova tag
          </BotaoPrincipal>
        }
      />
    );
  } else {
    body = (
      <>
        <label className="flex h-10 items-center gap-2 rounded-lg border border-input bg-card px-3 focus-within:border-primary">
          <Search className="size-4 text-subtle" strokeWidth={1.5} aria-hidden />
          <span className="sr-only">Buscar tag</span>
          <input
            id="busca-tags"
            type="search"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Buscar tag"
            className="min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-subtle [&::-webkit-search-cancel-button]:appearance-none"
          />
        </label>

        {notice && (
          <Aviso tom="aviso" role="status">
            <span>{notice}</span>
          </Aviso>
        )}

        <CardWf className="overflow-hidden">
          <ul>
            {creating && (
              <li className="border-b">
                <TagNameEditor
                  label="Nome da nova tag"
                  initial={search.trim()}
                  onSave={async (name) => {
                    const id = await create.mutateAsync(name);
                    setCreating(false);
                    setSearch("");
                    setFocusTarget(`renomear-${id}`);
                  }}
                  onCancel={() => {
                    setCreating(false);
                    setFocusTarget("nova-tag");
                  }}
                />
              </li>
            )}

            {visible.map((tag) => (
              <li key={tag.id} className="border-b last:border-b-0">
                {editingId === tag.id ? (
                  <TagNameEditor
                    label={`Novo nome para a tag ${tag.name}`}
                    initial={tag.name}
                    onSave={async (name) => {
                      if (name === tag.name) {
                        setEditingId(null);
                        setFocusTarget(`renomear-${tag.id}`);
                        return;
                      }
                      try {
                        await rename.mutateAsync({ id: tag.id, name });
                      } catch (err) {
                        if (!isGone(err)) throw err;
                        setNotice(errorMessage(err));
                        setEditingId(null);
                        setFocusTarget("busca-tags");
                        return;
                      }
                      setEditingId(null);
                      setFocusTarget(`renomear-${tag.id}`);
                    }}
                    onCancel={() => {
                      setEditingId(null);
                      setFocusTarget(`renomear-${tag.id}`);
                    }}
                  />
                ) : (
                  <div className="flex flex-col gap-1 px-5 py-3">
                    <div className="flex items-center gap-3">
                      <span className="inline-flex h-6 min-w-0 items-center rounded-chip bg-lavender px-2.5 text-[13px] font-medium text-primary">
                        <span className="truncate">{tag.name}</span>
                      </span>
                      <span className="flex-1 font-mono text-xs text-subtle">
                        <span className="sr-only">Criada em </span>
                        <time dateTime={tag.created_at}>{formatDate(tag.created_at)}</time>
                      </span>
                      <div className="flex gap-1">
                        <button
                          id={`renomear-${tag.id}`}
                          type="button"
                          aria-label={`Renomear a tag ${tag.name}`}
                          onClick={() => {
                            setCreating(false);
                            setRowError(null);
                            setEditingId(tag.id);
                          }}
                          className={cn(ICONE, "hover:bg-muted hover:text-foreground", foco)}
                        >
                          <Pencil className="size-4" strokeWidth={1.5} aria-hidden />
                        </button>
                        <button
                          type="button"
                          aria-label={`Apagar a tag ${tag.name}`}
                          onClick={(e) => {
                            setRowError(null);
                            deleteOpener.current = e.currentTarget;
                            setToDelete(tag);
                          }}
                          className={cn(
                            ICONE,
                            "hover:bg-destructive-soft hover:text-destructive",
                            foco,
                          )}
                        >
                          <Trash2 className="size-4" strokeWidth={1.5} aria-hidden />
                        </button>
                      </div>
                    </div>
                    {rowError?.id === tag.id && (
                      <MensagemErro alerta>{rowError.message}</MensagemErro>
                    )}
                  </div>
                )}
              </li>
            ))}

            {term && visible.length === 0 && (
              <li className="px-5 py-8 text-center text-muted-foreground">
                Nenhuma tag com esse nome.
              </li>
            )}
          </ul>
        </CardWf>
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[720px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Configurações"
        titulo={<Destaque>Tags</Destaque>}
        apoio="Organize seus contatos com tags. Elas aparecem na caixa de entrada e nos fluxos."
        acao={
          listing && (
            <BotaoPrincipal id="nova-tag" onClick={startCreate} disabled={creating}>
              <Plus className="size-4" aria-hidden />
              Nova tag
            </BotaoPrincipal>
          )
        }
      />
      {body}

      {/* Durante a remoção a janela não fecha; clicar fora já não fecha no AlertDialog. */}
      <AlertDialog
        open={toDelete !== null}
        onOpenChange={(open) => !open && !remove.isPending && setToDelete(null)}
      >
        <AlertDialogContent
          className="max-w-[440px] rounded-panel border-0 bg-card shadow-modal"
          onEscapeKeyDown={(e) => remove.isPending && e.preventDefault()}
          onCloseAutoFocus={(e) => {
            e.preventDefault();
            const opener = deleteOpener.current;
            deleteOpener.current = null;
            if (opener?.isConnected) opener.focus();
          }}
        >
          <AlertDialogHeader>
            <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
              Apagar a tag?
            </AlertDialogTitle>
            <AlertDialogDescription>
              A tag sai de todos os contatos. Essa ação não pode ser desfeita.
            </AlertDialogDescription>
            <p className="font-medium">{toDelete?.name}</p>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel className="rounded-lg" disabled={remove.isPending}>
              Cancelar
            </AlertDialogCancel>
            {/* Sem AlertDialogAction: ele fecharia a janela antes de o apagar terminar. */}
            {/* Ocupado, o foco volta ao botão se sair (clicar no fundo tira o foco sem fechar a janela). */}
            <BotaoConfirmar
              destrutivo
              onClick={confirmDelete}
              carregando={remove.isPending}
              onBlur={(e) => {
                if (!remove.isPending) return;
                const button = e.currentTarget;
                requestAnimationFrame(() => {
                  if (button.isConnected && button.getAttribute("aria-busy") === "true")
                    button.focus();
                });
              }}
            >
              Apagar
            </BotaoConfirmar>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}

function TagNameEditor({
  label,
  initial,
  onSave,
  onCancel,
}: {
  label: string;
  initial: string;
  onSave: (name: string) => Promise<void>;
  onCancel: () => void;
}) {
  const [name, setName] = useState(initial);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const inputRef = useRef<HTMLInputElement>(null);
  const errorId = useId();

  // Depois do erro o campo volta a ficar ativo; só então dá para devolver o foco (Esc e Enter seguem valendo).
  useEffect(() => {
    if (error) inputRef.current?.focus();
  }, [error]);

  async function save() {
    setSaving(true);
    setError(null);
    try {
      await onSave(name.trim());
    } catch (err) {
      setError(errorMessage(err));
      setSaving(false);
    }
  }

  function handleKeyDown(event: KeyboardEvent<HTMLInputElement>) {
    if (event.key === "Enter") {
      event.preventDefault();
      void save();
    } else if (event.key === "Escape") {
      event.preventDefault();
      onCancel();
    }
  }

  return (
    <div className="flex flex-col gap-1.5 px-5 py-3">
      <div className="flex gap-2">
        <Input
          ref={inputRef}
          autoFocus
          aria-label={label}
          aria-invalid={Boolean(error)}
          aria-describedby={error ? errorId : undefined}
          placeholder="Nome da tag"
          value={name}
          disabled={saving}
          onChange={(e) => setName(e.target.value)}
          onKeyDown={handleKeyDown}
          className={cn(campo, "h-9")}
        />
        <BotaoSecundario type="button" className="h-9" onClick={onCancel} disabled={saving}>
          Cancelar
        </BotaoSecundario>
        <BotaoPrincipal type="button" className="h-9" onClick={save} carregando={saving}>
          Salvar
        </BotaoPrincipal>
      </div>
      {error && <MensagemErro id={errorId}>{error}</MensagemErro>}
    </div>
  );
}
