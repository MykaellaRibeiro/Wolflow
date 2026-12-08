// Formulário do grupo automático (B19a, B19b e B19d; whatsapp-3.md PASSO 3), para criar e editar, só admin e editor.
// Valida no campo com os limites e os textos da wa_rotation_save; o que o banco recusar aparece como veio.
import { useId, useState, type ReactNode } from "react";

import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import {
  BotaoPrincipal,
  BotaoSecundario,
  CardWf,
  MensagemErro,
  campo,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import { EnvioMidia, type MidiaEnviada } from "@/components/broadcasts/EnvioMidia";
import { nomeNumero, type Numero } from "@/components/group-campaigns/EscolhaGrupos";
import { CampoApoio, type Apoio } from "@/components/groups/CampoApoio";
import {
  DESCRICAO_MAX,
  ERRO_APOIO_CONTA,
  ERRO_APOIO_TELEFONE,
  ERRO_DESCRICAO,
  ERRO_LIMITE,
  ERRO_NOME,
  ERRO_POR_DIA,
  ERRO_PRECRIACAO,
  LIMITE,
  NOME_MAX,
  POR_DIA,
  PRECRIACAO,
  limparTelefone,
  telefoneValido,
} from "@/components/groups/rotulosRotacao";
import { useSalvarRotacao } from "@/components/groups/useRotacoes";
import { useGruposDoNumero } from "@/hooks/useDisparos";
import { useWorkspace } from "@/hooks/useWorkspace";
import { ApiError, mediaKindCampanha, messageFor, type Rotacao } from "@/lib/api";

const FOTO_LIMITE = "Imagem PNG ou JPG até 5 MB.";
const TELEFONE_IGUAL = "O telefone de apoio precisa ser diferente do número do grupo automático.";

type Erros = Partial<
  Record<"nome" | "descricao" | "limite" | "precriacao" | "porDia" | "apoio", string>
>;

function Campo({
  rotulo,
  htmlFor,
  erro,
  erroId,
  ajuda,
  children,
}: {
  rotulo: ReactNode;
  htmlFor: string;
  erro?: string | undefined;
  erroId: string;
  ajuda?: ReactNode;
  children: ReactNode;
}) {
  return (
    <div className="flex min-w-0 flex-col gap-1.5">
      <label htmlFor={htmlFor} className="text-[13px] font-medium">
        {rotulo}
      </label>
      {children}
      {ajuda && !erro && <span className="text-xs text-subtle">{ajuda}</span>}
      {erro && <MensagemErro id={erroId}>{erro}</MensagemErro>}
    </div>
  );
}

const inteiroEntre = (v: string, min: number, max: number) => {
  const n = Number(v);
  return v.trim() !== "" && Number.isInteger(n) && n >= min && n <= max;
};

export function FormularioRotacao({
  inicial,
  numeros,
  onSalvo,
  onCancelar,
}: {
  /** Edição: o grupo automático lido; criação: undefined. */
  inicial?: Rotacao;
  /** Números do workspace com o status (o principal precisa estar conectado para criar). */
  numeros: (Numero & { status: string })[];
  onSalvo: (id: string) => void;
  onCancelar: () => void;
}) {
  const { active } = useWorkspace();
  const salvar = useSalvarRotacao();
  const ids = {
    nome: useId(),
    numero: useId(),
    descricao: useId(),
    foto: useId(),
    limite: useId(),
    precriacao: useId(),
    porDia: useId(),
    primeiro: useId(),
    erro: useId(),
  };
  const conectados = numeros.filter((n) => n.status === "connected");
  const [nome, setNome] = useState(inicial?.nome ?? "");
  const [numero, setNumero] = useState(inicial?.waAccountId ?? conectados[0]?.id ?? "");
  const [apoio, setApoio] = useState<Apoio>({
    tipo: inicial?.apoioTipo === "telefone" ? "telefone" : "conta",
    contaId: inicial?.apoioAccountId ?? "",
    telefone: "",
  });
  const [descricao, setDescricao] = useState(inicial?.descricao ?? "");
  const [foto, setFoto] = useState<MidiaEnviada | null>(
    inicial?.fotoAssetId
      ? { assetId: inicial.fotoAssetId, nome: "Foto atual", tipo: "image" }
      : null,
  );
  const [enviandoFoto, setEnviandoFoto] = useState(false);
  const [soAdminsEnviam, setSoAdminsEnviam] = useState(inicial?.soAdminsEnviam ?? true);
  const [soAdminsEditam, setSoAdminsEditam] = useState(inicial?.soAdminsEditam ?? true);
  const [limite, setLimite] = useState(String(inicial?.limite ?? LIMITE.padrao));
  const [precriacao, setPrecriacao] = useState(String(inicial?.precriacao ?? PRECRIACAO.padrao));
  const [porDia, setPorDia] = useState(String(inicial?.porDia ?? POR_DIA.padrao));
  const [primeiro, setPrimeiro] = useState("");
  const [tentou, setTentou] = useState(false);
  const [erroServidor, setErroServidor] = useState<string | null>(null);
  const grupos = useGruposDoNumero(inicial ? null : numero || null);

  const principal = numeros.find((n) => n.id === numero);
  const telefoneSalvo = inicial?.apoioTipo === "telefone" ? inicial.apoioFinal : null;

  function validar(): Erros {
    const e: Erros = {};
    if (nome.trim().length < 1 || nome.trim().length > NOME_MAX) e.nome = ERRO_NOME;
    if (descricao.trim().length > DESCRICAO_MAX) e.descricao = ERRO_DESCRICAO;
    if (!inteiroEntre(limite, LIMITE.min, LIMITE.max)) e.limite = ERRO_LIMITE;
    if (!inteiroEntre(precriacao, PRECRIACAO.min, PRECRIACAO.max)) e.precriacao = ERRO_PRECRIACAO;
    if (!inteiroEntre(porDia, POR_DIA.min, POR_DIA.max)) e.porDia = ERRO_POR_DIA;
    if (apoio.tipo === "conta") {
      if (!apoio.contaId || apoio.contaId === numero) e.apoio = ERRO_APOIO_CONTA;
    } else if (apoio.telefone.trim() === "") {
      // Na edição com telefone salvo, vazio mantém o salvo.
      if (!telefoneSalvo) e.apoio = ERRO_APOIO_TELEFONE;
    } else if (!telefoneValido(apoio.telefone)) {
      e.apoio = ERRO_APOIO_TELEFONE;
    } else if (principal?.phone && limparTelefone(apoio.telefone) === `+${principal.phone}`) {
      e.apoio = TELEFONE_IGUAL;
    }
    return e;
  }
  const erros = tentou ? validar() : {};
  const porDiaTexto = inteiroEntre(porDia, POR_DIA.min, POR_DIA.max)
    ? porDia
    : String(POR_DIA.padrao);

  async function enviar() {
    setTentou(true);
    setErroServidor(null);
    if (Object.keys(validar()).length > 0) return;
    const telefone = apoio.tipo === "telefone" ? limparTelefone(apoio.telefone) : "";
    try {
      const id = await salvar.mutateAsync({
        id: inicial?.id ?? null,
        waAccountId: numero,
        apoioAccountId: apoio.tipo === "conta" ? apoio.contaId : null,
        // Telefone vazio na edição (com o salvo) vai nulo junto com a conta: o banco mantém o telefone.
        apoioTelefone: apoio.tipo === "telefone" && telefone ? telefone : null,
        nome: nome.trim(),
        descricao: descricao.trim() ? descricao.trim() : null,
        fotoAssetId: foto?.assetId ?? null,
        soAdminsEnviam,
        soAdminsEditam,
        limite: Number(limite),
        precriacao: Number(precriacao),
        porDia: Number(porDia),
        primeiroGrupoId: inicial ? null : primeiro || null,
      });
      onSalvo(id);
    } catch (err) {
      setErroServidor(err instanceof ApiError ? err.message : messageFor(null));
    }
  }

  const numeroCampo = (
    id: string,
    valor: string,
    onValor: (v: string) => void,
    min: number,
    max: number,
    erro: string | undefined,
  ) => (
    <Input
      id={id}
      type="number"
      inputMode="numeric"
      min={min}
      max={max}
      step={1}
      value={valor}
      onChange={(e) => onValor(e.target.value)}
      aria-invalid={erro ? true : undefined}
      aria-describedby={erro ? `${id}-erro` : undefined}
      className={cn(campo, "font-mono tabular-nums")}
    />
  );

  return (
    <CardWf className="flex flex-col gap-6 rounded-panel p-[clamp(20px,4vw,32px)]">
      <h2 className="text-[17px] font-semibold">
        {inicial ? "Editar grupo automático" : "Novo grupo automático"}
      </h2>

      <div className="grid gap-5 sm:grid-cols-2">
        <Campo
          rotulo="Nome"
          htmlFor={ids.nome}
          erro={erros.nome}
          erroId={`${ids.nome}-erro`}
          ajuda="Os próximos grupos saem como nome 2, nome 3..."
        >
          <Input
            id={ids.nome}
            value={nome}
            maxLength={NOME_MAX}
            onChange={(e) => setNome(e.target.value)}
            aria-invalid={erros.nome ? true : undefined}
            aria-describedby={erros.nome ? `${ids.nome}-erro` : undefined}
            className={campo}
          />
        </Campo>
        <div className="flex min-w-0 flex-col gap-1.5">
          <label htmlFor={ids.numero} className="text-[13px] font-medium">
            Número
          </label>
          {inicial ? (
            <Input
              id={ids.numero}
              readOnly
              value={principal ? nomeNumero(principal) : ""}
              className={cn(campo, "font-mono")}
            />
          ) : (
            <select
              id={ids.numero}
              value={numero}
              onChange={(e) => {
                setNumero(e.target.value);
                setPrimeiro("");
                if (apoio.contaId === e.target.value) setApoio({ ...apoio, contaId: "" });
              }}
              className={cn(campo, "w-full border px-3 text-sm")}
            >
              {conectados.map((n) => (
                <option key={n.id} value={n.id}>
                  {nomeNumero(n)}
                </option>
              ))}
            </select>
          )}
          {inicial && (
            <span className="text-xs text-subtle">O número não muda depois de criado.</span>
          )}
        </div>
      </div>

      <CampoApoio
        numeros={conectados.filter((n) => n.id !== numero)}
        valor={apoio}
        onValor={setApoio}
        erro={erros.apoio ?? null}
        telefoneSalvoFinal={telefoneSalvo}
      />

      <Campo
        rotulo={
          <>
            Descrição{" "}
            <span className="font-mono text-xs font-normal tabular-nums text-subtle">
              {descricao.length}/{DESCRICAO_MAX}
            </span>
          </>
        }
        htmlFor={ids.descricao}
        erro={erros.descricao}
        erroId={`${ids.descricao}-erro`}
      >
        <Textarea
          id={ids.descricao}
          value={descricao}
          onChange={(e) => setDescricao(e.target.value)}
          aria-invalid={erros.descricao ? true : undefined}
          aria-describedby={erros.descricao ? `${ids.descricao}-erro` : undefined}
          className="min-h-[96px] rounded-lg bg-sunken text-sm"
        />
      </Campo>

      <div className="flex min-w-0 flex-col gap-1.5">
        <label htmlFor={ids.foto} className="text-[13px] font-medium">
          Foto
        </label>
        {active && (
          <EnvioMidia
            workspaceId={active.id}
            inputId={ids.foto}
            aceitos="image/png,image/jpeg"
            limite={FOTO_LIMITE}
            conferir={(f) => (mediaKindCampanha(f) === "image" ? "image" : null)}
            midia={foto}
            onMidia={setFoto}
            onEnviando={setEnviandoFoto}
          />
        )}
      </div>

      <div className="flex flex-wrap gap-x-6 gap-y-3">
        <label className="flex cursor-pointer items-center gap-2 text-sm">
          <Checkbox
            checked={soAdminsEnviam}
            onCheckedChange={(v) => setSoAdminsEnviam(v === true)}
          />
          Só admins enviam
        </label>
        <label className="flex cursor-pointer items-center gap-2 text-sm">
          <Checkbox
            checked={soAdminsEditam}
            onCheckedChange={(v) => setSoAdminsEditam(v === true)}
          />
          Só admins editam
        </label>
      </div>

      <div className="grid gap-5 sm:grid-cols-3">
        <Campo
          rotulo="Limite de pessoas por grupo"
          htmlFor={ids.limite}
          erro={erros.limite}
          erroId={`${ids.limite}-erro`}
          ajuda="De 50 a 1.024."
        >
          {numeroCampo(ids.limite, limite, setLimite, LIMITE.min, LIMITE.max, erros.limite)}
        </Campo>
        <Campo
          rotulo="Criar o próximo aos (%)"
          htmlFor={ids.precriacao}
          erro={erros.precriacao}
          erroId={`${ids.precriacao}-erro`}
          ajuda="De 50 a 95% do limite."
        >
          {numeroCampo(
            ids.precriacao,
            precriacao,
            setPrecriacao,
            PRECRIACAO.min,
            PRECRIACAO.max,
            erros.precriacao,
          )}
        </Campo>
        <Campo
          rotulo="Grupos novos por dia"
          htmlFor={ids.porDia}
          erro={erros.porDia}
          erroId={`${ids.porDia}-erro`}
          ajuda="De 1 a 5."
        >
          {numeroCampo(ids.porDia, porDia, setPorDia, POR_DIA.min, POR_DIA.max, erros.porDia)}
        </Campo>
      </div>

      {!inicial && (
        <div className="flex min-w-0 flex-col gap-1.5">
          <label htmlFor={ids.primeiro} className="text-[13px] font-medium">
            1º grupo (opcional)
          </label>
          <select
            id={ids.primeiro}
            value={primeiro}
            disabled={grupos.loading}
            onChange={(e) => setPrimeiro(e.target.value)}
            className={cn(campo, "w-full border px-3 text-sm disabled:opacity-70")}
          >
            <option value="">
              {grupos.loading ? "Carregando grupos…" : "Nenhum: o sistema cria o 1º"}
            </option>
            {grupos.grupos.map((g) => (
              <option key={g.id} value={g.id}>
                {g.subject ?? "Grupo sem nome"}
              </option>
            ))}
          </select>
          {grupos.hasMore && (
            <BotaoSecundario
              type="button"
              className="h-8 self-start px-3 text-[13px]"
              carregando={grupos.loadingMore}
              onClick={grupos.loadMore}
            >
              Carregar mais grupos
            </BotaoSecundario>
          )}
          <span className="text-xs text-subtle">
            Um grupo deste número em que o número é admin.
          </span>
        </div>
      )}

      <ul className="flex flex-col gap-1.5 text-[13px] text-muted-foreground">
        <li>
          O próximo grupo é criado pelo número conectado, no máximo{" "}
          <span className="font-mono tabular-nums">{porDiaTexto}</span> por dia e com 60 min entre
          um e outro, para reduzir o risco de bloqueio.
        </li>
        <li>
          Cada grupo novo leva o nome numerado, a descrição, a foto e as regras deste formulário.
        </li>
      </ul>

      {erroServidor && (
        <MensagemErro id={ids.erro} alerta>
          {erroServidor}
        </MensagemErro>
      )}
      <div className="flex flex-wrap justify-end gap-2">
        <BotaoSecundario type="button" onClick={onCancelar}>
          Cancelar
        </BotaoSecundario>
        <BotaoPrincipal
          type="button"
          carregando={salvar.isPending}
          disabled={enviandoFoto || !numero}
          onClick={() => void enviar()}
        >
          Salvar
        </BotaoPrincipal>
      </div>
    </CardWf>
  );
}
