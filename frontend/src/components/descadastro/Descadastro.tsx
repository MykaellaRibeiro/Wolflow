// Página pública /descadastro?t=<token> (B5.4c): quem abre é cliente da empresa que mandou o e-mail. Nada é chamado
// ao abrir; só o clique em "Descadastrar" manda o token à Edge (emailUnsubscribe). O token não aparece na tela, não
// vai para o console nem fica guardado no navegador: é lido da URL a cada render.
import { useEffect, useRef, useState } from "react";
import { useRouterState } from "@tanstack/react-router";
import { MailX } from "lucide-react";

import { PaginaPublica } from "@/components/publico/PaginaPublica";
import { BotaoPrincipal, CardWf, MensagemErro } from "@/components/wolflow/base";
import { emailUnsubscribe } from "./emailUnsubscribe";

const PEDIDO = "Clique para não receber mais e-mails desta empresa.";
const INVALIDO = "Link inválido.";
const ERRO = "Não foi possível concluir agora. Tente de novo em alguns instantes.";
const feito = (de: string | null) =>
  de ? `Você não receberá mais e-mails de ${de}.` : "Você não receberá mais e-mails desta empresa.";

type Estado =
  | { tipo: "inicial" }
  | { tipo: "enviando" }
  | { tipo: "erro" }
  | { tipo: "feito"; de: string | null }
  | { tipo: "invalido" };

export function Descadastro() {
  const busca = useRouterState({ select: (s) => s.location.searchStr });
  const token = new URLSearchParams(busca).get("t") || null;
  const [estado, setEstado] = useState<Estado>(token ? { tipo: "inicial" } : { tipo: "invalido" });
  // Uma chamada de cada vez: o ref barra o clique duplo antes de a tela redesenhar.
  const enviando = useRef(false);
  // O HTML do servidor já traz o botão; até a página hidratar, ele fica desabilitado (o clique não teria efeito).
  const [hidratada, setHidratada] = useState(false);
  useEffect(() => setHidratada(true), []);

  async function descadastrar() {
    if (!token || enviando.current) return;
    enviando.current = true;
    setEstado({ tipo: "enviando" });
    const r = await emailUnsubscribe(token);
    enviando.current = false;
    setEstado(
      r.tipo === "feito"
        ? { tipo: "feito", de: r.de }
        : r.tipo === "invalido"
          ? { tipo: "invalido" }
          : { tipo: "erro" },
    );
  }

  const comBotao =
    estado.tipo === "inicial" || estado.tipo === "enviando" || estado.tipo === "erro";

  return (
    <PaginaPublica>
      <CardWf className="flex flex-col items-center gap-5 rounded-panel px-6 py-[clamp(28px,6vw,48px)] text-center">
        <span className="grid size-12 place-items-center rounded-xl bg-lavender text-primary">
          <MailX className="size-[22px]" strokeWidth={1.5} aria-hidden />
        </span>
        <h1 className="font-display text-[clamp(28px,6vw,34px)] font-normal leading-tight text-title">
          Descadastro de e-mails
        </h1>
        {/* A região existe desde o início: a mudança de mensagem é anunciada pelo leitor de tela. */}
        <div aria-live="polite" className="flex w-full flex-col items-center gap-3">
          <p className="text-pretty text-[15px]">
            {estado.tipo === "feito"
              ? feito(estado.de)
              : estado.tipo === "invalido"
                ? INVALIDO
                : PEDIDO}
          </p>
          {estado.tipo === "erro" && <MensagemErro>{ERRO}</MensagemErro>}
        </div>
        {comBotao && (
          <BotaoPrincipal
            disabled={!hidratada || estado.tipo === "enviando"}
            carregando={estado.tipo === "enviando"}
            textoCarregando="Descadastrando"
            onClick={() => void descadastrar()}
          >
            Descadastrar
          </BotaoPrincipal>
        )}
      </CardWf>
    </PaginaPublica>
  );
}
