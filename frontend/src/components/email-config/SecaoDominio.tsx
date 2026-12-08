// Domínio de envio: a linha de email_domains é lida ao abrir (todo membro), sem chamar a Edge. Só o admin cadastra,
// verifica e remove (mw-email-domain); uma ação de cada vez. Enquanto o status não é final, a tela relê a linha a cada
// minuto (o worker confere sozinho; contrato da B5.2d). DMARC missing: faixa de aviso que não bloqueia.
// Remoção (B5.4g e B5.4g2): em "removing" o Remover tenta concluir de novo e o Verificar some; 429 trava o Remover pelo
// Retry-After (30 s sem o header), com a contagem; 502 relê a linha (o domínio pode ficar "Removendo").
import { useEffect, useId, useRef, useState, type FormEvent, type RefObject } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Check, Copy, RefreshCw } from "lucide-react";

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
import {
  Aviso,
  BotaoConfirmar,
  BotaoPrincipal,
  BotaoSecundario,
  CardWf,
  Esqueleto,
  EstadoErro,
  Etiqueta,
  MensagemErro,
  PecaAoAdmin,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import {
  ApiError,
  EMAIL_LOAD_FALLBACK,
  emailDomainAction,
  getEmailDomain,
  type EmailDomain,
  type EmailDomainError,
  type EmailDomainRecord,
} from "@/lib/api";
import { ERRO_DOMINIO_SUMIU, avisoDmarc, dataHora, statusDominio } from "./rotulos";

const FINAIS = ["verified", "failed"];
const REMOVER =
  "Remover o domínio de envio? Enquanto a remoção termina (até 10 min), campanhas não podem ser agendadas e envios em andamento ficam pausados. Depois, será preciso cadastrar outro domínio para enviar campanhas.";
const ESPERA_PADRAO_S = 30;
const JANELA = "max-w-[440px] rounded-panel border-0 bg-card shadow-modal";

const mensagem = (err: unknown) =>
  err instanceof ApiError
    ? err.message
    : "Não deu para concluir agora. Tente de novo em instantes.";

export function SecaoDominio({
  workspaceId,
  timeZone,
  admin,
}: {
  workspaceId: string;
  timeZone: string;
  admin: boolean;
}) {
  const queryClient = useQueryClient();
  const chave = ["email-domain", workspaceId];
  const dominio = useQuery({
    queryKey: chave,
    queryFn: () => getEmailDomain(workspaceId),
    retry: false,
    refetchInterval: (q) =>
      q.state.data && !FINAIS.includes(q.state.data.status) ? 60_000 : false,
  });
  const [acao, setAcao] = useState<"create" | "verify" | "remove" | null>(null);
  const emCurso = useRef(false);
  const [erro, setErro] = useState<string | null>(null);
  // 429 no remover: segundos que faltam para liberar o botão
  const [espera, setEspera] = useState(0);
  useEffect(() => {
    if (espera <= 0) return;
    const t = window.setTimeout(() => setEspera((s) => s - 1), 1000);
    return () => window.clearTimeout(t);
  }, [espera]);
  // Depois de remover: o foco vai para o campo de cadastro (admin) ou para o título da seção.
  const [focar, setFocar] = useState(false);
  const campoRef = useRef<HTMLInputElement>(null);
  const tituloRef = useRef<HTMLHeadingElement>(null);

  // Uma chamada de cada vez: o ref barra o clique duplo antes de a tela redesenhar. Depois, relê a linha.
  async function executar(qual: "create" | "verify" | "remove", nome?: string) {
    if (emCurso.current) return false;
    emCurso.current = true;
    setAcao(qual);
    setErro(null);
    try {
      await emailDomainAction(workspaceId, qual, nome);
      if (qual === "remove") setFocar(true);
      return true;
    } catch (err) {
      setErro(mensagem(err));
      if (qual === "remove" && err instanceof ApiError && err.code === "429") {
        setEspera((err as EmailDomainError).retryAfter ?? ESPERA_PADRAO_S);
      }
      return false;
    } finally {
      await queryClient.invalidateQueries({ queryKey: chave });
      emCurso.current = false;
      setAcao(null);
    }
  }

  const d = dominio.data;
  useEffect(() => {
    if (!focar || d || dominio.isFetching) return;
    (campoRef.current ?? tituloRef.current)?.focus();
    setFocar(false);
  }, [focar, d, dominio.isFetching]);
  let corpo;
  if (dominio.isPending) {
    corpo = (
      <div className="flex flex-col gap-3" role="status" aria-label="Carregando o domínio de envio">
        <Esqueleto className="h-6 w-48 rounded-md" />
        <Esqueleto className="h-[120px] rounded-xl" />
      </div>
    );
  } else if (dominio.error) {
    corpo = (
      <EstadoErro
        texto={dominio.error instanceof ApiError ? dominio.error.message : EMAIL_LOAD_FALLBACK}
        onTentar={() => void dominio.refetch()}
      />
    );
  } else if (!d) {
    corpo = admin ? (
      <FormCadastro
        campoRef={campoRef}
        ocupado={acao !== null}
        cadastrando={acao === "create"}
        onCadastrar={(nome) => executar("create", nome)}
      />
    ) : (
      <p className="text-[15px] text-muted-foreground">
        Nenhum domínio de envio cadastrado.{" "}
        <PecaAoAdmin>Só o admin do workspace cadastra o domínio de envio.</PecaAoAdmin>
      </p>
    );
  } else {
    corpo = (
      <Dominio
        d={d}
        timeZone={timeZone}
        admin={admin}
        acao={acao}
        espera={espera}
        onVerificar={() => void executar("verify")}
        onRemover={() => executar("remove")}
      />
    );
  }

  return (
    <CardWf
      role="region"
      aria-labelledby="dominio-titulo"
      className="flex flex-col gap-5 rounded-panel p-[clamp(20px,4vw,28px)]"
    >
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h2
          id="dominio-titulo"
          ref={tituloRef}
          tabIndex={-1}
          className="text-[17px] font-semibold outline-none"
        >
          Domínio de envio
        </h2>
        {d && (
          <BotaoSecundario
            className="h-9 gap-2 px-3 text-[13px]"
            carregando={dominio.isFetching}
            disabled={acao !== null}
            onClick={() => void dominio.refetch()}
          >
            <RefreshCw
              className={cn("size-3.5", dominio.isFetching && "animate-spin")}
              aria-hidden
            />
            Atualizar
          </BotaoSecundario>
        )}
      </div>
      {d?.dmarc_status === "missing" && (
        <Aviso tom="aviso" role="status">
          <span>{avisoDmarc(d.name)}</span>
        </Aviso>
      )}
      {corpo}
      {erro && <MensagemErro alerta>{erro}</MensagemErro>}
    </CardWf>
  );
}

function FormCadastro({
  campoRef,
  ocupado,
  cadastrando,
  onCadastrar,
}: {
  campoRef: RefObject<HTMLInputElement | null>;
  ocupado: boolean;
  cadastrando: boolean;
  onCadastrar: (nome: string) => Promise<boolean>;
}) {
  const id = useId();
  const [nome, setNome] = useState("");

  async function enviar(e: FormEvent) {
    e.preventDefault();
    if (await onCadastrar(nome.trim())) setNome("");
  }

  return (
    <form className="flex flex-col gap-2" onSubmit={(e) => void enviar(e)}>
      <label htmlFor={`${id}-dominio`} className="text-[13px] font-medium">
        Domínio
      </label>
      <p id={`${id}-ajuda`} className="text-pretty text-[13px] text-muted-foreground">
        Um por workspace. Depois de cadastrar, publique no DNS os registros que vão aparecer aqui.
      </p>
      <div className="flex flex-wrap gap-2">
        <input
          ref={campoRef}
          id={`${id}-dominio`}
          value={nome}
          onChange={(e) => setNome(e.target.value)}
          placeholder="news.suaempresa.com.br"
          autoComplete="off"
          spellCheck={false}
          aria-describedby={`${id}-ajuda`}
          className={cn(
            "min-w-0 flex-[1_1_240px] border px-3 font-mono text-sm outline-none focus-visible:ring-1 focus-visible:ring-ring",
            campo,
          )}
        />
        <BotaoPrincipal
          type="submit"
          disabled={ocupado || !nome.trim()}
          carregando={cadastrando}
          textoCarregando="Cadastrando"
        >
          Cadastrar
        </BotaoPrincipal>
      </div>
    </form>
  );
}

function Dominio({
  d,
  timeZone,
  admin,
  acao,
  espera,
  onVerificar,
  onRemover,
}: {
  d: EmailDomain;
  timeZone: string;
  admin: boolean;
  acao: "create" | "verify" | "remove" | null;
  espera: number;
  onVerificar: () => void;
  onRemover: () => Promise<boolean>;
}) {
  const st = statusDominio(d.status);
  return (
    <div className="flex flex-col gap-5">
      <div className="flex flex-wrap items-center gap-x-4 gap-y-2">
        <span className="min-w-0 font-mono text-[15px] [overflow-wrap:anywhere]">{d.name}</span>
        <Etiqueta tom={st.tom}>
          <span className="sr-only">Situação: </span>
          {st.rotulo}
        </Etiqueta>
        <span className="text-[13px] text-muted-foreground">
          Última conferência:{" "}
          {d.last_checked_at ? (
            <time dateTime={d.last_checked_at} className="font-mono text-xs text-foreground">
              {dataHora(d.last_checked_at, timeZone)}
            </time>
          ) : (
            "ainda não conferido"
          )}
        </span>
      </div>

      {d.last_error === ERRO_DOMINIO_SUMIU && (
        <Aviso tom="erro">
          <span>{d.last_error}</span>
        </Aviso>
      )}

      <Registros registros={d.records} />

      {admin ? (
        <div className="flex flex-wrap items-center justify-end gap-2">
          {espera > 0 && (
            <span className="mr-auto text-[13px] text-muted-foreground">
              Tente de novo em <span className="font-mono text-xs">{espera} s</span>
            </span>
          )}
          <ConfirmarRemover
            ocupado={acao !== null || espera > 0}
            removendo={acao === "remove"}
            onRemover={onRemover}
          />
          {/* Em "removing" o verify não faz nada (200 com called_provider false): o botão some. */}
          {d.status !== "removing" && (
            <BotaoPrincipal
              disabled={acao !== null}
              carregando={acao === "verify"}
              textoCarregando="Verificando"
              onClick={onVerificar}
            >
              Verificar
            </BotaoPrincipal>
          )}
        </div>
      ) : (
        <PecaAoAdmin>Só o admin do workspace verifica e remove o domínio de envio.</PecaAoAdmin>
      )}
    </div>
  );
}

function ConfirmarRemover({
  ocupado,
  removendo,
  onRemover,
}: {
  ocupado: boolean;
  removendo: boolean;
  onRemover: () => Promise<boolean>;
}) {
  const [aberta, setAberta] = useState(false);
  // Removido: o foco vai para o cadastro (a seção cuida); a janela não devolve o foco ao botão, que sumiu.
  const removido = useRef(false);
  async function confirmar() {
    removido.current = await onRemover();
    setAberta(false);
  }
  return (
    <AlertDialog open={aberta} onOpenChange={(v) => !removendo && setAberta(v)}>
      <AlertDialogTrigger asChild>
        <BotaoSecundario
          disabled={ocupado}
          className="text-muted-foreground hover:border-destructive hover:text-destructive"
        >
          Remover
        </BotaoSecundario>
      </AlertDialogTrigger>
      <AlertDialogContent
        className={JANELA}
        onCloseAutoFocus={(e) => {
          if (removido.current) e.preventDefault();
          removido.current = false;
        }}
      >
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Remover o domínio
          </AlertDialogTitle>
          <AlertDialogDescription>{REMOVER}</AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel className="rounded-lg" disabled={removendo}>
            Cancelar
          </AlertDialogCancel>
          {/* Sem AlertDialogAction: ele fecharia a janela antes de a remoção terminar. */}
          <BotaoConfirmar destrutivo carregando={removendo} onClick={() => void confirmar()}>
            Remover
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}

// Da largura md para cima, tabela com rolagem interna (.rolagem-wf); abaixo disso, um cartão por registro.
function Registros({ registros }: { registros: EmailDomainRecord[] }) {
  if (registros.length === 0) {
    return (
      <p className="text-[13px] text-muted-foreground">
        Os registros DNS aparecem aqui assim que o cadastro terminar.
      </p>
    );
  }
  const temPrioridade = registros.some((r) => r.priority !== undefined);
  return (
    <div className="flex flex-col gap-2">
      <h3 className="text-[13px] font-semibold">Registros DNS para publicar</h3>
      <ul className="flex flex-col rounded-xl border md:hidden" aria-label="Registros DNS">
        {registros.map((r, i) => (
          <li key={i} className="flex flex-col gap-2 border-b px-4 py-3 last:border-b-0">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <span className="font-mono text-xs font-medium">
                {r.type}
                {r.priority !== undefined && ` · prioridade ${r.priority}`}
              </span>
              <Etiqueta tom={statusDominio(r.status).tom}>
                {statusDominio(r.status).rotulo}
              </Etiqueta>
            </div>
            <dl className="grid grid-cols-[auto_minmax(0,1fr)] gap-x-3 gap-y-1 text-[13px]">
              <dt className="font-mono text-[11px] leading-5 text-subtle">nome</dt>
              <dd className="min-w-0 font-mono text-xs [overflow-wrap:anywhere]">{r.name}</dd>
              <dt className="font-mono text-[11px] leading-5 text-subtle">valor</dt>
              <dd className="flex min-w-0 items-start gap-2">
                <span className="min-w-0 flex-1 font-mono text-xs [overflow-wrap:anywhere]">
                  {r.value}
                </span>
                <Copiar texto={r.value} rotulo={`${r.type} ${r.name}`} />
              </dd>
              <dt className="font-mono text-[11px] leading-5 text-subtle">ttl</dt>
              <dd className="font-mono text-xs">{r.ttl}</dd>
            </dl>
          </li>
        ))}
      </ul>
      <div className="rolagem-wf hidden overflow-x-auto rounded-xl border md:block">
        <table className="w-full text-left text-[13px]">
          <thead className="border-b bg-sunken font-mono text-[11px] text-subtle">
            <tr>
              <th scope="col" className="px-3 py-2 font-normal">
                tipo
              </th>
              <th scope="col" className="px-3 py-2 font-normal">
                nome
              </th>
              <th scope="col" className="px-3 py-2 font-normal">
                valor
              </th>
              {temPrioridade && (
                <th scope="col" className="px-3 py-2 font-normal">
                  prioridade
                </th>
              )}
              <th scope="col" className="px-3 py-2 font-normal">
                ttl
              </th>
              <th scope="col" className="px-3 py-2 font-normal">
                situação
              </th>
            </tr>
          </thead>
          <tbody>
            {registros.map((r, i) => (
              <tr key={i} className="border-b align-top last:border-b-0">
                <td className="px-3 py-2.5 font-mono text-xs">{r.type}</td>
                <td className="max-w-[200px] px-3 py-2.5 font-mono text-xs [overflow-wrap:anywhere]">
                  {r.name}
                </td>
                <td className="px-3 py-2.5">
                  <div className="flex items-start gap-2">
                    <span className="min-w-0 max-w-[320px] flex-1 font-mono text-xs [overflow-wrap:anywhere]">
                      {r.value}
                    </span>
                    <Copiar texto={r.value} rotulo={`${r.type} ${r.name}`} />
                  </div>
                </td>
                {temPrioridade && (
                  <td className="px-3 py-2.5 font-mono text-xs">{r.priority ?? ""}</td>
                )}
                <td className="px-3 py-2.5 font-mono text-xs">{r.ttl}</td>
                <td className="px-3 py-2.5">
                  <Etiqueta tom={statusDominio(r.status).tom} className="whitespace-nowrap">
                    {statusDominio(r.status).rotulo}
                  </Etiqueta>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}

function Copiar({ texto, rotulo }: { texto: string; rotulo: string }) {
  const [copiado, setCopiado] = useState(false);
  async function copiar() {
    try {
      await navigator.clipboard.writeText(texto);
      setCopiado(true);
      setTimeout(() => setCopiado(false), 2000);
    } catch {
      setCopiado(false);
    }
  }
  return (
    <button
      type="button"
      onClick={() => void copiar()}
      aria-label={`Copiar o valor do registro ${rotulo}`}
      className={cn(
        "inline-flex h-7 shrink-0 cursor-pointer items-center gap-1 rounded-md border border-border-strong bg-card px-2 text-xs font-medium hover:border-primary",
        foco,
      )}
    >
      {copiado ? (
        <Check className="size-3.5 text-success" aria-hidden />
      ) : (
        <Copy className="size-3.5" aria-hidden />
      )}
      <span aria-live="polite">{copiado ? "Copiado" : "Copiar"}</span>
    </button>
  );
}
