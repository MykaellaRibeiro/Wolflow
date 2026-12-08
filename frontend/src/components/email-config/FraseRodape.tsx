// Frase do motivo do rodapé (B5.4h): só o admin grava pela email_sender_footer_save; vazio volta ao texto padrão.
// Exige remetente e endereço cadastrados. A prévia mostra sempre a frase (digitada, gravada ou padrão), o endereço e
// "Descadastrar", tudo como texto. A checagem local repete a regra do banco só para avisar antes; o banco decide.
import { useEffect, useId, useRef, useState, type FormEvent } from "react";
import { useQueryClient } from "@tanstack/react-query";

import { BotaoPrincipal, BotaoSecundario, MensagemErro, campo } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { ApiError, saveEmailFooterReason, type EmailSenderSettings } from "@/lib/api";

const MIN = 10;
const MAX = 300;
const REGRA =
  "O motivo do rodapé precisa ter de 10 a 300 caracteres, em uma linha, sem link nem endereço de site e sem os sinais < e >.";
const SEM_REMETENTE =
  "Cadastre o nome do remetente e o endereço da empresa antes de personalizar o rodapé.";
const AVISO =
  "A frase vale para as campanhas agendadas a partir de agora. As já agendadas mantêm a frase de quando foram agendadas, e o envio de teste delas também mostra essa frase. O teste de um rascunho usa a frase atual.";
const padrao = (nome: string) =>
  `Você recebeu este e-mail porque autorizou receber comunicações de ${nome}.`;

// A mesma regra do check de email_sender_settings.footer_reason (migration 20261122120000).
function fraseValida(texto: string) {
  const t = texto.trim();
  return (
    t.length >= MIN &&
    t.length <= MAX &&
    !/[\p{Cc}<>]/u.test(t) &&
    !/(https?:|www\.|:\/\/|[\p{L}\p{N}_-]\.\p{L}{2,})/iu.test(t)
  );
}

export function FraseRodape({
  workspaceId,
  nomeWorkspace,
  atual,
  podeEditar,
  onSemPermissao,
}: {
  workspaceId: string;
  nomeWorkspace: string;
  atual: EmailSenderSettings | null;
  podeEditar: boolean;
  onSemPermissao: (mensagem: string) => void;
}) {
  const id = useId();
  const queryClient = useQueryClient();
  const gravada = atual?.footer_reason ?? "";
  const [frase, setFrase] = useState(gravada);
  // Releitura do servidor (depois de salvar) traz a frase gravada de volta para o campo.
  useEffect(() => setFrase(gravada), [gravada]);
  const [salvando, setSalvando] = useState<"frase" | "padrao" | null>(null);
  const emCurso = useRef(false);
  const [erro, setErro] = useState<string | null>(null);
  const [salvo, setSalvo] = useState<string | null>(null);

  const temRemetente = Boolean(atual?.from_name && atual.company_address);
  const fraseDaPrevia = (podeEditar ? frase : gravada).trim() || padrao(nomeWorkspace);

  async function gravar(texto: string, qual: "frase" | "padrao") {
    if (emCurso.current) return;
    setSalvo(null);
    // Campo vazio (ou só espaços) salva vazio, como o "Voltar ao padrão"; a regra local vale só para texto de verdade.
    if (qual === "frase" && texto.trim() && !fraseValida(texto)) {
      setErro(REGRA);
      return;
    }
    emCurso.current = true;
    setSalvando(qual);
    setErro(null);
    try {
      const nova = await saveEmailFooterReason(workspaceId, texto.trim());
      await queryClient.invalidateQueries({ queryKey: ["email-sender", workspaceId] });
      setFrase(nova ?? "");
      setSalvo(nova ? "Frase do rodapé salva." : "O rodapé voltou ao texto padrão.");
    } catch (err) {
      const msg =
        err instanceof ApiError
          ? err.message
          : "Não deu para salvar agora. Tente de novo em instantes.";
      if (err instanceof ApiError && err.code === "42501") onSemPermissao(msg);
      else setErro(msg);
    } finally {
      emCurso.current = false;
      setSalvando(null);
    }
  }

  function enviar(e: FormEvent) {
    e.preventDefault();
    void gravar(frase, "frase");
  }

  const desabilitado = !temRemetente || salvando !== null;

  return (
    <div className="flex flex-col gap-4 border-t pt-5">
      {podeEditar ? (
        <form className="flex flex-col gap-1.5" onSubmit={enviar} noValidate>
          <div className="flex items-baseline justify-between gap-3">
            <label htmlFor={`${id}-frase`} className="text-[13px] font-medium">
              Frase do rodapé
            </label>
            <span className="font-mono text-xs text-muted-foreground" aria-hidden>
              {frase.trim().length}/{MAX}
            </span>
          </div>
          <input
            id={`${id}-frase`}
            value={frase}
            maxLength={MAX + 50}
            disabled={!temRemetente}
            onChange={(e) => {
              setFrase(e.target.value);
              setErro(null);
              setSalvo(null);
            }}
            placeholder={padrao(nomeWorkspace)}
            aria-invalid={Boolean(erro) || undefined}
            aria-describedby={`${id}-ajuda ${id}-aviso`}
            className={cn(
              "w-full border px-3 text-sm outline-none focus-visible:ring-1 focus-visible:ring-ring disabled:cursor-not-allowed disabled:opacity-60",
              campo,
            )}
          />
          <span id={`${id}-ajuda`} className="sr-only">
            De {MIN} a {MAX} caracteres. Agora: {frase.trim().length}. Vazio usa o texto padrão.
          </span>
          {!temRemetente && <p className="text-[13px] text-muted-foreground">{SEM_REMETENTE}</p>}
          {erro && <MensagemErro alerta>{erro}</MensagemErro>}
          <p id={`${id}-aviso`} className="text-pretty text-[13px] text-muted-foreground">
            {AVISO}
          </p>
          <div className="mt-1 flex flex-wrap items-center justify-end gap-2">
            <span role="status" className="mr-auto text-[13px] text-success">
              {salvo ?? ""}
            </span>
            <BotaoSecundario
              type="button"
              disabled={desabilitado}
              carregando={salvando === "padrao"}
              onClick={() => void gravar("", "padrao")}
            >
              Voltar ao padrão
            </BotaoSecundario>
            <BotaoPrincipal
              type="submit"
              disabled={desabilitado}
              carregando={salvando === "frase"}
              textoCarregando="Salvando"
            >
              Salvar frase
            </BotaoPrincipal>
          </div>
        </form>
      ) : (
        <div className="flex flex-col gap-1">
          <span className="text-[13px] font-medium">Frase do rodapé</span>
          <p className="text-[15px] [overflow-wrap:anywhere]">
            {gravada || <span className="text-muted-foreground">Texto padrão</span>}
          </p>
          <p className="text-pretty text-[13px] text-muted-foreground">{AVISO}</p>
        </div>
      )}

      <figure className="flex flex-col gap-2" aria-labelledby={`${id}-previa`}>
        <figcaption id={`${id}-previa`} className="text-[13px] font-semibold">
          Prévia do rodapé
        </figcaption>
        <div className="flex flex-col gap-1.5 rounded-xl border bg-sunken p-4 text-center text-[13px] text-muted-foreground">
          <p className="[overflow-wrap:anywhere]">{fraseDaPrevia}</p>
          <p className="whitespace-pre-line [overflow-wrap:anywhere]">
            {atual?.company_address || "Endereço da empresa não cadastrado"}
          </p>
          <p className="text-foreground underline underline-offset-2">Descadastrar</p>
        </div>
      </figure>
    </div>
  );
}
