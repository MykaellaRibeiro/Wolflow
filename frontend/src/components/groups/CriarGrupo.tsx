// "Criar grupo" (B19e; Manywolf docs/lovable-prompts/whatsapp-3.md PASSO 7), em Grupos VIP › Grupos, só admin e editor:
// o número conectado cria 1 grupo com o nome exato, a descrição, a foto, as regras e o número de apoio
// (wa_group_create_now). Depois, a janela lê wa_group_create_get a cada 3 s até o grupo ficar pronto ou falhar; quem
// fecha a janela para a leitura e a criação continua no servidor. Trava da Wolf fechada: a frase do banco como veio.
// Nunca aparece o convite nem o jid.
import { useEffect, useId, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Loader2, Plus } from "lucide-react";

import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import {
  Aviso,
  BotaoPrincipal,
  BotaoSecundario,
  MensagemErro,
  campo,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { EnvioMidia, type MidiaEnviada } from "@/components/broadcasts/EnvioMidia";
import { nomeNumero, type Numero } from "@/components/group-campaigns/EscolhaGrupos";
import { CampoApoio, type Apoio } from "@/components/groups/CampoApoio";
import {
  DESCRICAO_MAX,
  ERRO_APOIO_CONTA,
  ERRO_APOIO_TELEFONE,
  ERRO_DESCRICAO,
  ERRO_NOME,
  NOME_MAX,
  limparTelefone,
  telefoneValido,
} from "@/components/groups/rotulosRotacao";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, createGroupNow, getGroupCreate, mediaKindCampanha, messageFor } from "@/lib/api";

const JANELA =
  "max-h-[calc(100dvh-32px)] max-w-[560px] overflow-y-auto rounded-panel border-0 bg-card shadow-modal";
const FOTO_LIMITE = "Imagem PNG ou JPG até 5 MB.";
const TELEFONE_IGUAL = "O telefone de apoio precisa ser diferente do número que cria o grupo.";
const RITMO =
  "O grupo é criado pelo número conectado. Cada número cria no máximo 5 grupos novos em 24 horas, com 60 minutos entre um e outro, somando os grupos automáticos.";
const CRIANDO = "Criando o grupo…";
const PODE_FECHAR = "Pode levar alguns minutos. Você pode fechar a janela: a criação continua.";
const PRONTO = "Grupo criado.";
const FALHOU = "Não foi possível criar o grupo. Tente de novo depois de 60 minutos.";
// Prazo da leitura (o recado diz "alguns minutos" sem número): depois dele a janela para de ler e avisa.
const PRAZO_MS = 5 * 60_000;
const DEMORANDO =
  "A criação está demorando. Você pode fechar: o grupo aparece na lista do número quando ficar pronto.";
const LEITURA_MS = 3_000;

const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));

export function CriarGrupo({ numeros }: { numeros: (Numero & { status: string })[] }) {
  const [aberto, setAberto] = useState(false);
  const [criacao, setCriacao] = useState<string | null>(null);
  const conectados = numeros.filter((n) => n.status === "connected");

  function abrirOuFechar(v: boolean) {
    setAberto(v);
    if (!v) setCriacao(null);
  }

  return (
    <Dialog open={aberto} onOpenChange={abrirOuFechar}>
      <DialogTrigger asChild>
        <BotaoPrincipal type="button" disabled={conectados.length === 0}>
          <Plus className="size-4" strokeWidth={1.8} aria-hidden />
          Criar grupo
        </BotaoPrincipal>
      </DialogTrigger>
      <DialogContent className={JANELA} aria-describedby={undefined}>
        <DialogHeader>
          <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Criar grupo
          </DialogTitle>
        </DialogHeader>
        {criacao ? (
          <Espera id={criacao} />
        ) : (
          <Formulario numeros={numeros} conectados={conectados} onCriado={setCriacao} />
        )}
      </DialogContent>
    </Dialog>
  );
}

function Formulario({
  numeros,
  conectados,
  onCriado,
}: {
  numeros: (Numero & { status: string })[];
  conectados: (Numero & { status: string })[];
  onCriado: (id: string) => void;
}) {
  const { active } = useWorkspace();
  const ids = { numero: useId(), nome: useId(), descricao: useId(), foto: useId() };
  const [numero, setNumero] = useState(conectados[0]?.id ?? "");
  const [nome, setNome] = useState("");
  const [descricao, setDescricao] = useState("");
  const [foto, setFoto] = useState<MidiaEnviada | null>(null);
  const [enviandoFoto, setEnviandoFoto] = useState(false);
  const [soAdminsEnviam, setSoAdminsEnviam] = useState(true);
  const [soAdminsEditam, setSoAdminsEditam] = useState(true);
  const [apoio, setApoio] = useState<Apoio>({ tipo: "conta", contaId: "", telefone: "" });
  const [tentou, setTentou] = useState(false);
  const [enviando, setEnviando] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  const principal = numeros.find((n) => n.id === numero);

  function validar() {
    const e: { nome?: string; descricao?: string; apoio?: string } = {};
    if (nome.trim().length < 1 || nome.trim().length > NOME_MAX) e.nome = ERRO_NOME;
    if (descricao.trim().length > DESCRICAO_MAX) e.descricao = ERRO_DESCRICAO;
    if (apoio.tipo === "conta") {
      if (!apoio.contaId || apoio.contaId === numero) e.apoio = ERRO_APOIO_CONTA;
    } else if (!telefoneValido(apoio.telefone)) {
      e.apoio = ERRO_APOIO_TELEFONE;
    } else if (principal?.phone && limparTelefone(apoio.telefone) === `+${principal.phone}`) {
      e.apoio = TELEFONE_IGUAL;
    }
    return e;
  }
  const erros = tentou ? validar() : {};

  async function criar() {
    setTentou(true);
    setErro(null);
    if (enviando || Object.keys(validar()).length > 0 || !active) return;
    setEnviando(true);
    try {
      const id = await createGroupNow(active.id, {
        waAccountId: numero,
        nome: nome.trim(),
        descricao: descricao.trim() ? descricao.trim() : null,
        fotoAssetId: foto?.assetId ?? null,
        soAdminsEnviam,
        soAdminsEditam,
        apoioAccountId: apoio.tipo === "conta" ? apoio.contaId : null,
        apoioTelefone: apoio.tipo === "telefone" ? limparTelefone(apoio.telefone) : null,
      });
      onCriado(id);
    } catch (err) {
      setErro(textoErro(err));
    } finally {
      setEnviando(false);
    }
  }

  return (
    <div className="flex min-w-0 flex-col gap-5">
      <div className="flex min-w-0 flex-col gap-1.5">
        <label htmlFor={ids.numero} className="text-[13px] font-medium">
          Número
        </label>
        <select
          id={ids.numero}
          value={numero}
          onChange={(e) => {
            setNumero(e.target.value);
            if (apoio.contaId === e.target.value) setApoio({ ...apoio, contaId: "" });
          }}
          className={cn(campo, "w-full border px-3 text-sm")}
        >
          {conectados.map((n) => (
            <option key={n.id} value={n.id}>
              {nomeNumero(n)}
            </option>
          ))}
        </select>
      </div>

      <div className="flex min-w-0 flex-col gap-1.5">
        <label htmlFor={ids.nome} className="text-[13px] font-medium">
          Nome do grupo
        </label>
        <Input
          id={ids.nome}
          value={nome}
          maxLength={NOME_MAX}
          onChange={(e) => setNome(e.target.value)}
          aria-invalid={erros.nome ? true : undefined}
          aria-describedby={erros.nome ? `${ids.nome}-erro` : `${ids.nome}-ajuda`}
          className={campo}
        />
        {erros.nome ? (
          <MensagemErro id={`${ids.nome}-erro`}>{erros.nome}</MensagemErro>
        ) : (
          <span id={`${ids.nome}-ajuda`} className="text-xs text-subtle">
            O grupo sai com este nome exato, sem numeração.
          </span>
        )}
      </div>

      <div className="flex min-w-0 flex-col gap-1.5">
        <label htmlFor={ids.descricao} className="text-[13px] font-medium">
          Descrição{" "}
          <span className="font-mono text-xs font-normal tabular-nums text-subtle">
            {descricao.length}/{DESCRICAO_MAX}
          </span>
        </label>
        <Textarea
          id={ids.descricao}
          value={descricao}
          onChange={(e) => setDescricao(e.target.value)}
          aria-invalid={erros.descricao ? true : undefined}
          aria-describedby={erros.descricao ? `${ids.descricao}-erro` : undefined}
          className="min-h-[88px] rounded-lg bg-sunken text-sm"
        />
        {erros.descricao && (
          <MensagemErro id={`${ids.descricao}-erro`}>{erros.descricao}</MensagemErro>
        )}
      </div>

      <div className="flex min-w-0 flex-col gap-1.5">
        <label htmlFor={ids.foto} className="text-[13px] font-medium">
          Foto
        </label>
        {active && (
          <EnvioMidia
            workspaceId={active.id}
            inputId={ids.foto}
            aceitos="image/png,image/jpeg"
            limite={FOTO_LIMITE}
            conferir={(f) => (mediaKindCampanha(f) === "image" ? "image" : null)}
            midia={foto}
            onMidia={setFoto}
            onEnviando={setEnviandoFoto}
          />
        )}
      </div>

      <div className="flex flex-wrap gap-x-6 gap-y-3">
        <label className="flex cursor-pointer items-center gap-2 text-sm">
          <Checkbox
            checked={soAdminsEnviam}
            onCheckedChange={(v) => setSoAdminsEnviam(v === true)}
          />
          Só admins enviam
        </label>
        <label className="flex cursor-pointer items-center gap-2 text-sm">
          <Checkbox
            checked={soAdminsEditam}
            onCheckedChange={(v) => setSoAdminsEditam(v === true)}
          />
          Só admins editam
        </label>
      </div>

      <CampoApoio
        numeros={conectados.filter((n) => n.id !== numero)}
        valor={apoio}
        onValor={setApoio}
        erro={erros.apoio ?? null}
      />

      <p className="text-[13px] text-muted-foreground">{RITMO}</p>

      {erro && <MensagemErro alerta>{erro}</MensagemErro>}
      <div className="flex flex-wrap justify-end gap-2">
        <DialogClose asChild>
          <BotaoSecundario type="button">Cancelar</BotaoSecundario>
        </DialogClose>
        <BotaoPrincipal
          type="button"
          carregando={enviando}
          disabled={enviandoFoto || !numero}
          onClick={() => void criar()}
        >
          Criar
        </BotaoPrincipal>
      </div>
    </div>
  );
}

function Espera({ id }: { id: string }) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const queryClient = useQueryClient();
  const [passou, setPassou] = useState(false);
  useEffect(() => {
    const t = window.setTimeout(() => setPassou(true), PRAZO_MS);
    return () => window.clearTimeout(t);
  }, []);
  const leitura = useQuery({
    queryKey: ["criacao-grupo", workspaceId, id],
    queryFn: () => getGroupCreate(workspaceId!, id),
    enabled: Boolean(workspaceId),
    retry: false,
    refetchInterval: (q) => {
      const estado = q.state.data?.estado;
      return passou || estado === "ready" || estado === "failed" ? false : LEITURA_MS;
    },
  });
  const estado = leitura.data?.estado;
  // Pronto: a lista de grupos dos números relê e o grupo novo aparece nela.
  useEffect(() => {
    if (estado !== "ready") return;
    void queryClient.invalidateQueries({ queryKey: ["wa-groups", workspaceId] });
    void queryClient.invalidateQueries({ queryKey: ["disparo-grupos", workspaceId] });
  }, [estado, queryClient, workspaceId]);

  let corpo;
  if (estado === "ready") {
    corpo = (
      <Aviso tom="sucesso" role="status">
        <p>{PRONTO}</p>
      </Aviso>
    );
  } else if (estado === "failed") {
    corpo = (
      <Aviso tom="erro" role="alert">
        <p>{FALHOU}</p>
      </Aviso>
    );
  } else if (passou) {
    corpo = (
      <Aviso tom="aviso" role="status">
        <p>{DEMORANDO}</p>
      </Aviso>
    );
  } else {
    corpo = (
      <div role="status" className="flex flex-col gap-1.5">
        <span className="flex items-center gap-2 text-[15px] font-medium">
          <Loader2 className="size-4 animate-spin motion-reduce:animate-none" aria-hidden />
          {CRIANDO}
        </span>
        <span className="text-[13px] text-muted-foreground">{PODE_FECHAR}</span>
      </div>
    );
  }

  return (
    <div className="flex min-w-0 flex-col gap-5">
      {corpo}
      {leitura.error && <MensagemErro alerta>{textoErro(leitura.error)}</MensagemErro>}
      <div className="flex justify-end">
        <DialogClose asChild>
          <BotaoSecundario type="button">Fechar</BotaoSecundario>
        </DialogClose>
      </div>
    </div>
  );
}
