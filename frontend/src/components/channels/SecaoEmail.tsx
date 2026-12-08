// Seção E-mail da tela de Canais: o estado real, lido como em Configurações › E-mail (getEmailDomain pelo
// useDominioEmail e getEmailSenderSettings, com as mesmas chaves) e a linha da faixa de envio da B23
// (email_send_status, com os textos da FaixaEnvio). Erro de leitura fica só nesta seção. O botão leva a
// /settings/email: "Configurar e-mail" só para o admin (é só UX), "Ver configuração" para os outros; com o domínio
// ainda não verificado, "Ver registros" para todos. B42 (Manywolf docs/recados-front.md:1026-1028): a empresa arquivada
// (hint workspace_archived na email_send_status) aparece aqui com o texto do banco; os outros erros da leitura do envio
// continuam só no console.
import { useEffect } from "react";
import { Link } from "@tanstack/react-router";
import { useQuery } from "@tanstack/react-query";
import { Mail } from "lucide-react";

import {
  BotaoSecundario,
  CardWf,
  Esqueleto,
  EstadoErro,
  Etiqueta,
  MensagemErro,
  type Tom,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { MOTIVO_ENVIO, numero } from "@/components/email-campaigns/rotulos";
import { statusDominio } from "@/components/email-config/rotulos";
import { useDominioEmail } from "@/hooks/useCampanhasEmail";
import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  emailSendStatus,
  getEmailSenderSettings,
  type EmailDomain,
  type EmailSendStatus,
} from "@/lib/api";

const ERRO = "Não foi possível ler o e-mail agora.";
// Falhou ou removendo têm rótulo próprio; o resto, até verificar, é "Verificação pendente".
const SITUACAO_PROPRIA = ["failed", "partially_failed", "removing"];
const PONTO: Record<Tom, string> = {
  sucesso: "bg-success",
  aviso: "bg-warning",
  erro: "bg-destructive",
  neutro: "bg-muted-foreground",
  flame: "bg-flame",
};

const situacao = (d: EmailDomain): { rotulo: string; tom: Tom } =>
  d.status === "verified" || SITUACAO_PROPRIA.includes(d.status)
    ? statusDominio(d.status)
    : { rotulo: "Verificação pendente", tom: "neutro" };

export function SecaoEmail() {
  const { active, role } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const admin = role === "admin";
  const dominio = useDominioEmail();
  const verificado = dominio.data?.status === "verified";
  const remetente = useQuery({
    queryKey: ["email-sender", workspaceId],
    queryFn: () => getEmailSenderSettings(workspaceId!),
    enabled: Boolean(workspaceId) && verificado,
    retry: false,
  });
  const envio = useQuery({
    queryKey: ["email-send-status", workspaceId],
    queryFn: () => emailSendStatus(workspaceId!),
    enabled: Boolean(workspaceId) && verificado,
    staleTime: 0,
    retry: false,
  });
  // Como na faixa (B23): erro da leitura do envio não aparece, só no console.
  useEffect(() => {
    if (envio.error)
      console.error("Não foi possível ler o estado do envio de e-mail.", envio.error);
  }, [envio.error]);

  let corpo;
  if (dominio.error || (verificado && remetente.error)) {
    corpo = (
      <EstadoErro
        texto={ERRO}
        onTentar={() => {
          if (dominio.error) void dominio.refetch();
          if (remetente.error) void remetente.refetch();
        }}
      />
    );
  } else if (dominio.isPending || (verificado && (remetente.isPending || envio.isPending))) {
    corpo = (
      <CardWf
        className="flex flex-col gap-4 p-5 sm:max-w-[480px]"
        role="status"
        aria-busy="true"
        aria-label="Carregando o e-mail"
      >
        <div className="flex items-center gap-3">
          <Esqueleto className="size-11 shrink-0 rounded-full" />
          <Esqueleto className="h-[14px] w-48" />
        </div>
        <Esqueleto className="h-9 w-40 rounded-lg" />
      </CardWf>
    );
  } else {
    corpo = (
      <Cartao
        d={dominio.data ?? null}
        remetente={remetente.data?.from_name ?? null}
        envio={envio.data ?? null}
        admin={admin}
      />
    );
  }

  return (
    <section aria-labelledby="email-titulo" className="flex flex-col gap-4 border-t pt-6">
      <div className="flex flex-col gap-1">
        <h2 id="email-titulo" className="text-[16px] font-semibold">
          E-mail
        </h2>
        <p className="text-[13px] text-muted-foreground">
          O domínio que envia as campanhas de e-mail.
        </p>
      </div>
      {envio.error instanceof ApiError && envio.error.code === "workspace_archived" && (
        <MensagemErro alerta>{envio.error.message}</MensagemErro>
      )}
      {corpo}
    </section>
  );
}

function Cartao({
  d,
  remetente,
  envio,
  admin,
}: {
  d: EmailDomain | null;
  remetente: string | null;
  envio: EmailSendStatus | null;
  admin: boolean;
}) {
  const st = d ? situacao(d) : null;
  const verificado = d?.status === "verified";
  const botao =
    d && !verificado ? "Ver registros" : admin ? "Configurar e-mail" : "Ver configuração";

  return (
    <CardWf className="flex flex-col gap-4 p-5 sm:max-w-[480px]">
      <div className="flex items-start gap-3">
        <span
          aria-hidden
          className="grid size-11 shrink-0 place-items-center rounded-full bg-lavender text-primary"
        >
          <Mail className="size-5" strokeWidth={1.5} />
        </span>
        <div className="flex min-w-0 flex-1 flex-wrap items-start gap-x-3 gap-y-1.5">
          <div className="flex min-w-0 flex-1 basis-40 flex-col">
            {d ? (
              <span className="font-mono text-[15px] font-medium [overflow-wrap:anywhere]">
                {d.name}
              </span>
            ) : (
              <span className="font-semibold">Nenhum domínio cadastrado.</span>
            )}
            <span className="text-[13px] text-muted-foreground">Domínio de envio</span>
          </div>
          {st && (
            <Etiqueta tom={st.tom}>
              <span className="sr-only">Situação: </span>
              {st.rotulo}
            </Etiqueta>
          )}
        </div>
      </div>

      {verificado && (remetente || envio) && (
        <div className="flex flex-col gap-3 border-t pt-3.5">
          {remetente && (
            <div className="flex min-w-0 flex-col">
              <span className="font-mono text-[11px] text-subtle">remetente</span>
              <span className="text-sm [overflow-wrap:anywhere]">{remetente}</span>
            </div>
          )}
          {envio && <LinhaEnvio s={envio} />}
        </div>
      )}

      <BotaoSecundario asChild className="mt-auto h-9 self-start px-3 text-[13px]">
        <Link to="/settings/email">{botao}</Link>
      </BotaoSecundario>
    </CardWf>
  );
}

// A mesma frase da faixa da B23; motivo sem frase conhecida não ganha texto.
function LinhaEnvio({ s }: { s: EmailSendStatus }) {
  const liberado = s.liberado && s.motivo === null;
  const m = s.motivo ? MOTIVO_ENVIO[s.motivo] : undefined;
  if (!liberado && !m) return null;
  return (
    <p className="flex items-start gap-2 text-[13px]">
      <span
        aria-hidden
        className={cn(
          "mt-[7px] size-1.5 shrink-0 rounded-full",
          PONTO[liberado ? "sucesso" : m!.tom],
        )}
      />
      {liberado ? (
        <span>
          Envio liberado · hoje{" "}
          <span className="font-mono tabular-nums">{numero(s.usadoHoje ?? 0)}</span> de{" "}
          <span className="font-mono tabular-nums">{numero(s.tetoHoje ?? 0)}</span>
        </span>
      ) : (
        <span className="text-pretty">{m!.texto}</span>
      )}
    </p>
  );
}
