// Sino (03-FLUXO seção 12): número de não lidas e, ao abrir, a lista com o texto que vem do banco. Clicar numa
// notificação marca como lida e leva à tela de origem pelo kind (notifications não tem coluna de destino); os outros
// tipos só marcam lida.
import { useState } from "react";
import { useNavigate } from "@tanstack/react-router";
import { Bell } from "lucide-react";

import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { BotaoSecundario, Esqueleto, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { dataHora } from "@/components/whatsapp/rotulos";
import { useNotificacoes } from "@/hooks/useNotificacoes";
import { ApiError, messageFor, type Notificacao } from "@/lib/api";

// Os 2 avisos da B23 (Manywolf docs/recados-front.md:580) levam à lista de campanhas: a notificação só tem kind e body
// (types.ts:2417-2426) e o banco grava o nome da campanha no texto, sem o id (migration b23_email_release:336-341).
// Os avisos do grupo automático (B19a, B19b e B19d) levam à lista de grupos automáticos: notify_workspace grava só o
// kind e o texto, sem o id do grupo automático (Manywolf 20270129120000_mw_b19b_rotation_support_required.sql:187).
const DESTINO: Record<
  string,
  "/settings/failures" | "/groups" | "/groups/rotations" | "/email/campaigns"
> = {
  send_failed: "/settings/failures",
  wa_groups_truncated: "/groups",
  // B19e: a falha do "Criar grupo" leva a Grupos, onde o botão está.
  wa_group_create_failed: "/groups",
  wa_rotation_support: "/groups/rotations",
  wa_rotation_support_phone: "/groups/rotations",
  wa_rotation_account: "/groups/rotations",
  wa_rotation_broken: "/groups/rotations",
  wa_rotation_create_failed: "/groups/rotations",
  wa_rotation_full: "/groups/rotations",
  wa_rotation_limit: "/groups/rotations",
  email_campaign_paused_not_released: "/email/campaigns",
  email_campaign_paused_reputation: "/email/campaigns",
};
const textoErro = (error: unknown) =>
  error instanceof ApiError ? error.message : messageFor(null);

export function Sino() {
  const n = useNotificacoes();
  const navigate = useNavigate();
  const [aberto, setAberto] = useState(false);
  const [erroMarcar, setErroMarcar] = useState<string | null>(null);
  const total = n.itens.length;

  async function abrir(item: Notificacao) {
    setErroMarcar(null);
    try {
      await n.marcar.mutateAsync(item.id);
    } catch (err) {
      setErroMarcar(textoErro(err));
      return;
    }
    const destino = DESTINO[item.kind];
    if (destino) {
      setAberto(false);
      void navigate({ to: destino });
    }
  }

  let corpo;
  if (n.loading) {
    corpo = (
      <div
        role="status"
        aria-busy="true"
        aria-label="Carregando notificações"
        className="flex flex-col gap-2"
      >
        {Array.from({ length: 3 }).map((_, i) => (
          <Esqueleto key={i} className="h-12 rounded-lg" />
        ))}
      </div>
    );
  } else if (n.error) {
    corpo = (
      <div className="flex flex-col items-start gap-2">
        <MensagemErro alerta>{textoErro(n.error)}</MensagemErro>
        <BotaoSecundario className="h-8 px-3 text-[13px]" onClick={n.retry}>
          Tentar de novo
        </BotaoSecundario>
      </div>
    );
  } else if (total === 0) {
    corpo = (
      <p className="py-4 text-center text-sm text-muted-foreground">Nenhuma notificação nova.</p>
    );
  } else {
    corpo = (
      <ul
        className="flex max-h-[360px] flex-col overflow-y-auto"
        aria-label="Notificações não lidas"
      >
        {n.itens.map((item) => (
          <li key={item.id} className="border-b last:border-b-0">
            <button
              type="button"
              onClick={() => void abrir(item)}
              disabled={n.marcar.isPending}
              className={cn(
                "flex w-full flex-col gap-1 rounded-md px-2 py-2.5 text-left hover:bg-primary/[0.04] disabled:opacity-60",
                foco,
              )}
            >
              <span className="text-pretty text-sm">{item.body}</span>
              <time dateTime={item.created_at} className="font-mono text-xs text-subtle">
                {dataHora(item.created_at, n.timeZone)}
              </time>
            </button>
          </li>
        ))}
      </ul>
    );
  }

  return (
    <Popover
      open={aberto}
      onOpenChange={(v) => {
        setAberto(v);
        setErroMarcar(null);
        if (v) n.retry();
      }}
    >
      <PopoverTrigger asChild>
        <button
          type="button"
          aria-label={total > 0 ? `Notificações, ${total} não lidas` : "Notificações"}
          className={cn(
            "relative grid size-9 place-items-center rounded-lg hover:bg-primary/[0.04]",
            foco,
          )}
        >
          <Bell className="size-[18px]" strokeWidth={1.6} aria-hidden />
          {total > 0 && (
            <span
              aria-hidden
              className="absolute -right-0.5 -top-0.5 grid h-[18px] min-w-[18px] place-items-center rounded-full bg-primary px-1 font-mono text-[11px] font-semibold tabular-nums text-primary-foreground"
            >
              {total > 99 ? "99+" : total}
            </span>
          )}
        </button>
      </PopoverTrigger>
      <PopoverContent align="end" className="w-[min(340px,calc(100vw-32px))] rounded-xl p-3">
        <h2 className="px-2 pb-2 text-sm font-semibold">Notificações</h2>
        {erroMarcar && (
          <div className="px-2 pb-2">
            <MensagemErro alerta>{erroMarcar}</MensagemErro>
          </div>
        )}
        {corpo}
      </PopoverContent>
    </Popover>
  );
}
