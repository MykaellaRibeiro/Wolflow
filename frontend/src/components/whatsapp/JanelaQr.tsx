// Janela do QR Code: mostra a imagem que a mw-wa-connect devolveu e consulta o número a cada 3 s até ele virar
// connected (a seção fecha a janela) ou disconnected (mostra o motivo), até a janela fechar ou até 2 min (aí o QR pode
// ter expirado). Cada QR novo reinicia a contagem. O qr fica só na memória da tela, nunca em log nem armazenamento.
import { useEffect, useRef, useState } from "react";

import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Aviso, BotaoPrincipal, BotaoSecundario, Esqueleto } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { getWaAccountStatus } from "@/lib/api";
import { motivo } from "./rotulos";

const INTERVALO_MS = 3_000;
const PRAZO_MS = 120_000;
const JANELA = "max-w-[440px] rounded-panel border-0 bg-card shadow-modal";

export type QrNaTela = { id: string; qr: string | null; erro: string | null; geracao: number };
type Fase = { tipo: "aguardando" } | { tipo: "expirou" } | { tipo: "desconectou"; texto: string };

export function JanelaQr({
  janela,
  gerando,
  onGerar,
  onFechar,
  onConectado,
}: {
  janela: QrNaTela | null;
  gerando: boolean;
  onGerar: () => void;
  onFechar: () => void;
  onConectado: () => void;
}) {
  const [fase, setFase] = useState<Fase>({ tipo: "aguardando" });
  const conectado = useRef(onConectado);
  conectado.current = onConectado;
  // Conectou: a seção leva o foco ao aviso de sucesso; a janela não devolve o foco ao botão.
  const conectou = useRef(false);
  const id = janela?.id ?? null;
  const geracao = janela?.geracao ?? 0;
  const temQr = Boolean(janela?.qr);

  useEffect(() => {
    setFase({ tipo: "aguardando" });
    if (!id || !temQr) return;
    let viva = true;
    let timer = 0;
    const inicio = Date.now();
    const consultar = async () => {
      if (Date.now() - inicio >= PRAZO_MS) return setFase({ tipo: "expirou" });
      try {
        const s = await getWaAccountStatus(id);
        if (!viva) return;
        if (s?.status === "connected") {
          conectou.current = true;
          return conectado.current();
        }
        if (s?.status === "disconnected") {
          return setFase({ tipo: "desconectou", texto: motivo(s.status_reason) });
        }
      } catch {
        // leitura que falhou: tenta de novo na próxima volta
      }
      if (viva) timer = window.setTimeout(() => void consultar(), INTERVALO_MS);
    };
    timer = window.setTimeout(() => void consultar(), INTERVALO_MS);
    return () => {
      viva = false;
      window.clearTimeout(timer);
    };
  }, [id, geracao, temQr]);

  const parado = fase.tipo !== "aguardando";

  return (
    <AlertDialog open={janela !== null} onOpenChange={(v) => !v && onFechar()}>
      <AlertDialogContent
        className={JANELA}
        onCloseAutoFocus={(e) => {
          if (conectou.current) e.preventDefault();
          conectou.current = false;
        }}
      >
        <AlertDialogHeader>
          <AlertDialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Conectar número de WhatsApp
          </AlertDialogTitle>
          <AlertDialogDescription>
            Abra o WhatsApp no celular, toque em Aparelhos conectados e leia o código.
          </AlertDialogDescription>
        </AlertDialogHeader>

        <div className="flex flex-col items-center gap-3">
          {gerando ? (
            <Esqueleto className="aspect-square w-full max-w-[264px] rounded-xl" />
          ) : janela?.qr ? (
            // Fundo branco nos dois temas: o leitor do WhatsApp precisa da margem clara em volta do código.
            <div
              className={cn(
                "w-full max-w-[264px] rounded-xl bg-white p-3 shadow-card transition-opacity",
                parado && "opacity-25",
              )}
            >
              <img
                src={janela.qr}
                alt="QR Code para conectar o WhatsApp"
                className="aspect-square w-full [image-rendering:pixelated]"
              />
            </div>
          ) : null}
          {!gerando && janela?.erro && (
            <Aviso tom="erro" role="alert" className="w-full">
              <span>{janela.erro}</span>
            </Aviso>
          )}
          <p role="status" className="flex min-h-5 items-center gap-2 text-[13px]">
            {!gerando && janela?.qr && fase.tipo === "aguardando" && (
              <>
                <span
                  aria-hidden
                  className="size-2 rounded-full bg-flame motion-safe:animate-pulse"
                />
                Aguardando leitura
              </>
            )}
            {!gerando && fase.tipo === "expirou" && "O QR Code pode ter expirado."}
            {!gerando && fase.tipo === "desconectou" && fase.texto}
          </p>
        </div>

        <AlertDialogFooter>
          <AlertDialogCancel className="rounded-lg">Fechar</AlertDialogCancel>
          {/* QR parado, expirado ou com erro: gerar outro vira a ação principal. */}
          {parado || !janela?.qr ? (
            <BotaoPrincipal
              carregando={gerando}
              textoCarregando="Gerando QR Code"
              onClick={onGerar}
            >
              Gerar outro QR
            </BotaoPrincipal>
          ) : (
            <BotaoSecundario carregando={gerando} onClick={onGerar}>
              {gerando ? "Gerando QR Code" : "Gerar outro QR"}
            </BotaoSecundario>
          )}
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
