// Página pública /resultados#<token> (03-FLUXO seção 14): quem abre é o cliente, sem login e sem menu. O token vem do
// fragmento (#), que não vai ao servidor do app; só ele chama a Edge (abrirResultados). Sempre no tema claro, igual às
// telas internas do app, independente do tema do sistema da pessoa. Desde a B22d e a B22e (Manywolf
// docs/lovable-prompts/whatsapp-6.md), os dois links (o da campanha e o "Link para o cliente") respondem o mesmo painel
// (PainelRelatorio): entradas e saídas, no grupo hoje, tempo médio, o gráfico por dia, as enquetes e os cliques; sem
// mensagens, sem vendas e sem dado de pessoa. Desde a B32 (email-9.md, PASSO 4), o link da campanha de e-mail mostra o
// PainelEmail (os 7 cartões com as taxas e os cliques por link).
// B39 (Manywolf docs/recados-front.md:929-933): a rota /r/<loja>/<nome>-<código> usa esta mesma página, com
// "<loja>/<nome>-<código>" (a credencial) no lugar do token do fragmento; o resto é igual. B42 (recados-front.md:
// 1041-1061): a /r/<loja>/<nome>#<código> passa a `rota` (o código já tirado do # pela rota) e vai por POST.
import { useCallback, useEffect, useRef, useState } from "react";

import { Logo } from "@/components/brand/Logo";
import { PainelEmail } from "@/components/email-campaigns/PainelEmail";
import { BotaoSecundario, CardWf, Esqueleto } from "@/components/wolflow/base";
import {
  DataHora,
  PainelRelatorio,
  RodapeResultados,
  SUBTITULO_CAMPANHA,
  TITULO_RESULTADOS,
} from "./PainelRelatorio";
import {
  abrirResultados,
  abrirResultadosPorCodigo,
  type EmailPublico,
  type RespostaPublica,
} from "./resultadosPublicos";

const NAO_ENCONTRADO = "Link não encontrado ou fora do prazo.";
const LIMITE = "Muitos acessos agora. Tente de novo em 1 minuto.";
const ERRO = "Não foi possível carregar os resultados. Tente de novo.";
const INCOMPLETO = "Link incompleto. Peça um link novo para quem te enviou.";

type Estado = { tipo: "carregando" } | { tipo: "incompleto" } | RespostaPublica;
const tokenDoFragmento = () => window.location.hash.replace(/^#/, "").trim();

export function PaginaResultados({
  credencial,
  rota,
  incompleto = false,
}: {
  credencial?: string;
  /** B42: o link com # (o código fica só na memória desta página). */
  rota?: { loja: string; nome: string; codigo: string };
  /** /r sem código (nem # nem -<código>): o aviso, sem chamar o servidor. */
  incompleto?: boolean;
} = {}) {
  const [estado, setEstado] = useState<Estado>({ tipo: "carregando" });

  // O token é lido do fragmento a cada abertura e fica só nesta chamada (nunca em estado, log ou armazenamento). Cada
  // leitura tem o próprio AbortController: um link novo cancela a anterior, e a resposta só pinta a tela se o token
  // dela ainda for o do fragmento atual (a de um token antigo nunca aparece, mesmo chegando depois).
  const leitura = useRef<AbortController | null>(null);
  const carregar = useCallback(async () => {
    leitura.current?.abort();
    if (incompleto) {
      leitura.current = null;
      setEstado({ tipo: "incompleto" });
      return;
    }
    const atual = () => rota?.codigo ?? credencial ?? tokenDoFragmento();
    const token = atual();
    if (!token) {
      leitura.current = null;
      setEstado({ tipo: "nao_encontrado" });
      return;
    }
    const controle = new AbortController();
    leitura.current = controle;
    setEstado({ tipo: "carregando" });
    const resposta = rota
      ? await abrirResultadosPorCodigo(rota, controle.signal)
      : await abrirResultados(token, controle.signal);
    if (controle.signal.aborted || atual() !== token) return;
    setEstado(resposta);
  }, [credencial, rota, incompleto]);
  // Outro link colado na mesma aba muda só o fragmento: relê (na /r, a credencial vem do caminho).
  useEffect(() => {
    void carregar();
    const aoMudar = () => void carregar();
    if (credencial === undefined && rota === undefined && !incompleto) {
      window.addEventListener("hashchange", aoMudar);
    }
    return () => {
      window.removeEventListener("hashchange", aoMudar);
      leitura.current?.abort();
    };
  }, [carregar, credencial, rota, incompleto]);

  return (
    <div className="flex min-h-dvh flex-col bg-background text-foreground [color-scheme:light]">
      <header className="border-b bg-cabecalho">
        <div className="mx-auto flex h-14 w-full max-w-[880px] items-center px-4">
          <Logo variante="conjunto" />
        </div>
      </header>
      <main className="mx-auto flex w-full max-w-[880px] flex-1 flex-col gap-8 px-4 py-[clamp(24px,5vh,48px)]">
        {estado.tipo === "carregando" ? (
          <Carregando />
        ) : estado.tipo === "relatorio" ? (
          <PainelRelatorio rel={estado.relatorio} />
        ) : estado.tipo === "email" ? (
          <ResultadoEmail e={estado.email} />
        ) : (
          <CardWf className="flex flex-col items-start gap-4 rounded-panel p-6">
            <p role="alert" className="text-[15px]">
              {estado.tipo === "incompleto"
                ? INCOMPLETO
                : estado.tipo === "nao_encontrado"
                  ? NAO_ENCONTRADO
                  : estado.tipo === "limite"
                    ? LIMITE
                    : ERRO}
            </p>
            {estado.tipo !== "nao_encontrado" && estado.tipo !== "incompleto" && (
              <BotaoSecundario type="button" onClick={() => void carregar()}>
                Tentar de novo
              </BotaoSecundario>
            )}
          </CardWf>
        )}
      </main>
      <footer className="px-4 pb-6 text-center text-xs text-muted-foreground">
        Made by WolfLabs
      </footer>
    </div>
  );
}

// B32 (email-9.md, PASSO 4): a campanha de e-mail. O título, o nome da campanha no subtítulo (como veio, inclusive
// "[oculto]"), "Enviada em", o painel e o rodapé com o prazo do link.
function ResultadoEmail({ e }: { e: EmailPublico }) {
  return (
    <>
      <div className="flex flex-col gap-1.5">
        <h1 className={TITULO_RESULTADOS}>Resultados</h1>
        <p className={SUBTITULO_CAMPANHA}>{e.campanha.nome}</p>
        {e.campanha.enviadaEm && (
          <p className="text-[15px] text-muted-foreground">
            Enviada em <DataHora valor={e.campanha.enviadaEm} />
          </p>
        )}
      </div>
      <PainelEmail n={e} />
      <RodapeResultados venceEm={e.venceEm} rotulo="Link válido até" />
    </>
  );
}

function Carregando() {
  return (
    <div className="flex flex-col gap-6" role="status" aria-label="Carregando os resultados">
      <Esqueleto className="h-10 w-2/3 rounded-lg" />
      <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <Esqueleto className="h-[92px] rounded-card" />
        <Esqueleto className="h-[92px] rounded-card" />
        <Esqueleto className="h-[92px] rounded-card" />
        <Esqueleto className="h-[92px] rounded-card" />
      </div>
      <Esqueleto className="h-[240px] rounded-card" />
    </div>
  );
}
