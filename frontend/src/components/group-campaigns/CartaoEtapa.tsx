// Cartão de uma mensagem da campanha (03-FLUXO 8): resumo com tipo, dia e horário; aberto, o tipo, o conteúdo, o dia e
// horário (fuso do workspace) e "Marcar todos". Duplicar e apagar (com confirmação). Travado (com disparo ou fora de
// pending) não edita e mostra o resultado: status da mensagem, motivo do disparo, status por grupo e votos da enquete.
import { useId, useState } from "react";
import { Copy, Lock, Trash2 } from "lucide-react";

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
import { Textarea } from "@/components/ui/textarea";
import {
  BotaoConfirmar,
  BotaoSecundario,
  CardWf,
  Etiqueta,
  MensagemErro,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { EnvioMidia } from "@/components/broadcasts/EnvioMidia";
import {
  ENQUETE_VAZIA,
  EnqueteCampos,
  PreviaEnquete,
  REGRA_ENQUETE,
  enqueteParaEnviar,
  regraNoCampo,
} from "@/components/broadcasts/Enquete";
import {
  MOTIVO_FALHA,
  MOTIVO_PAUSA,
  dataHora,
  instanteNoFuso,
  localNoFuso,
  previaTexto,
  statusGrupo,
} from "@/components/broadcasts/rotulos";
import {
  HORARIO_PASSOU,
  LEGENDA_MAX,
  MOTIVO_FALHA_GRUPO,
  TEXTO_MAX,
  TIPOS,
  enqueteDaEtapa,
  rotuloTipo,
  statusEtapa,
  travada,
  type TipoEtapa,
} from "@/components/group-campaigns/rotulos";
import {
  MEDIA_ACEITOS_CAMPANHA,
  MEDIA_LIMITE_CAMPANHA,
  mediaKindCampanha,
  type EtapaGrupo,
  type MediaKind,
} from "@/lib/api";

const JANELA = "max-w-[440px] rounded-panel border-0 bg-card shadow-modal";

export function CartaoEtapa({
  etapa,
  numero,
  timeZone,
  workspaceId,
  editavel,
  podeDuplicar,
  aberto,
  passou,
  problema,
  erroBanco,
  nomeMidia,
  onAbrir,
  onFechar,
  onMudar,
  onCampos,
  onMidiaEnviada,
  onDuplicar,
  onApagar,
}: {
  etapa: EtapaGrupo;
  numero: number;
  timeZone: string;
  workspaceId: string;
  editavel: boolean;
  podeDuplicar: boolean;
  aberto: boolean;
  passou: boolean;
  problema: string | null;
  erroBanco: string | null;
  nomeMidia: string | null;
  onAbrir: () => void;
  onFechar: () => void;
  onMudar: (e: EtapaGrupo) => void;
  /** Muda só estes campos na versão atual do cartão (para respostas que chegam depois, como o fim do envio da mídia). */
  onCampos: (campos: Partial<EtapaGrupo>) => void;
  onMidiaEnviada: (assetId: string, nome: string) => void;
  onDuplicar: () => void;
  onApagar: () => void;
}) {
  const titulo = `Mensagem ${numero}`;
  const st = statusEtapa(etapa.status);
  const mostrarResultado = travada(etapa);

  return (
    <li>
      <CardWf
        className={cn(
          "flex flex-col gap-4 p-5",
          passou && "shadow-[var(--shadow-card),0_0_0_1.5px_hsl(var(--destructive))]",
        )}
        aria-label={titulo}
        role="group"
      >
        <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
          <div className="flex min-w-0 flex-wrap items-center gap-x-3 gap-y-1">
            <span className="text-[15px] font-semibold">{rotuloTipo(etapa.kind)}</span>
            {etapa.sendAt && !Number.isNaN(Date.parse(etapa.sendAt)) && (
              <time dateTime={etapa.sendAt} className="font-mono text-[13px] text-muted-foreground">
                {dataHora(etapa.sendAt, timeZone)}
              </time>
            )}
            {mostrarResultado && <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>}
            {mostrarResultado && (
              <Lock className="size-3.5 text-subtle" strokeWidth={1.6} aria-label="Travada" />
            )}
          </div>
          <div className="flex items-center gap-1">
            {editavel && !aberto && (
              <BotaoSecundario type="button" className="h-8 px-3 text-[13px]" onClick={onAbrir}>
                Editar
              </BotaoSecundario>
            )}
            {podeDuplicar && (
              <button
                type="button"
                onClick={onDuplicar}
                aria-label={`Duplicar a ${titulo.toLowerCase()}`}
                className={cn(
                  "grid size-8 place-items-center rounded-lg hover:bg-primary/[0.04]",
                  foco,
                )}
              >
                <Copy className="size-4" strokeWidth={1.6} aria-hidden />
              </button>
            )}
            {editavel && <Apagar titulo={titulo} onApagar={onApagar} />}
          </div>
        </div>

        {passou && <p className="text-[13px] font-medium text-destructive">{HORARIO_PASSOU}</p>}

        {aberto && editavel ? (
          <Formulario
            etapa={etapa}
            timeZone={timeZone}
            workspaceId={workspaceId}
            nomeMidia={nomeMidia}
            onMudar={onMudar}
            onCampos={onCampos}
            onMidiaEnviada={onMidiaEnviada}
          />
        ) : (
          <Resumo etapa={etapa} nomeMidia={nomeMidia} />
        )}

        {/* #338: com o cartão aberto, a regra da enquete fica só junto do campo quando ele a mostra (com o
            aria-describedby); aqui ela aparece antes de começar a preencher e com o cartão fechado. */}
        {problema &&
          !(
            aberto &&
            editavel &&
            etapa.kind === "poll" &&
            problema === REGRA_ENQUETE &&
            regraNoCampo(enqueteDaEtapa(etapa))
          ) && <MensagemErro>{problema}</MensagemErro>}
        {erroBanco && <MensagemErro alerta>{erroBanco}</MensagemErro>}
        {aberto && editavel && (
          <BotaoSecundario
            type="button"
            className="h-8 self-end px-3 text-[13px]"
            onClick={onFechar}
          >
            Fechar
          </BotaoSecundario>
        )}

        {mostrarResultado && <Resultado etapa={etapa} />}
      </CardWf>
    </li>
  );
}

function Resumo({ etapa, nomeMidia }: { etapa: EtapaGrupo; nomeMidia: string | null }) {
  if (etapa.kind === "poll") {
    const e = enqueteParaEnviar(enqueteDaEtapa(etapa));
    return (
      <div className="text-sm">
        <PreviaEnquete enquete={e} marcarTodos={etapa.mentionAll} />
      </div>
    );
  }
  const texto = previaTexto(etapa.body ?? "", etapa.mentionAll);
  return (
    <div className="flex flex-col gap-1.5 text-sm">
      {etapa.kind !== "text" && etapa.mediaAssetId && (
        <span className="font-mono text-xs text-subtle [overflow-wrap:anywhere]">
          {nomeMidia ?? rotuloTipo(etapa.kind)}
        </span>
      )}
      {texto && (
        <p className="line-clamp-12 whitespace-pre-wrap [overflow-wrap:anywhere]">{texto}</p>
      )}
    </div>
  );
}

function Formulario({
  etapa,
  timeZone,
  workspaceId,
  nomeMidia,
  onMudar,
  onCampos,
  onMidiaEnviada,
}: {
  etapa: EtapaGrupo;
  timeZone: string;
  workspaceId: string;
  nomeMidia: string | null;
  onMudar: (e: EtapaGrupo) => void;
  /** Muda só estes campos na versão atual do cartão (para respostas que chegam depois, como o fim do envio da mídia). */
  onCampos: (campos: Partial<EtapaGrupo>) => void;
  onMidiaEnviada: (assetId: string, nome: string) => void;
}) {
  const ids = { texto: useId(), quando: useId(), midia: useId() };
  const kind = etapa.kind as TipoEtapa;
  const comMidia = kind === "image" || kind === "video" || kind === "audio";
  const max = kind === "text" || kind === "audio" ? TEXTO_MAX : LEGENDA_MAX;
  const body = etapa.body ?? "";
  const horario = etapa.sendAt ? localNoFuso(new Date(etapa.sendAt), timeZone) : "";

  // Trocar o tipo limpa o que não serve ao tipo novo (arquivo e enquete).
  function trocarTipo(novo: TipoEtapa) {
    if (novo === kind) return;
    onMudar({
      ...etapa,
      kind: novo,
      mediaAssetId: null,
      body: novo === "poll" ? null : etapa.body,
      pollQuestion: novo === "poll" ? (etapa.pollQuestion ?? "") : null,
      pollOptions: novo === "poll" ? (etapa.pollOptions ?? ENQUETE_VAZIA.opcoes) : null,
      pollMulti: novo === "poll" ? etapa.pollMulti : false,
    });
  }

  return (
    <div className="flex flex-col gap-5">
      <fieldset className="flex flex-col gap-2">
        <legend className="pb-1.5 text-[13px] font-medium">Tipo</legend>
        <div className="flex flex-wrap gap-x-4 gap-y-2 text-sm">
          {TIPOS.map(([v, r]) => (
            <label key={v} className="flex cursor-pointer items-center gap-2">
              <input
                type="radio"
                name={`tipo-${etapa.id}`}
                checked={kind === v}
                onChange={() => trocarTipo(v)}
                className="size-4 accent-[hsl(var(--primary))]"
              />
              {r}
            </label>
          ))}
        </div>
      </fieldset>

      {kind === "poll" ? (
        <EnqueteCampos
          valor={enqueteDaEtapa(etapa)}
          onValor={(v) =>
            onMudar({
              ...etapa,
              pollQuestion: v.pergunta,
              pollOptions: v.opcoes,
              pollMulti: v.multi,
            })
          }
        />
      ) : (
        <div className="flex flex-col gap-3">
          {comMidia && (
            <EnvioMidia
              workspaceId={workspaceId}
              inputId={ids.midia}
              aceitos={MEDIA_ACEITOS_CAMPANHA[kind as MediaKind]}
              limite={MEDIA_LIMITE_CAMPANHA}
              conferir={(f) => {
                const k = mediaKindCampanha(f);
                return k === kind ? k : null;
              }}
              midia={
                etapa.mediaAssetId
                  ? {
                      assetId: etapa.mediaAssetId,
                      nome: nomeMidia ?? rotuloTipo(kind),
                      tipo: kind as MediaKind,
                    }
                  : null
              }
              onMidia={(m) => {
                if (m) onMidiaEnviada(m.assetId, m.nome);
                // O envio termina depois: muda só a mídia, sem levar de volta o cartão de quando o arquivo foi escolhido.
                onCampos({ mediaAssetId: m?.assetId ?? null });
              }}
              onEnviando={() => {}}
            />
          )}
          <div className="flex flex-col gap-1.5">
            <span className="flex items-end justify-between gap-3">
              <label htmlFor={ids.texto} className="text-[13px] font-medium">
                {comMidia ? "Legenda" : "Texto"}
              </label>
              <span className="font-mono text-xs tabular-nums text-subtle">
                {body.length.toLocaleString("pt-BR")}/{max.toLocaleString("pt-BR")}
              </span>
            </span>
            <Textarea
              id={ids.texto}
              value={body}
              maxLength={max}
              rows={4}
              onChange={(e) => onMudar({ ...etapa, body: e.target.value })}
              className="rounded-lg bg-sunken"
            />
          </div>
        </div>
      )}

      <div className="flex flex-col gap-1.5">
        <label htmlFor={ids.quando} className="text-[13px] font-medium">
          Dia e horário <span className="font-mono text-xs font-normal">({timeZone})</span>
        </label>
        <input
          id={ids.quando}
          type="datetime-local"
          value={horario}
          onChange={(e) =>
            onMudar({ ...etapa, sendAt: instanteNoFuso(e.target.value, timeZone) ?? "" })
          }
          className={cn(campo, "w-full border px-3 font-mono text-sm sm:w-auto")}
        />
      </div>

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
                name={`marcar-${etapa.id}`}
                checked={etapa.mentionAll === v}
                onChange={() => onMudar({ ...etapa, mentionAll: v as boolean })}
                className="size-4 accent-[hsl(var(--primary))]"
              />
              {r as string}
            </label>
          ))}
        </div>
      </fieldset>
    </div>
  );
}

function Apagar({ titulo, onApagar }: { titulo: string; onApagar: () => void }) {
  const [aberto, setAberto] = useState(false);
  return (
    <AlertDialog open={aberto} onOpenChange={setAberto}>
      <AlertDialogTrigger asChild>
        <button
          type="button"
          aria-label={`Apagar a ${titulo.toLowerCase()}`}
          className={cn(
            "grid size-8 place-items-center rounded-lg text-muted-foreground hover:bg-destructive-soft hover:text-destructive",
            foco,
          )}
        >
          <Trash2 className="size-4" strokeWidth={1.6} aria-hidden />
        </button>
      </AlertDialogTrigger>
      <AlertDialogContent className={JANELA}>
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Apagar a {titulo.toLowerCase()}?
          </AlertDialogTitle>
          <AlertDialogDescription>A mensagem sai da campanha.</AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel className="rounded-lg">Voltar</AlertDialogCancel>
          <BotaoConfirmar
            destrutivo
            onClick={() => {
              setAberto(false);
              onApagar();
            }}
          >
            Apagar mensagem
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}

// Resultado da mensagem que já saiu (F10): o motivo do disparo, os grupos (status e motivo da falha pelo error_code) e,
// na enquete com leitura ativa, os votos por opção e quantas pessoas votaram. Quem votou nunca aparece.
function Resultado({ etapa }: { etapa: EtapaGrupo }) {
  const b = etapa.broadcast;
  const motivo =
    (b?.status === "paused" && b.pauseReason && MOTIVO_PAUSA[b.pauseReason]) ||
    (b?.status === "failed" && b.failedReason && MOTIVO_FALHA[b.failedReason]) ||
    null;
  const ativa = etapa.kind === "poll" && etapa.leitura === "ativa";
  return (
    <div className="flex flex-col gap-3 border-t pt-4">
      {motivo && <p className="text-[13px] text-muted-foreground">{motivo}</p>}
      {etapa.grupos.length > 0 && (
        <ul className="flex flex-col" aria-label="Grupos da mensagem">
          {etapa.grupos.map((g) => {
            const sg = statusGrupo(g.status);
            const codigo = g.partes.find((p) => p.errorCode)?.errorCode ?? null;
            const falha = codigo ? MOTIVO_FALHA_GRUPO[codigo] : null;
            return (
              <li
                key={g.groupId}
                className="flex flex-wrap items-center gap-x-3 gap-y-1 border-b py-2 text-sm last:border-b-0"
              >
                <span className="min-w-0 flex-[1_1_200px] [overflow-wrap:anywhere]">
                  {g.subject ?? "Grupo sem nome"}
                </span>
                <Etiqueta tom={sg.tom}>{sg.rotulo}</Etiqueta>
                {falha && (
                  <span className="basis-full text-[13px] text-muted-foreground">{falha}</span>
                )}
              </li>
            );
          })}
        </ul>
      )}
      {ativa && (
        <div className="flex flex-col gap-2">
          <ul className="flex flex-col" aria-label="Votos por opção">
            {(etapa.votos ?? []).map((v, i) => (
              <li
                key={i}
                className="border-b py-2 text-sm last:border-b-0 [overflow-wrap:anywhere]"
              >
                {v.opcao}:{" "}
                <span className="font-mono tabular-nums">{v.total.toLocaleString("pt-BR")}</span>{" "}
                {v.total === 1 ? "voto" : "votos"}
              </li>
            ))}
          </ul>
          <p className="text-sm text-muted-foreground">
            {!etapa.votantes ? (
              "Ninguém votou ainda."
            ) : (
              <>
                <span className="font-mono tabular-nums">
                  {etapa.votantes.toLocaleString("pt-BR")}
                </span>
                {etapa.votantes === 1 ? " pessoa votou" : " pessoas votaram"}
              </>
            )}
          </p>
        </div>
      )}
    </div>
  );
}
