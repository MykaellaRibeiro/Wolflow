import { Link } from "@tanstack/react-router";
import { Smartphone } from "lucide-react";

import {
  BotaoPrincipal,
  CabecalhoPagina,
  Destaque,
  EstadoErro,
  EstadoVazio,
  ListaEsqueleto,
  SemPermissao,
} from "@/components/wolflow/base";
import { BlocoNumero } from "@/components/groups/BlocoNumero";
import { BuscaGrupo } from "@/components/groups/BuscaGrupo";
import { useBuscaGrupo } from "@/components/groups/useBuscaGrupo";
import { CriarGrupo } from "@/components/groups/CriarGrupo";
import { useWaNumbers } from "@/hooks/useGroups";
import { ApiError, messageFor } from "@/lib/api";

// Grupos VIP (03-FLUXO seção 7): um bloco por número do workspace com os grupos dele.
export function GroupsPage() {
  const { accounts, loading, error, retry, timeZone, canSync } = useWaNumbers();
  const { termo, setTermo, busca, limpar } = useBuscaGrupo();

  let body;
  if (loading) {
    body = <ListaEsqueleto rotulo="Carregando números" />;
  } else if (error) {
    // listWaAccounts devolve sempre o texto genérico; o 42501 ganha o texto do código.
    body =
      error instanceof ApiError && error.code === "42501" ? (
        <SemPermissao texto={messageFor(error.code)} />
      ) : (
        <EstadoErro
          texto={error instanceof ApiError ? error.message : messageFor(null)}
          onTentar={retry}
        />
      );
  } else if (accounts.length === 0) {
    body = (
      <EstadoVazio
        icone={Smartphone}
        texto="Conecte um número em Canais."
        acao={
          <BotaoPrincipal asChild>
            <Link to="/settings/channels">Ir para Canais</Link>
          </BotaoPrincipal>
        }
      />
    );
  } else {
    // A busca vale para todos os números; cada bloco filtra a própria lista no banco.
    body = (
      <>
        <BuscaGrupo valor={termo} onMudar={setTermo} />
        {accounts.map((conta) => (
          <BlocoNumero
            key={conta.id}
            conta={conta}
            timeZone={timeZone}
            canSync={canSync}
            busca={busca}
            onLimparBusca={limpar}
          />
        ))}
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1020px] flex-col gap-8">
      <CabecalhoPagina
        rotulo="Grupos VIP"
        titulo={
          <>
            Seus <Destaque>grupos</Destaque>
          </>
        }
        apoio="Os grupos de WhatsApp de cada número conectado."
        // "Criar grupo" (B19e) só para admin e editor (canSync), com números carregados.
        acao={
          canSync && !loading && !error && accounts.length > 0 && <CriarGrupo numeros={accounts} />
        }
      />
      {body}
    </div>
  );
}
