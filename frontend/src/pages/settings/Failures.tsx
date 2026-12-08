import { useEffect, useRef, useState } from "react";
import { AlertCircle, CheckCircle2, RotateCcw } from "lucide-react";

import {
  Aviso,
  BotaoSecundario,
  CabecalhoPagina,
  Destaque,
  CardWf,
  EstadoErro,
  EstadoVazio,
  ListaEsqueleto,
  SemPermissao,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useFailedJobs } from "@/hooks/useFailedJobs";
import { ApiError, messageFor, type FailedJob, type RetryResult } from "@/lib/api";

// Tipos de tarefa que o banco grava em manywolf.jobs (os insert das migrations do Manywolf e os handlers do
// mw-job-worker/handlers.ts:68-75). Tipo desconhecido: "Outra tarefa".
const KIND_LABELS: Record<string, string> = {
  process_event: "Processar evento do Instagram",
  run_flow: "Executar fluxo",
  send_manual_message: "Enviar mensagem da caixa de entrada",
  ig_token_refresh: "Renovar o acesso ao Instagram",
  ig_media_sync: "Atualizar os posts do Instagram",
  ig_profile_fetch: "Buscar perfis do Instagram",
  worker_ping: "Verificar a fila de tarefas",
  figma_import: "Importação do Figma",
  ai_flow_draft: "Gerar rascunho com IA",
  email_domain_check: "Conferir o domínio de e-mail",
  meta_capi: "Enviar venda para a Meta",
  wa_process_event: "Processar evento do WhatsApp",
  wa_group_sync: "Atualizar os grupos do WhatsApp",
  wa_group_members: "Atualizar os membros do grupo",
  wa_group_create: "Criar grupo do WhatsApp",
  wa_group_send: "Enviar mensagem nos grupos",
  wa_group_picture: "Guardar a foto do grupo",
  wa_profile_fetch: "Buscar o perfil do número",
  wa_instance_cleanup: "Limpar a conexão antiga do WhatsApp",
};
const kindLabel = (kind: string) => KIND_LABELS[kind] ?? "Outra tarefa";

const LIMIT = 100;
const FALLBACK = "Não foi possível concluir. Tente de novo em instantes.";

const dayAndTime = (iso: string) => {
  const d = new Date(iso);
  return {
    day: new Intl.DateTimeFormat("pt-BR").format(d),
    time: new Intl.DateTimeFormat("pt-BR", { hour: "2-digit", minute: "2-digit" }).format(d),
  };
};

export function FailuresPage() {
  const { jobs, loading, error, reload, retry } = useFailedJobs();
  // P0002: a tarefa sumiu e a lista é recarregada, então o aviso fica acima de qualquer estado depois do
  // carregamento, inclusive o vazio (a tarefa era a única).
  const [notice, setNotice] = useState<string | null>(null);
  const noticeRef = useRef<HTMLDivElement>(null);

  // A linha some com a lista recarregada; o foco vai para o aviso (lido ao receber o foco).
  useEffect(() => {
    if (notice) noticeRef.current?.focus();
  }, [notice]);

  // Depois de um retry certo a linha sai com a lista relida: o foco vai para o "Tentar de novo" da linha que ficou no
  // lugar dela (ou da anterior); sem botão ali, para a lista; lista vazia, para o estado vazio.
  const [focoApos, setFocoApos] = useState<{
    id: number;
    indice: number;
    jobs: FailedJob[];
  } | null>(null);
  const corpoRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!focoApos || loading || jobs === focoApos.jobs) return;
    setFocoApos(null);
    if (jobs.some((j) => j.id === focoApos.id)) return;
    const alvo = jobs[focoApos.indice] ?? jobs[focoApos.indice - 1];
    const botao = alvo && document.getElementById(`tentar-${alvo.id}`);
    (botao ?? corpoRef.current)?.focus();
  }, [jobs, loading, focoApos]);

  // Sucesso (requeued true ou false, ou sem os campos): só relê a lista, sem texto.
  async function retryWithNotice(jobId: number) {
    setNotice(null);
    try {
      const result = await retry(jobId);
      setFocoApos({ id: jobId, indice: jobs.findIndex((j) => j.id === jobId), jobs });
      reload();
      return result;
    } catch (err) {
      if (err instanceof ApiError && err.code === "P0002") setNotice(err.message);
      throw err;
    }
  }

  let body;
  if (loading) {
    body = <ListaEsqueleto linhas={3} rotulo="Carregando falhas" />;
  } else if (error) {
    const texto = error instanceof ApiError ? error.message : messageFor(null);
    body =
      error instanceof ApiError && error.code === "42501" ? (
        <SemPermissao texto={texto} />
      ) : (
        <EstadoErro texto={texto} onTentar={reload} />
      );
  } else if (jobs.length === 0) {
    body = (
      <EstadoVazio
        icone={CheckCircle2}
        texto="Nenhuma falha por aqui. Quando uma tarefa não der certo, ela aparece nesta lista."
      />
    );
  } else {
    body = (
      <>
        {jobs.length >= LIMIT && (
          <p className="text-sm text-muted-foreground">Mostrando as 100 falhas mais recentes.</p>
        )}
        <CardWf className="overflow-hidden">
          <ul>
            {jobs.map((job) => (
              <FailureRow key={job.id} job={job} onRetry={() => retryWithNotice(job.id)} />
            ))}
          </ul>
        </CardWf>
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[920px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Configurações"
        titulo={<Destaque>Falhas</Destaque>}
        apoio="Tarefas automáticas que não deram certo. Quando der, você pode tentar de novo."
      />
      {!loading && notice && (
        <Aviso
          ref={noticeRef}
          tom="aviso"
          tabIndex={-1}
          className="focus:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        >
          <span>{notice}</span>
        </Aviso>
      )}
      <div ref={corpoRef} tabIndex={-1} className="flex flex-col gap-6 focus:outline-none">
        {body}
      </div>
    </div>
  );
}

type RowResult = { message: string; code?: string | null };

function FailureRow({ job, onRetry }: { job: FailedJob; onRetry: () => Promise<RetryResult> }) {
  const [trying, setTrying] = useState(false);
  const [result, setResult] = useState<RowResult | null>(null);
  const resultRef = useRef<HTMLParagraphElement>(null);
  const label = kindLabel(job.kind);
  const { day, time } = dayAndTime(job.failed_at);
  // Depois de um erro que não muda com outra tentativa (22023, 42501), o botão sai.
  const done = result !== null && (result.code === "22023" || result.code === "42501");

  async function handleRetry() {
    setTrying(true);
    setResult(null);
    try {
      await onRetry();
    } catch (err) {
      // P0002: o aviso fica acima da lista (a linha some com a lista recarregada).
      if (!(err instanceof ApiError && err.code === "P0002")) {
        setResult({
          message: err instanceof ApiError ? err.message : FALLBACK,
          code: err instanceof ApiError ? err.code : null,
        });
      }
    }
    setTrying(false);
  }

  // Quando o botão some (resultado final), o foco vai para o resultado da linha.
  useEffect(() => {
    if (done) resultRef.current?.focus();
  }, [done]);

  return (
    <li className="flex flex-wrap items-center gap-x-5 gap-y-2 border-b px-5 py-4 last:border-b-0">
      <div className="flex min-w-0 flex-[1_1_320px] flex-col gap-1">
        <span className="font-semibold">{label}</span>
        <span className="text-[13px] text-muted-foreground">{job.reason}</span>
      </div>
      <div className="flex gap-6 font-mono text-xs">
        <div className="flex flex-col">
          <span className="text-[11px] text-subtle">tentativas</span>
          {job.attempts}
        </div>
        <div className="flex flex-col">
          <span className="text-[11px] text-subtle">data</span>
          <time dateTime={job.failed_at}>
            {day} {time}
          </time>
        </div>
      </div>

      {job.can_retry ? (
        !done && (
          <BotaoSecundario
            id={`tentar-${job.id}`}
            className="h-8 gap-1.5 px-3 text-[13px]"
            onClick={handleRetry}
            carregando={trying}
            aria-label={
              trying ? undefined : `Tentar de novo: ${label}, falhou em ${day} às ${time}`
            }
          >
            <RotateCcw className={cn("size-3.5", trying && "animate-spin")} aria-hidden />
            {trying ? "Tentando" : "Tentar de novo"}
          </BotaoSecundario>
        )
      ) : (
        <span className="text-xs text-subtle">Essa tarefa não pode ser tentada de novo.</span>
      )}

      {result && (
        <p
          ref={resultRef}
          tabIndex={-1}
          // Com o foco indo para cá (resultado final), o texto já é lido; sem foco, o alerta avisa.
          role={done ? undefined : "alert"}
          className={cn(
            "flex basis-full items-center gap-1.5 rounded-sm text-[13px] text-destructive focus:outline-none focus-visible:ring-2 focus-visible:ring-ring",
          )}
        >
          <AlertCircle className="size-3.5 shrink-0" strokeWidth={1.8} aria-hidden />
          {result.message}
        </p>
      )}
    </li>
  );
}
