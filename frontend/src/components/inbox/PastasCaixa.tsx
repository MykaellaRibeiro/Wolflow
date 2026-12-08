// Pastas da caixa (docs/design/CaixaEntrada.tsx): "Todas as conversas", [Por fluxo] e [Por post], com
// total e não lidas do inbox_counters. Post mostra imagem e legenda curta (ig_list_media). Some no celular.
import type { ReactNode } from "react";
import { Image as ImageIcon } from "lucide-react";

import { foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import type { IgMedia, InboxCounters } from "@/lib/api";

export type Pasta = { tipo: "fluxo" | "post"; id: string } | null;

function BotaoPasta({
  ativo,
  onClick,
  rotulo,
  children,
}: {
  ativo: boolean;
  onClick: () => void;
  rotulo?: string;
  children: ReactNode;
}) {
  return (
    <button
      type="button"
      aria-pressed={ativo}
      aria-label={rotulo}
      onClick={onClick}
      className={cn(
        "flex min-h-9 w-full items-center gap-2 rounded-lg px-2.5 py-1.5 text-left text-[13px] font-medium hover:bg-lavender",
        ativo && "bg-lavender",
        foco,
      )}
    >
      {children}
    </button>
  );
}

const naoLidasTexto = (n: number) => (n ? `, ${n} não lidas` : "");

export function PastasCaixa({
  counters,
  pasta,
  onPasta,
  midias,
}: {
  counters: InboxCounters;
  pasta: Pasta;
  onPasta: (p: Pasta) => void;
  midias: Map<string, IgMedia>;
}) {
  const t = counters.tabs;
  const total =
    t.awaiting_lead.total + t.lead_replied.total + t.in_service.total + t.resolved.total;
  const fluxos = counters.folders.filter((f) => f.total > 0);
  const posts = counters.post_folders.filter((p) => p.total > 0);

  return (
    <nav
      aria-label="Pastas"
      className="rolagem-wf relative hidden w-[240px] shrink-0 flex-col gap-1 overflow-y-auto border-r px-3 py-4 md:flex"
    >
      <BotaoPasta ativo={!pasta} onClick={() => onPasta(null)}>
        <span className="flex-1 font-semibold">Todas as conversas</span>
        <span className="font-mono text-[11px] text-subtle">{total.toLocaleString("pt-BR")}</span>
      </BotaoPasta>

      {fluxos.length > 0 && (
        <>
          <span className="px-2.5 pb-1.5 pt-3.5 font-mono text-[11px] text-subtle">
            [Por fluxo]
          </span>
          {fluxos.map((f) => (
            <BotaoPasta
              key={f.flow_id}
              ativo={pasta?.tipo === "fluxo" && pasta.id === f.flow_id}
              onClick={() => onPasta({ tipo: "fluxo", id: f.flow_id })}
              rotulo={`Fluxo ${f.flow_name}: ${f.total} conversas${naoLidasTexto(f.unread)}`}
            >
              <span className="min-w-0 flex-1 truncate">{f.flow_name}</span>
              <span className="font-mono text-[11px] text-subtle">{f.total}</span>
              <span className="min-w-3.5 text-right font-mono text-[11px] text-flame-foreground">
                {f.unread || ""}
              </span>
            </BotaoPasta>
          ))}
        </>
      )}

      {posts.length > 0 && (
        <>
          <span className="px-2.5 pb-1.5 pt-3.5 font-mono text-[11px] text-subtle">[Por post]</span>
          {posts.map((p) => {
            const m = midias.get(p.media_id);
            const imagem = m ? (m.thumbnail_url ?? m.media_url) : null;
            const legenda = m?.caption?.trim() || "Post do Instagram";
            return (
              <BotaoPasta
                key={p.media_id}
                ativo={pasta?.tipo === "post" && pasta.id === p.media_id}
                onClick={() => onPasta({ tipo: "post", id: p.media_id })}
                rotulo={`Post ${legenda}: ${p.total} conversas${naoLidasTexto(p.unread)}`}
              >
                {imagem ? (
                  <img
                    src={imagem}
                    alt=""
                    className="size-[34px] shrink-0 rounded-md bg-muted object-cover"
                  />
                ) : (
                  <span
                    aria-hidden
                    className="grid size-[34px] shrink-0 place-items-center rounded-md bg-muted text-subtle"
                  >
                    <ImageIcon className="size-4" strokeWidth={1.5} />
                  </span>
                )}
                <span className="line-clamp-2 min-w-0 flex-1 text-xs leading-[1.35]">
                  {legenda}
                </span>
                <span className="flex flex-col items-end font-mono text-[11px]">
                  <span className="text-subtle">{p.total}</span>
                  <span className="text-flame-foreground">{p.unread || ""}</span>
                </span>
              </BotaoPasta>
            );
          })}
        </>
      )}
    </nav>
  );
}
