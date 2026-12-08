// "Buscar grupo" de Grupos, Grupos automáticos, da escolha de grupos das campanhas e do Link para o cliente (03-FLUXO
// 7, 7c, 8 e 7d): o campo com a lupa e o vazio da busca com "Limpar busca". O termo e a espera ficam em useBuscaGrupo.
import { Search } from "lucide-react";

import { BotaoSecundario, EstadoVazio } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { ID_BUSCA_GRUPO } from "@/components/groups/useBuscaGrupo";

export function BuscaGrupo({
  valor,
  onMudar,
  id = ID_BUSCA_GRUPO,
  className,
}: {
  valor: string;
  onMudar: (v: string) => void;
  /** Outro id quando há mais de um campo na tela (o mesmo passado a useBuscaGrupo). */
  id?: string;
  className?: string;
}) {
  return (
    <label
      className={cn(
        "flex h-10 w-full max-w-[360px] items-center gap-2 rounded-lg border border-input bg-card px-3 focus-within:border-primary",
        className,
      )}
    >
      <Search className="size-4 shrink-0 text-subtle" strokeWidth={1.5} aria-hidden />
      <span className="sr-only">Buscar grupo</span>
      <input
        id={id}
        type="search"
        value={valor}
        onChange={(e) => onMudar(e.target.value)}
        placeholder="Buscar grupo"
        autoComplete="off"
        spellCheck={false}
        className="min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-subtle [&::-webkit-search-cancel-button]:appearance-none"
      />
    </label>
  );
}

export function VazioBusca({ onLimpar }: { onLimpar: () => void }) {
  return (
    <EstadoVazio
      icone={Search}
      texto="Nenhum grupo com esse nome."
      acao={
        <BotaoSecundario className="h-9" onClick={onLimpar}>
          Limpar busca
        </BotaoSecundario>
      }
    />
  );
}
