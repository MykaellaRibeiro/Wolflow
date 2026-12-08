// Página dos links públicos (03-FLUXO 15): /l/:code (B11h, link-1), /l/:slug/:nome e /g/:slug/:nome (B39, Manywolf
// docs/recados-front.md:919-928). Pública, sem login nem menu, sempre no tema claro. Pede o destino uma vez (o ref segura
// a repetição do StrictMode) e, com ele, troca a página pelo destino com location.replace (o voltar do celular não cai
// de novo aqui). Enquanto espera, só o logo e "Abrindo o link…", já no HTML do servidor (nada pisca). Nunca mostra o
// destino, o convite, a UTM nem o endereço. Sem destino:
// - /l/:code: "Link não encontrado." para qualquer falha (como sempre);
// - por nome: 404 "Link não encontrado."; o 503 do /g com o texto do servidor ("Este grupo está cheio..."); rede, prazo
//   de 8 s ou outro status: "Não foi possível abrir o link agora. Tente de novo em instantes.".
import { useEffect, useRef, useState } from "react";
import { Loader2 } from "lucide-react";

import { Logo } from "@/components/brand/Logo";
import { abrirLink, abrirLinkPorNome, type ResultadoLink } from "@/lib/abrirLink";

const NAO_ENCONTRADO = "Link não encontrado.";
const REDE = "Não foi possível abrir o link agora. Tente de novo em instantes.";

type Props = { code: string } | { tipo: "l" | "g"; loja: string; nome: string };

const textoDaFalha = (r: Exclude<ResultadoLink, { url: string }>) =>
  r.falha === "texto" ? r.texto : r.falha === "rede" ? REDE : NAO_ENCONTRADO;

export function AbrirLink(props: Props) {
  const [erro, setErro] = useState<string | null>(null);
  const pedido = useRef<string | null>(null);
  // A chave do pedido (só em memória): o mesmo endereço não pede duas vezes.
  const chave = "code" in props ? props.code : `${props.tipo}/${props.loja}/${props.nome}`;

  useEffect(() => {
    if (pedido.current === chave) return;
    pedido.current = chave;
    setErro(null);
    // O script do head (abrirLinkRapido.ts) já pediu este mesmo endereço: reaproveita o pedido, sem pedir de novo.
    const rapido = window.__wfLink?.chave === chave ? window.__wfLink.resultado : null;
    const resultado: Promise<ResultadoLink> = rapido
      ? (rapido as Promise<ResultadoLink>).then((r) =>
          // /l/:code: qualquer falha é "Link não encontrado." (como abrirLink sempre fez)
          "code" in props && "falha" in r ? { falha: "nao_encontrado" as const } : r,
        )
      : "code" in props
        ? abrirLink(props.code).then((url) =>
            url ? { url } : { falha: "nao_encontrado" as const },
          )
        : abrirLinkPorNome(props.tipo, props.loja, props.nome);
    void resultado.then((r) => {
      if ("url" in r) window.location.replace(r.url);
      else setErro(textoDaFalha(r));
    });
    // A chave resume as props: o pedido só sai de novo com outro endereço.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [chave]);

  return (
    <main className="flex min-h-dvh flex-col items-center justify-center gap-6 bg-background px-4 text-center text-foreground [color-scheme:light]">
      <Logo variante="conjunto" grande />
      {erro ? (
        <p role="alert" className="max-w-[360px] text-pretty text-[15px]">
          {erro}
        </p>
      ) : (
        <p role="status" className="flex items-center gap-2 text-[15px] text-muted-foreground">
          <Loader2
            className="size-4 animate-spin motion-reduce:animate-none"
            strokeWidth={1.8}
            aria-hidden
          />
          Abrindo o link…
        </p>
      )}
    </main>
  );
}
