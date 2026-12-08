// Detalhe do disparo (03-FLUXO 8b): progresso por grupo, falhas, Pausar, Retomar e Cancelar (com confirmação).
// Realtime da wa_group_broadcasts chama o get de novo; enquanto o status for sending, o get também roda a cada 15 s.
// Falha de grupo só traz error_code (sem texto legível): a tela mostra o status "Falhou", sem inventar motivo.
import { useState } from "react";
import { Link } from "@tanstack/react-router";
import { ChevronLeft } from "lucide-react";

import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import { Progress } from "@/components/ui/progress";
import {
  BotaoConfirmar,
  BotaoSecundario,
  CardWf,
  Esqueleto,
  EstadoErro,
  Etiqueta,
  MensagemErro,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { telefone } from "@/components/whatsapp/rotulos";
import {
  MOTIVO_FALHA,
  MOTIVO_PAUSA,
  PAUSAR_NOTA,
  dataHora,
  previaTexto,
  statusDisparo,
  statusGrupo,
} from "@/components/broadcasts/rotulos";
import { useDisparo, useDisparosRealtime, usePodeDisparar } from "@/hooks/useDisparos";
import { useWaNumbers } from "@/hooks/useGroups";
import { ApiError, messageFor, type BroadcastDetail as Detalhe } from "@/lib/api";

const JANELA = "max-w-[440px] rounded-panel border-0 bg-card shadow-modal";
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));

export function BroadcastDetailPage({ id }: { id: string }) {
  const d = useDisparo(id);
  useDisparosRealtime(id);

  let corpo;
  if (d.loading) {
    corpo = (
      <div
        className="flex flex-col gap-4"
        role="status"
        aria-busy="true"
        aria-label="Carregando o disparo"
      >
        <Esqueleto className="h-[150px] rounded-card" />
        <Esqueleto className="h-[260px] rounded-card" />
      </div>
    );
  } else if (d.error instanceof ApiError && d.error.code === "42501") {
    corpo = <SemPermissao texto={messageFor("42501")} />;
  } else if (d.error) {
    corpo = <EstadoErro texto={textoErro(d.error)} onTentar={d.retry} />;
  } else if (d.data) {
    corpo = <Conteudo b={d.data} timeZone={d.timeZone} acao={d.acao} />;
  }

  return (
    <div className="mx-auto flex w-full max-w-[920px] flex-col gap-6">
      <Link
        to="/groups/broadcasts"
        className={cn(
          "inline-flex items-center gap-1 self-start rounded-sm text-sm text-muted-foreground hover:text-foreground",
          foco,
        )}
      >
        <ChevronLeft className="size-4" strokeWidth={1.6} aria-hidden />
        Disparos
      </Link>
      {corpo}
    </div>
  );
}

function Conteudo({
  b,
  timeZone,
  acao,
}: {
  b: Detalhe;
  timeZone: string;
  acao: ReturnType<typeof useDisparo>["acao"];
}) {
  const pode = usePodeDisparar();
  const { accounts } = useWaNumbers();
  const [erro, setErro] = useState<string | null>(null);
  const st = statusDisparo(b.status);
  const motivo =
    (b.status === "paused" && b.pause_reason && MOTIVO_PAUSA[b.pause_reason]) ||
    (b.status === "failed" && b.failed_reason && MOTIVO_FALHA[b.failed_reason]) ||
    null;
  const conta = accounts.find((a) => a.id === b.wa_account_id);
  const enviados = b.groups.filter((g) => g.status === "sent").length;
  const total = b.group_count || b.groups.length;
  // Com enquete não há texto: o "@all" aparece no bloco da enquete.
  const previa = b.poll ? "" : previaTexto(b.text ?? "", b.mention_all);

  async function executar(a: "pause" | "resume" | "cancel") {
    setErro(null);
    try {
      await acao.mutateAsync(a);
      return true;
    } catch (err) {
      setErro(textoErro(err));
      return false;
    }
  }

  const podePausar = b.status === "scheduled" || b.status === "sending";
  const podeCancelar = podePausar || b.status === "paused";

  return (
    <>
      <CardWf className="flex flex-col gap-4 rounded-panel p-[clamp(20px,4vw,28px)]">
        <div className="flex flex-wrap items-center gap-3">
          <h1 className="font-display text-[clamp(26px,3vw,34px)] font-normal leading-tight text-title">
            Disparo
          </h1>
          <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>
        </div>
        {motivo && <p className="text-[15px]">{motivo}</p>}
        <dl className="grid gap-x-6 gap-y-2.5 text-sm sm:grid-cols-[150px_minmax(0,1fr)]">
          {conta && (
            <>
              <dt className="text-muted-foreground">Número</dt>
              <dd className="font-mono">
                {conta.phone ? telefone(conta.phone) : (conta.profile_name ?? "")}
              </dd>
            </>
          )}
          {b.scheduled_at && (
            <>
              <dt className="text-muted-foreground">Agendado para</dt>
              <dd className="font-mono">{dataHora(b.scheduled_at, timeZone)}</dd>
            </>
          )}
          {b.started_at && (
            <>
              <dt className="text-muted-foreground">Começou</dt>
              <dd className="font-mono">{dataHora(b.started_at, timeZone)}</dd>
            </>
          )}
          {b.finished_at && (
            <>
              <dt className="text-muted-foreground">Terminou</dt>
              <dd className="font-mono">{dataHora(b.finished_at, timeZone)}</dd>
            </>
          )}
          {b.canceled_at && (
            <>
              <dt className="text-muted-foreground">Cancelado</dt>
              <dd className="font-mono">{dataHora(b.canceled_at, timeZone)}</dd>
            </>
          )}
          {b.media?.name && (
            <>
              <dt className="text-muted-foreground">Arquivo</dt>
              <dd className="[overflow-wrap:anywhere]">{b.media.name}</dd>
            </>
          )}
          {previa && (
            <>
              <dt className="text-muted-foreground">Mensagem</dt>
              <dd className="whitespace-pre-wrap [overflow-wrap:anywhere]">{previa}</dd>
            </>
          )}
        </dl>

        {pode && (podePausar || b.status === "paused" || podeCancelar) && (
          <div className="flex flex-col gap-2 border-t pt-4">
            <div className="flex flex-wrap items-center gap-2">
              {podePausar && (
                <BotaoSecundario
                  className="h-9 px-3 text-[13px]"
                  carregando={acao.isPending && acao.variables === "pause"}
                  onClick={() => void executar("pause")}
                >
                  Pausar
                </BotaoSecundario>
              )}
              {b.status === "paused" && (
                <BotaoSecundario
                  className="h-9 px-3 text-[13px]"
                  carregando={acao.isPending && acao.variables === "resume"}
                  onClick={() => void executar("resume")}
                >
                  Retomar
                </BotaoSecundario>
              )}
              {podeCancelar && <Cancelar onConfirmar={() => executar("cancel")} />}
            </div>
            {podePausar && <p className="text-[13px] text-muted-foreground">{PAUSAR_NOTA}</p>}
            {erro && <MensagemErro alerta>{erro}</MensagemErro>}
          </div>
        )}
      </CardWf>

      {b.poll && <Votos poll={b.poll} mentionAll={b.mention_all} />}

      <CardWf className="flex flex-col gap-4 rounded-panel p-[clamp(20px,4vw,28px)]">
        <div className="flex flex-col gap-2">
          <h2 className="flex flex-wrap items-baseline justify-between gap-2 text-[15px] font-semibold">
            Grupos
            <span className="font-mono text-xs font-normal text-subtle">
              {enviados} de {total} enviados
            </span>
          </h2>
          <Progress
            value={total ? Math.round((enviados / total) * 100) : 0}
            aria-label={`${enviados} de ${total} enviados`}
          />
        </div>
        <ul className="flex flex-col">
          {b.groups.map((g) => {
            const sg = statusGrupo(g.status);
            const enviadoEm = g.parts
              .map((p) => p.sent_at)
              .filter((x): x is string => Boolean(x))
              .sort()
              .pop();
            return (
              <li
                key={g.group_id}
                className="flex flex-wrap items-center justify-between gap-x-4 gap-y-1 border-b py-3 last:border-b-0"
              >
                <span className="min-w-0 flex-[1_1_220px] text-sm [overflow-wrap:anywhere]">
                  {g.subject ?? "Grupo sem nome"}
                </span>
                <span className="flex items-center gap-3">
                  {enviadoEm && (
                    <time dateTime={enviadoEm} className="font-mono text-xs text-subtle">
                      {dataHora(enviadoEm, timeZone)}
                    </time>
                  )}
                  <Etiqueta tom={sg.tom}>{sg.rotulo}</Etiqueta>
                </span>
              </li>
            );
          })}
        </ul>
      </CardWf>
    </>
  );
}

function Cancelar({ onConfirmar }: { onConfirmar: () => Promise<boolean> }) {
  const [aberto, setAberto] = useState(false);
  const [ocupado, setOcupado] = useState(false);
  return (
    <AlertDialog open={aberto} onOpenChange={(v) => !ocupado && setAberto(v)}>
      <AlertDialogTrigger asChild>
        <BotaoSecundario className="h-9 px-3 text-[13px] text-muted-foreground hover:border-destructive hover:text-destructive">
          Cancelar
        </BotaoSecundario>
      </AlertDialogTrigger>
      <AlertDialogContent className={JANELA}>
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Cancelar o disparo?
          </AlertDialogTitle>
          <AlertDialogDescription>
            Os grupos que ainda não receberam não recebem mais. Não dá para desfazer.
          </AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel className="rounded-lg" disabled={ocupado}>
            Voltar
          </AlertDialogCancel>
          <BotaoConfirmar
            destrutivo
            carregando={ocupado}
            onClick={async () => {
              setOcupado(true);
              await onConfirmar();
              setOcupado(false);
              setAberto(false);
            }}
          >
            Cancelar disparo
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}

// Enquete do disparo (B9b): a pergunta e, com a leitura ativa, os votos por opção e quantas pessoas votaram. Quem
// votou nunca aparece.
const votos = (n: number) => (n === 1 ? "voto" : "votos");
function Votos({ poll, mentionAll }: { poll: NonNullable<Detalhe["poll"]>; mentionAll: boolean }) {
  const ativa = poll.leitura === "ativa";
  return (
    <CardWf className="flex flex-col gap-4 rounded-panel p-[clamp(20px,4vw,28px)]">
      <h2 className="text-[15px] font-semibold">Enquete</h2>
      <p className="text-[15px] [overflow-wrap:anywhere]">{poll.question}</p>
      {ativa ? (
        <>
          <ul className="flex flex-col" aria-label="Votos por opção">
            {poll.votos.map((v, i) => (
              <li
                key={i}
                className="border-b py-2.5 text-sm last:border-b-0 [overflow-wrap:anywhere]"
              >
                {v.opcao}:{" "}
                <span className="font-mono tabular-nums">{v.total.toLocaleString("pt-BR")}</span>{" "}
                {votos(v.total)}
              </li>
            ))}
          </ul>
          {poll.votantes !== null && (
            <p className="text-sm text-muted-foreground">
              {poll.votantes === 0 ? (
                "Ninguém votou ainda."
              ) : (
                <>
                  <span className="font-mono tabular-nums">
                    {poll.votantes.toLocaleString("pt-BR")}
                  </span>
                  {poll.votantes === 1 ? " pessoa votou" : " pessoas votaram"}
                </>
              )}
            </p>
          )}
        </>
      ) : (
        <ul className="flex flex-col gap-1 text-sm">
          {poll.options.map((o, i) => (
            <li key={i} className="[overflow-wrap:anywhere]">
              {o}
            </li>
          ))}
        </ul>
      )}
      {mentionAll && <p className="text-sm">@all</p>}
    </CardWf>
  );
}
