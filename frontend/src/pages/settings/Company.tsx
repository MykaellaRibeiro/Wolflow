// Configurações › Empresa (B38, Manywolf docs/recados-front.md:845-901), só para a equipe Wolf (rpc is_wolf_staff, pelo
// useEquipeWolf; quem barra é a RPC, 42501). Renomear a empresa aberta (workspace_rename, nome de 1 a 80 caracteres) e
// arquivar (workspace_archive) com a confirmação "Arquivar <nome>?". Um pedido por vez (o ref barra o clique duplo);
// recusa do servidor com o texto como veio (dentro da confirmação, no arquivar); sem texto, o padrão. Arquivada, a
// lista das empresas relê e o app vai para a raiz (o seletor é de outra parte do app).
import { useId, useRef, useState } from "react";
import { useNavigate } from "@tanstack/react-router";
import { useMutation, useQueryClient } from "@tanstack/react-query";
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
import { Input } from "@/components/ui/input";
import {
  Aviso,
  BotaoConfirmar,
  BotaoPrincipal,
  BotaoSecundario,
  CabecalhoPagina,
  CardWf,
  Esqueleto,
  EstadoErro,
  MensagemErro,
  SemPermissao,
  campo,
} from "@/components/wolflow/base";
import { useEquipeWolf } from "@/hooks/useEquipeWolf";
import { useSession } from "@/hooks/useSession";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, SEM_TEXTO, archiveWorkspace, renameWorkspace } from "@/lib/api";

const NOME_MAX = 80;
const NOME_INVALIDO = "O nome da empresa deve ter de 1 a 80 caracteres.";
const SO_EQUIPE = "Acesso só para a equipe Wolf.";
const TEXTO_ARQUIVAR =
  "Tudo para: campanhas, grupos automáticos, fluxos e e-mails. Dá para restaurar depois, mas nada volta a rodar sozinho.";
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : SEM_TEXTO);

export function CompanyPage() {
  const { user } = useSession();
  const equipe = useEquipeWolf(user?.id ?? null, user?.email);
  const { active } = useWorkspace();

  let corpo;
  if (equipe.carregando || !active) {
    corpo = (
      <div className="flex flex-col gap-4" role="status" aria-label="Carregando a empresa">
        <Esqueleto className="h-[180px] rounded-card" />
        <Esqueleto className="h-[140px] rounded-card" />
      </div>
    );
  } else if (equipe.erro) {
    corpo = <EstadoErro texto={textoErro(equipe.erro)} onTentar={() => void equipe.reler()} />;
  } else if (!equipe.equipe) {
    corpo = <SemPermissao texto={SO_EQUIPE} />;
  } else {
    corpo = (
      <>
        {/* key: trocar de empresa recomeça o formulário com o nome dela. */}
        <Renomear key={active.id} id={active.id} nome={active.name} />
        <Arquivar id={active.id} nome={active.name} />
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[920px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Configurações"
        titulo="Empresa"
        apoio="O nome da empresa e o arquivamento. Só a equipe Wolf vê esta página."
      />
      {corpo}
    </div>
  );
}

function Renomear({ id, nome }: { id: string; nome: string }) {
  const idCampo = useId();
  const queryClient = useQueryClient();
  const [valor, setValor] = useState(nome);
  const [erro, setErro] = useState<string | null>(null);
  const [salvo, setSalvo] = useState(false);
  const renomear = useMutation({ mutationFn: (n: string) => renameWorkspace(id, n) });
  const trava = useRef(false);
  const limpo = valor.trim();
  const valido = limpo.length >= 1 && limpo.length <= NOME_MAX;
  // O nome salvo agora é o da última resposta (o da lista só chega quando ela reler).
  const [atual, setAtual] = useState(nome);

  async function salvar() {
    if (!valido || limpo === atual || trava.current) return;
    trava.current = true;
    setErro(null);
    setSalvo(false);
    try {
      const r = await renomear.mutateAsync(limpo);
      setAtual(r.name);
      setValor(r.name);
      setSalvo(true);
      void queryClient.invalidateQueries({ queryKey: ["meus-workspaces"] });
      // O seletor de empresa lê a workspaces_list: relê junto (nome novo; a arquivada sai da lista).
      void queryClient.invalidateQueries({ queryKey: ["empresas"] });
    } catch (err) {
      setErro(textoErro(err));
    } finally {
      trava.current = false;
    }
  }

  return (
    <CardWf className="flex flex-col gap-4 p-5" aria-labelledby={`${idCampo}-titulo`}>
      <h2 id={`${idCampo}-titulo`} className="text-[17px] font-semibold">
        Nome da empresa
      </h2>
      <form
        noValidate
        className="flex flex-col gap-3"
        onSubmit={(e) => {
          e.preventDefault();
          void salvar();
        }}
      >
        <div className="flex max-w-[480px] flex-col gap-1.5">
          <span className="flex items-end justify-between gap-3">
            <label htmlFor={idCampo} className="text-[13px] font-medium">
              Nome
            </label>
            <span className="font-mono text-xs tabular-nums text-subtle">
              {valor.length}/{NOME_MAX}
            </span>
          </span>
          <Input
            id={idCampo}
            value={valor}
            maxLength={NOME_MAX}
            autoComplete="off"
            aria-invalid={!valido || undefined}
            onChange={(e) => {
              setValor(e.target.value);
              setSalvo(false);
            }}
            className={campo}
          />
          {!valido && <MensagemErro>{NOME_INVALIDO}</MensagemErro>}
        </div>
        {erro && <MensagemErro alerta>{erro}</MensagemErro>}
        {salvo && (
          <Aviso tom="sucesso" role="status">
            <span>Nome salvo.</span>
          </Aviso>
        )}
        <div>
          <BotaoPrincipal
            type="submit"
            carregando={renomear.isPending}
            disabled={!valido || limpo === atual}
          >
            {renomear.isPending ? "Salvando…" : "Salvar nome"}
          </BotaoPrincipal>
        </div>
      </form>
    </CardWf>
  );
}

function Arquivar({ id, nome }: { id: string; nome: string }) {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [aberto, setAberto] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  const arquivar = useMutation({ mutationFn: () => archiveWorkspace(id) });
  const trava = useRef(false);

  async function confirmar() {
    if (trava.current) return;
    trava.current = true;
    setErro(null);
    try {
      await arquivar.mutateAsync();
      setAberto(false);
      void queryClient.invalidateQueries({ queryKey: ["meus-workspaces"] });
      // O seletor de empresa lê a workspaces_list: relê junto (nome novo; a arquivada sai da lista).
      void queryClient.invalidateQueries({ queryKey: ["empresas"] });
      void navigate({ to: "/" });
    } catch (err) {
      setErro(textoErro(err));
    } finally {
      trava.current = false;
    }
  }

  return (
    <CardWf className="flex flex-col items-start gap-3 p-5">
      <h2 className="text-[17px] font-semibold">Arquivar empresa</h2>
      <p className="max-w-[60ch] text-sm text-muted-foreground">
        A empresa sai da lista e ninguém acessa até ela ser restaurada.
      </p>
      <BotaoSecundario
        type="button"
        className="gap-1.5 text-destructive"
        onClick={() => {
          setErro(null);
          setAberto(true);
        }}
      >
        <Archive className="size-4" strokeWidth={1.6} aria-hidden />
        Arquivar empresa
      </BotaoSecundario>
      <AlertDialog
        open={aberto}
        onOpenChange={(v) => {
          if (!arquivar.isPending) setAberto(v);
        }}
      >
        <AlertDialogContent className="w-[calc(100vw-32px)] max-w-[440px] rounded-panel border-0 bg-card shadow-modal">
          <AlertDialogHeader>
            <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em] [overflow-wrap:anywhere]">
              Arquivar {nome}?
            </AlertDialogTitle>
            <AlertDialogDescription>{TEXTO_ARQUIVAR}</AlertDialogDescription>
          </AlertDialogHeader>
          {erro && <MensagemErro alerta>{erro}</MensagemErro>}
          <AlertDialogFooter>
            <AlertDialogCancel className="rounded-lg" disabled={arquivar.isPending}>
              Cancelar
            </AlertDialogCancel>
            <BotaoConfirmar
              destrutivo
              carregando={arquivar.isPending}
              onClick={() => void confirmar()}
            >
              {arquivar.isPending ? "Arquivando…" : "Arquivar"}
            </BotaoConfirmar>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </CardWf>
  );
}
