// Peças comuns dos painéis (EditorFluxo.tsx): moldura, segmentado, campo de texto com variáveis e
// contador, duração em minutos e prévia estilo Instagram. Texto do grafo sempre como texto, nunca HTML.
import { forwardRef, useId, useRef, useState, type KeyboardEvent, type ReactNode } from "react";
import { ExternalLink, Info, X } from "lucide-react";

import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { CardWf, MensagemErro, RotuloSecao, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { exemplo, navegarSetas, tamanho } from "./painel";

/** Moldura do painel: rótulo, título 22 px e fechar. Esc fecha (se nenhuma janela interna tratou antes). */
export const PainelShell = forwardRef<
  HTMLHeadingElement,
  {
    rotulo: string;
    titulo: string;
    readOnly: boolean;
    onClose: () => void;
    children: ReactNode;
  }
>(function PainelShell({ rotulo, titulo, readOnly, onClose, children }, tituloRef) {
  const id = useId();
  const onKeyDown = (e: KeyboardEvent) => {
    if (e.key === "Escape" && !e.defaultPrevented) {
      e.preventDefault();
      onClose();
    }
  };
  return (
    <aside
      aria-labelledby={id}
      onKeyDown={onKeyDown}
      className="rolagem-wf relative flex shrink-0 flex-col gap-5 overflow-y-auto border-t bg-background p-5 xl:w-[360px] xl:border-l xl:border-t-0"
    >
      <div className="flex items-start justify-between gap-3">
        <div className="flex min-w-0 flex-col gap-1">
          <RotuloSecao className="text-xs">{rotulo}</RotuloSecao>
          <h2
            id={id}
            ref={tituloRef}
            tabIndex={-1}
            className="text-[22px] font-bold tracking-[-0.03em] outline-none"
          >
            {titulo}
          </h2>
        </div>
        <button
          type="button"
          aria-label="Fechar painel"
          onClick={onClose}
          className={cn("grid size-8 shrink-0 place-items-center rounded-lg hover:bg-muted", foco)}
        >
          <X className="size-4" aria-hidden />
        </button>
      </div>
      {readOnly && (
        <p className="rounded-lg bg-lavender px-3 py-2 text-[13px] text-primary">
          Modo leitura: este bloco só pode ser visto.
        </p>
      )}
      {children}
    </aside>
  );
});

/** Grupo de campo: rótulo 13 px, conteúdo e erro junto. */
export function Campo({
  rotulo,
  ajuda,
  erro,
  alerta,
  children,
  extra,
}: {
  rotulo: string;
  ajuda?: string;
  erro?: string | null;
  /** Erro que nasce de uma ação (ex.: palavra repetida): o leitor de tela anuncia na hora. */
  alerta?: boolean;
  /** Função: recebe o id do erro para o controle apontar nele (aria-describedby). */
  children: ReactNode | ((erroId: string | undefined) => ReactNode);
  extra?: ReactNode;
}) {
  const id = useId();
  const erroId = erro ? `${id}-erro` : undefined;
  return (
    <div className="flex flex-col gap-2">
      <span className="flex items-center justify-between gap-2 text-[13px] font-medium">
        {rotulo}
        {extra}
      </span>
      {ajuda && <span className="text-xs text-subtle">{ajuda}</span>}
      {typeof children === "function" ? children(erroId) : children}
      {erro && (
        <MensagemErro id={`${id}-erro`} alerta={Boolean(alerta)}>
          {erro}
        </MensagemErro>
      )}
    </div>
  );
}

/** Segmentado do pacote: trilho surface, opção ativa em card. Escolha única (radio): um só ponto de
 *  Tab e setas para trocar. A ativa também ganha peso e cor, além do card (o card sozinho fica abaixo
 *  de 3:1 contra o trilho). Em modo leitura continua focável, só não muda. */
export function Segmentado<T extends string>({
  rotulo,
  opcoes,
  valor,
  onChange,
  disabled,
}: {
  rotulo: string;
  opcoes: [T, string][];
  valor: T;
  onChange: (v: T) => void;
  disabled?: boolean;
}) {
  return (
    <div
      role="radiogroup"
      aria-label={rotulo}
      onKeyDown={(e) => navegarSetas(e, true)}
      className="flex gap-1 rounded-lg bg-muted p-1"
    >
      {opcoes.map(([id, nome], i) => (
        <button
          key={id}
          type="button"
          role="radio"
          data-item
          aria-checked={valor === id}
          aria-disabled={disabled || undefined}
          tabIndex={valor === id || (i === 0 && !opcoes.some(([o]) => o === valor)) ? 0 : -1}
          onClick={() => !disabled && onChange(id)}
          className={cn(
            "min-h-8 flex-1 rounded-md px-1 py-1 text-[13px] leading-tight aria-disabled:cursor-default",
            valor === id
              ? "bg-card font-semibold text-foreground shadow-card"
              : "font-medium text-muted-foreground",
            foco,
          )}
        >
          {nome}
        </button>
      ))}
    </div>
  );
}

/** Aviso do painel da mensagem (flame-soft, ícone Info), como a nota da primeira DM do pacote. */
export function Nota({ children }: { children: ReactNode }) {
  return (
    <div className="flex gap-2.5 rounded-xl bg-flame-soft p-3 text-[13px]">
      <Info
        className="mt-0.5 size-4 shrink-0 text-flame-foreground"
        strokeWidth={1.7}
        aria-hidden
      />
      <span>{children}</span>
    </div>
  );
}

const VARIAVEIS: [string, string][] = [
  ["{{first_name}}", "+ primeiro nome"],
  ["{{username}}", "+ @usuário"],
];

/** Texto com contador (code points, limite do contrato) e botões que inserem variáveis no cursor. */
export function CampoTexto({
  rotulo,
  valor,
  onChange,
  max,
  erro,
  readOnly,
  linhas = 5,
  variaveis = true,
  ajuda,
}: {
  rotulo: string;
  valor: string;
  onChange: (v: string) => void;
  max?: number;
  erro?: string | null;
  readOnly: boolean;
  linhas?: number;
  variaveis?: boolean;
  ajuda?: string;
}) {
  const id = useId();
  const ref = useRef<HTMLTextAreaElement>(null);
  const [tocado, setTocado] = useState(false);
  const n = tamanho(valor);
  // Vazio só acusa depois de sair do campo; passar do limite acusa na hora.
  const mostrarErro = erro && (tocado || (max !== undefined && n > max)) ? erro : null;

  function inserir(v: string) {
    const el = ref.current;
    const ini = el?.selectionStart ?? valor.length;
    const fim = el?.selectionEnd ?? ini;
    onChange(valor.slice(0, ini) + v + valor.slice(fim));
    requestAnimationFrame(() => {
      el?.focus();
      el?.setSelectionRange(ini + v.length, ini + v.length);
    });
  }

  return (
    <div className="flex flex-col gap-1.5">
      <label htmlFor={id} className="flex justify-between text-[13px] font-medium">
        {rotulo}
        {max !== undefined && (
          <span
            id={`${id}-contador`}
            className={cn(
              "font-mono text-[11px]",
              n > max
                ? "text-destructive"
                : n > max * 0.9
                  ? "text-flame-foreground"
                  : "text-subtle",
            )}
          >
            {n}/{max}
          </span>
        )}
      </label>
      {ajuda && <span className="text-xs text-subtle">{ajuda}</span>}
      <Textarea
        id={id}
        ref={ref}
        rows={linhas}
        readOnly={readOnly}
        value={valor}
        onChange={(e) => onChange(e.target.value)}
        onBlur={() => setTocado(true)}
        aria-invalid={mostrarErro ? true : undefined}
        aria-describedby={
          [max !== undefined && `${id}-contador`, mostrarErro && `${id}-erro`]
            .filter(Boolean)
            .join(" ") || undefined
        }
        className="rounded-lg border-input bg-card"
      />
      {variaveis && !readOnly && (
        <div className="flex flex-wrap items-center gap-1.5">
          <span className="text-xs text-subtle">Inserir:</span>
          {VARIAVEIS.map(([v, nome]) => (
            <button
              key={v}
              type="button"
              onClick={() => inserir(v)}
              className={cn(
                "h-7 rounded-chip border border-dashed border-primary bg-lavender px-2.5 font-mono text-xs text-primary",
                foco,
              )}
            >
              {nome}
            </button>
          ))}
        </div>
      )}
      {mostrarErro && <MensagemErro id={`${id}-erro`}>{mostrarErro}</MensagemErro>}
    </div>
  );
}

const UNIDADES: { id: string; nome: string; fator: number }[] = [
  { id: "min", nome: "minutos", fator: 1 },
  { id: "h", nome: "horas", fator: 60 },
  { id: "d", nome: "dias", fator: 1440 },
];

/** Duração: número + unidade em pt-BR; o grafo guarda minutos inteiros (contrato). */
export function CampoDuracao({
  rotulo,
  minutos,
  max,
  unidades,
  erro,
  readOnly,
  onChange,
}: {
  rotulo: string;
  minutos: unknown;
  max: number;
  unidades: string[];
  erro: string;
  readOnly: boolean;
  onChange: (minutos: number) => void;
}) {
  const id = useId();
  const opcoes = UNIDADES.filter((u) => unidades.includes(u.id));
  const inicial = typeof minutos === "number" && minutos > 0 ? minutos : 0;
  const unidadeInicial =
    [...opcoes].reverse().find((u) => inicial > 0 && inicial % u.fator === 0) ?? opcoes[0]!;
  const [unidade, setUnidade] = useState(unidadeInicial.id);
  const [textoValor, setTextoValor] = useState(
    inicial ? String(inicial / unidadeInicial.fator) : "",
  );
  const fator = opcoes.find((u) => u.id === unidade)!.fator;
  const valido =
    Number.isInteger(minutos) && (minutos as number) >= 1 && (minutos as number) <= max;

  // Campo vazio vira 0 (fora do limite): o erro aparece em vez de ficar o valor antigo no grafo.
  const aplicar = (txt: string, f: number) => {
    const n = Number(txt.replace(",", "."));
    if (!txt.trim()) onChange(0);
    else if (Number.isFinite(n)) onChange(Math.round(n * f * 1000) / 1000);
  };

  return (
    <Campo rotulo={rotulo} erro={valido ? null : erro}>
      {(erroId) => (
        <div className="flex gap-2">
          <label htmlFor={id} className="sr-only">
            {rotulo}
          </label>
          <Input
            id={id}
            inputMode="decimal"
            readOnly={readOnly}
            value={textoValor}
            onChange={(e) => {
              setTextoValor(e.target.value);
              aplicar(e.target.value, fator);
            }}
            aria-invalid={valido ? undefined : true}
            aria-describedby={erroId}
            className="h-[42px] w-24 rounded-lg border-input bg-card font-mono"
          />
          <Segmentado
            rotulo="Unidade"
            opcoes={opcoes.map((u) => [u.id, u.nome] as [string, string])}
            valor={unidade}
            disabled={readOnly}
            onChange={(u) => {
              // Trocar a unidade converte o número (90 min vira 1,5 h), sem mudar o tempo salvo.
              const f = UNIDADES.find((x) => x.id === u)!.fator;
              setUnidade(u);
              if (typeof minutos === "number" && minutos > 0) {
                setTextoValor(String(Math.round((minutos / f) * 1000) / 1000).replace(".", ","));
              }
            }}
          />
        </div>
      )}
    </Campo>
  );
}

/** Prévia no Instagram (pacote): cabeçalho da conta, balão recebido e os botões ou respostas rápidas.
 *  Botão de link leva o ícone ExternalLink, como no Instagram. */
export function PreviaInstagram({
  conta,
  texto,
  botoes,
  rapidas,
}: {
  conta: string;
  texto: string;
  botoes: { titulo: string; link: boolean }[];
  rapidas: string[];
}) {
  const iniciais = conta.replace(/^@/, "").slice(0, 2).toUpperCase() || "IG";
  return (
    <div className="flex flex-col gap-2">
      <span className="text-[13px] font-medium">Prévia no Instagram</span>
      <CardWf className="flex flex-col gap-2 p-3.5">
        <div className="flex items-center gap-2 border-b pb-2.5">
          <span className="grid size-7 place-items-center rounded-full bg-primary text-[10px] font-bold text-primary-foreground">
            {iniciais}
          </span>
          <span className="text-[13px] font-semibold">{conta.replace(/^@/, "")}</span>
        </div>
        <div className="max-w-[88%] self-start whitespace-pre-wrap rounded-[18px_18px_18px_6px] bg-bubble-in px-3 py-2 text-[13px] text-bubble-in-foreground [overflow-wrap:anywhere]">
          {exemplo(texto) || " "}
        </div>
        {botoes.map((b, i) => (
          <div
            key={i}
            className="flex h-[34px] w-[min(88%,240px)] items-center justify-center gap-1.5 rounded-[10px] border border-border-strong px-2 text-[13px] font-semibold text-primary"
          >
            {b.link && <ExternalLink className="size-3.5 shrink-0" aria-hidden />}
            <span className="truncate">{b.titulo || " "}</span>
          </div>
        ))}
        {rapidas.length > 0 && (
          <div className="flex flex-wrap gap-1.5">
            {rapidas.map((r, i) => (
              <span
                key={i}
                className="inline-flex h-8 items-center rounded-full border border-border-strong px-3 text-[13px] font-semibold text-primary"
              >
                {r || " "}
              </span>
            ))}
          </div>
        )}
      </CardWf>
    </div>
  );
}
