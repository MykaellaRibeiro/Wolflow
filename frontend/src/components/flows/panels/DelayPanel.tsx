// Painel de esperar (F2.5, B3.21). Contrato: seconds inteiro de 10 a 82800 (23 h). Abre na maior unidade
// que dá número inteiro; o grafo guarda sempre seconds, sem o minutes legado.
import { useContext, useEffect, useId, useRef, useState } from "react";

import { Input } from "@/components/ui/input";
import {
  DELAY_CAMPO_INVALIDO,
  DELAY_INVALIDO,
  DELAY_JANELA,
  delayIssueReason,
  delaySegundos,
  nomeUnidade,
  textoInvalido,
  type NodeData,
  type UnidadeTempo,
} from "../flowGraph";
import { Campo, Segmentado } from "./PanelBase";
import { FluxoAtualContext, type PanelProps } from "./painel";

const UNIDADES: [UnidadeTempo, number][] = [
  ["s", 1],
  ["min", 60],
  ["h", 3600],
];
const fatorDe = (u: UnidadeTempo) => UNIDADES.find(([id]) => id === u)![1];
const LIMITES = "De 10 segundos a 23 horas.";

// Unidade em que cada valor foi posto, por fluxo e por bloco: o grafo só guarda seconds (ou o texto inválido, a marca
// da tela), então ao reabrir o painel, desfazer ou refazer, o valor volta na unidade em que a pessoa o pôs (60
// segundos não vira 1 minuto). Vive só nesta aba, como a marca.
const unidadeDoValor = new Map<string, Map<string, UnidadeTempo>>();
const chaveValor = (data: NodeData) => {
  const texto = textoInvalido(data);
  return texto === null ? `s:${delaySegundos(data)}` : `t:${texto}`;
};

/** Campo e unidade para o bloco: o valor na unidade em que foi posto, se ela ainda serve; senão o texto inválido
 *  (sem unidade lembrada) ou o valor do grafo na maior unidade que dá número inteiro. */
function exibir(bloco: string, data: NodeData): [UnidadeTempo, string] {
  const s = delaySegundos(data);
  const texto = textoInvalido(data);
  const lembrada = unidadeDoValor.get(bloco)?.get(chaveValor(data));
  if (texto !== null && lembrada) return [lembrada, texto];
  const fator = lembrada ? fatorDe(lembrada) : 0;
  if (texto === null && lembrada && s !== null && s > 0 && s % fator === 0)
    return [lembrada, String(s / fator)];
  if (s === null) return ["s", texto ?? ""];
  if (!Number.isInteger(s) || s <= 0) return ["s", texto ?? String(s)];
  const [u, f] = [...UNIDADES].reverse().find(([, f]) => s % f === 0)!;
  return [u, texto ?? String(s / f)];
}

export function DelayPanel({ node, readOnly, onChange }: PanelProps) {
  const id = useId();
  const bloco = `${useContext(FluxoAtualContext)?.id ?? ""}:${node.id}`;
  const segundos = delaySegundos(node.data);
  const invalido = textoInvalido(node.data);
  const [unidade, setUnidade] = useState<UnidadeTempo>(() => exibir(bloco, node.data)[0]);
  const [textoValor, setTextoValor] = useState(() => exibir(bloco, node.data)[1]);
  const reason = delayIssueReason(node.data);
  const erro =
    reason === "over_window_limit" ? DELAY_JANELA : reason === "invalid" ? DELAY_INVALIDO : null;

  // Valor que este painel mandou por último. Diferente disso, o grafo mudou por fora (desfazer, refazer):
  // o campo e a unidade passam a mostrar o valor novo. O que vem da digitação não sobrescreve o campo.
  const enviado = useRef<{ segundos: number | null; invalido: string | null }>({
    segundos,
    invalido,
  });
  useEffect(() => {
    if (enviado.current.segundos === segundos && enviado.current.invalido === invalido) return;
    enviado.current = { segundos, invalido };
    const [u, t] = exibir(bloco, node.data);
    setUnidade(u);
    setTextoValor(t);
    // node.data só é lido quando segundos ou o texto inválido mudam.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [segundos, invalido]);

  // Só inteiro. Texto que não é inteiro (letra, vírgula, vazio) fica guardado como foi digitado, marca o bloco
  // com o erro e mantém o último seconds no grafo, sem trocar por um valor que o campo não mostra.
  const aplicar = (txt: string, u: UnidadeTempo) => {
    const { minutes: _legado, [DELAY_CAMPO_INVALIDO]: _marca, ...resto } = node.data;
    const inteiro = /^\d+$/.test(txt.trim());
    const data: NodeData = inteiro
      ? { ...resto, seconds: Number(txt.trim()) * fatorDe(u) }
      : { ...resto, [DELAY_CAMPO_INVALIDO]: txt };
    if (!unidadeDoValor.has(bloco)) unidadeDoValor.set(bloco, new Map());
    unidadeDoValor.get(bloco)!.set(chaveValor(data), u);
    enviado.current = { segundos: delaySegundos(data), invalido: textoInvalido(data) };
    onChange(data);
  };
  // Singular com 1 ("1 hora"), plural com qualquer outro número ou texto inválido.
  const numero = /^\d+$/.test(textoValor.trim()) ? Number(textoValor.trim()) : NaN;

  return (
    <div className="flex flex-col gap-4">
      <div className="flex flex-col gap-2">
        <Campo rotulo="Esperar antes de seguir" erro={erro}>
          {(erroId) => (
            <div className="flex gap-2">
              <label htmlFor={id} className="sr-only">
                Esperar antes de seguir
              </label>
              <Input
                id={id}
                inputMode="numeric"
                readOnly={readOnly}
                value={textoValor}
                onChange={(e) => {
                  setTextoValor(e.target.value);
                  aplicar(e.target.value, unidade);
                }}
                aria-invalid={erro ? true : undefined}
                aria-describedby={[erroId, `${id}-limites`, `${id}-dica`].filter(Boolean).join(" ")}
                className="h-[42px] w-20 shrink-0 rounded-lg border-input bg-card font-mono"
              />
              <div className="min-w-0 flex-1">
                <Segmentado
                  rotulo="Unidade"
                  opcoes={UNIDADES.map(
                    ([u]) => [u, nomeUnidade(u, numero)] as [UnidadeTempo, string],
                  )}
                  valor={unidade}
                  disabled={readOnly}
                  onChange={(u) => {
                    // O número fica e só a unidade muda (30 segundos vira 30 minutos); o grafo vai em segundos.
                    setUnidade(u);
                    aplicar(textoValor, u);
                  }}
                />
              </div>
            </div>
          )}
        </Campo>
        <span id={`${id}-limites`} className="text-xs text-muted-foreground">
          {LIMITES}
        </span>
        <span id={`${id}-dica`} className="text-xs text-muted-foreground">
          O tempo real pode passar uns 13 segundos do valor configurado.
        </span>
      </div>
      <p className="text-[13px] text-muted-foreground">
        O fluxo fica parado esse tempo e depois segue para o próximo bloco.
      </p>
    </div>
  );
}
