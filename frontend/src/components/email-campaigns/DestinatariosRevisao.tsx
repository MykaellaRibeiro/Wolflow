// "Quem vai receber" na revisão da campanha nova de e-mail (B31, Manywolf docs/lovable-prompts/email-8.md Parte 2):
// recolhida por padrão; aberta, a busca no nome e no e-mail (300 ms; volta para a 1ª página), 50 por página pelo
// cursor e a caixa de cada contato (marcada vai, desmarcada fica de fora). Os tirados ficam na página da campanha
// (contact_id → e-mail) e vão no Confirmar, antes de agendar.
import { useId, useState } from "react";
import { ChevronDown, Search, UserX } from "lucide-react";

import { Checkbox } from "@/components/ui/checkbox";
import { Paginacao } from "@/components/groups/Paginacao";
import { Esqueleto, EstadoErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useDestinatarios } from "@/components/email-campaigns/useDestinatarios";
import { useDebounced } from "@/hooks/useInbox";
import { ApiError, DESTINATARIOS_BUSCA_MAX, messageFor, type DestinatarioEmail } from "@/lib/api";

const numero = (n: number) => n.toLocaleString("pt-BR");

export function DestinatariosRevisao({
  tagAny,
  vaoReceber,
  tirados,
  onAlternar,
  onDesfazer,
}: {
  tagAny: string[];
  /** Os elegíveis menos os tirados. */
  vaoReceber: number;
  tirados: ReadonlyMap<string, string>;
  onAlternar: (c: DestinatarioEmail) => void;
  onDesfazer: () => void;
}) {
  const ids = { lista: useId(), busca: useId() };
  const [aberto, setAberto] = useState(false);
  const [busca, setBusca] = useState("");
  const buscaFinal = useDebounced(busca.trim(), 300);
  // Os cursores das páginas vistas, da busca em que foram lidos: trocar a busca volta para a 1ª página.
  const [pag, setPag] = useState<{ busca: string; cursores: (string | null)[] }>({
    busca: "",
    cursores: [null],
  });
  // Busca nova (limpar também): as páginas vistas de antes não voltam.
  if (pag.busca !== buscaFinal) setPag({ busca: buscaFinal, cursores: [null] });
  const cursores = pag.busca === buscaFinal ? pag.cursores : [null];
  const pagina = cursores.length - 1;
  const lista = useDestinatarios(aberto ? tagAny : [], buscaFinal, cursores[pagina] ?? null);
  const r = lista.data;

  let corpo;
  if (lista.isPending) {
    corpo = (
      <div role="status" aria-label="Carregando quem vai receber" className="flex flex-col">
        {Array.from({ length: 5 }).map((_, i) => (
          <div key={i} className="flex items-center gap-3 border-b px-3 py-2.5 last:border-b-0">
            <Esqueleto className="size-4 shrink-0 rounded" />
            <div className="flex flex-1 flex-col gap-1.5">
              <Esqueleto className="h-[11px] w-2/5" />
              <Esqueleto className="h-[9px] w-3/5" />
            </div>
          </div>
        ))}
      </div>
    );
  } else if (lista.error) {
    corpo = (
      <EstadoErro
        texto={lista.error instanceof ApiError ? lista.error.message : messageFor(null)}
        onTentar={() => void lista.refetch()}
      />
    );
  } else if (r && r.contatos.length === 0) {
    corpo = (
      <p className="flex items-center gap-2 px-3 py-6 text-sm text-muted-foreground">
        <UserX className="size-4 shrink-0" strokeWidth={1.6} aria-hidden />
        {buscaFinal
          ? "Ninguém encontrado com essa busca."
          : "Nenhum contato destas tags recebe e-mail."}
      </p>
    );
  } else if (r) {
    corpo = (
      <ul aria-busy={lista.isFetching || undefined} className="flex flex-col">
        {r.contatos.map((c) => {
          const id = `${ids.lista}-${c.contact_id}`;
          const vai = !tirados.has(c.contact_id);
          return (
            <li key={c.contact_id} className="border-b last:border-b-0">
              <label
                htmlFor={id}
                className={cn(
                  "flex cursor-pointer items-center gap-3 px-3 py-2.5 text-sm hover:bg-primary/[0.04]",
                  !vai && "text-muted-foreground",
                )}
              >
                <Checkbox
                  id={id}
                  checked={vai}
                  aria-label={`Enviar para ${c.nome || c.email}`}
                  onCheckedChange={() => onAlternar(c)}
                />
                <span className="flex min-w-0 flex-1 flex-col">
                  <span className={cn("[overflow-wrap:anywhere]", vai && "font-medium")}>
                    {c.nome || c.email}
                  </span>
                  {c.nome && (
                    <span className="break-all font-mono text-xs text-subtle">{c.email}</span>
                  )}
                </span>
              </label>
            </li>
          );
        })}
      </ul>
    );
  }

  return (
    <div className="flex flex-col gap-3">
      <button
        type="button"
        aria-expanded={aberto}
        aria-controls={aberto ? ids.lista : undefined}
        onClick={() => setAberto((v) => !v)}
        className={cn(
          "flex cursor-pointer items-center gap-1.5 self-start rounded-md text-[13px] font-medium text-primary hover:underline",
          foco,
        )}
      >
        Ver e escolher quem vai ({numero(Math.max(vaoReceber, 0))})
        <ChevronDown
          className={cn("size-4 transition-transform", aberto && "rotate-180")}
          strokeWidth={1.6}
          aria-hidden
        />
      </button>
      {aberto && (
        <section
          id={ids.lista}
          aria-label="Quem vai receber"
          className="flex min-w-0 flex-col gap-3"
        >
          <label className="flex h-10 w-full items-center gap-2 rounded-lg border border-input bg-card px-3 focus-within:border-primary">
            <Search className="size-4 shrink-0 text-subtle" strokeWidth={1.5} aria-hidden />
            <span className="sr-only">Buscar por nome ou e-mail</span>
            <input
              id={ids.busca}
              type="search"
              value={busca}
              maxLength={DESTINATARIOS_BUSCA_MAX}
              onChange={(e) => setBusca(e.target.value)}
              placeholder="Buscar por nome ou e-mail"
              autoComplete="off"
              spellCheck={false}
              className="min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-subtle [&::-webkit-search-cancel-button]:appearance-none"
            />
          </label>
          <div className="flex min-h-8 flex-wrap items-center justify-between gap-2 text-[13px]">
            <span className="text-muted-foreground">
              Tirados:{" "}
              <span className="font-mono tabular-nums text-foreground">{numero(tirados.size)}</span>
            </span>
            {tirados.size > 0 && (
              <button
                type="button"
                onClick={onDesfazer}
                className={cn(
                  "cursor-pointer rounded-md font-medium text-primary hover:underline",
                  foco,
                )}
              >
                Desfazer tudo
              </button>
            )}
          </div>
          <div className="max-h-[420px] overflow-y-auto rounded-lg border">{corpo}</div>
          {r && (
            <Paginacao
              rotulo="Páginas de quem vai receber"
              page={pagina}
              hasMore={r.proximo !== null}
              fetching={lista.isFetching}
              onPage={(p) =>
                setPag({
                  busca: buscaFinal,
                  cursores: p > pagina ? [...cursores, r.proximo] : cursores.slice(0, -1),
                })
              }
            />
          )}
        </section>
      )}
    </div>
  );
}
