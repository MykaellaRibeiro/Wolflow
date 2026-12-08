// Importação de contatos por CSV em três passos (arquivo, colunas, consentimento) e o resultado, no molde
// do passo a passo de Canais. Tudo pela Edge mw-contact-import (api.ts); só o commit grava contatos.
// Erro de um passo aparece no próprio passo e não apaga o que já foi escolhido.
// Props opcionais da lista CSV da campanha de e-mail (B28, email-4): tagFixa (vai no mapping como fixed_tag, em todos
// os contatos do arquivo), origemFixa (a origem preenchida e só leitura), rotuloConsentimento (o texto da caixa; o termo
// continua acima dela) e os rótulos de Voltar e do botão do resultado. Sem elas, tudo como em Contatos › Importar.
import { Fragment, useEffect, useId, useRef, useState, type ReactNode } from "react";
import { useQuery } from "@tanstack/react-query";
import { useBlocker } from "@tanstack/react-router";
import { ArrowLeft, Check, ChevronDown, Download, FileUp, Loader2 } from "lucide-react";

import { Checkbox } from "@/components/ui/checkbox";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuRadioGroup,
  DropdownMenuRadioItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  Aviso,
  BotaoPrincipal,
  BotaoSecundario,
  CardWf,
  Esqueleto,
  MensagemErro,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useCustomFields } from "@/hooks/useCustomFields";
import {
  ApiError,
  IMPORT_ENCODINGS,
  IMPORT_TERMS_CHANGED,
  contactImportErrors,
  contactImportPreview,
  currentConsentTerms,
  type ImportEncoding,
  type ImportMapping,
  type ImportPreview,
  type ImportReport,
} from "@/lib/api";
import {
  commitEmCurso,
  fecharImportacao,
  importacaoGuardada,
  iniciarCommit,
  useCommitEmCurso,
  useImportacaoGuardada,
  type Laco,
} from "./commitImportacao";
import { AVISO_LINHA, ENCODING, MOTIVO_IGNORADA, numero, soma } from "./rotulos";

const GENERICO = "Não deu para importar agora. Tente de novo em instantes.";
const ENCODING_AMBIGUO =
  "Não conseguimos identificar a codificação do arquivo. Escolha uma abaixo e tente de novo.";
const ORIGEM_MIN = 3;
const ORIGEM_MAX = 200;
const FECHAR = "A importação continua no servidor. Fechar mesmo assim?";

const mensagem = (err: unknown) => (err instanceof ApiError ? err.message : GENERICO);
// Pontas aparadas e espaços repetidos juntos, como o banco grava.
const normalizarOrigem = (s: string) => s.replace(/\s+/g, " ").trim();

async function sha256Hex(texto: string): Promise<string> {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(texto));
  return [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

type Colunas = Extract<ImportPreview, { kind: "columns" }>;
type Previa = Extract<ImportPreview, { kind: "preview" }>;
type Ambiguo = Extract<ImportPreview, { kind: "ambiguous" }>;
type Escolhas = {
  email: number | null;
  name: number | null;
  phone: number | null;
  tags: number | null;
  fields: Record<string, number | null>;
};
const SEM_ESCOLHA: Escolhas = { email: null, name: null, phone: null, tags: null, fields: {} };

function paraMapping(e: Escolhas): ImportMapping | null {
  if (e.email === null) return null;
  return {
    email: e.email,
    name: e.name,
    phone: e.phone,
    tags: e.tags === null ? [] : [e.tags],
    fields: Object.entries(e.fields).flatMap(([key, column]) =>
      column === null ? [] : [{ column, key }],
    ),
  };
}

export function ImportarContatos({
  workspaceId,
  onVoltar,
  onVerContatos,
  tagFixa,
  origemFixa,
  rotuloConsentimento,
  rotuloVoltar = "Voltar para a lista",
  rotuloConcluir = "Ver contatos",
}: {
  workspaceId: string;
  onVoltar: () => void;
  onVerContatos: () => void;
  tagFixa?: string;
  origemFixa?: string;
  rotuloConsentimento?: string;
  rotuloVoltar?: string;
  rotuloConcluir?: string;
}) {
  // Importação guardada deste workspace (em curso ou com o relatório aberto): a tela volta nela, não do zero.
  const [passo, setPasso] = useState<1 | 2 | 3>(() => (importacaoGuardada(workspaceId) ? 3 : 1));
  const [arquivo, setArquivo] = useState<File | null>(null);
  const [encoding, setEncoding] = useState<ImportEncoding | null>(null);
  const [ambiguo, setAmbiguo] = useState<Ambiguo | null>(null);
  const [colunas, setColunas] = useState<Colunas | null>(null);
  const [lendo, setLendo] = useState(false);
  const [erroArquivo, setErroArquivo] = useState<string | null>(null);

  const [escolhas, setEscolhas] = useState<Escolhas>(SEM_ESCOLHA);
  const [previa, setPrevia] = useState<Previa | null>(
    () => importacaoGuardada(workspaceId)?.previa ?? null,
  );
  const [calculando, setCalculando] = useState(false);
  const [erroPrevia, setErroPrevia] = useState<string | null>(null);
  // Número do último pedido de prévia: resposta de pedido anterior é descartada (escolher).
  const pedidoPrevia = useRef(0);
  // O mesmo para a leitura do arquivo: só a do último arquivo escolhido vale.
  const pedidoArquivo = useRef(0);

  const guardada = useImportacaoGuardada(workspaceId);

  // Com o laço do commit em curso, fechar a importação (lista, outra tela ou a aba) pede confirmação.
  const emCurso = Boolean(useCommitEmCurso(previa?.import_id).laco);
  useBlocker({
    shouldBlockFn: () => !window.confirm(FECHAR),
    enableBeforeUnload: emCurso,
    disabled: !emCurso,
  });
  function voltar() {
    if (commitEmCurso(previa?.import_id) && !window.confirm(FECHAR)) return;
    onVoltar();
  }

  // Passo 1: lê cabeçalhos e 5 linhas (sem mapping, nada é gravado). Antes da resposta, tudo do arquivo
  // anterior sai da tela (colunas, escolhas, prévia e o import_id dela) e pedido pendente deixa de valer:
  // nunca dá para continuar ou importar com dados de outro arquivo.
  async function lerArquivo(file: File, enc: ImportEncoding | null) {
    const pedido = ++pedidoArquivo.current;
    pedidoPrevia.current++;
    if (file !== arquivo) setAmbiguo(null);
    setArquivo(file);
    setColunas(null);
    setEscolhas(SEM_ESCOLHA);
    setPrevia(null);
    setErroPrevia(null);
    setCalculando(false);
    setLendo(true);
    setErroArquivo(null);
    try {
      const r = await contactImportPreview(workspaceId, file, null, enc);
      if (pedido !== pedidoArquivo.current) return;
      if (r.kind === "ambiguous") {
        setAmbiguo(r);
        setEncoding(enc ?? null);
        return;
      }
      setAmbiguo(null);
      setEncoding(enc);
      if (r.kind === "columns") {
        setColunas(r);
        setPasso(2);
      }
    } catch (err) {
      if (pedido !== pedidoArquivo.current) return;
      setErroArquivo(mensagem(err));
    } finally {
      if (pedido === pedidoArquivo.current) setLendo(false);
    }
  }

  // Passo 2: cada mudança de coluna pede a prévia de novo (com o e-mail escolhido). Só a resposta do pedido
  // mais recente vale: a prévia é a importação que o commit grava (import_id com o mapping daquele pedido), e
  // uma resposta atrasada de um mapping anterior (sem o nome, por exemplo) não pode tomar o lugar dela.
  async function escolher(next: Escolhas) {
    const pedido = ++pedidoPrevia.current;
    setEscolhas(next);
    setErroPrevia(null);
    const base = paraMapping(next);
    const mapping = base && tagFixa ? { ...base, fixed_tag: tagFixa } : base;
    if (!mapping || !arquivo) {
      setPrevia(null);
      setCalculando(false);
      return;
    }
    setCalculando(true);
    try {
      const r = await contactImportPreview(workspaceId, arquivo, mapping, encoding);
      if (pedido !== pedidoPrevia.current) return;
      if (r.kind === "preview") setPrevia(r);
      else setErroPrevia(GENERICO);
    } catch (err) {
      if (pedido !== pedidoPrevia.current) return;
      setErroPrevia(mensagem(err));
    } finally {
      if (pedido === pedidoPrevia.current) setCalculando(false);
    }
  }

  if (guardada?.relatorio) {
    return (
      <Resultado
        workspaceId={workspaceId}
        importId={guardada.previa.import_id}
        r={guardada.relatorio}
        rotuloConcluir={rotuloConcluir}
        onVerContatos={() => {
          fecharImportacao(workspaceId);
          onVerContatos();
        }}
      />
    );
  }

  return (
    <CardWf className="flex flex-col gap-6 rounded-panel p-[clamp(20px,4vw,32px)]">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <Passos atual={passo} />
        <button
          type="button"
          onClick={voltar}
          className={cn(
            "inline-flex h-8 cursor-pointer items-center gap-1.5 rounded-lg px-2 text-[13px] font-medium text-muted-foreground hover:bg-muted hover:text-foreground",
            foco,
          )}
        >
          <ArrowLeft className="size-3.5" aria-hidden />
          {rotuloVoltar}
        </button>
      </div>

      {passo === 1 && (
        <PassoArquivo
          arquivo={arquivo}
          lendo={lendo}
          erro={erroArquivo}
          ambiguo={ambiguo}
          onArquivo={(f) => void lerArquivo(f, null)}
          onEncoding={(enc) => arquivo && void lerArquivo(arquivo, enc)}
          onContinuar={colunas && !ambiguo ? () => setPasso(2) : null}
        />
      )}

      {passo === 2 && colunas && (
        <PassoColunas
          arquivo={arquivo}
          colunas={colunas}
          escolhas={escolhas}
          onEscolher={(e) => void escolher(e)}
          previa={previa}
          calculando={calculando}
          erro={erroPrevia}
          onTrocarArquivo={() => setPasso(1)}
          onContinuar={() => setPasso(3)}
          tagFixa={tagFixa}
        />
      )}

      {passo === 3 && previa && (
        <PassoConsentimento
          workspaceId={workspaceId}
          previa={previa}
          onVoltar={() => setPasso(2)}
          origemInicial={
            origemFixa ?? (guardada?.previa.import_id === previa.import_id ? guardada.origem : "")
          }
          origemFixa={Boolean(origemFixa)}
          rotuloConsentimento={rotuloConsentimento}
        />
      )}
    </CardWf>
  );
}

const NOMES_PASSOS = ["Arquivo", "Colunas", "Consentimento"];

function Passos({ atual }: { atual: 1 | 2 | 3 }) {
  return (
    <ol
      className="flex flex-wrap items-center gap-x-3 gap-y-2 sm:gap-x-2"
      aria-label="Passos da importação"
    >
      {NOMES_PASSOS.map((nome, i) => {
        const n = i + 1;
        const feito = n < atual;
        const agora = n === atual;
        return (
          <li
            key={nome}
            className="flex items-center gap-2"
            aria-current={agora ? "step" : undefined}
          >
            {i > 0 && <span aria-hidden className="hidden h-px w-6 bg-border-strong sm:block" />}
            <span
              className={cn(
                "grid size-6 shrink-0 place-items-center rounded-full font-mono text-xs",
                agora && "bg-primary text-primary-foreground",
                feito && "bg-lavender text-primary",
                !agora && !feito && "bg-muted text-muted-foreground",
              )}
            >
              {feito ? <Check className="size-3.5" aria-hidden /> : n}
            </span>
            <span
              className={cn(
                "text-[13px]",
                agora ? "font-semibold text-foreground" : "text-muted-foreground",
              )}
            >
              {nome}
              {feito && <span className="sr-only"> (feito)</span>}
            </span>
          </li>
        );
      })}
    </ol>
  );
}

function Titulo({ children, apoio }: { children: ReactNode; apoio?: string }) {
  return (
    <div className="flex flex-col gap-1">
      <h2 className="text-[17px] font-semibold">{children}</h2>
      {apoio && <p className="text-pretty text-sm text-muted-foreground">{apoio}</p>}
    </div>
  );
}

function PassoArquivo({
  arquivo,
  lendo,
  erro,
  ambiguo,
  onArquivo,
  onEncoding,
  onContinuar,
}: {
  arquivo: File | null;
  lendo: boolean;
  erro: string | null;
  ambiguo: Ambiguo | null;
  onArquivo: (f: File) => void;
  onEncoding: (enc: ImportEncoding) => void;
  onContinuar: (() => void) | null;
}) {
  const id = useId();
  const [escolhido, setEscolhido] = useState<ImportEncoding>("utf-8");

  return (
    <section className="flex flex-col gap-5" aria-labelledby={`${id}-titulo`}>
      <div id={`${id}-titulo`}>
        <Titulo apoio="A primeira linha do arquivo precisa ter os nomes das colunas. Até 10 MB e 50 mil linhas.">
          Escolha o arquivo
        </Titulo>
      </div>

      <label
        className={cn(
          "flex cursor-pointer flex-col items-center gap-3 rounded-xl border border-dashed border-border-strong bg-sunken px-6 py-[clamp(24px,5vw,40px)] text-center hover:border-primary focus-within:border-primary focus-within:ring-2 focus-within:ring-ring",
          lendo && "pointer-events-none",
        )}
      >
        <span className="grid size-12 place-items-center rounded-xl bg-lavender text-primary">
          {lendo ? (
            <Loader2 className="size-[22px] animate-spin" aria-hidden />
          ) : (
            <FileUp className="size-[22px]" strokeWidth={1.5} aria-hidden />
          )}
        </span>
        <span className="text-[15px] font-medium">
          {lendo
            ? "Lendo o arquivo"
            : arquivo
              ? "Escolher outro arquivo .csv"
              : "Escolher arquivo .csv"}
        </span>
        {arquivo && (
          <span className="max-w-full truncate font-mono text-xs text-muted-foreground">
            {arquivo.name}
          </span>
        )}
        <input
          type="file"
          accept=".csv,text/csv"
          className="sr-only"
          disabled={lendo}
          onChange={(e) => {
            const f = e.target.files?.[0];
            e.target.value = "";
            if (f) onArquivo(f);
          }}
        />
      </label>
      <span role="status" className="sr-only">
        {lendo ? "Lendo o arquivo" : ""}
      </span>

      {erro && <MensagemErro alerta>{erro}</MensagemErro>}

      {ambiguo && !lendo && (
        <Aviso tom="aviso" role="alert">
          <span>{ENCODING_AMBIGUO}</span>
          <fieldset className="flex flex-col gap-2">
            <legend className="sr-only">Codificação do arquivo</legend>
            {IMPORT_ENCODINGS.map((enc) => {
              const amostra = ambiguo.samples[enc];
              return (
                <label
                  key={enc}
                  className={cn(
                    "flex cursor-pointer items-start gap-2.5 rounded-lg bg-card p-3 shadow-xs",
                    escolhido === enc && "ring-2 ring-primary",
                  )}
                >
                  <input
                    type="radio"
                    name={`${id}-encoding`}
                    value={enc}
                    checked={escolhido === enc}
                    onChange={() => setEscolhido(enc)}
                    className="mt-1 accent-primary"
                  />
                  <span className="flex min-w-0 flex-col gap-1">
                    <span className="text-sm font-medium">{ENCODING[enc]}</span>
                    {amostra && (
                      <span className="truncate font-mono text-xs text-muted-foreground">
                        {[amostra.headers, ...amostra.sample.slice(0, 1)]
                          .map((linha) => linha.join(", "))
                          .join(" / ")}
                      </span>
                    )}
                  </span>
                </label>
              );
            })}
          </fieldset>
          <BotaoSecundario className="h-9 self-start" onClick={() => onEncoding(escolhido)}>
            Tentar de novo
          </BotaoSecundario>
        </Aviso>
      )}

      {arquivo && (
        <div className="flex justify-end">
          <BotaoPrincipal disabled={!onContinuar || lendo} onClick={onContinuar ?? undefined}>
            Continuar
          </BotaoPrincipal>
        </div>
      )}
    </section>
  );
}

const NAO_IMPORTAR = "nao-importar";

function SeletorColuna({
  rotulo,
  obrigatorio,
  headers,
  valor,
  onValor,
}: {
  rotulo: string;
  obrigatorio?: boolean;
  headers: string[];
  valor: number | null;
  onValor: (v: number | null) => void;
}) {
  const atual = valor === null ? null : headers[valor];
  const texto =
    valor === null
      ? obrigatorio
        ? "Escolha a coluna"
        : "Não importar"
      : atual || `Coluna ${valor + 1}`;
  return (
    <div className="flex min-w-0 flex-col gap-1.5">
      <span className="text-[13px] font-medium">
        {rotulo}
        {obrigatorio && <span className="text-muted-foreground"> (obrigatório)</span>}
      </span>
      <DropdownMenu>
        <DropdownMenuTrigger asChild>
          <button
            type="button"
            aria-label={`${rotulo}: ${texto}`}
            className={cn(
              "flex h-10 w-full min-w-0 cursor-pointer items-center justify-between gap-2 rounded-lg border border-input bg-sunken px-3 text-left text-sm shadow-xs hover:border-primary",
              valor === null && "text-muted-foreground",
              obrigatorio && valor === null && "border-primary",
              foco,
            )}
          >
            <span className="truncate">{texto}</span>
            <ChevronDown className="size-3.5 shrink-0" aria-hidden />
          </button>
        </DropdownMenuTrigger>
        <DropdownMenuContent
          align="start"
          className="rolagem-wf max-h-72 min-w-[240px] overflow-y-auto rounded-xl border-0 bg-card p-1 shadow-modal"
        >
          <DropdownMenuRadioGroup
            value={valor === null ? NAO_IMPORTAR : String(valor)}
            onValueChange={(v) => onValor(v === NAO_IMPORTAR ? null : Number(v))}
          >
            {[
              ...(obrigatorio ? [] : [{ v: NAO_IMPORTAR, rotulo: "Não importar" }]),
              ...headers.map((h, i) => ({ v: String(i), rotulo: h || `Coluna ${i + 1}` })),
            ].map((o) => (
              <DropdownMenuRadioItem
                key={o.v}
                value={o.v}
                className="cursor-pointer gap-2 rounded-md py-2 pl-2 text-[13px] focus:bg-lavender focus:text-foreground [&>span:first-child]:hidden"
              >
                <Check
                  className={cn(
                    "size-3.5",
                    (valor === null ? NAO_IMPORTAR : String(valor)) === o.v
                      ? "visible"
                      : "invisible",
                  )}
                  aria-hidden
                />
                <span className="truncate">{o.rotulo}</span>
              </DropdownMenuRadioItem>
            ))}
          </DropdownMenuRadioGroup>
        </DropdownMenuContent>
      </DropdownMenu>
    </div>
  );
}

function PassoColunas({
  arquivo,
  colunas,
  escolhas,
  onEscolher,
  previa,
  calculando,
  erro,
  onTrocarArquivo,
  onContinuar,
  tagFixa,
}: {
  arquivo: File | null;
  colunas: Colunas;
  escolhas: Escolhas;
  onEscolher: (e: Escolhas) => void;
  previa: Previa | null;
  calculando: boolean;
  erro: string | null;
  onTrocarArquivo: () => void;
  onContinuar: () => void;
  tagFixa?: string | undefined;
}) {
  const { fields } = useCustomFields();
  // A Edge só importa campos de texto, número, data e sim ou não.
  const campos = fields.filter((f) => ["text", "number", "date", "boolean"].includes(f.field_type));
  const headers = colunas.headers;
  const ignoradas = previa ? soma(previa.invalid) : 0;
  const avisos = previa ? soma(previa.warnings) : 0;

  return (
    <section className="flex flex-col gap-5" aria-label="Colunas">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <Titulo apoio="Diga em qual coluna do arquivo está cada informação. Só o e-mail é obrigatório.">
          Escolha as colunas
        </Titulo>
        <span className="flex min-w-0 items-center gap-2 text-[13px] text-muted-foreground">
          <span className="truncate font-mono text-xs">{arquivo?.name}</span>
          <button
            type="button"
            onClick={onTrocarArquivo}
            className={cn("shrink-0 cursor-pointer font-medium text-primary hover:underline", foco)}
          >
            Trocar arquivo
          </button>
        </span>
      </div>

      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <SeletorColuna
          rotulo="E-mail"
          obrigatorio
          headers={headers}
          valor={escolhas.email}
          onValor={(v) => onEscolher({ ...escolhas, email: v })}
        />
        <SeletorColuna
          rotulo="Nome"
          headers={headers}
          valor={escolhas.name}
          onValor={(v) => onEscolher({ ...escolhas, name: v })}
        />
        <SeletorColuna
          rotulo="Telefone"
          headers={headers}
          valor={escolhas.phone}
          onValor={(v) => onEscolher({ ...escolhas, phone: v })}
        />
        <SeletorColuna
          rotulo="Tags"
          headers={headers}
          valor={escolhas.tags}
          onValor={(v) => onEscolher({ ...escolhas, tags: v })}
        />
        {campos.map((f) => (
          <SeletorColuna
            key={f.key}
            rotulo={f.label}
            headers={headers}
            valor={escolhas.fields[f.key] ?? null}
            onValor={(v) => onEscolher({ ...escolhas, fields: { ...escolhas.fields, [f.key]: v } })}
          />
        ))}
      </div>

      {tagFixa && (
        <p className="text-sm text-muted-foreground [overflow-wrap:anywhere]">
          Todos os contatos desta lista ganham a tag{" "}
          <span className="font-mono text-[13px] text-foreground">{tagFixa}</span>.
        </p>
      )}

      {erro && <MensagemErro alerta>{erro}</MensagemErro>}

      <div aria-live="polite" aria-busy={calculando || undefined} className="flex flex-col gap-4">
        {calculando ? (
          <div className="flex flex-col gap-3" role="status" aria-label="Conferindo as linhas">
            <Esqueleto className="h-[52px] rounded-xl" />
            <Esqueleto className="h-[160px] rounded-xl" />
          </div>
        ) : previa ? (
          <>
            <dl className="grid grid-cols-3 gap-2 rounded-xl bg-sunken p-4">
              <Numero rotulo="no arquivo" valor={previa.total_rows} />
              <Numero rotulo="entram" valor={previa.valid} />
              <Numero rotulo="ignoradas" valor={ignoradas} />
            </dl>
            {(ignoradas > 0 || avisos > 0) && (
              <div className="grid gap-4 sm:grid-cols-2">
                {ignoradas > 0 && (
                  <Contagens
                    titulo="Ignoradas, por motivo"
                    itens={previa.invalid}
                    rotulos={MOTIVO_IGNORADA}
                    outros="Outros motivos"
                  />
                )}
                {avisos > 0 && (
                  <Contagens
                    titulo="Entram com aviso"
                    itens={previa.warnings}
                    rotulos={AVISO_LINHA}
                    outros="Outros avisos"
                  />
                )}
              </div>
            )}
            <AvisoReservados reservados={previa.reserved_emails} />
            <AmostraPrevia previa={previa} />
          </>
        ) : (
          <>
            {escolhas.email === null && (
              <p className="text-sm text-muted-foreground">
                Escolha a coluna do e-mail para ver quantas linhas entram.
              </p>
            )}
            <AmostraCrua colunas={colunas} />
          </>
        )}
      </div>

      {previa && !calculando && previa.valid === 0 && (
        <MensagemErro>
          Nenhuma linha entra com essas colunas. Confira a coluna do e-mail.
        </MensagemErro>
      )}

      <div className="flex flex-wrap justify-end gap-2">
        <BotaoSecundario onClick={onTrocarArquivo}>Voltar</BotaoSecundario>
        <BotaoPrincipal
          disabled={!previa || calculando || previa.valid === 0 || Boolean(erro)}
          onClick={onContinuar}
        >
          Continuar
        </BotaoPrincipal>
      </div>
    </section>
  );
}

// B30 (email-8 Parte 1): e-mails de teste entram nos contatos, mas o envio de e-mail pula. Não bloqueia a importação.
// undefined: a prévia guardada no navegador antes do campo existir.
function AvisoReservados({ reservados }: { reservados: Previa["reserved_emails"] | undefined }) {
  if (!reservados || reservados.total <= 0) return null;
  const { total, sample } = reservados;
  return (
    <Aviso tom="aviso">
      <span className="font-medium">
        {total === 1
          ? "1 e-mail de teste entra, mas não recebe campanhas"
          : `${numero(total)} e-mails de teste entram, mas não recebem campanhas`}
      </span>
      <span>
        Endereços de domínio reservado (como example.com) ficam nos contatos e são pulados no envio
        de e-mail.
      </span>
      {sample.length > 0 && (
        <ul className="flex flex-col gap-1 font-mono text-[13px]" aria-label="E-mails de teste">
          {sample.map((l) => (
            <li key={l.line} className="[overflow-wrap:anywhere]">
              Linha {l.line} · <span className="break-all">{l.email}</span>
            </li>
          ))}
        </ul>
      )}
      {total > sample.length && <span>e mais {numero(total - sample.length)}</span>}
    </Aviso>
  );
}

function Numero({ rotulo, valor }: { rotulo: string; valor: number }) {
  return (
    <div className="flex min-w-0 flex-col gap-0.5">
      <dt className="font-mono text-[11px] text-subtle">{rotulo}</dt>
      <dd className="font-mono text-[20px] leading-tight">{numero(valor)}</dd>
    </div>
  );
}

// Categoria que a tela não conhece (contrato novo do backend) soma em "outros": nenhuma contagem some.
function Contagens<K extends string>({
  titulo,
  itens,
  rotulos,
  outros,
}: {
  titulo: string;
  itens: Partial<Record<K, number>>;
  rotulos: Record<K, string>;
  outros: string;
}) {
  const conhecidas = Object.keys(rotulos);
  const linhas = (conhecidas as K[]).filter((k) => (itens[k] ?? 0) > 0);
  const resto = Object.entries(itens).reduce<number>(
    (total, [k, n]) => (conhecidas.includes(k) ? total : total + (Number(n) || 0)),
    0,
  );
  return (
    <div className="flex flex-col gap-2">
      <h3 className="text-[13px] font-semibold">{titulo}</h3>
      <ul className="flex flex-col gap-1">
        {linhas.map((k) => (
          <li key={k} className="flex items-baseline justify-between gap-3 text-[13px]">
            <span className="text-muted-foreground">{rotulos[k]}</span>
            <span className="font-mono text-xs">{numero(itens[k] ?? 0)}</span>
          </li>
        ))}
        {resto > 0 && (
          <li className="flex items-baseline justify-between gap-3 text-[13px]">
            <span className="text-muted-foreground">{outros}:</span>
            <span className="font-mono text-xs">{numero(resto)}</span>
          </li>
        )}
      </ul>
    </div>
  );
}

// Da largura sm para cima, tabela com rolagem interna (.rolagem-wf); abaixo disso, um cartão por linha,
// como a lista de contatos. A página não rola na horizontal.
function Tabela({
  titulo,
  cabeca,
  linhas,
}: {
  titulo: string;
  cabeca: string[];
  linhas: ReactNode[][];
}) {
  return (
    <div className="flex flex-col gap-2">
      <h3 className="text-[13px] font-semibold">{titulo}</h3>
      <ul className="flex flex-col rounded-xl border sm:hidden" aria-label={titulo}>
        {linhas.map((l, i) => (
          <li key={i} className="border-b px-4 py-3 last:border-b-0">
            <dl className="grid grid-cols-[auto_minmax(0,1fr)] gap-x-3 gap-y-1 text-[13px]">
              {l.map((cel, j) => (
                <Fragment key={j}>
                  <dt className="font-mono text-[11px] leading-5 text-subtle">{cabeca[j]}</dt>
                  <dd className="min-w-0 [overflow-wrap:anywhere]">{cel}</dd>
                </Fragment>
              ))}
            </dl>
          </li>
        ))}
      </ul>
      <div className="rolagem-wf relative hidden overflow-x-auto rounded-xl border sm:block">
        <table className="w-full min-w-[480px] text-left text-[13px]">
          <thead className="border-b bg-sunken font-mono text-[11px] text-subtle">
            <tr>
              {cabeca.map((c, i) => (
                <th key={i} scope="col" className="px-3 py-2 font-normal">
                  {c}
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {linhas.map((l, i) => (
              <tr key={i} className="border-b last:border-b-0">
                {l.map((cel, j) => (
                  <td key={j} className="max-w-[220px] truncate px-3 py-2">
                    {cel}
                  </td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}

function AmostraCrua({ colunas }: { colunas: Colunas }) {
  return (
    <Tabela
      titulo={`Primeiras linhas do arquivo (${numero(colunas.total_rows)} no total)`}
      cabeca={colunas.headers.map((h, i) => h || `Coluna ${i + 1}`)}
      linhas={colunas.sample.slice(0, 5).map((l) => colunas.headers.map((_, i) => l[i] ?? ""))}
    />
  );
}

function AmostraPrevia({ previa }: { previa: Previa }) {
  return (
    <Tabela
      titulo="Como as 10 primeiras linhas entram"
      cabeca={["linha", "e-mail", "nome", "telefone", "situação"]}
      linhas={previa.sample.slice(0, 10).map((s) => [
        <span key="l" className="font-mono text-xs">
          {s.line}
        </span>,
        s.email,
        s.name ?? "",
        <span key="t" className="font-mono text-xs">
          {s.phone ?? ""}
        </span>,
        s.ignored ? (
          <span key="s" className="text-destructive">
            {Object.hasOwn(MOTIVO_IGNORADA, s.ignored)
              ? `Ignorada: ${MOTIVO_IGNORADA[s.ignored]}`
              : "Ignorada por outro motivo."}
          </span>
        ) : s.warnings?.length ? (
          <span key="s" className="text-warning">
            {[
              ...new Set(
                s.warnings.map((w) =>
                  Object.hasOwn(AVISO_LINHA, w) ? AVISO_LINHA[w] : "Outro aviso nesta linha.",
                ),
              ),
            ].join("; ")}
          </span>
        ) : (
          <span key="s" className="text-success">
            Entra
          </span>
        ),
      ])}
    />
  );
}

function PassoConsentimento({
  workspaceId,
  previa,
  onVoltar,
  origemInicial,
  origemFixa = false,
  rotuloConsentimento,
}: {
  workspaceId: string;
  previa: Previa;
  onVoltar: () => void;
  origemInicial: string;
  origemFixa?: boolean;
  rotuloConsentimento?: string | undefined;
}) {
  const id = useId();
  const termos = useQuery({
    queryKey: ["consent-terms"],
    queryFn: currentConsentTerms,
    retry: false,
    staleTime: 0,
  });
  const [origem, setOrigem] = useState(origemInicial);
  const [tocou, setTocou] = useState(false);
  const [confirmou, setConfirmou] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  // Do clique até o laço começar (o sha256 do termo); o ref barra o clique duplo antes de a tela redesenhar.
  const [preparando, setPreparando] = useState(false);
  const preparandoRef = useRef(false);
  const { laco, progresso } = useCommitEmCurso(previa.import_id);
  const importando = preparando || Boolean(laco);
  const montado = useRef(false);
  useEffect(() => {
    montado.current = true;
    return () => {
      montado.current = false;
    };
  }, []);

  const origemFinal = normalizarOrigem(origem);
  const origemOk = origemFinal.length >= ORIGEM_MIN && origemFinal.length <= ORIGEM_MAX;
  // Só com o termo carregado sem erro e sem atualização em andamento: um termo antigo do cache não vale.
  const termoOk = Boolean(termos.data) && !termos.error && !termos.isFetching;
  const pronto = origemOk && confirmou && termoOk && !importando;

  // Texto novo do termo: a confirmação anterior não vale para ele.
  useEffect(() => setConfirmou(false), [termos.data?.body]);

  // O fim do laço (o que o clique começou ou o que já estava em curso quando a tela montou): o relatório vem da
  // importação guardada; o erro fica aqui no passo 3, com a origem digitada. Cada laço é acompanhado uma vez só; o
  // do clique, já no clique, porque pode terminar antes de a tela redesenhar.
  const acompanhados = useRef(new WeakSet<Laco>());
  function acompanhar(l: Laco) {
    if (acompanhados.current.has(l)) return;
    acompanhados.current.add(l);
    void l.fim.then((fim) => {
      if (montado.current && fim.tipo === "erro") setErro(fim.texto);
    });
  }
  useEffect(() => {
    if (laco) acompanhar(laco);
  }, [laco]);

  async function importar() {
    if (!termos.data || !pronto || preparandoRef.current) return;
    preparandoRef.current = true;
    setPreparando(true);
    setErro(null);
    try {
      const sha = await sha256Hex(termos.data.body);
      // Saiu da tela durante o preparo: o laço não começa.
      if (!montado.current) return;
      const novo = iniciarCommit(
        workspaceId,
        {
          import_id: previa.import_id,
          consent_source: origemFinal,
          consent_confirmed: true,
          consent_terms_version: termos.data.version,
          consent_terms_sha256: sha,
        },
        previa,
      );
      acompanhar(novo);
    } catch {
      setErro(GENERICO);
    } finally {
      preparandoRef.current = false;
      setPreparando(false);
    }
  }

  return (
    <section className="flex flex-col gap-5" aria-label="Consentimento">
      <Titulo apoio="O e-mail só vai para quem autorizou. Diga de onde vieram estes contatos e confirme.">
        Confirme a autorização
      </Titulo>

      <div className="flex flex-col gap-1.5">
        <div className="flex items-baseline justify-between gap-3">
          <label htmlFor={`${id}-origem`} className="text-[13px] font-medium">
            De onde vieram estes contatos?
          </label>
          <span className="font-mono text-xs text-muted-foreground" aria-hidden>
            {origemFinal.length}/{ORIGEM_MAX}
          </span>
        </div>
        <input
          id={`${id}-origem`}
          value={origem}
          maxLength={ORIGEM_MAX + 50}
          onChange={(e) => setOrigem(e.target.value)}
          onBlur={() => setTocou(true)}
          disabled={importando}
          readOnly={origemFixa}
          placeholder="Por exemplo: cadastro do site em setembro"
          aria-invalid={tocou && !origemOk}
          aria-describedby={`${id}-origem-ajuda`}
          className={cn(
            "w-full border px-3 text-sm outline-none focus-visible:ring-1 focus-visible:ring-ring",
            campo,
            // Origem fixa (lista da campanha): só leitura, com o fundo rebaixado.
            "read-only:cursor-default read-only:bg-sunken",
          )}
        />
        <span id={`${id}-origem-ajuda`} className="sr-only">
          De {ORIGEM_MIN} a {ORIGEM_MAX} caracteres. Agora: {origemFinal.length}.
        </span>
        {tocou && !origemOk && (
          <MensagemErro>
            Escreva de {ORIGEM_MIN} a {ORIGEM_MAX} caracteres.
          </MensagemErro>
        )}
      </div>

      {termos.isPending ? (
        <Esqueleto className="h-[72px] rounded-xl" />
      ) : termos.error || !termos.data ? (
        <div className="flex flex-col gap-2" role="alert">
          <MensagemErro>{mensagem(termos.error)}</MensagemErro>
          <BotaoSecundario
            className="h-9 self-start"
            carregando={termos.isFetching}
            onClick={() => void termos.refetch()}
          >
            Recarregar
          </BotaoSecundario>
        </div>
      ) : rotuloConsentimento ? (
        <div className="flex flex-col gap-3 rounded-xl bg-sunken p-4">
          <p className="text-pretty text-sm text-muted-foreground">{termos.data.body}</p>
          <label className="flex cursor-pointer items-start gap-3">
            <Checkbox
              checked={confirmou}
              onCheckedChange={(v) => setConfirmou(v === true)}
              disabled={importando}
              className="mt-0.5"
            />
            <span className="text-pretty text-sm font-medium">{rotuloConsentimento}</span>
          </label>
        </div>
      ) : (
        <label className="flex cursor-pointer items-start gap-3 rounded-xl bg-sunken p-4">
          <Checkbox
            checked={confirmou}
            onCheckedChange={(v) => setConfirmou(v === true)}
            disabled={importando}
            className="mt-0.5"
          />
          <span className="text-pretty text-sm">{termos.data.body}</span>
        </label>
      )}

      {erro && (
        <div className="flex flex-col gap-2">
          <MensagemErro alerta>{erro}</MensagemErro>
          {erro === IMPORT_TERMS_CHANGED && (
            <BotaoSecundario
              className="h-9 self-start"
              onClick={() => {
                // Texto relido: a confirmação tem de ser feita de novo sobre ele.
                setConfirmou(false);
                setErro(null);
                void termos.refetch();
              }}
            >
              Recarregar
            </BotaoSecundario>
          )}
        </div>
      )}

      {importando && <BarraProgresso p={progresso ?? { feitas: 0, total: previa.total_rows }} />}

      <div className="flex flex-wrap items-center justify-end gap-2">
        <BotaoSecundario onClick={onVoltar} disabled={importando}>
          Voltar
        </BotaoSecundario>
        <BotaoPrincipal
          disabled={!pronto && !importando}
          carregando={importando}
          textoCarregando="Importando"
          onClick={() => void importar()}
        >
          Importar
        </BotaoPrincipal>
      </div>
    </section>
  );
}

function BarraProgresso({ p }: { p: { feitas: number; total: number } }) {
  const pct = p.total > 0 ? Math.min(100, Math.round((p.feitas / p.total) * 100)) : 0;
  return (
    <div className="flex flex-col gap-2">
      <span role="status" className="text-[13px] text-muted-foreground">
        Importando <span className="font-mono text-xs text-foreground">{numero(p.feitas)}</span> de{" "}
        <span className="font-mono text-xs text-foreground">{numero(p.total)}</span> linhas
      </span>
      <div
        role="progressbar"
        aria-label="Progresso da importação"
        aria-valuemin={0}
        aria-valuemax={p.total}
        aria-valuenow={p.feitas}
        className="h-2 overflow-hidden rounded-full bg-muted"
      >
        <div
          className="h-full rounded-full bg-primary transition-[width] duration-300 motion-reduce:transition-none"
          style={{ width: `${pct}%` }}
        />
      </div>
    </div>
  );
}

function Resultado({
  workspaceId,
  importId,
  r,
  onVerContatos,
  rotuloConcluir,
}: {
  workspaceId: string;
  importId: string;
  r: ImportReport;
  onVerContatos: () => void;
  rotuloConcluir: string;
}) {
  const [baixando, setBaixando] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  // Ao concluir (ou ao voltar ao relatório), o foco vai para o título.
  const titulo = useRef<HTMLHeadingElement>(null);
  useEffect(() => titulo.current?.focus(), []);
  const ignoradas = soma(r.ignored);
  const avisos = soma(r.warnings);
  const tagsNovas = Array.isArray(r.new_tags) ? r.new_tags.length : 0;
  // phone_links: contatos que a importação ligou pelo telefone (contrato do /commit; fora do ImportReport).
  const ligados = Number((r as { phone_links?: unknown }).phone_links) || 0;

  async function baixar() {
    setBaixando(true);
    setErro(null);
    try {
      const blob = await contactImportErrors(workspaceId, importId);
      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = "linhas-ignoradas.csv";
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
    } catch (err) {
      setErro(mensagem(err));
    } finally {
      setBaixando(false);
    }
  }

  return (
    <CardWf className="flex flex-col gap-6 rounded-panel p-[clamp(20px,4vw,32px)]">
      <div role="status" className="flex flex-col gap-1">
        <h2 ref={titulo} tabIndex={-1} className="text-[17px] font-semibold outline-none">
          Importação concluída
        </h2>
        <p className="text-sm text-muted-foreground">
          {numero(r.total_rows)} linhas lidas.
          {r.updated > 0 && " Contatos que já existiam receberam só o que faltava."}
        </p>
      </div>

      <dl className="grid grid-cols-2 gap-3 rounded-xl bg-sunken p-4 sm:grid-cols-4">
        <Numero rotulo="contatos novos" valor={r.created} />
        <Numero rotulo="já existiam" valor={r.updated} />
        <Numero rotulo="ignoradas" valor={ignoradas} />
        <Numero rotulo="tags novas" valor={tagsNovas} />
      </dl>

      {(ignoradas > 0 || avisos > 0) && (
        <div className="grid gap-4 sm:grid-cols-2">
          {ignoradas > 0 && (
            <Contagens
              titulo="Ignoradas, por motivo"
              itens={r.ignored}
              rotulos={MOTIVO_IGNORADA}
              outros="Outros motivos"
            />
          )}
          {avisos > 0 && (
            <Contagens
              titulo="Entraram com aviso"
              itens={r.warnings}
              rotulos={AVISO_LINHA}
              outros="Outros avisos"
            />
          )}
        </div>
      )}

      {ligados > 0 && (
        <Aviso tom="aviso">
          <span>
            {ligados === 1
              ? "1 contato recebeu o e-mail pelo telefone e só entra em campanhas depois de revisado."
              : `${numero(ligados)} contatos receberam o e-mail pelo telefone e só entram em campanhas depois de revisados.`}
          </span>
        </Aviso>
      )}

      {erro && <MensagemErro alerta>{erro}</MensagemErro>}

      <div className="flex flex-wrap justify-end gap-2">
        {(ignoradas > 0 || avisos > 0) && (
          <BotaoSecundario carregando={baixando} onClick={() => void baixar()} className="gap-2">
            {baixando ? (
              <Loader2 className="size-4 animate-spin" aria-hidden />
            ) : (
              <Download className="size-4" aria-hidden />
            )}
            Baixar linhas ignoradas
          </BotaoSecundario>
        )}
        <BotaoPrincipal onClick={onVerContatos}>{rotuloConcluir}</BotaoPrincipal>
      </div>
    </CardWf>
  );
}
