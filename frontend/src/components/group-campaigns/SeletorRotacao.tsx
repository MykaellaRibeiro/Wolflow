// "Incluir os grupos novos do grupo automático" (B19c; Manywolf docs/recados-front.md:137-147), opcional, com "Nenhum"
// de padrão. Só os grupos automáticos do número da campanha: a wa_rotation_list não traz o número, então cada um é
// lido pela wa_rotation_get (o mesmo cache do detalhe) para filtrar. Quem troca o número limpa a escolha.
import { useId } from "react";
import { useQueries } from "@tanstack/react-query";

import { campo } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useRotacoes } from "@/components/groups/useRotacoes";
import { useWorkspace } from "@/hooks/useWorkspace";
import { getRotation } from "@/lib/api";

export const AJUDA_ROTACAO =
  "Os grupos novos entram nas próximas mensagens da campanha, até 50 grupos no total.";

export function SeletorRotacao({
  numero,
  valor,
  onValor,
  disabled = false,
}: {
  numero: string;
  valor: string | null;
  onValor: (id: string | null) => void;
  disabled?: boolean;
}) {
  const ids = { campo: useId(), ajuda: useId() };
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const lista = useRotacoes();
  const detalhes = useQueries({
    queries: (lista.data ?? []).map((r) => ({
      queryKey: ["rotacao", workspaceId, r.id],
      queryFn: () => getRotation(workspaceId!, r.id),
      enabled: Boolean(workspaceId),
      retry: false,
    })),
  });
  const carregando = lista.isPending || detalhes.some((d) => d.isPending);
  const doNumero = (lista.data ?? []).filter((r, i) => detalhes[i]?.data?.waAccountId === numero);
  // A escolha salva continua visível mesmo antes de as leituras terminarem.
  const escolhidoFora = valor && !doNumero.some((r) => r.id === valor);

  return (
    <div className="flex min-w-0 flex-col gap-1.5">
      <label htmlFor={ids.campo} className="text-[13px] font-medium">
        Incluir os grupos novos do grupo automático
      </label>
      <select
        id={ids.campo}
        value={valor ?? ""}
        disabled={disabled}
        aria-describedby={ids.ajuda}
        onChange={(e) => onValor(e.target.value || null)}
        className={cn(campo, "w-full border px-3 text-sm disabled:opacity-70")}
      >
        <option value="">Nenhum</option>
        {doNumero.map((r) => (
          <option key={r.id} value={r.id}>
            {r.nome}
          </option>
        ))}
        {escolhidoFora && (
          <option value={valor}>
            {lista.data?.find((r) => r.id === valor)?.nome ?? "Grupo automático escolhido"}
          </option>
        )}
      </select>
      <span id={ids.ajuda} className="text-xs text-subtle">
        {carregando ? "Carregando os grupos automáticos…" : AJUDA_ROTACAO}
      </span>
    </div>
  );
}
