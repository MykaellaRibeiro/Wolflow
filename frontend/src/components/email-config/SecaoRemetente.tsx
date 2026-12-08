// Remetente e endereço da empresa (email_sender_settings): todo membro lê; só o admin grava pela
// email_sender_settings_save. Exigidos para agendar campanha e para o envio de teste. 42501 na gravação (o papel
// mudou): a seção passa a só leitura.
import { useEffect, useId, useRef, useState, type FormEvent } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";

import {
  Aviso,
  BotaoPrincipal,
  CardWf,
  Esqueleto,
  EstadoErro,
  MensagemErro,
  PecaAoAdmin,
  campo,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import {
  ApiError,
  EMAIL_LOAD_FALLBACK,
  getEmailSenderSettings,
  saveEmailSenderSettings,
  type EmailSenderSettings,
} from "@/lib/api";
import { FraseRodape } from "./FraseRodape";

const SEM_CADASTRO = "Cadastre o remetente e o endereço antes de enviar campanhas.";
const EXPLICACAO = "Aparece no rodapé dos e-mails, como pede a lei.";
const SALVO = "Remetente e endereço salvos.";

export function SecaoRemetente({
  workspaceId,
  nomeWorkspace,
  admin,
}: {
  workspaceId: string;
  nomeWorkspace: string;
  admin: boolean;
}) {
  const remetente = useQuery({
    queryKey: ["email-sender", workspaceId],
    queryFn: () => getEmailSenderSettings(workspaceId),
    retry: false,
  });
  // 42501 ao salvar: o backend não deixa este usuário gravar; a seção fica só para leitura.
  const [semPermissao, setSemPermissao] = useState<string | null>(null);
  const podeEditar = admin && semPermissao === null;

  let corpo;
  if (remetente.isPending) {
    corpo = (
      <div className="flex flex-col gap-3" role="status" aria-label="Carregando o remetente">
        <Esqueleto className="h-[42px] rounded-lg" />
        <Esqueleto className="h-[84px] rounded-lg" />
      </div>
    );
  } else if (remetente.error) {
    corpo = (
      <EstadoErro
        texto={remetente.error instanceof ApiError ? remetente.error.message : EMAIL_LOAD_FALLBACK}
        onTentar={() => void remetente.refetch()}
      />
    );
  } else if (podeEditar) {
    corpo = (
      <Formulario
        workspaceId={workspaceId}
        atual={remetente.data ?? null}
        onSemPermissao={setSemPermissao}
      />
    );
  } else {
    corpo = <Leitura atual={remetente.data ?? null} />;
  }

  return (
    <CardWf
      role="region"
      aria-labelledby="remetente-titulo"
      className="flex flex-col gap-5 rounded-panel p-[clamp(20px,4vw,28px)]"
    >
      <h2 id="remetente-titulo" className="text-[17px] font-semibold">
        Remetente
      </h2>
      {!remetente.isPending && !remetente.error && !remetente.data && (
        <Aviso tom="aviso" role="status">
          <span>{SEM_CADASTRO}</span>
        </Aviso>
      )}
      {corpo}
      {!remetente.isPending && !remetente.error && (
        <FraseRodape
          workspaceId={workspaceId}
          nomeWorkspace={nomeWorkspace}
          atual={remetente.data ?? null}
          podeEditar={podeEditar}
          onSemPermissao={setSemPermissao}
        />
      )}
      {semPermissao && <MensagemErro alerta>{semPermissao}</MensagemErro>}
      {!podeEditar && !remetente.isPending && !remetente.error && (
        <PecaAoAdmin>Só o admin do workspace edita o remetente e o endereço.</PecaAoAdmin>
      )}
    </CardWf>
  );
}

function Leitura({ atual }: { atual: EmailSenderSettings | null }) {
  return (
    <dl className="grid gap-4 sm:grid-cols-2">
      <div className="flex min-w-0 flex-col gap-1">
        <dt className="text-[13px] font-medium">Nome do remetente</dt>
        <dd className="text-[15px] [overflow-wrap:anywhere]">
          {atual?.from_name || <span className="text-muted-foreground">Não cadastrado</span>}
        </dd>
      </div>
      <div className="flex min-w-0 flex-col gap-1">
        <dt className="text-[13px] font-medium">Endereço da empresa</dt>
        <dd className="whitespace-pre-line text-[15px] [overflow-wrap:anywhere]">
          {atual?.company_address || <span className="text-muted-foreground">Não cadastrado</span>}
        </dd>
        <dd className="text-[13px] text-muted-foreground">{EXPLICACAO}</dd>
      </div>
    </dl>
  );
}

function Formulario({
  workspaceId,
  atual,
  onSemPermissao,
}: {
  workspaceId: string;
  atual: EmailSenderSettings | null;
  onSemPermissao: (mensagem: string) => void;
}) {
  const id = useId();
  const queryClient = useQueryClient();
  const [nome, setNome] = useState(atual?.from_name ?? "");
  const [endereco, setEndereco] = useState(atual?.company_address ?? "");
  // Releitura do servidor (depois de salvar) traz o valor gravado de volta para os campos.
  useEffect(() => {
    setNome(atual?.from_name ?? "");
    setEndereco(atual?.company_address ?? "");
  }, [atual?.from_name, atual?.company_address]);
  const [salvando, setSalvando] = useState(false);
  const emCurso = useRef(false);
  const [erro, setErro] = useState<string | null>(null);
  const [salvo, setSalvo] = useState(false);

  async function salvar(e: FormEvent) {
    e.preventDefault();
    if (emCurso.current) return;
    emCurso.current = true;
    setSalvando(true);
    setErro(null);
    setSalvo(false);
    try {
      await saveEmailSenderSettings(workspaceId, nome.trim(), endereco.trim());
      await queryClient.invalidateQueries({ queryKey: ["email-sender", workspaceId] });
      setSalvo(true);
    } catch (err) {
      const msg =
        err instanceof ApiError
          ? err.message
          : "Não deu para salvar agora. Tente de novo em instantes.";
      setErro(msg);
      if (err instanceof ApiError && err.code === "42501") onSemPermissao(msg);
    } finally {
      emCurso.current = false;
      setSalvando(false);
    }
  }

  return (
    <form className="flex flex-col gap-4" onSubmit={(e) => void salvar(e)}>
      <div className="flex flex-col gap-1.5">
        <label htmlFor={`${id}-nome`} className="text-[13px] font-medium">
          Nome do remetente
        </label>
        <input
          id={`${id}-nome`}
          value={nome}
          maxLength={100}
          onChange={(e) => setNome(e.target.value)}
          autoComplete="organization"
          className={cn(
            "w-full border px-3 text-sm outline-none focus-visible:ring-1 focus-visible:ring-ring",
            campo,
          )}
        />
      </div>
      <div className="flex flex-col gap-1.5">
        <label htmlFor={`${id}-endereco`} className="text-[13px] font-medium">
          Endereço da empresa
        </label>
        <p id={`${id}-explicacao`} className="text-[13px] text-muted-foreground">
          {EXPLICACAO}
        </p>
        <textarea
          id={`${id}-endereco`}
          value={endereco}
          maxLength={300}
          rows={3}
          onChange={(e) => setEndereco(e.target.value)}
          aria-describedby={`${id}-explicacao`}
          autoComplete="street-address"
          className={cn(
            "rolagem-wf min-h-[84px] w-full resize-y border px-3 py-2.5 text-sm outline-none focus-visible:ring-1 focus-visible:ring-ring",
            campo,
            "h-auto",
          )}
        />
      </div>
      {erro && <MensagemErro alerta>{erro}</MensagemErro>}
      <div className="flex flex-wrap items-center justify-end gap-3">
        <span role="status" className="mr-auto text-[13px] text-success">
          {salvo ? SALVO : ""}
        </span>
        <BotaoPrincipal
          type="submit"
          disabled={salvando}
          carregando={salvando}
          textoCarregando="Salvando"
        >
          Salvar
        </BotaoPrincipal>
      </div>
    </form>
  );
}
