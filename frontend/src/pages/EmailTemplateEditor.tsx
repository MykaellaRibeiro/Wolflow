// Editor do modelo (03-FLUXO seção 9, B15 e B26a). Modelo salvo em HTML pronto: abas "Editar sem código" (padrão) e
// "Código" (?aba=codigo abre nela). Modelo em blocos (MJML, o que o Figma gera): só "Editar sem código", sem o editor
// visual nem a aba de MJML. Modelo novo: só o código. "Código": o campo recebe o HTML colado ou o arquivo .html (lido no
// navegador); a prévia vem da Edge (preview) 800 ms depois da última mudança, ao lado no desktop e abaixo no celular.
// Salvar traz as imagens para o workspace e limpa o que não é seguro: depois, o campo recebe o HTML salvo e a tela lista
// as imagens que ficaram de fora e o que saiu do e-mail. Agent e viewer veem só leitura, sem Salvar nem Enviar teste.
// Logo depois de importar do Figma (B26b), o aviso da importação fica em cima do "Editar sem código". O EditorVisual
// (MJML) fica no código, fora da tela.
import { useEffect, useId, useRef, useState, type ReactNode } from "react";
import { Link, useBlocker, useNavigate, useRouterState } from "@tanstack/react-router";
import { keepPreviousData, useQuery, useQueryClient } from "@tanstack/react-query";
import { AlertTriangle, ChevronLeft, FileUp, Loader2 } from "lucide-react";

import { Input } from "@/components/ui/input";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Textarea } from "@/components/ui/textarea";
import {
  Aviso,
  BotaoPrincipal,
  BotaoSecundario,
  CardWf,
  Esqueleto,
  EstadoErro,
  MensagemErro,
  SemPermissao,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { Segmentado } from "@/components/dashboard/Segmentado";
import { EdicaoSemCodigo } from "@/components/email-templates/EdicaoSemCodigo";
import { AvisoImportacao } from "@/components/email-templates/ImportarFigma";
import { Variaveis } from "@/components/email-templates/Variaveis";
import { registrarAntesDeTrocar } from "@/hooks/useFlowDraft";
import { ConfirmarApagarModelo } from "@/components/email-templates/ApagarModelo";
import { EnviarTeste } from "@/components/email-templates/EnviarTeste";
import { usePodeEditarTemplate, useTemplate } from "@/hooks/useTemplates";
import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  getEmailTemplate,
  messageFor,
  previewEmailTemplate,
  type EmailTemplate,
  type TemplateWarning,
} from "@/lib/api";

const SALVE_ANTES = "Salve o modelo antes de enviar o teste.";
const SAIR = "Há mudanças neste modelo que ainda não foram salvas. Sair mesmo assim?";
const LIMITE_KB = "O modelo pode ter até 256 KB.";
const SO_HTML = "Envie um arquivo .html.";
const RELEITURA_FALHOU = "Salvo, mas não deu para trazer a versão final. Recarregue a página.";
const PREVIA_MS = 800;
/** Limite do campo "Nome do modelo". */
const NOME_MAX = 120;
const LIMITE_BYTES = 256 * 1024;
const hora = (iso: string) =>
  new Intl.DateTimeFormat("pt-BR", { hour: "2-digit", minute: "2-digit" }).format(new Date(iso));
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));

// Avisos do último Salvar, pelo workspace e id: o modelo novo troca de URL (a página remonta) e a lista continua.
const avisosDoSalvar = new Map<string, TemplateWarning[]>();

/** Host e nome do arquivo, sem a query; imagem embutida vira "imagem embutida". */
// O endereço do aviso, curto e sem a query nem o fragmento (podem levar token): o mesmo no texto e no title.
function encurtar(src: string) {
  if (src.startsWith("data:")) return "imagem embutida";
  try {
    const u = new URL(src);
    const arquivo = u.pathname.split("/").filter(Boolean).pop();
    return arquivo ? `${u.host}/…/${arquivo}` : u.host;
  } catch {
    const semQuery = src.split(/[?#]/)[0] ?? "";
    return semQuery.length > 60 ? `${semQuery.slice(0, 57)}…` : semQuery;
  }
}

// aba (?aba=codigo) abre o modelo salvo em HTML pronto na aba "Código"; sem ela, em "Editar sem código".
export function EmailTemplateEditorPage({ id, aba }: { id: string; aba: "codigo" | undefined }) {
  const novo = id === "novo";
  const t = useTemplate(novo ? null : id);
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;

  let corpo;
  if (!workspaceId || t.loading) {
    corpo = (
      <div
        className="flex flex-col gap-4"
        role="status"
        aria-busy="true"
        aria-label="Carregando o modelo"
      >
        <Esqueleto className="h-[42px] w-72 rounded-lg" />
        <Esqueleto className="h-[560px] rounded-card" />
      </div>
    );
  } else if (t.error instanceof ApiError && t.error.code === "42501") {
    corpo = <SemPermissao texto={messageFor("42501")} />;
  } else if (t.error) {
    corpo = <EstadoErro texto={textoErro(t.error)} onTentar={t.retry} />;
  } else if (!novo && !t.data) {
    corpo = <EstadoErro texto={messageFor("P0002")} onTentar={t.retry} />;
  } else if (t.data?.kind === "blocks") {
    corpo = (
      <ModeloSemCodigo
        key={`${workspaceId}:${t.data.id}`}
        workspaceId={workspaceId}
        template={t.data}
        hook={t}
      />
    );
  } else if (t.data) {
    // Modelo salvo em HTML pronto: as duas abas. A do código fica montada ao trocar de aba (o que não foi salvo nela
    // continua lá). O workspace faz parte da identidade: trocar de workspace abre outro editor.
    corpo = (
      <Tabs
        key={`${workspaceId}:${t.data.id}`}
        defaultValue={aba === "codigo" ? "codigo" : "sem-codigo"}
        className="flex flex-col gap-4"
      >
        <TabsList className="self-start">
          <TabsTrigger value="sem-codigo">Editar sem código</TabsTrigger>
          <TabsTrigger value="codigo">Código</TabsTrigger>
        </TabsList>
        <TabsContent value="sem-codigo" className="mt-0">
          <ModeloSemCodigo workspaceId={workspaceId} template={t.data} hook={t} />
        </TabsContent>
        <TabsContent value="codigo" forceMount className="mt-0 data-[state=inactive]:hidden">
          <Editor workspaceId={workspaceId} template={t.data} hook={t} />
        </TabsContent>
      </Tabs>
    );
  } else {
    corpo = (
      <Editor key={`${workspaceId}:novo`} workspaceId={workspaceId} template={null} hook={t} />
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1280px] flex-col gap-4">
      <Link
        to="/email/templates"
        className={cn(
          "inline-flex items-center gap-1 self-start rounded-sm text-sm text-muted-foreground hover:text-foreground",
          foco,
        )}
      >
        <ChevronLeft className="size-4" strokeWidth={1.6} aria-hidden />
        Modelos
      </Link>
      {corpo}
    </div>
  );
}

const ALTURA_PREVIA = 600;

// Com largura, o e-mail é desenhado nela de verdade (600 ou 375 px) e, se a coluna for mais estreita, reduzido por
// escala para caber: o layout do e-mail não muda e nada rola na horizontal.
function Previa({ html, titulo, largura }: { html: string; titulo: string; largura?: number }) {
  const caixa = useRef<HTMLDivElement>(null);
  const [disponivel, setDisponivel] = useState<number | null>(null);
  useEffect(() => {
    const el = caixa.current;
    if (!el || !largura) return;
    const observador = new ResizeObserver(([e]) => setDisponivel(e?.contentRect.width ?? null));
    observador.observe(el);
    return () => observador.disconnect();
  }, [largura]);
  const escala = largura && disponivel ? Math.min(1, disponivel / largura) : 1;
  return (
    <CardWf className="h-[600px] overflow-hidden p-0">
      <div ref={caixa} className="h-full w-full">
        <iframe
          title={titulo}
          sandbox=""
          srcDoc={html}
          style={
            largura
              ? {
                  width: largura,
                  height: ALTURA_PREVIA / escala,
                  transform: escala < 1 ? `scale(${escala})` : undefined,
                  transformOrigin: "top left",
                }
              : undefined
          }
          className={cn(
            "block border-0 bg-white",
            largura ? (escala < 1 ? "" : "mx-auto") : "h-full w-full",
          )}
        />
      </div>
    </CardWf>
  );
}

// Largura da prévia no editor (email-1.md:50): o e-mail como chega no computador (600 px) e no celular (375 px).
const LARGURAS = [
  { valor: 600, rotulo: "Computador 600" },
  { valor: 375, rotulo: "Celular 375" },
];

function Rotulo({ htmlFor, children }: { htmlFor: string; children: ReactNode }) {
  return (
    <label htmlFor={htmlFor} className="text-[13px] font-medium">
      {children}
    </label>
  );
}

// "Editar sem código" (B26a): o nome e o "Enviar teste" em cima e a edição pela lista e pela prévia. É a tela do modelo
// em blocos (MJML) e a aba padrão do modelo salvo em HTML pronto.
function ModeloSemCodigo({
  workspaceId,
  template,
  hook,
}: {
  workspaceId: string;
  template: EmailTemplate;
  hook: ReturnType<typeof useTemplate>;
}) {
  const pode = usePodeEditarTemplate();
  const idNome = useId();
  const navigate = useNavigate();
  const [apagando, setApagando] = useState(false);
  const doHistorico = useRouterState({ select: (s) => s.location.state.importacao });
  // O aviso vale só para a chegada da importação: guardado aqui e tirado do histórico, não volta no F5.
  const [importacao] = useState(doHistorico);
  useEffect(() => {
    if (!doHistorico) return;
    void navigate({
      to: "/email/templates/$id",
      params: { id: template.id },
      search: true,
      replace: true,
      state: {},
    });
  }, [doHistorico, navigate, template.id]);
  return (
    <div className="flex flex-col gap-4">
      {importacao && <AvisoImportacao camadas={importacao.camadas} />}
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div className="flex min-w-0 flex-[1_1_280px] flex-col gap-1.5">
          <Rotulo htmlFor={idNome}>Nome do modelo</Rotulo>
          <Input id={idNome} value={template.name} readOnly className={campo} />
        </div>
        {pode && (
          <div className="flex flex-wrap items-center gap-2">
            {/* B29 (email-6.md): apagar o modelo salvo; depois, a lista com "Modelo apagado.". */}
            <BotaoSecundario type="button" onClick={() => setApagando(true)}>
              Apagar
            </BotaoSecundario>
            {/* B36: o teste vai para até 5 e-mails digitados (EnviarTeste). */}
            <EnviarTeste alvo={{ templateId: template.id }} />
          </div>
        )}
      </div>
      <EdicaoSemCodigo workspaceId={workspaceId} templateId={template.id} pode={pode} />
      {pode && (
        <ConfirmarApagarModelo
          id={template.id}
          nome={template.name}
          aberto={apagando}
          onAberto={setApagando}
          onApagado={() =>
            void navigate({ to: "/email/templates", state: { modeloApagado: true } })
          }
        />
      )}
    </div>
  );
}

// Recados bloco 26 (B34): os avisos do último Salvar que quem salvou precisa ver (a imagem que ficou de fora, a pesada e o
// e-mail sem link) numa faixa amarela acima do editor, sempre à vista até um Salvar sem aviso: uma linha por aviso, com
// o motivo do servidor como veio e, quando houver, o src curto (host/…/arquivo, sem a query que pode levar token;
// "imagem embutida n" como veio). Bloco 27 (B35): o fundo de fora tirado (outer_bg_removed) entra na mesma faixa, só o
// motivo.
const NA_FAIXA = new Set<TemplateWarning["type"]>([
  "image_skipped",
  "image_heavy",
  "no_links",
  "outer_bg_removed",
]);

function FaixaSalvar({ avisos }: { avisos: TemplateWarning[] }) {
  const lista = avisos.filter((a) => NA_FAIXA.has(a.type));
  if (lista.length === 0) return null;
  return (
    <div
      role="status"
      className="flex gap-2.5 rounded-xl border border-faixa-aviso-borda bg-faixa-aviso p-3.5 text-sm text-foreground"
    >
      <AlertTriangle
        className="mt-0.5 size-[18px] shrink-0 text-faixa-aviso-icone"
        strokeWidth={1.7}
        aria-hidden
      />
      <div className="flex min-w-0 flex-col gap-2">
        <p className="font-semibold">
          {lista.length === 1 ? "Salvo com 1 aviso" : `Salvo com ${lista.length} avisos`}
        </p>
        <ul className="flex flex-col gap-2" aria-label="Avisos do último salvar">
          {lista.map((a, i) => (
            <li key={i} className="flex flex-col gap-0.5 [overflow-wrap:anywhere]">
              <span>{"motivo" in a ? a.motivo : ""}</span>
              {"src" in a && a.src && (
                <span className="break-all font-mono text-xs" title={encurtar(a.src)}>
                  {encurtar(a.src)}
                </span>
              )}
            </li>
          ))}
        </ul>
      </div>
    </div>
  );
}

// Avisos do HTML pronto: da prévia (imagens que serão trazidas e o corte do Gmail) e do último Salvar (o que saiu e o
// corte do Gmail quando a prévia não tem o dela). As imagens de fora, as pesadas e o sem link ficam na FaixaSalvar.
function Avisos({ avisos }: { avisos: TemplateWarning[] }) {
  const ids = { trazidas: useId(), saiu: useId() };
  const trazidas = avisos.flatMap((a) => (a.type === "image_external" ? [a] : []));
  const saiu = avisos.flatMap((a) => (a.type === "removed" ? [a] : []));
  const gmail = avisos.find((a) => a.type === "gmail_clip");
  const temLista = trazidas.length > 0 || saiu.length > 0;
  if (!temLista && !gmail) return null;
  return (
    <>
      {gmail && (
        <Aviso tom="aviso" role="status">
          <p>
            O e-mail tem{" "}
            <span className="font-mono tabular-nums">{Math.round(gmail.bytes / 1024)}</span> KB: o
            Gmail corta mensagens acima de 102 KB e mostra só o começo.
          </p>
        </Aviso>
      )}
      {temLista && (
        <CardWf className="flex flex-col gap-5 p-5">
          {trazidas.length > 0 && (
            <section className="flex flex-col gap-2" aria-labelledby={ids.trazidas}>
              <h2 id={ids.trazidas} className="text-[15px] font-semibold">
                Imagens que serão trazidas ao salvar
              </h2>
              <ul className="flex flex-col gap-1.5" aria-labelledby={ids.trazidas}>
                {trazidas.map((a, i) => (
                  <li
                    key={i}
                    className="font-mono text-xs [overflow-wrap:anywhere]"
                    title={encurtar(a.url)}
                  >
                    {encurtar(a.url)}
                  </li>
                ))}
              </ul>
            </section>
          )}
          {saiu.length > 0 && (
            <section className="flex flex-col gap-2" aria-labelledby={ids.saiu}>
              <h2 id={ids.saiu} className="text-[15px] font-semibold">
                O que saiu do e-mail
              </h2>
              <ul className="flex flex-col gap-1.5" aria-labelledby={ids.saiu}>
                {saiu.map((a, i) => (
                  <li key={i} className="text-sm [overflow-wrap:anywhere]">
                    {`${a.item} (${a.count}x): ${a.motivo}`}
                  </li>
                ))}
              </ul>
            </section>
          )}
        </CardWf>
      )}
    </>
  );
}

function Editor({
  workspaceId,
  template,
  hook,
}: {
  workspaceId: string;
  template: EmailTemplate | null;
  hook: ReturnType<typeof useTemplate>;
}) {
  const pode = usePodeEditarTemplate();
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const ids = { nome: useId(), codigo: useId(), arquivo: useId() };
  const arquivoRef = useRef<HTMLInputElement>(null);
  const [nome, setNome] = useState(template?.name ?? "");
  const [codigo, setCodigo] = useState(template?.source ?? "");
  const [revisao, setRevisao] = useState<number | null>(template?.revision ?? null);
  const [sujo, setSujo] = useState(template === null);
  const [salvoEm, setSalvoEm] = useState<string | null>(template?.updated_at ?? null);
  const [erro, setErro] = useState<string | null>(null);
  // 409 ou releitura que falhou depois do save: o erro vem com o botão "Recarregar".
  const [recarregavel, setRecarregavel] = useState(false);
  const [avisos, setAvisos] = useState<TemplateWarning[]>(() =>
    template ? (avisosDoSalvar.get(`${workspaceId}:${template.id}`) ?? []) : [],
  );
  const [apagando, setApagando] = useState(false);
  // Mudança não salva: sair pede confirmação, como no editor de fluxo. Depois de salvar um template novo, a troca de
  // URL para o id não pergunta.
  const semPerguntar = useRef(false);
  useBlocker({
    shouldBlockFn: () => (semPerguntar.current ? false : !window.confirm(SAIR)),
    enableBeforeUnload: pode && sujo,
    disabled: !(pode && sujo),
  });
  // Trocar de workspace com mudança não salva pede confirmação, pelo mesmo seletor do editor de fluxo.
  const naoSalvo = useRef(false);
  naoSalvo.current = pode && sujo;
  useEffect(() => registrarAntesDeTrocar(() => Promise.resolve(!naoSalvo.current)), []);

  // Prévia: o código vai para a Edge 800 ms depois da última mudança (ao abrir, na hora). Agent e viewer veem o HTML
  // salvo, sem chamar a Edge.
  const [paraPrevia, setParaPrevia] = useState(codigo);
  useEffect(() => {
    if (codigo === paraPrevia) return;
    const t = window.setTimeout(() => setParaPrevia(codigo), PREVIA_MS);
    return () => window.clearTimeout(t);
  }, [codigo, paraPrevia]);
  const previa = useQuery({
    queryKey: ["template-previa", workspaceId, paraPrevia],
    queryFn: () => previewEmailTemplate(workspaceId, paraPrevia),
    enabled: pode && paraPrevia.trim() !== "",
    placeholderData: keepPreviousData,
    staleTime: Infinity,
    retry: false,
    refetchOnWindowFocus: false,
  });
  const atualizando = pode && codigo.trim() !== "" && (codigo !== paraPrevia || previa.isFetching);
  const [largura, setLargura] = useState(600);
  // Avisos na tela: os da prévia do que está no campo (image_external só vem dela) e os do último Salvar; o corte do
  // Gmail vem da prévia quando ela tem, senão do Salvar.
  const daPrevia = pode && codigo.trim() !== "" ? (previa.data?.warnings ?? []) : [];
  const gmailPrevia = daPrevia.find((a) => a.type === "gmail_clip");
  const naTela = [
    ...daPrevia,
    ...avisos.filter(
      (a) => a.type !== "image_external" && !(gmailPrevia && a.type === "gmail_clip"),
    ),
  ];

  // A edição sem código (a outra aba) salvou uma revisão nova: sem mudança aqui, o código vem da versão nova; com
  // mudança, fica o que está na tela (o Salvar mostra o 409 com "Recarregar").
  const revisaoDeFora = template?.revision ?? null;
  useEffect(() => {
    if (!template || revisaoDeFora === null || sujo || revisaoDeFora === revisao) return;
    setCodigo(template.source);
    setRevisao(template.revision);
    setSalvoEm(template.updated_at);
    // Só quando a revisão de fora muda.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [revisaoDeFora]);

  // Id do template depois do 1º salvar: um novo que mudou durante o Salvar continua nesta tela e não cria outro.
  const [idSalvo, setIdSalvo] = useState<string | null>(template?.id ?? null);
  // Nome e código como estão agora (lidos na hora): a resposta de um Salvar compara com o que foi enviado.
  const atual = useRef({ nome, codigo });
  atual.current = { nome, codigo };
  const conteudo = () => ({ name: atual.current.nome.trim(), source: atual.current.codigo });

  function mudarCodigo(novo: string) {
    setCodigo(novo);
    setSujo(true);
  }

  async function lerArquivo(arquivo: File | undefined) {
    setErro(null);
    setRecarregavel(false);
    if (!arquivo) return;
    const ehHtml = /\.html?$/i.test(arquivo.name) || arquivo.type === "text/html";
    if (!ehHtml) return setErro(SO_HTML);
    if (arquivo.size > LIMITE_BYTES) return setErro(LIMITE_KB);
    try {
      mudarCodigo(await arquivo.text());
    } catch {
      setErro(messageFor(null));
    }
  }

  async function salvar() {
    setErro(null);
    setRecarregavel(false);
    const enviado = conteudo();
    try {
      const r = await hook.salvar.mutateAsync({
        workspaceId,
        id: idSalvo,
        revision: revisao,
        kind: "html",
        ...enviado,
      });
      setIdSalvo(r.id);
      setRevisao(r.revision);
      setSalvoEm(new Date().toISOString());
      setAvisos(r.warnings);
      avisosDoSalvar.set(`${workspaceId}:${r.id}`, r.warnings);
      // O salvo é diferente do colado (as imagens viram endereços nossos e o que a limpeza tirou some): reler.
      const relido = await getEmailTemplate(workspaceId, r.id).catch(() => null);
      // Sem a releitura, a tela não tem a versão final: continua "Não salvo" até recarregar.
      if (!relido) {
        setErro(RELEITURA_FALHOU);
        setRecarregavel(true);
        return;
      }
      queryClient.setQueryData(["template", workspaceId, r.id], relido);
      // Mudou durante o Salvar: continua "Não salvo" com o que está na tela; o próximo Salvar leva isso.
      const agora = conteudo();
      if (agora.name !== enviado.name || agora.source !== enviado.source) return;
      setCodigo(relido.source);
      setSujo(false);
      if (!template) {
        semPerguntar.current = true;
        void navigate({
          to: "/email/templates/$id",
          params: { id: r.id },
          // Continua no código, onde estava.
          search: { aba: "codigo" },
          replace: true,
        });
      }
    } catch (err) {
      setErro(textoErro(err));
      setRecarregavel(err instanceof ApiError && err.code === "409");
    }
  }

  // 409 ou releitura que falhou: relê o modelo salvo e põe nome, código e revisão no editor. Modelo novo vai para o
  // endereço do id salvo.
  async function recarregar() {
    if (!idSalvo) return;
    setErro(null);
    setRecarregavel(false);
    try {
      const relido = await getEmailTemplate(workspaceId, idSalvo);
      if (!relido) return setErro(messageFor("P0002"));
      queryClient.setQueryData(["template", workspaceId, idSalvo], relido);
      setNome(relido.name);
      setCodigo(relido.source);
      setRevisao(relido.revision);
      setSalvoEm(relido.updated_at);
      setAvisos([]);
      setSujo(false);
      if (!template) {
        semPerguntar.current = true;
        void navigate({
          to: "/email/templates/$id",
          params: { id: idSalvo },
          search: { aba: "codigo" },
          replace: true,
        });
      }
    } catch (err) {
      setErro(textoErro(err));
    }
  }

  return (
    <div className="flex flex-col gap-4">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div className="flex min-w-0 flex-[1_1_280px] flex-col gap-1.5">
          <Rotulo htmlFor={ids.nome}>Nome do modelo</Rotulo>
          <Input
            id={ids.nome}
            value={nome}
            readOnly={!pode}
            maxLength={NOME_MAX}
            onChange={(e) => {
              setNome(e.target.value);
              setSujo(true);
            }}
            className={campo}
          />
        </div>
        {pode && (
          <div className="flex flex-wrap items-center gap-2">
            <span
              role="status"
              className={cn(
                "flex items-center gap-1.5 font-mono text-xs",
                sujo ? "text-flame-foreground" : "text-subtle",
              )}
            >
              <span className="size-1.5 rounded-full bg-current" aria-hidden />
              {hook.salvar.isPending
                ? "Salvando"
                : sujo || !salvoEm
                  ? "Não salvo"
                  : `Salvo às ${hora(salvoEm)}`}
            </span>
            {/* B36: o teste usa o SALVO; com mudança não salva (ou sem salvar), a janela só pede para salvar. */}
            <EnviarTeste
              alvo={idSalvo ? { templateId: idSalvo } : null}
              bloqueio={sujo || !idSalvo ? SALVE_ANTES : null}
            />
            {/* B29 (email-6.md): apagar o modelo salvo, ao lado de Salvar. */}
            {idSalvo && (
              <BotaoSecundario type="button" onClick={() => setApagando(true)}>
                Apagar
              </BotaoSecundario>
            )}
            {/* Salvar pode levar até uns 30 s quando há muitas imagens de fora; a tela continua editável. */}
            <BotaoPrincipal
              type="button"
              carregando={hook.salvar.isPending}
              textoCarregando="Trazendo as imagens…"
              disabled={!nome.trim() || !codigo.trim()}
              onClick={() => void salvar()}
            >
              Salvar
            </BotaoPrincipal>
          </div>
        )}
      </div>
      {erro && (
        <div className="flex flex-wrap items-center gap-3">
          <MensagemErro alerta>{erro}</MensagemErro>
          {recarregavel && idSalvo && (
            <BotaoSecundario type="button" onClick={() => void recarregar()}>
              Recarregar
            </BotaoSecundario>
          )}
        </div>
      )}
      <FaixaSalvar avisos={avisos} />

      <div className="grid gap-4 lg:grid-cols-2">
        <div className="flex min-w-0 flex-col gap-1.5">
          <div className="flex min-h-8 flex-wrap items-center justify-between gap-2">
            <Rotulo htmlFor={ids.codigo}>HTML do e-mail</Rotulo>
            {pode && (
              <>
                <input
                  ref={arquivoRef}
                  id={ids.arquivo}
                  type="file"
                  accept=".html,.htm,text/html"
                  className="sr-only"
                  tabIndex={-1}
                  aria-label="Arquivo .html"
                  onChange={(e) => {
                    void lerArquivo(e.target.files?.[0]);
                    e.target.value = "";
                  }}
                />
                <BotaoSecundario
                  type="button"
                  className="h-8 gap-1.5 px-3 text-[13px]"
                  onClick={() => arquivoRef.current?.click()}
                >
                  <FileUp className="size-4" strokeWidth={1.6} aria-hidden />
                  Enviar arquivo .html
                </BotaoSecundario>
              </>
            )}
          </div>
          <Textarea
            id={ids.codigo}
            value={codigo}
            readOnly={!pode}
            spellCheck={false}
            placeholder={pode ? "Cole aqui o HTML do e-mail." : undefined}
            onChange={(e) => mudarCodigo(e.target.value)}
            className="h-[420px] resize-y rounded-lg bg-sunken font-mono text-xs lg:h-[600px]"
          />
        </div>

        <div className="flex min-w-0 flex-col gap-1.5">
          <div className="flex min-h-8 flex-wrap items-center justify-between gap-2">
            <div className="flex items-center gap-3">
              <h2 className="text-[13px] font-medium">Prévia</h2>
              {atualizando && (
                <span role="status" className="flex items-center gap-1.5 text-xs text-subtle">
                  <Loader2 className="size-3.5 animate-spin" aria-hidden />
                  Atualizando a prévia…
                </span>
              )}
            </div>
            <Segmentado
              rotulo="Largura da prévia"
              opcoes={LARGURAS}
              valor={largura}
              onValor={setLargura}
            />
          </div>
          {!pode ? (
            <Previa html={template?.html ?? ""} titulo="Prévia do modelo" largura={largura} />
          ) : codigo.trim() === "" ? (
            <CardWf className="grid h-[600px] place-items-center p-6 text-center text-sm text-muted-foreground">
              Cole o HTML ou envie o arquivo .html para ver a prévia aqui.
            </CardWf>
          ) : previa.error && !previa.isFetching ? (
            <CardWf className="grid h-[600px] place-items-center p-6">
              <MensagemErro>{textoErro(previa.error)}</MensagemErro>
            </CardWf>
          ) : previa.data ? (
            <Previa html={previa.data.html} titulo="Prévia do modelo" largura={largura} />
          ) : (
            <Esqueleto className="h-[600px] rounded-card" />
          )}
        </div>
      </div>

      <Avisos avisos={naTela} />

      <CardWf className="p-4">
        <Variaveis />
      </CardWf>

      {pode && idSalvo && (
        <ConfirmarApagarModelo
          id={idSalvo}
          nome={template?.name ?? nome}
          aberto={apagando}
          onAberto={setApagando}
          onApagado={() => {
            // Apagado: sair não pergunta pela mudança não salva.
            semPerguntar.current = true;
            void navigate({ to: "/email/templates", state: { modeloApagado: true } });
          }}
        />
      )}
    </div>
  );
}
