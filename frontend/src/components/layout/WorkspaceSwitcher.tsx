// Seletor de empresa (B38, Manywolf docs/recados-front.md:865-890), no topo do menu: o botão com a empresa aberta e o
// rótulo; o painel com "Buscar empresa" (sem caixa e sem acento), a lista (nome e rótulo: DONO, EQUIPE WOLF ou o
// papel) e, para a equipe, "Criar nova empresa" e "Empresas arquivadas". Teclado: setas andam pela lista, Enter
// escolhe, Esc fecha. Escolher uma empresa de que a equipe ainda não é membro chama workspace_enter antes de abrir
// (useWorkspace.switchTo); o erro aparece no painel como veio. Antes de trocar, o save do fluxo aberto termina (ou a
// confirmação de hoje pergunta).
import {
  useId,
  useMemo,
  useRef,
  useState,
  type ElementType,
  type KeyboardEvent,
  type ReactNode,
} from "react";
import { Archive, Check, ChevronsUpDown, Loader2, Plus, Search } from "lucide-react";

import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { CriarEmpresa, EmpresasArquivadas } from "@/components/layout/EmpresasEquipe";
import { BotaoConfirmar, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { antesDeTrocarWorkspace } from "@/hooks/useFlowDraft";
import { rotuloEmpresa, useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, SEM_TEXTO } from "@/lib/api";

const NAO_SALVO = "Suas últimas alterações não foram salvas. Trocar de workspace mesmo assim?";
const JANELA = "max-w-[440px] rounded-panel border-0 bg-card shadow-modal";

// Sigla da empresa: iniciais das duas primeiras palavras do nome.
const sigla = (nome: string) =>
  nome
    .split(/\s+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((p) => p.charAt(0).toUpperCase())
    .join("");

/** Para a busca: sem caixa e sem acento. */
const semAcento = (s: string) =>
  s
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .toLowerCase();

export function WorkspaceSwitcher() {
  const { empresas, active, equipe, switchTo } = useWorkspace();
  const ids = { lista: useId(), busca: useId() };
  const [aberto, setAberto] = useState(false);
  const [busca, setBusca] = useState("");
  const [destaque, setDestaque] = useState(0);
  const [entrando, setEntrando] = useState<string | null>(null);
  const [erro, setErro] = useState<string | null>(null);
  const [criar, setCriar] = useState(false);
  const [arquivadas, setArquivadas] = useState(false);
  // Empresa escolhida enquanto o save do editor não terminou bem: espera a confirmação.
  const [pendente, setPendente] = useState<string | null>(null);
  const trocando = useRef(false);
  const seletorRef = useRef<HTMLButtonElement>(null);

  const filtradas = useMemo(() => {
    const termo = semAcento(busca.trim());
    return termo ? empresas.filter((e) => semAcento(e.name).includes(termo)) : empresas;
  }, [empresas, busca]);

  if (!active) return null;
  const atual = empresas.find((e) => e.id === active.id);
  const rotuloAtual = rotuloEmpresa(atual?.label ?? active.role);

  function abrir(v: boolean) {
    setAberto(v);
    if (v) {
      setBusca("");
      setErro(null);
      setDestaque(
        Math.max(
          0,
          empresas.findIndex((e) => e.id === active?.id),
        ),
      );
    }
  }

  // Nenhum save é cancelado em silêncio: primeiro termina o save do editor aberto; se falhar ou der conflito, pergunta.
  async function escolher(id: string) {
    if (id === active?.id) return setAberto(false);
    if (trocando.current) return;
    trocando.current = true;
    setErro(null);
    setEntrando(id);
    try {
      if (!(await antesDeTrocarWorkspace())) {
        setAberto(false);
        setPendente(id);
        return;
      }
      await switchTo(id);
      setAberto(false);
    } catch (err) {
      setErro(err instanceof ApiError ? err.message : SEM_TEXTO);
    } finally {
      trocando.current = false;
      setEntrando(null);
    }
  }

  function teclas(e: KeyboardEvent<HTMLInputElement>) {
    const n = filtradas.length;
    if (e.key === "ArrowDown" && n) {
      e.preventDefault();
      setDestaque((i) => (i + 1) % n);
    } else if (e.key === "ArrowUp" && n) {
      e.preventDefault();
      setDestaque((i) => (i - 1 + n) % n);
    } else if (e.key === "Home" && n) {
      e.preventDefault();
      setDestaque(0);
    } else if (e.key === "End" && n) {
      e.preventDefault();
      setDestaque(n - 1);
    } else if (e.key === "Enter") {
      e.preventDefault();
      const alvo = filtradas[destaque];
      if (alvo) void escolher(alvo.id);
    }
  }

  const opcaoId = (i: number) => `${ids.lista}-${i}`;
  const destino = empresas.find((w) => w.id === pendente)?.name ?? "";

  return (
    <>
      <Popover open={aberto} onOpenChange={abrir}>
        <PopoverTrigger asChild>
          <button
            ref={seletorRef}
            type="button"
            aria-haspopup="dialog"
            aria-busy={entrando !== null || undefined}
            className={cn(
              "flex w-full cursor-pointer items-center gap-2.5 rounded-xl bg-card p-2.5 text-left shadow-card",
              foco,
            )}
          >
            <span className="grid size-8 shrink-0 place-items-center rounded-[9px] bg-primary text-[13px] font-semibold text-primary-foreground">
              {sigla(active.name)}
            </span>
            <span className="flex min-w-0 flex-1 flex-col">
              <span className="truncate text-[13px] font-semibold">{active.name}</span>
              <span className="truncate text-xs font-medium text-flame-foreground">
                {rotuloAtual}
              </span>
            </span>
            {entrando ? (
              <Loader2 className="size-4 animate-spin text-subtle" strokeWidth={1.5} aria-hidden />
            ) : (
              <ChevronsUpDown className="size-4 text-subtle" strokeWidth={1.5} aria-hidden />
            )}
          </button>
        </PopoverTrigger>
        <PopoverContent
          align="start"
          aria-label="Escolher empresa"
          className="w-[min(304px,calc(100vw-32px))] rounded-xl border-0 bg-card p-0 shadow-modal"
          onOpenAutoFocus={(e) => {
            e.preventDefault();
            document.getElementById(ids.busca)?.focus();
          }}
        >
          <div className="border-b p-2">
            <label className="flex h-9 items-center gap-2 rounded-lg bg-sunken px-2.5 focus-within:ring-2 focus-within:ring-ring">
              <Search className="size-4 shrink-0 text-subtle" strokeWidth={1.5} aria-hidden />
              <span className="sr-only">Buscar empresa</span>
              <input
                id={ids.busca}
                type="search"
                role="combobox"
                aria-expanded="true"
                aria-controls={ids.lista}
                aria-autocomplete="list"
                aria-activedescendant={filtradas.length ? opcaoId(destaque) : undefined}
                value={busca}
                maxLength={100}
                placeholder="Buscar empresa"
                autoComplete="off"
                spellCheck={false}
                onChange={(e) => {
                  setBusca(e.target.value);
                  setDestaque(0);
                }}
                onKeyDown={teclas}
                className="min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-subtle [&::-webkit-search-cancel-button]:appearance-none"
              />
            </label>
          </div>
          {filtradas.length === 0 ? (
            <p className="px-3 py-4 text-sm text-muted-foreground">
              Nenhuma empresa com esse nome.
            </p>
          ) : (
            <ul
              id={ids.lista}
              role="listbox"
              aria-label="Empresas"
              className="flex max-h-[min(320px,50dvh)] flex-col overflow-y-auto p-1"
            >
              {filtradas.map((e, i) => {
                const ativa = e.id === active.id;
                return (
                  <li
                    key={e.id}
                    id={opcaoId(i)}
                    role="option"
                    aria-selected={i === destaque}
                    aria-current={ativa ? "true" : undefined}
                    onMouseMove={() => setDestaque(i)}
                    onMouseDown={(ev) => ev.preventDefault()}
                    onClick={() => void escolher(e.id)}
                    className={cn(
                      "flex cursor-pointer items-center gap-2.5 rounded-lg px-2 py-2 text-[13px]",
                      i === destaque && "bg-lavender",
                    )}
                  >
                    <span className="grid size-6 shrink-0 place-items-center rounded-md bg-lavender text-[10px] font-semibold text-primary">
                      {sigla(e.name)}
                    </span>
                    <span className="min-w-0 flex-1 truncate">{e.name}</span>
                    {entrando === e.id ? (
                      <Loader2
                        className="size-3.5 animate-spin text-subtle"
                        strokeWidth={1.5}
                        aria-hidden
                      />
                    ) : (
                      ativa && (
                        <Check className="size-3.5 text-primary" strokeWidth={2} aria-hidden />
                      )
                    )}
                    <span className="shrink-0 font-mono text-[10px] text-subtle">
                      {rotuloEmpresa(e.label)}
                    </span>
                  </li>
                );
              })}
            </ul>
          )}
          {erro && (
            <div className="border-t px-3 py-2">
              <MensagemErro alerta>{erro}</MensagemErro>
            </div>
          )}
          {equipe && (
            <div className="flex flex-col border-t p-1">
              <AcaoPainel
                icone={Plus}
                onClick={() => {
                  setAberto(false);
                  setCriar(true);
                }}
              >
                Criar nova empresa
              </AcaoPainel>
              <AcaoPainel
                icone={Archive}
                onClick={() => {
                  setAberto(false);
                  setArquivadas(true);
                }}
              >
                Empresas arquivadas
              </AcaoPainel>
            </div>
          )}
        </PopoverContent>
      </Popover>

      {equipe && (
        <>
          <CriarEmpresa aberto={criar} onAberto={setCriar} />
          <EmpresasArquivadas aberto={arquivadas} onAberto={setArquivadas} />
        </>
      )}

      <AlertDialog open={pendente !== null} onOpenChange={(v) => !v && setPendente(null)}>
        <AlertDialogContent
          className={JANELA}
          onCloseAutoFocus={(e) => {
            e.preventDefault();
            seletorRef.current?.focus();
          }}
        >
          <AlertDialogHeader>
            <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
              Trocar de workspace
            </AlertDialogTitle>
            {/* O destino entra na descrição: o leitor de tela ouve para onde a troca vai. */}
            <AlertDialogDescription asChild>
              <div className="flex flex-col gap-2">
                <p>{NAO_SALVO}</p>
                <p className="font-medium text-foreground">{destino}</p>
              </div>
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel className="rounded-lg">Continuar aqui</AlertDialogCancel>
            <BotaoConfirmar
              destrutivo
              onClick={() => {
                const id = pendente;
                setPendente(null);
                if (!id) return;
                switchTo(id).catch((err: unknown) => {
                  setErro(err instanceof ApiError ? err.message : SEM_TEXTO);
                  setAberto(true);
                });
              }}
            >
              Trocar mesmo assim
            </BotaoConfirmar>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}

function AcaoPainel({
  icone: Icone,
  onClick,
  children,
}: {
  icone: ElementType;
  onClick: () => void;
  children: ReactNode;
}) {
  return (
    <button
      type="button"
      onClick={onClick}
      className={cn(
        "flex h-9 cursor-pointer items-center gap-2 rounded-lg px-2 text-left text-[13px] font-medium hover:bg-lavender",
        foco,
      )}
    >
      <Icone className="size-4 text-subtle" strokeWidth={1.6} aria-hidden />
      {children}
    </button>
  );
}
