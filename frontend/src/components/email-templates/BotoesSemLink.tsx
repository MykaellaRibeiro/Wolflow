// Na revisão da campanha nova (B26a; email-2.md:60-61): para cada botão sem link do modelo escolhido, o aviso "Botão sem
// link: <rótulo>" com "Editar o modelo" (abre o editor em outra aba). Não bloqueia o Confirmar. Erro da leitura: nada na
// tela, só o registro no console.
import { useEffect } from "react";
import { Link } from "@tanstack/react-router";

import { Aviso, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { textoDoAviso } from "@/components/email-templates/rotulosEditaveis";
import { useEditaveis } from "@/components/email-templates/useEditaveis";

export function BotoesSemLink({
  workspaceId,
  templateId,
}: {
  workspaceId: string;
  templateId: string;
}) {
  const lista = useEditaveis(workspaceId, templateId);
  useEffect(() => {
    if (lista.error) console.error("Não foi possível ler os botões do modelo.", lista.error);
  }, [lista.error]);
  const semLink = (lista.data?.warnings ?? []).filter((w) => w.type === "button_no_link");
  if (semLink.length === 0) return null;
  return (
    <ul className="flex flex-col gap-2" aria-label="Avisos do modelo">
      {semLink.map((a, i) => (
        <li key={`${a.id}-${i}`}>
          <Aviso tom="aviso">
            <p className="[overflow-wrap:anywhere]">{textoDoAviso(a)}</p>
            <Link
              to="/email/templates/$id"
              params={{ id: templateId }}
              target="_blank"
              rel="noreferrer"
              className={cn(
                "self-start rounded-sm text-[13px] font-medium underline underline-offset-2",
                foco,
              )}
            >
              Editar o modelo
            </Link>
          </Aviso>
        </li>
      ))}
    </ul>
  );
}
