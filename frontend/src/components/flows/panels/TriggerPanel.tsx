// Painel do gatilho (F2.4, PainelGatilho do EditorFluxo.tsx). Campos do contrato: kind, ig_account_id,
// media_id (só em ig_comment; o id do Instagram vindo do ig_list_media), post_mode e armed_from (B3.14),
// keywords e match_mode. No próximo post, com o fluxo ativo, mostra o estado do gatilho publicado.
// "Responder o comentário" edita o bloco public_reply ligado logo depois do gatilho: ligar cria o bloco,
// desligar tira e religa o gatilho ao que vinha depois (o contrato não tem resposta pública no gatilho).
import { useContext, useEffect, useId, useRef, useState, type KeyboardEvent } from "react";
import { Link } from "@tanstack/react-router";
import { ExternalLink, ImageOff, X } from "lucide-react";

import { BotaoSecundario, CardWf, Esqueleto, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useIgAccounts } from "@/hooks/useIgAccounts";
import { useFlowTrigger } from "@/hooks/useFlowTrigger";
import { useIgMedia } from "@/hooks/useIgMedia";
import { ApiError, type BoundMedia, type FlowTriggerState, type IgMedia } from "@/lib/api";
import { linkInstagram } from "@/lib/links";
import { Input } from "@/components/ui/input";
import { Switch } from "@/components/ui/switch";
import {
  dataHora,
  desligarResposta,
  ligarResposta,
  postModeOf,
  respostaDoGatilho,
  type NodeData,
  type PostMode,
} from "../flowGraph";
import { Campo, Nota, Segmentado } from "./PanelBase";
import { Variacoes } from "./PublicReplyPanel";
import {
  chavePalavra,
  FluxoAtualContext,
  limpar,
  lista,
  navegarSetas,
  tamanho,
  type PanelProps,
} from "./painel";

const MAX_PALAVRAS = 20;
const MAX_LETRAS = 50;
const data = (iso: string) =>
  new Intl.DateTimeFormat("pt-BR", { day: "2-digit", month: "2-digit", year: "2-digit" }).format(
    new Date(iso),
  );
const dois = (n: number) => String(n).padStart(2, "0");

/** ISO com fuso -> valor do datetime-local (fuso do navegador). */
function isoParaLocal(iso: unknown): string {
  if (typeof iso !== "string") return "";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  return `${d.getFullYear()}-${dois(d.getMonth() + 1)}-${dois(d.getDate())}T${dois(d.getHours())}:${dois(d.getMinutes())}`;
}

/** Valor do datetime-local -> ISO com o fuso do navegador naquela data ("2026-10-08T18:00:00-03:00"). */
function localParaIso(local: string): string {
  const base = local.length === 16 ? `${local}:00` : local.slice(0, 19);
  const minutos = -new Date(base).getTimezoneOffset();
  const sinal = minutos < 0 ? "-" : "+";
  const abs = Math.abs(minutos);
  return `${base}${sinal}${dois(Math.floor(abs / 60))}:${dois(abs % 60)}`;
}

export function TriggerPanel({
  node,
  nodes,
  edges,
  readOnly,
  onChange,
  onChangeNode,
  onGraph,
}: PanelProps) {
  const d = node.data;
  // Resposta no comentário: o bloco public_reply logo depois do gatilho (o contrato não a tem no gatilho).
  const resposta = respostaDoGatilho({ nodes, edges });
  const direct = d["kind"] === "ig_dm_keyword";
  const contaId = typeof d["ig_account_id"] === "string" ? d["ig_account_id"] : "";
  const mediaId = typeof d["media_id"] === "string" ? d["media_id"] : null;
  const modo =
    d["match_mode"] === "exact" || d["match_mode"] === "any" ? d["match_mode"] : "contains";
  const palavras = lista(d["keywords"]).filter((k): k is string => typeof k === "string");
  const modoPost = postModeOf(d);
  const especifico = modoPost === "specific";
  // Gatilho de comentário grava post_mode sempre explícito (fluxo antigo sem ele é lido pelo media_id).
  // O de DM não escolhe post: sem post_mode, media_id e armed_from.
  const set = (patch: Record<string, unknown>) => {
    const prox: NodeData = { ...d, ...patch };
    if (prox["kind"] === "ig_dm_keyword") {
      prox["post_mode"] = undefined;
      prox["media_id"] = undefined;
      prox["armed_from"] = undefined;
    } else {
      prox["post_mode"] = postModeOf(prox);
    }
    onChange(limpar(prox));
  };

  const { accounts, loading, error, reload } = useIgAccounts();

  // Com uma conta só no workspace, ela já vem escolhida.
  const unica = accounts.length === 1 ? accounts[0]!.id : null;
  // Os posts só são pedidos (ig_list_media) para uma conta que é deste workspace.
  const contaValida = accounts.some((a) => a.id === contaId);
  useEffect(() => {
    if (unica && !contaId && !readOnly) set({ ig_account_id: unica });
    // set muda a cada render; a escolha automática depende só da conta única e do valor atual.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [unica, contaId, readOnly]);

  const escolherConta = (id: string) => {
    if (readOnly || id === contaId) return;
    // O post é da conta: trocar de conta tira o post escolhido e volta para "Qualquer post".
    set({ ig_account_id: id, media_id: undefined, ...(especifico ? { post_mode: "any" } : {}) });
  };

  return (
    <div className="flex flex-col gap-5">
      <Campo
        rotulo="Conta do Instagram"
        erro={
          !loading && !error && accounts.length > 0 && !contaId
            ? "Escolha a conta do gatilho."
            : null
        }
      >
        {(erroId) =>
          loading ? (
            <Esqueleto className="h-[42px] rounded-lg" />
          ) : error ? (
            <div className="flex flex-col items-start gap-2">
              <MensagemErro>Não foi possível carregar as contas.</MensagemErro>
              <BotaoSecundario className="h-8 px-3 text-[13px]" onClick={reload}>
                Tentar de novo
              </BotaoSecundario>
            </div>
          ) : accounts.length === 0 ? (
            <p className="text-[13px]">
              Conecte uma conta do Instagram em{" "}
              <Link
                to="/settings/channels"
                className={cn(
                  "rounded-sm font-medium text-primary underline underline-offset-4",
                  foco,
                )}
              >
                Canais
              </Link>{" "}
              para usar este gatilho.
            </p>
          ) : (
            <div
              role="radiogroup"
              aria-label="Conta do Instagram"
              aria-describedby={erroId}
              onKeyDown={(e) => navegarSetas(e, true)}
              className="flex flex-col gap-1.5"
            >
              {accounts.map((a, i) => {
                const escolhida = contaId === a.id;
                const nome = a.username ? `@${a.username}` : (a.name ?? "Conta sem nome");
                return (
                  <button
                    key={a.id}
                    type="button"
                    role="radio"
                    data-item
                    aria-checked={escolhida}
                    aria-disabled={readOnly || undefined}
                    tabIndex={escolhida || (!contaId && i === 0) ? 0 : -1}
                    onClick={() => escolherConta(a.id)}
                    className={cn(
                      "flex h-[42px] items-center gap-2.5 rounded-lg border bg-card px-3 text-left aria-disabled:cursor-default",
                      escolhida ? "border-primary ring-1 ring-primary" : "border-input",
                      foco,
                    )}
                  >
                    <span className="grid size-6 shrink-0 place-items-center rounded-full bg-primary text-[10px] font-bold text-primary-foreground">
                      {(a.username ?? a.name ?? "IG").slice(0, 2).toUpperCase()}
                    </span>
                    <span className="flex-1 truncate text-sm">{nome}</span>
                    {a.status !== "connected" && (
                      <span className="text-xs text-flame-foreground">Reconecte em Canais</span>
                    )}
                  </button>
                );
              })}
            </div>
          )
        }
      </Campo>

      <Campo rotulo="Onde o fluxo começa">
        <Segmentado
          rotulo="Onde o fluxo começa"
          disabled={readOnly}
          opcoes={[
            ["ig_comment", "Comentário"],
            ["ig_dm_keyword", "Direct"],
          ]}
          valor={direct ? "ig_dm_keyword" : "ig_comment"}
          onChange={(k) => set({ kind: k })}
        />
      </Campo>

      {!direct && (
        <Campo
          rotulo="Em qual post"
          erro={
            especifico && !mediaId && contaId
              ? 'Escolha um post, ou volte para "Qualquer post".'
              : null
          }
        >
          {/* Trocar de modo tira o que não vale mais: media_id fora de specific, armed_from fora de next. */}
          <Segmentado<PostMode>
            rotulo="Em qual post"
            disabled={readOnly}
            opcoes={[
              ["next", "No próximo post"],
              ["specific", "Post específico"],
              ["any", "Qualquer post"],
            ]}
            valor={modoPost}
            onChange={(v) =>
              set({
                post_mode: v,
                media_id: v === "specific" ? d["media_id"] : undefined,
                armed_from: v === "next" ? d["armed_from"] : undefined,
              })
            }
          />
          {modoPost === "next" && (
            <>
              <ProximoPost
                armedFrom={d["armed_from"]}
                readOnly={readOnly}
                onMudar={(iso) => set({ armed_from: iso })}
              />
              <EstadoGatilho rascunho={d} />
            </>
          )}
          {modoPost === "any" && (
            <Nota>
              Atenção: a palavra-chave vale para todos os posts desta conta. Se outro post usar a
              mesma palavra, este fluxo também responde.
            </Nota>
          )}
          {especifico &&
            (contaValida ? (
              <EscolhaPost
                contaId={contaId}
                escolhido={mediaId}
                readOnly={readOnly}
                onEscolher={(m) => set({ media_id: m })}
              />
            ) : (
              <span className="text-xs text-subtle">
                {contaId && !loading && !error
                  ? "Escolha uma conta deste workspace para ver os posts."
                  : "Escolha a conta para ver os posts."}
              </span>
            ))}
        </Campo>
      )}

      <Campo rotulo="Palavras-chave">
        <button
          type="button"
          role="checkbox"
          aria-checked={modo === "any"}
          aria-disabled={readOnly || undefined}
          onClick={() =>
            !readOnly &&
            set({
              match_mode: modo === "any" ? "contains" : "any",
              keywords: modo === "any" ? palavras : [],
            })
          }
          className={cn(
            "flex min-h-[38px] items-center gap-2.5 rounded-lg px-3 py-1.5 text-left text-[13px] font-medium hover:bg-lavender aria-disabled:cursor-default",
            modo === "any" && "bg-lavender",
            foco,
          )}
        >
          <span
            className={cn(
              "size-4 shrink-0 rounded-[5px] border-[1.5px]",
              modo === "any" ? "border-primary bg-primary" : "border-input",
            )}
          />
          {direct ? "Qualquer mensagem no direct" : "Qualquer comentário"} começa o fluxo
        </button>
        {modo !== "any" && (
          <>
            <Palavras
              palavras={palavras}
              readOnly={readOnly}
              onChange={(k) => set({ keywords: k })}
            />
            <Segmentado
              rotulo="Modo de comparação"
              disabled={readOnly}
              opcoes={[
                ["contains", "Contém a palavra"],
                ["exact", direct ? "Mensagem exata" : "Comentário exato"],
              ]}
              valor={modo}
              onChange={(m) => set({ match_mode: m })}
            />
          </>
        )}
      </Campo>

      {!direct && (
        <Campo
          rotulo="Responder o comentário"
          ajuda="Responde em público no próprio comentário, antes de seguir o fluxo."
          extra={
            <Switch
              aria-label="Responder o comentário"
              checked={Boolean(resposta)}
              disabled={readOnly}
              onCheckedChange={(ligar) =>
                onGraph(
                  ligar ? ligarResposta({ nodes, edges }) : desligarResposta({ nodes, edges }),
                )
              }
            />
          }
        >
          {resposta && (
            <Variacoes
              data={resposta.data}
              readOnly={readOnly}
              onChange={(v) => onChangeNode(resposta.id, v)}
            />
          )}
        </Campo>
      )}
    </div>
  );
}

function Palavras({
  palavras,
  readOnly,
  onChange,
}: {
  palavras: string[];
  readOnly: boolean;
  onChange: (k: string[]) => void;
}) {
  const [rascunho, setRascunho] = useState("");
  const [erro, setErro] = useState<string | null>(null);
  // Fechar o painel (Esc, fechar ou outro bloco) com palavra em digitação: ela entra, como no blur.
  const aoSair = useRef<() => void>(() => {});
  useEffect(() => {
    aoSair.current = () => {
      if (rascunho.trim()) adicionar([rascunho]);
    };
  });
  useEffect(() => () => aoSair.current(), []);

  // Enter, vírgula ou sair do campo adiciona; sem repetir (ignora caixa e acento, como o validador).
  function adicionar(valores: string[]) {
    let atual = palavras;
    for (const bruto of valores) {
      const k = bruto.trim();
      if (!k) continue;
      if (tamanho(k) > MAX_LETRAS)
        return setErro(`Cada palavra-chave tem até ${MAX_LETRAS} caracteres.`);
      if (atual.some((x) => chavePalavra(x) === chavePalavra(k))) {
        return setErro(`"${k}" já está na lista.`);
      }
      if (atual.length >= MAX_PALAVRAS) return setErro(`São até ${MAX_PALAVRAS} palavras-chave.`);
      atual = [...atual, k];
    }
    setErro(null);
    if (atual !== palavras) onChange(atual);
  }

  const onKeyDown = (e: KeyboardEvent<HTMLInputElement>) => {
    if (e.key === "Enter" || e.key === ",") {
      e.preventDefault();
      adicionar([rascunho]);
      setRascunho("");
    } else if (e.key === "Backspace" && !rascunho && palavras.length) {
      onChange(palavras.slice(0, -1));
    }
  };

  return (
    <>
      <div className="flex min-h-11 flex-wrap gap-1.5 rounded-lg border border-input bg-card p-2 focus-within:border-primary">
        {palavras.map((k, i) => (
          <span
            key={i}
            className="inline-flex h-[26px] max-w-full items-center gap-0.5 rounded-chip bg-lavender pl-2.5 pr-0.5 font-mono text-xs text-primary"
          >
            <span className="truncate">{k}</span>
            {!readOnly && (
              <button
                type="button"
                aria-label={`Remover ${k}`}
                onClick={() => onChange(palavras.filter((_, j) => j !== i))}
                className={cn("grid size-6 shrink-0 place-items-center rounded", foco)}
              >
                <X className="size-3" aria-hidden />
              </button>
            )}
          </span>
        ))}
        {!readOnly && (
          <input
            aria-label="Nova palavra-chave"
            value={rascunho}
            onChange={(e) => {
              const v = e.target.value;
              // Colar "a, b, c": tudo antes da última vírgula entra; o resto segue no campo.
              if (v.includes(",")) {
                const partes = v.split(",");
                adicionar(partes.slice(0, -1));
                setRascunho(partes.at(-1) ?? "");
              } else {
                setRascunho(v);
                setErro(null);
              }
            }}
            onKeyDown={onKeyDown}
            onBlur={() => {
              if (rascunho.trim()) {
                adicionar([rascunho]);
                setRascunho("");
              }
            }}
            placeholder="Digite e aperte Enter"
            className="min-w-[120px] flex-1 bg-transparent text-[13px] outline-none placeholder:text-subtle"
          />
        )}
      </div>
      {erro && <MensagemErro alerta>{erro}</MensagemErro>}
      {!erro && palavras.length === 0 && (
        <MensagemErro>Adicione pelo menos uma palavra-chave.</MensagemErro>
      )}
    </>
  );
}

/** Post escolhido vira um resumo com "Trocar post"; a grade só aparece para escolher. */
function EscolhaPost({
  contaId,
  escolhido,
  readOnly,
  onEscolher,
}: {
  contaId: string;
  escolhido: string | null;
  readOnly: boolean;
  onEscolher: (mediaId: string) => void;
}) {
  const midia = useIgMedia(contaId);
  const [trocando, setTrocando] = useState(!escolhido);
  const post = midia.posts.find((p) => p.media_id === escolhido);

  if (escolhido && !trocando) {
    return (
      <CardWf className="flex items-center gap-3 p-2.5">
        <Miniatura
          src={post ? (post.thumbnail_url ?? post.media_url) : null}
          className="size-12 shrink-0"
        />
        <span className="flex min-w-0 flex-1 flex-col gap-0.5">
          <span className="line-clamp-2 text-xs">
            {post ? post.caption?.trim() || "Sem legenda" : "Post escolhido"}
          </span>
          {post && (
            <span className="font-mono text-[11px] text-subtle">{data(post.posted_at)}</span>
          )}
        </span>
        {!readOnly && (
          <BotaoSecundario
            className="h-8 shrink-0 px-3 text-[13px]"
            onClick={() => setTrocando(true)}
          >
            Trocar post
          </BotaoSecundario>
        )}
      </CardWf>
    );
  }
  return (
    <GradePosts
      {...midia}
      escolhido={escolhido}
      readOnly={readOnly}
      onEscolher={(m) => {
        onEscolher(m);
        setTrocando(false);
      }}
    />
  );
}

export function GradePosts({
  posts,
  loading,
  error,
  retry,
  hasMore,
  loadingMore,
  loadMore,
  escolhido,
  readOnly,
  onEscolher,
}: ReturnType<typeof useIgMedia> & {
  escolhido: string | null;
  readOnly: boolean;
  onEscolher: (mediaId: string) => void;
}) {
  if (loading) {
    return (
      <div className="grid grid-cols-3 gap-1.5" role="status" aria-label="Carregando posts">
        {Array.from({ length: 6 }).map((_, i) => (
          <Esqueleto key={i} className="aspect-square rounded-lg" />
        ))}
      </div>
    );
  }
  // P0002 (conta não encontrada no ig_list_media): o texto do código, "Não encontrado.".
  const naoEncontrado = error instanceof ApiError && error.code === "P0002";
  const erroBox = (
    <div className="flex flex-col items-start gap-2">
      <MensagemErro>
        {naoEncontrado ? error.message : "Não foi possível carregar os posts."}
      </MensagemErro>
      <BotaoSecundario className="h-8 px-3 text-[13px]" onClick={retry}>
        Tentar de novo
      </BotaoSecundario>
    </div>
  );
  // Erro sem nada carregado toma o lugar da grade; erro ao carregar mais fica junto do botão.
  if (error && !posts.length) return erroBox;
  if (!posts.length) return <span className="text-[13px]">Essa conta ainda não tem posts.</span>;

  return (
    <div className="flex flex-col gap-2">
      {/* Escolha única com um só ponto de Tab: setas andam pela grade, Enter ou espaço escolhem. */}
      <div
        role="radiogroup"
        aria-label="Posts da conta"
        onKeyDown={(e) => navegarSetas(e, false)}
        className="relative grid max-h-[360px] grid-cols-3 gap-1.5 overflow-y-auto p-1"
      >
        {posts.map((p, i) => (
          <Post
            key={p.id}
            post={p}
            escolhido={escolhido === p.media_id}
            focavel={escolhido ? escolhido === p.media_id : i === 0}
            readOnly={readOnly}
            onEscolher={() => onEscolher(p.media_id)}
          />
        ))}
      </div>
      {escolhido && !posts.some((p) => p.media_id === escolhido) && (
        <span className="text-xs text-subtle">
          O post escolhido está mais abaixo na lista. Carregue mais para ver.
        </span>
      )}
      {error && erroBox}
      {hasMore && !error && (
        <BotaoSecundario
          className="h-8 self-center px-3 text-[13px]"
          carregando={loadingMore}
          onClick={loadMore}
        >
          Carregar mais
        </BotaoSecundario>
      )}
    </div>
  );
}

function Post({
  post,
  escolhido,
  focavel,
  readOnly,
  onEscolher,
}: {
  post: IgMedia;
  escolhido: boolean;
  focavel: boolean;
  readOnly: boolean;
  onEscolher: () => void;
}) {
  // Em foto, thumbnail_url vem nulo: a imagem é a media_url.
  const imagem = post.thumbnail_url ?? post.media_url;
  const legenda = post.caption?.trim() ?? "";
  return (
    <button
      type="button"
      role="radio"
      data-item
      aria-checked={escolhido}
      aria-disabled={readOnly || undefined}
      tabIndex={focavel ? 0 : -1}
      aria-label={`Post de ${data(post.posted_at)}${legenda ? `: ${legenda.slice(0, 80)}` : ""}`}
      onClick={() => !readOnly && onEscolher()}
      className={cn(
        "flex min-w-0 flex-col gap-1 rounded-lg text-left aria-disabled:cursor-default",
        foco,
      )}
    >
      <Miniatura
        src={imagem}
        lazy
        className={cn(
          "aspect-square w-full",
          escolhido && "ring-2 ring-flame ring-offset-2 ring-offset-background",
        )}
      />
      <span className="truncate text-[11px]">{legenda || "Sem legenda"}</span>
      <span className="font-mono text-[11px] text-subtle">{data(post.posted_at)}</span>
    </button>
  );
}

/** Imagem do post; com falha ao carregar (link vencido), fica o fundo com o ícone de imagem quebrada. */
function Miniatura({
  src,
  lazy,
  className,
}: {
  src: string | null;
  lazy?: boolean;
  className?: string;
}) {
  const [falhou, setFalhou] = useState<string | null>(null);
  return (
    <span
      className={cn(
        "grid place-items-center overflow-hidden rounded-lg bg-muted text-subtle",
        className,
      )}
    >
      {src && falhou !== src ? (
        <img
          src={src}
          alt=""
          loading={lazy ? "lazy" : undefined}
          onError={() => setFalhou(src)}
          className="size-full object-cover"
        />
      ) : (
        src && <ImageOff className="size-4" strokeWidth={1.5} aria-hidden />
      )}
    </span>
  );
}

/** "A partir de" do próximo post: data e hora no fuso do navegador, gravada em ISO com o fuso. */
function ProximoPost({
  armedFrom,
  readOnly,
  onMudar,
}: {
  armedFrom: unknown;
  readOnly: boolean;
  onMudar: (iso: string | undefined) => void;
}) {
  const id = useId();
  const valor = isoParaLocal(armedFrom);
  return (
    <div className="flex flex-col gap-3">
      <div className="flex flex-col gap-1.5">
        <label htmlFor={id} className="text-[13px] font-medium">
          A partir de <span className="font-normal text-subtle">(opcional)</span>
        </label>
        <span id={`${id}-ajuda`} className="text-xs text-subtle">
          Deixe em branco para o próximo post; preencha com o horário do agendamento para pegar um
          post agendado específico.
        </span>
        <div className="flex items-center gap-2">
          <Input
            id={id}
            type="datetime-local"
            value={valor}
            readOnly={readOnly}
            onChange={(e) => onMudar(e.target.value ? localParaIso(e.target.value) : undefined)}
            aria-describedby={`${id}-ajuda`}
            className="h-[38px] min-w-0 flex-1 rounded-lg border-input bg-card font-mono text-xs"
          />
          {!readOnly && valor && (
            <BotaoSecundario
              className="h-[38px] shrink-0 px-3 text-[13px]"
              onClick={() => onMudar(undefined)}
            >
              Limpar
            </BotaoSecundario>
          )}
        </div>
      </div>
      <p className="text-xs text-muted-foreground">
        O primeiro post publicado depois disso que receber um comentário com a palavra fica
        vinculado a este fluxo. Posts antigos nunca disparam. Mudar a palavra, o modo ou o horário
        rearma o gatilho.
      </p>
    </div>
  );
}

const mesmoInstante = (a: unknown, b: unknown) =>
  (a ?? null) === null && (b ?? null) === null
    ? true
    : typeof a === "string" && typeof b === "string" && Date.parse(a) === Date.parse(b);

/** Rascunho diferente do gatilho publicado nos campos que o publicar compara para manter o vínculo. */
function rearma(g: FlowTriggerState, d: NodeData): boolean {
  const palavras = lista(d["keywords"]);
  return (
    g.post_mode !== "next" ||
    g.ig_account_id !== d["ig_account_id"] ||
    g.match_mode !== d["match_mode"] ||
    g.keywords.length !== palavras.length ||
    g.keywords.some((k, i) => k !== palavras[i]) ||
    !mesmoInstante(g.armed_from, d["armed_from"])
  );
}

/** Estado do gatilho publicado (só com o fluxo ativo): aguardando o próximo post ou vinculado a um post. */
function EstadoGatilho({ rascunho }: { rascunho: NodeData }) {
  const fluxo = useContext(FluxoAtualContext);
  const ativo = fluxo?.status === "active";
  const { gatilho, post } = useFlowTrigger(fluxo?.id ?? "", fluxo?.activeVersionId ?? null, ativo);
  if (!fluxo || !ativo) return null;
  if (gatilho.isPending) return <Esqueleto className="h-[68px] rounded-xl" />;
  if (gatilho.error) {
    return (
      <div className="flex flex-col items-start gap-2">
        <MensagemErro>Não foi possível ver o estado do gatilho.</MensagemErro>
        <BotaoSecundario className="h-8 px-3 text-[13px]" onClick={() => void gatilho.refetch()}>
          Tentar de novo
        </BotaoSecundario>
      </div>
    );
  }
  const g = gatilho.data;
  if (!g) return null;
  const armado = dataHora(g.armed_at);
  return (
    <div className="flex flex-col gap-2">
      {g.post_mode === "next" &&
        (g.bound_media_id ? (
          <PostVinculado post={post.data ?? null} carregando={post.isPending} />
        ) : (
          <CardWf className="flex flex-col gap-0.5 p-3">
            <span className="text-[13px] font-medium">Aguardando o próximo post</span>
            {armado && (
              <span className="text-xs text-subtle">
                Armado em <span className="font-mono">{armado}</span>
              </span>
            )}
          </CardWf>
        ))}
      {rearma(g, rascunho) && (
        <span className="text-xs text-flame-foreground">
          Ao publicar de novo, o gatilho será rearmado.
        </span>
      )}
    </div>
  );
}

function PostVinculado({ post, carregando }: { post: BoundMedia | null; carregando: boolean }) {
  if (carregando) return <Esqueleto className="h-[72px] rounded-xl" />;
  const legenda = post?.caption?.trim() ?? "";
  // Permalink que vem da Meta: só vira link se passar na regra de links do Instagram (src/lib/links.ts).
  const linkPost = linkInstagram(post?.permalink);
  return (
    <CardWf className="flex items-center gap-3 p-2.5">
      {/* Em foto, thumbnail_url vem nulo: a imagem é a media_url; falhou, fica o placeholder. */}
      <Miniatura
        src={post ? (post.thumbnail_url ?? post.media_url) : null}
        className="size-12 shrink-0"
      />
      <span className="flex min-w-0 flex-1 flex-col gap-0.5">
        <span className="text-[13px] font-medium">Vinculado a este post</span>
        <span className="line-clamp-2 text-xs">{legenda || "Sem legenda"}</span>
        <span className="flex flex-wrap items-center gap-x-2 text-[11px]">
          {post?.posted_at && <span className="font-mono text-subtle">{data(post.posted_at)}</span>}
          {linkPost && (
            <a
              href={linkPost}
              target="_blank"
              rel="noopener noreferrer"
              className={cn(
                "inline-flex items-center gap-1 rounded-sm font-medium text-primary underline underline-offset-4",
                foco,
              )}
            >
              Ver no Instagram
              <ExternalLink className="size-3" aria-hidden />
            </a>
          )}
        </span>
      </span>
    </CardWf>
  );
}
