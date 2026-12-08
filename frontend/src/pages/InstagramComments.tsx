// Moderação de comentários do Instagram (pedido da Meta para instagram_business_manage_comments): escolher a conta e
// um post, comentar, responder, ocultar ou mostrar e apagar. A tela é em português do Brasil (a dona pediu em 02/12). Editar o texto não existe na API da Meta: o botão fica desligado e a frase diz por quê.
import { useState } from "react";
import { Link } from "@tanstack/react-router";
import { ArrowLeft, ExternalLink, MessageSquare } from "lucide-react";

import { CaixaDeTexto } from "@/components/ig-comments/CaixaDeTexto";
import {
  ComentarioItem,
  SEM_EDITAR,
  type AcoesComentario,
} from "@/components/ig-comments/ComentarioItem";
import { useComentarios } from "@/components/ig-comments/useComentarios";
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
  SemPermissao,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useIgAccounts } from "@/hooks/useIgAccounts";
import { useIgMedia } from "@/hooks/useIgMedia";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, type IgMedia } from "@/lib/api";

const dia = (iso: string) =>
  new Intl.DateTimeFormat("pt-BR", { dateStyle: "medium" }).format(new Date(iso));
const erroTexto = (err: unknown) =>
  err instanceof ApiError ? err.message : "Algo deu errado. Tente de novo.";

export function InstagramCommentsPage() {
  const { role } = useWorkspace();
  const { accounts, loading, error, reload } = useIgAccounts();
  const [contaEscolhida, setContaEscolhida] = useState<string | null>(null);
  // O post escolhido guarda a conta dele: trocar de empresa ou de conta nunca mistura o post de uma com a outra.
  const [escolhido, setEscolhido] = useState<{ contaId: string; post: IgMedia } | null>(null);

  const conectadas = accounts.filter((a) => a.status === "connected");
  const conta = conectadas.find((a) => a.id === contaEscolhida) ?? conectadas[0] ?? null;
  const post = escolhido && escolhido.contaId === conta?.id ? escolhido.post : null;
  const pode = role === "admin" || role === "editor";

  let corpo;
  if (loading) {
    corpo = <ListaEsqueleto linhas={3} rotulo="Carregando contas" />;
  } else if (error) {
    corpo = <EstadoErro texto={erroTexto(error)} onTentar={reload} />;
  } else if (!pode) {
    corpo = <SemPermissao texto="Só administradores e editores podem moderar comentários." />;
  } else if (!conta) {
    corpo = (
      <EstadoVazio
        icone={MessageSquare}
        texto="Nenhuma conta do Instagram conectada. Conecte uma em Configurações para moderar os comentários."
        acao={
          <BotaoPrincipal asChild>
            <Link to="/settings/channels">Abrir canais</Link>
          </BotaoPrincipal>
        }
      />
    );
  } else {
    corpo = (
      <div className="flex flex-col gap-5">
        {conectadas.length > 1 && (
          <label className="flex flex-col gap-1.5 text-[13px] font-medium sm:max-w-[320px]">
            Conta do Instagram
            <select
              value={conta.id}
              onChange={(e) => {
                setContaEscolhida(e.target.value);
                setEscolhido(null);
              }}
              className={cn(campo, "h-10 border px-3 text-sm font-normal")}
            >
              {conectadas.map((a) => (
                <option key={a.id} value={a.id}>
                  @{a.username ?? a.name ?? a.id}
                </option>
              ))}
            </select>
          </label>
        )}
        {post ? (
          <PostComComentarios
            key={post.media_id}
            contaId={conta.id}
            post={post}
            onVoltar={() => setEscolhido(null)}
            onTrocar={(p) => setEscolhido({ contaId: conta.id, post: p })}
          />
        ) : (
          <EscolherPost
            contaId={conta.id}
            username={conta.username}
            onEscolher={(p) => setEscolhido({ contaId: conta.id, post: p })}
          />
        )}
      </div>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[900px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Instagram"
        titulo={
          <>
            Moderação de <Destaque>comentários</Destaque>
          </>
        }
        apoio="Escolha um post da conta conectada e depois comente, responda, oculte ou apague comentários nele."
      />
      <Aviso tom="aviso" role="note">
        <span>
          <span className="font-medium">Sobre editar:</span> {SEM_EDITAR} O próprio Instagram também
          não tem editar comentário, por isso o botão Editar fica desligado.
        </span>
      </Aviso>
      {corpo}
    </div>
  );
}

function EscolherPost({
  contaId,
  username,
  onEscolher,
}: {
  contaId: string;
  username: string | null;
  onEscolher: (p: IgMedia) => void;
}) {
  const { posts, loading, error, retry, hasMore, loadingMore, loadMore } = useIgMedia(contaId);
  if (loading) return <ListaEsqueleto linhas={3} rotulo="Carregando posts" />;
  if (error) return <EstadoErro texto={erroTexto(error)} onTentar={retry} />;
  if (posts.length === 0) {
    return (
      <EstadoVazio
        icone={MessageSquare}
        texto={`Ainda não há posts. Os posts de ${username ? `@${username}` : "esta conta"} aparecem aqui alguns minutos depois de conectar a conta.`}
      />
    );
  }
  return (
    <section aria-label="Posts" className="flex flex-col gap-3">
      <h2 className="text-[15px] font-semibold">Escolha um post</h2>
      <ul className="grid grid-cols-2 gap-3 sm:grid-cols-3">
        {posts.map((p) => (
          <li key={p.media_id}>
            <button
              type="button"
              onClick={() => onEscolher(p)}
              className={cn(
                "flex w-full cursor-pointer flex-col gap-2 rounded-lg border p-2 text-left hover:bg-primary/[0.04]",
                foco,
              )}
            >
              <span className="aspect-square w-full overflow-hidden rounded-md bg-sunken">
                {(p.thumbnail_url ?? p.media_url) && (
                  <img
                    src={(p.thumbnail_url ?? p.media_url)!}
                    alt=""
                    className="size-full object-cover"
                    loading="lazy"
                  />
                )}
              </span>
              <span className="line-clamp-2 text-[13px]">{p.caption?.trim() || "Sem legenda"}</span>
              <span className="font-mono text-xs text-muted-foreground">{dia(p.posted_at)}</span>
            </button>
          </li>
        ))}
      </ul>
      {hasMore && (
        <BotaoSecundario
          type="button"
          className="self-center"
          carregando={loadingMore}
          onClick={loadMore}
        >
          Carregar mais
        </BotaoSecundario>
      )}
    </section>
  );
}

function PostComComentarios({
  contaId,
  post,
  onVoltar,
  onTrocar,
}: {
  contaId: string;
  post: IgMedia;
  onVoltar: () => void;
  onTrocar: (p: IgMedia) => void;
}) {
  const { posts } = useIgMedia(contaId);
  const { lista, comentar, responder, ocultar, apagar } = useComentarios(contaId, post.media_id);
  const [aviso, setAviso] = useState<string | null>(null);
  const acoes: AcoesComentario = {
    responder: (commentId, text) => responder.mutateAsync({ commentId, text }),
    ocultar: (commentId, hidden) => ocultar.mutateAsync({ commentId, hidden }),
    apagar: (commentId) => apagar.mutateAsync(commentId),
    aviso: setAviso,
  };
  const comentarios = lista.data ?? [];

  return (
    <div className="flex flex-col gap-4">
      <BotaoSecundario type="button" className="h-9 self-start px-3 text-[13px]" onClick={onVoltar}>
        <ArrowLeft className="size-4" aria-hidden /> Voltar para todos os posts
      </BotaoSecundario>
      {posts.length > 1 && (
        <nav aria-label="Trocar de post" className="flex gap-2 overflow-x-auto pb-1">
          {posts.map((p) => {
            const img = p.thumbnail_url ?? p.media_url;
            const atual = p.media_id === post.media_id;
            return (
              <button
                key={p.media_id}
                type="button"
                onClick={() => onTrocar(p)}
                aria-label={`Abrir o post de ${dia(p.posted_at)}`}
                aria-current={atual ? "true" : undefined}
                className={cn(
                  "size-14 shrink-0 cursor-pointer overflow-hidden rounded-md border bg-sunken",
                  atual && "ring-2 ring-primary",
                  foco,
                )}
              >
                {img && <img src={img} alt="" className="size-full object-cover" />}
              </button>
            );
          })}
        </nav>
      )}
      <CardWf className="flex flex-col gap-5 rounded-panel p-[clamp(16px,3vw,28px)]">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div className="flex min-w-0 items-start gap-3">
            {(post.thumbnail_url ?? post.media_url) && (
              <img
                src={(post.thumbnail_url ?? post.media_url)!}
                alt=""
                className="size-16 shrink-0 rounded-md object-cover"
              />
            )}
            <div className="flex min-w-0 flex-col gap-1">
              <p className="line-clamp-2 text-sm [overflow-wrap:anywhere]">
                {post.caption?.trim() || "Sem legenda"}
              </p>
              <span className="font-mono text-xs text-muted-foreground">{dia(post.posted_at)}</span>
              {post.permalink && (
                <a
                  href={post.permalink}
                  target="_blank"
                  rel="noreferrer"
                  className={cn(
                    "inline-flex items-center gap-1 text-[13px] font-medium text-primary hover:underline",
                    foco,
                  )}
                >
                  Abrir no Instagram <ExternalLink className="size-3.5" aria-hidden />
                </a>
              )}
            </div>
          </div>
        </div>

        <CaixaDeTexto
          rotulo="Adicionar um comentário"
          placeholder="Escreva um comentário para este post"
          textoBotao="Publicar comentário"
          enviar={(text) => comentar.mutateAsync(text)}
          onEnviado={() => setAviso("Comentário publicado.")}
        />

        {aviso && (
          <Aviso tom="sucesso" role="status">
            <span>{aviso}</span>
          </Aviso>
        )}

        <section aria-label="Comentários" className="flex flex-col gap-3">
          <h2 className="text-[15px] font-semibold">Comentários</h2>
          {lista.isPending ? (
            <ListaEsqueleto linhas={3} rotulo="Carregando comentários" />
          ) : lista.error ? (
            <EstadoErro texto={erroTexto(lista.error)} onTentar={() => void lista.refetch()} />
          ) : comentarios.length === 0 ? (
            <p className="text-sm text-muted-foreground">
              Este post ainda não tem comentários. Adicione o primeiro acima.
            </p>
          ) : (
            <ul className="flex flex-col gap-3">
              {comentarios.map((c) => (
                <ComentarioItem key={c.id} c={c} acoes={acoes} />
              ))}
            </ul>
          )}
        </section>
      </CardWf>
    </div>
  );
}
