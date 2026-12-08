// Enquete do disparo (contrato B9b): pergunta até 255 caracteres, de 2 a 10 opções de até 100 caracteres, sem repetir,
// e "Permitir mais de uma resposta". Vai sem texto e sem arquivo.
import { useId } from "react";
import { Plus, X } from "lucide-react";

import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { BotaoSecundario, MensagemErro, campo, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";

export type EnqueteRascunho = { pergunta: string; opcoes: string[]; multi: boolean };
export const ENQUETE_VAZIA: EnqueteRascunho = { pergunta: "", opcoes: ["", ""], multi: false };
export const PERGUNTA_MAX = 255;
export const OPCAO_MAX = 100;
export const OPCOES_MIN = 2;
export const OPCOES_MAX = 10;
// Texto do banco para enquete fora da regra (create_wa_group_broadcast, B9b).
export const REGRA_ENQUETE =
  "A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.";

const limpa = (e: EnqueteRascunho) => ({
  pergunta: e.pergunta.trim(),
  opcoes: e.opcoes.map((o) => o.trim()).filter(Boolean),
});

/** Enquete pronta para enviar: pergunta e opções preenchidas, sem espaço sobrando. */
export function enqueteParaEnviar(e: EnqueteRascunho) {
  const { pergunta, opcoes } = limpa(e);
  return { question: pergunta, options: opcoes, multi: e.multi };
}

/** A regra aparece junto do campo só depois de começar a preencher as opções (#338: quem mostra a regra antes disso
 *  é o cartão da campanha, nunca os dois ao mesmo tempo). */
export const regraNoCampo = (e: EnqueteRascunho) =>
  e.opcoes.some((o) => o.trim()) && !enqueteValida(e);

/** true quando a enquete segue a regra do banco. */
export function enqueteValida(e: EnqueteRascunho): boolean {
  const { pergunta, opcoes } = limpa(e);
  const unicas = new Set(opcoes.map((o) => o.toLocaleLowerCase("pt-BR")));
  return (
    pergunta.length >= 1 &&
    pergunta.length <= PERGUNTA_MAX &&
    opcoes.length >= OPCOES_MIN &&
    opcoes.length <= OPCOES_MAX &&
    opcoes.every((o) => o.length <= OPCAO_MAX) &&
    unicas.size === opcoes.length
  );
}

export function EnqueteCampos({
  valor,
  onValor,
}: {
  valor: EnqueteRascunho;
  onValor: (v: EnqueteRascunho) => void;
}) {
  const ids = { pergunta: useId(), multi: useId(), erro: useId() };
  const mudarOpcao = (i: number, texto: string) =>
    onValor({ ...valor, opcoes: valor.opcoes.map((o, j) => (j === i ? texto : o)) });
  const invalida = regraNoCampo(valor);

  return (
    <div className="flex flex-col gap-4">
      <div className="flex flex-col gap-1.5">
        <span className="flex items-end justify-between gap-3">
          <label htmlFor={ids.pergunta} className="text-[13px] font-medium">
            Pergunta
          </label>
          <span className="font-mono text-xs tabular-nums text-subtle">
            {valor.pergunta.length}/{PERGUNTA_MAX}
          </span>
        </span>
        <Input
          id={ids.pergunta}
          value={valor.pergunta}
          maxLength={PERGUNTA_MAX}
          onChange={(e) => onValor({ ...valor, pergunta: e.target.value })}
          className={campo}
        />
      </div>

      <fieldset className="flex flex-col gap-2" aria-describedby={invalida ? ids.erro : undefined}>
        <legend className="pb-1.5 text-[13px] font-medium">
          Opções{" "}
          <span className="font-mono text-xs font-normal tabular-nums text-subtle">
            {valor.opcoes.length}/{OPCOES_MAX}
          </span>
        </legend>
        <ol className="flex flex-col gap-2">
          {valor.opcoes.map((o, i) => (
            <li key={i} className="flex items-center gap-2">
              <Input
                aria-label={`Opção ${i + 1}`}
                value={o}
                maxLength={OPCAO_MAX}
                onChange={(e) => mudarOpcao(i, e.target.value)}
                className={cn(campo, "flex-1")}
              />
              <button
                type="button"
                aria-label={`Remover a opção ${i + 1}`}
                disabled={valor.opcoes.length <= OPCOES_MIN}
                onClick={() =>
                  onValor({ ...valor, opcoes: valor.opcoes.filter((_, j) => j !== i) })
                }
                className={cn(
                  "grid size-9 shrink-0 place-items-center rounded-lg hover:bg-primary/[0.04] disabled:pointer-events-none disabled:opacity-40",
                  foco,
                )}
              >
                <X className="size-4" strokeWidth={1.6} aria-hidden />
              </button>
            </li>
          ))}
        </ol>
        <BotaoSecundario
          type="button"
          className="h-8 gap-1.5 self-start px-3 text-[13px]"
          disabled={valor.opcoes.length >= OPCOES_MAX}
          onClick={() => onValor({ ...valor, opcoes: [...valor.opcoes, ""] })}
        >
          <Plus className="size-4" strokeWidth={1.6} aria-hidden />
          Adicionar opção
        </BotaoSecundario>
        {invalida && <MensagemErro id={ids.erro}>{REGRA_ENQUETE}</MensagemErro>}
      </fieldset>

      <label htmlFor={ids.multi} className="flex cursor-pointer items-center gap-2.5 text-sm">
        <Checkbox
          id={ids.multi}
          checked={valor.multi}
          onCheckedChange={(v) => onValor({ ...valor, multi: v === true })}
        />
        Permitir mais de uma resposta
      </label>
    </div>
  );
}

/** Prévia da enquete: pergunta, opções e, com "Marcar todos", o "@all" logo depois. */
export function PreviaEnquete({
  enquete,
  marcarTodos,
}: {
  enquete: { question: string; options: string[] };
  marcarTodos: boolean;
}) {
  return (
    <div className="flex flex-col gap-1.5 [overflow-wrap:anywhere]">
      <span className="font-medium">{enquete.question}</span>
      <ul className="flex flex-col gap-1">
        {enquete.options.map((o, i) => (
          <li key={i} className="flex items-center gap-2">
            <span
              aria-hidden
              className="size-3 shrink-0 rounded-full border border-border-strong"
            />
            {o}
          </li>
        ))}
      </ul>
      {marcarTodos && <span>@all</span>}
    </div>
  );
}
