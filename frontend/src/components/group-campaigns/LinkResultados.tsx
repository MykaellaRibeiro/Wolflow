// Link de resultados (B22, 03-FLUXO seção 8): na campanha concluída, admin e editor geram um link público para o
// cliente ver os resultados sem login. O endereço completo (B39: <base>/r/<loja>/<nome>-<código>) aparece uma vez só,
// com "Copiar"; o token fica só na memória da janela e some ao fechar (nunca vai para localStorage, query ou log).
// Na mesma janela, a lista dos links da campanha (sem o token) com "Desligar" nos ativos. Agent e viewer veem só a
// lista, sem gerar nem desligar (whatsapp-2.md P3: a lista é de todo papel).
import { useEffect, useId, useRef, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link2 } from "lucide-react";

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
  SemPermissao,
  campo,
  type Tom,
} from "@/components/wolflow/base";
import {
  ApiError,
  createResultsLink,
  listResultsLinks,
  messageFor,
  revokeResultsLink,
  type ResultsLink,
  type ResultsLinkStatus,
} from "@/lib/api";

const JANELA = "max-w-[520px] rounded-panel border-0 bg-card shadow-modal";
const SO_AGORA = "Este link só aparece agora. Gerar outro desliga este.";
const DIAS_FORA = "Escolha de 1 a 90 dias.";
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));
const STATUS: Record<ResultsLinkStatus, { rotulo: string; tom: Tom }> = {
  ativo: { rotulo: "Ativo", tom: "sucesso" },
  vencido: { rotulo: "Vencido", tom: "neutro" },
  desligado: { rotulo: "Desligado", tom: "neutro" },
};

const linksKey = (campaignId: string) => ["results-links", campaignId] as const;

/** Botão "Link de resultados" e a janela (admin e editor) ou só a lista (agent e viewer). Quem chama mostra só com a
 *  campanha concluída. */
export function LinkResultados({
  campaignId,
  timeZone,
  podeGerar,
}: {
  campaignId: string;
  timeZone: string;
  podeGerar: boolean;
}) {
  const [aberto, setAberto] = useState(false);
  const idLista = useId();
  if (!podeGerar) {
    return (
      <section className="flex flex-col gap-2" aria-labelledby={idLista}>
        <h3 id={idLista} className="text-[15px] font-semibold">
          Links de resultados
        </h3>
        <Lista campaignId={campaignId} timeZone={timeZone} podeDesligar={false} />
      </section>
    );
  }
  return (
    <Dialog open={aberto} onOpenChange={setAberto}>
      <DialogTrigger asChild>
        <BotaoSecundario className="gap-1.5 self-start">
          <Link2 className="size-4" strokeWidth={1.6} aria-hidden />
          Link de resultados
        </BotaoSecundario>
      </DialogTrigger>
      <DialogContent className={JANELA} aria-describedby={undefined}>
        <DialogHeader>
          <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Link de resultados
          </DialogTitle>
        </DialogHeader>
        {/* O conteúdo desmonta ao fechar: o endereço gerado some junto. */}
        {aberto && <Janela campaignId={campaignId} timeZone={timeZone} />}
      </DialogContent>
    </Dialog>
  );
}

function Janela({ campaignId, timeZone }: { campaignId: string; timeZone: string }) {
  const queryClient = useQueryClient();
  const ids = { dias: useId(), endereco: useId(), lista: useId() };
  const [dias, setDias] = useState("30");
  const [erro, setErro] = useState<string | null>(null);
  const [endereco, setEndereco] = useState<string | null>(null);
  const [copiado, setCopiado] = useState<"sim" | "falhou" | null>(null);
  const enderecoRef = useRef<HTMLInputElement>(null);

  // gcTime 0 e reset(): a resposta (com o token) sai do cache de mutations logo depois de o endereço ir para o estado
  // da janela, e de novo ao fechar (a janela desmonta).
  const gerar = useMutation({
    mutationFn: (n: number) => createResultsLink(campaignId, n),
    onSettled: () => void queryClient.invalidateQueries({ queryKey: linksKey(campaignId) }),
    gcTime: 0,
  });
  const limpar = useRef(gerar.reset);
  limpar.current = gerar.reset;
  useEffect(() => () => limpar.current(), []);

  async function onGerar() {
    setErro(null);
    setCopiado(null);
    const n = Number(dias);
    if (!Number.isInteger(n) || n < 1 || n > 90) return setErro(DIAS_FORA);
    try {
      const r = await gerar.mutateAsync(n);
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
    <div className="flex flex-col gap-5">
      {/* A validade é conferida pela tela (1 a 90), com a mesma frase do banco: sem o balão do navegador. */}
      <form
        noValidate
        className="flex flex-wrap items-end gap-3"
        onSubmit={(e) => {
          e.preventDefault();
          void onGerar();
        }}
      >
        <div className="flex w-32 flex-col gap-1.5">
          <label htmlFor={ids.dias} className="text-[13px] font-medium">
            Validade em dias
          </label>
          <Input
            id={ids.dias}
            type="number"
            inputMode="numeric"
            min={1}
            max={90}
            value={dias}
            onChange={(e) => setDias(e.target.value)}
            className={campo}
          />
        </div>
        <BotaoPrincipal type="submit" carregando={gerar.isPending}>
          Gerar
        </BotaoPrincipal>
      </form>
      {erro && <MensagemErro alerta>{erro}</MensagemErro>}

      {endereco && (
        <Aviso tom="aviso">
          <p className="font-medium">{SO_AGORA}</p>
          <div className="flex min-w-0 flex-wrap items-center gap-2">
            <label htmlFor={ids.endereco} className="sr-only">
              Endereço do link
            </label>
            <Input
              ref={enderecoRef}
              id={ids.endereco}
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

      <section className="flex flex-col gap-2" aria-labelledby={ids.lista}>
        <h3 id={ids.lista} className="text-[15px] font-semibold">
          Links desta campanha
        </h3>
        <Lista campaignId={campaignId} timeZone={timeZone} podeDesligar />
      </section>
    </div>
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
    queryFn: () => listResultsLinks(campaignId),
    retry: false,
  });
  const data = (iso: string) =>
    new Intl.DateTimeFormat("pt-BR", { dateStyle: "short", timeStyle: "short", timeZone }).format(
      new Date(iso),
    );

  if (lista.isPending) {
    return (
      <div className="flex flex-col gap-2" role="status" aria-label="Carregando os links">
        <Esqueleto className="h-[52px] rounded-lg" />
        <Esqueleto className="h-[52px] rounded-lg" />
      </div>
    );
  }
  if (lista.error instanceof ApiError && lista.error.code === "42501") {
    return <SemPermissao texto={messageFor("42501")} />;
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
  return (
    <ul className="flex flex-col divide-y rounded-lg border" aria-label="Links desta campanha">
      {lista.data.map((l) => (
        <li key={l.id} className="flex flex-wrap items-center justify-between gap-2 px-3 py-2.5">
          <div className="flex min-w-0 flex-[1_1_240px] flex-col items-start gap-1">
            <Etiqueta tom={STATUS[l.status].tom}>{STATUS[l.status].rotulo}</Etiqueta>
            <span className="text-xs text-muted-foreground">
              Gerado em <span className="font-mono tabular-nums">{data(l.createdAt)}</span>
              {l.status === "desligado" && l.revokedAt ? (
                <>
                  {" "}
                  · desligado em <span className="font-mono tabular-nums">{data(l.revokedAt)}</span>
                </>
              ) : (
                <>
                  {" "}
                  · {l.status === "vencido" ? "venceu em" : "vale até"}{" "}
                  <span className="font-mono tabular-nums">{data(l.expiresAt)}</span>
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
