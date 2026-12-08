import { useState } from "react";

import {
  Aviso,
  BotaoSecundario,
  CardWf,
  Etiqueta,
  MensagemErro,
  PecaAoAdmin,
  type Tom,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { DesconectarInstagram } from "@/components/channels/DesconectarInstagram";
import type { IgAccount } from "@/lib/api";

// Valores da constraint ig_accounts_status_check e dos tipos aceitos pelo callback do OAuth (backend).
const STATUS_LABELS: Record<string, string> = {
  connected: "Conectada",
  needs_reconnect: "Precisa reconectar",
  disconnected: "Desconectada",
};
const STATUS_TOM: Record<string, Tom> = {
  connected: "sucesso",
  needs_reconnect: "flame",
  disconnected: "erro",
};
const ACCOUNT_TYPES: Record<string, string> = {
  BUSINESS: "Conta comercial",
  CREATOR: "Conta de criador de conteúdo",
  MEDIA_CREATOR: "Conta de criador de conteúdo",
};

const day = (iso: string) => new Intl.DateTimeFormat("pt-BR").format(new Date(iso));
const isPast = (iso: string) => new Date(iso).getTime() < Date.now();
const iniciais = (texto: string) =>
  texto
    .split(/\s+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((p) => p.charAt(0).toUpperCase())
    .join("");

export function IgAccountCard({
  account,
  canReconnect,
  reconnecting,
  erro,
  onReconnect,
}: {
  account: IgAccount;
  canReconnect: boolean;
  reconnecting: boolean;
  erro: string | null;
  onReconnect: () => void;
}) {
  const [photoFailed, setPhotoFailed] = useState(false);
  // B27: a data da exclusão só vem na resposta da desconexão; fica aqui enquanto a tela estiver aberta.
  const [purgeAfter, setPurgeAfter] = useState<string | null>(null);
  // Vale só até a lista relida voltar (ela traz um objeto novo da conta); daí em diante, o status relido.
  const [desconectadaDe, setDesconectadaDe] = useState<IgAccount | null>(null);
  const status = desconectadaDe === account ? "disconnected" : account.status;
  const desconectada = status === "disconnected";
  // B27b: depois dos 30 dias a conta fica na lista sem @, nome nem foto.
  const apagada = desconectada && !account.username;
  const username = account.username ?? "";
  const photo = account.profile_picture_url && !photoFailed ? account.profile_picture_url : null;
  const tipo = account.account_type
    ? (ACCOUNT_TYPES[account.account_type] ?? account.account_type)
    : null;
  const recebendo = account.webhook_subscribed;

  const reconectar = (
    <>
      <BotaoSecundario
        className="h-8 self-start px-3 text-[13px]"
        onClick={onReconnect}
        carregando={reconnecting}
        aria-label={
          reconnecting
            ? undefined
            : apagada
              ? "Reconectar conta apagada"
              : `Reconectar @${username}`
        }
      >
        {reconnecting ? "Abrindo o Instagram" : "Reconectar"}
      </BotaoSecundario>
      {erro && <MensagemErro alerta>{erro}</MensagemErro>}
    </>
  );
  // Só admin (o mesmo papel do Reconectar); a RPC barra os outros com 42501.
  // Vale em connected e em needs_reconnect: conta quebrada também pode pedir a exclusão dos dados.
  const desconectar = canReconnect && !desconectada && (
    <DesconectarInstagram
      accountId={account.id}
      username={username}
      onDesconectada={(data) => {
        setPurgeAfter(data);
        setDesconectadaDe(account);
      }}
    />
  );

  return (
    <li>
      <CardWf
        className={cn(
          "flex h-full flex-col gap-4 p-5",
          !recebendo && "shadow-[var(--shadow-card),0_0_0_1px_hsl(var(--flame)/0.5)]",
        )}
      >
        <div className="flex items-start gap-3">
          {photo ? (
            <img
              src={photo}
              alt=""
              referrerPolicy="no-referrer"
              onError={() => setPhotoFailed(true)}
              className="size-11 shrink-0 rounded-full object-cover"
            />
          ) : (
            <span
              aria-hidden
              className="grid size-11 shrink-0 place-items-center rounded-full bg-primary text-sm font-semibold text-primary-foreground"
            >
              {iniciais(account.name || username || "?")}
            </span>
          )}
          {/* Sem espaço (celular), a etiqueta desce para baixo do nome em vez de cortar o @. */}
          <div className="flex min-w-0 flex-1 flex-wrap items-start gap-x-3 gap-y-1.5">
            <div className="flex min-w-0 flex-1 basis-40 flex-col">
              <span className="font-semibold [overflow-wrap:anywhere]">
                {apagada ? "Conta do Instagram apagada" : `@${username}`}
              </span>
              <span className="text-[13px] text-muted-foreground [overflow-wrap:anywhere]">
                {[account.name, tipo].filter(Boolean).join(" · ")}
              </span>
            </div>
            <Etiqueta tom={STATUS_TOM[status] ?? "neutro"}>
              {STATUS_LABELS[status] ?? "Situação desconhecida"}
            </Etiqueta>
          </div>
        </div>

        <div className="grid grid-cols-2 gap-3 border-t pt-3.5 font-mono text-xs">
          <div className="flex flex-col">
            <span className="text-[11px] text-subtle">conectada em</span>
            {day(account.connected_at)}
          </div>
          {account.token_expires_at && (
            <div className="flex flex-col">
              <span className="text-[11px] text-subtle">
                acesso {isPast(account.token_expires_at) ? "expirou" : "expira"} em
              </span>
              {day(account.token_expires_at)}
            </div>
          )}
        </div>

        {desconectada ? (
          <div className="flex flex-col gap-2.5">
            {purgeAfter && (
              <p role="status" className="text-sm">
                Os dados desta conta serão apagados em{" "}
                <span className="font-mono tabular-nums">{day(purgeAfter)}</span>.
              </p>
            )}
            {canReconnect ? (
              reconectar
            ) : (
              <PecaAoAdmin>Peça a um administrador para reconectar.</PecaAoAdmin>
            )}
          </div>
        ) : !recebendo ? (
          <Aviso tom="aviso">
            <span>
              Esta conta não está recebendo eventos do Instagram. Reconecte para voltar a receber.
            </span>
            {canReconnect ? (
              <div className="flex flex-wrap items-start gap-2">
                {reconectar}
                {desconectar}
              </div>
            ) : (
              <PecaAoAdmin>Peça a um administrador para reconectar.</PecaAoAdmin>
            )}
          </Aviso>
        ) : (
          canReconnect && (
            <div className="flex flex-wrap items-start gap-2">
              {reconectar}
              {desconectar}
            </div>
          )
        )}
      </CardWf>
    </li>
  );
}
