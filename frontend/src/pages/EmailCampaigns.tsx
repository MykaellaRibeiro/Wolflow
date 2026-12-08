// Campanhas de e-mail (03-FLUXO 10): uma linha por campanha com nome, status e data (agendada ou criada), 30 por página
// pelo cursor created_at + id. Só admin e editor criam. B33: no rascunho, admin e editor têm o menu "Mais ações da
// campanha <nome>" com "Apagar" (confirmação em ApagarCampanha); apagada aqui ou no detalhe, "Campanha apagada.".
import { useEffect, useRef, useState } from "react";
import { Link, useNavigate, useRouterState } from "@tanstack/react-router";
import { Mail, MoreHorizontal, Plus, Trash2 } from "lucide-react";

import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";

import { Paginacao } from "@/components/groups/Paginacao";
import {
  Aviso,
  BotaoPrincipal,
  CabecalhoPagina,
  CardWf,
  Destaque,
  EstadoErro,
  EstadoVazio,
  Etiqueta,
  ListaEsqueleto,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { dataHora } from "@/components/broadcasts/rotulos";
import {
  CAMPANHA_APAGADA,
  ConfirmarApagarCampanha,
} from "@/components/email-campaigns/ApagarCampanha";
import { FaixaEnvio } from "@/components/email-campaigns/FaixaEnvio";
import { MOTIVO_PAUSA_CAMPANHA, statusCampanha } from "@/components/email-campaigns/rotulos";
import { usePaginasCursor } from "@/hooks/useGroups";
import { useCampanhas, usePodeCriarCampanha } from "@/hooks/useCampanhasEmail";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, messageFor, type EmailCampaignCursor, type EmailCampaignItem } from "@/lib/api";

function NovaCampanha() {
  return (
    <BotaoPrincipal asChild>
      <Link to="/email/campaigns/new">
        <Plus className="size-4" strokeWidth={1.8} aria-hidden />
        Nova campanha
      </Link>
    </BotaoPrincipal>
  );
}

// Trocar de workspace remonta a lista: a pilha de cursores do workspace anterior não chega à leitura do novo.
export function EmailCampaignsPage() {
  const { active } = useWorkspace();
  return <ListaCampanhas key={active?.id ?? ""} />;
}

function ListaCampanhas() {
  const pag = usePaginasCursor<EmailCampaignCursor>();
  const lista = useCampanhas(pag.cursor);
  const pode = usePodeCriarCampanha();
  const [aviso, setAviso] = useState<string | null>(null);
  // Apagada no detalhe: o aviso entra depois do 1º desenho (o leitor de tela lê a região viva) e o estado sai do
  // histórico, para não voltar no F5.
  const navigate = useNavigate();
  const apagadaNoDetalhe = useRouterState({ select: (s) => s.location.state.campanhaApagada });
  useEffect(() => {
    if (!apagadaNoDetalhe) return;
    setAviso(CAMPANHA_APAGADA);
    void navigate({ to: "/email/campaigns", replace: true, state: {} });
  }, [apagadaNoDetalhe, navigate]);

  let corpo;
  if (lista.loading) {
    corpo = <ListaEsqueleto rotulo="Carregando campanhas" />;
  } else if (lista.error) {
    corpo =
      lista.error instanceof ApiError && lista.error.code === "42501" ? (
        <SemPermissao texto={messageFor("42501")} />
      ) : (
        <EstadoErro
          texto={lista.error instanceof ApiError ? lista.error.message : messageFor(null)}
          onTentar={lista.retry}
        />
      );
  } else if (lista.items.length === 0 && pag.page === 0) {
    corpo = (
      <EstadoVazio
        icone={Mail}
        texto="Nenhuma campanha de e-mail. Crie a primeira a partir de um modelo."
        acao={pode && <NovaCampanha />}
      />
    );
  } else {
    corpo = (
      <>
        <CardWf className="overflow-hidden" aria-busy={lista.fetching || undefined}>
          <ul aria-label="Campanhas">
            {lista.items.map((c) => (
              <Linha
                key={c.id}
                c={c}
                timeZone={lista.timeZone}
                onApagada={() => setAviso(CAMPANHA_APAGADA)}
              />
            ))}
          </ul>
        </CardWf>
        <Paginacao
          rotulo="Páginas de campanhas"
          page={pag.page}
          hasMore={lista.next !== null}
          fetching={lista.fetching}
          onPage={(p) => (p > pag.page ? lista.next && pag.proxima(lista.next) : pag.anterior())}
        />
      </>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1020px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="E-mail"
        titulo={
          <>
            Suas <Destaque>campanhas</Destaque>
          </>
        }
        apoio="E-mails enviados de uma vez para os contatos das suas tags."
        acao={
          pode &&
          !lista.loading &&
          !lista.error &&
          (lista.items.length > 0 || pag.page > 0) && <NovaCampanha />
        }
      />
      <FaixaEnvio />
      <div role="status" aria-live="polite" className="empty:hidden">
        {aviso && <Aviso tom="sucesso">{aviso}</Aviso>}
      </div>
      {corpo}
    </div>
  );
}

// O menu do rascunho: "Apagar" abre a confirmação. Ao fechar a confirmação, o foco volta para o botão do menu.
function MenuRascunho({ c, onApagada }: { c: EmailCampaignItem; onApagada: () => void }) {
  const [aberto, setAberto] = useState(false);
  const botao = useRef<HTMLButtonElement>(null);
  return (
    <>
      <DropdownMenu modal={false}>
        <DropdownMenuTrigger asChild>
          <button
            ref={botao}
            type="button"
            aria-label={`Mais ações da campanha ${c.name}`}
            className={cn(
              "absolute right-3 top-1/2 grid size-8 -translate-y-1/2 place-items-center rounded-lg text-muted-foreground hover:bg-primary/[0.06] hover:text-foreground",
              foco,
            )}
          >
            <MoreHorizontal className="size-4" strokeWidth={1.8} aria-hidden />
          </button>
        </DropdownMenuTrigger>
        <DropdownMenuContent align="end">
          <DropdownMenuItem
            onSelect={() => setAberto(true)}
            className="gap-2 text-destructive focus:text-destructive"
          >
            <Trash2 className="size-4" strokeWidth={1.8} aria-hidden />
            Apagar
          </DropdownMenuItem>
        </DropdownMenuContent>
      </DropdownMenu>
      <ConfirmarApagarCampanha
        id={c.id}
        nome={c.name}
        revision={c.revision}
        aberto={aberto}
        onAberto={setAberto}
        onApagada={onApagada}
        origem={botao}
      />
    </>
  );
}

function Linha({
  c,
  timeZone,
  onApagada,
}: {
  c: EmailCampaignItem;
  timeZone: string;
  onApagada: () => void;
}) {
  const st = statusCampanha(c.status);
  // Rascunho: admin e editor vão direto ao formulário com ele carregado; agent e viewer, ao detalhe (só leitura).
  const pode = usePodeCriarCampanha();
  const editar = c.status === "draft" && pode;
  const quando = c.scheduled_at ?? c.created_at;
  const pausa =
    c.status === "paused" && c.pause_reason ? MOTIVO_PAUSA_CAMPANHA[c.pause_reason] : undefined;
  return (
    <li className="relative border-b last:border-b-0">
      <Link
        {...(editar
          ? { to: "/email/campaigns/new", search: { rascunho: c.id } }
          : { to: "/email/campaigns/$id", params: { id: c.id } })}
        className={cn(
          "flex flex-wrap items-center gap-x-5 gap-y-2 px-5 py-4 hover:bg-primary/[0.03]",
          editar && "pr-14",
          foco,
        )}
      >
        <span className="min-w-0 flex-[1_1_260px] font-semibold [overflow-wrap:anywhere]">
          {c.name}
        </span>
        <span className="flex flex-wrap items-center gap-2.5 text-xs text-subtle">
          <Etiqueta tom={st.tom}>{st.rotulo}</Etiqueta>
          <time dateTime={quando} className="font-mono">
            {dataHora(quando, timeZone)}
          </time>
          {pausa && <span className="text-muted-foreground">{pausa}</span>}
        </span>
      </Link>
      {editar && <MenuRascunho c={c} onApagada={onApagada} />}
    </li>
  );
}
