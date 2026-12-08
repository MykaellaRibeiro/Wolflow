import { useEffect, useRef, useState } from "react";
import { Link } from "@tanstack/react-router";
import { Link2, Plus } from "lucide-react";

import { IgAccountCard } from "@/components/channels/IgAccountCard";
import { SecaoEmail } from "@/components/channels/SecaoEmail";
import { SecaoWhatsApp } from "@/components/whatsapp/SecaoWhatsApp";
import {
  Aviso,
  BotaoPrincipal,
  CabecalhoPagina,
  Destaque,
  EstadoErro,
  EstadoVazio,
  ListaEsqueleto,
  MensagemErro,
  PecaAoAdmin,
  SemPermissao,
} from "@/components/wolflow/base";
import { useIgAccounts } from "@/hooks/useIgAccounts";
import { ApiError, messageFor } from "@/lib/api";

// Valores de ?ig= iguais aos resultados do callback do OAuth no backend (connected e reconnected são sucesso).
const IG_RESULTS: Record<string, { ok: boolean; text: string }> = {
  connected: { ok: true, text: "Conta do Instagram conectada." },
  reconnected: { ok: true, text: "Conta do Instagram conectada." },
  denied: { ok: false, text: "A conexão foi cancelada no Instagram." },
  invalid: { ok: false, text: "O retorno do Instagram não é válido. Tente conectar de novo." },
  forbidden: { ok: false, text: "Só administradores podem conectar contas do Instagram." },
  already_connected: { ok: false, text: "Essa conta já está conectada a um workspace." },
  limit_reached: { ok: false, text: "Este workspace já tem 3 contas do Instagram conectadas." },
  not_professional: {
    ok: false,
    text: "A conta precisa ser profissional (comercial ou criador) no Instagram.",
  },
  failed: { ok: false, text: "Não foi possível conectar agora. Tente de novo em instantes." },
  // B42 (Manywolf docs/recados-front.md:1032-1033): o callback volta com ?ig=workspace_archived.
  workspace_archived: { ok: false, text: "Esta empresa está arquivada." },
};
const MAX_ACCOUNTS = 3;
const FALLBACK = "Não foi possível falar com o Instagram agora. Tente de novo em instantes.";

export function ChannelsPage({
  igResult,
  onIgResultRead,
}: {
  igResult?: string | undefined;
  onIgResultRead: () => void;
}) {
  const { accounts, loading, error, reload, isAdmin, startOauth } = useIgAccounts();
  // O aviso do retorno fica guardado aqui; o parâmetro sai da URL logo depois, sem recarregar.
  const [notice] = useState(() =>
    igResult ? (IG_RESULTS[igResult] ?? IG_RESULTS["failed"]!) : null,
  );
  const noticeRef = useRef<HTMLDivElement>(null);
  // Primeira conexão: o próximo passo é criar o fluxo.
  const [primeiraConexao] = useState(igResult === "connected");
  const [opening, setOpening] = useState<string | null>(null);
  // O erro aparece junto do botão que o causou: "novo" (Conectar) ou o id da conta (Reconectar).
  const [startError, setStartError] = useState<{ key: string; text: string } | null>(null);

  useEffect(() => {
    if (igResult) onIgResultRead();
  }, [igResult, onIgResultRead]);

  // O aviso já existe no primeiro desenho; o foco nele garante que o leitor de tela leia.
  useEffect(() => {
    if (notice) noticeRef.current?.focus();
  }, [notice]);

  // Voltar do Instagram pelo botão "voltar" pode restaurar a página do cache com o botão travado.
  useEffect(() => {
    const reset = (event: PageTransitionEvent) => {
      if (event.persisted) setOpening(null);
    };
    window.addEventListener("pageshow", reset);
    return () => window.removeEventListener("pageshow", reset);
  }, []);

  // Conectar e reconectar levam o navegador para a autorização no Instagram (url da Edge).
  async function openInstagram(key: string) {
    setOpening(key);
    setStartError(null);
    try {
      window.location.assign(await startOauth());
    } catch (err) {
      setStartError({ key, text: err instanceof ApiError ? err.message : FALLBACK });
      setOpening(null);
    }
  }

  const linked = accounts.filter((a) => a.status !== "disconnected").length;
  const atLimit = linked >= MAX_ACCOUNTS;
  const sucesso = !loading && !error && accounts.length > 0;

  const connectButton = (
    <BotaoPrincipal
      onClick={() => openInstagram("novo")}
      carregando={opening === "novo"}
      textoCarregando="Abrindo o Instagram"
      disabled={atLimit || (opening !== null && opening !== "novo")}
    >
      <Plus className="size-4" aria-hidden />
      Conectar Instagram
    </BotaoPrincipal>
  );

  let body;
  if (loading) {
    body = <ListaEsqueleto linhas={2} rotulo="Carregando contas do Instagram" />;
  } else if (error) {
    const texto = error instanceof ApiError ? error.message : messageFor(null);
    body =
      error instanceof ApiError && error.code === "42501" ? (
        <SemPermissao texto={texto} />
      ) : (
        <EstadoErro texto={texto} onTentar={reload} />
      );
  } else if (accounts.length === 0) {
    body = isAdmin ? (
      <EstadoVazio
        icone={Link2}
        texto="Conecte o Instagram para criar seu primeiro fluxo."
        acao={connectButton}
      />
    ) : (
      <EstadoVazio icone={Link2} texto="Peça a um administrador para conectar o Instagram." />
    );
  } else {
    body = (
      <ul className="grid gap-4 [grid-template-columns:repeat(auto-fill,minmax(min(100%,340px),1fr))]">
        {accounts.map((account) => (
          <IgAccountCard
            key={account.id}
            account={account}
            canReconnect={isAdmin}
            reconnecting={opening === account.id}
            erro={startError?.key === account.id ? startError.text : null}
            onReconnect={() => openInstagram(account.id)}
          />
        ))}
      </ul>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1020px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Configurações"
        titulo={<Destaque>Canais</Destaque>}
        apoio="Contas do Instagram, números de WhatsApp e o e-mail deste workspace."
        acao={
          sucesso &&
          (isAdmin ? (
            connectButton
          ) : (
            <PecaAoAdmin>Peça a um administrador para conectar o Instagram.</PecaAoAdmin>
          ))
        }
      />
      {sucesso && isAdmin && (
        <span className="-mt-3 font-mono text-xs text-subtle">
          {linked} de {MAX_ACCOUNTS} · Limite de 3 contas conectadas.
        </span>
      )}

      {notice && (
        <Aviso
          ref={noticeRef}
          tom={notice.ok ? "sucesso" : "erro"}
          tabIndex={-1}
          role={notice.ok ? "status" : "alert"}
          className="focus:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        >
          <span>{notice.text}</span>
          {primeiraConexao && (
            <BotaoPrincipal asChild className="self-start">
              <Link to="/flows">Criar meu primeiro fluxo</Link>
            </BotaoPrincipal>
          )}
        </Aviso>
      )}

      {startError?.key === "novo" && <MensagemErro alerta>{startError.text}</MensagemErro>}

      {body}

      <SecaoWhatsApp />

      <SecaoEmail />
    </div>
  );
}
