// Editor da campanha de grupo (03-FLUXO 8, F9 e F10): a linha do tempo de mensagens em ordem de dia e horário, com
// salvar automático a cada 1,5 s (um save por vez, sempre com o draft_revision mais recente e a lista inteira de
// mensagens), Agendar com revisão, Pausar, Retomar e Cancelar, e o resultado de cada mensagem que já saiu. Mudança não
// salva pede confirmação ao sair ou ao trocar de workspace (o bloqueio do editor de fluxo). Agent e viewer só leem.
import { useCallback, useEffect, useId, useRef, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Link, useBlocker, useNavigate } from "@tanstack/react-router";
import { ChevronLeft, Plus } from "lucide-react";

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
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import {
  BotaoConfirmar,
  BotaoPrincipal,
  BotaoSecundario,
  CardWf,
  Esqueleto,
  EstadoErro,
  Etiqueta,
  MensagemErro,
  SemPermissao,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { enqueteParaEnviar } from "@/components/broadcasts/Enquete";
import {
  PAUSAR_NOTA,
  TETO_DIA_NOTA,
  dataHora,
  passaDoTeto,
  ritmo,
} from "@/components/broadcasts/rotulos";
import { CartaoEtapa } from "@/components/group-campaigns/CartaoEtapa";
import { FaixaCampanhaIa } from "@/components/group-campaigns/FaixaCampanhaIa";
import { EscolhaGrupos, nomeNumero, type Numero } from "@/components/group-campaigns/EscolhaGrupos";
import { SeletorRotacao } from "@/components/group-campaigns/SeletorRotacao";
import { LinkResultados } from "@/components/group-campaigns/LinkResultados";
import { CartaoUtmCampanha, type SalvarUtmPendente } from "@/components/utm/CartaoUtm";
import { primeiroLinkTexto } from "@/components/utm/regras";
import {
  LIMITE_ETAPAS,
  MAX_ETAPAS,
  NOME_MAX,
  HORARIO_PASSOU,
  SEM_GRUPO_OU_MENSAGEM,
  enqueteDaEtapa,
  passouHorario,
  problemaEtapa,
  statusCampanhaGrupo,
  travada,
} from "@/components/group-campaigns/rotulos";
import { usePodeDisparar } from "@/hooks/useDisparos";
import { registrarAntesDeTrocar } from "@/hooks/useFlowDraft";
import { useWaNumbers } from "@/hooks/useGroups";
import {
  useAcoesCampanhaGrupo,
  useCampanhaGrupo,
  useCampanhasGrupoRealtime,
} from "@/hooks/useCampanhasGrupo";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApagarCampanha } from "@/pages/GroupCampaigns";
import {
  ApiError,
  acceptAiDraftOfCampaign,
  messageFor,
  type AcaoCampanhaGrupo,
  type CampanhaGrupo,
  type CampanhaGrupoParaSalvar,
  type EtapaGrupo,
} from "@/lib/api";

const SALVAR_MS = 1_500;
const SAIR = "Há mudanças nesta campanha que ainda não foram salvas. Sair mesmo assim?";
const JANELA = "max-w-[480px] rounded-panel border-0 bg-card shadow-modal";
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));
const hora = (iso: string) =>
  new Intl.DateTimeFormat("pt-BR", { hour: "2-digit", minute: "2-digit" }).format(new Date(iso));
const terminal = (status: string) => status === "done" || status === "canceled";
const porHorario = (a: EtapaGrupo, b: EtapaGrupo) =>
  (Date.parse(a.sendAt) || Infinity) - (Date.parse(b.sendAt) || Infinity);

type Rascunho = {
  name: string;
  waAccountId: string;
  rotationId: string | null;
  groupIds: string[];
  etapas: EtapaGrupo[];
};
const doServidor = (c: CampanhaGrupo): Rascunho => ({
  name: c.name,
  waAccountId: c.waAccountId,
  rotationId: c.rotationId,
  groupIds: c.groupIds,
  etapas: c.etapas,
});

// A lista inteira para o save: travada volta igual (mesmo id e valores do banco); editável vai limpa, com o id que
// a tela deu (o banco mantém o id).
function paraSalvar(r: Rascunho): CampanhaGrupoParaSalvar {
  return {
    name: r.name.trim(),
    wa_account_id: r.waAccountId,
    // B19c: sempre a chave (uuid ou null); sem ela o banco limpa o vínculo.
    rotation_id: r.rotationId,
    group_ids: r.groupIds,
    steps: r.etapas.map((e) => {
      if (travada(e)) {
        return {
          id: e.id,
          send_at: e.sendAt,
          kind: e.kind,
          body: e.body,
          media_asset_id: e.mediaAssetId,
          poll_question: e.pollQuestion,
          poll_options: e.pollOptions,
          poll_multi: e.pollMulti,
          mention_all: e.mentionAll,
        };
      }
      const poll = e.kind === "poll" ? enqueteParaEnviar(enqueteDaEtapa(e)) : null;
      return {
        id: e.id,
        send_at: e.sendAt,
        kind: e.kind,
        body: e.kind === "poll" ? null : e.body?.trim() ? e.body : null,
        media_asset_id: e.kind === "text" || e.kind === "poll" ? null : e.mediaAssetId,
        poll_question: poll?.question ?? null,
        poll_options: poll?.options ?? null,
        poll_multi: poll?.multi ?? false,
        mention_all: e.mentionAll,
      };
    }),
  };
}

const novaEtapa = (sendAt: string): EtapaGrupo => ({
  id: crypto.randomUUID(),
  sendAt,
  kind: "text",
  body: "",
  mediaAssetId: null,
  pollQuestion: null,
  pollOptions: null,
  pollMulti: false,
  mentionAll: false,
  status: "pending",
  broadcastId: null,
  broadcast: null,
  grupos: [],
  votos: null,
  votantes: null,
  leitura: null,
});

// Trocar de workspace remonta o editor: nada do workspace anterior fica na tela.
export function GroupCampaignEditorPage({ id }: { id: string }) {
  const { active } = useWorkspace();
  return <Editor key={`${active?.id ?? ""}:${id}`} id={id} />;
}

function Editor({ id }: { id: string }) {
  const { query, workspaceId, timeZone } = useCampanhaGrupo(id);
  const numeros = useWaNumbers();
  useCampanhasGrupoRealtime(id);
  // Recarregar (conflito com outra aba) relê a campanha inteira e monta o editor de novo.
  const [montagem, setMontagem] = useState(0);
  const recarregar = useCallback(async () => {
    const r = await query.refetch();
    if (r.data) setMontagem((m) => m + 1);
  }, [query]);

  let corpo;
  if (query.isPending || numeros.loading) {
    corpo = (
      <div
        className="flex flex-col gap-4"
        role="status"
        aria-busy="true"
        aria-label="Carregando a campanha"
      >
        <Esqueleto className="h-[120px] rounded-card" />
        <Esqueleto className="h-[160px] rounded-card" />
        <Esqueleto className="h-[160px] rounded-card" />
      </div>
    );
  } else if (query.error instanceof ApiError && query.error.code === "42501") {
    corpo = <SemPermissao texto={messageFor("42501")} />;
  } else if (query.error || !query.data) {
    corpo = <EstadoErro texto={textoErro(query.error)} onTentar={() => void query.refetch()} />;
  } else {
    corpo = (
      <Montado
        key={montagem}
        dados={query.data}
        numeros={numeros.accounts}
        workspaceId={workspaceId!}
        timeZone={timeZone}
        onRecarregar={recarregar}
      />
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[860px] flex-col gap-6">
      <Link
        to="/groups/campaigns"
        className={cn(
          "inline-flex items-center gap-1 self-start rounded-sm text-sm text-muted-foreground hover:text-foreground",
          foco,
        )}
      >
        <ChevronLeft className="size-4" strokeWidth={1.6} aria-hidden />
        Campanhas
      </Link>
      <FaixaCampanhaIa campanhaId={id} />
      {corpo}
    </div>
  );
}

type Salvamento = { status: "saved" | "dirty" | "saving" | "error"; savedAt: string | null };

function Montado({
  dados,
  numeros,
  workspaceId,
  timeZone,
  onRecarregar,
}: {
  dados: CampanhaGrupo;
  numeros: (Numero & { status: string })[];
  workspaceId: string;
  timeZone: string;
  onRecarregar: () => Promise<void>;
}) {
  const pode = usePodeDisparar();
  const queryClient = useQueryClient();
  // B16: a UTM editada e não salva no cartão; o Agendar salva antes de agendar.
  const utmPendente = useRef<SalvarUtmPendente | null>(null);
  const acoes = useAcoesCampanhaGrupo(dados.id);
  const ids = { nome: useId(), limite: useId() };
  const status = dados.status;
  const editavelCampanha = pode && !terminal(status);
  const [rascunho, setRascunho] = useState<Rascunho>(() => doServidor(dados));
  const atual = useRef(rascunho);
  atual.current = rascunho;
  const rev = useRef(dados.draftRevision);
  const [salv, setSalv] = useState<Salvamento>({ status: "saved", savedAt: null });
  const pendente = salv.status !== "saved";
  const pendenteRef = useRef(pendente);
  pendenteRef.current = pendente;
  const versao = useRef(0);
  const versaoSalva = useRef(0);
  const emVoo = useRef<Promise<boolean> | null>(null);
  const timer = useRef<number | undefined>(undefined);
  // Campanha apagada ou editor desmontado: nenhum save sai nem é agendado depois disso.
  const encerrado = useRef(false);
  // Conflito de revisão: o salvar para até o Recarregar.
  const [erro, setErro] = useState<{ texto: string; conflito: boolean } | null>(null);
  const conflito = useRef(false);
  const [aberto, setAberto] = useState<string | null>(null);
  const abertoRef = useRef(aberto);
  abertoRef.current = aberto;
  const [erroEtapa, setErroEtapa] = useState<{ id: string; texto: string } | null>(null);
  const [nomesMidia, setNomesMidia] = useState<Record<string, string>>({});
  const [agora, setAgora] = useState(() => Date.now());
  useEffect(() => {
    const t = window.setInterval(() => setAgora(Date.now()), 15_000);
    return () => window.clearInterval(t);
  }, []);

  // O que impede salvar sem ir ao banco: nome, grupos e as mensagens editáveis fora da regra (e, fora do rascunho,
  // com horário passado).
  const invalido = (r: Rascunho, st: string) =>
    !r.name.trim() ||
    r.groupIds.length === 0 ||
    r.etapas.some(
      (e) =>
        !travada(e) &&
        (problemaEtapa(e) !== null || (st !== "draft" && passouHorario(e, Date.now()))),
    );
  const statusRef = useRef(status);
  statusRef.current = status;

  const salvarAgora = useCallback(async (): Promise<boolean> => {
    window.clearTimeout(timer.current);
    // Um save por vez: quem estava esperando confere de novo depois de cada save, porque outro pedido que esperava o
    // mesmo save pode ter começado o seguinte.
    while (emVoo.current) await emVoo.current;
    if (encerrado.current || conflito.current) return false;
    if (versao.current === versaoSalva.current) return true;
    if (invalido(atual.current, statusRef.current)) {
      setSalv((s) => ({ ...s, status: "dirty" }));
      return false;
    }
    const v = versao.current;
    setSalv((s) => ({ ...s, status: "saving" }));
    const promessa = (async () => {
      try {
        const r = await acoes.salvar(paraSalvar(atual.current), rev.current);
        rev.current = r.draftRevision;
        versaoSalva.current = v;
        setErro(null);
        setErroEtapa(null);
        return true;
      } catch (err) {
        const texto = textoErro(err);
        if (err instanceof ApiError && err.code === "PT409") {
          conflito.current = true;
          setErro({ texto, conflito: true });
        } else if (err instanceof ApiError && err.code === "22023" && abertoRef.current) {
          setErroEtapa({ id: abertoRef.current, texto });
        } else {
          setErro({ texto, conflito: false });
        }
        return false;
      }
    })();
    emVoo.current = promessa;
    const ok = await promessa;
    emVoo.current = null;
    if (!ok) {
      setSalv((s) => ({ ...s, status: "error" }));
      return false;
    }
    // Depois do save, relê as mensagens (status e disparo de cada uma).
    acoes.reler();
    if (versao.current !== v) {
      setSalv((s) => ({ ...s, status: "dirty" }));
      if (!encerrado.current) {
        timer.current = window.setTimeout(() => void salvarAgora(), SALVAR_MS);
      }
    } else {
      setSalv({ status: "saved", savedAt: new Date().toISOString() });
    }
    return true;
    // invalido é puro sobre os refs; acoes muda a cada render mas salvar e reler são estáveis no efeito.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  function mudar(f: (r: Rascunho) => Rascunho) {
    setRascunho((r) => {
      const novo = f(r);
      atual.current = novo;
      return novo;
    });
    versao.current += 1;
    setSalv((s) => ({ ...s, status: s.status === "saving" ? "saving" : "dirty" }));
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(() => void salvarAgora(), SALVAR_MS);
  }
  // O StrictMode do dev desmonta e monta de novo: a marca volta ao montar.
  useEffect(() => {
    encerrado.current = false;
    return () => {
      encerrado.current = true;
      window.clearTimeout(timer.current);
    };
  }, []);

  // O report relido (Realtime, 15 s ou depois do save): a mensagem travada vem do banco; a editável fica como está na
  // tela. Revisão nova de fora sem nada pendente aqui: a campanha inteira vem do banco.
  useEffect(() => {
    if (dados.draftRevision > rev.current && !pendenteRef.current && !emVoo.current) {
      rev.current = dados.draftRevision;
      setRascunho(doServidor(dados));
      return;
    }
    setRascunho((r) => {
      const doBanco = new Map(dados.etapas.map((e) => [e.id, e]));
      const locais = new Set(r.etapas.map((e) => e.id));
      const etapas = r.etapas.map((e) => {
        const s = doBanco.get(e.id);
        return s && travada(s) ? s : e;
      });
      for (const s of dados.etapas) if (travada(s) && !locais.has(s.id)) etapas.push(s);
      const novo = { ...r, etapas };
      atual.current = novo;
      return novo;
    });
  }, [dados]);

  // Depois de apagar a campanha, a volta para a lista não pergunta.
  const semPerguntar = useRef(false);
  const navigate = useNavigate();
  useBlocker({
    shouldBlockFn: () => (semPerguntar.current ? false : !window.confirm(SAIR)),
    enableBeforeUnload: pendente,
    disabled: !pendente,
  });
  // Trocar de workspace: termina o save pendente; se falhar ou não puder salvar, o seletor pergunta.
  useEffect(
    () =>
      registrarAntesDeTrocar(() => (pendenteRef.current ? salvarAgora() : Promise.resolve(true))),
    [salvarAgora],
  );

  const etapas = [...rascunho.etapas].sort(porHorario);
  const passou = etapas.filter((e) => passouHorario(e, agora));
  const problemas = etapas.filter((e) => !travada(e) && problemaEtapa(e) !== null);
  const semGrupoOuMensagem = rascunho.groupIds.length === 0 || etapas.length === 0;
  const podeAgendar =
    pode &&
    status === "draft" &&
    !semGrupoOuMensagem &&
    passou.length === 0 &&
    problemas.length === 0 &&
    !conflito.current;
  // Agendar indisponível sempre diz por quê, com o texto da regra que falta.
  const motivoAgendar = semGrupoOuMensagem
    ? SEM_GRUPO_OU_MENSAGEM
    : passou.length > 0
      ? HORARIO_PASSOU
      : problemas[0]
        ? problemaEtapa(problemas[0])
        : null;
  const numero = numeros.find((n) => n.id === rascunho.waAccountId);
  const conectados = numeros.filter(
    (n) => n.status === "connected" || n.id === rascunho.waAccountId,
  );
  const st = statusCampanhaGrupo(status);
  const noLimite = rascunho.etapas.length >= MAX_ETAPAS;

  function adicionar() {
    if (noLimite) return;
    const ultima = etapas[etapas.length - 1];
    const base = Math.max(Date.now(), ultima ? Date.parse(ultima.sendAt) || 0 : 0);
    const quando = new Date(Math.ceil((base + 60 * 60_000) / 60_000) * 60_000).toISOString();
    const e = novaEtapa(quando);
    mudar((r) => ({ ...r, etapas: [...r.etapas, e] }));
    setAberto(e.id);
  }

  // Ações que mudam a revisão no banco: o que está pendente sai antes.
  async function antesDaAcao() {
    if (!pendenteRef.current) return true;
    return salvarAgora();
  }

  const erroNaTela = erro && (
    <div className="flex flex-col items-start gap-2">
      <MensagemErro alerta>{erro.texto}</MensagemErro>
      {erro.conflito && (
        <BotaoSecundario
          type="button"
          className="h-8 px-3 text-[13px]"
          onClick={() => void onRecarregar()}
        >
          Recarregar
        </BotaoSecundario>
      )}
    </div>
  );

  return (
    <>
      <CardWf className="flex flex-col gap-5 rounded-panel p-[clamp(20px,4vw,28px)]">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div className="flex min-w-0 flex-[1_1_320px] flex-col gap-2">
            {editavelCampanha ? (
              <>
                <label htmlFor={ids.nome} className="text-[13px] font-medium">
                  Nome da campanha
                </label>
                <Input
                  id={ids.nome}
                  value={rascunho.name}
                  maxLength={NOME_MAX}
                  onChange={(e) => {
                    const v = e.target.value;
                    mudar((r) => ({ ...r, name: v }));
                  }}
                  className={campo}
                />
              </>
            ) : (
              <h1 className="text-[clamp(24px,4vw,30px)] font-bold tracking-[-0.03em] [overflow-wrap:anywhere]">
                {rascunho.name}
              </h1>
            )}
            <span className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-subtle">
              <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>
              {numero && <span className="font-mono">{nomeNumero(numero)}</span>}
              <span>
                <span className="font-mono tabular-nums">{rascunho.groupIds.length}</span>{" "}
                {rascunho.groupIds.length === 1 ? "grupo" : "grupos"}
              </span>
            </span>
          </div>
          {editavelCampanha && (
            <span
              role="status"
              className={cn(
                "flex items-center gap-1.5 font-mono text-xs",
                pendente ? "text-flame-foreground" : "text-subtle",
              )}
            >
              {salv.status === "saving" ? (
                "Salvando"
              ) : salv.status === "error" ? (
                <>
                  Não salvo ·{" "}
                  <button
                    type="button"
                    onClick={() => void salvarAgora()}
                    className={cn("rounded-sm underline underline-offset-2", foco)}
                  >
                    Tentar de novo
                  </button>
                </>
              ) : salv.status === "dirty" ? (
                "Não salvo"
              ) : salv.savedAt ? (
                `Salvo às ${hora(salv.savedAt)}`
              ) : null}
            </span>
          )}
        </div>

        {editavelCampanha && status === "draft" && (
          <>
            <EscolhaGrupos
              numeros={conectados}
              numero={rascunho.waAccountId}
              // B19c: trocar o número limpa o grupo automático escolhido.
              onNumero={(n) => mudar((r) => ({ ...r, waAccountId: n, rotationId: null }))}
              escolhidos={rascunho.groupIds}
              onEscolhidos={(g) => mudar((r) => ({ ...r, groupIds: g }))}
            />
            <SeletorRotacao
              numero={rascunho.waAccountId}
              valor={rascunho.rotationId}
              onValor={(id) => mudar((r) => ({ ...r, rotationId: id }))}
            />
          </>
        )}

        {/* B16: a UTM da campanha (seção deste cartão), com a prévia do primeiro link das mensagens. Terminada, só
            leitura. */}
        <CartaoUtmCampanha
          kind="wa_campaign"
          id={dados.id}
          link={primeiroLinkTexto(etapas.map((e) => e.body))}
          somenteLeitura={terminal(status)}
          ajuda="Vale para os links que ainda vão sair."
          embutido
          utmPendente={utmPendente}
        />

        {erroNaTela}

        {pode && !terminal(status) && (
          <Controles
            status={status}
            etapas={etapas}
            grupos={rascunho.groupIds.length}
            timeZone={timeZone}
            podeAgendar={podeAgendar}
            motivoAgendar={motivoAgendar}
            antesDaAcao={antesDaAcao}
            onAgendar={async () => {
              // UTM diferente do salvo: grava antes (campaign_utm_set). Falhou, o erro vai para a revisão e não agenda.
              await utmPendente.current?.();
              const r = await acoes.agendar.mutateAsync();
              rev.current = r.draftRevision;
              // Campanha gerada por IA: agendar marca o rascunho como aceito e a faixa sai (whatsapp-1.md:90). Falha
              // na marca não desfaz o agendar: só vai para o console.
              void acceptAiDraftOfCampaign(workspaceId, dados.id)
                .then((marcou) => {
                  if (marcou) {
                    void queryClient.invalidateQueries({
                      queryKey: ["ai-draft-of-campaign", workspaceId, dados.id],
                    });
                  }
                })
                .catch((err: unknown) =>
                  console.error("Não foi possível marcar o rascunho da IA como aceito.", err),
                );
            }}
            onControlar={async (a) => {
              const r = await acoes.controlar.mutateAsync(a);
              rev.current = r.draftRevision;
            }}
            onErro={(err) => {
              const texto = textoErro(err);
              const ehConflito = err instanceof ApiError && err.code === "PT409";
              if (ehConflito) conflito.current = true;
              setErro({ texto, conflito: ehConflito });
            }}
          />
        )}
        {/* B22: campanha concluída; gerar e desligar só admin e editor, a lista para todo papel. */}
        {status === "done" && (
          <LinkResultados campaignId={dados.id} timeZone={timeZone} podeGerar={pode} />
        )}
        {pode && (
          <div className="flex justify-end">
            <ApagarCampanha
              id={dados.id}
              status={status}
              onApagada={() => {
                // A campanha saiu: volta para a lista sem perguntar pela mudança não salva.
                semPerguntar.current = true;
                encerrado.current = true;
                window.clearTimeout(timer.current);
                void navigate({ to: "/groups/campaigns" });
              }}
            />
          </div>
        )}
      </CardWf>

      <section className="flex flex-col gap-3" aria-labelledby="linha-do-tempo">
        <h2 id="linha-do-tempo" className="text-[17px] font-semibold">
          Mensagens{" "}
          <span className="font-mono text-xs font-normal tabular-nums text-subtle">
            {etapas.length}/{MAX_ETAPAS}
          </span>
        </h2>
        {etapas.length === 0 ? (
          <CardWf className="p-5 text-sm text-muted-foreground">{SEM_GRUPO_OU_MENSAGEM}</CardWf>
        ) : (
          <ol className="flex flex-col gap-3" aria-label="Linha do tempo">
            {etapas.map((e, i) => {
              const editavel = editavelCampanha && !travada(e);
              return (
                <CartaoEtapa
                  key={e.id}
                  etapa={e}
                  numero={i + 1}
                  timeZone={timeZone}
                  workspaceId={workspaceId}
                  editavel={editavel}
                  podeDuplicar={editavelCampanha && rascunho.etapas.length < MAX_ETAPAS}
                  aberto={aberto === e.id}
                  passou={editavel && passouHorario(e, agora)}
                  problema={editavel ? problemaEtapa(e) : null}
                  erroBanco={erroEtapa?.id === e.id ? erroEtapa.texto : null}
                  nomeMidia={e.mediaAssetId ? (nomesMidia[e.mediaAssetId] ?? null) : null}
                  onAbrir={() => setAberto(e.id)}
                  onFechar={() => setAberto(null)}
                  onMudar={(nova) =>
                    mudar((r) => ({
                      ...r,
                      etapas: r.etapas.map((x) => (x.id === nova.id ? nova : x)),
                    }))
                  }
                  onCampos={(campos) =>
                    mudar((r) => ({
                      ...r,
                      etapas: r.etapas.map((x) => (x.id === e.id ? { ...x, ...campos } : x)),
                    }))
                  }
                  onMidiaEnviada={(assetId, nome) =>
                    setNomesMidia((m) => ({ ...m, [assetId]: nome }))
                  }
                  onDuplicar={() => {
                    const copia: EtapaGrupo = {
                      ...novaEtapa(e.sendAt),
                      kind: e.kind,
                      body: e.body,
                      mediaAssetId: e.mediaAssetId,
                      pollQuestion: e.pollQuestion,
                      pollOptions: e.pollOptions,
                      pollMulti: e.pollMulti,
                      mentionAll: e.mentionAll,
                    };
                    mudar((r) => ({ ...r, etapas: [...r.etapas, copia] }));
                    setAberto(copia.id);
                  }}
                  onApagar={() => {
                    mudar((r) => ({ ...r, etapas: r.etapas.filter((x) => x.id !== e.id) }));
                    if (aberto === e.id) setAberto(null);
                  }}
                />
              );
            })}
          </ol>
        )}
        {/* No limite o botão fica indisponível (aria-disabled, o foco continua) e diz o porquê. */}
        {editavelCampanha && (
          <div className="flex flex-wrap items-center gap-x-3 gap-y-1.5">
            <BotaoSecundario
              type="button"
              className="gap-1.5"
              aria-disabled={noLimite || undefined}
              aria-describedby={noLimite ? ids.limite : undefined}
              onClick={adicionar}
            >
              <Plus className="size-4" strokeWidth={1.6} aria-hidden />
              Adicionar mensagem
            </BotaoSecundario>
            {noLimite && (
              <p id={ids.limite} className="text-xs text-muted-foreground">
                {LIMITE_ETAPAS}
              </p>
            )}
          </div>
        )}
      </section>
    </>
  );
}

function Controles({
  status,
  etapas,
  grupos,
  timeZone,
  podeAgendar,
  motivoAgendar,
  antesDaAcao,
  onAgendar,
  onControlar,
  onErro,
}: {
  status: string;
  etapas: EtapaGrupo[];
  grupos: number;
  timeZone: string;
  podeAgendar: boolean;
  motivoAgendar: string | null;
  antesDaAcao: () => Promise<boolean>;
  onAgendar: () => Promise<void>;
  onControlar: (a: AcaoCampanhaGrupo) => Promise<void>;
  onErro: (err: unknown) => void;
}) {
  const [revisando, setRevisando] = useState(false);
  const [ocupado, setOcupado] = useState<string | null>(null);
  const [erroRevisao, setErroRevisao] = useState<string | null>(null);
  // Uma ação de cada vez: o ref barra o clique duplo antes de a tela redesenhar.
  const trava = useRef(false);
  const podePausar = status === "scheduled" || status === "running";

  async function executar(nome: string, f: () => Promise<void>): Promise<boolean> {
    if (trava.current) return false;
    trava.current = true;
    setOcupado(nome);
    try {
      if (!(await antesDaAcao())) return false;
      await f();
      return true;
    } catch (err) {
      onErro(err);
      return false;
    } finally {
      trava.current = false;
      setOcupado(null);
    }
  }

  const primeira = etapas[0]?.sendAt;
  const ultima = etapas[etapas.length - 1]?.sendAt;

  return (
    <div className="flex flex-col gap-2 border-t pt-4">
      <div className="flex flex-wrap items-center gap-2">
        {status === "draft" && (
          <BotaoPrincipal
            type="button"
            disabled={!podeAgendar}
            onClick={async () => {
              setErroRevisao(null);
              if (await antesDaAcao()) setRevisando(true);
            }}
          >
            Agendar
          </BotaoPrincipal>
        )}
        {podePausar && (
          <BotaoSecundario
            type="button"
            className="h-9 px-3 text-[13px]"
            carregando={ocupado === "pause"}
            onClick={() => void executar("pause", () => onControlar("pause"))}
          >
            Pausar
          </BotaoSecundario>
        )}
        {status === "paused" && (
          <BotaoSecundario
            type="button"
            className="h-9 px-3 text-[13px]"
            carregando={ocupado === "resume"}
            onClick={() => void executar("resume", () => onControlar("resume"))}
          >
            Retomar
          </BotaoSecundario>
        )}
        <Cancelar
          ocupado={ocupado === "cancel"}
          onConfirmar={() => executar("cancel", () => onControlar("cancel"))}
        />
      </div>
      {status === "draft" && motivoAgendar && (
        <p className="text-[13px] text-muted-foreground">{motivoAgendar}</p>
      )}
      {podePausar && <p className="text-[13px] text-muted-foreground">{PAUSAR_NOTA}</p>}

      <Dialog open={revisando} onOpenChange={(v) => !ocupado && setRevisando(v)}>
        <DialogContent className={JANELA} aria-describedby={undefined}>
          <DialogHeader>
            <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">Revisão</DialogTitle>
          </DialogHeader>
          <dl className="grid grid-cols-[minmax(0,1fr)_auto] gap-x-4 gap-y-2.5 text-sm">
            <dt className="text-muted-foreground">Mensagens</dt>
            <dd className="text-right font-mono tabular-nums">{etapas.length}</dd>
            <dt className="text-muted-foreground">Grupos</dt>
            <dd className="text-right font-mono tabular-nums">{grupos}</dd>
            <dt className="text-muted-foreground">Primeira</dt>
            <dd className="text-right font-mono">{primeira && dataHora(primeira, timeZone)}</dd>
            <dt className="text-muted-foreground">Última</dt>
            <dd className="text-right font-mono">{ultima && dataHora(ultima, timeZone)}</dd>
            <dt className="text-muted-foreground">Ritmo por mensagem</dt>
            <dd className="text-right">{ritmo(grupos)}</dd>
          </dl>
          {passaDoTeto(etapas, grupos, timeZone) && (
            <p className="text-[13px] text-muted-foreground">{TETO_DIA_NOTA}</p>
          )}
          {erroRevisao && <MensagemErro alerta>{erroRevisao}</MensagemErro>}
          <DialogFooter className="gap-2">
            <BotaoSecundario
              type="button"
              disabled={ocupado !== null}
              onClick={() => setRevisando(false)}
            >
              Voltar
            </BotaoSecundario>
            <BotaoPrincipal
              type="button"
              carregando={ocupado === "schedule"}
              onClick={async () => {
                if (trava.current) return;
                trava.current = true;
                setOcupado("schedule");
                setErroRevisao(null);
                try {
                  await onAgendar();
                  setRevisando(false);
                } catch (err) {
                  if (err instanceof ApiError && err.code === "PT409") {
                    setRevisando(false);
                    onErro(err);
                  } else {
                    setErroRevisao(textoErro(err));
                  }
                } finally {
                  trava.current = false;
                  setOcupado(null);
                }
              }}
            >
              Confirmar
            </BotaoPrincipal>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}

function Cancelar({
  ocupado,
  onConfirmar,
}: {
  ocupado: boolean;
  onConfirmar: () => Promise<boolean>;
}) {
  const [aberto, setAberto] = useState(false);
  return (
    <AlertDialog open={aberto} onOpenChange={(v) => !ocupado && setAberto(v)}>
      <AlertDialogTrigger asChild>
        <BotaoSecundario className="h-9 px-3 text-[13px] text-muted-foreground hover:border-destructive hover:text-destructive">
          Cancelar campanha
        </BotaoSecundario>
      </AlertDialogTrigger>
      <AlertDialogContent className={JANELA}>
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Cancelar a campanha?
          </AlertDialogTitle>
          <AlertDialogDescription>
            As mensagens que ainda não saíram não saem mais. Não dá para desfazer.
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
              await onConfirmar();
              setAberto(false);
            }}
          >
            Cancelar campanha
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
