// Lista "Links para o cliente" (B22b, Manywolf docs/lovable-prompts/whatsapp-4.md:47-50; recados :637-639), abaixo dos
// cartões de Resultados, para todo papel: quando foi criado, o período, os grupos e as campanhas (até 3 nomes de cada e
// "e mais N"), o vencimento e o estado. "Desligar" só para admin e editor, nos ativos, com confirmação. A lista não tem o
// token: o link não se copia de novo.
import { useId, useState } from "react";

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
  BotaoConfirmar,
  BotaoSecundario,
  CardWf,
  Esqueleto,
  EstadoErro,
  Etiqueta,
  MensagemErro,
  SemPermissao,
  type Tom,
} from "@/components/wolflow/base";
import { useDesligarLinkCliente, useLinksCliente } from "@/components/groups/useLinkCliente";
import { ApiError, messageFor, type ClientReport, type ResultsLinkStatus } from "@/lib/api";

const JANELA = "max-w-[440px] rounded-panel border-0 bg-card shadow-modal";
const STATUS: Record<ResultsLinkStatus, { rotulo: string; tom: Tom }> = {
  ativo: { rotulo: "Ativo", tom: "sucesso" },
  vencido: { rotulo: "Vencido", tom: "neutro" },
  desligado: { rotulo: "Desligado", tom: "neutro" },
};
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));
/** "AAAA-MM-DD" para "DD/MM/AAAA". */
const dia = (v: string) => {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(v);
  return m ? `${m[3]}/${m[2]}/${m[1]}` : v;
};
const ate3 = (nomes: string[]) =>
  nomes.length <= 3
    ? nomes.join(", ")
    : `${nomes.slice(0, 3).join(", ")} e mais ${nomes.length - 3}`;

export function LinksCliente({ fuso, pode }: { fuso: string; pode: boolean }) {
  const id = useId();
  const links = useLinksCliente();
  const data = (iso: string) =>
    new Intl.DateTimeFormat("pt-BR", {
      dateStyle: "short",
      timeStyle: "short",
      timeZone: fuso,
    }).format(new Date(iso));

  let corpo;
  if (links.isPending) {
    corpo = (
      <div
        className="flex flex-col gap-2"
        role="status"
        aria-label="Carregando os links para o cliente"
      >
        <Esqueleto className="h-[72px] rounded-card" />
        <Esqueleto className="h-[72px] rounded-card" />
      </div>
    );
  } else if (links.error instanceof ApiError && links.error.code === "42501") {
    corpo = <SemPermissao texto={links.error.message} />;
  } else if (links.error) {
    corpo = <EstadoErro texto={textoErro(links.error)} onTentar={() => void links.refetch()} />;
  } else if (links.data.length === 0) {
    corpo = (
      <CardWf className="p-5 text-sm text-muted-foreground">
        Nenhum link para o cliente ainda.
        {pode && " Gere um em “Link para o cliente”, no topo da página."}
      </CardWf>
    );
  } else {
    corpo = (
      <CardWf className="overflow-hidden">
        <ul aria-labelledby={id}>
          {links.data.map((l) => (
            <li
              key={l.id}
              className="flex flex-wrap items-start justify-between gap-x-5 gap-y-2 border-b px-5 py-4 last:border-b-0"
            >
              <div className="flex min-w-0 flex-[1_1_320px] flex-col gap-1.5">
                <span className="flex flex-wrap items-center gap-2.5">
                  <span className="font-medium">
                    <span className="font-mono tabular-nums">{dia(l.de)}</span> a{" "}
                    <span className="font-mono tabular-nums">{dia(l.ate)}</span>
                  </span>
                  <Etiqueta tom={STATUS[l.status].tom}>{STATUS[l.status].rotulo}</Etiqueta>
                </span>
                {l.grupos.length > 0 && (
                  <span className="text-[13px] [overflow-wrap:anywhere]">
                    <span className="text-muted-foreground">Grupos: </span>
                    {ate3(l.grupos)}
                  </span>
                )}
                {l.campanhas.length > 0 && (
                  <span className="text-[13px] [overflow-wrap:anywhere]">
                    <span className="text-muted-foreground">Campanhas: </span>
                    {ate3(l.campanhas)}
                  </span>
                )}
                <span className="text-xs text-muted-foreground">
                  Criado em <span className="font-mono tabular-nums">{data(l.createdAt)}</span>
                  {l.status === "desligado" && l.revokedAt ? (
                    <>
                      , desligado em{" "}
                      <span className="font-mono tabular-nums">{data(l.revokedAt)}</span>
                    </>
                  ) : (
                    <>
                      , {l.status === "vencido" ? "venceu em" : "vence em"}{" "}
                      <span className="font-mono tabular-nums">{data(l.expiresAt)}</span>
                    </>
                  )}
                </span>
              </div>
              {pode && l.status === "ativo" && <Desligar link={l} />}
            </li>
          ))}
        </ul>
      </CardWf>
    );
  }

  return (
    <section className="flex flex-col gap-3" aria-labelledby={id}>
      <h2 id={id} className="text-[19px] font-semibold">
        Links para o cliente
      </h2>
      {corpo}
    </section>
  );
}

function Desligar({ link }: { link: ClientReport }) {
  const [aberto, setAberto] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  const desligar = useDesligarLinkCliente();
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
          {/* Sem AlertDialogAction: ele fecharia a janela antes de a chamada terminar. */}
          <BotaoConfirmar
            destrutivo
            carregando={desligar.isPending}
            onClick={async (e) => {
              e.preventDefault();
              setErro(null);
              try {
                await desligar.mutateAsync(link.id);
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
