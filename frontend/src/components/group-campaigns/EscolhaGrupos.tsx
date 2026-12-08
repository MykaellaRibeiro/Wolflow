// Número (só os conectados) e grupos desse número, até 50, com "Carregar mais". Trocar o número limpa os grupos.
// "Buscar grupo" filtra no banco (todos os grupos do número, não só os carregados) e recomeça da página 1; os marcados
// continuam marcados e contam no x/50 mesmo fora do resultado.
import { useId } from "react";

import { Checkbox } from "@/components/ui/checkbox";
import { BotaoSecundario, Esqueleto, EstadoErro, campo } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { perfilAlemDoTelefone, telefone } from "@/components/whatsapp/rotulos";
import { MAX_GRUPOS } from "@/components/group-campaigns/rotulos";
import { BuscaGrupo, VazioBusca } from "@/components/groups/BuscaGrupo";
import { useBuscaGrupo } from "@/components/groups/useBuscaGrupo";
import { useGruposDoNumero } from "@/hooks/useDisparos";
import { ApiError, messageFor } from "@/lib/api";

export type Numero = { id: string; phone: string | null; profile_name: string | null };
export const nomeNumero = (n?: Numero) =>
  n ? (n.phone ? telefone(n.phone) : (n.profile_name ?? "Número sem telefone")) : "";

export function EscolhaGrupos({
  numeros,
  numero,
  onNumero,
  escolhidos,
  onEscolhidos,
  numeroFixo = false,
}: {
  numeros: Numero[];
  numero: string;
  onNumero: (id: string) => void;
  escolhidos: string[];
  onEscolhidos: (ids: string[]) => void;
  /** Fora do rascunho o número não muda. */
  numeroFixo?: boolean;
}) {
  const ids = { numero: useId(), busca: useId() };
  const { termo, setTermo, busca, limpar } = useBuscaGrupo(ids.busca);
  const grupos = useGruposDoNumero(numero || null, busca);
  const cheio = escolhidos.length >= MAX_GRUPOS;
  // Sem grupo nenhum no número (sem busca) não há o que buscar.
  const semGrupos = !grupos.loading && !grupos.error && grupos.grupos.length === 0;

  return (
    <div className="flex flex-col gap-5">
      <div className="flex flex-col gap-1.5">
        <label htmlFor={ids.numero} className="text-[13px] font-medium">
          Número
        </label>
        <select
          id={ids.numero}
          value={numero}
          disabled={numeroFixo}
          onChange={(e) => {
            onNumero(e.target.value);
            onEscolhidos([]);
          }}
          className={cn(campo, "w-full border px-3 text-sm disabled:opacity-70")}
        >
          {numeros.map((n) => (
            <option key={n.id} value={n.id}>
              {nomeNumero(n)}
              {n.phone && perfilAlemDoTelefone(n) ? ` · ${perfilAlemDoTelefone(n)}` : ""}
            </option>
          ))}
        </select>
      </div>

      <fieldset className="flex min-w-0 flex-col gap-2">
        <legend className="pb-1.5 text-[13px] font-medium">
          Grupos{" "}
          <span className="font-mono text-xs font-normal tabular-nums text-subtle">
            {escolhidos.length}/{MAX_GRUPOS}
          </span>
        </legend>
        {!(semGrupos && termo === "" && busca === "") && (
          <BuscaGrupo id={ids.busca} valor={termo} onMudar={setTermo} className="max-w-none" />
        )}
        {grupos.loading ? (
          <div className="flex flex-col gap-2" role="status" aria-label="Carregando grupos">
            {Array.from({ length: 4 }).map((_, i) => (
              <Esqueleto key={i} className="h-9 rounded-lg" />
            ))}
          </div>
        ) : grupos.error ? (
          <EstadoErro
            texto={grupos.error instanceof ApiError ? grupos.error.message : messageFor(null)}
            onTentar={grupos.retry}
          />
        ) : semGrupos && busca !== "" ? (
          <VazioBusca onLimpar={limpar} />
        ) : semGrupos ? (
          <p className="text-sm text-muted-foreground">Nenhum grupo. Sincronize.</p>
        ) : (
          <>
            <ul className="flex max-h-[300px] flex-col overflow-y-auto rounded-lg border">
              {grupos.grupos.map((g) => {
                const marcado = escolhidos.includes(g.id);
                const id = `grupo-${g.id}`;
                return (
                  <li key={g.id} className="border-b last:border-b-0">
                    <label
                      htmlFor={id}
                      className="flex cursor-pointer items-center gap-3 px-3 py-2.5 text-sm hover:bg-primary/[0.04]"
                    >
                      <Checkbox
                        id={id}
                        checked={marcado}
                        disabled={!marcado && cheio}
                        onCheckedChange={(v) =>
                          onEscolhidos(
                            v === true
                              ? [...escolhidos, g.id]
                              : escolhidos.filter((x) => x !== g.id),
                          )
                        }
                      />
                      <span className="min-w-0 flex-1 [overflow-wrap:anywhere]">
                        {g.subject ?? "Grupo sem nome"}
                      </span>
                      {g.size !== null && (
                        <span className="shrink-0 font-mono text-xs tabular-nums text-subtle">
                          {g.size.toLocaleString("pt-BR")}
                        </span>
                      )}
                    </label>
                  </li>
                );
              })}
            </ul>
            {grupos.hasMore && (
              <BotaoSecundario
                type="button"
                className="h-8 self-center px-3 text-[13px]"
                carregando={grupos.loadingMore}
                onClick={grupos.loadMore}
              >
                Carregar mais
              </BotaoSecundario>
            )}
          </>
        )}
      </fieldset>
    </div>
  );
}
