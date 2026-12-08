// "Link para o cliente" em Grupos VIP → Resultados (B22b, Manywolf docs/lovable-prompts/whatsapp-4.md:37-45; recados
// :627-635): admin e editor escolhem grupos (0 a 50) e/ou campanhas concluídas ou canceladas (0 a 20), o período (1 a 92
// dias, no fuso do workspace) e a validade (1 a 90 dias). O endereço (B39: <base>/r/<loja>/<nome>-<código>) aparece uma vez,
// com "Copiar", e some ao fechar a janela; o token só fica no estado desta janela. Fechar relê a lista dos links.
// Os grupos têm o "Buscar grupo" de Grupos (busca no banco, todos os grupos do workspace); os marcados continuam
// marcados e contam no x/50 mesmo fora do resultado. As campanhas filtram no navegador: só as que têm em group_ids
// algum grupo marcado, ou todas pelo "Mostrar todas as campanhas"; a marcada continua marcada e conta no x/20 mesmo
// fora da lista. Campanha sem envio (o banco recusaria) fica desabilitada com "Ainda não enviada". "Selecionar
// todos/todas" vale só para o que está visível; nas campanhas, as mais novas até 20. A janela cabe na tela (até 90vh):
// o miolo rola e o rodapé com Cancelar e Gerar link fica sempre à vista.
import { useEffect, useId, useMemo, useRef, useState, type ReactNode } from "react";
import { Link2, Search } from "lucide-react";

import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import {
  Aviso,
  BotaoPrincipal,
  BotaoSecundario,
  Esqueleto,
  Etiqueta,
  MensagemErro,
  campo,
  foco,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import {
  useCampanhasRelatorio,
  useCriarLinkCliente,
  useReleLinksCliente,
} from "@/components/groups/useLinkCliente";
import { useGruposDoWorkspace } from "@/components/groups/useResultados";
import { BuscaGrupo, VazioBusca } from "@/components/groups/BuscaGrupo";
import { useBuscaGrupo } from "@/components/groups/useBuscaGrupo";
import { ApiError, messageFor } from "@/lib/api";

const MAX_GRUPOS = 50;
const MAX_CAMPANHAS = 20;
const MAX_PERIODO = 92;
// O DialogContent do app (components/ui/dialog.tsx), em coluna: cabeçalho, miolo que rola e rodapé fixo.
const JANELA =
  "flex max-h-[90vh] w-[calc(100vw-32px)] max-w-[600px] flex-col gap-0 overflow-hidden rounded-panel border-0 bg-card p-0 shadow-modal";
const MIOLO = "min-h-0 flex-1 overflow-y-auto overscroll-contain px-6 pb-5 pt-1";
const RODAPE = "flex shrink-0 flex-col gap-3 border-t px-6 py-4";
const TEXTOS = {
  nenhum: "Escolha pelo menos um grupo ou uma campanha.",
  periodo: "Escolha um período de 1 a 92 dias.",
  dias: "Escolha de 1 a 90 dias.",
  soAgora: "Este link só aparece agora. Copie antes de fechar.",
  semGrupo: "Marque um grupo para ver as campanhas dele.",
  semCampanhaNosGrupos: "Nenhuma campanha concluída ou cancelada nos grupos marcados.",
  semCampanha: "Nenhuma campanha concluída ou cancelada ainda.",
  limiteCampanhas: "Cada link leva no máximo 20 campanhas.",
};
const diasEntre = (de: string, ate: string) =>
  Math.round((Date.parse(`${ate}T00:00:00Z`) - Date.parse(`${de}T00:00:00Z`)) / 86_400_000) + 1;

export function LinkCliente({
  de,
  ate,
  fuso,
}: {
  /** O período do filtro da página, ponto de partida da janela. */
  de: string;
  ate: string;
  fuso: string;
}) {
  const [aberto, setAberto] = useState(false);
  const rele = useReleLinksCliente();
  return (
    <Dialog
      open={aberto}
      onOpenChange={(v) => {
        setAberto(v);
        if (!v) void rele();
      }}
    >
      <DialogTrigger asChild>
        <BotaoSecundario className="gap-1.5">
          <Link2 className="size-4" strokeWidth={1.6} aria-hidden />
          Link para o cliente
        </BotaoSecundario>
      </DialogTrigger>
      <DialogContent className={JANELA} aria-describedby={undefined}>
        <DialogHeader className="shrink-0 px-6 pb-4 pr-12 pt-6">
          <DialogTitle className="text-[22px] font-bold tracking-[-0.03em]">
            Link para o cliente
          </DialogTitle>
        </DialogHeader>
        {/* O conteúdo desmonta ao fechar: o endereço gerado some junto. */}
        {aberto && <Janela de={de} ate={ate} fuso={fuso} />}
      </DialogContent>
    </Dialog>
  );
}

function Janela({
  de: deInicial,
  ate: ateInicial,
  fuso,
}: {
  de: string;
  ate: string;
  fuso: string;
}) {
  const ids = {
    de: useId(),
    ate: useId(),
    dias: useId(),
    endereco: useId(),
    periodo: useId(),
    busca: useId(),
  };
  const buscaGrupo = useBuscaGrupo(ids.busca);
  const grupos = useGruposDoWorkspace(buscaGrupo.busca);
  const campanhas = useCampanhasRelatorio(true);
  const criar = useCriarLinkCliente();
  const [gruposMarcados, setGruposMarcados] = useState<string[]>([]);
  const [campanhasMarcadas, setCampanhasMarcadas] = useState<string[]>([]);
  const [todasCampanhas, setTodasCampanhas] = useState(false);
  const [de, setDe] = useState(deInicial);
  const [ate, setAte] = useState(ateInicial);
  const [dias, setDias] = useState("30");
  const [erro, setErro] = useState<string | null>(null);
  const [gerado, setGerado] = useState<{ endereco: string; venceEm: string } | null>(null);
  const [copiado, setCopiado] = useState<"sim" | "falhou" | null>(null);
  const enderecoRef = useRef<HTMLInputElement>(null);
  // Um pedido de cada vez: o ref barra o clique duplo antes de a tela redesenhar.
  const trava = useRef(false);
  // Fechar a janela desmonta esta parte: limpa a mutation de novo (nada do token sobra no QueryClient).
  const limpar = useRef(criar.reset);
  limpar.current = criar.reset;
  useEffect(() => () => limpar.current(), []);

  const nenhum = gruposMarcados.length === 0 && campanhasMarcadas.length === 0;
  const n = diasEntre(de, ate);
  const periodoOk =
    /^\d{4}-\d{2}-\d{2}$/.test(de) && /^\d{4}-\d{2}-\d{2}$/.test(ate) && n >= 1 && n <= MAX_PERIODO;
  const validade = Number(dias);
  const validadeOk = /^\d+$/.test(dias) && validade >= 1 && validade <= 90;

  async function gerar() {
    setErro(null);
    setCopiado(null);
    if (nenhum || !periodoOk || !validadeOk || trava.current) return;
    trava.current = true;
    try {
      const r = await criar.mutateAsync({
        groupIds: gruposMarcados,
        campaignIds: campanhasMarcadas,
        from: de,
        to: ate,
        days: validade,
      });
      setGerado({
        endereco: r.endereco,
        venceEm: r.expiresAt,
      });
      // O token fica só no estado desta janela: a resposta sai do cache de mutations agora.
      criar.reset();
    } catch (err) {
      setErro(err instanceof ApiError ? err.message : messageFor(null));
    } finally {
      trava.current = false;
    }
  }

  async function copiar() {
    if (!gerado) return;
    try {
      await navigator.clipboard.writeText(gerado.endereco);
      setCopiado("sim");
    } catch {
      // Sem acesso à área de transferência: o endereço fica selecionado para copiar à mão.
      enderecoRef.current?.select();
      setCopiado("falhou");
    }
  }

  if (gerado) {
    const vence = new Intl.DateTimeFormat("pt-BR", {
      dateStyle: "short",
      timeStyle: "short",
      timeZone: fuso,
    }).format(new Date(gerado.venceEm));
    return (
      <div className="flex min-h-0 flex-1 flex-col">
        <div className={MIOLO}>
          <Aviso tom="aviso">
            <p className="font-medium">{TEXTOS.soAgora}</p>
            <div className="flex min-w-0 flex-wrap items-center gap-2">
              <label htmlFor={ids.endereco} className="sr-only">
                Endereço do link
              </label>
              <Input
                ref={enderecoRef}
                id={ids.endereco}
                readOnly
                value={gerado.endereco}
                onFocus={(e) => e.currentTarget.select()}
                className={cn(campo, "min-w-0 flex-[1_1_220px] font-mono text-xs")}
              />
              <BotaoSecundario type="button" onClick={() => void copiar()}>
                Copiar
              </BotaoSecundario>
            </div>
            <p className="text-[13px]">
              Vale até <span className="font-mono tabular-nums">{vence}</span>
            </p>
            {copiado && (
              <p role="status" className="text-[13px]">
                {copiado === "sim" ? "Endereço copiado." : "Selecione o endereço e copie."}
              </p>
            )}
          </Aviso>
        </div>
        <div className={cn(RODAPE, "flex-row justify-end")}>
          <DialogClose asChild>
            <BotaoPrincipal type="button">Fechar</BotaoPrincipal>
          </DialogClose>
        </div>
      </div>
    );
  }

  const todas = campanhas.data ?? [];
  const visiveis = todasCampanhas
    ? todas
    : todas.filter((c) => c.groupIds.some((g) => gruposMarcados.includes(g)));
  const vazioCampanhas =
    todas.length === 0 || todasCampanhas
      ? TEXTOS.semCampanha
      : gruposMarcados.length === 0
        ? TEXTOS.semGrupo
        : TEXTOS.semCampanhaNosGrupos;

  return (
    <form
      noValidate
      className="flex min-h-0 flex-1 flex-col"
      onSubmit={(e) => {
        e.preventDefault();
        void gerar();
      }}
    >
      <div className={MIOLO}>
        <fieldset disabled={criar.isPending} className="flex min-w-0 flex-col gap-5">
          <ListaMarcar
            titulo="Grupos"
            todos="Selecionar todos"
            max={MAX_GRUPOS}
            carregando={grupos.isPending}
            erro={grupos.error}
            vazio="Nenhum grupo neste workspace."
            itens={(grupos.data ?? []).map((g) => ({
              id: g.id,
              nome: g.subject ?? "Grupo sem nome",
            }))}
            marcados={gruposMarcados}
            onMarcados={setGruposMarcados}
            onTentar={() => void grupos.refetch()}
            buscaNoBanco={{ ...buscaGrupo, id: ids.busca }}
          />
          <ListaMarcar
            titulo="Campanhas"
            todos="Selecionar todas"
            max={MAX_CAMPANHAS}
            avisoLimite={TEXTOS.limiteCampanhas}
            carregando={campanhas.isPending}
            erro={campanhas.error}
            vazio={vazioCampanhas}
            itens={visiveis.map((c) => ({
              id: c.id,
              nome: c.name,
              etiqueta: !c.enviada
                ? "Ainda não enviada"
                : c.status === "done"
                  ? "Concluída"
                  : "Cancelada",
              desabilitado: !c.enviada,
            }))}
            marcados={campanhasMarcadas}
            onMarcados={setCampanhasMarcadas}
            onTentar={() => void campanhas.refetch()}
            rodape={
              todas.length > 0 ? (
                <button
                  type="button"
                  onClick={() => setTodasCampanhas((v) => !v)}
                  className={cn(
                    "self-start rounded-sm text-[13px] font-medium text-primary underline-offset-4 hover:underline",
                    foco,
                  )}
                >
                  {todasCampanhas
                    ? "Mostrar só as dos grupos marcados"
                    : "Mostrar todas as campanhas"}
                </button>
              ) : null
            }
          />

          <div role="group" aria-labelledby={ids.periodo} className="flex flex-col gap-2">
            <span id={ids.periodo} className="text-[13px] font-medium">
              Período
            </span>
            <div className="flex flex-wrap items-end gap-3">
              <div className="flex flex-col gap-1.5">
                <label htmlFor={ids.de} className="text-xs text-subtle">
                  De
                </label>
                <input
                  id={ids.de}
                  type="date"
                  value={de}
                  max={ate}
                  onChange={(e) => setDe(e.target.value)}
                  aria-invalid={!periodoOk || undefined}
                  className={cn(campo, "w-[160px] border px-3 font-mono text-sm")}
                />
              </div>
              <div className="flex flex-col gap-1.5">
                <label htmlFor={ids.ate} className="text-xs text-subtle">
                  Até
                </label>
                <input
                  id={ids.ate}
                  type="date"
                  value={ate}
                  min={de}
                  onChange={(e) => setAte(e.target.value)}
                  aria-invalid={!periodoOk || undefined}
                  className={cn(campo, "w-[160px] border px-3 font-mono text-sm")}
                />
              </div>
            </div>
            <span className="text-xs text-subtle">No fuso {fuso}. De 1 a 92 dias.</span>
            {!periodoOk && <MensagemErro>{TEXTOS.periodo}</MensagemErro>}
          </div>

          <div className="flex flex-col gap-1.5">
            <label htmlFor={ids.dias} className="text-[13px] font-medium">
              Validade em dias
            </label>
            <Input
              id={ids.dias}
              inputMode="numeric"
              value={dias}
              onChange={(e) => setDias(e.target.value)}
              aria-invalid={!validadeOk || undefined}
              className={cn(campo, "w-[120px] font-mono tabular-nums")}
            />
            {!validadeOk && <MensagemErro>{TEXTOS.dias}</MensagemErro>}
          </div>
        </fieldset>
      </div>

      <div className={RODAPE}>
        {nenhum && <p className="text-[13px] text-muted-foreground">{TEXTOS.nenhum}</p>}
        {erro && <MensagemErro alerta>{erro}</MensagemErro>}
        <div className="flex justify-end gap-2">
          <DialogClose asChild>
            <BotaoSecundario type="button" disabled={criar.isPending}>
              Cancelar
            </BotaoSecundario>
          </DialogClose>
          <BotaoPrincipal
            type="submit"
            carregando={criar.isPending}
            disabled={nenhum || !periodoOk || !validadeOk}
          >
            Gerar link
          </BotaoPrincipal>
        </div>
      </div>
    </form>
  );
}

type Item = { id: string; nome: string; etiqueta?: string; desabilitado?: boolean };
type BuscaNoBanco = ReturnType<typeof useBuscaGrupo> & { id: string };

function ListaMarcar({
  titulo,
  todos,
  max,
  avisoLimite,
  carregando,
  erro,
  vazio,
  itens,
  marcados,
  onMarcados,
  onTentar,
  buscaNoBanco,
  rodape,
}: {
  titulo: string;
  /** O "Selecionar todos/todas" do topo: marca só os visíveis (na ordem, até o máximo) ou desmarca os visíveis. */
  todos: string;
  max: number;
  /** A frase quando o máximo deixa de fora algum visível. */
  avisoLimite?: string;
  carregando: boolean;
  erro: unknown;
  vazio: string;
  itens: Item[];
  marcados: string[];
  onMarcados: (v: string[]) => void;
  onTentar: () => void;
  /** Grupos: o "Buscar grupo" filtra no banco (itens já vêm filtrados) e fica fora do carregando. */
  buscaNoBanco?: BuscaNoBanco;
  /** Abaixo da lista, também no vazio (o "Mostrar todas as campanhas"). */
  rodape?: ReactNode;
}) {
  const id = useId();
  const [busca, setBusca] = useState("");
  const filtrados = useMemo(() => {
    const b = busca.trim().toLocaleLowerCase("pt-BR");
    return b && !buscaNoBanco
      ? itens.filter((i) => i.nome.toLocaleLowerCase("pt-BR").includes(b))
      : itens;
  }, [busca, itens, buscaNoBanco]);
  const cheio = marcados.length >= max;
  const buscando = Boolean(buscaNoBanco && (buscaNoBanco.termo || buscaNoBanco.busca));
  const elegiveis = filtrados.filter((i) => !i.desabilitado);
  const marcadosVisiveis = elegiveis.filter((i) => marcados.includes(i.id)).length;
  // Cheio com algum visível marcado também conta como "todos": o clique seguinte desmarca.
  const tudo =
    elegiveis.length > 0 &&
    (marcadosVisiveis === elegiveis.length || (cheio && marcadosVisiveis > 0));
  const limitado = Boolean(avisoLimite) && cheio && marcadosVisiveis < elegiveis.length;

  function marcarTodos(v: boolean) {
    if (v) {
      const novos = [...marcados];
      for (const i of elegiveis) {
        if (novos.length >= max) break;
        if (!novos.includes(i.id)) novos.push(i.id);
      }
      onMarcados(novos);
    } else {
      const visiveis = new Set(elegiveis.map((i) => i.id));
      onMarcados(marcados.filter((x) => !visiveis.has(x)));
    }
  }

  return (
    <div role="group" aria-labelledby={`${id}-titulo`} className="flex flex-col gap-2">
      <span className="flex items-center justify-between gap-3">
        <span id={`${id}-titulo`} className="text-[13px] font-medium">
          {titulo}
        </span>
        <span
          className="font-mono text-[11px] tabular-nums text-subtle"
          aria-label={`${marcados.length} de ${max}`}
        >
          {marcados.length}/{max}
        </span>
      </span>
      {buscaNoBanco && (buscando || carregando || erro || itens.length > 0) ? (
        <BuscaGrupo
          id={buscaNoBanco.id}
          valor={buscaNoBanco.termo}
          onMudar={buscaNoBanco.setTermo}
          className="max-w-none"
        />
      ) : null}
      {carregando ? (
        <div
          role="status"
          aria-label={`Carregando ${titulo.toLowerCase()}`}
          className="flex flex-col gap-2"
        >
          <Esqueleto className="h-10 rounded-lg" />
          <Esqueleto className="h-[120px] rounded-lg" />
        </div>
      ) : erro ? (
        <div className="flex flex-col items-start gap-2">
          <MensagemErro alerta>
            {erro instanceof ApiError ? erro.message : messageFor(null)}
          </MensagemErro>
          <BotaoSecundario type="button" className="h-8 px-3 text-[13px]" onClick={onTentar}>
            Tentar de novo
          </BotaoSecundario>
        </div>
      ) : itens.length === 0 && buscaNoBanco?.busca ? (
        <VazioBusca onLimpar={buscaNoBanco.limpar} />
      ) : itens.length === 0 ? (
        <p className="text-sm text-muted-foreground">{vazio}</p>
      ) : (
        <>
          {!buscaNoBanco && (
            <div className="relative">
              <Search
                className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-subtle"
                strokeWidth={1.6}
                aria-hidden
              />
              <Input
                type="search"
                value={busca}
                onChange={(e) => setBusca(e.target.value)}
                aria-label={`Buscar ${titulo.toLowerCase()}`}
                placeholder="Buscar"
                className={cn(campo, "h-10 pl-9 text-sm")}
              />
            </div>
          )}
          <div className="overflow-hidden rounded-lg border">
            <div className="flex items-center gap-3 border-b bg-muted/40 px-3 py-2.5">
              <Checkbox
                id={`${id}-todos`}
                checked={tudo}
                disabled={elegiveis.length === 0 || (cheio && marcadosVisiveis === 0)}
                onCheckedChange={(v) => marcarTodos(v === true)}
              />
              <label htmlFor={`${id}-todos`} className="text-sm font-medium">
                {todos}
              </label>
            </div>
            <ul className="flex max-h-[200px] flex-col overflow-y-auto" aria-label={titulo}>
              {filtrados.map((i) => {
                const marcado = marcados.includes(i.id);
                const idItem = `${id}-${i.id}`;
                return (
                  <li
                    key={i.id}
                    className="flex items-center gap-3 border-b px-3 py-2.5 last:border-b-0"
                  >
                    <Checkbox
                      id={idItem}
                      checked={marcado}
                      disabled={i.desabilitado || (!marcado && cheio)}
                      onCheckedChange={(v) =>
                        onMarcados(
                          v === true ? [...marcados, i.id] : marcados.filter((x) => x !== i.id),
                        )
                      }
                    />
                    <label
                      htmlFor={idItem}
                      title={i.nome}
                      className={cn(
                        "min-w-0 flex-1 truncate text-sm",
                        i.desabilitado && "text-muted-foreground",
                      )}
                    >
                      {i.nome}
                    </label>
                    {i.etiqueta && (
                      <Etiqueta tom={i.desabilitado ? "aviso" : "neutro"}>{i.etiqueta}</Etiqueta>
                    )}
                  </li>
                );
              })}
              {filtrados.length === 0 && (
                <li className="px-3 py-2.5 text-sm text-muted-foreground">Nada encontrado.</li>
              )}
            </ul>
          </div>
          {limitado && (
            <p role="status" className="text-[13px] text-muted-foreground">
              {avisoLimite}
            </p>
          )}
        </>
      )}
      {!carregando && !erro && rodape}
    </div>
  );
}
