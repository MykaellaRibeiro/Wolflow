// Boas-vindas de workspace sem conta do Instagram (Fluxos e Caixa de entrada). Visual do EstadoVazio do
// pacote (Canais.tsx): card painel, ícone em lavanda, texto e "Conectar Instagram" só para administrador.
import { useState } from "react";
import { Link2, Plus } from "lucide-react";

import {
  BotaoPrincipal,
  CardWf,
  Destaque,
  MensagemErro,
  PecaAoAdmin,
} from "@/components/wolflow/base";
import { useIgAccounts } from "@/hooks/useIgAccounts";
import { ApiError } from "@/lib/api";

const PASSOS = [
  "Conecte a conta profissional do Instagram da sua marca.",
  "Crie o primeiro fluxo: escolha o post e as palavras que disparam a conversa.",
  "Veja as conversas chegando na caixa de entrada.",
];

export function ConecteInstagram() {
  const { isAdmin, startOauth } = useIgAccounts();
  const [abrindo, setAbrindo] = useState(false);
  const [erro, setErro] = useState<string | null>(null);

  async function conectar() {
    setAbrindo(true);
    setErro(null);
    try {
      window.location.assign(await startOauth());
    } catch (err) {
      setErro(
        err instanceof ApiError
          ? err.message
          : "Não foi possível falar com o Instagram agora. Tente de novo em instantes.",
      );
      setAbrindo(false);
    }
  }

  return (
    <CardWf className="mx-auto flex max-w-[560px] flex-col items-center gap-5 rounded-panel px-6 py-[clamp(32px,6vw,56px)] text-center">
      <span className="grid size-12 place-items-center rounded-xl bg-lavender text-primary">
        <Link2 className="size-[22px]" strokeWidth={1.5} aria-hidden />
      </span>
      <h2 className="font-display text-[30px] font-normal text-title leading-[1.05] tracking-[-0.02em]">
        Conecte seu <Destaque>Instagram</Destaque> para começar
      </h2>
      <ol className="flex w-full max-w-[420px] flex-col gap-2.5 text-left">
        {PASSOS.map((p, i) => (
          <li key={i} className="flex items-start gap-3 text-[15px]">
            <span className="grid size-6 shrink-0 place-items-center rounded-full bg-muted font-mono text-xs text-muted-foreground">
              {i + 1}
            </span>
            <span className="text-pretty">{p}</span>
          </li>
        ))}
      </ol>
      {isAdmin ? (
        <div className="flex flex-col items-center gap-2">
          <BotaoPrincipal
            carregando={abrindo}
            textoCarregando="Abrindo o Instagram"
            onClick={conectar}
          >
            <Plus className="size-4" aria-hidden />
            Conectar Instagram
          </BotaoPrincipal>
          {erro && <MensagemErro alerta>{erro}</MensagemErro>}
        </div>
      ) : (
        <PecaAoAdmin>Peça a um administrador para conectar o Instagram.</PecaAoAdmin>
      )}
    </CardWf>
  );
}
