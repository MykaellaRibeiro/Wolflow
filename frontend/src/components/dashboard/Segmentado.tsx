// Escolha de uma opção entre poucas (o período do painel, a ordem das campanhas): botões com aria-pressed num trilho.
// A borda do trilho identifica o controle: usa --input, a borda de campo a 3:1 (medido no pior caso: claro 3,05:1 no
// fundo com o gradiente, escuro 3,06:1 contra o cartão). As bordas dos cartões são decorativas e ficam em --border.
import { foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";

export function Segmentado<T extends string | number>({
  rotulo,
  opcoes,
  valor,
  onValor,
}: {
  rotulo: string;
  opcoes: { valor: T; rotulo: string }[];
  valor: T;
  onValor: (v: T) => void;
}) {
  return (
    <div
      role="group"
      aria-label={rotulo}
      className="inline-flex gap-0.5 rounded-full border border-input bg-card/70 p-0.5"
    >
      {opcoes.map((o) => (
        <button
          key={String(o.valor)}
          type="button"
          aria-pressed={valor === o.valor}
          onClick={() => onValor(o.valor)}
          className={cn(
            "h-8 cursor-pointer rounded-full px-3 text-[13px] font-medium transition-colors motion-reduce:transition-none",
            valor === o.valor
              ? "bg-primary text-primary-foreground"
              : "text-muted-foreground hover:text-foreground",
            foco,
          )}
        >
          {o.rotulo}
        </button>
      ))}
    </div>
  );
}
