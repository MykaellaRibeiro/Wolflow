/**
 * WolFlow · peças base compartilhadas pelas telas, iguais às de docs/design/base.tsx.
 * Cores e fontes só por tokens (src/styles.css). A barra de prévia do pacote não vem para cá.
 */
import * as React from "react";
import { AlertCircle, AlertTriangle, CheckCircle2, Loader2, Lock } from "lucide-react";

import { Button, type ButtonProps } from "@/components/ui/button";
import { cn } from "./cn";

/** Rótulo de seção: [Assim], mono, laranja de texto (flame-foreground, AA). Obrigatório acima de todo título. */
export function RotuloSecao({
  children,
  className,
}: {
  children: React.ReactNode;
  className?: string;
}) {
  return (
    <span className={cn("block font-mono text-label text-flame-foreground", className)}>
      [{children}]
    </span>
  );
}

/** Título: serifada de exibição (font-display), peso regular, entrelinha justa. A palavra de destaque vai
 *  em <Destaque> (itálico em title-accent); o resto fica em title. */
export function CabecalhoPagina({
  rotulo,
  titulo,
  apoio,
  acao,
}: {
  rotulo: string;
  titulo: React.ReactNode;
  apoio?: string;
  acao?: React.ReactNode;
}) {
  return (
    <div className="flex flex-wrap items-end justify-between gap-4">
      <div className="flex flex-col gap-1.5">
        <RotuloSecao>{rotulo}</RotuloSecao>
        <h1 className="font-display text-[clamp(34px,4vw,48px)] font-normal text-title leading-[1.02] tracking-[-0.02em]">
          {titulo}
        </h1>
        {apoio && <p className="text-[15px] text-muted-foreground">{apoio}</p>}
      </div>
      {acao}
    </div>
  );
}

/** Palavra de destaque do título: itálico em title-accent (roxo vivo no claro, lilás no escuro; AA nos dois temas). */
export function Destaque({ children }: { children: React.ReactNode }) {
  return <em className="text-title-accent">{children}</em>;
}

/** Botão principal: fundo do card + borda + brilho que pulsa e nunca apaga. Nunca preenchido de laranja. */
export const BotaoPrincipal = React.forwardRef<
  HTMLButtonElement,
  ButtonProps & { carregando?: boolean; textoCarregando?: string }
>(({ className, carregando, textoCarregando, children, disabled, onClick, ...props }, ref) => (
  <Button
    ref={ref}
    disabled={disabled}
    // Carregando fica com aria-disabled, não disabled: o foco continua no botão.
    aria-disabled={carregando || undefined}
    aria-busy={carregando || undefined}
    onClick={(e) => {
      if (carregando) return e.preventDefault();
      onClick?.(e);
    }}
    className={cn(
      "h-10 gap-2 rounded-lg border border-glow-border bg-glow-bg px-[18px] text-sm font-semibold text-glow-foreground",
      "animate-glow-pulse transition-transform hover:-translate-y-px hover:animate-none hover:bg-glow-bg hover:shadow-glow-strong",
      // A animação ocupa o box-shadow; no foco ela para para o anel aparecer junto do brilho.
      "focus-visible:animate-none focus-visible:shadow-glow-strong motion-reduce:animate-none motion-reduce:shadow-glow",
      // Enviando não esmaece (nem com o fieldset desabilitado); só esmaece desabilitado por outro motivo.
      "aria-disabled:pointer-events-none",
      carregando && "disabled:opacity-100",
      className,
    )}
    {...props}
  >
    {carregando ? (
      <>
        <Loader2 className="size-4 animate-spin" />
        {textoCarregando ?? children}
      </>
    ) : (
      children
    )}
  </Button>
));
BotaoPrincipal.displayName = "BotaoPrincipal";

export const BotaoSecundario = React.forwardRef<
  HTMLButtonElement,
  ButtonProps & { carregando?: boolean }
>(({ className, carregando, onClick, ...props }, ref) => (
  <Button
    ref={ref}
    variant="outline"
    // Ocupado fica com aria-disabled, não disabled: esmaece como no pacote e o foco continua no botão.
    aria-disabled={carregando || undefined}
    aria-busy={carregando || undefined}
    onClick={(e) => {
      if (carregando) return e.preventDefault();
      onClick?.(e);
    }}
    // shadow-xs aqui é o shadow-sm do Tailwind 3 em que o pacote foi desenhado.
    className={cn(
      "h-10 rounded-lg border-border-strong bg-card text-sm font-medium shadow-xs hover:border-primary hover:bg-card",
      "aria-disabled:pointer-events-none aria-disabled:opacity-50",
      className,
    )}
    {...props}
  />
));
BotaoSecundario.displayName = "BotaoSecundario";

/** Confirmação de janela (o AlertDialogAction do pacote). Ocupado: aria-disabled + ícone girando, e o foco fica no botão. */
export const BotaoConfirmar = React.forwardRef<
  HTMLButtonElement,
  ButtonProps & { destrutivo?: boolean; carregando?: boolean }
>(({ className, destrutivo, carregando, onClick, children, ...props }, ref) => (
  <Button
    ref={ref}
    aria-disabled={carregando || undefined}
    aria-busy={carregando || undefined}
    onClick={(e) => {
      if (carregando) return e.preventDefault();
      onClick?.(e);
    }}
    className={cn(
      "rounded-lg aria-disabled:pointer-events-none aria-disabled:opacity-50",
      destrutivo && "bg-destructive text-destructive-foreground hover:bg-destructive/90",
      className,
    )}
    {...props}
  >
    {carregando && <Loader2 className="size-4 animate-spin" aria-hidden />}
    {children}
  </Button>
));
BotaoConfirmar.displayName = "BotaoConfirmar";

export type Tom = "sucesso" | "neutro" | "aviso" | "erro" | "flame";
const TONS: Record<Tom, string> = {
  sucesso: "bg-success-soft text-success",
  neutro: "bg-muted text-muted-foreground",
  aviso: "bg-warning-soft text-warning",
  erro: "bg-destructive-soft text-destructive",
  flame: "bg-flame-soft text-flame-foreground",
};

export function Etiqueta({
  tom,
  children,
  className,
}: {
  tom: Tom;
  children: React.ReactNode;
  className?: string;
}) {
  return (
    <span
      className={cn(
        "inline-flex h-[22px] shrink-0 items-center gap-1.5 rounded-full px-2.5 text-xs font-medium",
        TONS[tom],
        className,
      )}
    >
      <span className="size-1.5 rounded-full bg-current" />
      {children}
    </span>
  );
}

export function ChipTag({
  children,
  className,
}: {
  children: React.ReactNode;
  className?: string;
}) {
  return (
    <span
      className={cn(
        "inline-flex h-5 items-center rounded-chip bg-muted px-2 text-[11px] text-muted-foreground",
        className,
      )}
    >
      {children}
    </span>
  );
}

/** Card: sem borda. A borda é o brilho interno no topo + sombra. */
export function CardWf({ className, ...props }: React.HTMLAttributes<HTMLDivElement>) {
  return <div className={cn("rounded-card bg-card shadow-card", className)} {...props} />;
}

export function Esqueleto({ className }: { className?: string }) {
  return (
    <div
      className={cn(
        "rounded-md bg-[linear-gradient(90deg,hsl(var(--skeleton))_0,hsl(var(--skeleton-hi))_50%,hsl(var(--skeleton))_100%)] bg-[length:300px_100%] animate-shimmer motion-reduce:animate-none",
        className,
      )}
    />
  );
}

const LARGURAS = [
  ["42%", "64%"],
  ["56%", "38%"],
  ["34%", "58%"],
  ["48%", "44%"],
  ["38%", "62%"],
];

export function ListaEsqueleto({
  linhas = 5,
  rotulo = "Carregando",
}: {
  linhas?: number;
  rotulo?: string;
}) {
  return (
    <CardWf className="py-2" role="status" aria-busy="true" aria-label={rotulo}>
      {Array.from({ length: linhas }).map((_, i) => (
        <div key={i} className="flex items-center gap-3.5 px-5 py-3.5">
          <Esqueleto className="size-9 shrink-0 rounded-lg" />
          <div className="flex flex-1 flex-col gap-2">
            <div style={{ width: LARGURAS[i % 5]?.[0] }}>
              <Esqueleto className="h-[11px]" />
            </div>
            <div style={{ width: LARGURAS[i % 5]?.[1] }}>
              <Esqueleto className="h-[9px]" />
            </div>
          </div>
          <Esqueleto className="h-[22px] w-16 rounded-full" />
        </div>
      ))}
    </CardWf>
  );
}

export function EstadoVazio({
  icone: Icone,
  texto,
  acao,
  nota,
}: {
  icone: React.ElementType;
  texto: string;
  acao?: React.ReactNode;
  nota?: string;
}) {
  return (
    <CardWf className="flex flex-col items-center gap-4 rounded-panel px-6 py-[clamp(32px,6vw,64px)] text-center">
      <span className="grid size-12 place-items-center rounded-xl bg-lavender text-primary">
        <Icone className="size-[22px]" strokeWidth={1.5} />
      </span>
      <p className="max-w-[420px] text-pretty text-[15px]">{texto}</p>
      {acao}
      {nota && <span className="text-[13px] text-subtle">{nota}</span>}
    </CardWf>
  );
}

export function EstadoErro({ texto, onTentar }: { texto: string; onTentar?: () => void }) {
  return (
    <div role="alert" className="flex items-start gap-3.5 rounded-card bg-destructive-soft p-5">
      <AlertCircle className="mt-px size-[22px] shrink-0 text-destructive" strokeWidth={1.6} />
      <div className="flex flex-col gap-3">
        <span className="text-[15px]">{texto}</span>
        <BotaoSecundario className="h-9 self-start" onClick={onTentar}>
          Tentar de novo
        </BotaoSecundario>
      </div>
    </div>
  );
}

export function SemPermissao({ texto }: { texto: string }) {
  return (
    <CardWf className="flex flex-col items-center gap-3.5 rounded-panel px-6 py-[clamp(32px,6vw,56px)] text-center">
      <span className="grid size-12 place-items-center rounded-xl bg-flame-soft text-flame-foreground">
        <Lock className="size-[22px]" strokeWidth={1.5} />
      </span>
      <p className="max-w-[420px] text-pretty text-[15px]">{texto}</p>
    </CardWf>
  );
}

/** Balão: recebido (bubble-in), equipe (bubble-team), automação (bubble-auto + borda tracejada + ícone). */
export function Balao({
  autor,
  children,
  className,
}: {
  autor: "contato" | "equipe" | "automacao";
  children: React.ReactNode;
  className?: string;
}) {
  return (
    <div
      className={cn(
        "px-3.5 py-2.5 text-sm [overflow-wrap:anywhere]",
        autor === "contato" &&
          "rounded-[18px_18px_18px_6px] bg-bubble-in text-bubble-in-foreground",
        autor === "equipe" &&
          "rounded-[18px_18px_6px_18px] bg-bubble-team text-bubble-team-foreground",
        autor === "automacao" &&
          "rounded-[18px_18px_6px_18px] border border-dashed border-primary bg-bubble-auto text-bubble-auto-foreground",
        className,
      )}
    >
      {children}
    </div>
  );
}

/** Foco visível para botões e links soltos (o pacote não desenha foco neles). */
export const foco =
  "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background";

/** Campo do pacote (Login.tsx): 42 px, raio 10, fundo sunken; erro com borda e anel destructive.
 *  shadow-xs é o shadow-sm do Tailwind 3 do pacote; com erro e foco, o anel de foco volta. */
export const campo =
  "h-[42px] rounded-lg border-input bg-sunken shadow-xs aria-[invalid=true]:border-destructive aria-[invalid=true]:ring-[3px] aria-[invalid=true]:ring-destructive-soft aria-[invalid=true]:focus-visible:ring-1 aria-[invalid=true]:focus-visible:ring-ring";

/** Mensagem de erro de campo ou de ação: ícone + texto em destructive, 13 px. */
export function MensagemErro({
  id,
  alerta,
  children,
}: {
  id?: string;
  alerta?: boolean;
  children: React.ReactNode;
}) {
  return (
    <p
      id={id}
      role={alerta ? "alert" : undefined}
      className="flex items-center gap-1.5 text-[13px] text-destructive"
    >
      <AlertCircle className="size-3.5 shrink-0" strokeWidth={1.8} aria-hidden />
      {children}
    </p>
  );
}

/** Aviso (DESIGN.md): raio 12, fundo soft do tom, ícone 18 px na cor do tom. */
export const Aviso = React.forwardRef<
  HTMLDivElement,
  {
    tom: "sucesso" | "aviso" | "erro";
    children: React.ReactNode;
  } & React.HTMLAttributes<HTMLDivElement>
>(({ tom, children, className, ...props }, ref) => {
  const Icone = tom === "sucesso" ? CheckCircle2 : tom === "erro" ? AlertCircle : AlertTriangle;
  return (
    <div
      ref={ref}
      className={cn(
        "flex gap-2.5 rounded-xl p-3.5 text-sm",
        tom === "sucesso" && "bg-success-soft",
        tom === "aviso" && "bg-warning-soft",
        tom === "erro" && "bg-destructive-soft",
        className,
      )}
      {...props}
    >
      <Icone
        className={cn(
          "mt-0.5 size-[18px] shrink-0",
          tom === "sucesso" && "text-success",
          tom === "aviso" && "text-warning",
          tom === "erro" && "text-destructive",
        )}
        strokeWidth={1.7}
        aria-hidden
      />
      <div className="flex min-w-0 flex-col gap-2.5">{children}</div>
    </div>
  );
});
Aviso.displayName = "Aviso";

/** Ajuda de papel: ações de admin somem e aparece este texto. */
export function PecaAoAdmin({ children }: { children: React.ReactNode }) {
  return <span className="text-[13px] text-subtle">{children}</span>;
}
