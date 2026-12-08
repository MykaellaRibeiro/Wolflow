// Moldura comum dos blocos (nó do EditorFluxo.tsx, medidas do 04-DESIGN): card raio 10, cabeçalho 44 px com o
// ícone do canal (glifo do Instagram nos blocos do Instagram) e o tipo do bloco; condição e esperar com o
// cabeçalho colorido. Porta de entrada à esquerda; a saída padrão é a linha "Próximo passo" no canto de baixo
// (primary) e cada botão tem saída própria (flame). Condição: "Passou" em success e "Não passou" em destructive.
// Botão de link aparece como botão com ExternalLink e sem porta.
// Erro da última validação (texto de produto, issueText): anel destructive 1,5 px + ícone no cabeçalho + texto. Selecionado: anel primary 2 px.
// Aviso do último salvar ou publicar (warningText, não barra): anel warning 1,5 px + triângulo no cabeçalho + texto. Com erro
// e aviso no mesmo bloco, a cor é a do erro e os dois textos aparecem.
import { Fragment, useContext, type CSSProperties, type ReactNode } from "react";
import { Handle, Position, useReactFlow, type NodeProps } from "@xyflow/react";
import { AlertCircle, AlertTriangle, ExternalLink, Trash2, type LucideIcon } from "lucide-react";

import { Esqueleto, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useTags } from "@/hooks/useTags";
import {
  isIncomplete,
  NodeIssuesContext,
  NodeWarningsContext,
  outputsOf,
  rowsOf,
  type BuilderNode,
  type Output,
} from "../flowGraph";
import {
  CONDITION_TONE,
  NODE_HEADER,
  NODE_ICON,
  NODE_INSTAGRAM,
  NODE_TONE,
  nodeTitle,
  nodeWidth,
} from "../nodeLook";

// Porta do pacote: 12 px, borda de 2 px na cor do tom, fundo do card. Estilo inline porque o CSS do
// xyflow não está em camada e venceria as classes do Tailwind. Sem ligação (modo leitura) a porta
// some, mas continua no lugar para a ligação ancorar.
type TomPorta = Output["tone"] | "success" | "destructive";
const porta = (tone: TomPorta, ativa: boolean, extra?: CSSProperties): CSSProperties => ({
  opacity: ativa ? 1 : 0,
  width: 12,
  height: 12,
  border: `2px solid hsl(var(--${tone}))`,
  background: "hsl(var(--card))",
  ...extra,
});

const VARIAVEL = /(\{\{(?:first_name|username)\}\})/;

/** Texto com {{first_name}} e {{username}} destacados, sem trocar pelo valor. */
export function ComVariaveis({ texto }: { texto: string }) {
  return (
    <>
      {texto.split(VARIAVEL).map((parte, i) =>
        VARIAVEL.test(parte) ? (
          <span
            key={i}
            className="rounded-[4px] bg-lavender px-px font-mono text-[0.92em] text-primary"
          >
            {parte}
          </span>
        ) : (
          <Fragment key={i}>{parte}</Fragment>
        ),
      )}
    </>
  );
}

/** Nome da tag pelo id do grafo. Carregando: esqueleto. Tag que não existe mais: aviso em flame. */
export function NomeTag({ id }: { id: unknown }) {
  const { tags, loading } = useTags();
  if (loading) return <Esqueleto className="inline-block h-3 w-14 align-middle" />;
  const nome = tags.find((t) => t.id === id)?.name;
  if (nome) return <span className="text-foreground">{nome}</span>;
  return (
    <span className="inline-flex items-center gap-1 font-medium text-flame-foreground">
      <AlertTriangle className="size-3" strokeWidth={1.8} aria-hidden />
      tag apagada
    </span>
  );
}

/** Glifo do Instagram (public/brand/instagram-glifo.svg) como máscara: pega a cor do texto nos dois temas. */
export function GlifoInstagram({ className }: { className?: string }) {
  return (
    <span
      aria-hidden
      className={cn("inline-block bg-current", className)}
      style={{
        mask: "url(/brand/instagram-glifo.svg) center / contain no-repeat",
        WebkitMask: "url(/brand/instagram-glifo.svg) center / contain no-repeat",
      }}
    />
  );
}

/** Linha de apoio do corpo do bloco (text-xs muted, como no pacote). */
export function Apoio({ children, className }: { children: ReactNode; className?: string }) {
  return <span className={cn("text-xs text-muted-foreground", className)}>{children}</span>;
}

export function NodeBase({
  id,
  type,
  data,
  selected,
  isConnectable,
  icone,
  titulo,
  children,
}: NodeProps<BuilderNode> & { icone?: LucideIcon; titulo?: string; children?: ReactNode }) {
  const issues = useContext(NodeIssuesContext).get(id) ?? [];
  const avisos = useContext(NodeWarningsContext).get(id) ?? [];
  const { deleteElements } = useReactFlow();
  const Icone = icone ?? NODE_ICON[type];
  const nome = titulo ?? nodeTitle(type, data);
  // A saída padrão sem rótulo vira a linha "Próximo passo", a última do bloco.
  const padrao = outputsOf(type, data).find((o) => o.id === null && !o.label);
  const proprias: Output[] = padrao
    ? [...rowsOf(type, data), { ...padrao, label: "Próximo passo" }]
    : rowsOf(type, data);
  const tomDe = (o: Output): TomPorta =>
    (type === "condition" && o.id !== null && CONDITION_TONE[o.id]) || o.tone;
  const instagram = NODE_INSTAGRAM.includes(type);
  const cabecalho = NODE_HEADER[type];
  const erro = issues.join(" ");
  const aviso = avisos.join(" ");
  return (
    <div
      style={{ width: nodeWidth(type) }}
      className={cn(
        "relative rounded-[10px] bg-card text-card-foreground shadow-card",
        // O xyflow tira o contorno do nó em foco; o anel de foco volta aqui, separado da seleção.
        "in-focus-visible:outline-2 in-focus-visible:outline-offset-4 in-focus-visible:outline-ring",
        // Erro e seleção juntos: anel de erro com recuo, para a seleção não sumir.
        erro
          ? selected
            ? "ring-2 ring-destructive ring-offset-2 ring-offset-sunken"
            : "ring-[1.5px] ring-destructive"
          : aviso
            ? selected
              ? "ring-2 ring-warning ring-offset-2 ring-offset-sunken"
              : "ring-[1.5px] ring-warning"
            : selected && "ring-2 ring-primary",
      )}
    >
      {type !== "trigger" && (
        <Handle
          type="target"
          position={Position.Left}
          aria-label={`Entrada de ${nome}`}
          style={porta("primary", isConnectable, { top: 22 })}
        />
      )}
      <div className={cn("flex h-11 items-center gap-2 rounded-t-[10px] border-b px-3", cabecalho)}>
        <span
          className={cn(
            "grid size-[26px] shrink-0 place-items-center rounded-[6px]",
            cabecalho ? "bg-card" : (NODE_TONE[type] ?? "bg-muted text-muted-foreground"),
          )}
        >
          {instagram ? (
            <GlifoInstagram className="size-4" />
          ) : (
            <Icone className="size-4" strokeWidth={1.7} aria-hidden />
          )}
        </span>
        <span className="flex-1 truncate text-[13px] font-semibold">{nome}</span>
        {/* Lixeira só no bloco selecionado, para quem edita (sem ligação = modo leitura) e nunca no
            gatilho: o fluxo precisa de um, e só um. Apaga junto as ligações e entra no Desfazer. */}
        {selected && isConnectable && type !== "trigger" && (
          <button
            type="button"
            aria-label={`Apagar bloco ${nome}`}
            title={`Apagar bloco ${nome}`}
            onClick={() => void deleteElements({ nodes: [{ id }] })}
            className={cn(
              "nodrag nopan grid size-7 shrink-0 place-items-center rounded-lg text-muted-foreground hover:bg-destructive-soft hover:text-destructive",
              foco,
            )}
          >
            <Trash2 className="size-3.5" strokeWidth={1.8} aria-hidden />
          </button>
        )}
        {erro && (
          <span title={erro} className="grid place-items-center">
            <AlertCircle className="size-4 text-destructive" strokeWidth={1.8} aria-hidden />
            <span className="sr-only">Erro: {erro}</span>
          </span>
        )}
        {aviso && !erro && (
          <span title={aviso} className="grid place-items-center">
            <AlertTriangle className="size-4 text-warning" strokeWidth={1.8} aria-hidden />
            <span className="sr-only">Aviso: {aviso}</span>
          </span>
        )}
      </div>
      <div className="flex flex-col gap-2 p-3">
        {/* Com erro do save, a mensagem do erro já diz o que falta. */}
        {isIncomplete(type, data)
          ? !erro && (
              <span className="text-xs font-medium text-flame-foreground">
                Configure este bloco
              </span>
            )
          : children}
        {proprias.map((o) => (
          <div
            key={o.id ?? "padrao"}
            className={cn(
              "relative flex items-center px-2.5 text-xs font-medium",
              (o.kind === "button" || o.kind === "link") &&
                "h-9 justify-center gap-1.5 rounded-[6px] border border-border-strong",
              o.kind === "quick_reply" &&
                "h-7 justify-center rounded-full border border-border-strong",
              // Saída de lógica: só o rótulo junto da porta, sem fundo (fundo cinza lia como campo).
              !o.kind && "h-6 justify-end",
              tomDe(o) === "success" && "text-success",
              tomDe(o) === "destructive" && "text-destructive",
              o.id === null && !o.kind && "text-muted-foreground",
            )}
          >
            {o.kind === "link" && (
              <ExternalLink className="size-3 shrink-0" strokeWidth={1.8} aria-hidden />
            )}
            <span className="truncate">{o.label}</span>
            {o.kind !== "link" && (
              <Handle
                type="source"
                {...(o.id === null ? {} : { id: o.id })}
                position={Position.Right}
                aria-label={`Saída ${o.label} de ${nome}`}
                style={porta(tomDe(o), isConnectable, { right: -14 })}
              />
            )}
          </div>
        ))}
        {issues.map((m, i) => (
          <span key={i} className="text-xs text-destructive">
            {m}
          </span>
        ))}
        {avisos.map((m, i) => (
          <span key={`aviso-${i}`} className="text-xs text-warning">
            {m}
          </span>
        ))}
      </div>
    </div>
  );
}
