import { useEffect, useState } from "react";
import { createFileRoute, Link } from "@tanstack/react-router";
import { useQuery } from "@tanstack/react-query";
import { AlertCircle, GitBranch, Lock, Moon, Plus, RotateCw, Sun, Zap } from "lucide-react";

import { Logo, type VarianteLogo } from "@/components/brand/Logo";
import { TagPicker } from "@/components/contacts/TagPicker";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import {
  Destaque,
  Balao,
  BotaoPrincipal,
  BotaoSecundario,
  CabecalhoPagina,
  CardWf,
  ChipTag,
  EstadoErro,
  EstadoVazio,
  Etiqueta,
  ListaEsqueleto,
  PecaAoAdmin,
  RotuloSecao,
  SemPermissao,
  type Tom,
} from "@/components/wolflow/base";
import { useSession } from "@/hooks/useSession";
import { roleLabel, useWorkspace, WorkspaceProvider } from "@/hooks/useWorkspace";
import { ApiError, listWorkspaces, messageFor, type Workspace } from "@/lib/api";

export const Route = createFileRoute("/dev/fundacao")({
  head: () => ({ meta: [{ title: "Fundação · WolFlow" }] }),
  component: Fundacao,
});

const TITULO_BLOCO = "text-[22px] font-bold tracking-[-0.03em]";
const APOIO_BLOCO = "mt-1 text-[15px] text-muted-foreground";
const TITULO_PECA = "mb-3 text-[13px] font-medium text-muted-foreground";
// No celular cada termo fica em cima da amostra; o espaço entre pares vem do termo.
const TERMO = "mt-4 font-mono text-[11px] text-muted-foreground first:mt-0 sm:mt-0";

function Fundacao() {
  const [escuro, setEscuro] = useState(false);

  useEffect(() => {
    setEscuro(document.documentElement.classList.contains("dark"));
  }, []);

  const alternarTema = () => {
    const proximo = !escuro;
    document.documentElement.classList.toggle("dark", proximo);
    setEscuro(proximo);
  };

  return (
    <main className="mx-auto max-w-[1100px] p-[clamp(20px,4vw,40px)] text-foreground">
      <CabecalhoPagina
        rotulo="Fundação"
        titulo={
          <>
            Identidade <Destaque>visual</Destaque>
          </>
        }
        apoio="Página de teste do F0.4: logo, peças base e tokens de docs/design. Troque o tema para conferir os dois."
        acao={
          <BotaoSecundario onClick={alternarTema}>
            {escuro ? (
              <Sun strokeWidth={1.5} aria-hidden />
            ) : (
              <Moon strokeWidth={1.5} aria-hidden />
            )}
            {escuro ? "Usar tema claro" : "Usar tema escuro"}
          </BotaoSecundario>
        }
      />

      <LogoBlock />
      <PecasBlock />
      <TokensBlock escuro={escuro} />
      <WorkspacesBlock />
      <TagPickerBlock />
    </main>
  );
}

// Tamanho de vitrine, maior que o padrão do Logo, para dar para julgar o desenho.
const VARIANTES: { id: VarianteLogo; rotulo: string; tamanho: string }[] = [
  { id: "horizontal", rotulo: "Horizontal", tamanho: "h-10" },
  { id: "empilhado", rotulo: "Empilhado", tamanho: "h-24" },
  { id: "simbolo", rotulo: "Símbolo", tamanho: "h-12" },
];

function LogoBlock() {
  return (
    <section aria-labelledby="bloco-logo" className="mt-16">
      <h2 id="bloco-logo" className={TITULO_BLOCO}>
        Logo
      </h2>
      <p className={APOIO_BLOCO}>
        Segue a cor do texto do tema: creme no escuro, roxo quase preto no claro.
      </p>
      <ul className="mt-6 grid gap-4 sm:grid-cols-3">
        {VARIANTES.map((v) => (
          <li key={v.id}>
            <CardWf className="flex h-44 flex-col p-5">
              <div className="grid flex-1 place-items-center">
                <Logo variante={v.id} className={v.tamanho} />
              </div>
              <span className="text-meta text-muted-foreground">{v.rotulo}</span>
            </CardWf>
          </li>
        ))}
      </ul>
    </section>
  );
}

const ETIQUETAS: { tom: Tom; rotulo: string }[] = [
  { tom: "sucesso", rotulo: "Ativo" },
  { tom: "neutro", rotulo: "Rascunho" },
  { tom: "aviso", rotulo: "Pausado" },
  { tom: "erro", rotulo: "Arquivado" },
  { tom: "flame", rotulo: "Precisa reconectar" },
];

function PecasBlock() {
  return (
    <section aria-labelledby="bloco-pecas" className="mt-16">
      <h2 id="bloco-pecas" className={TITULO_BLOCO}>
        Peças base
      </h2>
      <p className={APOIO_BLOCO}>As mesmas de docs/design/base.tsx, que toda tela usa.</p>

      <div className="mt-6 grid gap-x-8 gap-y-10 lg:grid-cols-2">
        <div>
          <h3 className={TITULO_PECA}>Botões</h3>
          <div className="flex flex-wrap items-center gap-3">
            <BotaoPrincipal>
              <Plus className="size-4" strokeWidth={1.8} />
              Novo fluxo
            </BotaoPrincipal>
            <BotaoPrincipal carregando textoCarregando="Salvando">
              Salvar
            </BotaoPrincipal>
            <BotaoSecundario>Cancelar</BotaoSecundario>
          </div>
        </div>

        <div>
          <h3 className={TITULO_PECA}>Etiquetas e tags</h3>
          <div className="flex flex-wrap items-center gap-2">
            {ETIQUETAS.map((e) => (
              <Etiqueta key={e.tom} tom={e.tom}>
                {e.rotulo}
              </Etiqueta>
            ))}
          </div>
          <div className="mt-3 flex flex-wrap gap-1.5">
            <ChipTag>cliente-vip</ChipTag>
            <ChipTag>black-friday</ChipTag>
            <ChipTag>primeira-compra</ChipTag>
          </div>
        </div>

        <div>
          <h3 className={TITULO_PECA}>Card</h3>
          <CardWf className="flex flex-wrap items-center gap-x-5 gap-y-3 px-5 py-4">
            <div className="flex min-w-0 flex-[1_1_220px] flex-col gap-1">
              <span className="text-[15px] font-semibold">Boas-vindas do post de lançamento</span>
              <div className="flex flex-wrap items-center gap-2.5">
                <Etiqueta tom="sucesso">Ativo</Etiqueta>
                <span className="text-xs text-subtle">
                  Atualizado em <span className="font-mono">12/09 14:32</span>
                </span>
              </div>
            </div>
            <div className="flex flex-col font-mono">
              <span className="text-[17px]">1.248</span>
              <span className="text-[11px] text-subtle">execuções 7d</span>
            </div>
          </CardWf>
        </div>

        <div>
          <h3 className={TITULO_PECA}>Carregando</h3>
          <ListaEsqueleto linhas={2} />
        </div>

        <div>
          <h3 className={TITULO_PECA}>Vazio</h3>
          <EstadoVazio
            icone={GitBranch}
            texto="Nenhum fluxo ainda. Crie o primeiro para responder seus comentários no automático."
            acao={
              <BotaoPrincipal>
                <Plus className="size-4" />
                Novo fluxo
              </BotaoPrincipal>
            }
          />
        </div>

        <div className="flex flex-col gap-10">
          <div>
            <h3 className={TITULO_PECA}>Erro</h3>
            <EstadoErro texto="Não conseguimos carregar os fluxos. Confira sua conexão e tente de novo." />
          </div>
          <div>
            <h3 className={TITULO_PECA}>Sem permissão</h3>
            <SemPermissao texto="Só administradores, editores e leitores veem os fluxos deste workspace." />
          </div>
        </div>

        <div>
          <h3 className={TITULO_PECA}>Balões</h3>
          <div className="flex flex-col gap-3">
            <div className="flex max-w-[min(78%,520px)] flex-col items-start gap-1 self-start">
              <Balao autor="contato">Oi! Vi o post e quero saber mais sobre o kit.</Balao>
              <span className="px-1.5 font-mono text-[11px] text-subtle">14:31</span>
            </div>
            <div className="flex max-w-[min(78%,520px)] flex-col items-end gap-1 self-end">
              <Balao autor="automacao">Que bom! Te mando o link com os tamanhos agora.</Balao>
              <span className="flex items-center gap-1 px-1.5 font-mono text-[11px] text-primary">
                <Zap className="size-[11px]" strokeWidth={1.8} />
                Automação · 14:31
              </span>
            </div>
            <div className="flex max-w-[min(78%,520px)] flex-col items-end gap-1 self-end">
              <Balao autor="equipe">Oi, Ana! Sou a Carla. Se quiser, separo o seu agora.</Balao>
              <span className="px-1.5 font-mono text-[11px] text-subtle">Carla · 14:35</span>
            </div>
          </div>
        </div>

        <div>
          <h3 className={TITULO_PECA}>Rótulo e ajuda de papel</h3>
          <div className="flex flex-col gap-3">
            <RotuloSecao>Automação</RotuloSecao>
            <PecaAoAdmin>Peça a um administrador para conectar uma conta.</PecaAoAdmin>
          </div>
        </div>
      </div>
    </section>
  );
}

// Hex de origem de cada token, igual aos comentários de src/styles.css: [nome, claro, escuro].
const GRUPOS_TOKENS: { titulo: string; tokens: [string, string, string][] }[] = [
  {
    titulo: "Superfícies",
    tokens: [
      ["background", "#FAF9F6", "#0D0617"],
      ["surface", "#F3F1EC", "#130A20"],
      ["card", "#FFFFFF", "#1A0F2B"],
      ["sunken", "#F6F4F0", "#100819"],
      ["popover", "#FFFFFF", "#1A0F2B"],
      ["secondary", "#F3F1EC", "#130A20"],
      ["muted", "#F3F1EC", "#130A20"],
    ],
  },
  {
    titulo: "Texto",
    tokens: [
      ["foreground", "#1F0A3D", "#FCF8D6"],
      ["muted-foreground", "#5B5168", "#9C91AE"],
      ["subtle", "#736980", "#867998"],
      ["dim", "#968BA6", "#6A5C82"],
      ["card-foreground", "#1F0A3D", "#FCF8D6"],
      ["popover-foreground", "#1F0A3D", "#FCF8D6"],
      ["secondary-foreground", "#1F0A3D", "#FCF8D6"],
      ["accent-foreground", "#1F0A3D", "#FCF8D6"],
    ],
  },
  {
    titulo: "Marca e ação",
    tokens: [
      ["primary", "#5C02C2", "#DDCBFC"],
      ["primary-foreground", "#FAF9F6", "#1F0A3D"],
      ["ring", "#5C02C2", "#DDCBFC"],
      ["lavender", "#5C02C2 8%", "#DDCBFC 8%"],
      ["accent", "#5C02C2 8%", "#DDCBFC 8%"],
      ["flame", "#FE581E", "#FE581E"],
      ["flame-soft", "#FE581E 10%", "#FE581E 10%"],
      ["flame-foreground", "#C23E0C", "#FE8A5E"],
    ],
  },
  {
    titulo: "Bordas",
    tokens: [
      ["border", "#380B6E 8%", "#FCF8D6 7%"],
      ["border-strong", "#380B6E 16%", "#FCF8D6 13%"],
      ["input", "#380B6E 50%", "#FCF8D6 38%"],
    ],
  },
  {
    titulo: "Estados",
    tokens: [
      ["success", "#2C774B", "#5FC48A"],
      ["success-soft", "#2E7D4F 10%", "#5FC48A 10%"],
      ["warning", "#C03D0C", "#FE8A5E"],
      ["warning-soft", "#FE581E 10%", "#FE581E 10%"],
      ["destructive", "#B42318", "#FF7A6E"],
      ["destructive-soft", "#B42318 8%", "#FF7A6E 10%"],
      ["destructive-foreground", "#FFFFFF", "#0D0617"],
    ],
  },
  {
    titulo: "Balões",
    tokens: [
      ["bubble-in", "#F1EEE8", "#221636"],
      ["bubble-in-foreground", "#1F0A3D", "#FCF8D6"],
      ["bubble-team", "#5C02C2", "#4A0A9E"],
      ["bubble-team-foreground", "#FAF9F6", "#FCF8D6"],
      ["bubble-auto", "#F0E8FD", "#DDCBFC 7%"],
      ["bubble-auto-foreground", "#380B6E", "#DDCBFC"],
    ],
  },
  {
    titulo: "Botão principal, builder e skeleton",
    tokens: [
      ["btn-glow-bg", "#FFFFFF", "#1A0F2B"],
      ["btn-glow-foreground", "#380B6E", "#FCF8D6"],
      ["btn-glow-border", "#5C02C2 55%", "#FE581E"],
      ["canvas-dot", "#380B6E 12%", "#DDCBFC 9%"],
      ["skeleton", "#ECE9E3", "#1A0F2B"],
      ["skeleton-hi", "#F6F4F0", "#25183A"],
    ],
  },
];

const RAIOS: { classe: string; rotulo: string }[] = [
  { classe: "rounded-chip", rotulo: "chip 6" },
  { classe: "rounded-lg", rotulo: "botão e campo 10" },
  { classe: "rounded-card", rotulo: "card 16" },
  { classe: "rounded-panel", rotulo: "janela 20" },
];

const SOMBRAS: { classe: string; rotulo: string }[] = [
  { classe: "shadow-card", rotulo: "card" },
  { classe: "shadow-card-hover", rotulo: "card-hover" },
  { classe: "shadow-modal", rotulo: "modal" },
  { classe: "border border-glow-border bg-glow-bg shadow-glow", rotulo: "glow" },
];

function TokensBlock({ escuro }: { escuro: boolean }) {
  return (
    <section aria-labelledby="bloco-tokens" className="mt-16">
      <h2 id="bloco-tokens" className={TITULO_BLOCO}>
        Tokens
      </h2>
      <p className={APOIO_BLOCO}>
        Valores do tema {escuro ? "escuro" : "claro"}, iguais aos de docs/design/globals.css.
      </p>

      <div className="mt-6 flex flex-col gap-8">
        {GRUPOS_TOKENS.map((grupo) => (
          <div key={grupo.titulo}>
            <h3 className={TITULO_PECA}>{grupo.titulo}</h3>
            <ul className="grid grid-cols-2 gap-x-6 gap-y-4 sm:grid-cols-3 lg:grid-cols-4">
              {grupo.tokens.map(([nome, claro, escuroHex]) => (
                <li key={nome} className="flex min-w-0 items-center gap-3">
                  <span
                    aria-hidden
                    className="size-10 shrink-0 rounded-lg border border-border-strong"
                    style={{ background: `hsl(var(--${nome}))` }}
                  />
                  <span className="min-w-0">
                    <span className="block text-[13px] font-medium [overflow-wrap:anywhere]">
                      {nome}
                    </span>
                    <span className="block font-mono text-[11px] text-muted-foreground">
                      {escuro ? escuroHex : claro}
                    </span>
                  </span>
                </li>
              ))}
            </ul>
          </div>
        ))}

        <div className="grid gap-x-8 gap-y-8 lg:grid-cols-2">
          <div>
            <h3 className={TITULO_PECA}>Raios</h3>
            <ul className="flex flex-wrap gap-5">
              {RAIOS.map((r) => (
                <li key={r.classe} className="flex flex-col items-start gap-2">
                  <span
                    aria-hidden
                    className={`size-16 border border-border-strong bg-card ${r.classe}`}
                  />
                  <span className="font-mono text-[11px] text-muted-foreground">{r.rotulo}</span>
                </li>
              ))}
            </ul>
          </div>
          <div>
            <h3 className={TITULO_PECA}>Sombras</h3>
            <ul className="flex flex-wrap gap-5">
              {SOMBRAS.map((s) => (
                <li key={s.rotulo} className="flex flex-col items-start gap-2">
                  <span aria-hidden className={`size-16 rounded-card bg-card ${s.classe}`} />
                  <span className="font-mono text-[11px] text-muted-foreground">{s.rotulo}</span>
                </li>
              ))}
            </ul>
          </div>
        </div>

        <div>
          <h3 className={TITULO_PECA}>Tipografia</h3>
          <dl className="grid items-baseline gap-y-1 sm:grid-cols-[minmax(0,9rem)_minmax(0,1fr)] sm:gap-x-6 sm:gap-y-5">
            <dt className={TERMO}>Display</dt>
            <dd className="text-[clamp(32px,5vw,56px)] font-bold leading-[1.1] tracking-[-0.03em]">
              Bom te ver <Destaque>de volta</Destaque>
            </dd>
            <dt className={TERMO}>Título de tela</dt>
            <dd className="text-[clamp(28px,3.4vw,40px)] font-bold leading-[1.1] tracking-[-0.03em]">
              Fluxos
            </dd>
            <dt className={TERMO}>Título de janela</dt>
            <dd className="text-[22px] font-bold tracking-[-0.03em]">Arquivar o fluxo?</dd>
            <dt className={TERMO}>Título de card</dt>
            <dd className="text-[16px] font-semibold">Boas-vindas do post de lançamento</dd>
            <dt className={TERMO}>Corpo</dt>
            <dd className="max-w-[65ch] text-[15px] leading-[1.55]">
              Automações que respondem comentários e mensagens do Instagram enquanto a sua equipe
              cuida do resto.
            </dd>
            <dt className={TERMO}>Rótulo de campo</dt>
            <dd className="text-[13px] font-medium">E-mail</dd>
            <dt className={TERMO}>Legenda</dt>
            <dd className="text-xs text-subtle">Atualizado há 5 minutos</dd>
            <dt className={TERMO}>Rótulo de seção</dt>
            <dd>
              <RotuloSecao>Automação</RotuloSecao>
            </dd>
            <dt className={TERMO}>Números</dt>
            <dd className="font-mono text-[17px]">1.248 execuções às 14:32</dd>
          </dl>
        </div>
      </div>
    </section>
  );
}

type Preview = "real" | "carregando" | "vazio" | "erro" | "sucesso" | "sem-permissao";

const PREVIEWS: { value: Preview; label: string }[] = [
  { value: "real", label: "Real" },
  { value: "carregando", label: "Carregando" },
  { value: "vazio", label: "Vazio" },
  { value: "erro", label: "Erro" },
  { value: "sucesso", label: "Sucesso" },
  { value: "sem-permissao", label: "Sem permissão" },
];

// Dados de exemplo, só para ver o estado de sucesso antes do login (F0.2).
const EXAMPLE_WORKSPACES: Workspace[] = [
  { id: "exemplo-1", name: "Wolf Gestão", timezone: "America/Sao_Paulo" },
  { id: "exemplo-2", name: "Loja da Marina", timezone: "America/Recife" },
];

function WorkspacesBlock() {
  const [preview, setPreview] = useState<Preview>("real");

  return (
    <section aria-labelledby="bloco-workspaces" className="mt-16">
      <h2 id="bloco-workspaces" className="text-lg font-semibold">
        Workspaces
      </h2>
      <p className="mt-1 text-sm text-muted-foreground">
        Leitura real do Supabase com a sua sessão. Os outros estados usam dados de exemplo.
      </p>

      <div role="group" aria-label="Estado exibido" className="mt-4 flex flex-wrap gap-2">
        {PREVIEWS.map((item) => (
          <Button
            key={item.value}
            size="sm"
            variant={preview === item.value ? "default" : "outline"}
            aria-pressed={preview === item.value}
            onClick={() => setPreview(item.value)}
          >
            {item.label}
          </Button>
        ))}
      </div>

      <div className="mt-6 max-w-xl rounded-lg border border-border" aria-live="polite">
        <WorkspacesState preview={preview} />
      </div>
    </section>
  );
}

function WorkspacesState({ preview }: { preview: Preview }) {
  // A leitura do manywolf só sai com a sessão carregada (JWT do usuário); sem ela, iria como anônimo.
  const { session, loading: sessionLoading } = useSession();
  const query = useQuery({
    queryKey: ["workspaces", session?.user.id],
    queryFn: listWorkspaces,
    enabled: Boolean(session),
    retry: false,
  });

  const simulated = preview !== "real";

  if (!simulated && sessionLoading) return <WorkspacesSkeleton />;

  if (!simulated && !session) {
    return (
      <p className="p-4">
        <Link to="/login" className="underline underline-offset-4">
          Entre na sua conta
        </Link>{" "}
        para ver os seus workspaces.
      </p>
    );
  }

  const isPending = simulated ? preview === "carregando" : query.isPending;
  const error = simulated
    ? preview === "erro"
      ? new ApiError(null, messageFor(null))
      : preview === "sem-permissao"
        ? new ApiError("42501", messageFor("42501"))
        : null
    : query.error;
  const data = simulated ? (preview === "sucesso" ? EXAMPLE_WORKSPACES : []) : (query.data ?? []);

  if (isPending) return <WorkspacesSkeleton />;

  if (error) {
    const message = error instanceof ApiError ? error.message : messageFor(null);

    if (error instanceof ApiError && error.code === "42501") {
      return (
        <div className="flex items-start gap-3 p-4">
          <Lock size={20} strokeWidth={1.5} className="mt-0.5 shrink-0" aria-hidden />
          <p>{message}</p>
        </div>
      );
    }

    return (
      <div className="flex flex-wrap items-start gap-3 p-4">
        <AlertCircle size={20} strokeWidth={1.5} className="mt-0.5 shrink-0" aria-hidden />
        <p className="min-w-0 flex-1" role="alert">
          {message}
        </p>
        <Button size="sm" onClick={() => query.refetch()} disabled={query.isFetching}>
          <RotateCw
            strokeWidth={1.5}
            aria-hidden
            className={query.isFetching ? "animate-spin" : undefined}
          />
          Tentar de novo
        </Button>
      </div>
    );
  }

  if (data.length === 0) {
    return (
      <p className="p-4 text-muted-foreground">
        Nenhum workspace visível para este acesso. Depois do login você verá os seus aqui.
      </p>
    );
  }

  return (
    <ul className="divide-y divide-border">
      {data.map((workspace) => (
        <li key={workspace.id} className="flex items-center justify-between gap-4 px-4 py-3">
          <span className="truncate font-medium">{workspace.name}</span>
          <span className="shrink-0 font-mono text-sm text-muted-foreground">
            {workspace.timezone}
          </span>
        </li>
      ))}
    </ul>
  );
}

function WorkspacesSkeleton() {
  return (
    <ul className="divide-y divide-border" aria-busy="true" aria-label="Carregando workspaces">
      {[0, 1, 2].map((i) => (
        <li key={i} className="flex items-center justify-between gap-4 px-4 py-3.5">
          <Skeleton className="h-4 w-40" />
          <Skeleton className="h-4 w-28" />
        </li>
      ))}
    </ul>
  );
}

function TagPickerBlock() {
  const { user, loading } = useSession();

  return (
    <section aria-labelledby="bloco-tagpicker" className="mt-16">
      <h2 id="bloco-tagpicker" className="text-lg font-semibold">
        TagPicker
      </h2>
      <p className="mt-1 text-sm text-muted-foreground">
        Tags reais do workspace ativo. Criar uma tag aqui grava de verdade; a seleção não é salva.
      </p>
      <div className="mt-6 max-w-xl rounded-lg border border-border p-4">
        {loading ? (
          <Skeleton className="h-9 w-40 bg-muted" />
        ) : user ? (
          <WorkspaceProvider userId={user.id}>
            <TagPickerDemo />
          </WorkspaceProvider>
        ) : (
          <p>
            <Link to="/login" className="underline underline-offset-4">
              Entre na sua conta
            </Link>{" "}
            para usar o TagPicker.
          </p>
        )}
      </div>
    </section>
  );
}

function TagPickerDemo() {
  const { active, loading } = useWorkspace();
  const [selected, setSelected] = useState<string[]>([]);

  if (loading) return <Skeleton className="h-9 w-40 bg-muted" />;
  if (!active) return <p>Nenhum workspace disponível para este acesso.</p>;

  return (
    <>
      <p className="mb-4 text-sm text-muted-foreground">
        Workspace: {active.name} ({roleLabel(active.role)})
      </p>
      <TagPicker selected={selected} onChange={setSelected} />
      <p className="mt-4 text-sm" aria-live="polite">
        Selecionadas: <span className="font-mono">{selected.length}</span>
      </p>
    </>
  );
}
