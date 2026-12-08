// Cartão "UTM" da campanha (B16 + B16b, Manywolf docs/recados-front.md:352-362; utm-1.md:52-62): a UTM em vigor, a
// prévia (utm_preview com o id da campanha, já com o utm_id) e a troca (campaign_utm_set). Vazio = padrão do workspace,
// que aparece no campo como "Padrão: <valor>" (utm_settings_get). Admin e editor salvam; agent e viewer só leem. A
// campanha que não muda mais (e-mail agendado, campanha terminada) mostra um resumo em texto, sem campos. Três usos:
// - CartaoUtmCampanha: campanha já salva (editor do WhatsApp e detalhe do e-mail). No editor, a troca editada e não salva
//   fica registrada em `utmPendente` para o Agendar salvar antes de agendar;
// - CartaoUtmRascunho: nova campanha de e-mail, antes de existir (a troca vai no Confirmar, entre salvar e agendar);
// - CartaoUtmEmail: o detalhe do e-mail. Rascunho: o link no HTML do modelo (a lista de modelos). Campanha agendada ou
//   enviada (B29, email-6.md PASSO 3): o link no HTML do que saiu (email_campaign_content), que vale mesmo com o modelo
//   apagado; sem HTML (erro ou P0002), o cartão fica como sem link, com a frase do erro embaixo.
import { useEffect, useId, useRef, useState, type MutableRefObject, type ReactNode } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";

import { Input } from "@/components/ui/input";
import { Switch } from "@/components/ui/switch";
import { PreviaLink } from "@/components/utm/PreviaLink";
import {
  CAMPOS_TEXTO,
  ERRO_VALOR,
  LINK_EXEMPLO,
  NOTA_UTM_ID,
  camposDe,
  errosDe,
  mesmaTroca,
  primeiroLinkHtml,
  trocaDe,
  type CamposTroca,
} from "@/components/utm/regras";
import {
  BotaoSecundario,
  CardWf,
  Esqueleto,
  Etiqueta,
  MensagemErro,
  campo,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useTemplates } from "@/hooks/useTemplates";
import {
  usePodeMudarUtmCampanha,
  usePreviaUtm,
  useSalvarUtmCampanha,
  useUtmCampanha,
  useUtmSettings,
} from "@/hooks/useUtm";
import {
  ApiError,
  campaignUtmSet,
  getEmailCampaignContent,
  messageFor,
  type KindUtmCampanha,
  type UtmCanal,
  type UtmTroca,
} from "@/lib/api";

type Campo = (typeof CAMPOS_TEXTO)[number];
const ROTULOS: Record<Campo, string> = {
  source: "utm_source",
  medium: "utm_medium",
  campaign: "utm_campaign",
  content: "utm_content",
};
const SALVAR_FALHOU = "Não foi possível concluir agora. Tente de novo em instantes.";
const textoErro = (e: unknown) => (e instanceof ApiError ? e.message : SALVAR_FALHOU);
/** Salva a troca editada e não salva; rejeita com o erro (o Agendar para e mostra). */
export type SalvarUtmPendente = () => Promise<void>;

/** O que vale quando o campo fica vazio: source e medium do padrão do canal; campaign e content, a regra do servidor. */
function padroes(canal: UtmCanal | undefined): Record<Campo, string> {
  return {
    source: canal ? canal.source : "workspace",
    medium: canal ? canal.medium : "workspace",
    campaign: "nome da campanha",
    content: "link-1, link-2...",
  };
}

// Sozinho, o cartão tem moldura própria (detalhe do e-mail). Embutido (editor da campanha do WhatsApp e revisão do
// e-mail), vira uma seção do cartão que já existe: divisor, título no nível dos outros rótulos e conteúdo, sem cartão
// dentro de cartão.
function Moldura({
  children,
  id,
  ajuda,
  embutido = false,
  aviso,
}: {
  children: ReactNode;
  id: string;
  ajuda?: string | undefined;
  embutido?: boolean;
  aviso?: ReactNode;
}) {
  const secao = (
    <section
      aria-labelledby={id}
      className={cn("flex flex-col gap-4", embutido && "border-t pt-4")}
    >
      <div className="flex flex-col gap-1">
        <span className="flex flex-wrap items-center gap-2">
          <h2
            id={id}
            className={embutido ? "text-[13px] font-medium" : "text-[15px] font-semibold"}
          >
            UTM
          </h2>
          {aviso}
        </span>
        {ajuda && <p className="text-xs text-subtle">{ajuda}</p>}
      </div>
      {children}
    </section>
  );
  return embutido ? secao : <CardWf className="p-5">{secao}</CardWf>;
}

/** Interruptor e os 4 campos da troca; vazio mostra o padrão ("Padrão: whatsapp"). */
function CamposUtm({
  valor,
  onValor,
  leitura,
  tentou,
  padrao,
}: {
  valor: CamposTroca;
  onValor: (v: CamposTroca) => void;
  leitura: boolean;
  tentou: boolean;
  padrao: Record<Campo, string>;
}) {
  const id = useId();
  const erros = errosDe(valor);
  return (
    <div className="flex flex-col gap-4">
      <div className="flex items-center gap-3">
        <Switch
          id={`${id}-ligada`}
          checked={valor.enabled}
          disabled={leitura}
          onCheckedChange={(v) => onValor({ ...valor, enabled: v })}
        />
        <label htmlFor={`${id}-ligada`} className="text-sm font-medium">
          UTM nesta campanha
        </label>
      </div>
      <div className="grid gap-3 sm:grid-cols-2">
        {CAMPOS_TEXTO.map((k) => {
          const erro = erros[k];
          const mostra = erro && (tentou || valor[k].length > 0) ? erro : null;
          return (
            <div key={k} className="flex flex-col gap-1.5">
              <label htmlFor={`${id}-${k}`} className="font-mono text-xs text-muted-foreground">
                {ROTULOS[k]}
              </label>
              <Input
                id={`${id}-${k}`}
                value={valor[k]}
                readOnly={leitura}
                disabled={!valor.enabled && !leitura}
                placeholder={`Padrão: ${padrao[k]}`}
                onChange={(e) => onValor({ ...valor, [k]: e.target.value })}
                aria-invalid={mostra ? true : undefined}
                aria-describedby={mostra ? `${id}-${k}-erro` : undefined}
                className={cn(campo, "h-10 font-mono text-sm")}
              />
              {mostra && <MensagemErro id={`${id}-${k}-erro`}>{mostra}</MensagemErro>}
            </div>
          );
        })}
      </div>
    </div>
  );
}

/** Só leitura: o que vale, em texto (o valor e se é o padrão ou ajustado). campaign e content só quando ajustados. */
function ResumoUtm({
  salva,
  padrao,
  carregandoPadrao,
}: {
  salva: UtmTroca | null;
  padrao: Record<Campo, string>;
  carregandoPadrao: boolean;
}) {
  if (salva?.enabled === false) {
    return <p className="text-sm">UTM desligada nesta campanha: os links saem como estão.</p>;
  }
  const linhas = CAMPOS_TEXTO.filter((k) => k === "source" || k === "medium" || salva?.[k]);
  return (
    <dl className="grid gap-x-6 gap-y-2 text-sm sm:grid-cols-[140px_minmax(0,1fr)]">
      {linhas.map((k) => {
        const ajustado = salva?.[k];
        return (
          <div key={k} className="contents">
            <dt className="font-mono text-xs leading-6 text-muted-foreground">{ROTULOS[k]}</dt>
            <dd className="flex min-w-0 flex-wrap items-center gap-2">
              {ajustado ? (
                <span className="font-mono [overflow-wrap:anywhere]">{ajustado}</span>
              ) : carregandoPadrao ? (
                <Esqueleto className="h-4 w-24" />
              ) : (
                <span className="font-mono [overflow-wrap:anywhere]">{padrao[k]}</span>
              )}
              <span className="text-xs text-subtle">
                {ajustado ? "ajustado nesta campanha" : "padrão do workspace"}
              </span>
            </dd>
          </div>
        );
      })}
    </dl>
  );
}

/** Campanha já salva: lê a troca da coluna utm, mostra a prévia com o utm_id e salva pela campaign_utm_set. */
export function CartaoUtmCampanha({
  kind,
  id,
  link,
  somenteLeitura = false,
  ajuda,
  embutido = false,
  utmPendente,
}: {
  kind: KindUtmCampanha;
  id: string;
  /** O primeiro link https da mensagem; null usa o link de exemplo. */
  link: string | null;
  /** A campanha não muda mais (e-mail agendado, campanha terminada): resumo em texto, sem campos. */
  somenteLeitura?: boolean;
  ajuda?: string;
  /** Seção dentro de um cartão que já existe, sem moldura própria. */
  embutido?: boolean;
  /** Recebe a função que salva a troca editada e não salva (null sem pendência), para o Agendar chamar antes. */
  utmPendente?: MutableRefObject<SalvarUtmPendente | null>;
}) {
  const titulo = useId();
  const queryClient = useQueryClient();
  const pode = usePodeMudarUtmCampanha();
  const troca = useUtmCampanha(kind, id);
  const settings = useUtmSettings();
  const salvar = useSalvarUtmCampanha(kind, id);
  const salva = troca.data ?? null;
  const previa = usePreviaUtm(kind, id, link ?? LINK_EXEMPLO, JSON.stringify(salva));
  const [editado, setEditado] = useState<CamposTroca | null>(null);
  const [tentou, setTentou] = useState(false);
  const leitura = somenteLeitura || !pode;
  const canal = settings.data?.[kind === "email_campaign" ? "email" : "whatsapp"];
  const valor = editado ?? camposDe(salva);
  // As duas trocas pelo mesmo critério (sem o que é igual ao padrão): só a diferença real conta como não salva.
  const nova = trocaDe(valor, canal);
  const mudou = !leitura && troca.isSuccess && !mesmaTroca(nova, trocaDe(camposDe(salva), canal));
  const invalido = Object.keys(errosDe(valor)).length > 0;
  const padrao = padroes(canal);

  // A pendência fica disponível para o Agendar com os valores mais novos da tela.
  const atual = useRef({ nova, invalido });
  atual.current = { nova, invalido };
  useEffect(() => {
    if (!utmPendente) return;
    utmPendente.current = mudou
      ? async () => {
          if (atual.current.invalido) {
            setTentou(true);
            throw new ApiError("22023", ERRO_VALOR);
          }
          const salvo = await campaignUtmSet(kind, id, atual.current.nova);
          queryClient.setQueryData(["utm-campanha", kind, id], salvo);
          void queryClient.invalidateQueries({ queryKey: ["utm-preview"] });
          setEditado(null);
        }
      : null;
    return () => {
      utmPendente.current = null;
    };
  }, [mudou, utmPendente, kind, id, queryClient]);

  if (troca.isPending) {
    return (
      <Moldura id={titulo} embutido={embutido}>
        <div role="status" aria-label="Carregando a UTM" className="flex flex-col gap-2">
          <Esqueleto className="h-6 w-40" />
          <Esqueleto className="h-[84px] rounded-lg" />
        </div>
      </Moldura>
    );
  }
  if (troca.error) {
    return (
      <Moldura id={titulo} embutido={embutido}>
        <div className="flex flex-col items-start gap-2">
          <MensagemErro alerta>{textoErro(troca.error)}</MensagemErro>
          <BotaoSecundario
            type="button"
            className="h-8 px-3 text-[13px]"
            onClick={() => void troca.refetch()}
          >
            Tentar de novo
          </BotaoSecundario>
        </div>
      </Moldura>
    );
  }

  function enviar(utm: UtmTroca | null) {
    salvar.mutate(utm, { onSuccess: () => setEditado(null) });
  }

  return (
    <Moldura
      id={titulo}
      ajuda={ajuda}
      embutido={embutido}
      aviso={mudou && <Etiqueta tom="aviso">UTM não salva</Etiqueta>}
    >
      {somenteLeitura ? (
        <ResumoUtm salva={salva} padrao={padrao} carregandoPadrao={settings.isPending} />
      ) : (
        <CamposUtm
          valor={valor}
          onValor={setEditado}
          leitura={leitura}
          tentou={tentou}
          padrao={padrao}
        />
      )}
      <PreviaLink
        link={previa.data}
        carregando={previa.isPending}
        erro={previa.error}
        exemplo={link === null}
        nota={NOTA_UTM_ID}
      />
      {salvar.error && <MensagemErro alerta>{textoErro(salvar.error)}</MensagemErro>}
      {!leitura && (
        <div className="flex flex-wrap gap-2">
          <BotaoSecundario
            type="button"
            className="h-9 px-3 text-[13px]"
            carregando={salvar.isPending && salvar.variables !== null}
            disabled={!mudou || (salvar.isPending && salvar.variables === null)}
            onClick={() => {
              setTentou(true);
              if (invalido) return;
              enviar(nova);
            }}
          >
            Salvar UTM
          </BotaoSecundario>
          {salva !== null && (
            <BotaoSecundario
              type="button"
              className="h-9 px-3 text-[13px] text-muted-foreground"
              carregando={salvar.isPending && salvar.variables === null}
              disabled={salvar.isPending && salvar.variables !== null}
              onClick={() => enviar(null)}
            >
              Voltar ao padrão do workspace
            </BotaoSecundario>
          )}
        </div>
      )}
      {leitura && !somenteLeitura && (
        <p className="text-xs text-subtle">Só admin e editor mudam a UTM da campanha.</p>
      )}
    </Moldura>
  );
}

/** Nova campanha de e-mail: a prévia do padrão do canal e a troca guardada aqui até o Confirmar. */
export function CartaoUtmRascunho({
  link,
  valor,
  salva,
  onValor,
  tentou,
  embutido = false,
}: {
  link: string | null;
  valor: CamposTroca;
  /** A troca já gravada na campanha (null = o padrão do workspace, ou campanha ainda não salva). */
  salva: UtmTroca | null;
  onValor: (v: CamposTroca) => void;
  tentou: boolean;
  /** Seção dentro de um cartão que já existe, sem moldura própria. */
  embutido?: boolean;
}) {
  const titulo = useId();
  const pode = usePodeMudarUtmCampanha();
  const settings = useUtmSettings();
  const previa = usePreviaUtm("email", null, link ?? LINK_EXEMPLO, "");
  // Ainda não salvo: a troca difere do que já está gravado na campanha (antes do 1º Confirmar, do padrão) e só vai
  // para a campanha no Confirmar. Depois de gravada (um Confirmar que parou no agendar), o aviso some.
  const canal = settings.data?.email;
  const pendente = pode && !mesmaTroca(trocaDe(valor, canal), trocaDe(camposDe(salva), canal));
  return (
    <Moldura
      id={titulo}
      embutido={embutido}
      ajuda="A troca vale só para esta campanha e fica salva no Confirmar. Depois de agendada, a UTM não muda mais."
      aviso={pendente && <Etiqueta tom="aviso">UTM não salva</Etiqueta>}
    >
      <CamposUtm
        valor={valor}
        onValor={onValor}
        leitura={!pode}
        tentou={tentou}
        padrao={padroes(settings.data?.email)}
      />
      <PreviaLink
        link={previa.data}
        carregando={previa.isPending}
        erro={previa.error}
        exemplo={link === null}
        nota="A prévia mostra o padrão do workspace. O utm_id da campanha entra quando ela for salva."
      />
    </Moldura>
  );
}

/** Detalhe da campanha de e-mail: só leitura, com o primeiro link do HTML do modelo. */
export function CartaoUtmEmail({
  id,
  templateId,
  status,
}: {
  id: string;
  templateId: string | null;
  status: string;
}) {
  const enviada = status !== "draft";
  const templates = useTemplates();
  const conteudo = useQuery({
    queryKey: ["campanha-email-conteudo", id],
    queryFn: () => getEmailCampaignContent(id),
    enabled: enviada,
    retry: false,
    staleTime: Infinity,
  });
  if (enviada) {
    if (conteudo.isPending) {
      return (
        <CardWf className="p-5" role="status" aria-label="Carregando a UTM">
          <Esqueleto className="h-[120px] rounded-lg" />
        </CardWf>
      );
    }
    return (
      <div className="flex flex-col gap-2">
        <CartaoUtmCampanha
          kind="email_campaign"
          id={id}
          link={primeiroLinkHtml(conteudo.data?.html ?? null)}
          somenteLeitura
          ajuda="Depois de agendada, a UTM da campanha fica congelada."
        />
        {conteudo.error && (
          <MensagemErro>
            {conteudo.error instanceof ApiError ? conteudo.error.message : messageFor(null)}
          </MensagemErro>
        )}
      </div>
    );
  }
  if (templates.loading) {
    return (
      <CardWf className="p-5" role="status" aria-label="Carregando a UTM">
        <Esqueleto className="h-[120px] rounded-lg" />
      </CardWf>
    );
  }
  if (templates.error) {
    return (
      <CardWf className="flex flex-col items-start gap-2 p-5">
        <MensagemErro alerta>
          {templates.error instanceof ApiError ? templates.error.message : messageFor(null)}
        </MensagemErro>
        <BotaoSecundario type="button" className="h-8 px-3 text-[13px]" onClick={templates.retry}>
          Tentar de novo
        </BotaoSecundario>
      </CardWf>
    );
  }
  // Rascunho: como no formulário (a chave e os campos; admin e editor salvam aqui ou no Continuar editando).
  const html = templates.items.find((t) => t.id === templateId)?.html ?? null;
  return (
    <CartaoUtmCampanha
      kind="email_campaign"
      id={id}
      link={primeiroLinkHtml(html)}
      ajuda="A troca vale só para esta campanha."
    />
  );
}
