// "Editar sem código" (B26a; email-2.md:45-58): a lista "Textos e links" ao lado da prévia clicável do modelo salvo.
// Clicar num item (na prévia ou na lista) abre o painel; salvar troca pelo "edit" com a revisão da lista, põe a lista
// nova no lugar, relê a prévia marcada e mostra "Salvo às HH:MM". Agent e viewer veem a prévia e a lista, sem painel.
import { useState } from "react";
import { Loader2 } from "lucide-react";

import {
  CardWf,
  Esqueleto,
  EstadoErro,
  MensagemErro,
  SemPermissao,
} from "@/components/wolflow/base";
import { Segmentado } from "@/components/dashboard/Segmentado";
import { ListaEditaveis } from "@/components/email-templates/ListaEditaveis";
import { PainelEditavel } from "@/components/email-templates/PainelEditavel";
import { PreviaEditavel } from "@/components/email-templates/PreviaEditavel";
import {
  useEditarModelo,
  useEditaveis,
  usePreviaMarcada,
  useRecarregarEditaveis,
} from "@/components/email-templates/useEditaveis";
import { ApiError, messageFor } from "@/lib/api";

const LARGURAS = [
  { valor: 600, rotulo: "Computador 600" },
  { valor: 375, rotulo: "Celular 375" },
];
const hora = (iso: string) =>
  new Intl.DateTimeFormat("pt-BR", { hour: "2-digit", minute: "2-digit" }).format(new Date(iso));
const textoErro = (err: unknown) => (err instanceof ApiError ? err.message : messageFor(null));

export function EdicaoSemCodigo({
  workspaceId,
  templateId,
  pode,
}: {
  workspaceId: string;
  templateId: string;
  /** Admin e editor: o painel de edição. */
  pode: boolean;
}) {
  const lista = useEditaveis(workspaceId, templateId);
  const revisao = lista.data?.revision ?? null;
  const previa = usePreviaMarcada(workspaceId, templateId, revisao);
  const editar = useEditarModelo(workspaceId, templateId);
  const recarregar = useRecarregarEditaveis(workspaceId, templateId);
  const [aberto, setAberto] = useState<string | null>(null);
  const [largura, setLargura] = useState(600);
  const [salvoEm, setSalvoEm] = useState<string | null>(null);

  if (lista.isPending) {
    return (
      <div
        className="grid gap-4 lg:grid-cols-[minmax(0,5fr)_minmax(0,7fr)]"
        role="status"
        aria-busy="true"
        aria-label="Carregando os textos e links"
      >
        <Esqueleto className="h-[360px] rounded-card" />
        <Esqueleto className="h-[600px] rounded-card" />
      </div>
    );
  }
  if (lista.error) {
    return lista.error instanceof ApiError && lista.error.code === "403" ? (
      <SemPermissao texto={textoErro(lista.error)} />
    ) : (
      <EstadoErro texto={textoErro(lista.error)} onTentar={() => void lista.refetch()} />
    );
  }

  const escolher = pode ? setAberto : undefined;
  const item = lista.data.items.find((i) => i.id === aberto) ?? null;

  return (
    <div className="flex flex-col gap-4">
      {salvoEm && (
        <p role="status" className="font-mono text-xs text-subtle">
          Salvo às {hora(salvoEm)}
        </p>
      )}
      <div className="grid gap-4 lg:grid-cols-[minmax(0,5fr)_minmax(0,7fr)]">
        <ListaEditaveis
          items={lista.data.items}
          avisos={lista.data.warnings}
          onEscolher={escolher}
        />
        <div className="flex min-w-0 flex-col gap-1.5">
          <div className="flex min-h-8 flex-wrap items-center justify-between gap-2">
            <div className="flex items-center gap-3">
              <h2 className="text-[13px] font-medium">Prévia</h2>
              {previa.isFetching && (
                <span role="status" className="flex items-center gap-1.5 text-xs text-subtle">
                  <Loader2
                    className="size-3.5 animate-spin motion-reduce:animate-none"
                    aria-hidden
                  />
                  Atualizando a prévia…
                </span>
              )}
            </div>
            <Segmentado
              rotulo="Largura da prévia"
              opcoes={LARGURAS}
              valor={largura}
              onValor={setLargura}
            />
          </div>
          {previa.error && !previa.isFetching ? (
            <CardWf className="grid h-[600px] place-items-center p-6">
              <MensagemErro>{textoErro(previa.error)}</MensagemErro>
            </CardWf>
          ) : previa.data ? (
            <PreviaEditavel html={previa.data} largura={largura} onEscolher={escolher} />
          ) : (
            <Esqueleto className="h-[600px] rounded-card" />
          )}
        </div>
      </div>

      {pode && item && revisao !== null && (
        <PainelEditavel
          key={`${revisao}:${item.id}`}
          item={item}
          salvando={editar.isPending}
          onSalvar={async (edit) => {
            await editar.mutateAsync({ revision: revisao, edits: [edit] });
            setSalvoEm(new Date().toISOString());
            setAberto(null);
          }}
          onRecarregar={() => {
            setAberto(null);
            void recarregar();
          }}
          onFechar={() => setAberto(null)}
        />
      )}
    </div>
  );
}
