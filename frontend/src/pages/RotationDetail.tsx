// Detalhe do grupo automático (03-FLUXO 7c, B19a, B19b e B19d): status, "Copiar link", estado da criação, número de
// apoio (só o tipo e os 4 últimos dígitos), cliques de 7 dias e a fila de grupos com o estado de cada um. Admin e
// editor: Editar, Pausar e Voltar. O convite e o jid nunca vêm; o telefone do apoio também não.
import { useState } from "react";
import { Link } from "@tanstack/react-router";
import { ChevronLeft, Users } from "lucide-react";

import {
  Aviso,
  BotaoSecundario,
  CardWf,
  Esqueleto,
  EstadoErro,
  Etiqueta,
  MensagemErro,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { dataHora } from "@/components/whatsapp/rotulos";
import { LinkDoGrupo } from "@/components/groups/CopiarLink";
import { FormularioRotacao } from "@/components/groups/FormularioRotacao";
import {
  CRIACAO,
  SEM_APOIO,
  TEXTO_STATUS,
  estadoGrupo,
  statusRotacao,
} from "@/components/groups/rotulosRotacao";
import {
  usePausarRotacao,
  usePodeConfigurarRotacao,
  useRotacao,
} from "@/components/groups/useRotacoes";
import { useWaNumbers } from "@/hooks/useGroups";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, messageFor, type Rotacao } from "@/lib/api";

const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));
const numero = (n: number) => n.toLocaleString("pt-BR");
const hora = (iso: string, timeZone: string) =>
  new Intl.DateTimeFormat("pt-BR", { hour: "2-digit", minute: "2-digit", timeZone }).format(
    new Date(iso),
  );

export function RotationDetailPage({ id }: { id: string }) {
  const { active } = useWorkspace();
  return <Detalhe key={`${active?.id ?? ""}:${id}`} id={id} />;
}

function Voltar() {
  return (
    <Link
      to="/groups/rotations"
      className={cn(
        "inline-flex items-center gap-1 self-start rounded-sm text-sm text-muted-foreground hover:text-foreground",
        foco,
      )}
    >
      <ChevronLeft className="size-4" strokeWidth={1.6} aria-hidden />
      Grupos automáticos
    </Link>
  );
}

function Detalhe({ id }: { id: string }) {
  const r = useRotacao(id);
  const numeros = useWaNumbers();
  const [editando, setEditando] = useState(false);

  let corpo;
  if (r.isPending || (editando && numeros.loading)) {
    corpo = (
      <div
        className="flex flex-col gap-4"
        role="status"
        aria-busy="true"
        aria-label="Carregando o grupo automático"
      >
        <Esqueleto className="h-10 w-2/3 rounded-lg" />
        <Esqueleto className="h-[120px] rounded-card" />
        <Esqueleto className="h-[240px] rounded-card" />
      </div>
    );
  } else if (r.error) {
    const code = r.error instanceof ApiError ? r.error.code : null;
    corpo =
      code === "42501" ? (
        <SemPermissao texto={textoErro(r.error)} />
      ) : code === "P0002" ? (
        // Não encontrado não se resolve tentando de novo: só o texto e o caminho de volta.
        <Aviso tom="erro" role="alert">
          <p>{textoErro(r.error)}</p>
        </Aviso>
      ) : (
        <EstadoErro texto={textoErro(r.error)} onTentar={() => void r.refetch()} />
      );
  } else if (editando) {
    corpo = (
      <FormularioRotacao
        inicial={r.data}
        numeros={numeros.accounts}
        onCancelar={() => setEditando(false)}
        onSalvo={() => setEditando(false)}
      />
    );
  } else {
    corpo = <Conteudo r={r.data} onEditar={() => setEditando(true)} />;
  }

  return (
    <div className="mx-auto flex w-full max-w-[1020px] flex-col gap-6">
      <Voltar />
      {corpo}
    </div>
  );
}

function Conteudo({ r, onEditar }: { r: Rotacao; onEditar: () => void }) {
  const pode = usePodeConfigurarRotacao();
  const { active } = useWorkspace();
  const timeZone = active?.timezone ?? "America/Sao_Paulo";
  const pausar = usePausarRotacao(r.id);
  const [erro, setErro] = useState<string | null>(null);
  const st = statusRotacao(r.status);
  const pausado = r.status === "paused";

  async function alternar() {
    setErro(null);
    try {
      await pausar.mutateAsync(!pausado);
    } catch (err) {
      setErro(textoErro(err));
    }
  }

  const apoio =
    r.apoioTipo === "telefone"
      ? `Número de apoio: telefone final ${r.apoioFinal ?? ""}`
      : r.apoioTipo === "conta"
        ? `Número de apoio: número conectado final ${r.apoioFinal ?? ""}`
        : null;

  return (
    <>
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div className="flex min-w-0 flex-col gap-2">
          <h1 className="font-display text-[clamp(30px,5vw,40px)] font-normal leading-[1.1] tracking-[-0.02em] text-title [overflow-wrap:anywhere]">
            {r.nome}
          </h1>
          <Etiqueta tom={st.tom} className="self-start">
            {st.rotulo}
          </Etiqueta>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          {pode && (
            <>
              <BotaoSecundario type="button" onClick={onEditar}>
                Editar
              </BotaoSecundario>
              <BotaoSecundario
                type="button"
                carregando={pausar.isPending}
                onClick={() => void alternar()}
              >
                {pausado ? "Voltar" : "Pausar"}
              </BotaoSecundario>
            </>
          )}
        </div>
      </div>
      {/* B39: o link de entrada <base>/g/<loja>/<nome> em texto, ao lado do Copiar link. */}
      <section aria-label="Link de entrada" className="min-w-0">
        <LinkDoGrupo rotationId={r.id} nome={r.nome} />
      </section>

      {erro && <MensagemErro alerta>{erro}</MensagemErro>}
      {TEXTO_STATUS[r.status] && (
        <Aviso tom={r.status === "paused_account" ? "erro" : "aviso"} role="status">
          <p>{TEXTO_STATUS[r.status]}</p>
        </Aviso>
      )}

      <CardWf className="grid gap-5 p-5 sm:grid-cols-3">
        <section className="flex flex-col gap-1.5" aria-label="Criação">
          <p className="text-[15px]">{CRIACAO[r.criacao ?? ""] ?? "Criação: desligada"}</p>
          <p className="text-[13px] text-muted-foreground">
            Criados nas últimas 24 h:{" "}
            <span className="font-mono tabular-nums text-foreground">{numero(r.criados24h)}</span>
          </p>
          {r.proximaCriacao && (
            <p className="text-[13px] text-muted-foreground">
              Próxima criação depois de{" "}
              <span className="font-mono tabular-nums text-foreground">
                {hora(r.proximaCriacao, timeZone)}
              </span>
            </p>
          )}
        </section>
        <section className="flex flex-col gap-1.5" aria-label="Número de apoio">
          {apoio ? (
            <p className="text-[15px]">{apoio}</p>
          ) : (
            <div className="flex flex-col items-start gap-2">
              <p className="text-[13px] text-destructive">{SEM_APOIO}</p>
              {pode && (
                <BotaoSecundario type="button" className="h-8 px-3 text-[13px]" onClick={onEditar}>
                  Editar
                </BotaoSecundario>
              )}
            </div>
          )}
        </section>
        <section className="flex flex-col gap-1.5" aria-label="Cliques em 7 dias">
          <h2 className="text-[13px] font-medium text-muted-foreground">Cliques em 7 dias</h2>
          <p className="text-[15px]">
            Pessoas: <span className="font-mono tabular-nums">{numero(r.cliquesPessoa)}</span>
          </p>
          <p className="text-[15px]">
            Robôs: <span className="font-mono tabular-nums">{numero(r.cliquesRobo)}</span>
          </p>
        </section>
      </CardWf>

      <section className="flex flex-col gap-3" aria-labelledby="rotacao-grupos">
        <h2 id="rotacao-grupos" className="text-[19px] font-semibold">
          Grupos
        </h2>
        {r.grupos.length === 0 ? (
          <CardWf className="flex items-center gap-3 p-5 text-sm text-muted-foreground">
            <Users className="size-5 shrink-0 text-subtle" strokeWidth={1.6} aria-hidden />
            Nenhum grupo ainda. Os grupos aparecem aqui quando o número criar o primeiro.
          </CardWf>
        ) : (
          <CardWf className="overflow-hidden p-0">
            <ol aria-label="Grupos do grupo automático">
              {r.grupos.map((g) => {
                const e = estadoGrupo(g.estado);
                return (
                  <li
                    key={g.posicao}
                    className="flex flex-wrap items-center gap-x-4 gap-y-1.5 border-b px-5 py-3.5 last:border-b-0"
                  >
                    <span className="w-8 font-mono text-xs tabular-nums text-subtle">
                      {g.posicao}
                    </span>
                    <span className="min-w-0 flex-[1_1_180px] font-medium [overflow-wrap:anywhere]">
                      {g.nome ?? `${r.nome} ${g.posicao}`}
                    </span>
                    <Etiqueta tom={e.tom}>{e.rotulo}</Etiqueta>
                    <span className="flex flex-wrap gap-x-4 gap-y-1 text-xs text-subtle">
                      <span>
                        {g.membros === null ? (
                          "Sem contagem"
                        ) : (
                          <>
                            Membros:{" "}
                            <span className="font-mono tabular-nums">{numero(g.membros)}</span>
                          </>
                        )}
                      </span>
                      {g.contadoEm && (
                        <span>
                          Contado em{" "}
                          <span className="font-mono tabular-nums">
                            {dataHora(g.contadoEm, timeZone)}
                          </span>
                        </span>
                      )}
                      <span>Convite ok: {g.conviteOk ? "sim" : "não"}</span>
                    </span>
                  </li>
                );
              })}
            </ol>
          </CardWf>
        )}
      </section>
    </>
  );
}
