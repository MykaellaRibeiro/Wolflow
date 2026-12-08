// Foto do grupo no painel público (B22d, whatsapp-6): círculo de 48 px no celular e 56 px a partir de sm, com borda
// fina, com a foto (URL assinada de 15 min, só https, já filtrada no resultadosPublicos.ts) e, sem foto ou se ela não
// carregar, a inicial do nome em fundo suave, no mesmo tamanho. Sem cache próprio e sem referrer. A foto é decorativa:
// o nome do grupo está sempre ao lado.
import { useState } from "react";
import { Users } from "lucide-react";

import { cn } from "@/components/wolflow/cn";

export function AvatarGrupo({
  nome,
  foto,
  className,
}: {
  nome: string;
  foto: string | null;
  className?: string;
}) {
  const [quebrou, setQuebrou] = useState(false);
  const inicial = nome.trim().charAt(0).toLocaleUpperCase("pt-BR");
  return (
    <span
      className={cn(
        "grid size-12 shrink-0 place-items-center overflow-hidden rounded-full border border-border-strong bg-lavender text-lg font-semibold text-primary sm:size-14 sm:text-xl",
        className,
      )}
      aria-hidden
    >
      {foto && !quebrou ? (
        <img
          src={foto}
          alt=""
          referrerPolicy="no-referrer"
          width={56}
          height={56}
          className="size-full object-cover"
          onError={() => setQuebrou(true)}
        />
      ) : inicial ? (
        inicial
      ) : (
        <Users className="size-5 sm:size-6" strokeWidth={1.6} />
      )}
    </span>
  );
}
