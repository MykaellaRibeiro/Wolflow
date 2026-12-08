import { useState } from "react";

import { cn } from "@/components/wolflow/cn";
import { iniciais } from "./formato";

/** Foto do perfil ou iniciais em roxo (o link da foto do Instagram expira; aí ficam as iniciais). */
export function Avatar({
  nome,
  url,
  className,
}: {
  nome: string;
  url: string | null;
  className?: string;
}) {
  const [quebrou, setQuebrou] = useState(false);
  const base = cn(
    "grid size-9 shrink-0 place-items-center overflow-hidden rounded-full bg-primary text-xs font-semibold text-primary-foreground",
    className,
  );
  if (url && !quebrou) {
    return (
      <span className={base}>
        <img src={url} alt="" className="size-full object-cover" onError={() => setQuebrou(true)} />
      </span>
    );
  }
  return (
    <span aria-hidden className={base}>
      {iniciais(nome)}
    </span>
  );
}
