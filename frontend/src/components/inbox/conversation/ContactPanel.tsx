import { AlertTriangle } from "lucide-react";

import { TagPicker } from "@/components/contacts/TagPicker";
import {
  BotaoSecundario,
  CardWf,
  Esqueleto,
  EstadoErro,
  MensagemErro,
  RotuloSecao,
  SemPermissao,
} from "@/components/wolflow/base";
import { useCustomFields } from "@/hooks/useCustomFields";
import { useContactFieldValues, useContactTags } from "@/hooks/useConversation";
import { useTags } from "@/hooks/useTags";
import { ApiError, type Contact } from "@/lib/api";
import { Avatar } from "./Avatar";
import { arroba, dataCurta, nomeContato, valorCampo } from "./formato";

const erroDe = (e: unknown, padrao: string) => (e instanceof ApiError ? e.message : padrao);
const semPermissao = (e: unknown) => e instanceof ApiError && e.code === "42501";

export function ContactPanelSkeleton() {
  return (
    <div className="flex flex-col gap-5 p-5 pt-6" role="status" aria-label="Carregando contato">
      <div className="flex flex-col items-center gap-2">
        <Esqueleto className="size-[72px] rounded-full" />
        <Esqueleto className="h-5 w-2/3" />
        <Esqueleto className="h-3 w-1/3" />
      </div>
      <Esqueleto className="h-3 w-12" />
      <div className="flex gap-1.5">
        <Esqueleto className="h-[26px] w-20 rounded-chip" />
        <Esqueleto className="h-[26px] w-16 rounded-chip" />
      </div>
      <Esqueleto className="h-3 w-16" />
      <Esqueleto className="h-24 rounded-xl" />
    </div>
  );
}

function Tags({ contactId, podeEditar }: { contactId: string; podeEditar: boolean }) {
  const { ids, loading, error, save } = useContactTags(contactId);
  const { tags } = useTags();

  if (loading) return <Esqueleto className="h-[26px] w-32 rounded-chip" />;
  if (error)
    return <MensagemErro>{erroDe(error, "Não conseguimos carregar as tags.")}</MensagemErro>;

  if (!podeEditar) {
    const nomes = tags.filter((t) => ids.includes(t.id));
    return nomes.length ? (
      <ul className="flex flex-wrap gap-1.5" aria-label="Tags do contato">
        {nomes.map((t) => (
          <li
            key={t.id}
            className="inline-flex h-[26px] items-center rounded-chip bg-lavender px-2.5 text-xs font-medium text-primary"
          >
            {t.name}
          </li>
        ))}
      </ul>
    ) : (
      <span className="text-[13px] text-subtle">Sem tags.</span>
    );
  }

  return (
    <div className="flex flex-col gap-2">
      <TagPicker
        selected={ids}
        onChange={(depois) => {
          save.reset();
          save.mutate({ antes: ids, depois });
        }}
      />
      {save.error && (
        <MensagemErro alerta>
          {erroDe(save.error, "Não foi possível salvar as tags. Tente de novo em instantes.")}
        </MensagemErro>
      )}
    </div>
  );
}

function Campos({ contactId }: { contactId: string }) {
  const { fields, loading, error, retry } = useCustomFields();
  const valores = useContactFieldValues(contactId);

  if (loading || valores.isPending) return <Esqueleto className="h-24 rounded-xl" />;
  if (error || valores.error) {
    return (
      <div className="flex flex-col gap-2">
        <MensagemErro>
          {erroDe(error ?? valores.error, "Não conseguimos carregar os campos.")}
        </MensagemErro>
        {/* Sem permissão não muda com outra tentativa. */}
        {!semPermissao(error ?? valores.error) && (
          <BotaoSecundario
            className="h-8 self-start px-3 text-[13px]"
            onClick={() => {
              retry();
              void valores.refetch();
            }}
          >
            Tentar de novo
          </BotaoSecundario>
        )}
      </div>
    );
  }
  if (fields.length === 0) {
    return (
      <span className="text-[13px] text-subtle">
        Nenhum campo personalizado neste workspace. Os fluxos preenchem campos com a ação "Preencher
        campo".
      </span>
    );
  }

  const porCampo = new Map(valores.data.map((v) => [v.field_id, v.value]));
  return (
    <CardWf className="overflow-hidden rounded-xl">
      <dl>
        {fields.map((f) => {
          const valor = valorCampo(f.field_type, porCampo.get(f.id));
          return (
            <div
              key={f.id}
              className="flex justify-between gap-3 border-b px-3.5 py-2.5 text-[13px] last:border-b-0"
            >
              <dt className="text-subtle">{f.label}</dt>
              <dd
                className={
                  valor
                    ? "text-right font-medium [overflow-wrap:anywhere]"
                    : "text-right text-subtle"
                }
              >
                {valor ?? "Vazio"}
              </dd>
            </div>
          );
        })}
      </dl>
    </CardWf>
  );
}

export function ContactPanel({
  contact,
  loading,
  error,
  onRetry,
  podeEditar,
  onVoltar,
}: {
  contact: Contact | null | undefined;
  loading: boolean;
  error: Error | null;
  onRetry: () => void;
  podeEditar: boolean;
  onVoltar: () => void;
}) {
  const voltar = (
    <BotaoSecundario className="h-[34px] self-start px-3 text-[13px] lg:hidden" onClick={onVoltar}>
      Voltar à conversa
    </BotaoSecundario>
  );

  if (loading) return <ContactPanelSkeleton />;
  if (semPermissao(error)) {
    return (
      <div className="flex flex-col gap-4 p-5 pt-6">
        {voltar}
        <SemPermissao texto={erroDe(error, "")} />
      </div>
    );
  }
  if (error || !contact) {
    return (
      <div className="flex flex-col gap-4 p-5 pt-6">
        {voltar}
        <EstadoErro
          texto={erroDe(error, "Não conseguimos carregar os dados deste contato.")}
          onTentar={onRetry}
        />
      </div>
    );
  }

  const nome = nomeContato(contact);
  return (
    <div className="flex flex-col gap-5 p-5 pt-6">
      {voltar}
      <div className="flex flex-col items-center gap-2 text-center">
        <Avatar nome={nome} url={contact.avatar_url} className="size-[72px] text-[22px]" />
        <h2 className="text-[22px] font-bold tracking-[-0.03em] [overflow-wrap:anywhere]">
          {nome}
        </h2>
        {contact.username && arroba(contact.username) !== nome && (
          <span className="text-[13px] text-subtle">{arroba(contact.username)}</span>
        )}
      </div>
      {contact.unreachable_at && (
        <div className="flex gap-2.5 rounded-xl bg-warning-soft p-3 text-[13px]">
          <AlertTriangle
            className="mt-0.5 size-4 shrink-0 text-warning"
            strokeWidth={1.7}
            aria-hidden
          />
          <span>
            Desde {dataCurta(contact.unreachable_at)} o Instagram não entrega mensagens para este
            contato. A conta pode ter sido apagada ou ter bloqueado vocês.
          </span>
        </div>
      )}
      <section className="flex flex-col gap-2" aria-label="Tags">
        <RotuloSecao className="text-[11px] text-subtle">Tags</RotuloSecao>
        <Tags contactId={contact.id} podeEditar={podeEditar} />
      </section>
      <section className="flex flex-col gap-2" aria-label="Campos">
        <RotuloSecao className="text-[11px] text-subtle">Campos</RotuloSecao>
        <Campos contactId={contact.id} />
      </section>
    </div>
  );
}
