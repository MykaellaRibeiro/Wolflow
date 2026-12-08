// Painel da ação (F2.5, lista do PainelTag do EditorFluxo.tsx). Contrato: kind add_tag | remove_tag |
// set_field | pause_automation | notify; tags exigem tag_id (TagPicker do F1.2); set_field exige field_key
// (key de custom_fields) e value no tipo do campo; notify exige message.
import { useId, useRef, useState, type ReactNode } from "react";

import { TagPicker } from "@/components/contacts/TagPicker";
import { Input } from "@/components/ui/input";
import { BotaoSecundario, Esqueleto, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { useCustomFields } from "@/hooks/useCustomFields";
import { useTags } from "@/hooks/useTags";
import type { CustomField } from "@/lib/api";
import { NomeTag } from "../nodes/NodeBase";
import { Campo, CampoTexto, Segmentado } from "./PanelBase";
import type { NodeData } from "../flowGraph";
import { navegarSetas, texto, umaTag, type PanelProps } from "./painel";

const ACOES: [string, string][] = [
  ["add_tag", "Adicionar tag"],
  ["remove_tag", "Remover tag"],
  ["set_field", "Preencher campo"],
  ["notify", "Avisar a equipe"],
  ["pause_automation", "Pausar automação"],
];

/** Linha de escolha do pacote (lista do PainelTag): quadradinho + texto, fundo lavanda quando escolhida. */
function Opcao({
  escolhida,
  focavel,
  disabled,
  onClick,
  children,
}: {
  escolhida: boolean;
  /** Um só ponto de Tab no grupo: a escolhida (ou a primeira). */
  focavel: boolean;
  disabled: boolean;
  onClick: () => void;
  children: ReactNode;
}) {
  return (
    <button
      type="button"
      role="radio"
      data-item
      aria-checked={escolhida}
      aria-disabled={disabled || undefined}
      tabIndex={focavel ? 0 : -1}
      onClick={() => !disabled && onClick()}
      className={cn(
        "flex min-h-[38px] items-center gap-2.5 rounded-lg px-3 py-1.5 text-left text-[13px] font-medium hover:bg-lavender aria-disabled:cursor-default",
        escolhida && "bg-lavender",
        foco,
      )}
    >
      <span
        className={cn(
          "size-4 shrink-0 rounded-[5px] border-[1.5px]",
          // border-input (3:1) no lugar do border-strong do pacote, que fica abaixo de 3:1.
          escolhida ? "border-primary bg-primary" : "border-input",
        )}
      />
      {children}
    </button>
  );
}

export function ActionPanel({ node, readOnly, onChange }: PanelProps) {
  const d = node.data;
  const kind = String(d["kind"]);
  // Trocar a ação começa do zero: cada uma tem os seus campos.
  // Cada ação guarda os seus campos: voltar para uma ação já usada no painel traz o que estava nela.
  const guardados = useRef<Record<string, NodeData>>({});
  const trocar = (k: string) => {
    if (k === kind) return;
    guardados.current[kind] = d;
    onChange(guardados.current[k] ?? { kind: k });
  };
  const { tags, loading: tagsLoading } = useTags();
  const tagApagada =
    typeof d["tag_id"] === "string" &&
    d["tag_id"] &&
    !tagsLoading &&
    !tags.some((t) => t.id === d["tag_id"]);

  return (
    <div className="flex flex-col gap-5">
      <Campo rotulo="O que fazer">
        <div
          role="radiogroup"
          aria-label="O que fazer"
          onKeyDown={(e) => navegarSetas(e, true)}
          className="flex flex-col gap-1"
        >
          {ACOES.map(([k, nome]) => (
            <Opcao
              key={k}
              escolhida={kind === k}
              focavel={kind === k}
              disabled={readOnly}
              onClick={() => trocar(k)}
            >
              {nome}
            </Opcao>
          ))}
        </div>
      </Campo>

      {(kind === "add_tag" || kind === "remove_tag") && (
        <Campo
          rotulo="Tag"
          erro={
            !d["tag_id"]
              ? "Escolha uma tag para este bloco."
              : tagApagada
                ? "A tag escolhida foi apagada. Escolha outra."
                : null
          }
        >
          {readOnly ? (
            <span className="text-[13px]">
              <NomeTag id={d["tag_id"]} />
            </span>
          ) : (
            <TagPicker
              selected={typeof d["tag_id"] === "string" && d["tag_id"] ? [d["tag_id"]] : []}
              onChange={(ids) => {
                const tag = umaTag(texto(d["tag_id"]), ids);
                onChange(tag ? { kind, tag_id: tag } : { kind });
              }}
            />
          )}
        </Campo>
      )}

      {kind === "set_field" && <CampoPersonalizado {...{ node, readOnly, onChange }} />}

      {kind === "notify" && (
        <CampoTexto
          rotulo="Aviso para a equipe"
          valor={texto(d["message"])}
          variaveis={false}
          linhas={3}
          erro={texto(d["message"]).trim() ? null : "Escreva o aviso."}
          readOnly={readOnly}
          onChange={(m) => onChange({ kind, message: m })}
        />
      )}

      {kind === "pause_automation" && (
        <p className="text-[13px] text-muted-foreground">
          As automações ficam pausadas para este contato, e o fluxo segue para o próximo bloco.
        </p>
      )}
    </div>
  );
}

const ERRO_VALOR: Record<string, string> = {
  text: "Escreva o valor do campo.",
  number: "Use um número, como 12 ou 3.5.",
  date: "Use uma data válida.",
  boolean: "Escolha sim ou não.",
};

function valido(tipo: string, v: unknown): boolean {
  if (tipo === "number") return typeof v === "number" && Number.isFinite(v);
  if (tipo === "boolean") return typeof v === "boolean";
  if (tipo === "date") return typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v);
  return typeof v === "string" && v.trim() !== "";
}

function CampoPersonalizado({
  node,
  readOnly,
  onChange,
}: Pick<PanelProps, "node" | "readOnly" | "onChange">) {
  const d = node.data;
  const chave = texto(d["field_key"]);
  const { fields, loading, error, retry } = useCustomFields();
  const campo = fields.find((f) => f.key === chave);

  return (
    <>
      <Campo rotulo="Campo" erro={chave ? null : "Escolha o campo."}>
        {loading ? (
          <Esqueleto className="h-[38px] rounded-lg" />
        ) : error ? (
          <div className="flex flex-col items-start gap-2">
            <MensagemErro>Não foi possível carregar os campos.</MensagemErro>
            <BotaoSecundario className="h-8 px-3 text-[13px]" onClick={retry}>
              Tentar de novo
            </BotaoSecundario>
          </div>
        ) : fields.length === 0 ? (
          <span className="text-[13px]">Este workspace ainda não tem campos personalizados.</span>
        ) : (
          <div
            role="radiogroup"
            aria-label="Campo"
            onKeyDown={(e) => navegarSetas(e, true)}
            className="flex flex-col gap-1"
          >
            {fields.map((f) => (
              <Opcao
                key={f.key}
                escolhida={chave === f.key}
                focavel={chave ? chave === f.key : f.key === fields[0]!.key}
                disabled={readOnly}
                onClick={() => chave !== f.key && onChange({ kind: "set_field", field_key: f.key })}
              >
                <span className="flex-1">{f.label}</span>
                <span className="font-mono text-[11px] text-muted-foreground">{f.key}</span>
              </Opcao>
            ))}
          </div>
        )}
        {chave && !loading && !error && !campo && (
          <MensagemErro>O campo "{chave}" não existe mais neste workspace.</MensagemErro>
        )}
      </Campo>
      {campo && (
        <ValorCampo
          key={campo.key}
          campo={campo}
          valor={d["value"]}
          readOnly={readOnly}
          onChange={(v) => onChange({ kind: "set_field", field_key: campo.key, value: v })}
        />
      )}
    </>
  );
}

function ValorCampo({
  campo,
  valor,
  readOnly,
  onChange,
}: {
  campo: CustomField;
  valor: unknown;
  readOnly: boolean;
  onChange: (v: string | number | boolean) => void;
}) {
  const id = useId();
  const tipo = campo.field_type;
  const [rascunho, setRascunho] = useState(valor === undefined ? "" : String(valor));
  const erro = valido(tipo, valor) ? null : (ERRO_VALOR[tipo] ?? ERRO_VALOR["text"]!);

  if (tipo === "boolean") {
    return (
      <Campo rotulo="Valor" erro={erro}>
        <Segmentado
          rotulo="Valor"
          disabled={readOnly}
          opcoes={[
            ["true", "Sim"],
            ["false", "Não"],
          ]}
          valor={valor === true ? "true" : valor === false ? "false" : ("" as "true")}
          onChange={(v) => onChange(v === "true")}
        />
      </Campo>
    );
  }
  return (
    <Campo rotulo="Valor" erro={erro}>
      <label htmlFor={id} className="sr-only">
        Valor de {campo.label}
      </label>
      <Input
        id={id}
        type={tipo === "date" ? "date" : "text"}
        inputMode={tipo === "number" ? "decimal" : undefined}
        readOnly={readOnly}
        value={rascunho}
        aria-invalid={erro ? true : undefined}
        onChange={(e) => {
          const v = e.target.value;
          setRascunho(v);
          // Número válido vai como número; o resto vai como texto e o erro aparece junto do campo.
          const n = Number(v.replace(",", "."));
          onChange(tipo === "number" && v.trim() && Number.isFinite(n) ? n : v);
        }}
        className="h-[42px] rounded-lg border-input bg-card"
      />
    </Campo>
  );
}
