// Seção WhatsApp da tela de Canais: lista os números do workspace (wa_accounts, todo membro lê, sem Realtime) e, para
// o admin, conecta por QR Code, reconecta, desconecta e remove pela mw-wa-connect. Uma chamada de cada vez: o ref barra
// o clique duplo antes de a tela redesenhar. Depois de cada ação, relê a lista.
import { useEffect, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Phone, Plus } from "lucide-react";

import {
  Aviso,
  BotaoPrincipal,
  EstadoErro,
  EstadoVazio,
  ListaEsqueleto,
  MensagemErro,
  PecaAoAdmin,
  SemPermissao,
} from "@/components/wolflow/base";
import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  WA_LOAD_FALLBACK,
  listWaAccounts,
  waConnect,
  waDisconnect,
  waRemove,
  type WaError,
} from "@/lib/api";
import { CartaoNumero, type AcaoNumero } from "./CartaoNumero";
import { JanelaQr, type QrNaTela } from "./JanelaQr";
import { FRASE_LIMITE, LIMITE_NUMEROS, mensagem } from "./rotulos";

export function SecaoWhatsApp() {
  const { active, role } = useWorkspace();
  if (!active) return null;
  return (
    <Secao
      key={active.id}
      workspaceId={active.id}
      timeZone={active.timezone}
      admin={role === "admin"}
    />
  );
}

// "novo" é o Conectar número; o resto é o id do número.
type Acao = { tipo: AcaoNumero; chave: string };

function Secao({
  workspaceId,
  timeZone,
  admin,
}: {
  workspaceId: string;
  timeZone: string;
  admin: boolean;
}) {
  const queryClient = useQueryClient();
  const chave = ["wa-accounts", workspaceId];
  const lista = useQuery({
    queryKey: chave,
    queryFn: () => listWaAccounts(workspaceId),
    retry: false,
  });
  const [acao, setAcao] = useState<Acao | null>(null);
  const emCurso = useRef(false);
  const [erro, setErro] = useState<{ chave: string; texto: string } | null>(null);
  const [janela, setJanela] = useState<QrNaTela | null>(null);
  const janelaRef = useRef(janela);
  janelaRef.current = janela;
  const [aviso, setAviso] = useState<string | null>(null);
  const avisoRef = useRef<HTMLDivElement>(null);
  const tituloRef = useRef<HTMLHeadingElement>(null);
  const [focarTitulo, setFocarTitulo] = useState(false);

  const recarregar = () => queryClient.invalidateQueries({ queryKey: chave });

  // Conectar, Reconectar e Gerar outro QR. Pedido da janela que fechou no meio: o resultado é descartado.
  async function conectar(id: string | null, daJanela = false) {
    if (emCurso.current) return;
    emCurso.current = true;
    setAcao({ tipo: "connect", chave: daJanela ? "janela" : (id ?? "novo") });
    setErro(null);
    setAviso(null);
    try {
      const r = await waConnect(workspaceId, id);
      if (daJanela && !janelaRef.current) return;
      if (r.status === "connected") {
        setJanela(null);
        setAviso("Número conectado.");
      } else {
        setJanela((j) => ({
          id: r.wa_account_id,
          qr: r.qr,
          erro: null,
          geracao: (j?.geracao ?? 0) + 1,
        }));
      }
    } catch (err) {
      if (daJanela && !janelaRef.current) return;
      const doQr = (err as WaError).waAccountId ?? null;
      if (doQr || janelaRef.current) {
        // 502 do QR (traz o id) ou falha com a janela aberta: o erro fica na janela, com o "Gerar outro QR".
        setJanela((j) => ({
          id: doQr ?? j!.id,
          qr: null,
          erro: mensagem(err),
          geracao: (j?.geracao ?? 0) + 1,
        }));
      } else {
        setErro({ chave: id ?? "novo", texto: mensagem(err) });
      }
    } finally {
      emCurso.current = false;
      setAcao(null);
      void recarregar();
    }
  }

  async function gerenciar(tipo: "disconnect" | "remove", id: string): Promise<boolean> {
    if (emCurso.current) return false;
    emCurso.current = true;
    setAcao({ tipo, chave: id });
    setErro(null);
    setAviso(null);
    try {
      await (tipo === "disconnect" ? waDisconnect : waRemove)(workspaceId, id);
      setFocarTitulo(true);
      return true;
    } catch (err) {
      setErro({ chave: id, texto: mensagem(err) });
      return false;
    } finally {
      await recarregar();
      emCurso.current = false;
      setAcao(null);
    }
  }

  function aoConectar() {
    setJanela(null);
    setAviso("Número conectado.");
    void recarregar();
  }

  useEffect(() => {
    if (aviso) avisoRef.current?.focus();
  }, [aviso]);
  useEffect(() => {
    if (!focarTitulo || lista.isFetching) return;
    tituloRef.current?.focus();
    setFocarTitulo(false);
  }, [focarTitulo, lista.isFetching]);

  const contas = lista.data ?? [];
  const ativos = contas.filter((c) => c.status !== "disconnected").length;
  const noLimite = ativos >= LIMITE_NUMEROS;
  const sucesso = !lista.isPending && !lista.error && contas.length > 0;

  const botaoConectar = (
    <BotaoPrincipal
      onClick={() => void conectar(null)}
      carregando={acao?.chave === "novo"}
      textoCarregando="Gerando QR Code"
      disabled={noLimite || (acao !== null && acao.chave !== "novo")}
      aria-describedby={noLimite ? "wa-limite" : undefined}
    >
      <Plus className="size-4" aria-hidden />
      Conectar número
    </BotaoPrincipal>
  );

  let corpo;
  if (lista.isPending) {
    corpo = <ListaEsqueleto linhas={2} rotulo="Carregando números de WhatsApp" />;
  } else if (lista.error) {
    corpo =
      lista.error instanceof ApiError && lista.error.code === "42501" ? (
        <SemPermissao texto="Você não tem permissão para ver os números de WhatsApp deste workspace." />
      ) : (
        <EstadoErro texto={WA_LOAD_FALLBACK} onTentar={() => void lista.refetch()} />
      );
  } else if (contas.length === 0) {
    corpo = admin ? (
      <EstadoVazio
        icone={Phone}
        texto="Conecte um número de WhatsApp lendo o QR Code no celular. Você pode ter até 3 números conectados."
        acao={botaoConectar}
      />
    ) : (
      <EstadoVazio
        icone={Phone}
        texto="Nenhum número de WhatsApp conectado ainda."
        nota="Peça a um administrador para conectar um número."
      />
    );
  } else {
    corpo = (
      <ul className="grid gap-4 [grid-template-columns:repeat(auto-fill,minmax(min(100%,340px),1fr))]">
        {contas.map((conta) => (
          <CartaoNumero
            key={conta.id}
            conta={conta}
            timeZone={timeZone}
            admin={admin}
            ocupado={acao !== null}
            acao={acao?.chave === conta.id ? acao.tipo : null}
            noLimite={noLimite}
            erro={erro?.chave === conta.id ? erro.texto : null}
            onReconectar={() => void conectar(conta.id)}
            onDesconectar={() => gerenciar("disconnect", conta.id)}
            onRemover={() => gerenciar("remove", conta.id)}
          />
        ))}
      </ul>
    );
  }

  return (
    <section aria-labelledby="wa-titulo" className="flex flex-col gap-4 border-t pt-6">
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div className="flex flex-col gap-1">
          <h2
            id="wa-titulo"
            ref={tituloRef}
            tabIndex={-1}
            className="text-[16px] font-semibold outline-none"
          >
            WhatsApp
          </h2>
          <p className="text-[13px] text-muted-foreground">
            Números conectados por QR Code para os disparos em grupos.
          </p>
        </div>
        {sucesso &&
          (admin ? (
            botaoConectar
          ) : (
            <PecaAoAdmin>Só o admin do workspace conecta e gerencia os números.</PecaAoAdmin>
          ))}
      </div>
      {sucesso && (
        <span className="-mt-2 font-mono text-xs text-subtle">
          {ativos} de {LIMITE_NUMEROS}
          {admin && noLimite && (
            <span id="wa-limite" className="font-sans text-[13px]">
              {" "}
              · {FRASE_LIMITE}
            </span>
          )}
        </span>
      )}

      {aviso && (
        <Aviso
          ref={avisoRef}
          tom="sucesso"
          role="status"
          tabIndex={-1}
          className="focus:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        >
          <span>{aviso}</span>
        </Aviso>
      )}
      {erro?.chave === "novo" && <MensagemErro alerta>{erro.texto}</MensagemErro>}

      {corpo}

      <JanelaQr
        janela={janela}
        gerando={acao?.chave === "janela"}
        onGerar={() => janela && void conectar(janela.id, true)}
        onFechar={() => setJanela(null)}
        onConectado={aoConectar}
      />
    </section>
  );
}
