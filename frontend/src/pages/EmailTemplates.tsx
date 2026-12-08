// Templates de e-mail (03-FLUXO seção 9): lista com miniatura, "Novo modelo" (B15: o HTML pronto) e "Importar do Figma"
// (B26b: de volta, o modelo importado abre em "Editar sem código"). "Do zero" e "Colar código" (MJML) seguem fora da tela.
// B29 (email-6.md): cada cartão, para admin e editor, tem o menu "Mais ações do modelo <nome>" com "Apagar" (fora do
// link do cartão: o clique no menu não abre o modelo). Depois de apagar (aqui ou no editor), "Modelo apagado.".
import { useEffect, useRef, useState } from "react";
import { Link, useNavigate, useRouterState } from "@tanstack/react-router";
import { Frame, Mail, MoreHorizontal, Plus, Trash2 } from "lucide-react";

import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  Aviso,
  BotaoPrincipal,
  BotaoSecundario,
  CabecalhoPagina,
  CardWf,
  Destaque,
  Esqueleto,
  EstadoErro,
  EstadoVazio,
  SemPermissao,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { FaixaEnvio } from "@/components/email-campaigns/FaixaEnvio";
import { ConfirmarApagarModelo, MODELO_APAGADO } from "@/components/email-templates/ApagarModelo";
import { ImportarFigma } from "@/components/email-templates/ImportarFigma";
import { Miniatura } from "@/components/email-templates/Miniatura";
import { usePodeEditarTemplate, useTemplates } from "@/hooks/useTemplates";
import { ApiError, messageFor } from "@/lib/api";

const dataHora = (iso: string, timeZone: string) =>
  new Intl.DateTimeFormat("pt-BR", { dateStyle: "short", timeStyle: "short", timeZone }).format(
    new Date(iso),
  );

// Um caminho só: o novo modelo abre no editor do HTML pronto (colar o HTML ou enviar o .html).
function NovoTemplate() {
  const navigate = useNavigate();
  return (
    <BotaoPrincipal
      type="button"
      onClick={() =>
        void navigate({ to: "/email/templates/$id", params: { id: "novo" }, search: {} })
      }
    >
      <Plus className="size-4" strokeWidth={1.8} aria-hidden />
      Novo modelo
    </BotaoPrincipal>
  );
}

// Ao fechar a janela, o foco volta para o botão que a abriu.
function ImportarDoFigma() {
  const [aberto, setAberto] = useState(false);
  const botao = useRef<HTMLButtonElement>(null);
  return (
    <>
      <BotaoSecundario ref={botao} type="button" onClick={() => setAberto(true)}>
        <Frame className="size-4" strokeWidth={1.8} aria-hidden />
        Importar do Figma
      </BotaoSecundario>
      <ImportarFigma aberto={aberto} onAberto={setAberto} onFechou={() => botao.current?.focus()} />
    </>
  );
}

function Acoes() {
  return (
    <div className="flex flex-wrap items-center justify-center gap-2">
      <ImportarDoFigma />
      <NovoTemplate />
    </div>
  );
}

// O menu do cartão: "Apagar" abre a confirmação. Ao fechar a confirmação, o foco volta para o botão do menu.
function MenuModelo({ id, nome, onApagado }: { id: string; nome: string; onApagado: () => void }) {
  const [aberto, setAberto] = useState(false);
  const botao = useRef<HTMLButtonElement>(null);
  return (
    <>
      <DropdownMenu modal={false}>
        <DropdownMenuTrigger asChild>
          <button
            ref={botao}
            type="button"
            aria-label={`Mais ações do modelo ${nome}`}
            className={cn(
              "absolute right-5 top-5 grid size-8 place-items-center rounded-lg bg-card/95 text-muted-foreground shadow-card hover:text-foreground",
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
      <ConfirmarApagarModelo
        id={id}
        nome={nome}
        aberto={aberto}
        onAberto={(v) => {
          setAberto(v);
          if (!v) botao.current?.focus();
        }}
        onApagado={onApagado}
      />
    </>
  );
}

export function EmailTemplatesPage() {
  const lista = useTemplates();
  const pode = usePodeEditarTemplate();
  const navigate = useNavigate();
  // Apagado pelo editor: o aviso chega pelo histórico e sai dele (não volta no F5).
  const doEditor = useRouterState({ select: (s) => s.location.state.modeloApagado });
  const [aviso, setAviso] = useState<string | null>(doEditor ? MODELO_APAGADO : null);
  useEffect(() => {
    if (doEditor) void navigate({ to: "/email/templates", replace: true, state: {} });
  }, [doEditor, navigate]);

  let corpo;
  if (lista.loading) {
    corpo = (
      <div
        className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3"
        role="status"
        aria-busy="true"
        aria-label="Carregando modelos"
      >
        {Array.from({ length: 3 }).map((_, i) => (
          <Esqueleto key={i} className="h-[250px] rounded-card" />
        ))}
      </div>
    );
  } else if (lista.error instanceof ApiError && lista.error.code === "42501") {
    corpo = <SemPermissao texto={messageFor("42501")} />;
  } else if (lista.error) {
    corpo = (
      <EstadoErro
        texto={lista.error instanceof ApiError ? lista.error.message : messageFor(null)}
        onTentar={lista.retry}
      />
    );
  } else if (lista.items.length === 0) {
    corpo = (
      <EstadoVazio
        icone={Mail}
        texto="Nenhum modelo. Cole o HTML do seu e-mail, envie o arquivo .html ou importe do Figma."
        acao={pode && <Acoes />}
      />
    );
  } else {
    corpo = (
      <ul className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3" aria-label="Modelos">
        {lista.items.map((t) => (
          <li key={t.id} className="relative">
            <Link
              to="/email/templates/$id"
              params={{ id: t.id }}
              search={{}}
              className={cn("block rounded-card", foco)}
            >
              <CardWf className="flex flex-col gap-3 p-3 transition-shadow hover:shadow-modal">
                <Miniatura html={t.html} titulo={t.name} />
                <div className="flex flex-col gap-0.5 px-1 pb-1">
                  <span className="truncate font-semibold">{t.name}</span>
                  <time dateTime={t.updated_at} className="font-mono text-xs text-subtle">
                    {dataHora(t.updated_at, lista.timeZone)}
                  </time>
                </div>
              </CardWf>
            </Link>
            {pode && (
              <MenuModelo id={t.id} nome={t.name} onApagado={() => setAviso(MODELO_APAGADO)} />
            )}
          </li>
        ))}
      </ul>
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[1200px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="E-mail"
        titulo={
          <>
            Seus <Destaque>modelos</Destaque>
          </>
        }
        apoio="Os modelos dos e-mails das campanhas."
        acao={pode && !lista.loading && !lista.error && lista.items.length > 0 && <Acoes />}
      />
      <FaixaEnvio />
      <div role="status" aria-live="polite" className="empty:hidden">
        {aviso && <Aviso tom="sucesso">{aviso}</Aviso>}
      </div>
      {corpo}
    </div>
  );
}
