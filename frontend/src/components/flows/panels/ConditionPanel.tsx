// Painel da condição (F2.5). Contrato: rules [{ field: "tag", op: "has" | "not_has", value: id da tag }] ou
// [{ field: "follows_account", op: "is" | "is_not" }] (sem value, B45), pelo menos 1; todas precisam passar.
// A tag sai do TagPicker do F1.2.
import { Plus, Trash2 } from "lucide-react";

import { TagPicker } from "@/components/contacts/TagPicker";
import { BotaoSecundario, CardWf, MensagemErro, foco } from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { Segmentado } from "./PanelBase";
import { useTags } from "@/hooks/useTags";
import { NomeTag } from "../nodes/NodeBase";
import { lista, texto, umaTag, type PanelProps } from "./painel";

type Regra =
  | { field: "tag"; op: "has" | "not_has"; value: string }
  | { field: "follows_account"; op: "is" | "is_not" };

export function ConditionPanel({ node, readOnly, onChange }: PanelProps) {
  const regras: Regra[] = lista(node.data["rules"])
    .filter((r): r is Record<string, unknown> => typeof r === "object" && r !== null)
    .map((r): Regra =>
      r["field"] === "follows_account"
        ? { field: "follows_account", op: r["op"] === "is_not" ? "is_not" : "is" }
        : {
            field: "tag",
            op: r["op"] === "not_has" ? "not_has" : "has",
            value: texto(r["value"]),
          },
    );
  const set = (r: Regra[]) => onChange({ ...node.data, rules: r });
  const { tags, loading: tagsLoading } = useTags();
  const apagada = (id: string) => Boolean(id) && !tagsLoading && !tags.some((t) => t.id === id);

  return (
    <div className="flex flex-col gap-4">
      <span className="text-xs text-subtle">
        Todas as regras precisam passar para o fluxo seguir por "Passou". Se alguma falhar, segue
        por "Não passou".
      </span>
      {regras.map((r, i) => (
        <CardWf key={i} className="flex flex-col gap-3 p-3.5">
          <div className="flex items-center justify-between">
            <span className="font-mono text-[11px] text-subtle">
              Regra {String(i + 1).padStart(2, "0")}
            </span>
            {!readOnly && (
              <button
                type="button"
                aria-label={`Remover regra ${i + 1}`}
                onClick={() => set(regras.filter((_, j) => j !== i))}
                className={cn("grid size-7 place-items-center rounded-lg hover:bg-muted", foco)}
              >
                <Trash2 className="size-3.5" aria-hidden />
              </button>
            )}
          </div>
          <Segmentado
            rotulo={`O que testar na regra ${i + 1}`}
            disabled={readOnly}
            opcoes={[
              ["tag", "Tag"],
              ["follows_account", "Segue a conta"],
            ]}
            valor={r.field}
            onChange={(field) =>
              set(
                regras.map((x, j) =>
                  j !== i || x.field === field
                    ? x
                    : field === "tag"
                      ? { field: "tag", op: "has", value: "" }
                      : { field: "follows_account", op: "is" },
                ),
              )
            }
          />
          {r.field === "follows_account" ? (
            <>
              <Segmentado
                rotulo={`Regra ${i + 1}`}
                disabled={readOnly}
                opcoes={[
                  ["is", "Segue a conta"],
                  ["is_not", "Não segue a conta"],
                ]}
                valor={r.op}
                onChange={(op) =>
                  set(regras.map((x, j) => (j === i ? { field: "follows_account", op } : x)))
                }
              />
              <span className="text-xs text-subtle">
                Só vale para quem já mandou mensagem ou tocou num botão. Se o Instagram não
                responder, o fluxo considera que a pessoa segue.
              </span>
            </>
          ) : (
            <>
              <Segmentado
                rotulo={`Regra ${i + 1}`}
                disabled={readOnly}
                opcoes={[
                  ["has", "Tem a tag"],
                  ["not_has", "Não tem a tag"],
                ]}
                valor={r.op}
                onChange={(op) =>
                  set(regras.map((x, j) => (j === i ? { field: "tag", op, value: r.value } : x)))
                }
              />
              {readOnly ? (
                <span className="text-[13px]">
                  <NomeTag id={r.value} />
                </span>
              ) : (
                <TagPicker
                  selected={r.value ? [r.value] : []}
                  onChange={(ids) =>
                    set(
                      regras.map((x, j) =>
                        j === i && x.field === "tag" ? { ...x, value: umaTag(x.value, ids) } : x,
                      ),
                    )
                  }
                />
              )}
              {!r.value && <MensagemErro>Escolha a tag desta regra.</MensagemErro>}
              {apagada(r.value) && (
                <MensagemErro>A tag desta regra foi apagada. Escolha outra.</MensagemErro>
              )}
            </>
          )}
        </CardWf>
      ))}
      {!regras.length && <MensagemErro>Adicione pelo menos uma regra.</MensagemErro>}
      {!readOnly && (
        <BotaoSecundario
          className="h-9 border-dashed text-primary"
          onClick={() => set([...regras, { field: "tag", op: "has", value: "" }])}
        >
          <Plus className="size-4" aria-hidden />
          Regra
        </BotaoSecundario>
      )}
    </div>
  );
}
