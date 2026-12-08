// Variáveis do template (mw-email-template/variables.ts): first_name, name, email e custom.<chave> dos campos
// personalizados do workspace. Clicar copia a variável; o ícone Copy vira Check por 2 s, sem texto novo.
import { useState } from "react";
import { Check, Copy } from "lucide-react";

import { foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useCustomFields } from "@/hooks/useCustomFields";

const FIXAS = ["first_name", "name", "email"];

function Variavel({ nome }: { nome: string }) {
  const [copiado, setCopiado] = useState(false);
  const texto = `{{${nome}}}`;
  async function copiar() {
    try {
      await navigator.clipboard.writeText(texto);
      setCopiado(true);
      window.setTimeout(() => setCopiado(false), 2000);
    } catch {
      setCopiado(false);
    }
  }
  return (
    <li>
      <button
        type="button"
        onClick={() => void copiar()}
        aria-label={`Copiar ${texto}`}
        className={cn(
          "flex w-full items-center justify-between gap-2 rounded-md px-2 py-1.5 text-left hover:bg-primary/[0.04]",
          foco,
        )}
      >
        <span className="min-w-0 truncate font-mono text-xs">{texto}</span>
        {copiado ? (
          <Check className="size-4 shrink-0 text-success" strokeWidth={1.8} aria-hidden />
        ) : (
          <Copy className="size-4 shrink-0 text-subtle" strokeWidth={1.6} aria-hidden />
        )}
      </button>
    </li>
  );
}

export function Variaveis() {
  const { fields } = useCustomFields();
  return (
    <nav aria-label="Variáveis" className="flex flex-col gap-2">
      <h2 className="text-[13px] font-medium">Variáveis</h2>
      <ul className="flex flex-col">
        {[...FIXAS, ...fields.map((f) => `custom.${f.key}`)].map((v) => (
          <Variavel key={v} nome={v} />
        ))}
      </ul>
    </nav>
  );
}
