// Importar do Figma (03-FLUXO seção 9, B26b): o passo a passo para copiar o link, visível acima do campo; colar o link e
// importar, com a convenção para quem desenha nas dicas recolhidas (email-3.md:29-36). A janela acompanha a importação;
// pronta, abre o modelo em "Editar sem código" com o aviso das camadas que viraram imagem. Fechar a janela (ou sair da
// tela) para a consulta.
import { useEffect, useId, useRef, useState, type FormEvent, type ReactNode } from "react";
import { useNavigate } from "@tanstack/react-router";
import { ChevronRight } from "lucide-react";

import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import {
  Aviso,
  BotaoPrincipal,
  BotaoSecundario,
  MensagemErro,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useImportarFigma } from "@/hooks/useTemplates";
import { ApiError, messageFor, type CamadaImagem } from "@/lib/api";

declare module "@tanstack/history" {
  interface HistoryState {
    /** Aviso da importação no editor: as camadas do frame que viraram imagem. */
    importacao?: { camadas: CamadaImagem[] };
  }
}

// Com a ajuda aberta, a janela pode passar da altura da tela do celular: rola por dentro.
const JANELA =
  "max-h-[calc(100dvh-2rem)] max-w-[480px] overflow-y-auto rounded-panel border-0 bg-card shadow-modal";
const IMPORTANDO = "Importando do Figma…";
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));

export function ImportarFigma({
  aberto,
  onAberto,
  onFechou,
}: {
  aberto: boolean;
  onAberto: (aberto: boolean) => void;
  onFechou: () => void;
}) {
  return (
    <Dialog open={aberto} onOpenChange={onAberto}>
      <DialogContent
        className={JANELA}
        aria-describedby={undefined}
        onCloseAutoFocus={(e) => {
          e.preventDefault();
          onFechou();
        }}
      >
        <DialogHeader>
          <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Importar do Figma
          </DialogTitle>
        </DialogHeader>
        <Formulario />
      </DialogContent>
    </Dialog>
  );
}

const Nome = ({ children }: { children: ReactNode }) => (
  <code className="rounded bg-muted px-1 py-px font-mono text-[12px] text-foreground [overflow-wrap:anywhere]">
    {children}
  </code>
);

// A convenção para quem desenha (email-3.md:29-36; 05-BACKEND "Conversão do Figma (B26b)").
const CONVENCAO: ReactNode[] = [
  "Copie o link do frame do e-mail (não de uma seção ou grupo). Largura de 600 px (aceita de 480 a 800).",
  "Empilhe as partes com auto layout vertical; ponha lado a lado com auto layout horizontal (até 3 colunas, ou 4 se forem só textos).",
  "Texto sempre como camada de texto e FORA da imagem: texto sobre imagem vira imagem e não dá para editar.",
  <>
    Botão: dê à camada um nome que comece com <Nome>botao</Nome> ou <Nome>button</Nome>. O link pode
    ir no nome (<Nome>botao | https://seulink.com</Nome>) ou ser posto depois no WolFlow.
  </>,
  <>
    Imagem com link: nome <Nome>imagem | https://seulink.com</Nome>.
  </>,
  "Logos e ícones podem ser vetores: viram imagem.",
  "Compartilhe o arquivo com a conta do Figma da Wolf.",
];

function Convencao() {
  return (
    <details className="group rounded-lg border border-border">
      <summary
        className={cn(
          "flex cursor-pointer list-none items-center gap-2 rounded-lg px-3 py-2.5 text-[13px] font-medium [&::-webkit-details-marker]:hidden",
          foco,
        )}
      >
        <ChevronRight
          className="size-4 shrink-0 text-muted-foreground transition-transform group-open:rotate-90 motion-reduce:transition-none"
          strokeWidth={1.8}
          aria-hidden
        />
        Dicas para quem desenha no Figma
      </summary>
      <ul className="flex list-disc flex-col gap-1.5 py-1 pr-3 pb-3 pl-9 text-[13px] text-muted-foreground marker:text-subtle">
        {CONVENCAO.map((item, i) => (
          <li key={i}>{item}</li>
        ))}
      </ul>
    </details>
  );
}

// Como copiar o link do e-mail no Figma: sempre à vista, logo acima do campo.
const PASSOS = [
  "No Figma, clique com o botão direito no e-mail (a camada do e-mail, não a pasta acima dela).",
  "Copiar/colar como → Copiar link para a seleção.",
  "Cole aqui.",
];

// O id vai no bloco inteiro (título e passos): é a descrição acessível do campo do link.
function ComoCopiar({ id: idBloco }: { id: string }) {
  const id = useId();
  return (
    <div id={idBloco} className="flex flex-col gap-1.5">
      <p id={id} className="text-[13px] font-medium">
        Como copiar o link:
      </p>
      <ol
        aria-labelledby={id}
        className="flex list-decimal flex-col gap-1 pl-5 text-[13px] marker:text-muted-foreground"
      >
        {PASSOS.map((passo) => (
          <li key={passo}>{passo}</li>
        ))}
      </ol>
    </div>
  );
}

// Em cima do "Editar sem código", logo depois de importar: o modelo veio e, quando houver, as camadas que viraram imagem
// e como deixar um texto editável (email-3.md:41).
export function AvisoImportacao({ camadas }: { camadas: CamadaImagem[] }) {
  const n = camadas.length;
  // A janela que importou some na troca de página: o foco vem para o aviso, e o leitor de tela lê o resultado.
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => ref.current?.focus(), []);
  return (
    <Aviso
      ref={ref}
      tabIndex={-1}
      tom={n ? "aviso" : "sucesso"}
      role="status"
      className="outline-none"
    >
      <span className="font-medium">Modelo importado.</span>
      {n > 0 && (
        <>
          <span>{n === 1 ? "1 camada virou imagem." : `${n} camadas viraram imagem.`}</span>
          <ul className="flex flex-col gap-1" aria-label="Camadas que viraram imagem">
            {camadas.map((c, i) => (
              <li key={`${c.id}-${i}`} className="[overflow-wrap:anywhere]">
                <span className="font-medium">{c.nome}</span>
                <span className="text-muted-foreground"> · {c.motivo}</span>
              </li>
            ))}
          </ul>
          <p>
            Logos, ícones e banners com texto sobre imagem viram imagem. Para editar um texto,
            deixe-o fora da imagem no Figma e importe de novo.
          </p>
        </>
      )}
    </Aviso>
  );
}

function Formulario() {
  const navigate = useNavigate();
  const ids = { link: useId(), passos: useId(), erro: useId() };
  const [link, setLink] = useState("");
  const f = useImportarFigma();
  // Trava do clique duplo: vale do clique até a importação falhar (ou o pedido dar erro).
  const travado = useRef(false);
  const falhou = f.resultado?.status === "failed";
  const pronto = f.resultado?.status === "done" ? f.resultado.templateId : null;
  const camadas = useRef<CamadaImagem[]>([]);
  camadas.current = f.resultado?.camadas ?? [];

  useEffect(() => {
    if (falhou) travado.current = false;
  }, [falhou]);

  useEffect(() => {
    if (!pronto) return;
    void navigate({
      to: "/email/templates/$id",
      params: { id: pronto },
      search: {},
      state: { importacao: { camadas: camadas.current } },
    });
  }, [pronto, navigate]);

  async function importar(e: FormEvent) {
    e.preventDefault();
    if (travado.current) return;
    travado.current = true;
    try {
      await f.iniciar.mutateAsync(link.trim());
    } catch {
      travado.current = false;
    }
  }

  const ocupado = f.iniciar.isPending || f.acompanhando || Boolean(pronto);
  const erro = f.iniciar.isPending
    ? null
    : f.iniciar.error
      ? textoErro(f.iniciar.error)
      : falhou
        ? f.resultado?.erro
        : f.erroLeitura
          ? textoErro(f.erroLeitura)
          : null;

  return (
    <form onSubmit={(e) => void importar(e)} className="flex flex-col gap-4" noValidate>
      <ComoCopiar id={ids.passos} />
      <div className="flex flex-col gap-1.5">
        <label htmlFor={ids.link} className="text-[13px] font-medium">
          Link do frame
        </label>
        <Input
          id={ids.link}
          type="text"
          inputMode="url"
          autoComplete="off"
          spellCheck={false}
          value={link}
          readOnly={ocupado || f.demorando}
          onChange={(e) => setLink(e.target.value)}
          aria-describedby={erro ? `${ids.passos} ${ids.erro}` : ids.passos}
          aria-invalid={f.iniciar.error instanceof ApiError && f.iniciar.error.code === "22023"}
          className={campo}
        />
      </div>
      <Convencao />
      {erro && (
        <MensagemErro id={ids.erro} alerta>
          {erro}
        </MensagemErro>
      )}
      {f.demorando && (
        <Aviso tom="aviso" role="status">
          <span>
            A importação está demorando. Você pode sair; o modelo aparece na lista quando terminar.
          </span>
        </Aviso>
      )}
      <p role="status" className="sr-only">
        {ocupado ? IMPORTANDO : ""}
      </p>
      <DialogFooter className="gap-2">
        {/* Passou de 60 s: fechar a janela (como o X) para a leitura; o template aparece na lista quando terminar. */}
        {f.demorando && (
          <DialogClose asChild>
            <BotaoSecundario type="button">Fechar</BotaoSecundario>
          </DialogClose>
        )}
        <BotaoPrincipal
          type="submit"
          carregando={ocupado}
          textoCarregando={IMPORTANDO}
          disabled={!link.trim()}
          // Passou de 60 s: o botão fica indisponível sem perder o foco (aria-disabled, não disabled); a trava do
          // clique duplo segura um segundo envio.
          aria-disabled={ocupado || f.demorando || undefined}
          className={f.demorando ? "opacity-50" : undefined}
        >
          Importar
        </BotaoPrincipal>
      </DialogFooter>
    </form>
  );
}
