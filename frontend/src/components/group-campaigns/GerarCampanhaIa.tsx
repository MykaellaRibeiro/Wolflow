// "Sequência de mensagens" do "Criar com IA" (B18 + B18b, Manywolf docs/recados-front.md:173-234; whatsapp-5.md;
// 03-FLUXO 8): número conectado, grupos (1 a 50), briefing (1 a 8.000), link da página (opcional, https), quantidade de
// mensagens (1 a 30), início (de hoje a 30 dias, no fuso do workspace), período (1 a 30 dias) e tom. Os horários quem calcula é o sistema.
// Mesmo ciclo do "Gerar com IA" de fluxos (components/flows/GerarComIa.tsx): espera com progresso, até 120 s; done abre
// o editor; failed mostra o motivo com "Tentar de novo" e "Montar manualmente". Fechar para a leitura. A IA nunca agenda.
import { useId, useState } from "react";
import { Link } from "@tanstack/react-router";
import { Loader2 } from "lucide-react";

import { DialogClose } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { CampoTexto, Campo, Segmentado } from "@/components/flows/panels/PanelBase";
import { tamanho } from "@/components/flows/panels/painel";
import { EscolhaGrupos } from "@/components/group-campaigns/EscolhaGrupos";
import { MAX_GRUPOS } from "@/components/group-campaigns/rotulos";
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
import { useGerarCampanhaIa } from "@/hooks/useGerarCampanhaIa";
import { useWaNumbers } from "@/hooks/useGroups";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, messageFor, type TomCampanhaIa } from "@/lib/api";

const MAX_BRIEFING = 8_000;
const MAX_LINK = 2_048;
const MAX_MENSAGENS = 30;
const MAX_DIAS = 30;
const GERANDO = "Gerando a campanha. Costuma levar uns 25 segundos.";
const DEMORANDO =
  "A geração está demorando. Você pode fechar; a campanha aparece em rascunho quando ficar pronta.";
const ERROS = {
  grupos: `Escolha de 1 a ${MAX_GRUPOS} grupos.`,
  briefing: "Escreva o briefing (até 8.000 caracteres).",
  link: "O link precisa começar com https:// e ter até 2.048 caracteres, sem espaço.",
  mensagens: `Escolha de 1 a ${MAX_MENSAGENS} mensagens.`,
  inicio: "Escolha um início entre hoje e daqui a 30 dias.",
  dias: `Escolha de 1 a ${MAX_DIAS} dias.`,
};

/** Dia (AAAA-MM-DD) de agora no fuso, e somar dias a um dia. */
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
const inteiro = (v: string, min: number, max: number) =>
  /^\d+$/.test(v) && Number(v) >= min && Number(v) <= max;

// O estado dos campos mora aqui, acima das fases: "Tentar de novo" volta ao formulário preenchido. O conteúdo da janela
// desmonta quando ela fecha, e fechar começa do zero. A janela e o hook são do CriarComIa.
export function GerarCampanhaIaConteudo({
  ia,
  onMontarManual,
}: {
  ia: ReturnType<typeof useGerarCampanhaIa>;
  onMontarManual: () => void;
}) {
  const f = useFormulario();
  const { estado } = ia;
  // A região anunciada fica montada vazia: o leitor de tela ouve cada troca de fase.
  const anuncio = estado.fase === "lendo" ? GERANDO : estado.fase === "demorando" ? DEMORANDO : "";

  let corpo;
  if (estado.fase === "lendo") {
    corpo = (
      <div className="flex flex-col items-center gap-4 py-8 text-center">
        <Loader2 className="size-6 animate-spin text-primary" strokeWidth={1.8} aria-hidden />
        <p className="text-[15px]">{GERANDO}</p>
        <div role="progressbar" aria-label="Gerando a campanha" className="w-full max-w-[320px]">
          <Esqueleto className="h-1.5 rounded-full" />
        </div>
      </div>
    );
  } else if (estado.fase === "demorando") {
    corpo = (
      <div className="flex flex-col gap-5">
        <p className="text-[15px]">{DEMORANDO}</p>
        <div className="flex justify-end">
          <DialogClose asChild>
            <BotaoSecundario type="button" autoFocus>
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
          <BotaoSecundario type="button" onClick={onMontarManual}>
            Montar manualmente
          </BotaoSecundario>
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

function Formulario({
  f: campos,
  enviando,
  erro,
  onGerar,
}: {
  f: ReturnType<typeof useFormulario>;
  enviando: boolean;
  erro: ApiError | null;
  onGerar: (p: Parameters<ReturnType<typeof useGerarCampanhaIa>["gerar"]>[0]) => void;
}) {
  const { active } = useWorkspace();
  const fuso = active?.timezone ?? "America/Sao_Paulo";
  const hoje = hojeNoFuso(fuso);
  const ultimoDia = somarDias(hoje, 30);
  const numeros = useWaNumbers();
  const conectados = numeros.accounts.filter((a) => a.status === "connected");
  const ids = { link: useId(), mensagens: useId(), inicio: useId(), dias: useId() };
  const f = {
    ...campos,
    numero: campos.numero || (conectados[0]?.id ?? ""),
    inicio: campos.inicio || hoje,
  };
  const v = {
    grupos: f.grupos.length >= 1 && f.grupos.length <= MAX_GRUPOS,
    briefing: tamanho(f.briefing.trim()) >= 1 && tamanho(f.briefing.trim()) <= MAX_BRIEFING,
    link:
      f.link.trim() === "" ||
      (/^https:\/\/\S+$/.test(f.link.trim()) && f.link.trim().length <= MAX_LINK),
    mensagens: inteiro(f.mensagens, 1, MAX_MENSAGENS),
    inicio: /^\d{4}-\d{2}-\d{2}$/.test(f.inicio) && f.inicio >= hoje && f.inicio <= ultimoDia,
    dias: inteiro(f.dias, 1, MAX_DIAS),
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
  if (conectados.length === 0) {
    return (
      <div className="flex flex-col items-start gap-3">
        <p className="text-[15px]">Conecte um número em Canais para gerar uma campanha.</p>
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
      pageUrl: f.link.trim() || null,
      steps: Number(f.mensagens),
      startDate: f.inicio,
      days: Number(f.dias),
      tone: f.tom,
    });
  }

  return (
    <div className="flex min-w-0 flex-col gap-5">
      <fieldset disabled={enviando} className="flex min-w-0 flex-col gap-5">
        <EscolhaGrupos
          numeros={conectados}
          numero={f.numero}
          onNumero={f.setNumero}
          escolhidos={f.grupos}
          onEscolhidos={f.setGrupos}
        />
        {mostra("grupos") && <MensagemErro>{mostra("grupos")}</MensagemErro>}
        <CampoTexto
          rotulo="Briefing"
          valor={f.briefing}
          onChange={f.setBriefing}
          max={MAX_BRIEFING}
          erro={tamanho(f.briefing) > MAX_BRIEFING ? ERROS.briefing : null}
          readOnly={false}
          linhas={6}
          variaveis={false}
          ajuda="O produto, a oferta, o público e o que a campanha precisa dizer."
        />
        {/* O CampoTexto acusa o limite na hora e o vazio só depois de sair do campo; no Gerar, o vazio aparece aqui. */}
        {f.tentou && tamanho(f.briefing.trim()) === 0 && (
          <MensagemErro>{ERROS.briefing}</MensagemErro>
        )}
        <Campo rotulo="Link da página (opcional)" erro={mostra("link")}>
          {(erroId) => (
            <Input
              id={ids.link}
              type="url"
              inputMode="url"
              placeholder="https://"
              value={f.link}
              maxLength={MAX_LINK}
              onChange={(e) => f.setLink(e.target.value)}
              aria-invalid={Boolean(mostra("link")) || undefined}
              aria-describedby={erroId}
              aria-label="Link da página (opcional)"
              className={cn(campo, "font-mono text-sm")}
            />
          )}
        </Campo>
        <div className="grid gap-4 sm:grid-cols-3">
          <Campo rotulo="Mensagens" erro={mostra("mensagens")}>
            {(erroId) => (
              <Input
                id={ids.mensagens}
                type="number"
                inputMode="numeric"
                min={1}
                max={MAX_MENSAGENS}
                value={f.mensagens}
                onChange={(e) => f.setMensagens(e.target.value)}
                aria-invalid={Boolean(mostra("mensagens")) || undefined}
                aria-describedby={erroId}
                aria-label="Mensagens"
                className={cn(campo, "font-mono text-sm")}
              />
            )}
          </Campo>
          <Campo rotulo="Início" erro={mostra("inicio")}>
            {(erroId) => (
              <Input
                id={ids.inicio}
                type="date"
                min={hoje}
                max={ultimoDia}
                value={f.inicio}
                onChange={(e) => f.setInicio(e.target.value)}
                aria-invalid={Boolean(mostra("inicio")) || undefined}
                aria-describedby={erroId}
                aria-label="Início"
                className={cn(campo, "font-mono text-sm")}
              />
            )}
          </Campo>
          <Campo rotulo="Período em dias" erro={mostra("dias")}>
            {(erroId) => (
              <Input
                id={ids.dias}
                type="number"
                inputMode="numeric"
                min={1}
                max={MAX_DIAS}
                value={f.dias}
                onChange={(e) => f.setDias(e.target.value)}
                aria-invalid={Boolean(mostra("dias")) || undefined}
                aria-describedby={erroId}
                aria-label="Período em dias"
                className={cn(campo, "font-mono text-sm")}
              />
            )}
          </Campo>
        </div>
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
        <p className="text-xs text-subtle">
          Os horários saem das 9h às 21h no fuso do workspace. A campanha fica em rascunho: você
          revisa e agenda.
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
  const [link, setLink] = useState("");
  const [mensagens, setMensagens] = useState("5");
  const [inicio, setInicio] = useState("");
  const [dias, setDias] = useState("7");
  const [tom, setTom] = useState<TomCampanhaIa>("direto");
  const [tentou, setTentou] = useState(false);
  return {
    numero,
    setNumero,
    grupos,
    setGrupos,
    briefing,
    setBriefing,
    link,
    setLink,
    mensagens,
    setMensagens,
    inicio,
    setInicio,
    dias,
    setDias,
    tom,
    setTom,
    tentou,
    setTentou,
  };
}
