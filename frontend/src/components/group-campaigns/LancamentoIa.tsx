// "Lançamento com live" do "Criar com IA" (B18c-2, Manywolf docs/recados-front.md:563-610; whatsapp-1.md:72-86;
// whatsapp-5.md; 03-FLUXO 8): a equipe manda o material e a IA monta a campanha inteira em rascunho, por fases,
// seguindo o manual de mensagens da Wolf. Obrigatórios: número, grupos, briefing, dia em que o grupo foi criado, dia e hora da live (no fuso do
// workspace), link da live e tom; o resto é opcional (MaterialLancamento). A espera lê a cada 4 s, até 5 min, com a
// etapa do ai_plan. Pronto abre o editor com a faixa da IA (Manter e Descartar). A IA nunca agenda.
import { useId, useState } from "react";
import { Link } from "@tanstack/react-router";
import { Check, Loader2 } from "lucide-react";

import { DialogClose } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Campo, CampoTexto, Segmentado } from "@/components/flows/panels/PanelBase";
import { tamanho } from "@/components/flows/panels/painel";
import { EscolhaGrupos } from "@/components/group-campaigns/EscolhaGrupos";
import {
  MaterialLancamento,
  type Envio,
  type MidiaLancamento,
} from "@/components/group-campaigns/MaterialLancamento";
import { descricaoValida } from "@/components/group-campaigns/descricaoMidia";
import { MAX_GRUPOS } from "@/components/group-campaigns/rotulos";
import { SeletorRotacao } from "@/components/group-campaigns/SeletorRotacao";
import {
  BotaoPrincipal,
  BotaoSecundario,
  Esqueleto,
  EstadoErro,
  MensagemErro,
  SemPermissao,
  campo,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useWaNumbers } from "@/hooks/useGroups";
import { useLancamentoIa, type EtapaLancamento } from "@/hooks/useLancamentoIa";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, messageFor, type PedidoLancamentoIa, type TomCampanhaIa } from "@/lib/api";

const ids_ = (...xs: (string | false | undefined)[]) => xs.filter(Boolean).join(" ") || undefined;
const MAX_BRIEFING = 8_000;
const MAX_LINK = 2_048;
const ESPERA =
  "Costuma levar de 1 a 5 minutos. Você pode fechar: a campanha aparece em rascunho na lista quando ficar pronta.";
const DEMORANDO =
  "A geração está demorando. Você pode fechar; a campanha aparece em rascunho quando ficar pronta.";
const ERROS = {
  grupos: `Escolha de 1 a ${MAX_GRUPOS} grupos.`,
  briefing: "Escreva o briefing (até 8.000 caracteres).",
  criado: "Escolha o dia em que o grupo foi criado, até o dia da live.",
  live: "Escolha a live entre amanhã e daqui a 60 dias, com a hora.",
  liveUrl: "O link da live precisa começar com https:// e ter até 2.048 caracteres, sem espaço.",
  ofertaUrl:
    "O link da oferta precisa começar com https:// e ter até 2.048 caracteres, sem espaço.",
  ofertaFim: "Preencha o dia e a hora do fim da oferta, ou deixe os dois vazios.",
  ofertaDepois: "O fim da oferta precisa ser depois do início da live.",
  enviando: "Espere os arquivos terminarem de enviar.",
  midiasFalhas: "Remova as mídias que não foram enviadas.",
  descricoes: "Descreva cada mídia em 1 a 200 caracteres.",
};

const hojeNoFuso = (fuso: string) =>
  new Intl.DateTimeFormat("en-CA", {
    timeZone: fuso,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date());
const somarDias = (dia: string, n: number) => {
  const d = new Date(`${dia}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
};
const linkValido = (v: string) => /^https:\/\/[^\s/?#]+\S*$/.test(v) && v.length <= MAX_LINK;
const DIA = /^\d{4}-\d{2}-\d{2}$/;
const HORA = /^\d{2}:\d{2}$/;

const textoEtapa = (e: EtapaLancamento) =>
  e.etapa === "lendo"
    ? "Lendo o material"
    : e.etapa === "ficha"
      ? "Ficha da oferta pronta"
      : `Escrevendo as mensagens: ${e.prontas} ${e.prontas === 1 ? "pronta" : "prontas"}`;

// O estado dos campos mora aqui, acima das fases: "Tentar de novo" volta ao formulário preenchido (com os arquivos já
// enviados). O conteúdo desmonta quando a janela fecha, e fechar começa do zero. A janela e o hook são do CriarComIa.
export function LancamentoIaConteudo({
  ia,
  onFechar,
}: {
  ia: ReturnType<typeof useLancamentoIa>;
  onFechar: () => void;
}) {
  const f = useFormulario();
  const { estado } = ia;
  const anuncio =
    estado.fase === "lendo"
      ? textoEtapa(estado.etapa)
      : estado.fase === "demorando"
        ? DEMORANDO
        : "";

  let corpo;
  if (estado.fase === "lendo" || estado.fase === "demorando") {
    corpo = (
      <div className="flex flex-col gap-5">
        {estado.fase === "lendo" ? (
          <Etapas etapa={estado.etapa} />
        ) : (
          <p className="text-[15px]">{DEMORANDO}</p>
        )}
        {estado.fase === "lendo" && <p className="text-[13px] text-muted-foreground">{ESPERA}</p>}
        {ia.erroCancelar && <MensagemErro alerta>{ia.erroCancelar}</MensagemErro>}
        <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
          <BotaoSecundario
            type="button"
            carregando={ia.cancelando}
            onClick={() => void ia.cancelar(onFechar)}
            className="text-muted-foreground hover:border-destructive hover:text-destructive"
          >
            Cancelar geração
          </BotaoSecundario>
          <DialogClose asChild>
            <BotaoSecundario type="button" disabled={ia.cancelando}>
              Fechar
            </BotaoSecundario>
          </DialogClose>
        </div>
      </div>
    );
  } else if (estado.fase === "falhou") {
    corpo = (
      <div className="flex flex-col gap-5">
        <MensagemErro alerta>{estado.mensagem}</MensagemErro>
        <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
          <DialogClose asChild>
            <BotaoSecundario type="button">Fechar</BotaoSecundario>
          </DialogClose>
          <BotaoPrincipal type="button" onClick={ia.reiniciar}>
            Tentar de novo
          </BotaoPrincipal>
        </div>
      </div>
    );
  } else if (estado.fase === "parado" && estado.erro?.code === "42501") {
    corpo = <SemPermissao texto={estado.erro.message} />;
  } else {
    corpo = (
      <Formulario
        f={f}
        enviando={estado.fase === "enviando"}
        erro={estado.fase === "parado" ? estado.erro : null}
        onGerar={(p) => void ia.gerar(p)}
      />
    );
  }
  return (
    <>
      <span role="status" className="sr-only">
        {anuncio}
      </span>
      {corpo}
    </>
  );
}

// As três etapas da geração, em ordem: feita (marca), a atual (girando) e a que falta (apagada).
function Etapas({ etapa }: { etapa: EtapaLancamento }) {
  const atual = etapa.etapa === "lendo" ? 0 : etapa.etapa === "ficha" ? 1 : 2;
  const passos = [
    "Lendo o material",
    "Ficha da oferta pronta",
    etapa.etapa === "fases" ? textoEtapa(etapa) : "Escrevendo as mensagens",
  ];
  return (
    <ol aria-label="Etapas da geração" className="flex flex-col gap-3 py-2">
      {passos.map((p, i) => (
        <li
          key={i}
          aria-current={i === atual ? "step" : undefined}
          className={cn(
            "flex items-center gap-3 text-[15px]",
            i > atual && "text-subtle",
            i === atual && "font-medium",
          )}
        >
          <span
            className={cn(
              "grid size-7 shrink-0 place-items-center rounded-full",
              i < atual && "bg-success-soft text-success",
              i === atual && "bg-lavender text-primary",
              i > atual && "bg-muted",
            )}
          >
            {i < atual ? (
              <Check className="size-4" strokeWidth={2} aria-hidden />
            ) : i === atual ? (
              <Loader2 className="size-4 animate-spin" strokeWidth={1.8} aria-hidden />
            ) : null}
          </span>
          <p>{p}</p>
        </li>
      ))}
    </ol>
  );
}

function Formulario({
  f: campos,
  enviando,
  erro,
  onGerar,
}: {
  f: ReturnType<typeof useFormulario>;
  enviando: boolean;
  erro: ApiError | null;
  onGerar: (p: PedidoLancamentoIa) => void;
}) {
  const { active } = useWorkspace();
  const fuso = active?.timezone ?? "America/Sao_Paulo";
  const hoje = hojeNoFuso(fuso);
  const amanha = somarDias(hoje, 1);
  const ultimoDia = somarDias(hoje, 60);
  const numeros = useWaNumbers();
  const conectados = numeros.accounts.filter((a) => a.status === "connected");
  const ids = {
    criado: useId(),
    liveDia: useId(),
    liveHora: useId(),
    liveUrl: useId(),
    ofertaUrl: useId(),
    ofertaDia: useId(),
    ofertaHora: useId(),
    fuso: useId(),
  };
  const f = { ...campos, numero: campos.numero || (conectados[0]?.id ?? "") };
  const liveOk =
    DIA.test(f.liveDia) && f.liveDia >= amanha && f.liveDia <= ultimoDia && HORA.test(f.liveHora);
  const ofertaPreenchida = f.ofertaDia !== "" || f.ofertaHora !== "";
  const ofertaCompleta = DIA.test(f.ofertaDia) && HORA.test(f.ofertaHora);
  const midiasProntas = f.midias.filter((m) => m.assetId);
  const v = {
    grupos: f.grupos.length >= 1 && f.grupos.length <= MAX_GRUPOS,
    briefing: tamanho(f.briefing.trim()) >= 1 && tamanho(f.briefing.trim()) <= MAX_BRIEFING,
    criado: DIA.test(f.criado) && (!DIA.test(f.liveDia) || f.criado <= f.liveDia),
    live: liveOk,
    liveUrl: linkValido(f.liveUrl.trim()),
    ofertaUrl: f.ofertaUrl.trim() === "" || linkValido(f.ofertaUrl.trim()),
    ofertaFim: !ofertaPreenchida || ofertaCompleta,
    ofertaDepois:
      !ofertaCompleta || !liveOk || `${f.ofertaDia}T${f.ofertaHora}` > `${f.liveDia}T${f.liveHora}`,
    enviando: f.pdf?.progresso == null && f.midias.every((m) => m.progresso === null),
    midiasFalhas: f.midias.every((m) => m.progresso !== null || m.assetId),
    descricoes: midiasProntas.every((m) => descricaoValida(m.descricao)),
  };
  const valido = Object.values(v).every(Boolean) && Boolean(f.numero);
  const mostra = (k: keyof typeof v) => (f.tentou && !v[k] ? ERROS[k] : null);

  if (numeros.loading) {
    return (
      <div className="flex flex-col gap-3" role="status" aria-label="Carregando números">
        <Esqueleto className="h-[42px] rounded-lg" />
        <Esqueleto className="h-[160px] rounded-lg" />
      </div>
    );
  }
  if (numeros.error) {
    return (
      <EstadoErro
        texto={numeros.error instanceof ApiError ? numeros.error.message : messageFor(null)}
        onTentar={numeros.retry}
      />
    );
  }
  if (conectados.length === 0 || !active) {
    return (
      <div className="flex flex-col items-start gap-3">
        <p className="text-[15px]">Conecte um número em Canais para gerar um lançamento.</p>
        <BotaoSecundario asChild className="h-9 px-3 text-[13px]">
          <Link to="/settings/channels">Ir para Canais</Link>
        </BotaoSecundario>
      </div>
    );
  }

  function gerar() {
    f.setTentou(true);
    if (!valido) return;
    onGerar({
      waAccountId: f.numero,
      groupIds: f.grupos,
      briefing: f.briefing.trim(),
      groupCreatedOn: f.criado,
      liveAt: `${f.liveDia}T${f.liveHora}:00`,
      liveUrl: f.liveUrl.trim(),
      tone: f.tom,
      transcript: f.transcricao.trim() || null,
      pdfAssetId: f.pdf?.assetId ?? null,
      media: midiasProntas.map((m) => ({ asset_id: m.assetId!, description: m.descricao.trim() })),
      offerUrl: f.ofertaUrl.trim() || null,
      offerEndsAt: ofertaCompleta ? `${f.ofertaDia}T${f.ofertaHora}:00` : null,
      rotationId: f.rotacao,
    });
  }

  return (
    <div className="flex min-w-0 flex-col gap-5">
      <fieldset disabled={enviando} className="flex min-w-0 flex-col gap-5">
        <EscolhaGrupos
          numeros={conectados}
          numero={f.numero}
          onNumero={(n) => {
            f.setNumero(n);
            // B19c: trocar o número limpa o grupo automático escolhido.
            f.setRotacao(null);
          }}
          escolhidos={f.grupos}
          onEscolhidos={f.setGrupos}
        />
        {mostra("grupos") && <MensagemErro>{mostra("grupos")}</MensagemErro>}
        <SeletorRotacao numero={f.numero} valor={f.rotacao} onValor={f.setRotacao} />
        <CampoTexto
          rotulo="Briefing"
          valor={f.briefing}
          onChange={f.setBriefing}
          max={MAX_BRIEFING}
          erro={tamanho(f.briefing) > MAX_BRIEFING ? ERROS.briefing : null}
          readOnly={false}
          linhas={6}
          variaveis={false}
          ajuda="O produto, a oferta, o público e o que o lançamento precisa dizer."
        />
        {f.tentou && tamanho(f.briefing.trim()) === 0 && (
          <MensagemErro>{ERROS.briefing}</MensagemErro>
        )}

        <div className="grid gap-4 sm:grid-cols-[minmax(0,1fr)_minmax(0,1.4fr)]">
          <Campo rotulo="Dia em que o grupo foi criado" erro={mostra("criado")}>
            {(erroId) => (
              <Input
                id={ids.criado}
                type="date"
                max={DIA.test(f.liveDia) ? f.liveDia : undefined}
                value={f.criado}
                onChange={(e) => f.setCriado(e.target.value)}
                aria-invalid={Boolean(mostra("criado")) || undefined}
                aria-describedby={erroId}
                aria-label="Dia em que o grupo foi criado"
                className={cn(campo, "font-mono text-sm")}
              />
            )}
          </Campo>
          <Campo
            rotulo="Dia e hora da live"
            erro={mostra("live")}
            extra={
              <span id={ids.fuso} className="font-mono text-[11px] font-normal text-subtle">
                {fuso}
              </span>
            }
          >
            {(erroId) => (
              <div className="flex gap-2">
                <Input
                  id={ids.liveDia}
                  type="date"
                  min={amanha}
                  max={ultimoDia}
                  value={f.liveDia}
                  onChange={(e) => f.setLiveDia(e.target.value)}
                  aria-invalid={Boolean(mostra("live")) || undefined}
                  aria-describedby={ids_(ids.fuso, erroId)}
                  aria-label="Dia da live"
                  className={cn(campo, "min-w-0 flex-1 font-mono text-sm")}
                />
                <Input
                  id={ids.liveHora}
                  type="time"
                  value={f.liveHora}
                  onChange={(e) => f.setLiveHora(e.target.value)}
                  aria-invalid={Boolean(mostra("live")) || undefined}
                  aria-describedby={ids_(ids.fuso, erroId)}
                  aria-label="Hora da live"
                  className={cn(campo, "w-[112px] shrink-0 font-mono text-sm")}
                />
              </div>
            )}
          </Campo>
        </div>

        <Campo rotulo="Link da live" erro={mostra("liveUrl")}>
          {(erroId) => (
            <Input
              id={ids.liveUrl}
              type="url"
              inputMode="url"
              placeholder="https://"
              value={f.liveUrl}
              maxLength={MAX_LINK + 1}
              onChange={(e) => f.setLiveUrl(e.target.value)}
              aria-invalid={Boolean(mostra("liveUrl")) || undefined}
              aria-describedby={erroId}
              aria-label="Link da live"
              className={cn(campo, "font-mono text-sm")}
            />
          )}
        </Campo>
        <Segmentado<TomCampanhaIa>
          rotulo="Tom"
          opcoes={[
            ["direto", "Direto"],
            ["animado", "Animado"],
            ["formal", "Formal"],
          ]}
          valor={f.tom}
          onChange={f.setTom}
        />

        <div className="flex flex-col gap-5 border-t pt-5">
          <div className="flex flex-col gap-1">
            <h3 className="text-[15px] font-semibold">Material e oferta</h3>
            <p className="text-xs text-subtle">Opcional. Quanto mais material, mais a IA acerta.</p>
          </div>
          <MaterialLancamento
            workspaceId={active.id}
            transcricao={f.transcricao}
            onTranscricao={f.setTranscricao}
            pdf={f.pdf}
            onPdf={f.setPdf}
            midias={f.midias}
            onMidias={f.setMidias}
            tentou={f.tentou}
          />
          {(mostra("enviando") ?? mostra("midiasFalhas") ?? mostra("descricoes")) && (
            <MensagemErro>
              {mostra("enviando") ?? mostra("midiasFalhas") ?? mostra("descricoes")}
            </MensagemErro>
          )}
          <Campo rotulo="Link da oferta" erro={mostra("ofertaUrl")}>
            {(erroId) => (
              <Input
                id={ids.ofertaUrl}
                type="url"
                inputMode="url"
                placeholder="https://"
                value={f.ofertaUrl}
                maxLength={MAX_LINK + 1}
                onChange={(e) => f.setOfertaUrl(e.target.value)}
                aria-invalid={Boolean(mostra("ofertaUrl")) || undefined}
                aria-describedby={erroId}
                aria-label="Link da oferta"
                className={cn(campo, "font-mono text-sm")}
              />
            )}
          </Campo>
          <Campo
            rotulo="Fim da oferta"
            ajuda="Vazio: o dia seguinte ao da live, às 21:00."
            erro={mostra("ofertaFim") ?? mostra("ofertaDepois")}
          >
            {(erroId) => (
              <div className="flex gap-2 sm:max-w-[360px]">
                <Input
                  id={ids.ofertaDia}
                  type="date"
                  value={f.ofertaDia}
                  onChange={(e) => f.setOfertaDia(e.target.value)}
                  aria-invalid={Boolean(mostra("ofertaFim") ?? mostra("ofertaDepois")) || undefined}
                  aria-describedby={erroId}
                  aria-label="Dia do fim da oferta"
                  className={cn(campo, "min-w-0 flex-1 font-mono text-sm")}
                />
                <Input
                  id={ids.ofertaHora}
                  type="time"
                  value={f.ofertaHora}
                  onChange={(e) => f.setOfertaHora(e.target.value)}
                  aria-invalid={Boolean(mostra("ofertaFim") ?? mostra("ofertaDepois")) || undefined}
                  aria-describedby={erroId}
                  aria-label="Hora do fim da oferta"
                  className={cn(campo, "w-[112px] shrink-0 font-mono text-sm")}
                />
              </div>
            )}
          </Campo>
        </div>
        <p className="text-xs text-subtle">
          A IA segue o manual de mensagens da Wolf e monta a campanha em rascunho: você revisa e
          agenda.
        </p>
      </fieldset>
      {erro && <MensagemErro alerta>{erro.message}</MensagemErro>}
      <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
        <DialogClose asChild>
          <BotaoSecundario type="button" disabled={enviando}>
            Cancelar
          </BotaoSecundario>
        </DialogClose>
        <BotaoPrincipal type="button" carregando={enviando} onClick={gerar}>
          Gerar
        </BotaoPrincipal>
      </div>
    </div>
  );
}

function useFormulario() {
  const [numero, setNumero] = useState("");
  const [grupos, setGrupos] = useState<string[]>([]);
  const [briefing, setBriefing] = useState("");
  const [criado, setCriado] = useState("");
  const [liveDia, setLiveDia] = useState("");
  const [liveHora, setLiveHora] = useState("20:00");
  const [liveUrl, setLiveUrl] = useState("");
  const [tom, setTom] = useState<TomCampanhaIa>("direto");
  const [transcricao, setTranscricao] = useState("");
  const [pdf, setPdf] = useState<Envio | null>(null);
  const [midias, setMidias] = useState<MidiaLancamento[]>([]);
  const [ofertaUrl, setOfertaUrl] = useState("");
  const [ofertaDia, setOfertaDia] = useState("");
  const [ofertaHora, setOfertaHora] = useState("");
  const [rotacao, setRotacao] = useState<string | null>(null);
  const [tentou, setTentou] = useState(false);
  return {
    numero,
    setNumero,
    grupos,
    setGrupos,
    briefing,
    setBriefing,
    criado,
    setCriado,
    liveDia,
    setLiveDia,
    liveHora,
    setLiveHora,
    liveUrl,
    setLiveUrl,
    tom,
    setTom,
    transcricao,
    setTranscricao,
    pdf,
    setPdf,
    midias,
    setMidias,
    ofertaUrl,
    setOfertaUrl,
    ofertaDia,
    setOfertaDia,
    ofertaHora,
    setOfertaHora,
    rotacao,
    setRotacao,
    tentou,
    setTentou,
  };
}
