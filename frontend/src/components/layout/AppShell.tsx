import {
  createContext,
  useContext,
  useLayoutEffect,
  useState,
  type ElementType,
  type ReactNode,
} from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Link, useNavigate, useRouterState } from "@tanstack/react-router";
import * as SheetPrimitive from "@radix-ui/react-dialog";
import {
  AlertCircle,
  AlertTriangle,
  BarChart3,
  BookUser,
  Building2,
  GitBranch,
  Inbox,
  LayoutTemplate,
  Link as LinkIcone,
  Link2,
  Mail,
  Megaphone,
  Menu,
  MessageSquare,
  Repeat,
  Tag,
  Send,
  ShieldCheck,
  TrendingUp,
  Users,
  X,
} from "lucide-react";

import { Logo } from "@/components/brand/Logo";
import { CriarEmpresa, EmpresasArquivadas } from "@/components/layout/EmpresasEquipe";
import { WorkspaceSwitcher } from "@/components/layout/WorkspaceSwitcher";
import { Sino } from "@/components/notifications/Sino";
import {
  BotaoPrincipal,
  BotaoSecundario,
  Esqueleto,
  EstadoErro,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { VerificarEquipe } from "@/components/layout/VerificarEquipe";
import { useEquipeWolf } from "@/hooks/useEquipeWolf";
import { useSession } from "@/hooks/useSession";
import { useWorkspace, WorkspaceProvider } from "@/hooks/useWorkspace";
import { ApiError, SEM_TEXTO, fecharCanaisRealtime, messageFor, signOut } from "@/lib/api";

// Casca do docs/design/Casca.tsx: menu lateral de 248 px no desktop, gaveta no celular (< md).

// Troca de identidade (outro usuário na mesma aba, pelo evento de sessão do api.ts, ou a primeira montagem depois
// de um login): antes de qualquer tela, cancela as consultas em andamento, limpa todo o cache e fecha os canais de
// Realtime. Enquanto isso, só o carregando: nenhum dado da conta anterior aparece, nem por um instante.
export function AppShell({ children }: { children: ReactNode }) {
  const { user, loading } = useSession();
  const queryClient = useQueryClient();
  const uid = user?.id ?? null;
  const [limpoPara, setLimpoPara] = useState<string | null | undefined>(undefined);
  const pronto = !loading && limpoPara === uid;

  useLayoutEffect(() => {
    if (loading || limpoPara === uid) return;
    void queryClient.cancelQueries();
    queryClient.clear();
    void fecharCanaisRealtime();
    setLimpoPara(uid);
  }, [loading, uid, limpoPara, queryClient]);

  if (!pronto) {
    return (
      <div
        className="flex min-h-dvh items-center justify-center bg-background"
        aria-busy="true"
        aria-label="Carregando"
      >
        <Esqueleto className="h-12 w-56 rounded-xl" />
      </div>
    );
  }

  return (
    <PortaEquipe uid={uid} email={user?.email ?? ""}>
      {(equipe) => (
        <WorkspaceProvider userId={uid} equipe={equipe}>
          <ShellBody email={user?.email ?? ""}>{children}</ShellBody>
        </WorkspaceProvider>
      )}
    </PortaEquipe>
  );
}

// Abre a confirmação da equipe Wolf pela faixa do topo; null = nada a confirmar.
const ConfirmarEquipe = createContext<(() => void) | null>(null);

// B38 (fix 19/11): a confirmação da equipe Wolf não bloqueia o app. Quem é @wolfgestao.com e não está verificado (ou
// cuja leitura falhou) entra como membro das empresas dele, sem os poderes da equipe, com a faixa "Confirme seu e-mail
// para usar as funções da equipe Wolf." no topo; "Confirmar agora" abre a tela de verificação e volta ao app depois.
// Outro domínio passa direto.
function PortaEquipe({
  uid,
  email,
  children,
}: {
  uid: string | null;
  email: string;
  /** Recebe se a pessoa é equipe Wolf verificada. */
  children: (equipe: boolean) => ReactNode;
}) {
  const equipe = useEquipeWolf(uid, email);
  const queryClient = useQueryClient();
  const [confirmando, setConfirmando] = useState(false);
  if (equipe.carregando) {
    return (
      <div
        className="flex min-h-dvh items-center justify-center bg-background"
        aria-busy="true"
        aria-label="Carregando"
      >
        <Esqueleto className="h-12 w-56 rounded-xl" />
      </div>
    );
  }
  const pendente = equipe.wolf && !equipe.equipe;
  if (pendente && confirmando) {
    return (
      <VerificarEquipe
        onVerificado={async () => {
          await equipe.reler();
          // A lista do seletor muda para a da equipe (todas as empresas, DONO e EQUIPE WOLF).
          await queryClient.invalidateQueries({ queryKey: ["empresas"] });
          setConfirmando(false);
        }}
        acoes={
          <>
            <BotaoSecundario type="button" onClick={() => setConfirmando(false)}>
              Voltar ao app
            </BotaoSecundario>
            <Sair />
          </>
        }
      />
    );
  }
  return (
    <ConfirmarEquipe.Provider value={pendente ? () => setConfirmando(true) : null}>
      {children(equipe.equipe)}
    </ConfirmarEquipe.Provider>
  );
}

// A faixa do topo para quem ainda não confirmou o e-mail da equipe Wolf.
function FaixaEquipe() {
  const abrir = useContext(ConfirmarEquipe);
  if (!abrir) return null;
  return (
    <div
      role="status"
      className="flex shrink-0 flex-wrap items-center gap-x-3 gap-y-2 border-b bg-warning-soft px-4 py-2 text-[13px]"
    >
      <ShieldCheck className="size-4 shrink-0 text-warning" strokeWidth={1.7} aria-hidden />
      <span className="min-w-0 flex-1">
        Confirme seu e-mail para usar as funções da equipe Wolf.
      </span>
      <BotaoSecundario type="button" className="h-8 px-3 text-[13px]" onClick={abrir}>
        Confirmar agora
      </BotaoSecundario>
    </div>
  );
}

// Título e frase das páginas que ainda não têm tela própria no pacote (caixa de entrada, editor).
export function PageHeader({ title, text }: { title: string; text: string }) {
  return (
    <div className="flex flex-col gap-1.5">
      <h1 className="text-[clamp(28px,3.4vw,40px)] font-bold leading-[1.1] tracking-[-0.03em]">
        {title}
      </h1>
      <p className="text-[15px] text-muted-foreground">{text}</p>
    </div>
  );
}

type NavPath =
  | "/dashboard"
  | "/flows"
  | "/inbox"
  | "/instagram/comments"
  | "/contacts"
  | "/groups"
  | "/groups/rotations"
  | "/groups/campaigns"
  | "/groups/results"
  | "/email/templates"
  | "/email/campaigns"
  | "/settings/channels"
  | "/settings/tags"
  | "/settings/email"
  | "/settings/failures"
  | "/settings/utm"
  | "/settings/company";

const NAV: { to: NavPath; rotulo: string; icone: ElementType }[] = [
  { to: "/dashboard", rotulo: "Painel", icone: BarChart3 },
  { to: "/flows", rotulo: "Fluxos", icone: GitBranch },
  { to: "/inbox", rotulo: "Caixa de entrada", icone: Inbox },
  { to: "/instagram/comments", rotulo: "Comentários do Instagram", icone: MessageSquare },
  { to: "/contacts", rotulo: "Contatos", icone: BookUser },
];
// exato: "Grupos" (/groups) não fica ativo junto de "Campanhas" (/groups/campaigns).
const GRUPOS_VIP: { to: NavPath; rotulo: string; icone: ElementType; exato?: boolean }[] = [
  { to: "/groups", rotulo: "Grupos", icone: Users, exato: true },
  { to: "/groups/rotations", rotulo: "Grupos automáticos", icone: Repeat },
  { to: "/groups/campaigns", rotulo: "Campanhas", icone: Send },
  { to: "/groups/results", rotulo: "Resultados", icone: TrendingUp },
];
const EMAIL: { to: NavPath; rotulo: string; icone: ElementType }[] = [
  { to: "/email/templates", rotulo: "Modelos", icone: LayoutTemplate },
  { to: "/email/campaigns", rotulo: "Campanhas", icone: Megaphone },
];
const CONFIG: { to: NavPath; rotulo: string; icone: ElementType }[] = [
  { to: "/settings/channels", rotulo: "Canais", icone: Link2 },
  { to: "/settings/tags", rotulo: "Tags", icone: Tag },
  { to: "/settings/email", rotulo: "E-mail", icone: Mail },
  { to: "/settings/failures", rotulo: "Falhas", icone: AlertTriangle },
  { to: "/settings/utm", rotulo: "UTM automática", icone: LinkIcone },
];
const PAGINAS: [string, string][] = [
  ["/dashboard", "Painel"],
  ["/flows", "Fluxos"],
  ["/inbox", "Caixa de entrada"],
  ["/instagram/comments", "Comentários do Instagram"],
  ["/contacts", "Contatos"],
  ["/groups/rotations", "Grupos VIP / Grupos automáticos"],
  ["/groups/campaigns", "Grupos VIP / Campanhas"],
  ["/groups/results", "Grupos VIP / Resultados"],
  ["/email/templates", "E-mail / Modelos"],
  ["/email/campaigns", "E-mail / Campanhas"],
  ["/groups", "Grupos VIP / Grupos"],
  ["/settings/channels", "Configurações / Canais"],
  ["/settings/tags", "Configurações / Tags"],
  ["/settings/email", "Configurações / E-mail"],
  ["/settings/failures", "Configurações / Falhas"],
  ["/settings/utm", "Configurações / UTM automática"],
  ["/settings/company", "Configurações / Empresa"],
];

function ShellBody({ email, children }: { email: string; children: ReactNode }) {
  const { empresas, equipe, active, loading, error, retry } = useWorkspace();
  const [gaveta, setGaveta] = useState(false);
  const pathname = useRouterState({ select: (s) => s.location.pathname });

  if (error) {
    const forbidden = error instanceof ApiError && error.code === "42501";
    const texto = error instanceof ApiError ? error.message : messageFor(null);
    return (
      <div className="mx-auto flex w-full max-w-[560px] flex-col gap-4 p-6">
        {forbidden ? <SemPermissao texto={texto} /> : <EstadoErro texto={texto} onTentar={retry} />}
        <Sair className="self-start" />
      </div>
    );
  }

  // Equipe sem nenhuma empresa ativa: criar a primeira ou restaurar uma arquivada.
  if (!loading && empresas.length === 0 && equipe) return <EquipeSemEmpresa />;

  // B38 item 5: nem equipe nem membro de nenhuma empresa.
  if (!loading && empresas.length === 0) {
    return (
      <div className="flex min-h-dvh flex-col">
        <FaixaEquipe />
        <div className="grid flex-1 place-items-center p-6">
          <div className="flex max-w-[420px] flex-col items-center gap-4 text-center">
            <Logo variante="conjunto" />
            <span className="grid size-12 place-items-center rounded-xl bg-lavender text-primary">
              <Users className="size-[22px]" strokeWidth={1.5} aria-hidden />
            </span>
            <p className="text-pretty text-[15px]">
              Você ainda não tem acesso a nenhuma empresa. Fale com a equipe Wolf.
            </p>
            <Sair />
          </div>
        </div>
      </div>
    );
  }

  const pagina = PAGINAS.find(([p]) => pathname === p || pathname.startsWith(p + "/"))?.[1];
  const trilha = [active?.name, pagina].filter(Boolean).join(" / ");
  // No celular a trilha mostra só a página; o workspace fica no menu.
  const trilhaCurta = pagina ?? active?.name ?? "";

  return (
    // relative + overflow-hidden: a casca tem a altura da janela e nada absoluto de dentro estica o documento.
    <div className="relative flex h-dvh min-h-0 flex-1 overflow-hidden">
      <a
        href="#conteudo"
        className="sr-only focus:not-sr-only focus:fixed focus:left-3 focus:top-3 focus:z-50 focus:rounded-lg focus:bg-card focus:px-4 focus:py-2 focus:shadow-modal focus:outline-none focus:ring-2 focus:ring-ring"
      >
        Pular para o conteúdo
      </a>
      <div className="hidden md:flex">
        <MenuLateral email={email} carregando={loading} />
      </div>
      <div className="flex min-w-0 flex-1 flex-col">
        <FaixaEquipe />
        <header className="flex h-[52px] shrink-0 items-center gap-3 border-b bg-cabecalho px-4">
          <SheetPrimitive.Root open={gaveta} onOpenChange={setGaveta}>
            <SheetPrimitive.Trigger asChild>
              <button
                aria-label="Abrir menu"
                className={cn("grid size-10 place-items-center rounded-lg md:hidden", foco)}
              >
                <Menu className="size-5" strokeWidth={1.5} aria-hidden />
              </button>
            </SheetPrimitive.Trigger>
            <SheetPrimitive.Portal>
              {/* Mesmo fundo e mesma gaveta do Sheet do shadcn usado pelo pacote. */}
              <SheetPrimitive.Overlay className="fixed inset-0 z-50 bg-black/80 data-[state=open]:animate-in data-[state=closed]:animate-out data-[state=closed]:fade-out-0 data-[state=open]:fade-in-0" />
              <SheetPrimitive.Content
                aria-describedby={undefined}
                className="fixed inset-y-0 left-0 z-50 h-full w-[248px] gap-4 border-0 bg-background p-0 shadow-lg transition ease-in-out data-[state=closed]:duration-300 data-[state=open]:duration-500 data-[state=open]:animate-in data-[state=closed]:animate-out data-[state=closed]:slide-out-to-left data-[state=open]:slide-in-from-left"
              >
                <SheetPrimitive.Title className="sr-only">Menu</SheetPrimitive.Title>
                <SheetPrimitive.Close
                  aria-label="Fechar menu"
                  className="absolute right-4 top-4 z-10 cursor-pointer rounded-sm opacity-70 ring-offset-background transition-opacity hover:opacity-100 focus:outline-none focus:ring-2 focus:ring-ring focus:ring-offset-2"
                >
                  <X className="h-4 w-4" aria-hidden />
                </SheetPrimitive.Close>
                <MenuLateral
                  email={email}
                  carregando={loading}
                  onNavigate={() => setGaveta(false)}
                />
              </SheetPrimitive.Content>
            </SheetPrimitive.Portal>
          </SheetPrimitive.Root>
          <span className="inline-flex md:hidden">
            <Logo variante="simbolo" />
          </span>
          <span className="truncate font-mono text-xs text-subtle" title={trilha}>
            <span className="hidden md:inline">{trilha}</span>
            <span className="md:hidden">{trilhaCurta}</span>
          </span>
          {/* Sino de notificações (03-FLUXO seção 12), no fim da barra de topo. */}
          <div className="ml-auto shrink-0">
            <Sino />
          </div>
        </header>
        <main
          id="conteudo"
          tabIndex={-1}
          className="relative min-h-0 flex-1 overflow-y-auto p-[clamp(20px,4vw,40px)] focus:outline-none"
        >
          {children}
        </main>
      </div>
    </div>
  );
}

function MenuLateral({
  email,
  carregando,
  onNavigate,
}: {
  email: string;
  carregando: boolean;
  onNavigate?: () => void;
}) {
  // B38 item 3: "Empresa" só para a equipe Wolf (o mesmo cache do useEquipeWolf da PortaEquipe).
  const { equipe } = useEquipeWolf(useSession().user?.id ?? null, email);
  return (
    <aside className="relative flex h-full w-[248px] shrink-0 flex-col gap-5 overflow-y-auto border-r bg-surface px-3 py-4">
      {/* Logo conjunto (símbolo + nome) na cor --title; o nome acessível "WolFlow" vem do Logo. */}
      <div className="px-2">
        <Logo variante="conjunto" />
      </div>
      {carregando ? <Esqueleto className="h-[52px] rounded-xl" /> : <WorkspaceSwitcher />}
      <nav aria-label="Principal" className="flex flex-col gap-0.5">
        {NAV.map((n) => (
          <ItemNav key={n.to} {...n} onNavigate={onNavigate} />
        ))}
        <span className="px-2.5 pb-1.5 pt-4 font-mono text-[11px] text-subtle">[Grupos VIP]</span>
        {GRUPOS_VIP.map((n) => (
          <ItemNav key={n.to} {...n} onNavigate={onNavigate} />
        ))}
        <span className="px-2.5 pb-1.5 pt-4 font-mono text-[11px] text-subtle">[E-mail]</span>
        {EMAIL.map((n) => (
          <ItemNav key={n.to} {...n} onNavigate={onNavigate} />
        ))}
        <span className="px-2.5 pb-1.5 pt-4 font-mono text-[11px] text-subtle">
          [Configurações]
        </span>
        {CONFIG.map((n) => (
          <ItemNav key={n.to} {...n} onNavigate={onNavigate} />
        ))}
        {equipe && (
          <ItemNav
            to="/settings/company"
            rotulo="Empresa"
            icone={Building2}
            onNavigate={onNavigate}
          />
        )}
      </nav>
      <Sair email={email} className="h-[30px] px-2.5 text-xs" />
    </aside>
  );
}

function ItemNav({
  to,
  rotulo,
  icone: Icone,
  exato = false,
  onNavigate,
}: {
  to: NavPath;
  rotulo: string;
  icone: ElementType;
  exato?: boolean;
  onNavigate?: (() => void) | undefined;
}) {
  // O Link do TanStack marca o item ativo com aria-current="page".
  return (
    <Link
      to={to}
      activeOptions={{ exact: exato }}
      onClick={onNavigate}
      className={cn(
        "flex h-[38px] items-center gap-2.5 rounded-lg px-2.5 text-left text-sm font-medium transition-colors",
        foco,
      )}
      // Ativo: tom do roxo sobre o menu branco no claro; no escuro, o card com sombra de antes.
      activeProps={{ className: "bg-nav-ativo text-primary dark:text-foreground dark:shadow-card" }}
      // Hover mais discreto que o ativo no claro (roxo a 4% contra 10%); no escuro, o lavanda de antes.
      inactiveProps={{
        className:
          "text-muted-foreground hover:bg-primary/[0.04] hover:text-foreground dark:hover:bg-lavender",
      }}
    >
      <Icone className="size-[17px]" strokeWidth={1.5} aria-hidden />
      <span className="flex-1">{rotulo}</span>
    </Link>
  );
}

// O mesmo signOut do F0.2: se falhar, a mensagem aparece e a pessoa continua onde está.
// Com e-mail, é o rodapé do menu (e-mail + Sair); sem, só o botão (telas de erro e sem workspace).
function Sair({ email, className }: { email?: string; className?: string }) {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [leaving, setLeaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function handleSignOut() {
    setLeaving(true);
    setError(null);
    try {
      await signOut();
      // Nada da conta que saiu fica no cache nem em canal aberto.
      await queryClient.cancelQueries();
      queryClient.clear();
      await fecharCanaisRealtime();
      navigate({ to: "/login", replace: true });
    } catch (err) {
      setError(
        err instanceof ApiError
          ? err.message
          : "Não foi possível sair agora. Tente de novo em instantes.",
      );
      setLeaving(false);
    }
  }

  const botao = (
    <BotaoSecundario className={className} onClick={handleSignOut} disabled={leaving}>
      Sair
    </BotaoSecundario>
  );
  const erro = error && (
    <p role="alert" className="flex items-start gap-1.5 text-[13px] text-destructive">
      <AlertCircle className="mt-0.5 size-3.5 shrink-0" strokeWidth={1.8} aria-hidden />
      {error}
    </p>
  );

  if (email === undefined) {
    return (
      <>
        {botao}
        {erro}
      </>
    );
  }
  return (
    <div className="mt-auto flex flex-col gap-2 border-t px-2 pt-3">
      <div className="flex items-center gap-2.5">
        <span className="min-w-0 flex-1 truncate text-[13px] text-muted-foreground" title={email}>
          {email}
        </span>
        {botao}
      </div>
      {erro}
    </div>
  );
}

// B38: a equipe sem nenhuma empresa ativa cria a primeira ou restaura uma arquivada.
function EquipeSemEmpresa() {
  const [criar, setCriar] = useState(false);
  const [arquivadas, setArquivadas] = useState(false);
  return (
    <div className="grid min-h-dvh place-items-center p-6">
      <div className="flex max-w-[420px] flex-col items-center gap-4 text-center">
        <Logo variante="conjunto" />
        <span className="grid size-12 place-items-center rounded-xl bg-lavender text-primary">
          <Building2 className="size-[22px]" strokeWidth={1.5} aria-hidden />
        </span>
        <p className="text-pretty text-[15px]">
          Nenhuma empresa ativa. Crie a primeira ou restaure uma arquivada.
        </p>
        <div className="flex flex-wrap justify-center gap-2">
          <BotaoPrincipal type="button" onClick={() => setCriar(true)}>
            Criar nova empresa
          </BotaoPrincipal>
          <BotaoSecundario type="button" onClick={() => setArquivadas(true)}>
            Empresas arquivadas
          </BotaoSecundario>
        </div>
        <Sair />
      </div>
      <CriarEmpresa aberto={criar} onAberto={setCriar} />
      <EmpresasArquivadas aberto={arquivadas} onAberto={setArquivadas} />
    </div>
  );
}
