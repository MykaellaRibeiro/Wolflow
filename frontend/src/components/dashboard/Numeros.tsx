// Uma fonte para o markup dos números do painel (#299), nos cartões e nos blocos: o valor em mono tabular, "aprox." com
// espaço antes (o leitor de tela ouve "2.210 aprox.", #293) e nunca no 0 (#294), e o "—" da taxa sem divisor com um
// texto para o leitor de tela.
import { cn } from "@/components/wolflow/cn";
import { MONO, SEM_TAXA, numero } from "./formato";

export type ItemNumero = {
  rotulo: string;
  /** Inteiro ou taxa já formatada. */
  valor: number | string;
  aprox?: boolean;
};

/** O valor de um número: inteiro em pt-BR, taxa como veio, "—" com texto alternativo e "aprox." quando cabe. */
export function Valor({ valor, aprox = false }: { valor: number | string; aprox?: boolean }) {
  if (valor === SEM_TAXA) {
    return (
      <>
        <span aria-hidden>{SEM_TAXA}</span>
        <span className="sr-only">sem dado</span>
      </>
    );
  }
  const texto = typeof valor === "number" ? numero(valor) : valor;
  if (!aprox || valor === 0) return <>{texto}</>;
  return (
    <>
      {texto}{" "}
      <span className="font-sans text-xs font-normal tracking-normal text-muted-foreground">
        aprox.
      </span>
    </>
  );
}

const TAMANHO = {
  // Cartão do canal: o número principal.
  principal: "text-[clamp(28px,3vw,36px)] font-semibold leading-none tracking-[-0.03em]",
  // Números de apoio do cartão e totais dos blocos: menores que o principal (#291, #295).
  apoio: "text-[17px] font-semibold leading-tight tracking-[-0.01em]",
  // Números de cada item das listas (rankings).
  lista: "text-[13px] font-medium leading-tight",
} as const;

/** Lista de números (dl > div > dt + dd). `colunas` vem pronto da tela que chama (a grade depende do lugar). */
export function Numeros({
  itens,
  tamanho = "apoio",
  colunas,
  className,
}: {
  itens: ItemNumero[];
  tamanho?: keyof typeof TAMANHO;
  colunas: string;
  className?: string;
}) {
  return (
    <dl className={cn("grid gap-x-4 gap-y-3", colunas, className)}>
      {itens.map((n) => (
        <div key={n.rotulo} className="flex min-w-0 flex-col gap-1">
          <dt className="text-[13px] text-muted-foreground">{n.rotulo}</dt>
          <dd
            className={cn(
              MONO,
              TAMANHO[tamanho],
              n.aprox && "flex flex-wrap items-baseline gap-x-1",
            )}
          >
            <Valor valor={n.valor} aprox={n.aprox ?? false} />
          </dd>
        </div>
      ))}
    </dl>
  );
}
