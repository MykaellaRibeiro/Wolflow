// Cartão de um número de WhatsApp: nome do perfil ou telefone, status, motivo traduzido quando desconectado e
// "conectado desde" no fuso do workspace. Ações só para o admin (é só UX: a Edge decide): Desconectar em pending_qr e
// connected; Reconectar e Remover em disconnected. Desconectar e Remover pedem confirmação.
import { useRef, useState } from "react";
import { Phone } from "lucide-react";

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
  Etiqueta,
  MensagemErro,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import type { WaAccount } from "@/lib/api";
import { STATUS_NUMERO, dataHora, motivo, perfilAlemDoTelefone, telefone } from "./rotulos";

const DESCONECTAR =
  "Desconectar este número? Os disparos para grupos deste número param até ele ser conectado de novo.";
const REMOVER =
  "Remover este número? O histórico fica guardado, mas para usar de novo será preciso ler o QR Code.";
const JANELA = "max-w-[440px] rounded-panel border-0 bg-card shadow-modal";
const destrutivo = "text-muted-foreground hover:border-destructive hover:text-destructive";

export type AcaoNumero = "connect" | "disconnect" | "remove";

export function CartaoNumero({
  conta,
  timeZone,
  admin,
  ocupado,
  acao,
  noLimite,
  erro,
  onReconectar,
  onDesconectar,
  onRemover,
}: {
  conta: WaAccount;
  timeZone: string;
  admin: boolean;
  ocupado: boolean;
  acao: AcaoNumero | null;
  noLimite: boolean;
  erro: string | null;
  onReconectar: () => void;
  onDesconectar: () => Promise<boolean>;
  onRemover: () => Promise<boolean>;
}) {
  const st = STATUS_NUMERO[conta.status] ?? { rotulo: "Situação desconhecida", tom: "neutro" };
  const perfil = perfilAlemDoTelefone(conta);
  const nome = perfil || (conta.phone ? telefone(conta.phone) : "Número ainda não conectado");
  const soTelefone = !perfil && Boolean(conta.phone);
  const desconectado = conta.status === "disconnected";

  return (
    <li>
      <CardWf className="flex h-full flex-col gap-4 p-5">
        <div className="flex items-start gap-3">
          <span
            aria-hidden
            className="grid size-11 shrink-0 place-items-center rounded-full bg-lavender text-primary"
          >
            <Phone className="size-5" strokeWidth={1.5} />
          </span>
          <div className="flex min-w-0 flex-1 flex-wrap items-start gap-x-3 gap-y-1.5">
            <div className="flex min-w-0 flex-1 basis-40 flex-col">
              <span
                className={cn(
                  "font-semibold [overflow-wrap:anywhere]",
                  soTelefone && "font-mono text-[15px] font-medium",
                )}
              >
                {nome}
              </span>
              {perfil && conta.phone && (
                <span className="font-mono text-xs text-muted-foreground">
                  {telefone(conta.phone)}
                </span>
              )}
            </div>
            <Etiqueta tom={st.tom}>
              <span className="sr-only">Situação: </span>
              {st.rotulo}
            </Etiqueta>
          </div>
        </div>

        {conta.status === "connected" && conta.connected_at && (
          <div className="flex flex-col border-t pt-3.5 font-mono text-xs">
            <span className="text-[11px] text-subtle">conectado desde</span>
            <time dateTime={conta.connected_at}>{dataHora(conta.connected_at, timeZone)}</time>
          </div>
        )}
        {desconectado && (
          <p className="border-t pt-3.5 text-[13px] text-muted-foreground">
            {motivo(conta.status_reason)}
          </p>
        )}

        {admin && (
          <div className="mt-auto flex flex-wrap gap-2">
            {desconectado ? (
              <>
                <BotaoSecundario
                  className="h-9 px-3 text-[13px]"
                  disabled={(ocupado && acao !== "connect") || noLimite}
                  carregando={acao === "connect"}
                  onClick={onReconectar}
                  aria-label={acao === "connect" ? undefined : `Reconectar ${nome}`}
                >
                  {acao === "connect" ? "Gerando QR Code" : "Reconectar"}
                </BotaoSecundario>
                <Confirmar
                  rotulo="Remover"
                  titulo="Remover número"
                  texto={REMOVER}
                  nome={nome}
                  ocupado={ocupado}
                  carregando={acao === "remove"}
                  onConfirmar={onRemover}
                />
              </>
            ) : (
              <>
                {/* pending_qr: a janela fechada não deixa o número sem saída; connect com o id gera QR novo. */}
                {conta.status === "pending_qr" && (
                  <BotaoSecundario
                    className="h-9 px-3 text-[13px]"
                    disabled={ocupado && acao !== "connect"}
                    carregando={acao === "connect"}
                    onClick={onReconectar}
                    aria-label={acao === "connect" ? undefined : `Mostrar QR Code de ${nome}`}
                  >
                    {acao === "connect" ? "Gerando QR Code" : "Mostrar QR Code"}
                  </BotaoSecundario>
                )}
                <Confirmar
                  rotulo="Desconectar"
                  titulo="Desconectar número"
                  texto={DESCONECTAR}
                  nome={nome}
                  ocupado={ocupado}
                  carregando={acao === "disconnect"}
                  onConfirmar={onDesconectar}
                />
              </>
            )}
          </div>
        )}
        {erro && <MensagemErro alerta>{erro}</MensagemErro>}
      </CardWf>
    </li>
  );
}

function Confirmar({
  rotulo,
  titulo,
  texto,
  nome,
  ocupado,
  carregando,
  onConfirmar,
}: {
  rotulo: string;
  titulo: string;
  texto: string;
  nome: string;
  ocupado: boolean;
  carregando: boolean;
  onConfirmar: () => Promise<boolean>;
}) {
  const [aberta, setAberta] = useState(false);
  // Feito: o botão some (o cartão muda ou sai) e a seção leva o foco ao título; a janela não devolve o foco.
  const feito = useRef(false);
  async function confirmar() {
    feito.current = await onConfirmar();
    setAberta(false);
  }
  return (
    <AlertDialog open={aberta} onOpenChange={(v) => !carregando && setAberta(v)}>
      <AlertDialogTrigger asChild>
        <BotaoSecundario
          className={cn("h-9 px-3 text-[13px]", destrutivo)}
          disabled={ocupado}
          aria-label={`${rotulo} ${nome}`}
        >
          {rotulo}
        </BotaoSecundario>
      </AlertDialogTrigger>
      <AlertDialogContent
        className={JANELA}
        onCloseAutoFocus={(e) => {
          if (feito.current) e.preventDefault();
          feito.current = false;
        }}
      >
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            {titulo}
          </AlertDialogTitle>
          <AlertDialogDescription>{texto}</AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel className="rounded-lg" disabled={carregando}>
            Cancelar
          </AlertDialogCancel>
          {/* Sem AlertDialogAction: ele fecharia a janela antes de a chamada terminar. */}
          <BotaoConfirmar destrutivo carregando={carregando} onClick={() => void confirmar()}>
            {rotulo}
          </BotaoConfirmar>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
