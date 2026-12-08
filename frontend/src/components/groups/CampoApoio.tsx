// Número de apoio (B19b e B19d), obrigatório: um número conectado do workspace (menos o principal) ou o telefone de
// alguém da equipe. O telefone salvo nunca volta do servidor: na edição, o campo vazio mantém o salvo.
import { useId } from "react";

import { Input } from "@/components/ui/input";
import { MensagemErro, campo } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { nomeNumero, type Numero } from "@/components/group-campaigns/EscolhaGrupos";

export type Apoio = { tipo: "conta" | "telefone"; contaId: string; telefone: string };

export function CampoApoio({
  numeros,
  valor,
  onValor,
  erro,
  telefoneSalvoFinal,
}: {
  /** Números conectados, já sem o número principal. */
  numeros: Numero[];
  valor: Apoio;
  onValor: (a: Apoio) => void;
  erro: string | null;
  /** Edição com telefone salvo: os 4 últimos dígitos, para o texto de "manter". */
  telefoneSalvoFinal?: string | null;
}) {
  const ids = { conta: useId(), telefone: useId(), erro: useId(), ajuda: useId() };
  const opcao = (tipo: Apoio["tipo"], rotulo: string) => (
    <label className="flex cursor-pointer items-center gap-2 text-sm">
      <input
        type="radio"
        name={ids.conta}
        checked={valor.tipo === tipo}
        onChange={() => onValor({ ...valor, tipo })}
        className="size-4 accent-[hsl(var(--primary))]"
      />
      {rotulo}
    </label>
  );
  return (
    <fieldset
      className="flex min-w-0 flex-col gap-2"
      aria-describedby={erro ? ids.erro : undefined}
    >
      <legend className="pb-1.5 text-[13px] font-medium">Número de apoio</legend>
      <div className="flex flex-wrap gap-x-5 gap-y-2">
        {opcao("conta", "Número conectado")}
        {opcao("telefone", "Telefone de alguém da equipe")}
      </div>
      {valor.tipo === "conta" ? (
        numeros.length === 0 ? (
          <p className="text-[13px] text-muted-foreground">
            Nenhum outro número conectado. Conecte um 2º número em Canais ou use o telefone de
            alguém da equipe.
          </p>
        ) : (
          <select
            aria-label="Número conectado de apoio"
            value={valor.contaId}
            onChange={(e) => onValor({ ...valor, contaId: e.target.value })}
            aria-invalid={erro ? true : undefined}
            className={cn(campo, "w-full border px-3 text-sm")}
          >
            <option value="">Escolha o número</option>
            {numeros.map((n) => (
              <option key={n.id} value={n.id}>
                {nomeNumero(n)}
              </option>
            ))}
          </select>
        )
      ) : (
        <div className="flex flex-col gap-1.5">
          <Input
            id={ids.telefone}
            type="tel"
            inputMode="tel"
            autoComplete="off"
            aria-label="Telefone de apoio"
            aria-describedby={ids.ajuda}
            aria-invalid={erro ? true : undefined}
            placeholder="+55 11 91234-5678"
            value={valor.telefone}
            onChange={(e) => onValor({ ...valor, telefone: e.target.value })}
            className={campo}
          />
          <span id={ids.ajuda} className="text-xs text-subtle">
            {telefoneSalvoFinal
              ? `Deixe vazio para manter o telefone final ${telefoneSalvoFinal}. A pessoa precisa ter WhatsApp e entra em cada grupo novo como admin.`
              : "A pessoa precisa ter WhatsApp e entra em cada grupo novo como admin."}
          </span>
        </div>
      )}
      {erro && <MensagemErro id={ids.erro}>{erro}</MensagemErro>}
    </fieldset>
  );
}
