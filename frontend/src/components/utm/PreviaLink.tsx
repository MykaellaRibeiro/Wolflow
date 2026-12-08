// Prévia do link com a UTM (utm_preview): o endereço como vai sair, com os parâmetros utm_ em destaque, um por linha.
import { useId } from "react";

import { Esqueleto, MensagemErro } from "@/components/wolflow/base";
import { ApiError, messageFor } from "@/lib/api";

const decodificar = (s: string) => {
  try {
    return decodeURIComponent(s);
  } catch {
    return s;
  }
};

export function PreviaLink({
  link,
  carregando,
  erro,
  exemplo,
  nota,
}: {
  link: string | undefined;
  carregando: boolean;
  erro: unknown;
  /** O link da prévia é o de exemplo (a mensagem não tem link). */
  exemplo?: boolean | undefined;
  nota?: string | undefined;
}) {
  const id = useId();
  let corpo;
  if (carregando) {
    corpo = (
      <div role="status" aria-label="Carregando a prévia" className="flex flex-col gap-1.5 p-3">
        <Esqueleto className="h-3 w-4/5" />
        <Esqueleto className="h-3 w-3/5" />
      </div>
    );
  } else if (erro) {
    corpo = (
      <div className="p-3">
        <MensagemErro alerta>
          {erro instanceof ApiError ? erro.message : messageFor(null)}
        </MensagemErro>
      </div>
    );
  } else if (link) {
    const [base, query = ""] = link.split("?");
    const partes = query.split("&").filter(Boolean);
    corpo = (
      <p
        className="p-3 font-mono text-xs leading-relaxed [overflow-wrap:anywhere]"
        aria-describedby={id}
      >
        <span className="text-muted-foreground">{base}</span>
        {partes.map((p, i) => {
          const [k, v = ""] = p.split("=");
          const utm = k?.startsWith("utm_");
          return (
            <span key={i} className="block">
              <span className="text-subtle">{i === 0 ? "?" : "&"}</span>
              <span className={utm ? "text-primary" : "text-muted-foreground"}>{k}</span>
              <span className="text-subtle">=</span>
              <span className={utm ? "font-medium text-foreground" : "text-muted-foreground"}>
                {decodificar(v)}
              </span>
            </span>
          );
        })}
      </p>
    );
  }
  return (
    <div className="flex min-w-0 flex-col gap-1.5">
      <span id={id} className="text-xs text-subtle">
        Prévia do link{exemplo ? " (link de exemplo)" : ""}
      </span>
      <div className="min-h-[52px] rounded-lg bg-sunken" aria-live="polite">
        {corpo}
      </div>
      {nota && <span className="text-xs text-subtle">{nota}</span>}
    </div>
  );
}
