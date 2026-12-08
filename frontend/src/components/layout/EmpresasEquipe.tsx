// Ações da equipe Wolf no seletor de empresa (B38, Manywolf docs/recados-front.md:876-890): "Criar nova empresa" (nome
// de 1 a 80 e fuso, padrão America/Sao_Paulo; quem cria já é admin e a empresa abre) e "Empresas arquivadas" (a lista
// com "Restaurar", com confirmação; tudo volta pausado). Um pedido por vez; erros com o texto do servidor como veio,
// dentro da janela.
// B40 e B42c (recados-front.md:965-997 e :1112-1129): "Apagar de vez" em cada arquivada, desligado nas primeiras 24 h
// depois de arquivar (com o tempo que falta), com a confirmação pelo nome digitado; o bloco "Apagando" no topo mostra as
// exclusões pedidas (Apagando ou Falhou ao apagar, com "Tentar de novo") e relê a cada 30 s enquanto alguma apaga. A
// concluída some da lista. Só a equipe Wolf abre "Empresas arquivadas".
import { useEffect, useId, useRef, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { Archive } from "lucide-react";

import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Dialog, DialogContent, DialogDescription, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import {
  Aviso,
  BotaoConfirmar,
  BotaoPrincipal,
  BotaoSecundario,
  Esqueleto,
  EstadoErro,
  Etiqueta,
  MensagemErro,
  campo,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  SEM_TEXTO,
  listEmpresas,
  listExclusoes,
  workspaceCreate,
  workspaceDeleteRequest,
  workspaceRestore,
  type EmpresaDaLista,
} from "@/lib/api";

const NOME_MAX = 80;
const FUSO_PADRAO = "America/Sao_Paulo";
const JANELA = "max-w-[460px] rounded-panel border-0 bg-card shadow-modal";
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : SEM_TEXTO);

function fusos(): string[] {
  const todos =
    typeof Intl.supportedValuesOf === "function" ? Intl.supportedValuesOf("timeZone") : [];
  return todos.includes(FUSO_PADRAO) ? todos : [FUSO_PADRAO, ...todos];
}

export function CriarEmpresa({
  aberto,
  onAberto,
}: {
  aberto: boolean;
  onAberto: (v: boolean) => void;
}) {
  const { recarregar, switchTo } = useWorkspace();
  const ids = { nome: useId(), fuso: useId(), erro: useId() };
  const [nome, setNome] = useState("");
  const [fuso, setFuso] = useState(FUSO_PADRAO);
  const [erro, setErro] = useState<string | null>(null);
  const [criando, setCriando] = useState(false);
  const trava = useRef(false);

  async function criar() {
    if (trava.current) return;
    const limpo = nome.trim();
    if (!limpo) return setErro("O nome da empresa deve ter de 1 a 80 caracteres.");
    trava.current = true;
    setCriando(true);
    setErro(null);
    try {
      const id = await workspaceCreate(limpo, fuso);
      await recarregar();
      await switchTo(id);
      setNome("");
      setFuso(FUSO_PADRAO);
      onAberto(false);
    } catch (err) {
      setErro(textoErro(err));
    } finally {
      trava.current = false;
      setCriando(false);
    }
  }

  return (
    <Dialog
      open={aberto}
      onOpenChange={(v) => {
        if (criando) return;
        if (!v) setErro(null);
        onAberto(v);
      }}
    >
      <DialogContent className={JANELA}>
        <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
          Criar nova empresa
        </DialogTitle>
        <DialogDescription>Você entra como admin e a empresa abre em seguida.</DialogDescription>
        <form
          className="flex flex-col gap-4"
          onSubmit={(e) => {
            e.preventDefault();
            void criar();
          }}
        >
          <div className="flex flex-col gap-1.5">
            <span className="flex items-end justify-between gap-3">
              <label htmlFor={ids.nome} className="text-[13px] font-medium">
                Nome da empresa
              </label>
              <span className="font-mono text-xs tabular-nums text-subtle">
                {nome.length}/{NOME_MAX}
              </span>
            </span>
            <Input
              id={ids.nome}
              value={nome}
              maxLength={NOME_MAX}
              autoComplete="off"
              onChange={(e) => setNome(e.target.value)}
              aria-invalid={erro ? true : undefined}
              aria-describedby={erro ? ids.erro : undefined}
              className={campo}
            />
          </div>
          <div className="flex flex-col gap-1.5">
            <label htmlFor={ids.fuso} className="text-[13px] font-medium">
              Fuso horário
            </label>
            <select
              id={ids.fuso}
              value={fuso}
              onChange={(e) => setFuso(e.target.value)}
              className={cn(campo, "w-full border px-3 font-mono text-sm")}
            >
              {fusos().map((f) => (
                <option key={f} value={f}>
                  {f}
                </option>
              ))}
            </select>
          </div>
          {erro && (
            <MensagemErro id={ids.erro} alerta>
              {erro}
            </MensagemErro>
          )}
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <BotaoSecundario type="button" disabled={criando} onClick={() => onAberto(false)}>
              Cancelar
            </BotaoSecundario>
            <BotaoPrincipal type="submit" carregando={criando} textoCarregando="Criando">
              Criar empresa
            </BotaoPrincipal>
          </div>
        </form>
      </DialogContent>
    </Dialog>
  );
}

const data = (iso: string | null) =>
  iso ? new Date(iso).toLocaleDateString("pt-BR", { timeZone: "America/Sao_Paulo" }) : "";

export function EmpresasArquivadas({
  aberto,
  onAberto,
}: {
  aberto: boolean;
  onAberto: (v: boolean) => void;
}) {
  const { recarregar } = useWorkspace();
  const arquivadas = useQuery({
    queryKey: ["empresas-arquivadas"],
    queryFn: () => listEmpresas(true),
    enabled: aberto,
    retry: false,
    gcTime: 0,
  });
  // B40: as exclusões pedidas; enquanto alguma apaga, relê a cada 30 s.
  const exclusoes = useQuery({
    queryKey: ["empresas-exclusoes"],
    queryFn: listExclusoes,
    enabled: aberto,
    retry: false,
    gcTime: 0,
    refetchInterval: (q) => (q.state.data?.some((e) => e.status === "apagando") ? 30_000 : false),
  });
  const [restaurar, setRestaurar] = useState<EmpresaDaLista | null>(null);
  const [restaurando, setRestaurando] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  const [feito, setFeito] = useState<string | null>(null);
  const trava = useRef(false);
  const [apagar, setApagar] = useState<{ id: string; name: string } | null>(null);
  // As que o servidor disse que foram arquivadas há pouco (hint arquivada_ha_pouco): o botão desliga.
  const [recentes, setRecentes] = useState<Set<string>>(() => new Set());
  // O tempo que falta para as 24 h anda com a janela aberta (a cada minuto).
  const [agora, setAgora] = useState(() => Date.now());
  useEffect(() => {
    if (!aberto) return;
    setAgora(Date.now());
    const t = setInterval(() => setAgora(Date.now()), 60_000);
    return () => clearInterval(t);
  }, [aberto]);

  async function confirmar() {
    if (trava.current || !restaurar) return;
    trava.current = true;
    setRestaurando(true);
    setErro(null);
    try {
      await workspaceRestore(restaurar.id);
      setRestaurar(null);
      setFeito("Empresa restaurada. Tudo voltou pausado: retome o que precisar.");
      await Promise.all([arquivadas.refetch(), recarregar()]);
    } catch (err) {
      setErro(textoErro(err));
    } finally {
      trava.current = false;
      setRestaurando(false);
    }
  }

  let corpo;
  if (arquivadas.isPending) {
    corpo = (
      <div role="status" aria-label="Carregando as arquivadas" className="flex flex-col gap-2">
        <Esqueleto className="h-12 rounded-lg" />
        <Esqueleto className="h-12 rounded-lg" />
      </div>
    );
  } else if (arquivadas.error) {
    corpo = (
      <EstadoErro texto={textoErro(arquivadas.error)} onTentar={() => void arquivadas.refetch()} />
    );
  } else if (arquivadas.data.length === 0) {
    corpo = (
      <p className="flex items-center gap-2 py-4 text-sm text-muted-foreground">
        <Archive className="size-4 shrink-0" strokeWidth={1.6} aria-hidden />
        Nenhuma empresa arquivada.
      </p>
    );
  } else {
    corpo = (
      <ul
        aria-label="Empresas arquivadas"
        className="flex max-h-[360px] flex-col overflow-y-auto rounded-lg border"
      >
        {arquivadas.data.map((e) => {
          const resta = faltaPara24h(e.archived_at, agora);
          const cedo = resta !== null || recentes.has(e.id);
          const dicaId = `dica-${e.id}`;
          return (
            <li
              key={e.id}
              className="flex flex-wrap items-center gap-x-3 gap-y-2 border-b px-3 py-2.5 last:border-b-0"
            >
              <span className="flex min-w-0 flex-[1_1_180px] flex-col">
                <span className="text-sm font-medium [overflow-wrap:anywhere]">{e.name}</span>
                {e.archived_at && (
                  <span className="font-mono text-xs text-subtle">
                    Arquivada em {data(e.archived_at)}
                  </span>
                )}
                {cedo && (
                  <span id={dicaId} className="text-xs text-muted-foreground">
                    Disponível 24 horas depois de arquivar
                    {resta ? ` (faltam ${resta}).` : "."}
                  </span>
                )}
              </span>
              <span className="flex shrink-0 gap-2">
                <BotaoSecundario
                  type="button"
                  className="h-8 px-3 text-[13px]"
                  aria-label={`Restaurar ${e.name}`}
                  onClick={() => {
                    setErro(null);
                    setFeito(null);
                    setRestaurar(e);
                  }}
                >
                  Restaurar
                </BotaoSecundario>
                <BotaoSecundario
                  type="button"
                  className="h-8 px-3 text-[13px] text-destructive hover:text-destructive"
                  aria-label={`Apagar ${e.name} de vez`}
                  aria-describedby={cedo ? dicaId : undefined}
                  disabled={cedo}
                  onClick={() => {
                    setFeito(null);
                    setApagar({ id: e.id, name: e.name });
                  }}
                >
                  Apagar de vez
                </BotaoSecundario>
              </span>
            </li>
          );
        })}
      </ul>
    );
  }

  return (
    <>
      <Dialog
        open={aberto}
        onOpenChange={(v) => {
          if (!v) setFeito(null);
          onAberto(v);
        }}
      >
        <DialogContent className={JANELA}>
          <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Empresas arquivadas
          </DialogTitle>
          <DialogDescription>
            Ninguém acessa a empresa arquivada. Ao restaurar, tudo volta pausado.
          </DialogDescription>
          {feito && (
            <Aviso tom="sucesso" role="status">
              <span>{feito}</span>
            </Aviso>
          )}
          {exclusoes.error ? (
            <MensagemErro alerta>{textoErro(exclusoes.error)}</MensagemErro>
          ) : (
            (exclusoes.data?.length ?? 0) > 0 && (
              <section aria-labelledby="apagando-titulo" className="flex flex-col gap-2">
                <h3 id="apagando-titulo" className="text-[13px] font-medium">
                  Apagando
                </h3>
                <ul aria-label="Exclusões" className="flex flex-col rounded-lg border">
                  {exclusoes.data!.map((x) => (
                    <li
                      key={x.id}
                      className="flex flex-wrap items-center gap-x-3 gap-y-2 border-b px-3 py-2.5 last:border-b-0"
                    >
                      <span className="flex min-w-0 flex-[1_1_180px] flex-col gap-1">
                        <span className="flex flex-wrap items-center gap-2">
                          <span className="text-sm font-medium [overflow-wrap:anywhere]">
                            {x.name}
                          </span>
                          {x.status === "falhou" ? (
                            <Etiqueta tom="erro">Falhou ao apagar</Etiqueta>
                          ) : (
                            <Etiqueta tom="aviso">Apagando</Etiqueta>
                          )}
                        </span>
                        {x.status === "falhou" && (
                          <span className="text-xs text-muted-foreground">
                            Parou no passo {PASSO[x.failedStep ?? ""] ?? "antes de terminar"}. Os
                            dados continuam no banco.
                          </span>
                        )}
                      </span>
                      {x.status === "falhou" && (
                        <BotaoSecundario
                          type="button"
                          className="h-8 shrink-0 px-3 text-[13px]"
                          aria-label={`Tentar apagar ${x.name} de novo`}
                          onClick={() => {
                            setFeito(null);
                            setApagar({ id: x.workspaceId, name: x.name });
                          }}
                        >
                          Tentar de novo
                        </BotaoSecundario>
                      )}
                    </li>
                  ))}
                </ul>
              </section>
            )
          )}
          {corpo}
        </DialogContent>
      </Dialog>
      <ApagarDeVez
        alvo={apagar}
        onFechar={() => setApagar(null)}
        onRecente={(id) => setRecentes((r) => new Set(r).add(id))}
        onPedido={async () => {
          setApagar(null);
          setFeito("A empresa está sendo apagada. Isso leva alguns minutos.");
          await Promise.all([arquivadas.refetch(), exclusoes.refetch()]);
        }}
      />
      <AlertDialog
        open={restaurar !== null}
        onOpenChange={(v) => {
          if (restaurando) return;
          if (!v) {
            setRestaurar(null);
            setErro(null);
          }
        }}
      >
        <AlertDialogContent className={JANELA}>
          <AlertDialogHeader>
            <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em] [overflow-wrap:anywhere]">
              Restaurar {restaurar?.name}?
            </AlertDialogTitle>
            <AlertDialogDescription>
              Ela volta para a lista de empresas. Tudo volta pausado: retome o que precisar.
            </AlertDialogDescription>
          </AlertDialogHeader>
          {erro && <MensagemErro alerta>{erro}</MensagemErro>}
          <AlertDialogFooter>
            <AlertDialogCancel className="rounded-lg" disabled={restaurando}>
              Cancelar
            </AlertDialogCancel>
            <BotaoConfirmar carregando={restaurando} onClick={() => void confirmar()}>
              {restaurando ? "Restaurando…" : "Restaurar"}
            </BotaoConfirmar>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}

// O passo em que a exclusão parou (failed_step), como o bloco 31 manda dizer; null: "antes de terminar".
const PASSO: Record<string, string> = {
  whatsapp: "WhatsApp",
  instagram: "Instagram",
  email: "e-mail",
  storage: "arquivos",
  database: "banco",
};

const DIA_MS = 24 * 60 * 60 * 1000;

/** O tempo que falta para completar 24 h de arquivada ("5 h 12 min", "40 min"); null quando já passou. */
function faltaPara24h(arquivadaEm: string | null, agora: number): string | null {
  if (!arquivadaEm) return null;
  const ms = new Date(arquivadaEm).getTime() + DIA_MS - agora;
  if (!Number.isFinite(ms) || ms <= 0) return null;
  const minutos = Math.ceil(ms / 60_000);
  const h = Math.floor(minutos / 60);
  const m = minutos % 60;
  return h > 0 ? (m > 0 ? `${h} h ${m} min` : `${h} h`) : `${m} min`;
}

// A confirmação de "Apagar de vez" (bloco 31, item 2): o texto do bloco, o nome digitado (igual ao da empresa sem
// diferença de maiúsculas e sem os espaços das pontas; o servidor confere de novo) e o botão destrutivo. Um pedido por
// vez. Recusa dentro da confirmação, com o texto como veio; pelo hint, arquivada_ha_pouco desliga o "Apagar de vez"
// desta empresa e limite_exclusoes desliga o botão até reabrir.
function ApagarDeVez({
  alvo,
  onFechar,
  onRecente,
  onPedido,
}: {
  alvo: { id: string; name: string } | null;
  onFechar: () => void;
  onRecente: (id: string) => void;
  onPedido: () => Promise<void>;
}) {
  const ids = { nome: useId(), erro: useId() };
  const [digitado, setDigitado] = useState("");
  const [erro, setErro] = useState<{ texto: string; travado: boolean } | null>(null);
  const [pedindo, setPedindo] = useState(false);
  const trava = useRef(false);
  useEffect(() => {
    if (!alvo) return;
    setDigitado("");
    setErro(null);
  }, [alvo]);

  const confere = alvo !== null && digitado.trim().toLowerCase() === alvo.name.trim().toLowerCase();

  async function confirmar() {
    if (trava.current || !alvo || !confere || erro?.travado) return;
    trava.current = true;
    setPedindo(true);
    setErro(null);
    try {
      await workspaceDeleteRequest(alvo.id, digitado.trim());
      await onPedido();
    } catch (err) {
      const e = err instanceof ApiError ? err : null;
      if (e?.hint === "arquivada_ha_pouco") onRecente(alvo.id);
      setErro({
        texto: e ? e.message : SEM_TEXTO,
        travado: e?.hint === "arquivada_ha_pouco" || e?.hint === "limite_exclusoes",
      });
    } finally {
      trava.current = false;
      setPedindo(false);
    }
  }

  return (
    <AlertDialog
      open={alvo !== null}
      onOpenChange={(v) => {
        if (pedindo) return;
        if (!v) onFechar();
      }}
    >
      <AlertDialogContent className={JANELA}>
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em] [overflow-wrap:anywhere]">
            Apagar {alvo?.name} de vez?
          </AlertDialogTitle>
          <AlertDialogDescription>
            Isto apaga para sempre os números de WhatsApp na Evolution, as contas do Instagram, o
            domínio de e-mail, os arquivos e todos os dados desta empresa: contatos, conversas,
            fluxos, campanhas, grupos e relatórios. Não dá para desfazer nem restaurar.
          </AlertDialogDescription>
        </AlertDialogHeader>
        <form
          className="flex flex-col gap-1.5"
          onSubmit={(ev) => {
            ev.preventDefault();
            void confirmar();
          }}
        >
          <label htmlFor={ids.nome} className="text-[13px] font-medium">
            Digite o nome da empresa para confirmar
          </label>
          <Input
            id={ids.nome}
            value={digitado}
            placeholder={alvo?.name}
            autoComplete="off"
            spellCheck={false}
            onChange={(ev) => setDigitado(ev.target.value)}
            aria-describedby={erro ? ids.erro : undefined}
            className={campo}
          />
        </form>
        {erro && (
          <MensagemErro id={ids.erro} alerta>
            {erro.texto}
          </MensagemErro>
        )}
        <AlertDialogFooter>
          <AlertDialogCancel className="rounded-lg" disabled={pedindo}>
            Cancelar
          </AlertDialogCancel>
          <BotaoConfirmar
            destrutivo
            carregando={pedindo}
            disabled={!confere || Boolean(erro?.travado)}
            onClick={() => void confirmar()}
          >
            {pedindo ? "Apagando…" : "Apagar de vez"}
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
