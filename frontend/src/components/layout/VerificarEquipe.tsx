// Confirmação da equipe Wolf (B38, Manywolf docs/recados-front.md:852-864): login @wolfgestao.com ainda não verificado,
// aberta pelo "Confirmar agora" da faixa do topo do app (não bloqueia o app; "Voltar ao app" fecha). "Enviar código"
// (mw-staff-verify send) → o campo do código → "Confirmar" (mw-staff-verify confirm). As mensagens do servidor aparecem
// como vieram. O bloco não define espera para reenviar: "Enviar outro código" fica disponível e quem segura é o limite
// do servidor (429). Já verificado no send, segue para o app.
// B42 e B42b (recados-front.md:1020-1026, 1102-1110): o código tem de 6 a 8 números (o e-mail manda 6 até o deploy e 8
// depois). Um campo só: só números (colar "123 456" ou "1234-5678" funciona; espaço e traço saem), e o "Confirmar"
// manda com 6, 7 ou 8; fora disso, "Digite os números do código que chegou no seu e-mail." sem chamar. Sem confirmar
// sozinho (6 pode ser o começo de 8). O 403 com motivo "blocked" trava a tela: o aviso do bloqueio, sem novo envio nem
// nova tentativa. Os 429 (global_limit e cooldown) aparecem como vieram.
import { useRef, useState, type ReactNode } from "react";

import { Logo } from "@/components/brand/Logo";
import { Input } from "@/components/ui/input";
import {
  BotaoPrincipal,
  BotaoSecundario,
  CardWf,
  MensagemErro,
  campo,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { ApiError, SEM_TEXTO, staffVerify } from "@/lib/api";

const ENVIADO = "Código enviado. Ele vale por 10 minutos.";
const FORMATO = "Digite os números do código que chegou no seu e-mail.";
const BLOQUEADO = "Seu acesso foi bloqueado. Peça para alguém da equipe Wolf liberar.";
// Só os números do que foi digitado ou colado (espaço, traço e o resto saem); até 12, para o erro de formato aparecer.
const soNumeros = (v: string) => v.replace(/\D/g, "").slice(0, 12);
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : SEM_TEXTO);

export function VerificarEquipe({
  onVerificado,
  acoes,
}: {
  onVerificado: () => void;
  /** Os botões do rodapé (Voltar ao app e Sair, da casca). */
  acoes: ReactNode;
}) {
  const [enviado, setEnviado] = useState(false);
  const [codigo, setCodigo] = useState("");
  const [ocupado, setOcupado] = useState<"enviar" | "confirmar" | null>(null);
  const [aviso, setAviso] = useState<string | null>(null);
  const [erro, setErro] = useState<string | null>(null);
  const [bloqueado, setBloqueado] = useState(false);
  // Um pedido de cada vez: o ref barra o clique duplo.
  const trava = useRef(false);
  const campoRef = useRef<HTMLInputElement>(null);

  function falhou(err: unknown) {
    if (err instanceof ApiError && err.code === "blocked") {
      setBloqueado(true);
      setErro(null);
      setAviso(null);
      return;
    }
    setErro(textoErro(err));
  }

  async function enviar() {
    if (trava.current || bloqueado) return;
    trava.current = true;
    setOcupado("enviar");
    setErro(null);
    try {
      const r = await staffVerify({ action: "send" });
      if (r.verificado) return onVerificado();
      setEnviado(true);
      setCodigo("");
      setAviso(ENVIADO);
      requestAnimationFrame(() => campoRef.current?.focus());
    } catch (err) {
      falhou(err);
    } finally {
      trava.current = false;
      setOcupado(null);
    }
  }

  async function confirmar(code: string) {
    if (trava.current || bloqueado) return;
    if (!/^\d{6,8}$/.test(code)) return setErro(FORMATO);
    trava.current = true;
    setOcupado("confirmar");
    setErro(null);
    try {
      const r = await staffVerify({ action: "confirm", code });
      if (r.verificado) return onVerificado();
      setErro(SEM_TEXTO);
    } catch (err) {
      falhou(err);
      if (!(err instanceof ApiError && err.code === "blocked")) {
        // Código errado ou vencido: o campo volta vazio para digitar de novo.
        setCodigo("");
        requestAnimationFrame(() => campoRef.current?.focus());
      }
    } finally {
      trava.current = false;
      setOcupado(null);
    }
  }

  return (
    <main className="flex min-h-dvh flex-col">
      <div className="relative grid flex-1 place-items-center overflow-hidden px-4 py-12">
        <div
          aria-hidden
          className="pointer-events-none absolute -bottom-20 left-1/2 h-[500px] w-[900px] max-w-[160vw] -translate-x-1/2 rounded-full bg-[radial-gradient(ellipse_at_center_bottom,hsl(var(--flame)/0.22)_0%,hsl(var(--primary)/0.10)_35%,transparent_70%)] blur-[40px]"
        />
        <CardWf className="relative flex w-full max-w-[400px] flex-col gap-6 rounded-panel p-7">
          <Logo variante="conjunto" grande className="self-center" />
          <div className="flex flex-col gap-1.5">
            <h1 className="font-display text-[34px] font-normal leading-[1.05] tracking-[-0.02em] text-title">
              Confirme que este e-mail é seu
            </h1>
            <p className="text-pretty text-[15px] text-muted-foreground">
              {enviado
                ? "Enviamos um código para o seu e-mail da Wolf."
                : "Para entrar como equipe Wolf, mandamos um código para o seu e-mail da Wolf."}
            </p>
          </div>

          {bloqueado ? (
            <MensagemErro alerta>{BLOQUEADO}</MensagemErro>
          ) : enviado ? (
            <form
              noValidate
              className="flex flex-col gap-4"
              onSubmit={(e) => {
                e.preventDefault();
                void confirmar(codigo);
              }}
              aria-busy={ocupado !== null}
            >
              <div className="flex flex-col gap-2">
                <label htmlFor="codigo-equipe" className="text-[13px] font-medium">
                  Código
                </label>
                <Input
                  ref={campoRef}
                  id="codigo-equipe"
                  type="text"
                  inputMode="numeric"
                  autoComplete="one-time-code"
                  spellCheck={false}
                  value={codigo}
                  onChange={(e) => {
                    setCodigo(soNumeros(e.target.value));
                    if (erro) setErro(null);
                  }}
                  disabled={ocupado !== null}
                  aria-invalid={erro === FORMATO || undefined}
                  aria-describedby={erro ? "codigo-erro" : undefined}
                  className={cn(campo, "h-12 text-center font-mono text-lg tracking-[0.2em]")}
                />
              </div>
              {aviso && !erro && (
                <p role="status" className="text-[13px] text-muted-foreground">
                  {aviso}
                </p>
              )}
              {erro && (
                <MensagemErro id="codigo-erro" alerta>
                  {erro}
                </MensagemErro>
              )}
              <BotaoPrincipal
                type="submit"
                className="w-full"
                carregando={ocupado === "confirmar"}
                textoCarregando="Confirmando"
                disabled={codigo.length === 0 || ocupado === "enviar"}
              >
                Confirmar
              </BotaoPrincipal>
              <BotaoSecundario
                type="button"
                className="w-full"
                carregando={ocupado === "enviar"}
                disabled={ocupado === "confirmar"}
                onClick={() => void enviar()}
              >
                Enviar outro código
              </BotaoSecundario>
            </form>
          ) : (
            <div className="flex flex-col gap-4">
              {erro && <MensagemErro alerta>{erro}</MensagemErro>}
              <BotaoPrincipal
                type="button"
                className="w-full"
                carregando={ocupado === "enviar"}
                textoCarregando="Enviando"
                onClick={() => void enviar()}
              >
                Enviar código
              </BotaoPrincipal>
            </div>
          )}
          <div className="flex flex-wrap justify-center gap-2">{acoes}</div>
        </CardWf>
      </div>
    </main>
  );
}
