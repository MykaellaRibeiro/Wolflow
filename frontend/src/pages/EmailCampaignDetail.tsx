// Detalhe da campanha de e-mail (03-FLUXO 10): status (com o motivo da pausa), o painel da campanha (B32, email-9.md
// PASSO 2: os 7 cartões com as taxas e os cliques por link, pelo email_campaign_summary) e a lista por contato, 30 por
// página pelo cursor "proximo" (email_campaign_report). Todo membro lê. Depois que a campanha começa a sair, o "Link
// para o cliente" (PASSO 3) fica à direita do status: admin e editor geram e desligam; agent e viewer veem a lista.
// Rascunho: sem o painel, a lista por contato e o link; o resumo do que já foi preenchido (modelo, audiência, assunto),
// "Continuar editando" e "Apagar rascunho" (admin e editor; B33: a confirmação de ApagarCampanha e, apagado, a lista
// com "Campanha apagada.") e a UTM como no formulário.
import { useRef, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { Link, useNavigate } from "@tanstack/react-router";
import { ChevronLeft } from "lucide-react";

import { Paginacao } from "@/components/groups/Paginacao";
import { ConfirmarApagarCampanha } from "@/components/email-campaigns/ApagarCampanha";
import {
  BotaoPrincipal,
  BotaoSecundario,
  CardWf,
  Esqueleto,
  EstadoErro,
  Etiqueta,
  ListaEsqueleto,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { dataHora } from "@/components/broadcasts/rotulos";
import {
  MOTIVO_PAUSA_CAMPANHA,
  statusCampanha,
  statusContato,
} from "@/components/email-campaigns/rotulos";
import { LinkClienteEmail } from "@/components/email-campaigns/LinkClienteEmail";
import { PainelEmail } from "@/components/email-campaigns/PainelEmail";
import { CartaoUtmEmail } from "@/components/utm/CartaoUtm";
import { usePaginasCursor } from "@/hooks/useGroups";
import { useCampanha, usePodeCriarCampanha } from "@/hooks/useCampanhasEmail";
import { useTags } from "@/hooks/useTags";
import { useTemplates } from "@/hooks/useTemplates";
import { useWorkspace } from "@/hooks/useWorkspace";
import { EnviarTeste } from "@/components/email-templates/EnviarTeste";
import {
  ApiError,
  getEmailCampaignSummary,
  messageFor,
  type ContatoCampanha,
  type EmailCampaign,
} from "@/lib/api";

const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));
const numero = (n: number) => n.toLocaleString("pt-BR");
const RELEITURA_MS = 15_000;
// B36: o banco aceita teste da campanha só nestes status (Manywolf mw_b5_4d_email_test_send.sql:137-138).
const ACEITA_TESTE = ["draft", "scheduled", "sending", "paused"];

export function EmailCampaignDetailPage({ id }: { id: string }) {
  const pag = usePaginasCursor<string>();
  const { campanha, relatorio, timeZone } = useCampanha(id, pag.cursor);
  const podeGerar = usePodeCriarCampanha();
  const workspaceId = useWorkspace().active?.id ?? null;
  // Agendada ou enviando, o painel relê junto com a campanha e o relatório (a cada 15 s).
  const resumo = useQuery({
    queryKey: ["email-summary", workspaceId, id],
    queryFn: () => getEmailCampaignSummary(workspaceId!, id),
    // Rascunho não tem números.
    enabled: Boolean(workspaceId && campanha.data && campanha.data.status !== "draft"),
    refetchInterval: ["scheduled", "sending"].includes(campanha.data?.status ?? "")
      ? RELEITURA_MS
      : false,
    retry: false,
  });
  const semPermissao = (e: unknown) => e instanceof ApiError && e.code === "42501";

  let corpo;
  if (campanha.isPending) {
    corpo = (
      <div
        className="flex flex-col gap-4"
        role="status"
        aria-busy="true"
        aria-label="Carregando a campanha"
      >
        <Esqueleto className="h-[96px] rounded-card" />
        <Esqueleto className="h-[120px] rounded-card" />
        <Esqueleto className="h-[240px] rounded-card" />
      </div>
    );
  } else if (semPermissao(campanha.error)) {
    corpo = <SemPermissao texto={messageFor("42501")} />;
  } else if (campanha.error) {
    corpo = (
      <EstadoErro texto={textoErro(campanha.error)} onTentar={() => void campanha.refetch()} />
    );
  } else if (!campanha.data) {
    corpo = <EstadoErro texto={messageFor("P0002")} onTentar={() => void campanha.refetch()} />;
  } else {
    const c = campanha.data;
    const st = statusCampanha(c.status);
    const pausa =
      c.status === "paused" && c.pause_reason ? MOTIVO_PAUSA_CAMPANHA[c.pause_reason] : null;
    let relatorioCorpo;
    if (relatorio.isPending) {
      relatorioCorpo = <ListaEsqueleto linhas={4} rotulo="Carregando o relatório" />;
    } else if (semPermissao(relatorio.error)) {
      relatorioCorpo = <SemPermissao texto={messageFor("42501")} />;
    } else if (relatorio.error) {
      relatorioCorpo = (
        <EstadoErro texto={textoErro(relatorio.error)} onTentar={() => void relatorio.refetch()} />
      );
    } else {
      const r = relatorio.data!;
      relatorioCorpo = (
        <>
          <section className="flex flex-col gap-3" aria-labelledby="contatos-titulo">
            <h2 id="contatos-titulo" className="text-[17px] font-semibold">
              Contatos
            </h2>
            {r.contatos.length === 0 && pag.page === 0 ? (
              <CardWf className="p-5 text-sm text-muted-foreground">
                A lista por contato aparece quando a campanha começar a sair.
              </CardWf>
            ) : (
              <>
                <CardWf className="overflow-hidden" aria-busy={relatorio.isFetching || undefined}>
                  <ul aria-label="Contatos da campanha">
                    {r.contatos.map((ct) => (
                      <LinhaContato key={ct.id} c={ct} />
                    ))}
                  </ul>
                </CardWf>
                <Paginacao
                  rotulo="Páginas de contatos"
                  page={pag.page}
                  hasMore={r.proximo !== null}
                  fetching={relatorio.isFetching}
                  onPage={(p) =>
                    p > pag.page ? r.proximo && pag.proxima(r.proximo) : pag.anterior()
                  }
                />
              </>
            )}
          </section>
        </>
      );
    }
    let painel;
    if (resumo.isPending) {
      painel = (
        <div
          className="grid grid-cols-2 gap-3 sm:grid-cols-4"
          role="status"
          aria-label="Carregando os números"
        >
          {Array.from({ length: 7 }, (_, i) => (
            <Esqueleto key={i} className="h-[104px] rounded-card" />
          ))}
        </div>
      );
    } else if (resumo.error) {
      painel = (
        <EstadoErro texto={textoErro(resumo.error)} onTentar={() => void resumo.refetch()} />
      );
    } else {
      painel = <PainelEmail n={resumo.data} />;
    }
    corpo = (
      <>
        <header className="flex flex-col gap-2">
          <h1 className="text-[clamp(26px,4vw,34px)] font-bold tracking-[-0.03em] [overflow-wrap:anywhere]">
            {c.name}
          </h1>
          <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
            <span className="flex flex-wrap items-center gap-2.5 text-xs text-subtle">
              <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>
              {c.scheduled_at && (
                <time dateTime={c.scheduled_at} className="font-mono">
                  {dataHora(c.scheduled_at, timeZone)}
                </time>
              )}
            </span>
            <div className="flex flex-wrap items-center gap-2">
              {/* B36: admin e editor; some em concluída, cancelada e com falha. */}
              {podeGerar && ACEITA_TESTE.includes(c.status) && (
                <EnviarTeste alvo={{ campaignId: c.id }} />
              )}
              {/* B32: só depois que a campanha começou a sair (o banco recusa antes, com 22023). */}
              {c.started_at && (
                <LinkClienteEmail campaignId={c.id} timeZone={timeZone} podeGerar={podeGerar} />
              )}
            </div>
          </div>
          {pausa && <p className="text-[13px] text-muted-foreground">{pausa}</p>}
          {c.subject && c.status !== "draft" && (
            <p className="text-sm text-muted-foreground [overflow-wrap:anywhere]">{c.subject}</p>
          )}
        </header>
        {c.status === "draft" && <ResumoRascunho c={c} podeEditar={podeGerar} />}
        {/* B16: a UTM da campanha, congelada depois de agendada (só leitura). B29: o link vem do que saiu. */}
        <CartaoUtmEmail id={c.id} templateId={c.template_id} status={c.status} />
        {c.status !== "draft" && painel}
        {c.status !== "draft" && relatorioCorpo}
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1020px] flex-col gap-6">
      <Link
        to="/email/campaigns"
        className={cn(
          "inline-flex items-center gap-1 self-start rounded-sm text-sm text-muted-foreground hover:text-foreground",
          foco,
        )}
      >
        <ChevronLeft className="size-4" strokeWidth={1.6} aria-hidden />
        Campanhas
      </Link>
      {corpo}
    </div>
  );
}

// O que o rascunho já tem: modelo, audiência (nomes das tags), assunto e pré-cabeçalho; o que falta aparece como falta.
function ResumoRascunho({ c, podeEditar }: { c: EmailCampaign; podeEditar: boolean }) {
  const navigate = useNavigate();
  const [apagando, setApagando] = useState(false);
  const botaoApagar = useRef<HTMLButtonElement>(null);
  const templates = useTemplates();
  const tags = useTags();
  const modelo = templates.items.find((t) => t.id === c.template_id)?.name;
  const nomesTags = c.tag_any.flatMap((id) => tags.tags.find((t) => t.id === id)?.name ?? []);
  const falta = (texto: string) => <span className="text-muted-foreground">{texto}</span>;
  const carregando = <Esqueleto className="h-4 w-40" />;
  return (
    <CardWf className="flex flex-col gap-5 p-5" aria-labelledby="rascunho-titulo">
      <h2 id="rascunho-titulo" className="text-[17px] font-semibold">
        Rascunho
      </h2>
      <dl className="grid gap-x-6 gap-y-3 text-sm sm:grid-cols-[160px_minmax(0,1fr)]">
        <dt className="text-muted-foreground">Modelo</dt>
        <dd className="[overflow-wrap:anywhere]">
          {modelo ?? (templates.loading ? carregando : falta("Sem modelo"))}
        </dd>
        <dt className="text-muted-foreground">Audiência</dt>
        <dd className="[overflow-wrap:anywhere]">
          {nomesTags.length > 0
            ? nomesTags.join(", ")
            : tags.loading && c.tag_any.length > 0
              ? carregando
              : falta("Nenhuma tag escolhida")}
        </dd>
        <dt className="text-muted-foreground">Assunto</dt>
        <dd className="[overflow-wrap:anywhere]">{c.subject || falta("Sem assunto")}</dd>
        {c.preheader && (
          <>
            <dt className="text-muted-foreground">Pré-cabeçalho</dt>
            <dd className="[overflow-wrap:anywhere]">{c.preheader}</dd>
          </>
        )}
      </dl>
      {podeEditar && (
        <div className="flex flex-wrap items-center gap-2">
          <BotaoPrincipal asChild>
            <Link to="/email/campaigns/new" search={{ rascunho: c.id }}>
              Continuar editando
            </Link>
          </BotaoPrincipal>
          <BotaoSecundario
            ref={botaoApagar}
            type="button"
            className="text-muted-foreground hover:border-destructive hover:text-destructive"
            onClick={() => setApagando(true)}
          >
            Apagar rascunho
          </BotaoSecundario>
          <ConfirmarApagarCampanha
            id={c.id}
            nome={c.name}
            revision={c.revision}
            aberto={apagando}
            onAberto={setApagando}
            origem={botaoApagar}
            onApagada={() =>
              void navigate({ to: "/email/campaigns", state: { campanhaApagada: true } })
            }
          />
        </div>
      )}
    </CardWf>
  );
}

function LinhaContato({ c }: { c: ContatoCampanha }) {
  const st = statusContato(c.status);
  return (
    <li className="flex flex-wrap items-center gap-x-5 gap-y-2 border-b px-5 py-3.5 last:border-b-0">
      <div className="flex min-w-0 flex-[1_1_240px] flex-col">
        <span className="font-medium [overflow-wrap:anywhere]">{c.nome || c.email}</span>
        {c.nome && (
          <span className="font-mono text-xs text-subtle [overflow-wrap:anywhere]">{c.email}</span>
        )}
        {/* B30: o motivo como o servidor manda ("E-mail inválido" ou "Recusado pelo provedor"). */}
        {c.motivo && <span className="text-[13px] text-muted-foreground">{c.motivo}</span>}
      </div>
      <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>
      <span className="flex gap-4 font-mono text-xs">
        <span>
          <span className="text-subtle">aberturas </span>
          <span className="tabular-nums">{numero(c.aberturas)}</span>
        </span>
        <span>
          <span className="text-subtle">cliques </span>
          <span className="tabular-nums">{numero(c.cliques)}</span>
        </span>
      </span>
    </li>
  );
}
