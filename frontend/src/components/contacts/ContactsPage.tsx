// Contatos: lista pela contacts_list (abas por canal, busca com espera, tags, "Carregar mais") e
// importação de CSV em três passos. Todo membro vê a lista; importar aparece para admin e editor (a Edge decide).
import { useEffect, useRef, useState } from "react";
import { Link } from "@tanstack/react-router";
import { Instagram, Mail, Phone, Plus, Users } from "lucide-react";

import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  Aviso,
  BotaoPrincipal,
  BotaoSecundario,
  CabecalhoPagina,
  CardWf,
  Destaque,
  EstadoErro,
  EstadoVazio,
  ListaEsqueleto,
  MensagemErro,
  SemPermissao,
} from "@/components/wolflow/base";
import { useDebounced } from "@/hooks/useInbox";
import { useWorkspace } from "@/hooks/useWorkspace";
import {
  ApiError,
  CONTACTS_BAD_CURSOR,
  CONTACTS_TAG_GONE,
  contactEmailReviewConfirm,
  type ContactChannel,
  type ContactListItem,
} from "@/lib/api";
import { FiltrosContatos } from "./FiltrosContatos";
import { ImportarContatos } from "./ImportarContatos";
import { CabecalhoLista, LinhaContato, NOME_ID } from "./LinhaContato";
import { useContacts } from "./useContacts";

const GENERICO = "Não deu para carregar os contatos agora. Tente de novo em instantes.";
const SEM_IMPORTAR = "Você não tem permissão para importar contatos neste workspace.";
// O "Cursor inválido." só identifica o erro; para a pessoa, a lista recomeça.
const LISTA_ATUALIZADA = "A lista foi atualizada. Carregamos os contatos do início.";
// Importar e confirmar e-mail: admin e editor (é só UX; a Edge e a RPC decidem).
const podeImportar = (role: string | null) => role === "admin" || role === "editor";
const CONFIRMADO = "E-mail confirmado. O contato já pode entrar nas campanhas.";
const CONFIRMADO_SEM_AUTORIZACAO =
  "E-mail confirmado. O contato ainda não autorizou receber e-mails.";
const JA_CONFIRMADO = "Este e-mail já estava confirmado.";
const SEM_CONFIRMAR = "Não deu para confirmar agora. Tente de novo em instantes.";
const VAZIO_ID = "contatos-vazio";

// Abas por canal (B12): "Todos" pede p_channel null. O telefone importado sem canal confirmado não entra em WhatsApp.
type Aba = "todos" | ContactChannel;
const ABAS: { valor: Aba; rotulo: string }[] = [
  { valor: "todos", rotulo: "Todos" },
  { valor: "instagram", rotulo: "Instagram" },
  { valor: "whatsapp", rotulo: "WhatsApp" },
  { valor: "email", rotulo: "E-mail" },
];
const VAZIO_CANAL = {
  instagram: {
    icone: Instagram,
    texto: "Nenhum contato do Instagram. Conecte uma conta em Canais.",
    rotulo: "Ir para Canais",
    para: "/settings/channels",
  },
  // O contato de WhatsApp nasce de entrada ou saída num grupo e de conversa no privado com o número
  // (upsert_wa_contact na ingest_wa_event); mensagem dentro do grupo e o Sincronizar não criam contato.
  whatsapp: {
    icone: Phone,
    texto:
      "Nenhum contato do WhatsApp ainda. Eles aparecem quando alguém entra ou sai dos grupos ou conversa com o número no privado.",
    rotulo: "Ir para Grupos",
    para: "/groups",
  },
} as const;

export function ContactsPage() {
  const { active, role } = useWorkspace();
  const [aba, setAba] = useState<Aba>("todos");
  const [importando, setImportando] = useState(false);
  const [busca, setBusca] = useState("");
  const [tagIds, setTagIds] = useState<string[]>([]);
  const [aviso, setAviso] = useState<string | null>(null);
  const [retorno, setRetorno] = useState<{ tom: "sucesso" | "erro"; texto: string } | null>(null);
  // Uma confirmação de cada vez por contato: o ref barra o clique duplo antes de a tela redesenhar.
  const [confirmando, setConfirmando] = useState<string[]>([]);
  const emVoo = useRef(new Set<string>());
  // Depois de confirmar: o nome do mesmo contato; se ele saiu da lista, o próximo, o anterior ou o título do vazio.
  const [foco, setFoco] = useState<{
    id: string;
    proximo?: string | undefined;
    anterior?: string | undefined;
  } | null>(null);
  const buscaFinal = useDebounced(busca.trim(), 300);

  const lista = useContacts({
    channel: aba === "todos" ? null : aba,
    search: buscaFinal,
    tagIds,
  });
  const filtrando = Boolean(buscaFinal || tagIds.length);
  const importar = podeImportar(role);

  // Tag apagada em outro lugar: tira o filtro de tags e a lista recarrega sem ele.
  // Cursor inválido: recarrega do início.
  const erroLista = lista.error ?? lista.moreError;
  useEffect(() => {
    if (!(erroLista instanceof ApiError)) return;
    if (erroLista.code === "P0002" && erroLista.message === CONTACTS_TAG_GONE) {
      setAviso(CONTACTS_TAG_GONE);
      setTagIds([]);
    } else if (erroLista.code === "22023" && erroLista.message === CONTACTS_BAD_CURSOR) {
      setAviso(LISTA_ATUALIZADA);
      void lista.reset();
    }
  }, [erroLista]); // eslint-disable-line react-hooks/exhaustive-deps

  async function confirmarEmail(c: ContactListItem) {
    if (!active || emVoo.current.has(c.id)) return;
    emVoo.current.add(c.id);
    setConfirmando((ids) => [...ids, c.id]);
    setRetorno(null);
    const i = lista.items.findIndex((x) => x.id === c.id);
    const vizinhos = { proximo: lista.items[i + 1]?.id, anterior: lista.items[i - 1]?.id };
    try {
      const mudou = await contactEmailReviewConfirm(active.id, c.id);
      const novo = await lista.reler(c);
      setFoco({ id: c.id, ...vizinhos });
      setRetorno({
        tom: "sucesso",
        texto: !mudou
          ? JA_CONFIRMADO
          : novo?.email_status === "no_consent"
            ? CONFIRMADO_SEM_AUTORIZACAO
            : CONFIRMADO,
      });
    } catch (err) {
      setRetorno({ tom: "erro", texto: err instanceof ApiError ? err.message : SEM_CONFIRMAR });
    } finally {
      emVoo.current.delete(c.id);
      setConfirmando((ids) => ids.filter((id) => id !== c.id));
    }
  }

  // O foco espera a lista redesenhar (e recarregar, se a releitura não achou o contato).
  useEffect(() => {
    if (!foco || lista.loading) return;
    const alvo =
      [foco.id, foco.proximo, foco.anterior]
        .map((id) => (id ? document.getElementById(NOME_ID + id) : null))
        .find(Boolean) ?? document.querySelector<HTMLElement>(`#${VAZIO_ID} p`);
    if (alvo && !alvo.hasAttribute("tabindex")) alvo.setAttribute("tabindex", "-1");
    alvo?.focus();
    setFoco(null);
  }, [foco, lista.items, lista.loading]);

  function limparFiltros() {
    setBusca("");
    setTagIds([]);
    setAviso(null);
  }

  const cabecalho = (
    <CabecalhoPagina
      rotulo="Pessoas"
      titulo={
        <>
          Seus <Destaque>contatos</Destaque>
        </>
      }
      apoio="Todas as pessoas que falaram com você ou entraram por importação."
      acao={
        importar && !importando ? (
          <BotaoPrincipal onClick={() => setImportando(true)}>
            <Plus className="size-4" aria-hidden />
            Importar CSV
          </BotaoPrincipal>
        ) : undefined
      }
    />
  );

  if (importando && active) {
    return (
      <div className="mx-auto flex w-full max-w-[960px] flex-col gap-6">
        {cabecalho}
        {importar ? (
          <ImportarContatos
            key={active.id}
            workspaceId={active.id}
            onVoltar={() => setImportando(false)}
            onVerContatos={() => {
              setImportando(false);
              limparFiltros();
              void lista.reset();
            }}
          />
        ) : (
          <SemPermissao texto={SEM_IMPORTAR} />
        )}
      </div>
    );
  }

  const erroCorpo = lista.error;
  const semAcesso =
    erroCorpo instanceof ApiError &&
    (erroCorpo.code === "42501" ||
      (erroCorpo.code === "P0002" && erroCorpo.message !== CONTACTS_TAG_GONE));
  // Esses dois se resolvem sozinhos (o efeito acima limpa e recarrega): não vale mostrar erro.
  const seResolve =
    erroCorpo instanceof ApiError &&
    (erroCorpo.message === CONTACTS_TAG_GONE || erroCorpo.message === CONTACTS_BAD_CURSOR);

  let corpo;
  if (lista.loading || seResolve) {
    corpo = <ListaEsqueleto linhas={6} rotulo="Carregando contatos" />;
  } else if (erroCorpo) {
    corpo = (
      <EstadoErro
        texto={erroCorpo instanceof ApiError ? erroCorpo.message : GENERICO}
        onTentar={lista.retry}
      />
    );
  } else if (lista.items.length === 0) {
    const botaoImportar = importar ? (
      <BotaoPrincipal onClick={() => setImportando(true)}>
        <Plus className="size-4" aria-hidden />
        Importar CSV
      </BotaoPrincipal>
    ) : undefined;
    const vazio = filtrando ? (
      <EstadoVazio
        icone={Users}
        texto="Nenhum contato com esses filtros."
        acao={<BotaoSecundario onClick={limparFiltros}>Limpar filtros</BotaoSecundario>}
      />
    ) : aba === "instagram" || aba === "whatsapp" ? (
      <EstadoVazio
        icone={VAZIO_CANAL[aba].icone}
        texto={VAZIO_CANAL[aba].texto}
        acao={
          <BotaoSecundario asChild>
            <Link to={VAZIO_CANAL[aba].para}>{VAZIO_CANAL[aba].rotulo}</Link>
          </BotaoSecundario>
        }
      />
    ) : aba === "email" ? (
      <EstadoVazio
        icone={Mail}
        texto="Nenhum contato com e-mail. Importe um CSV."
        acao={botaoImportar}
      />
    ) : (
      <EstadoVazio icone={Users} texto="Nenhum contato ainda." acao={botaoImportar} />
    );
    corpo = <div id={VAZIO_ID}>{vazio}</div>;
  } else {
    const moreError = lista.moreError;
    corpo = (
      <>
        <CardWf className="overflow-hidden">
          <CabecalhoLista />
          <ul aria-label="Contatos">
            {lista.items.map((c) => (
              <LinhaContato
                key={c.id}
                c={c}
                confirmar={
                  importar
                    ? {
                        onConfirmar: () => void confirmarEmail(c),
                        confirmando: confirmando.includes(c.id),
                      }
                    : undefined
                }
              />
            ))}
          </ul>
        </CardWf>
        {(lista.hasMore || moreError) && (
          <div className="flex flex-col items-center gap-2">
            {moreError &&
              !(moreError instanceof ApiError && moreError.message === CONTACTS_BAD_CURSOR) && (
                <MensagemErro alerta>
                  {moreError instanceof ApiError ? moreError.message : GENERICO}
                </MensagemErro>
              )}
            <BotaoSecundario carregando={lista.loadingMore} onClick={lista.loadMore}>
              {lista.loadingMore ? "Carregando" : "Carregar mais"}
            </BotaoSecundario>
          </div>
        )}
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1180px] flex-col gap-6">
      {cabecalho}
      {/* As abas ficam em todos os estados (erro e sem permissão aparecem dentro do painel). */}
      <Tabs
        value={aba}
        onValueChange={(v) => {
          setAviso(null);
          setAba(v as Aba);
        }}
        className="flex flex-col gap-4"
      >
        <TabsList
          aria-label="Canal"
          className="grid w-full grid-cols-4 sm:inline-flex sm:w-auto sm:self-start"
        >
          {ABAS.map((a) => (
            <TabsTrigger key={a.valor} value={a.valor}>
              {a.rotulo}
            </TabsTrigger>
          ))}
        </TabsList>
        <TabsContent value={aba} className="mt-0 flex flex-col gap-6">
          {semAcesso ? (
            <SemPermissao texto={(erroCorpo as ApiError).message} />
          ) : (
            <>
              <FiltrosContatos
                busca={busca}
                onBusca={setBusca}
                tagIds={tagIds}
                onTags={(ids) => {
                  setAviso(null);
                  setTagIds(ids);
                }}
                filtrando={filtrando || busca.trim() !== ""}
                onLimpar={limparFiltros}
              />
              {aviso && (
                <Aviso tom="aviso" role="status">
                  <span>{aviso}</span>
                </Aviso>
              )}
              {retorno && (
                <Aviso tom={retorno.tom} role={retorno.tom === "erro" ? "alert" : "status"}>
                  <span>{retorno.texto}</span>
                </Aviso>
              )}
              {corpo}
            </>
          )}
        </TabsContent>
      </Tabs>
    </div>
  );
}
