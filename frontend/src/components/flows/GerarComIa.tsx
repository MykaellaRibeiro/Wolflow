// "Gerar com IA" (03-FLUXO 3, F7): escolher um post (a grade do gatilho, ig_list_media) ou colar um roteiro (até
// 8.000), Gerar e acompanhar o draft até abrir o builder. Passou de 60 s, a janela diz que pode sair: o rascunho
// aparece em Fluxos quando terminar. Fechar para a leitura.
import { useState } from "react";
import { Loader2, Sparkles } from "lucide-react";

import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import {
  BotaoPrincipal,
  BotaoSecundario,
  Esqueleto,
  MensagemErro,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { CampoTexto, Campo, Segmentado } from "@/components/flows/panels/PanelBase";
import { GradePosts } from "@/components/flows/panels/TriggerPanel";
import { navegarSetas, tamanho } from "@/components/flows/panels/painel";
import { useGerarComIa } from "@/hooks/useGerarComIa";
import { useIgAccounts } from "@/hooks/useIgAccounts";
import { useIgMedia } from "@/hooks/useIgMedia";

const MAX_ROTEIRO = 8_000;
const ROTEIRO_ERRO = "O roteiro precisa ter de 1 a 8.000 caracteres.";
const GERANDO = "Gerando o rascunho. Leva até 1 minuto.";
const DEMORANDO =
  "A geração está demorando. Você pode sair; o rascunho aparece em Fluxos quando terminar.";
const JANELA =
  "max-h-[calc(100dvh-32px)] max-w-[560px] overflow-y-auto rounded-panel border-0 bg-card shadow-modal";

type Tipo = "post" | "roteiro";

export function GerarComIa() {
  const [aberto, setAberto] = useState(false);
  const [tipo, setTipo] = useState<Tipo>("post");
  const [conta, setConta] = useState<string | null>(null);
  const [post, setPost] = useState<string | null>(null);
  const [texto, setTexto] = useState("");
  const ia = useGerarComIa();
  const { estado } = ia;
  const enviando = estado.fase === "enviando";

  const contas = useIgAccounts();
  // Com uma conta só, ela já vem escolhida; com mais, a grade espera a escolha.
  const contaId = contas.accounts.length === 1 ? contas.accounts[0]!.id : conta;
  const midia = useIgMedia(aberto && tipo === "post" ? contaId : null);
  const n = tamanho(texto.trim());
  const roteiroOk = n >= 1 && n <= MAX_ROTEIRO;
  const pronto = tipo === "post" ? post !== null : roteiroOk;

  function fechar() {
    setTipo("post");
    setConta(null);
    setPost(null);
    setTexto("");
    ia.reiniciar();
  }

  function gerar() {
    if (!pronto) return;
    void ia.gerar(tipo === "post" ? { tipo, mediaId: post! } : { tipo, texto });
  }

  // A região anunciada fica montada vazia: o leitor de tela ouve cada troca de fase.
  const anuncio = estado.fase === "lendo" ? GERANDO : estado.fase === "demorando" ? DEMORANDO : "";

  let corpo;
  if (estado.fase === "lendo") {
    corpo = (
      <div className="flex flex-col items-center gap-3 py-8 text-center">
        <Loader2 className="size-6 animate-spin text-primary" strokeWidth={1.8} aria-hidden />
        <p className="text-[15px]">{GERANDO}</p>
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
  } else if (estado.fase === "parado" && estado.erro?.code === "42501") {
    corpo = <SemPermissao texto={estado.erro.message} />;
  } else {
    const erro = estado.fase === "parado" ? estado.erro : null;
    // Sem <form>: os botões da grade ("Carregar mais", "Tentar de novo") não têm type e virariam submit.
    corpo = (
      <div className="flex min-w-0 flex-col gap-5">
        <fieldset disabled={enviando} className="flex min-w-0 flex-col gap-5">
          <Segmentado<Tipo>
            rotulo="De onde vem o fluxo"
            opcoes={[
              ["post", "Escolher post"],
              ["roteiro", "Colar roteiro"],
            ]}
            valor={tipo}
            onChange={setTipo}
          />
          {tipo === "post" ? (
            <EscolhaDoPost
              contas={contas}
              contaId={contaId}
              onConta={(id) => {
                setConta(id);
                setPost(null);
              }}
              midia={midia}
              post={post}
              onPost={setPost}
            />
          ) : (
            <CampoTexto
              rotulo="Roteiro"
              valor={texto}
              onChange={setTexto}
              max={MAX_ROTEIRO}
              erro={roteiroOk ? null : ROTEIRO_ERRO}
              readOnly={false}
              linhas={8}
              variaveis={false}
            />
          )}
        </fieldset>
        {erro && <MensagemErro alerta>{erro.message}</MensagemErro>}
        <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
          <DialogClose asChild>
            <BotaoSecundario type="button" disabled={enviando}>
              Cancelar
            </BotaoSecundario>
          </DialogClose>
          <BotaoPrincipal type="button" disabled={!pronto} carregando={enviando} onClick={gerar}>
            Gerar
          </BotaoPrincipal>
        </div>
      </div>
    );
  }

  return (
    <Dialog
      open={aberto}
      onOpenChange={(v) => {
        if (enviando) return;
        setAberto(v);
        if (!v) fechar();
      }}
    >
      <DialogTrigger asChild>
        <BotaoSecundario className="gap-2">
          <Sparkles className="size-4" strokeWidth={1.7} aria-hidden />
          Gerar com IA
        </BotaoSecundario>
      </DialogTrigger>
      <DialogContent className={JANELA} aria-describedby={undefined}>
        <DialogHeader>
          <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Gerar com IA
          </DialogTitle>
        </DialogHeader>
        <span role="status" className="sr-only">
          {anuncio}
        </span>
        {corpo}
      </DialogContent>
    </Dialog>
  );
}

function EscolhaDoPost({
  contas,
  contaId,
  onConta,
  midia,
  post,
  onPost,
}: {
  contas: ReturnType<typeof useIgAccounts>;
  contaId: string | null;
  onConta: (id: string) => void;
  midia: ReturnType<typeof useIgMedia>;
  post: string | null;
  onPost: (mediaId: string) => void;
}) {
  if (contas.loading) {
    return (
      <div className="grid grid-cols-3 gap-1.5" role="status" aria-label="Carregando posts">
        {Array.from({ length: 6 }).map((_, i) => (
          <Esqueleto key={i} className="aspect-square rounded-lg" />
        ))}
      </div>
    );
  }
  if (contas.error) {
    return (
      <div className="flex flex-col items-start gap-2">
        <MensagemErro>Não foi possível carregar as contas.</MensagemErro>
        <BotaoSecundario type="button" className="h-8 px-3 text-[13px]" onClick={contas.reload}>
          Tentar de novo
        </BotaoSecundario>
      </div>
    );
  }
  return (
    <>
      {contas.accounts.length > 1 && (
        <Campo rotulo="Conta do Instagram">
          <div
            role="radiogroup"
            aria-label="Conta do Instagram"
            onKeyDown={(e) => navegarSetas(e, true)}
            className="flex flex-col gap-1.5"
          >
            {contas.accounts.map((a, i) => {
              const escolhida = contaId === a.id;
              const nome = a.username ? `@${a.username}` : (a.name ?? "Conta sem nome");
              return (
                <button
                  key={a.id}
                  type="button"
                  role="radio"
                  data-item
                  aria-checked={escolhida}
                  tabIndex={escolhida || (!contaId && i === 0) ? 0 : -1}
                  onClick={() => !escolhida && onConta(a.id)}
                  className={cn(
                    "flex h-[42px] items-center gap-2.5 rounded-lg border bg-card px-3 text-left",
                    escolhida ? "border-primary ring-1 ring-primary" : "border-input",
                    foco,
                  )}
                >
                  <span className="grid size-6 shrink-0 place-items-center rounded-full bg-primary text-[10px] font-bold text-primary-foreground">
                    {(a.username ?? a.name ?? "IG").slice(0, 2).toUpperCase()}
                  </span>
                  <span className="flex-1 truncate text-sm">{nome}</span>
                </button>
              );
            })}
          </div>
        </Campo>
      )}
      {contaId && (
        <Campo rotulo="Post">
          <GradePosts {...midia} escolhido={post} readOnly={false} onEscolher={onPost} />
        </Campo>
      )}
    </>
  );
}
