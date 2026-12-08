// Painel da mensagem (F2.5, PainelMensagem do EditorFluxo.tsx). Contrato: text (1 a 1000),
// buttons (até 3) ou quick_replies (até 13), nunca os dois; título de 1 a 20; ids únicos no bloco.
// Botão é de resposta (saída própria no canvas) ou de link (type "url", url https, sem saída); com link, o
// texto vai até 640. Resposta rápida nunca é link. Tirar uma opção tira a ligação dela.
import { useId, useState } from "react";
import { ArrowDown, ArrowUp, Plus, Trash2 } from "lucide-react";

import { Input } from "@/components/ui/input";
import { Aviso, BotaoSecundario, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useIgAccounts } from "@/hooks/useIgAccounts";
import { CampoTexto, Nota, PreviaInstagram, Segmentado } from "./PanelBase";
import {
  erroTexto,
  gatilhoDo,
  limpar,
  lista,
  novoIdOpcao,
  primeirasMensagens,
  tamanho,
  texto,
  type PanelProps,
} from "./painel";

// Botão de resposta é só { id, title } (sem type vale postback, como nos fluxos já salvos).
type Opcao = { id: string; title: string; type?: "url"; url?: string };
type Tipo = "buttons" | "quick_replies";
const LIMITE: Record<Tipo, number> = { buttons: 3, quick_replies: 13 };
const NOME: Record<
  Tipo,
  { um: string; titulo: string; varios: string; de: string; troca: string }
> = {
  buttons: {
    um: "botão",
    titulo: "Botão",
    varios: "Botões",
    de: "do botão",
    troca: "Para usar respostas rápidas, tire os botões.",
  },
  quick_replies: {
    um: "resposta rápida",
    titulo: "Resposta rápida",
    varios: "Respostas rápidas",
    de: "da resposta rápida",
    troca: "Para usar botões, tire as respostas rápidas.",
  },
};
const TITULO_MAX = 20;
const TEXTO_MAX = 1000;
const TEXTO_LINK_MAX = 640;
const URL_MAX = 2000;

/** Link do botão como o validador: https://, até 2.000 caracteres, sem espaço. */
function erroUrl(url: string): string | null {
  if (/\s/.test(url)) return "O link não pode ter espaço.";
  if (tamanho(url) > URL_MAX) return "O link pode ter até 2.000 caracteres.";
  try {
    if (url.startsWith("https://") && new URL(url).protocol === "https:") return null;
  } catch {
    // endereço que nem forma URL cai na mensagem abaixo
  }
  return "O link precisa começar com https://.";
}

const opcoesDe = (v: unknown): Opcao[] =>
  lista(v)
    .filter((o): o is Record<string, unknown> => typeof o === "object" && o !== null)
    .map((o) => ({
      id: String(o["id"] ?? ""),
      title: texto(o["title"]),
      ...(o["type"] === "url" ? { type: "url" as const, url: texto(o["url"]) } : {}),
    }));

export function SendMessagePanel({ node, nodes, edges, readOnly, onChange }: PanelProps) {
  const d = node.data;
  const valor = texto(d["text"]);
  const botoes = opcoesDe(d["buttons"]);
  const rapidas = opcoesDe(d["quick_replies"]);
  const tipo: Tipo | null = botoes.length ? "buttons" : rapidas.length ? "quick_replies" : null;
  const opcoes = tipo === "quick_replies" ? rapidas : botoes;
  const comLink = botoes.some((b) => b.type === "url");
  const max = comLink ? TEXTO_LINK_MAX : TEXTO_MAX;
  const set = (patch: Record<string, unknown>) => onChange(limpar({ ...d, ...patch }));
  const setOpcoes = (t: Tipo, novas: Opcao[]) =>
    set({ buttons: undefined, quick_replies: undefined, [t]: novas.length ? novas : undefined });

  const primeira = primeirasMensagens(nodes, edges).has(node.id);
  const { accounts } = useIgAccounts();
  const contaId = gatilhoDo(nodes)?.data["ig_account_id"];
  const conta = accounts.find((a) => a.id === contaId)?.username ?? "sua conta";

  const mover = (i: number, para: number) => {
    const novas = [...opcoes];
    [novas[i], novas[para]] = [novas[para]!, novas[i]!];
    setOpcoes(tipo!, novas);
  };

  return (
    <div className="flex flex-col gap-4">
      {primeira && (
        <Nota>
          Esta é a primeira mensagem depois do comentário, e ela é única. Capriche: é ela que abre a
          conversa.
        </Nota>
      )}
      {primeira && tipo === "quick_replies" && (
        <Aviso tom="erro">
          Respostas rápidas não são enviadas na primeira mensagem depois de um comentário, e o fluxo
          para aqui. Use botões nesta mensagem.
        </Aviso>
      )}
      {typeof d["image_url"] === "string" && d["image_url"] && (
        <Nota>Esta mensagem tem imagem, e o envio de imagem ainda não funciona no fluxo.</Nota>
      )}
      <CampoTexto
        rotulo="Mensagem"
        valor={valor}
        max={max}
        erro={
          comLink && tamanho(valor) > TEXTO_LINK_MAX
            ? "Com botão de link, o texto pode ter até 640 caracteres."
            : erroTexto(valor, max)
        }
        readOnly={readOnly}
        onChange={(v) => set({ text: v })}
      />
      {comLink && (
        <Nota>
          Depois desta mensagem, a próxima só sai quando a pessoa responder ou tocar num botão de
          resposta. Tocar no link não conta.
        </Nota>
      )}

      <div className="flex flex-col gap-2">
        <span className="text-[13px] font-medium">
          {tipo ? NOME[tipo].varios : "Botões ou respostas rápidas"}
          {tipo && (
            <span className="ml-1.5 font-mono text-[11px] text-subtle">
              {opcoes.length}/{LIMITE[tipo]}
            </span>
          )}
        </span>
        <span className="text-xs text-subtle">
          {tipo === "buttons"
            ? `Botão de resposta é uma saída própria no canvas; botão de link só abre o endereço. ${NOME.buttons.troca}`
            : tipo
              ? `Cada opção é uma saída própria no canvas. ${NOME[tipo].troca}`
              : "Botão de resposta e resposta rápida viram uma saída própria no canvas; o botão também pode ser link. Até 3 botões ou até 13 respostas rápidas, nunca os dois."}
        </span>
        {opcoes.map((o, i) => (
          <OpcaoLinha
            key={o.id}
            nome={NOME[tipo!].um}
            de={NOME[tipo!].de}
            indice={i}
            total={opcoes.length}
            opcao={o}
            podeLink={tipo === "buttons"}
            readOnly={readOnly}
            onTitulo={(t) =>
              setOpcoes(
                tipo!,
                opcoes.map((x, j) => (j === i ? { ...x, title: t } : x)),
              )
            }
            onMudar={(nova) =>
              setOpcoes(
                tipo!,
                opcoes.map((x, j) => (j === i ? nova : x)),
              )
            }
            onSubir={() => mover(i, i - 1)}
            onDescer={() => mover(i, i + 1)}
            onRemover={() =>
              setOpcoes(
                tipo!,
                opcoes.filter((_, j) => j !== i),
              )
            }
          />
        ))}
        {!readOnly && (
          <div className="flex flex-wrap gap-2">
            {(["buttons", "quick_replies"] as Tipo[])
              .filter((t) => (tipo ? t === tipo && opcoes.length < LIMITE[t] : true))
              .map((t) => (
                <BotaoSecundario
                  key={t}
                  className="h-9 border-dashed text-primary"
                  onClick={() =>
                    setOpcoes(t, [
                      ...opcoes,
                      { id: novoIdOpcao(opcoes.map((x) => x.id)), title: "" },
                    ])
                  }
                >
                  <Plus className="size-4" aria-hidden />
                  {NOME[t].titulo}
                </BotaoSecundario>
              ))}
          </div>
        )}
      </div>

      <PreviaInstagram
        conta={conta}
        texto={valor}
        botoes={
          tipo === "buttons" ? opcoes.map((o) => ({ titulo: o.title, link: o.type === "url" })) : []
        }
        rapidas={tipo === "quick_replies" ? opcoes.map((o) => o.title) : []}
      />
    </div>
  );
}

function OpcaoLinha({
  nome,
  de,
  indice,
  total,
  opcao,
  podeLink,
  readOnly,
  onTitulo,
  onMudar,
  onSubir,
  onDescer,
  onRemover,
}: {
  nome: string;
  de: string;
  indice: number;
  total: number;
  opcao: Opcao;
  /** Só botão pode ser link; resposta rápida nunca. */
  podeLink: boolean;
  readOnly: boolean;
  onTitulo: (t: string) => void;
  onMudar: (o: Opcao) => void;
  onSubir: () => void;
  onDescer: () => void;
  onRemover: () => void;
}) {
  const id = useId();
  const n = tamanho(opcao.title);
  const erro = erroTexto(opcao.title, TITULO_MAX, `O texto ${de}`);
  // Vazio acusa depois de sair do campo; passar de 20 acusa na hora.
  const [tocado, setTocado] = useState(false);
  const mostrar = Boolean(erro && (tocado || n > TITULO_MAX));
  const link = opcao.type === "url";
  const url = opcao.url ?? "";
  const urlErro = link ? erroUrl(url) : null;
  // Espaço e tamanho acusam na hora; o resto depois de sair do campo.
  const [urlTocado, setUrlTocado] = useState(false);
  const mostrarUrl = Boolean(urlErro && (urlTocado || /\s/.test(url) || tamanho(url) > URL_MAX));
  const icone = cn(
    "grid size-8 shrink-0 place-items-center rounded-lg hover:bg-muted disabled:opacity-40",
    foco,
  );
  return (
    <div className="flex flex-col gap-1">
      <div className="flex items-center gap-1">
        <label htmlFor={id} className="sr-only">
          Texto {de} {indice + 1}
        </label>
        <div className="relative min-w-0 flex-1">
          <Input
            id={id}
            value={opcao.title}
            readOnly={readOnly}
            onChange={(e) => onTitulo(e.target.value)}
            onBlur={() => setTocado(true)}
            aria-invalid={mostrar ? true : undefined}
            aria-describedby={mostrar ? `${id}-erro` : undefined}
            placeholder={`Texto ${de}`}
            className="h-[38px] rounded-lg border-input bg-card pr-12"
          />
          <span
            className={cn(
              "pointer-events-none absolute right-2.5 top-1/2 -translate-y-1/2 font-mono text-[11px]",
              n > TITULO_MAX ? "text-destructive" : "text-subtle",
            )}
          >
            {n}/{TITULO_MAX}
          </span>
        </div>
        {!readOnly && (
          <>
            <button
              type="button"
              aria-label={`Subir ${nome} ${indice + 1}`}
              disabled={indice === 0}
              onClick={onSubir}
              className={icone}
            >
              <ArrowUp className="size-4" aria-hidden />
            </button>
            <button
              type="button"
              aria-label={`Descer ${nome} ${indice + 1}`}
              disabled={indice === total - 1}
              onClick={onDescer}
              className={icone}
            >
              <ArrowDown className="size-4" aria-hidden />
            </button>
            <button
              type="button"
              aria-label={`Remover ${nome} ${indice + 1}`}
              onClick={onRemover}
              className={icone}
            >
              <Trash2 className="size-4" aria-hidden />
            </button>
          </>
        )}
      </div>
      {mostrar && <MensagemErro id={`${id}-erro`}>{erro}</MensagemErro>}
      {podeLink && (
        <div className="flex flex-col gap-1.5 pt-1">
          <Segmentado
            rotulo={`Tipo do ${nome} ${indice + 1}`}
            disabled={readOnly}
            opcoes={[
              ["resposta", "Resposta"],
              ["link", "Link"],
            ]}
            valor={link ? "link" : "resposta"}
            onChange={(t) =>
              onMudar(
                t === "link"
                  ? { id: opcao.id, title: opcao.title, type: "url", url }
                  : { id: opcao.id, title: opcao.title },
              )
            }
          />
          {link && (
            <>
              <label htmlFor={`${id}-url`} className="sr-only">
                Link do {nome} {indice + 1}
              </label>
              <Input
                id={`${id}-url`}
                type="url"
                inputMode="url"
                value={url}
                readOnly={readOnly}
                onChange={(e) => onMudar({ ...opcao, url: e.target.value })}
                onBlur={() => setUrlTocado(true)}
                aria-invalid={mostrarUrl ? true : undefined}
                aria-describedby={mostrarUrl ? `${id}-url-erro` : undefined}
                placeholder="https://"
                className="h-[38px] rounded-lg border-input bg-card font-mono text-xs"
              />
              {mostrarUrl && <MensagemErro id={`${id}-url-erro`}>{urlErro}</MensagemErro>}
            </>
          )}
        </div>
      )}
    </div>
  );
}
