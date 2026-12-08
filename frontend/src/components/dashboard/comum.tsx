// Peças comuns dos blocos detalhados (03-FLUXO seção 2): o bloco do canal, as partes e os estados de cada leitura.
// Cada leitura tem o próprio carregando, vazio, erro e sem permissão: a lista com erro não derruba o gráfico do mesmo
// bloco, e um bloco com erro não derruba os outros.
import type { ReactNode } from "react";
import { Link } from "@tanstack/react-router";
import { AlertCircle, ArrowRight, Lock } from "lucide-react";

import { Esqueleto, EstadoErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { ApiError, messageFor } from "@/lib/api";
import { CANAIS, SUPERFICIE, type ChaveCanal } from "./canais";

export type Leitura = { loading: boolean; error: unknown; retry: () => void };
const GENERICA = "Não foi possível carregar o painel. Tente de novo em instantes.";

/** O bloco de um canal: título com a pastilha do canal, "Ver tudo" e o conteúdo (gráfico à esquerda, lista à
 *  direita a partir de xl). Peso visual menor que o dos cartões (#295): sem número grande, título de 15 px. */
export function Bloco({
  id,
  canal,
  titulo,
  children,
}: {
  id: string;
  canal: ChaveCanal;
  titulo: string;
  children: ReactNode;
}) {
  const c = CANAIS[canal];
  return (
    <section
      aria-labelledby={id}
      className={cn(SUPERFICIE, "flex min-w-0 flex-col gap-5 p-[clamp(16px,2.4vw,24px)]")}
    >
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h2 id={id} className="flex items-center gap-2.5 text-[15px] font-semibold">
          <span className={cn("grid size-8 place-items-center rounded-lg", c.pastilha)}>
            <c.icone className="size-4" strokeWidth={1.7} aria-hidden />
          </span>
          {titulo}
        </h2>
        <Link
          to={c.verTudo}
          className={cn(
            "inline-flex items-center gap-1 rounded-md text-[13px] font-medium text-primary underline-offset-4 hover:underline",
            foco,
          )}
        >
          Ver tudo
          <span className="sr-only"> de {c.titulo}</span>
          <ArrowRight className="size-3.5" strokeWidth={1.8} aria-hidden />
        </Link>
      </div>
      {children}
    </section>
  );
}

/** Metade de um bloco com título próprio (o gráfico ou a lista). */
export function Parte({
  id,
  titulo,
  acao,
  children,
}: {
  id: string;
  titulo: string;
  acao?: ReactNode;
  children: ReactNode;
}) {
  return (
    <section aria-labelledby={id} className="flex min-w-0 flex-col gap-3">
      <div className="flex min-h-8 flex-wrap items-center justify-between gap-2">
        <h3 id={id} className="text-[14px] font-semibold">
          {titulo}
        </h3>
        {acao}
      </div>
      {children}
    </section>
  );
}

/** Os estados de uma leitura: esqueleto, sem permissão (42501, sem cartão dentro do cartão, #293), erro que fala da
 *  parte (P0002 sem "Tentar de novo", que não resolveria, #292) e, com dado, o conteúdo. */
export function Estado({
  rotulo,
  leitura,
  esqueleto,
  children,
}: {
  rotulo: string;
  leitura: Leitura;
  esqueleto: ReactNode;
  children: () => ReactNode;
}) {
  if (leitura.loading) {
    return (
      <div
        role="status"
        aria-busy="true"
        aria-label={`Carregando ${rotulo}`}
        className="flex flex-col gap-3"
      >
        {esqueleto}
      </div>
    );
  }
  const e = leitura.error;
  if (e instanceof ApiError && e.code === "42501") {
    return (
      <p className="flex items-center gap-2 py-4 text-[13px] text-muted-foreground">
        <Lock className="size-4 shrink-0" strokeWidth={1.7} aria-hidden />
        {messageFor("42501")}
      </p>
    );
  }
  if (e) {
    // P0002 sem "Tentar de novo" de propósito: tentar de novo não muda o resultado (pendência #292).
    const naoEncontrado = e instanceof ApiError && e.code === "P0002";
    // A frase genérica do api.ts fala do painel inteiro: aqui a frase fala da parte que não carregou.
    const texto = naoEncontrado
      ? messageFor("P0002")
      : e instanceof ApiError && e.message && e.message !== GENERICA
        ? e.message
        : `Não foi possível carregar ${rotulo}. Tente de novo em instantes.`;
    // O EstadoErro sempre traz "Tentar de novo": o P0002 usa o mesmo alerta sem o botão.
    return naoEncontrado ? (
      <div role="alert" className="flex items-start gap-3.5 rounded-card bg-destructive-soft p-5">
        <AlertCircle className="mt-px size-[22px] shrink-0 text-destructive" strokeWidth={1.6} />
        <span className="text-[15px]">{texto}</span>
      </div>
    ) : (
      <EstadoErro texto={texto} onTentar={leitura.retry} />
    );
  }
  return <>{children()}</>;
}

export const ESQUELETO_SERIE = (
  <>
    <Esqueleto className="h-[56px] rounded-lg" />
    <Esqueleto className="h-[220px] rounded-lg" />
  </>
);
export const ESQUELETO_LISTA = (
  <>
    <Esqueleto className="h-14 rounded-lg" />
    <Esqueleto className="h-14 rounded-lg" />
    <Esqueleto className="h-14 rounded-lg" />
  </>
);
