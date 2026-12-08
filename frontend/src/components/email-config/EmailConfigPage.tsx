// Configurações de e-mail: domínio de envio (com o aviso de DMARC) e remetente com o endereço da empresa.
// Todo membro vê; as ações aparecem só para o admin (é só UX: a Edge e a RPC decidem).
import { CabecalhoPagina, Destaque, ListaEsqueleto } from "@/components/wolflow/base";
import { useWorkspace } from "@/hooks/useWorkspace";
import { SecaoDominio } from "./SecaoDominio";
import { SecaoRemetente } from "./SecaoRemetente";

export function EmailConfigPage() {
  const { active, role } = useWorkspace();
  const admin = role === "admin";

  return (
    <div className="mx-auto flex w-full max-w-[960px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Configurações"
        titulo={
          <>
            Envio de <Destaque>e-mail</Destaque>
          </>
        }
        apoio="O domínio que envia as campanhas e quem aparece como remetente."
      />
      {active ? (
        <>
          <SecaoDominio
            key={`dominio-${active.id}`}
            workspaceId={active.id}
            timeZone={active.timezone}
            admin={admin}
          />
          <SecaoRemetente
            key={`remetente-${active.id}`}
            workspaceId={active.id}
            nomeWorkspace={active.name}
            admin={admin}
          />
        </>
      ) : (
        <ListaEsqueleto linhas={4} rotulo="Carregando as configurações de e-mail" />
      )}
    </div>
  );
}
