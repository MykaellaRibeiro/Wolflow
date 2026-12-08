// "Link para o cliente" da campanha de e-mail (B32; Manywolf docs/lovable-prompts/email-9.md, PASSO 3), no modelo do
// LinkResultados das campanhas de grupo (group-campaigns/LinkResultados.tsx) com as chamadas do e-mail. Admin e editor
// escolhem a validade (7, 30 ou 90 dias; padrão 30) e geram: o endereço (B39: <base>/r/<loja>/<nome>-<código>) aparece
// uma vez só, com "Copiar", e some ao fechar; o token fica só na memória da janela (nunca em localStorage, query, log
// ou no cache do React Query: gcTime 0 e reset, como na B22b). Na mesma janela, a lista dos links (sem o token) com o
// estado e "Desligar" nos ativos, com confirmação. Agent e viewer abrem a janela só com a lista. Quem chama mostra o
// botão só depois que a campanha começou a sair.
import { useEffect, useId, useRef, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link2 } from "lucide-react";

import { Segmentado } from "@/components/dashboard/Segmentado";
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
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import {
  Aviso,
  BotaoConfirmar,
  BotaoPrincipal,
  BotaoSecundario,
  Esqueleto,
  EstadoErro,
  Etiqueta,
  MensagemErro,
  campo,
  type Tom,
} from "@/components/wolflow/base";
import { dataHora } from "@/components/broadcasts/rotulos";
import {
  ApiError,
  createEmailCampaignLink,
  listEmailCampaignLinks,
  messageFor,
  revokeResultsLink,
  type ResultsLink,
  type ResultsLinkStatus,
} from "@/lib/api";

const JANELA = "max-w-[520px] rounded-panel border-0 bg-card shadow-modal";
const SO_AGORA = "Este link só aparece agora. Copie e mande para o cliente.";
const VALIDADES = [
  { valor: 7, rotulo: "7 dias" },
  { valor: 30, rotulo: "30 dias" },
  { valor: 90, rotulo: "90 dias" },
];
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));
const STATUS: Record<ResultsLinkStatus, { rotulo: string; tom: Tom }> = {
  ativo: { rotulo: "Ativo", tom: "sucesso" },
  vencido: { rotulo: "Vencido", tom: "neutro" },
  desligado: { rotulo: "Desligado", tom: "neutro" },
};

const linksKey = (campaignId: string) => ["email-links", campaignId] as const;

export function LinkClienteEmail({
  campaignId,
  timeZone,
  podeGerar,
}: {
  campaignId: string;
  timeZone: string;
  podeGerar: boolean;
}) {
  const [aberto, setAberto] = useState(false);
  const titulo = podeGerar ? "Link para o cliente" : "Links para o cliente";
  return (
    <Dialog open={aberto} onOpenChange={setAberto}>
      <DialogTrigger asChild>
        <BotaoSecundario className="gap-1.5">
          <Link2 className="size-4" strokeWidth={1.6} aria-hidden />
          {titulo}
        </BotaoSecundario>
      </DialogTrigger>
      <DialogContent className={JANELA} aria-describedby={undefined}>
        <DialogHeader>
          <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">{titulo}</DialogTitle>
        </DialogHeader>
        {/* O conteúdo desmonta ao fechar: o endereço gerado some junto. */}
        {aberto && <Janela campaignId={campaignId} timeZone={timeZone} podeGerar={podeGerar} />}
      </DialogContent>
    </Dialog>
  );
}

function Janela({
  campaignId,
  timeZone,
  podeGerar,
}: {
  campaignId: string;
  timeZone: string;
  podeGerar: boolean;
}) {
  const idLista = useId();
  return (
    <div className="flex flex-col gap-5">
      {podeGerar && <Gerar campaignId={campaignId} />}
      <section className="flex flex-col gap-2" aria-labelledby={idLista}>
        <h3 id={idLista} className="text-[15px] font-semibold">
          Links desta campanha
        </h3>
        <Lista campaignId={campaignId} timeZone={timeZone} podeDesligar={podeGerar} />
      </section>
    </div>
  );
}

function Gerar({ campaignId }: { campaignId: string }) {
  const queryClient = useQueryClient();
  const idEndereco = useId();
  const [dias, setDias] = useState(30);
  const [erro, setErro] = useState<string | null>(null);
  const [endereco, setEndereco] = useState<string | null>(null);
  const [copiado, setCopiado] = useState<"sim" | "falhou" | null>(null);
  const enderecoRef = useRef<HTMLInputElement>(null);

  // gcTime 0 e reset(): a resposta (com o token) sai do cache de mutations logo depois de o endereço ir para o estado
  // da janela, e de novo ao fechar (a janela desmonta).
  const gerar = useMutation({
    mutationFn: (n: number) => createEmailCampaignLink(campaignId, n),
    onSettled: () => void queryClient.invalidateQueries({ queryKey: linksKey(campaignId) }),
    gcTime: 0,
  });
  const limpar = useRef(gerar.reset);
  limpar.current = gerar.reset;
  useEffect(() => () => limpar.current(), []);

  async function onGerar() {
    if (gerar.isPending) return;
    setErro(null);
    setCopiado(null);
    try {
      const r = await gerar.mutateAsync(dias);
      setEndereco(r.endereco);
      gerar.reset();
    } catch (err) {
      setEndereco(null);
      setErro(textoErro(err));
    }
  }

  async function copiar() {
    if (!endereco) return;
    try {
      await navigator.clipboard.writeText(endereco);
      setCopiado("sim");
    } catch {
      // Sem acesso à área de transferência: o endereço fica selecionado para copiar à mão.
      enderecoRef.current?.select();
      setCopiado("falhou");
    }
  }

  return (
    <>
      <div className="flex flex-wrap items-end gap-3">
        <div className="flex flex-col gap-1.5">
          <span className="text-[13px] font-medium" aria-hidden>
            Validade
          </span>
          <Segmentado rotulo="Validade" opcoes={VALIDADES} valor={dias} onValor={setDias} />
        </div>
        <BotaoPrincipal type="button" carregando={gerar.isPending} onClick={() => void onGerar()}>
          Gerar
        </BotaoPrincipal>
      </div>
      {erro && <MensagemErro alerta>{erro}</MensagemErro>}

      {endereco && (
        <Aviso tom="aviso">
          <p className="font-medium">{SO_AGORA}</p>
          <div className="flex min-w-0 flex-wrap items-center gap-2">
            <label htmlFor={idEndereco} className="sr-only">
              Endereço do link
            </label>
            <Input
              ref={enderecoRef}
              id={idEndereco}
              readOnly
              value={endereco}
              onFocus={(e) => e.currentTarget.select()}
              className={`${campo} min-w-0 flex-[1_1_220px] font-mono text-xs`}
            />
            <BotaoSecundario type="button" onClick={() => void copiar()}>
              Copiar
            </BotaoSecundario>
          </div>
          {copiado && (
            <p role="status" className="text-[13px]">
              {copiado === "sim" ? "Endereço copiado." : "Selecione o endereço e copie."}
            </p>
          )}
        </Aviso>
      )}
    </>
  );
}

function Lista({
  campaignId,
  timeZone,
  podeDesligar,
}: {
  campaignId: string;
  timeZone: string;
  podeDesligar: boolean;
}) {
  const lista = useQuery({
    queryKey: linksKey(campaignId),
    queryFn: () => listEmailCampaignLinks(campaignId),
    retry: false,
  });

  if (lista.isPending) {
    return (
      <div className="flex flex-col gap-2" role="status" aria-label="Carregando os links">
        <Esqueleto className="h-[52px] rounded-lg" />
        <Esqueleto className="h-[52px] rounded-lg" />
      </div>
    );
  }
  if (lista.error) {
    return <EstadoErro texto={textoErro(lista.error)} onTentar={() => void lista.refetch()} />;
  }
  if (lista.data.length === 0) {
    return (
      <p className="text-sm text-muted-foreground">
        {podeDesligar
          ? "Nenhum link gerado ainda. Escolha a validade e toque em Gerar."
          : "Nenhum link gerado para esta campanha."}
      </p>
    );
  }
  const data = (iso: string) => (
    <span className="font-mono tabular-nums">{dataHora(iso, timeZone)}</span>
  );
  return (
    <ul className="flex flex-col divide-y rounded-lg border" aria-label="Links desta campanha">
      {lista.data.map((l) => (
        <li key={l.id} className="flex flex-wrap items-center justify-between gap-2 px-3 py-2.5">
          <div className="flex min-w-0 flex-[1_1_240px] flex-col items-start gap-1">
            <Etiqueta tom={STATUS[l.status].tom}>{STATUS[l.status].rotulo}</Etiqueta>
            <span className="text-xs text-muted-foreground">
              Gerado em {data(l.createdAt)}
              {l.status === "desligado" && l.revokedAt ? (
                <> · desligado em {data(l.revokedAt)}</>
              ) : (
                <>
                  {" "}
                  · {l.status === "vencido" ? "venceu em" : "vale até"} {data(l.expiresAt)}
                </>
              )}
            </span>
          </div>
          {podeDesligar && l.status === "ativo" && <Desligar link={l} campaignId={campaignId} />}
        </li>
      ))}
    </ul>
  );
}

function Desligar({ link, campaignId }: { link: ResultsLink; campaignId: string }) {
  const queryClient = useQueryClient();
  const [aberto, setAberto] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  const desligar = useMutation({
    mutationFn: () => revokeResultsLink(link.id),
    onSettled: () => void queryClient.invalidateQueries({ queryKey: linksKey(campaignId) }),
  });
  return (
    <AlertDialog
      open={aberto}
      onOpenChange={(v) => {
        if (desligar.isPending) return;
        setAberto(v);
        if (!v) setErro(null);
      }}
    >
      <AlertDialogTrigger asChild>
        <BotaoSecundario className="h-8 px-3 text-[13px] text-muted-foreground hover:border-destructive hover:text-destructive">
          Desligar
        </BotaoSecundario>
      </AlertDialogTrigger>
      <AlertDialogContent className={JANELA}>
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Desligar o link?
          </AlertDialogTitle>
          <AlertDialogDescription>
            Quem tiver o link deixa de ver os resultados.
          </AlertDialogDescription>
        </AlertDialogHeader>
        {erro && <MensagemErro alerta>{erro}</MensagemErro>}
        <AlertDialogFooter>
          <AlertDialogCancel className="rounded-lg" disabled={desligar.isPending}>
            Voltar
          </AlertDialogCancel>
          <BotaoConfirmar
            destrutivo
            carregando={desligar.isPending}
            onClick={async (e) => {
              e.preventDefault();
              if (desligar.isPending) return;
              setErro(null);
              try {
                await desligar.mutateAsync();
                setAberto(false);
              } catch (err) {
                setErro(textoErro(err));
              }
            }}
          >
            Desligar
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
