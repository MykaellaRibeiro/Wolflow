// "Enviar teste" do e-mail (B36, Manywolf docs/recados-front.md:818-843): um componente só para o modelo
// (EmailTemplateEditor), o detalhe da campanha (EmailCampaignDetail) e a revisão da nova campanha (EmailCampaignNew).
// A janela tem o "Enviar para", já preenchido com o e-mail de quem está logado (useSession), que aceita até 5 endereços,
// um por linha ou separados por vírgula. A tela normaliza (sem espaços nas pontas, minúsculas, sem repetidos) e manda
// { template_id | campaign_id, emails } à mw-email-send-test. Depois: "Teste enviado para: <lista>." e, para cada
// pulado, "Não enviado para <endereço>: <motivo>." com o motivo do servidor como veio. Erro: o texto da Edge como veio.
// O teste usa o que está salvo: com `bloqueio` (modelo não salvo), a janela só mostra o motivo e não chama a Edge.
import { useId, useRef, useState } from "react";
import { useMutation } from "@tanstack/react-query";

import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Textarea } from "@/components/ui/textarea";
import { BotaoPrincipal, BotaoSecundario, MensagemErro } from "@/components/wolflow/base";
import { useSession } from "@/hooks/useSession";
import {
  ApiError,
  messageFor,
  sendEmailTest,
  type AlvoTeste,
  type ResultadoTeste,
} from "@/lib/api";

const MAX = 5;
const JANELA =
  "max-h-[calc(100dvh-32px)] w-[calc(100vw-32px)] max-w-[480px] overflow-y-auto rounded-panel border-0 bg-card shadow-modal";
const AJUDA = "Um por linha ou separados por vírgula. Até 5.";
const ACIMA = "Até 5 e-mails por teste.";

/** Sem espaços nas pontas, minúsculas, sem vazios e sem repetidos, na ordem digitada. */
const normalizar = (texto: string) => [
  ...new Set(
    texto
      .split(/[\n,]/)
      .map((e) => e.trim().toLowerCase())
      .filter(Boolean),
  ),
];

export function EnviarTeste({
  alvo,
  bloqueio = null,
}: {
  /** null: nada salvo ainda (vem junto com o `bloqueio`). */
  alvo: AlvoTeste | null;
  /** Motivo para não enviar agora (ex.: modelo com mudança não salva). */
  bloqueio?: string | null;
}) {
  const { user } = useSession();
  const ids = { campo: useId(), ajuda: useId() };
  const [aberto, setAberto] = useState(false);
  // null: ainda não mexeu; vale o e-mail da sessão. O que a pessoa digitou fica entre uma abertura e outra.
  const [digitado, setDigitado] = useState<string | null>(null);
  const [erro, setErro] = useState<string | null>(null);
  const [resultado, setResultado] = useState<(ResultadoTeste & { mandados: string[] }) | null>(
    null,
  );
  // Um pedido de cada vez: o ref barra o clique duplo antes de a tela redesenhar.
  const trava = useRef(false);
  const enviar = useMutation({
    mutationFn: (v: { alvo: AlvoTeste; emails: string[] }) => sendEmailTest(v.alvo, v.emails),
  });

  const valor = digitado ?? user?.email?.trim() ?? "";
  const emails = normalizar(valor);
  const acima = emails.length > MAX;
  const motivoBloqueio = bloqueio ?? (alvo ? null : messageFor(null));

  async function mandar() {
    if (!alvo || bloqueio || emails.length === 0 || acima || trava.current) return;
    trava.current = true;
    setErro(null);
    setResultado(null);
    try {
      const r = await enviar.mutateAsync({ alvo, emails });
      setResultado({ ...r, mandados: emails });
    } catch (err) {
      setErro(err instanceof ApiError ? err.message : messageFor(null));
    } finally {
      trava.current = false;
    }
  }

  const pulados = new Set(resultado?.pulados.map((p) => p.email.trim().toLowerCase()));
  const foram =
    resultado && resultado.enviados > 0 ? resultado.mandados.filter((e) => !pulados.has(e)) : [];

  return (
    <Dialog
      open={aberto}
      onOpenChange={(v) => {
        setAberto(v);
        if (!v) {
          setErro(null);
          setResultado(null);
        }
      }}
    >
      <DialogTrigger asChild>
        <BotaoSecundario type="button">Enviar teste</BotaoSecundario>
      </DialogTrigger>
      <DialogContent className={JANELA} aria-describedby={undefined}>
        <DialogHeader>
          <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Enviar teste
          </DialogTitle>
        </DialogHeader>
        {motivoBloqueio ? (
          <div className="flex flex-col gap-5">
            <MensagemErro alerta>{motivoBloqueio}</MensagemErro>
            <div className="flex justify-end">
              <DialogClose asChild>
                <BotaoSecundario type="button">Fechar</BotaoSecundario>
              </DialogClose>
            </div>
          </div>
        ) : (
          <form
            noValidate
            className="flex flex-col gap-5"
            onSubmit={(e) => {
              e.preventDefault();
              void mandar();
            }}
          >
            <div className="flex flex-col gap-1.5">
              <label htmlFor={ids.campo} className="text-[13px] font-medium">
                Enviar para
              </label>
              <Textarea
                id={ids.campo}
                value={valor}
                rows={3}
                autoComplete="off"
                spellCheck={false}
                aria-describedby={ids.ajuda}
                aria-invalid={acima || undefined}
                onChange={(e) => setDigitado(e.target.value)}
                className="min-h-[88px] rounded-lg bg-sunken font-mono text-[13px] [overflow-wrap:anywhere] aria-[invalid=true]:border-destructive"
              />
              <span id={ids.ajuda} className="text-xs text-subtle">
                {AJUDA}
              </span>
              {acima && <MensagemErro>{ACIMA}</MensagemErro>}
            </div>

            {resultado && (
              <div
                role="status"
                className="flex flex-col gap-1 text-[13px] [overflow-wrap:anywhere]"
              >
                {foram.length > 0 && (
                  <p className="text-success">
                    Teste enviado para: <span data-email>{foram.join(", ")}</span>.
                  </p>
                )}
                {resultado.pulados.map((p) => (
                  <p key={p.email} className="text-muted-foreground">
                    Não enviado para <span data-email>{p.email}</span>: {p.motivo}
                  </p>
                ))}
              </div>
            )}
            {erro && <MensagemErro alerta>{erro}</MensagemErro>}

            <div className="flex justify-end gap-2">
              <DialogClose asChild>
                <BotaoSecundario type="button" disabled={enviar.isPending}>
                  Fechar
                </BotaoSecundario>
              </DialogClose>
              <BotaoPrincipal
                type="submit"
                carregando={enviar.isPending}
                disabled={emails.length === 0 || acima}
              >
                {enviar.isPending ? "Enviando…" : "Enviar teste"}
              </BotaoPrincipal>
            </div>
          </form>
        )}
      </DialogContent>
    </Dialog>
  );
}
