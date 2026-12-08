// Campanhas de grupo (03-FLUXO 8): uma linha por campanha com nome, número, grupos, próxima mensagem (fuso do
// workspace) e status, 30 por página pelo cursor created_at + id. "Nova campanha": nome → número conectado → grupos
// (até 50) → abre o editor. O Realtime das campanhas relê a lista enquanto a tela está aberta.
import { useId, useRef, useState } from "react";
import { Link, useNavigate } from "@tanstack/react-router";
import { Plus, Send, Smartphone } from "lucide-react";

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
import { Input } from "@/components/ui/input";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "@/components/ui/tooltip";
import { Paginacao } from "@/components/groups/Paginacao";
import {
  BotaoConfirmar,
  BotaoPrincipal,
  BotaoSecundario,
  CabecalhoPagina,
  CardWf,
  Destaque,
  EstadoErro,
  EstadoVazio,
  Etiqueta,
  ListaEsqueleto,
  MensagemErro,
  SemPermissao,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { dataHora } from "@/components/broadcasts/rotulos";
import { EscolhaGrupos, nomeNumero, type Numero } from "@/components/group-campaigns/EscolhaGrupos";
import { CriarComIa } from "@/components/group-campaigns/CriarComIa";
import { NOME_MAX, statusCampanhaGrupo } from "@/components/group-campaigns/rotulos";
import { usePodeDisparar } from "@/hooks/useDisparos";
import { usePaginasCursor, useWaNumbers } from "@/hooks/useGroups";
import {
  useApagarCampanhaGrupo,
  useCampanhasGrupo,
  useCampanhasGrupoRealtime,
  useCriarCampanhaGrupo,
} from "@/hooks/useCampanhasGrupo";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, messageFor, type GroupCampaignCursor, type GroupCampaignItem } from "@/lib/api";

const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));

// Trocar de workspace remonta a tela: a pilha de cursores e o formulário do anterior não passam para o novo.
export function GroupCampaignsPage() {
  const { active } = useWorkspace();
  return <Campanhas key={active?.id ?? ""} />;
}

function Campanhas() {
  const pag = usePaginasCursor<GroupCampaignCursor>();
  const lista = useCampanhasGrupo(pag.cursor);
  const numeros = useWaNumbers();
  const pode = usePodeDisparar();
  const [criando, setCriando] = useState(false);
  useCampanhasGrupoRealtime();

  const nova = (
    <BotaoPrincipal type="button" onClick={() => setCriando(true)}>
      <Plus className="size-4" strokeWidth={1.8} aria-hidden />
      Nova campanha
    </BotaoPrincipal>
  );
  // "Criar com IA" (whatsapp-5: lançamento com live ou sequência de mensagens) ao lado de "Nova campanha", só para
  // admin e editor; "Montar manualmente" abre o "Nova campanha".
  const acoes = (
    <div className="flex flex-wrap gap-2">
      <CriarComIa onMontarManual={() => setCriando(true)} />
      {nova}
    </div>
  );

  let corpo;
  if (criando && pode) {
    const conectados = numeros.accounts.filter((a) => a.status === "connected");
    corpo = numeros.loading ? (
      <ListaEsqueleto linhas={3} rotulo="Carregando números" />
    ) : numeros.error ? (
      <EstadoErro texto={textoErro(numeros.error)} onTentar={numeros.retry} />
    ) : conectados.length === 0 ? (
      <EstadoVazio
        icone={Smartphone}
        texto="Conecte um número em Canais."
        acao={
          <BotaoPrincipal asChild>
            <Link to="/settings/channels">Ir para Canais</Link>
          </BotaoPrincipal>
        }
      />
    ) : (
      <NovaCampanha numeros={conectados} onCancelar={() => setCriando(false)} />
    );
  } else if (lista.loading) {
    corpo = <ListaEsqueleto rotulo="Carregando campanhas" />;
  } else if (lista.error) {
    corpo =
      lista.error instanceof ApiError && lista.error.code === "42501" ? (
        <SemPermissao texto={messageFor("42501")} />
      ) : (
        <EstadoErro texto={textoErro(lista.error)} onTentar={lista.retry} />
      );
  } else if (lista.items.length === 0 && pag.page === 0) {
    corpo = (
      <EstadoVazio
        icone={Send}
        texto="Nenhuma campanha. Monte a sequência de mensagens do seu lançamento."
        acao={pode && acoes}
      />
    );
  } else {
    corpo = (
      <>
        <CardWf className="overflow-hidden" aria-busy={lista.fetching || undefined}>
          <ul aria-label="Campanhas">
            {lista.items.map((c) => (
              <Linha
                key={c.id}
                c={c}
                numero={numeros.accounts.find((a) => a.id === c.wa_account_id)}
                timeZone={lista.timeZone}
                pode={pode}
              />
            ))}
          </ul>
        </CardWf>
        <Paginacao
          rotulo="Páginas de campanhas"
          page={pag.page}
          hasMore={lista.next !== null}
          fetching={lista.fetching}
          onPage={(p) => (p > pag.page ? lista.next && pag.proxima(lista.next) : pag.anterior())}
        />
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1020px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Grupos VIP"
        titulo={
          <>
            Suas <Destaque>campanhas</Destaque>
          </>
        }
        apoio="A sequência de mensagens do lançamento, nos grupos que você escolher."
        acao={
          pode &&
          !criando &&
          !lista.loading &&
          !lista.error &&
          (lista.items.length > 0 || pag.page > 0) &&
          acoes
        }
      />
      {corpo}
    </div>
  );
}

function Linha({
  c,
  numero,
  timeZone,
  pode,
}: {
  c: GroupCampaignItem;
  numero: Numero | undefined;
  timeZone: string;
  pode: boolean;
}) {
  const st = statusCampanhaGrupo(c.status);
  const n = c.group_ids.length;
  return (
    <li className="flex flex-wrap items-center gap-x-3 border-b last:border-b-0 hover:bg-primary/[0.03]">
      <Link
        to="/groups/campaigns/$id"
        params={{ id: c.id }}
        className={cn(
          "flex min-w-0 flex-[1_1_320px] flex-wrap items-center gap-x-5 gap-y-2 px-5 py-4",
          foco,
        )}
      >
        <div className="flex min-w-0 flex-[1_1_260px] flex-col gap-1">
          <span className="font-semibold [overflow-wrap:anywhere]">{c.name}</span>
          <span className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-subtle">
            {numero && <span className="font-mono">{nomeNumero(numero)}</span>}
            <span>
              <span className="font-mono tabular-nums">{n}</span> {n === 1 ? "grupo" : "grupos"}
            </span>
          </span>
        </div>
        <span className="flex flex-wrap items-center gap-2.5 text-xs text-subtle">
          <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>
          {c.proxima && (
            <time dateTime={c.proxima} className="font-mono" title="Próxima mensagem">
              {dataHora(c.proxima, timeZone)}
            </time>
          )}
        </span>
      </Link>
      {pode && (
        <div className="px-5 pb-4 sm:pb-0 sm:pl-0">
          <ApagarCampanha id={c.id} status={c.status} nome={c.name} />
        </div>
      )}
    </li>
  );
}

const APAGAVEL = new Set(["draft", "done", "canceled"]);
const DICA_APAGAR = "Cancele a campanha antes de apagar.";
const JANELA = "max-w-[440px] rounded-panel border-0 bg-card shadow-modal";

// Apagar (arquivar) a campanha: em rascunho, concluída ou cancelada abre a confirmação; nos outros status o botão fica
// indisponível com a dica. Só admin e editor veem (quem chama decide); quem barra é a RPC (42501).
export function ApagarCampanha({
  id,
  status,
  nome,
  onApagada,
}: {
  id: string;
  status: string;
  /** Na lista, o nome entra no botão só para leitor de tela: cada linha tem o seu "Apagar campanha". */
  nome?: string;
  onApagada?: () => void;
}) {
  const apagar = useApagarCampanhaGrupo();
  const [aberto, setAberto] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  const idDica = useId();
  // A dica abre também no toque e no clique (o tooltip do Radix só abre no passar do mouse e no foco).
  const [dica, setDica] = useState(false);
  const nomeOculto = nome && <span className="sr-only"> {nome}</span>;
  // Um Apagar de cada vez: o ref barra o clique duplo antes de a tela redesenhar.
  const trava = useRef(false);
  const apagavel = APAGAVEL.has(status);
  const classe =
    "h-8 px-3 text-[13px] text-muted-foreground hover:border-destructive hover:text-destructive";

  if (!apagavel) {
    return (
      <TooltipProvider delayDuration={150}>
        <Tooltip open={dica} onOpenChange={setDica}>
          <TooltipTrigger asChild>
            <BotaoSecundario
              type="button"
              aria-disabled
              aria-describedby={idDica}
              onClick={(e) => {
                e.preventDefault();
                setDica(true);
              }}
              className={cn(
                classe,
                "aria-disabled:pointer-events-auto aria-disabled:cursor-not-allowed",
              )}
            >
              Apagar campanha
              {nomeOculto}
            </BotaoSecundario>
          </TooltipTrigger>
          <TooltipContent>{DICA_APAGAR}</TooltipContent>
        </Tooltip>
        <span id={idDica} className="sr-only">
          {DICA_APAGAR}
        </span>
      </TooltipProvider>
    );
  }

  async function confirmar() {
    if (trava.current) return;
    trava.current = true;
    setErro(null);
    try {
      await apagar.mutateAsync(id);
      setAberto(false);
      onApagada?.();
    } catch (err) {
      setErro(textoErro(err));
    } finally {
      trava.current = false;
    }
  }

  return (
    <AlertDialog
      open={aberto}
      onOpenChange={(v) => {
        if (apagar.isPending) return;
        setAberto(v);
        if (v) setErro(null);
      }}
    >
      <AlertDialogTrigger asChild>
        <BotaoSecundario type="button" className={classe}>
          Apagar campanha
          {nomeOculto}
        </BotaoSecundario>
      </AlertDialogTrigger>
      <AlertDialogContent className={JANELA}>
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Apagar a campanha?
          </AlertDialogTitle>
          <AlertDialogDescription>
            A campanha sai da lista. O histórico de envios continua no relatório e no Painel.
          </AlertDialogDescription>
        </AlertDialogHeader>
        {erro && <MensagemErro alerta>{erro}</MensagemErro>}
        <AlertDialogFooter>
          <AlertDialogCancel className="rounded-lg" disabled={apagar.isPending}>
            Voltar
          </AlertDialogCancel>
          <BotaoConfirmar destrutivo carregando={apagar.isPending} onClick={() => void confirmar()}>
            Apagar campanha
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}

function NovaCampanha({ numeros, onCancelar }: { numeros: Numero[]; onCancelar: () => void }) {
  const navigate = useNavigate();
  const criar = useCriarCampanhaGrupo();
  const ids = { nome: useId() };
  const [nome, setNome] = useState("");
  const [numero, setNumero] = useState(numeros[0]?.id ?? "");
  const [grupos, setGrupos] = useState<string[]>([]);
  const [erro, setErro] = useState<string | null>(null);
  const valido = nome.trim().length > 0 && Boolean(numero) && grupos.length > 0;
  // Uma criação de cada vez: o ref barra o clique duplo antes de a tela redesenhar.
  const criando = useRef(false);

  async function criarCampanha() {
    if (criando.current) return;
    criando.current = true;
    setErro(null);
    try {
      const r = await criar.mutateAsync({
        name: nome.trim(),
        waAccountId: numero,
        groupIds: grupos,
      });
      void navigate({ to: "/groups/campaigns/$id", params: { id: r.campaignId } });
    } catch (err) {
      setErro(textoErro(err));
      criando.current = false;
    }
  }

  return (
    <CardWf className="flex max-w-[760px] flex-col gap-6 rounded-panel p-[clamp(20px,4vw,32px)]">
      <h2 className="text-[17px] font-semibold">Nova campanha</h2>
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
      <EscolhaGrupos
        numeros={numeros}
        numero={numero}
        onNumero={setNumero}
        escolhidos={grupos}
        onEscolhidos={setGrupos}
      />
      {erro && <MensagemErro alerta>{erro}</MensagemErro>}
      <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
        <BotaoSecundario type="button" disabled={criar.isPending} onClick={onCancelar}>
          Voltar
        </BotaoSecundario>
        <BotaoPrincipal
          type="button"
          disabled={!valido}
          carregando={criar.isPending}
          onClick={() => void criarCampanha()}
        >
          Criar campanha
        </BotaoPrincipal>
      </div>
    </CardWf>
  );
}
