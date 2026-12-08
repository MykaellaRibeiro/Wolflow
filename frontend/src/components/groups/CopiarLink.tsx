// Link de entrada do grupo automático (B39, Manywolf docs/recados-front.md:904-938): <base>/g/<loja>/<nome>, pela
// public_link_paths('g', <id do grupo automático>) (o nome nasce na 1ª chamada) e a base do servidor. Nunca o convite do
// WhatsApp nem o endereço antigo da mw-link. Na lista (CopiarLink), a chamada só acontece no clique em "Copiar link";
// no detalhe (LinkDoGrupo), o link aparece em texto ao lado do "Copiar link". Erro: o texto do servidor como veio.
import { useEffect, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Check, Copy } from "lucide-react";

import { BotaoSecundario, MensagemErro } from "@/components/wolflow/base";
import { ApiError, SEM_TEXTO, linkDoGrupoAutomatico } from "@/lib/api";

const GERANDO = "Gerando o link…";
const chave = (rotationId: string) => ["link-publico", "g", rotationId] as const;
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : SEM_TEXTO);

function useCopiado() {
  const [estado, setEstado] = useState<"parado" | "copiado" | "falhou">("parado");
  useEffect(() => {
    if (estado === "parado") return;
    const t = window.setTimeout(() => setEstado("parado"), 2500);
    return () => window.clearTimeout(t);
  }, [estado]);
  const copiar = (link: string) =>
    navigator.clipboard
      .writeText(link)
      .then(() => setEstado("copiado"))
      .catch(() => setEstado("falhou"));
  const aviso =
    estado === "copiado"
      ? "Link copiado."
      : estado === "falhou"
        ? "Não foi possível copiar o link."
        : "";
  return { estado, copiar, aviso };
}

function Botao({
  nome,
  copiado,
  carregando,
  onClick,
}: {
  nome: string;
  copiado: boolean;
  carregando?: boolean;
  onClick: () => void;
}) {
  return (
    <BotaoSecundario
      type="button"
      className="h-9 shrink-0 gap-1.5 px-3 text-[13px]"
      aria-label={`Copiar link de ${nome}`}
      carregando={carregando ?? false}
      onClick={onClick}
    >
      {!carregando &&
        (copiado ? (
          <Check className="size-4" strokeWidth={1.8} aria-hidden />
        ) : (
          <Copy className="size-4" strokeWidth={1.6} aria-hidden />
        ))}
      {carregando ? GERANDO : "Copiar link"}
    </BotaoSecundario>
  );
}

/** Lista: o link é pedido só no clique; o mesmo do detalhe (a mesma chave), então o 2º clique não chama de novo. */
export function CopiarLink({ rotationId, nome }: { rotationId: string; nome: string }) {
  const queryClient = useQueryClient();
  const { estado, copiar, aviso } = useCopiado();
  const [gerando, setGerando] = useState(false);
  const [erro, setErro] = useState<string | null>(null);

  async function clicar() {
    if (gerando) return;
    setErro(null);
    setGerando(true);
    let link: string;
    try {
      link = await queryClient.fetchQuery({
        queryKey: chave(rotationId),
        queryFn: () => linkDoGrupoAutomatico(rotationId),
        staleTime: Infinity,
      });
    } catch (err) {
      setErro(textoErro(err));
      return;
    } finally {
      setGerando(false);
    }
    await copiar(link);
  }

  return (
    <span className="flex flex-wrap items-center gap-2">
      <Botao
        nome={nome}
        copiado={estado === "copiado"}
        carregando={gerando}
        onClick={() => void clicar()}
      />
      {erro ? (
        <MensagemErro alerta>{erro}</MensagemErro>
      ) : (
        <span role="status" className="text-xs text-subtle">
          {aviso}
        </span>
      )}
    </span>
  );
}

/** Detalhe: o link em texto (mono, cortado com reticências, inteiro no title) ao lado do "Copiar link". */
export function LinkDoGrupo({ rotationId, nome }: { rotationId: string; nome: string }) {
  const q = useQuery({
    queryKey: chave(rotationId),
    queryFn: () => linkDoGrupoAutomatico(rotationId),
    staleTime: Infinity,
    retry: false,
    refetchOnWindowFocus: false,
  });
  const { estado, copiar, aviso } = useCopiado();

  if (q.isPending) {
    return (
      <p role="status" className="text-[13px] text-muted-foreground">
        {GERANDO}
      </p>
    );
  }
  if (q.error) {
    return (
      <div className="flex flex-wrap items-center gap-2">
        <MensagemErro alerta>{textoErro(q.error)}</MensagemErro>
        <BotaoSecundario
          type="button"
          className="h-8 px-3 text-[13px]"
          onClick={() => void q.refetch()}
        >
          Tentar de novo
        </BotaoSecundario>
      </div>
    );
  }
  const link = q.data;
  return (
    <div className="flex min-w-0 max-w-full flex-wrap items-center gap-x-3 gap-y-1.5">
      <span className="min-w-0 max-w-full flex-initial truncate font-mono text-[13px]" title={link}>
        {link}
      </span>
      <Botao nome={nome} copiado={estado === "copiado"} onClick={() => void copiar(link)} />
      <span role="status" className="text-xs text-subtle">
        {aviso}
      </span>
    </div>
  );
}
