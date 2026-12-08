// Nova campanha de e-mail (03-FLUXO 10): nome → template → audiência por tag com a contagem ao vivo → assunto e
// pré-cabeçalho → agora ou agendar (no fuso do workspace) → revisão → Confirmar, que salva o rascunho, agenda e abre o
// detalhe. "Agora" manda o horário do Confirmar + 5 min e 30 s (o banco exige de 5 min a 30 dias). Domínio não
// verificado: o bloqueio aparece antes e o Confirmar fica indisponível.
// B28 (email-4): a audiência mostra só as tags com contato que recebe e-mail, com a contagem, e "Subir lista (CSV)",
// que importa a lista com uma tag fixa e já a marca aqui.
// B30 e B31 (email-8): a contagem mostra os e-mails inválidos; a tag "lista-..." ganha "Apagar a lista"; na revisão,
// "Quem vai receber" tira contatos, e os tirados vão no Confirmar (email_campaign_exclusions_set) antes de agendar.
// ?rascunho=<id> (Continuar editando, no detalhe ou na lista): o formulário abre com o rascunho do banco (a revisão
// atual, os tirados e a UTM gravada); campanha que já saiu do rascunho abre o detalhe.
import { useEffect, useId, useRef, useState } from "react";
import { Link, Navigate, useNavigate } from "@tanstack/react-router";
import { LayoutTemplate } from "lucide-react";

import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import {
  Aviso,
  BotaoPrincipal,
  BotaoSecundario,
  CabecalhoPagina,
  CardWf,
  Destaque,
  EstadoErro,
  EstadoVazio,
  ListaEsqueleto,
  MensagemErro,
  SemPermissao,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { dataHora, instanteNoFuso, localNoFuso } from "@/components/broadcasts/rotulos";
import {
  AGORA_EMAIL_MS,
  AGORA_NOTA_EMAIL,
  DOMINIO_NAO_VERIFICADO,
  localComSegundos,
} from "@/components/email-campaigns/rotulos";
import { ApagarLista } from "@/components/email-campaigns/ApagarLista";
import { DestinatariosRevisao } from "@/components/email-campaigns/DestinatariosRevisao";
import { EnviarTeste } from "@/components/email-templates/EnviarTeste";
import { FaixaEnvio } from "@/components/email-campaigns/FaixaEnvio";
import { LISTA_SEM_EMAIL, ehLista } from "@/components/email-campaigns/listaCsv";
import { SubirLista } from "@/components/email-campaigns/SubirLista";
import { tiradosNaAudiencia } from "@/components/email-campaigns/useDestinatarios";
import { useTagsEmail } from "@/components/email-campaigns/useTagsEmail";
import { BotoesSemLink } from "@/components/email-templates/BotoesSemLink";
import {
  useConfirmarCampanha,
  useDominioEmail,
  useEstimativa,
  usePodeCriarCampanha,
  useRascunhoEmail,
  type RascunhoEmail,
  useStatusEnvio,
} from "@/hooks/useCampanhasEmail";
import { useUtmSettings } from "@/hooks/useUtm";
import { useTemplates } from "@/hooks/useTemplates";
import { useWorkspace } from "@/hooks/useWorkspace";
import { CartaoUtmRascunho } from "@/components/utm/CartaoUtm";
import {
  camposDe,
  errosDe,
  mesmaTroca,
  primeiroLinkHtml,
  trocaDe,
  type CamposTroca,
} from "@/components/utm/regras";
import {
  ApiError,
  campaignUtmSet,
  getCampaignUtm,
  getEmailCampaignExclusions,
  messageFor,
  setEmailCampaignExclusions,
  type EmailAudienceTag,
  type EmailDomain,
  type UtmTroca,
} from "@/lib/api";

const NOME_MAX = 120;
const ASSUNTO_MAX = 200;
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));
const numero = (n: number) => n.toLocaleString("pt-BR");
const chaveTags = (tags: string[]) => [...tags].sort().join(",");

export function EmailCampaignNewPage({ rascunho = null }: { rascunho?: string | null }) {
  const { active } = useWorkspace();
  const pode = usePodeCriarCampanha();
  const templates = useTemplates();
  const tags = useTagsEmail();
  const dominio = useDominioEmail();
  const lido = useRascunhoEmail(pode ? rascunho : null);

  let corpo;
  if (
    !active ||
    templates.loading ||
    tags.loading ||
    dominio.isPending ||
    (pode && rascunho !== null && lido.isPending)
  ) {
    corpo = <ListaEsqueleto linhas={4} rotulo="Carregando a nova campanha" />;
  } else if (rascunho !== null && lido.data && lido.data.campanha.status !== "draft") {
    // Já agendada (ou além): não volta ao formulário.
    return <Navigate to="/email/campaigns/$id" params={{ id: rascunho }} replace />;
  } else if (!pode || (tags.error instanceof ApiError && tags.error.code === "42501")) {
    // O 42501 da audiência traz a frase do banco ("Só admin e editor podem montar campanhas de e-mail.").
    corpo = (
      <SemPermissao
        texto={
          tags.error instanceof ApiError && tags.error.code === "42501"
            ? tags.error.message
            : messageFor("42501")
        }
      />
    );
  } else if (rascunho !== null && lido.error) {
    corpo =
      lido.error instanceof ApiError && lido.error.code === "42501" ? (
        <SemPermissao texto={textoErro(lido.error)} />
      ) : (
        <EstadoErro texto={textoErro(lido.error)} onTentar={() => void lido.refetch()} />
      );
  } else if (rascunho !== null && !lido.data) {
    corpo = <EstadoErro texto={messageFor("P0002")} onTentar={() => void lido.refetch()} />;
  } else if (templates.error || tags.error) {
    const err = templates.error ?? tags.error;
    corpo =
      err instanceof ApiError && err.code === "42501" ? (
        <SemPermissao texto={messageFor("42501")} />
      ) : (
        <EstadoErro
          texto={textoErro(err)}
          onTentar={() => {
            templates.retry();
            tags.retry();
          }}
        />
      );
  } else if (templates.items.length === 0) {
    corpo = (
      <EstadoVazio
        icone={LayoutTemplate}
        texto="Nenhum modelo. Crie um em E-mail › Modelos."
        acao={
          <BotaoPrincipal asChild>
            <Link to="/email/templates">Templates</Link>
          </BotaoPrincipal>
        }
      />
    );
  } else {
    corpo = (
      <Formulario
        key={active.id}
        inicial={lido.data ?? null}
        workspaceId={active.id}
        timeZone={active.timezone ?? "America/Sao_Paulo"}
        templates={templates.items}
        tags={tags.tags}
        recarregarTags={tags.recarregar}
        dominio={dominio.error ? undefined : (dominio.data ?? null)}
      />
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[760px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="E-mail"
        titulo={
          rascunho !== null ? (
            <>
              Continuar a <Destaque>campanha</Destaque>
            </>
          ) : (
            <>
              Nova <Destaque>campanha</Destaque>
            </>
          )
        }
        apoio="Um e-mail para os contatos das tags que você escolher."
      />
      {corpo}
    </div>
  );
}

// Domínio não verificado (ou ainda sem domínio): a frase com o caminho para Configurações › E-mail.
function BloqueioDominio() {
  return (
    <Aviso tom="aviso" role="status">
      <span>
        Verifique o domínio em{" "}
        <Link to="/settings/email" className={cn("font-medium underline underline-offset-2", foco)}>
          Configurações › E-mail
        </Link>
        .
      </span>
    </Aviso>
  );
}

function Formulario({
  inicial,
  workspaceId,
  timeZone,
  templates,
  tags,
  recarregarTags,
  dominio,
}: {
  /** O rascunho para continuar editando (null = campanha nova). */
  inicial: RascunhoEmail | null;
  workspaceId: string;
  timeZone: string;
  // html: o primeiro link do modelo vai na prévia da UTM (B16).
  templates: { id: string; name: string; html: string | null }[];
  tags: EmailAudienceTag[];
  recarregarTags: ReturnType<typeof useTagsEmail>["recarregar"];
  // undefined = a leitura do domínio falhou: o agendamento decide (22023).
  dominio: EmailDomain | null | undefined;
}) {
  const navigate = useNavigate();
  const { salvar, agendar, reler } = useConfirmarCampanha(workspaceId);
  const ids = {
    nome: useId(),
    template: useId(),
    assunto: useId(),
    preheader: useId(),
    quando: useId(),
  };
  const c0 = inicial?.campanha;
  const [nome, setNome] = useState(c0?.name ?? "");
  // O modelo do rascunho, se ainda existir; senão o primeiro da lista.
  const [template, setTemplate] = useState(
    templates.find((t) => t.id === c0?.template_id)?.id ?? templates[0]?.id ?? "",
  );
  const [escolhidas, setEscolhidas] = useState<string[]>(c0?.tag_any ?? []);
  const [assunto, setAssunto] = useState(c0?.subject ?? "");
  const [preheader, setPreheader] = useState(c0?.preheader ?? "");
  const [agora, setAgora] = useState(true);
  const [horario, setHorario] = useState(() =>
    localNoFuso(new Date(Date.now() + 60 * 60_000), timeZone),
  );
  const [revisando, setRevisando] = useState(false);
  const [erro, setErro] = useState<{ texto: string; conflito: boolean } | null>(null);
  const estimativa = useEstimativa(escolhidas);
  // Estado do envio (a mesma leitura da faixa): só decide se a revisão mostra a faixa.
  const envio = useStatusEnvio();
  // B16: a troca da UTM fica aqui até o Confirmar; vai entre salvar e agendar (o e-mail só muda em rascunho).
  const [utm, setUtm] = useState<CamposTroca>(() => camposDe(inicial?.utm ?? null));
  // O padrão do canal e-mail: o que é igual a ele não vai na troca (trocaDe).
  const utmPadrao = useUtmSettings();
  const [tentouUtm, setTentouUtm] = useState(false);
  const [aplicandoUtm, setAplicandoUtm] = useState(false);
  // A troca que já está gravada na campanha (null = o padrão): o aviso "UTM não salva" compara com ela.
  const [utmSalva, setUtmSalva] = useState<UtmTroca | null>(inicial?.utm ?? null);
  // Lista CSV usada na campanha: a tag dela marcada (e rolada para a vista) ou o aviso de que ninguém recebe.
  const [avisoLista, setAvisoLista] = useState<string | null>(null);
  const [rolarPara, setRolarPara] = useState<string | null>(null);
  // B31: os tirados por você (contact_id → e-mail) e as tags em que foram conferidos; trocar as tags confere de novo
  // no Revisar (quem saiu da audiência sai da conta).
  // Do rascunho: conferidos na audiência no 1º Revisar (tags "").
  const [tirados, setTirados] = useState<{ ids: Map<string, string>; tags: string }>(() => ({
    ids: new Map(inicial?.tirados.map((x) => [x.contact_id, x.email])),
    tags: "",
  }));
  const [conferindo, setConferindo] = useState(false);
  const [erroRevisar, setErroRevisar] = useState<string | null>(null);
  const [gravandoTirados, setGravandoTirados] = useState(false);
  useEffect(() => {
    if (!rolarPara) return;
    document.getElementById(`tag-${rolarPara}`)?.scrollIntoView({ block: "nearest" });
    setRolarPara(null);
  }, [rolarPara]);

  async function usarLista(tag: string) {
    setAvisoLista(null);
    const lida = await recarregarTags();
    if (lida.error) {
      setAvisoLista(textoErro(lida.error));
      return;
    }
    const achada = lida.data?.find((t) => t.name.toLowerCase() === tag.toLowerCase());
    if (!achada) {
      setAvisoLista(LISTA_SEM_EMAIL);
      return;
    }
    setEscolhidas((atual) => (atual.includes(achada.id) ? atual : [...atual, achada.id]));
    setRolarPara(achada.id);
  }

  const verificado = dominio === undefined || dominio?.status === "verified";
  const agendado = agora ? null : instanteNoFuso(horario, timeZone);
  // Enquanto a contagem da seleção atual carrega, Revisar e Confirmar ficam indisponíveis.
  const contando = estimativa.isLoading;
  const valido =
    nome.trim().length > 0 &&
    Boolean(template) &&
    escolhidas.length > 0 &&
    assunto.trim().length > 0 &&
    (agora || agendado !== null) &&
    !contando;

  // O rascunho salvo nesta tela: um novo Confirmar (depois de um erro) atualiza o mesmo, sem criar outro.
  const salvo = useRef<{ id: string; revision: number } | null>(
    c0 ? { id: c0.id, revision: c0.revision } : null,
  );
  // Um Confirmar de cada vez: o ref barra o clique duplo antes de a tela redesenhar.
  const confirmando = useRef(false);
  const ocupado = salvar.isPending || agendar.isPending || aplicandoUtm || gravandoTirados;
  // Vão receber: os elegíveis menos os tirados (todos conferidos nesta audiência).
  const vaoReceber = estimativa.data ? estimativa.data.elegiveis - tirados.ids.size : null;
  const todosTirados = tirados.ids.size > 0 && vaoReceber !== null && vaoReceber <= 0;

  async function revisar() {
    const chave = chaveTags(escolhidas);
    if (tirados.ids.size > 0 && tirados.tags !== chave) {
      setConferindo(true);
      setErroRevisar(null);
      try {
        const ficam = await tiradosNaAudiencia(workspaceId, escolhidas, tirados.ids);
        setTirados({ ids: ficam, tags: chave });
      } catch (err) {
        setErroRevisar(textoErro(err));
        return;
      } finally {
        setConferindo(false);
      }
    } else if (tirados.tags !== chave) {
      setTirados((t) => ({ ...t, tags: chave }));
    }
    setErroRevisar(null);
    setRevisando(true);
  }

  function alternar(c: { contact_id: string; email: string }) {
    setTirados((t) => {
      const ids = new Map(t.ids);
      if (ids.has(c.contact_id)) ids.delete(c.contact_id);
      else ids.set(c.contact_id, c.email);
      return { ...t, ids };
    });
  }

  // A lista apagada sai da audiência (e da escolha). A delete_tag tira a tag do rascunho e sobe a revisão: o rascunho
  // salvo nesta tela relê a revisão para o próximo Confirmar.
  async function listaApagada(id: string) {
    setEscolhidas((atual) => atual.filter((x) => x !== id));
    await recarregarTags();
    const salvoId = salvo.current?.id;
    if (!salvoId) return;
    try {
      const c = await reler.mutateAsync(salvoId);
      if (c?.status === "draft") salvo.current = { id: salvoId, revision: c.revision };
    } catch {
      // Sem a revisão nova, o Confirmar recebe o PT409 de hoje, com o Recarregar.
    }
  }

  async function confirmar() {
    if (confirmando.current) return;
    if (Object.keys(errosDe(utm)).length > 0) {
      setTentouUtm(true);
      return;
    }
    confirmando.current = true;
    setErro(null);
    // "Agora": o horário do Confirmar + 5 min e 30 s no fuso. Agendar: o horário escolhido; fora de 5 min a 30 dias,
    // o 22023 do banco.
    const local = agora
      ? localComSegundos(new Date(Date.now() + AGORA_EMAIL_MS), timeZone)
      : `${horario}:00`;
    try {
      const s = await salvar.mutateAsync({
        id: salvo.current?.id ?? null,
        revision: salvo.current?.revision ?? null,
        name: nome.trim(),
        templateId: template,
        subject: assunto.trim(),
        preheader: preheader.trim(),
        tagAny: escolhidas,
      });
      salvo.current = s;
      // A UTM mudou: grava na campanha salva antes de agendar (campaign_utm_set não muda a revisão). Falhou, para
      // aqui e a campanha fica em rascunho.
      const troca = trocaDe(utm, utmPadrao.data?.email);
      if (!mesmaTroca(troca, utmSalva)) {
        setAplicandoUtm(true);
        try {
          await campaignUtmSet("email_campaign", s.id, troca);
          setUtmSalva(troca);
        } finally {
          setAplicandoUtm(false);
        }
      }
      // B31: os tirados sempre (vazio também, para limpar). Falhou, para aqui e a campanha fica em rascunho. Eles sobem
      // a revisão (auditoria 15/11): daqui em diante vale a devolvida, no agendar e num Confirmar seguinte.
      setGravandoTirados(true);
      let revisao = s.revision;
      try {
        const t = await setEmailCampaignExclusions(s.id, s.revision, [...tirados.ids.keys()]);
        if (t.revision !== null) revisao = t.revision;
        salvo.current = { id: s.id, revision: revisao };
      } finally {
        setGravandoTirados(false);
      }
      const r = await agendar.mutateAsync({
        id: s.id,
        revision: revisao,
        local,
        timeZone,
      });
      salvo.current = { id: s.id, revision: r.revision };
      void navigate({ to: "/email/campaigns/$id", params: { id: s.id } });
    } catch (err) {
      setErro({
        texto: textoErro(err),
        conflito: err instanceof ApiError && err.code === "PT409",
      });
      confirmando.current = false;
    }
  }

  // Conflito de revisão: relê a campanha salva. Ainda rascunho, o formulário volta com o que está no banco (nome,
  // template, tags, assunto, pré-cabeçalho e revisão); já começou, abre o detalhe.
  async function recarregar() {
    const id = salvo.current?.id;
    if (!id) return setErro(null);
    try {
      const c = await reler.mutateAsync(id);
      if (c && c.status !== "draft") {
        void navigate({ to: "/email/campaigns/$id", params: { id } });
        return;
      }
      salvo.current = c ? { id, revision: c.revision } : null;
      if (c) {
        setNome(c.name);
        setTemplate(c.template_id ?? "");
        setEscolhidas(c.tag_any);
        setAssunto(c.subject ?? "");
        setPreheader(c.preheader ?? "");
        // Os tirados guardados no rascunho; conferidos na audiência no próximo Revisar.
        const ex = await getEmailCampaignExclusions(id);
        setTirados({ ids: new Map(ex.map((x) => [x.contact_id, x.email])), tags: "" });
        // A UTM gravada no rascunho volta para o cartão (e o aviso compara com ela).
        const troca = await getCampaignUtm("email_campaign", id);
        setUtm(camposDe(troca));
        setUtmSalva(troca);
        setRevisando(false);
      }
      setErro(null);
    } catch (err) {
      setErro({ texto: textoErro(err), conflito: true });
    }
  }

  const subirLista = (
    <SubirLista
      workspaceId={workspaceId}
      nomeCampanha={nome}
      timeZone={timeZone}
      onUsar={(tag) => void usarLista(tag)}
    />
  );

  const erroNaTela = erro && (
    <div className="flex flex-col items-start gap-2">
      <MensagemErro alerta>{erro.texto}</MensagemErro>
      {erro.conflito && (
        <BotaoSecundario
          type="button"
          className="h-8 px-3 text-[13px]"
          carregando={reler.isPending}
          onClick={() => void recarregar()}
        >
          Recarregar
        </BotaoSecundario>
      )}
    </div>
  );

  if (revisando) {
    const idSalvo = salvo.current?.id ?? null;
    const nomesTags = tags.filter((t) => escolhidas.includes(t.id)).map((t) => t.name);
    const tpl = templates.find((t) => t.id === template);
    return (
      <CardWf className="flex flex-col gap-5 rounded-panel p-[clamp(20px,4vw,32px)]">
        <h2 className="text-[17px] font-semibold">Revisão</h2>
        {/* Em liberação: a mesma faixa de Campanhas, antes do Confirmar (que continua disponível). */}
        {envio.data?.motivo === "em_liberacao" && <FaixaEnvio />}
        {!verificado && <BloqueioDominio />}
        {/* B26a: "Botão sem link" do modelo escolhido; não bloqueia o Confirmar. */}
        {template && <BotoesSemLink workspaceId={workspaceId} templateId={template} />}
        <dl className="grid gap-x-6 gap-y-3 text-sm sm:grid-cols-[160px_minmax(0,1fr)]">
          <dt className="text-muted-foreground">Nome da campanha</dt>
          <dd className="[overflow-wrap:anywhere]">{nome.trim()}</dd>
          <dt className="text-muted-foreground">Modelo</dt>
          <dd className="[overflow-wrap:anywhere]">{tpl?.name}</dd>
          <dt className="text-muted-foreground">Audiência</dt>
          <dd className="flex flex-col gap-1">
            <span className="[overflow-wrap:anywhere]">{nomesTags.join(", ")}</span>
            {vaoReceber !== null && (
              <span>
                Vão receber{" "}
                <span className="font-mono tabular-nums">{numero(Math.max(vaoReceber, 0))}</span>
                {tirados.ids.size > 0 &&
                  (tirados.ids.size === 1
                    ? " (1 tirado por você)"
                    : ` (${numero(tirados.ids.size)} tirados por você)`)}
              </span>
            )}
            {vaoReceber !== null && (
              <DestinatariosRevisao
                tagAny={escolhidas}
                vaoReceber={vaoReceber}
                tirados={tirados.ids}
                onAlternar={alternar}
                onDesfazer={() => setTirados((t) => ({ ...t, ids: new Map() }))}
              />
            )}
          </dd>
          <dt className="text-muted-foreground">Assunto</dt>
          <dd className="[overflow-wrap:anywhere]">{assunto.trim()}</dd>
          {preheader.trim() && (
            <>
              <dt className="text-muted-foreground">Pré-cabeçalho</dt>
              <dd className="[overflow-wrap:anywhere]">{preheader.trim()}</dd>
            </>
          )}
          <dt className="text-muted-foreground">Quando</dt>
          <dd>{agora ? AGORA_NOTA_EMAIL : agendado ? dataHora(agendado, timeZone) : ""}</dd>
          {dominio?.status === "verified" && (
            <>
              <dt className="text-muted-foreground">Remetente</dt>
              <dd className="font-mono text-[13px] [overflow-wrap:anywhere]">
                Enviada por contato@{dominio.name}
              </dd>
            </>
          )}
        </dl>
        <CartaoUtmRascunho
          link={primeiroLinkHtml(tpl?.html)}
          valor={utm}
          salva={utmSalva}
          onValor={setUtm}
          tentou={tentouUtm}
          embutido
        />
        {erroNaTela}
        {todosTirados && (
          <p className="text-[13px] text-muted-foreground sm:text-right">
            Escolha pelo menos 1 contato para receber.
          </p>
        )}
        <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
          <BotaoSecundario
            type="button"
            disabled={ocupado}
            onClick={() => {
              setRevisando(false);
              setErro(null);
            }}
          >
            Voltar e editar
          </BotaoSecundario>
          {/* B36: só com o rascunho já salvo (tem id); o teste sai do rascunho salvo. */}
          {idSalvo && <EnviarTeste alvo={{ campaignId: idSalvo }} />}
          <BotaoPrincipal
            type="button"
            carregando={ocupado}
            // No conflito, a revisão guardada está velha: o Confirmar volta depois do Recarregar.
            disabled={!verificado || Boolean(erro?.conflito) || contando || todosTirados}
            onClick={() => void confirmar()}
          >
            Confirmar
          </BotaoPrincipal>
        </div>
      </CardWf>
    );
  }

  return (
    <CardWf className="flex flex-col gap-6 rounded-panel p-[clamp(20px,4vw,32px)]">
      {!verificado && <BloqueioDominio />}

      <div className="flex flex-col gap-1.5">
        <span className="flex items-end justify-between gap-3">
          <label htmlFor={ids.nome} className="text-[13px] font-medium">
            Nome da campanha
          </label>
          <span className="font-mono text-xs tabular-nums text-subtle">
            {nome.length}/{NOME_MAX}
          </span>
        </span>
        <Input
          id={ids.nome}
          value={nome}
          maxLength={NOME_MAX}
          onChange={(e) => setNome(e.target.value)}
          className={campo}
        />
      </div>

      <div className="flex flex-col gap-1.5">
        <label htmlFor={ids.template} className="text-[13px] font-medium">
          Modelo
        </label>
        <select
          id={ids.template}
          value={template}
          onChange={(e) => setTemplate(e.target.value)}
          className={cn(campo, "w-full border px-3 text-sm")}
        >
          {templates.map((t) => (
            <option key={t.id} value={t.id}>
              {t.name}
            </option>
          ))}
        </select>
      </div>

      <fieldset className="flex min-w-0 flex-col gap-2">
        <legend className="sr-only">Audiência</legend>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <span aria-hidden className="text-[13px] font-medium">
            Audiência
          </span>
          {tags.length > 0 && subirLista}
        </div>
        {tags.length === 0 ? (
          <div className="flex flex-col items-center gap-3 rounded-lg border px-4 py-6 text-center">
            <p className="max-w-[420px] text-pretty text-sm">
              Nenhuma tag com contatos que recebem e-mail. Suba uma lista CSV ou importe contatos.
            </p>
            {subirLista}
          </div>
        ) : (
          <ul className="flex max-h-[260px] flex-col overflow-y-auto rounded-lg border">
            {tags.map((t) => {
              const id = `tag-${t.id}`;
              return (
                <li key={t.id} className="flex items-center gap-1 border-b last:border-b-0">
                  <label
                    htmlFor={id}
                    className="flex min-w-0 flex-1 cursor-pointer items-center gap-3 px-3 py-2.5 text-sm hover:bg-primary/[0.04]"
                  >
                    <Checkbox
                      id={id}
                      checked={escolhidas.includes(t.id)}
                      onCheckedChange={(v) =>
                        setEscolhidas((atual) =>
                          v === true ? [...atual, t.id] : atual.filter((x) => x !== t.id),
                        )
                      }
                    />
                    <span className="min-w-0 flex-1 [overflow-wrap:anywhere]">{t.name}</span>
                    <span className="shrink-0 font-mono text-xs tabular-nums text-muted-foreground">
                      {t.contatos === 1 ? "1 contato" : `${numero(t.contatos)} contatos`}
                    </span>
                  </label>
                  {ehLista(t.name) && (
                    <span className="pr-2">
                      <ApagarLista tag={t} onApagada={() => void listaApagada(t.id)} />
                    </span>
                  )}
                </li>
              );
            })}
          </ul>
        )}
        {avisoLista && (
          <Aviso tom="aviso" role="status">
            <span>{avisoLista}</span>
          </Aviso>
        )}
        {escolhidas.length > 0 && <Contagem consulta={estimativa} />}
      </fieldset>

      <div className="flex flex-col gap-1.5">
        <span className="flex items-end justify-between gap-3">
          <label htmlFor={ids.assunto} className="text-[13px] font-medium">
            Assunto
          </label>
          <span className="font-mono text-xs tabular-nums text-subtle">
            {assunto.length}/{ASSUNTO_MAX}
          </span>
        </span>
        <Input
          id={ids.assunto}
          value={assunto}
          maxLength={ASSUNTO_MAX}
          onChange={(e) => setAssunto(e.target.value)}
          className={campo}
        />
      </div>

      <div className="flex flex-col gap-1.5">
        <span className="flex items-end justify-between gap-3">
          <label htmlFor={ids.preheader} className="text-[13px] font-medium">
            Pré-cabeçalho
          </label>
          <span className="font-mono text-xs tabular-nums text-subtle">
            {preheader.length}/{ASSUNTO_MAX}
          </span>
        </span>
        <Input
          id={ids.preheader}
          value={preheader}
          maxLength={ASSUNTO_MAX}
          onChange={(e) => setPreheader(e.target.value)}
          className={campo}
        />
      </div>

      <fieldset className="flex flex-col gap-2">
        <legend className="pb-1.5 text-[13px] font-medium">Quando</legend>
        <div className="flex gap-4 text-sm">
          {[
            [true, "Agora"],
            [false, "Agendar"],
          ].map(([v, r]) => (
            <label key={String(v)} className="flex cursor-pointer items-center gap-2">
              <input
                type="radio"
                name="quando"
                checked={agora === v}
                onChange={() => setAgora(v as boolean)}
                className="size-4 accent-[hsl(var(--primary))]"
              />
              {r as string}
            </label>
          ))}
        </div>
        {!agora && (
          <div className="flex flex-col gap-1.5">
            <label htmlFor={ids.quando} className="text-[13px] text-muted-foreground">
              Data e hora <span className="font-mono text-xs">({timeZone})</span>
            </label>
            <input
              id={ids.quando}
              type="datetime-local"
              value={horario}
              onChange={(e) => setHorario(e.target.value)}
              className={cn(campo, "w-full border px-3 font-mono text-sm sm:w-auto")}
            />
          </div>
        )}
      </fieldset>

      {erroRevisar && <MensagemErro alerta>{erroRevisar}</MensagemErro>}
      <BotaoPrincipal
        type="button"
        className="self-end"
        disabled={!valido}
        carregando={conferindo}
        onClick={() => void revisar()}
      >
        Revisar
      </BotaoPrincipal>
    </CardWf>
  );
}

// Contagem ao vivo da audiência: os quatro grupos do banco e o total (a soma).
function Contagem({ consulta }: { consulta: ReturnType<typeof useEstimativa> }) {
  if (consulta.error) {
    return <MensagemErro alerta>{textoErro(consulta.error)}</MensagemErro>;
  }
  const e = consulta.data;
  if (!e) {
    return (
      <p role="status" aria-busy="true" className="text-[13px] text-muted-foreground">
        <span className="sr-only">Carregando a contagem</span>
        <span aria-hidden className="inline-block h-4 w-40 animate-pulse rounded bg-muted" />
      </p>
    );
  }
  const linhas: [string, number][] = [
    ["Vão receber", e.elegiveis],
    ["Sem consentimento", e.semConsentimento],
    ["Descadastrados ou bloqueados", e.bloqueados],
    ["A revisar", e.aRevisar],
    ["E-mail inválido", e.invalidos],
    ["Total", e.elegiveis + e.semConsentimento + e.bloqueados + e.aRevisar + e.invalidos],
  ];
  return (
    <div
      className="flex flex-col gap-2 rounded-lg bg-sunken px-3 py-2.5"
      role="status"
      aria-busy={consulta.isFetching || undefined}
    >
      <dl className="grid grid-cols-[minmax(0,1fr)_auto] gap-x-4 gap-y-1 text-[13px]">
        {linhas.map(([rotulo, valor]) => (
          <div key={rotulo} className="contents">
            <dt className={rotulo === "Total" ? "font-medium" : "text-muted-foreground"}>
              {rotulo}
            </dt>
            <dd className="text-right font-mono tabular-nums">{numero(valor)}</dd>
          </div>
        ))}
      </dl>
      {e.aRevisar > 0 && (
        <p className="text-[13px] text-muted-foreground">
          Contatos com e-mail a conferir em{" "}
          <Link to="/contacts" className={cn("font-medium underline underline-offset-2", foco)}>
            Contatos
          </Link>
          . Eles só recebem depois da revisão.
        </p>
      )}
      {e.invalidos > 0 && (
        <p className="text-[13px] text-muted-foreground">
          E-mails de teste ou de domínio reservado (como example.com) não recebem e-mail.
        </p>
      )}
    </div>
  );
}
