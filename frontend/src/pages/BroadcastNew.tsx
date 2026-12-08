// Novo disparo (03-FLUXO 8b): número conectado → grupos desse número → texto ou mídia com legenda → "Marcar todos" →
// agora ou agendar (no fuso do workspace) → revisão com o ritmo → Confirmar, que abre o detalhe do disparo criado.
// Sem enquete (entra com a B9). "Agora" manda o horário do Confirmar + 2 min (o banco exige de 2 min a 60 dias).
import { useId, useRef, useState } from "react";
import { Link, useNavigate } from "@tanstack/react-router";
import { Smartphone } from "lucide-react";

import { Checkbox } from "@/components/ui/checkbox";
import { Textarea } from "@/components/ui/textarea";
import {
  BotaoPrincipal,
  BotaoSecundario,
  CabecalhoPagina,
  CardWf,
  Destaque,
  Esqueleto,
  EstadoErro,
  EstadoVazio,
  ListaEsqueleto,
  MensagemErro,
  SemPermissao,
  campo,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { perfilAlemDoTelefone, telefone } from "@/components/whatsapp/rotulos";
import { EnvioMidia, type MidiaEnviada } from "@/components/broadcasts/EnvioMidia";
import {
  ENQUETE_VAZIA,
  EnqueteCampos,
  PreviaEnquete,
  enqueteParaEnviar,
  enqueteValida,
} from "@/components/broadcasts/Enquete";
import {
  AGORA_NOTA,
  TEXTO_MAX,
  dataHora,
  instanteNoFuso,
  localNoFuso,
  previaTexto,
  ritmo,
} from "@/components/broadcasts/rotulos";
import { useCriarDisparo, useGruposDoNumero, usePodeDisparar } from "@/hooks/useDisparos";
import { useWaNumbers } from "@/hooks/useGroups";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, messageFor } from "@/lib/api";

// "Agora": o banco exige pelo menos 2 min contados pelo relógio dele (now() + 2 min, comparação estrita); 2 min exatos
// a partir do clique chegam lá sempre um pouco antes e seriam recusados. A folga de 30 s cobre a viagem e o relógio.
const AGORA_MS = 150_000;
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));

export function BroadcastNewPage() {
  const numeros = useWaNumbers();
  const pode = usePodeDisparar();
  const conectados = numeros.accounts.filter((a) => a.status === "connected");

  let corpo;
  if (numeros.loading) {
    corpo = <ListaEsqueleto linhas={3} rotulo="Carregando números" />;
  } else if (!pode) {
    corpo = <SemPermissao texto={messageFor("42501")} />;
  } else if (numeros.error) {
    corpo =
      numeros.error instanceof ApiError && numeros.error.code === "42501" ? (
        <SemPermissao texto={messageFor("42501")} />
      ) : (
        <EstadoErro texto={textoErro(numeros.error)} onTentar={numeros.retry} />
      );
  } else if (conectados.length === 0) {
    corpo = (
      <EstadoVazio
        icone={Smartphone}
        texto="Conecte um número em Canais."
        acao={
          <BotaoPrincipal asChild>
            <Link to="/settings/channels">Ir para Canais</Link>
          </BotaoPrincipal>
        }
      />
    );
  } else {
    corpo = <Formulario numeros={conectados} timeZone={numeros.timeZone} />;
  }

  return (
    <div className="mx-auto flex w-full max-w-[760px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Grupos VIP"
        titulo={
          <>
            Novo <Destaque>disparo</Destaque>
          </>
        }
        apoio="Uma mensagem para vários grupos de um número."
      />
      {corpo}
    </div>
  );
}

type Numero = { id: string; phone: string | null; profile_name: string | null };

function Formulario({ numeros, timeZone }: { numeros: Numero[]; timeZone: string }) {
  const { active } = useWorkspace();
  const navigate = useNavigate();
  const criar = useCriarDisparo();
  const ids = { numero: useId(), texto: useId(), quando: useId() };
  const [numero, setNumero] = useState(numeros[0]?.id ?? "");
  const [escolhidos, setEscolhidos] = useState<string[]>([]);
  const [texto, setTexto] = useState("");
  const [midia, setMidia] = useState<MidiaEnviada | null>(null);
  const [enviando, setEnviando] = useState(false);
  // Conteúdo: texto (ou mídia com legenda) ou enquete; com enquete, texto e mídia somem.
  const [tipo, setTipo] = useState<"mensagem" | "enquete">("mensagem");
  const [enquete, setEnquete] = useState(ENQUETE_VAZIA);
  const comEnquete = tipo === "enquete";
  const [marcarTodos, setMarcarTodos] = useState(false);
  const [agora, setAgora] = useState(true);
  const [horario, setHorario] = useState(() =>
    localNoFuso(new Date(Date.now() + 60 * 60_000), timeZone),
  );
  const [revisando, setRevisando] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  const grupos = useGruposDoNumero(numero || null);

  const nomeNumero = (n?: Numero) =>
    n ? (n.phone ? telefone(n.phone) : (n.profile_name ?? "Número")) : "";
  const agendado = agora ? null : instanteNoFuso(horario, timeZone);
  const valido =
    Boolean(numero) &&
    escolhidos.length > 0 &&
    (comEnquete
      ? enqueteValida(enquete)
      : (texto.trim().length > 0 || midia !== null) && texto.length <= TEXTO_MAX && !enviando) &&
    (agora || agendado !== null);

  // Um Confirmar de cada vez: o ref barra o clique duplo antes de a tela redesenhar (a RPC cria um disparo por chamada).
  const confirmando = useRef(false);
  async function confirmar() {
    if (confirmando.current) return;
    confirmando.current = true;
    setErro(null);
    // "Agora": horário do Confirmar + 2 min. Agendar: o horário escolhido; fora de 2 min a 60 dias, o 22023 do banco.
    const scheduledAt = agora ? new Date(Date.now() + AGORA_MS).toISOString() : agendado!;
    try {
      const id = await criar.mutateAsync({
        waAccountId: numero,
        groupIds: escolhidos,
        scheduledAt,
        text: comEnquete ? "" : texto,
        mentionAll: marcarTodos,
        mediaAssetId: comEnquete ? null : (midia?.assetId ?? null),
        poll: comEnquete ? enqueteParaEnviar(enquete) : null,
      });
      void navigate({ to: "/groups/broadcasts/$id", params: { id } });
    } catch (err) {
      setErro(textoErro(err));
      confirmando.current = false;
    }
  }

  if (revisando) {
    const n = numeros.find((x) => x.id === numero);
    const previa = previaTexto(texto, marcarTodos);
    return (
      <CardWf className="flex flex-col gap-5 rounded-panel p-[clamp(20px,4vw,32px)]">
        <h2 className="text-[17px] font-semibold">Revisão</h2>
        <dl className="grid gap-x-6 gap-y-3 text-sm sm:grid-cols-[160px_minmax(0,1fr)]">
          <dt className="text-muted-foreground">Número</dt>
          <dd className="font-mono">{nomeNumero(n)}</dd>
          <dt className="text-muted-foreground">Grupos</dt>
          <dd>
            <span className="font-mono tabular-nums">{escolhidos.length}</span>{" "}
            {escolhidos.length === 1 ? "grupo" : "grupos"}
          </dd>
          {comEnquete && (
            <>
              <dt className="text-muted-foreground">Enquete</dt>
              <dd>
                <PreviaEnquete enquete={enqueteParaEnviar(enquete)} marcarTodos={marcarTodos} />
              </dd>
            </>
          )}
          {!comEnquete && midia && (
            <>
              <dt className="text-muted-foreground">Arquivo</dt>
              <dd className="[overflow-wrap:anywhere]">{midia.nome}</dd>
            </>
          )}
          {!comEnquete && previa && (
            <>
              <dt className="text-muted-foreground">Mensagem</dt>
              <dd className="whitespace-pre-wrap [overflow-wrap:anywhere]">{previa}</dd>
            </>
          )}
          <dt className="text-muted-foreground">Quando</dt>
          <dd>{agora ? AGORA_NOTA : agendado ? dataHora(agendado, timeZone) : ""}</dd>
          <dt className="text-muted-foreground">Ritmo</dt>
          <dd>{ritmo(escolhidos.length)}</dd>
        </dl>
        {erro && <MensagemErro alerta>{erro}</MensagemErro>}
        <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
          <BotaoSecundario
            type="button"
            disabled={criar.isPending}
            onClick={() => {
              setRevisando(false);
              setErro(null);
            }}
          >
            Voltar e editar
          </BotaoSecundario>
          <BotaoPrincipal
            type="button"
            carregando={criar.isPending}
            onClick={() => void confirmar()}
          >
            Confirmar
          </BotaoPrincipal>
        </div>
      </CardWf>
    );
  }

  return (
    <CardWf className="flex flex-col gap-6 rounded-panel p-[clamp(20px,4vw,32px)]">
      <div className="flex flex-col gap-1.5">
        <label htmlFor={ids.numero} className="text-[13px] font-medium">
          Número
        </label>
        <select
          id={ids.numero}
          value={numero}
          onChange={(e) => {
            setNumero(e.target.value);
            setEscolhidos([]);
          }}
          className={cn(campo, "w-full border px-3 text-sm")}
        >
          {numeros.map((n) => (
            <option key={n.id} value={n.id}>
              {nomeNumero(n)}
              {n.phone && perfilAlemDoTelefone(n) ? ` · ${perfilAlemDoTelefone(n)}` : ""}
            </option>
          ))}
        </select>
      </div>

      <fieldset className="flex min-w-0 flex-col gap-2">
        <legend className="pb-1.5 text-[13px] font-medium">
          Grupos{" "}
          <span className="font-mono text-xs font-normal text-subtle">
            {escolhidos.length} escolhidos
          </span>
        </legend>
        {grupos.loading ? (
          <div className="flex flex-col gap-2" role="status" aria-label="Carregando grupos">
            {Array.from({ length: 4 }).map((_, i) => (
              <Esqueleto key={i} className="h-9 rounded-lg" />
            ))}
          </div>
        ) : grupos.error ? (
          <EstadoErro texto={textoErro(grupos.error)} onTentar={grupos.retry} />
        ) : grupos.grupos.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhum grupo. Sincronize.</p>
        ) : (
          <>
            <ul className="flex max-h-[320px] flex-col overflow-y-auto rounded-lg border">
              {grupos.grupos.map((g) => {
                const marcado = escolhidos.includes(g.id);
                const id = `grupo-${g.id}`;
                return (
                  <li key={g.id} className="border-b last:border-b-0">
                    <label
                      htmlFor={id}
                      className="flex cursor-pointer items-center gap-3 px-3 py-2.5 text-sm hover:bg-primary/[0.04]"
                    >
                      <Checkbox
                        id={id}
                        checked={marcado}
                        onCheckedChange={(v) =>
                          setEscolhidos((atual) =>
                            v === true ? [...atual, g.id] : atual.filter((x) => x !== g.id),
                          )
                        }
                      />
                      <span className="min-w-0 flex-1 [overflow-wrap:anywhere]">
                        {g.subject ?? "Grupo sem nome"}
                      </span>
                      {g.size !== null && (
                        <span className="shrink-0 font-mono text-xs tabular-nums text-subtle">
                          {g.size.toLocaleString("pt-BR")}
                        </span>
                      )}
                    </label>
                  </li>
                );
              })}
            </ul>
            {grupos.hasMore && (
              <BotaoSecundario
                type="button"
                className="h-8 self-center px-3 text-[13px]"
                carregando={grupos.loadingMore}
                onClick={grupos.loadMore}
              >
                Carregar mais
              </BotaoSecundario>
            )}
          </>
        )}
      </fieldset>

      <fieldset className="flex flex-col gap-2">
        <legend className="pb-1.5 text-[13px] font-medium">Conteúdo</legend>
        <div className="flex flex-wrap gap-x-4 gap-y-2 text-sm">
          {(
            [
              ["mensagem", "Texto ou arquivo"],
              ["enquete", "Enquete"],
            ] as const
          ).map(([v, r]) => (
            <label key={v} className="flex cursor-pointer items-center gap-2">
              <input
                type="radio"
                name="conteudo"
                checked={tipo === v}
                onChange={() => setTipo(v)}
                className="size-4 accent-[hsl(var(--primary))]"
              />
              {r}
            </label>
          ))}
        </div>
      </fieldset>

      {comEnquete ? (
        <EnqueteCampos valor={enquete} onValor={setEnquete} />
      ) : (
        <div className="flex flex-col gap-1.5">
          <span className="flex items-end justify-between gap-3">
            <label htmlFor={ids.texto} className="text-[13px] font-medium">
              {midia ? "Legenda" : "Texto"}
            </label>
            <span
              className={cn(
                "font-mono text-xs tabular-nums",
                texto.length > TEXTO_MAX ? "text-destructive" : "text-subtle",
              )}
            >
              {texto.length.toLocaleString("pt-BR")}/{TEXTO_MAX.toLocaleString("pt-BR")}
            </span>
          </span>
          <Textarea
            id={ids.texto}
            value={texto}
            onChange={(e) => setTexto(e.target.value)}
            rows={5}
            aria-invalid={texto.length > TEXTO_MAX}
            className="rounded-lg bg-sunken"
          />
          {active && (
            <EnvioMidia
              workspaceId={active.id}
              midia={midia}
              onMidia={setMidia}
              onEnviando={setEnviando}
            />
          )}
        </div>
      )}

      <fieldset className="flex flex-col gap-2">
        <legend className="pb-1.5 text-[13px] font-medium">Marcar todos</legend>
        <div className="flex gap-4 text-sm">
          {[
            [false, "Não"],
            [true, "Sim"],
          ].map(([v, r]) => (
            <label key={String(v)} className="flex cursor-pointer items-center gap-2">
              <input
                type="radio"
                name="marcar-todos"
                checked={marcarTodos === v}
                onChange={() => setMarcarTodos(v as boolean)}
                className="size-4 accent-[hsl(var(--primary))]"
              />
              {r as string}
            </label>
          ))}
        </div>
        {marcarTodos &&
          (comEnquete ? (
            <div className="rounded-lg bg-sunken px-3 py-2 text-[13px]">
              <PreviaEnquete enquete={enqueteParaEnviar(enquete)} marcarTodos />
            </div>
          ) : (
            <p className="rounded-lg bg-sunken px-3 py-2 text-[13px] whitespace-pre-wrap [overflow-wrap:anywhere]">
              {previaTexto(texto, true)}
            </p>
          ))}
      </fieldset>

      <fieldset className="flex flex-col gap-2">
        <legend className="pb-1.5 text-[13px] font-medium">Quando</legend>
        <div className="flex gap-4 text-sm">
          {[
            [true, "Agora"],
            [false, "Agendar"],
          ].map(([v, r]) => (
            <label key={String(v)} className="flex cursor-pointer items-center gap-2">
              <input
                type="radio"
                name="quando"
                checked={agora === v}
                onChange={() => setAgora(v as boolean)}
                className="size-4 accent-[hsl(var(--primary))]"
              />
              {r as string}
            </label>
          ))}
        </div>
        {!agora && (
          <div className="flex flex-col gap-1.5">
            <label htmlFor={ids.quando} className="text-[13px] text-muted-foreground">
              Data e hora <span className="font-mono text-xs">({timeZone})</span>
            </label>
            <input
              id={ids.quando}
              type="datetime-local"
              value={horario}
              onChange={(e) => setHorario(e.target.value)}
              className={cn(campo, "w-full border px-3 font-mono text-sm sm:w-auto")}
            />
          </div>
        )}
      </fieldset>

      <BotaoPrincipal
        type="button"
        className="self-end"
        disabled={!valido}
        onClick={() => setRevisando(true)}
      >
        Revisar
      </BotaoPrincipal>
    </CardWf>
  );
}
