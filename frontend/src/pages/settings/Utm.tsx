// Configurações › UTM automática (B16 + B16b, Manywolf docs/recados-front.md:341-350; utm-1.md:43-50): o padrão do
// workspace por canal (utm_source e utm_medium) e o interruptor geral, com a prévia de cada canal (utm_preview, p_id
// nulo, link de exemplo, sem utm_id). Todo papel lê; só o admin salva, e só o que mudou (utm_settings_set).
import { useId, useState } from "react";
import { Instagram, Mail, MessageCircle, type LucideIcon } from "lucide-react";

import { Input } from "@/components/ui/input";
import { Switch } from "@/components/ui/switch";
import { PreviaLink } from "@/components/utm/PreviaLink";
import {
  ERRO_VALOR,
  LINK_EXEMPLO,
  NOTA_INSTAGRAM,
  REGRAS,
  VALOR_UTM,
} from "@/components/utm/regras";
import {
  Aviso,
  BotaoPrincipal,
  CabecalhoPagina,
  CardWf,
  Destaque,
  Esqueleto,
  EstadoErro,
  MensagemErro,
  SemPermissao,
  campo,
} from "@/components/wolflow/base";
import { cn } from "@/components/wolflow/cn";
import {
  usePodeMudarPadraoUtm,
  usePreviaUtm,
  useSalvarUtmSettings,
  useUtmSettings,
} from "@/hooks/useUtm";
import { ApiError, CANAIS_UTM, messageFor, type CanalUtm, type UtmSettings } from "@/lib/api";

const CANAL: Record<CanalUtm, { nome: string; icone: LucideIcon }> = {
  whatsapp: { nome: "WhatsApp", icone: MessageCircle },
  email: { nome: "E-mail", icone: Mail },
  instagram: { nome: "Instagram", icone: Instagram },
};
const SALVAR_FALHOU = "Não foi possível concluir agora. Tente de novo em instantes.";

/** Só o que mudou em relação ao salvo. */
function mudancas(salvo: UtmSettings, tela: UtmSettings): Partial<UtmSettings> {
  const m: Partial<UtmSettings> = {};
  if (tela.enabled !== salvo.enabled) m.enabled = tela.enabled;
  for (const c of CANAIS_UTM) {
    const a = salvo[c];
    const b = tela[c];
    if (a.source !== b.source || a.medium !== b.medium) {
      m[c] = { source: b.source.trim(), medium: b.medium.trim() };
    }
  }
  return m;
}

export function UtmPage() {
  const settings = useUtmSettings();
  const pode = usePodeMudarPadraoUtm();
  // Fica aqui: o formulário remonta com o que voltou do banco, e o aviso de salvo continua.
  const [salvou, setSalvou] = useState(false);

  let corpo;
  if (settings.isPending) {
    corpo = (
      <div className="flex flex-col gap-4" role="status" aria-label="Carregando a UTM automática">
        <Esqueleto className="h-[72px] rounded-card" />
        <Esqueleto className="h-[180px] rounded-card" />
        <Esqueleto className="h-[180px] rounded-card" />
      </div>
    );
  } else if (settings.error instanceof ApiError && settings.error.code === "42501") {
    corpo = <SemPermissao texto={settings.error.message} />;
  } else if (settings.error) {
    corpo = (
      <EstadoErro
        texto={settings.error instanceof ApiError ? settings.error.message : messageFor(null)}
        onTentar={() => void settings.refetch()}
      />
    );
  } else {
    // A chave remonta o formulário com o que voltou do banco depois de salvar.
    corpo = (
      <Formulario
        key={JSON.stringify(settings.data)}
        salvo={settings.data}
        pode={pode}
        salvou={salvou}
        onSalvou={setSalvou}
      />
    );
  }

  return (
    <div className="mx-auto flex w-full max-w-[920px] flex-col gap-6">
      <CabecalhoPagina
        rotulo="Configurações"
        titulo={
          <>
            UTM <Destaque>automática</Destaque>
          </>
        }
        apoio="Os links dos disparos do WhatsApp e das campanhas de e-mail saem com UTM, para você saber de onde veio cada visita."
      />
      {corpo}
    </div>
  );
}

function Formulario({
  salvo,
  pode,
  salvou,
  onSalvou,
}: {
  salvo: UtmSettings;
  pode: boolean;
  salvou: boolean;
  onSalvou: (v: boolean) => void;
}) {
  const ids = { ligada: useId() };
  const [tela, setTela] = useState<UtmSettings>(salvo);
  const [tentou, setTentou] = useState(false);
  const salvar = useSalvarUtmSettings();
  const m = mudancas(salvo, tela);
  const mudou = Object.keys(m).length > 0;
  const invalidos = CANAIS_UTM.flatMap((c) =>
    (["source", "medium"] as const)
      .filter((k) => !VALOR_UTM.test(tela[c][k].trim()))
      .map((k) => `${c}.${k}`),
  );

  function enviar() {
    setTentou(true);
    onSalvou(false);
    if (!mudou || invalidos.length > 0 || salvar.isPending) return;
    salvar.mutate(m, { onSuccess: () => onSalvou(true) });
  }

  return (
    <form
      noValidate
      className="flex flex-col gap-5"
      onSubmit={(e) => {
        e.preventDefault();
        enviar();
      }}
    >
      {salvou && (
        <Aviso tom="sucesso" role="status">
          <span>UTM automática salva. As prévias já mostram o padrão novo.</span>
        </Aviso>
      )}
      <CardWf className="flex items-start gap-3 p-5">
        <Switch
          id={ids.ligada}
          checked={tela.enabled}
          disabled={!pode}
          onCheckedChange={(v) => setTela((t) => ({ ...t, enabled: v }))}
        />
        <div className="flex flex-col gap-1">
          <label htmlFor={ids.ligada} className="text-sm font-medium">
            UTM automática nos links
          </label>
          <span className="text-[13px] text-muted-foreground">
            {tela.enabled
              ? "Os links novos saem com utm_source, utm_medium, utm_campaign, utm_content e utm_id."
              : "Desligada: os links saem como estão na mensagem."}
          </span>
        </div>
      </CardWf>

      {CANAIS_UTM.map((c) => (
        <CartaoCanal
          key={c}
          canal={c}
          valor={tela[c]}
          onValor={(v) => setTela((t) => ({ ...t, [c]: v }))}
          leitura={!pode}
          tentou={tentou}
          versao={JSON.stringify(salvo[c]) + String(salvo.enabled)}
        />
      ))}

      <section aria-labelledby="utm-regras" className="flex flex-col gap-2">
        <h2 id="utm-regras" className="text-[15px] font-semibold">
          Como a UTM entra nos links
        </h2>
        <ul className="flex list-disc flex-col gap-1 pl-5 text-[13px] text-muted-foreground">
          {REGRAS.map((r) => (
            <li key={r}>{r}</li>
          ))}
        </ul>
      </section>

      {salvar.error && (
        <MensagemErro alerta>
          {salvar.error instanceof ApiError ? salvar.error.message : SALVAR_FALHOU}
        </MensagemErro>
      )}
      {pode ? (
        <div className="flex justify-end">
          <BotaoPrincipal
            type="submit"
            carregando={salvar.isPending}
            textoCarregando="Salvando"
            disabled={!mudou}
          >
            Salvar
          </BotaoPrincipal>
        </div>
      ) : (
        <p className="text-[13px] text-subtle">Só o admin do workspace muda a UTM automática.</p>
      )}
    </form>
  );
}

function CartaoCanal({
  canal,
  valor,
  onValor,
  leitura,
  tentou,
  versao,
}: {
  canal: CanalUtm;
  valor: { source: string; medium: string };
  onValor: (v: { source: string; medium: string }) => void;
  leitura: boolean;
  tentou: boolean;
  versao: string;
}) {
  const id = useId();
  const { nome, icone: Icone } = CANAL[canal];
  const previa = usePreviaUtm(canal, null, LINK_EXEMPLO, versao);
  return (
    <CardWf className="flex flex-col gap-4 p-5">
      <section aria-labelledby={`${id}-titulo`} className="flex flex-col gap-4">
        <h2 id={`${id}-titulo`} className="flex items-center gap-2 text-[15px] font-semibold">
          <Icone className="size-4 text-muted-foreground" strokeWidth={1.6} aria-hidden />
          {nome}
        </h2>
        <div className="grid gap-5 md:grid-cols-[minmax(0,1fr)_minmax(0,1.2fr)]">
          <div className="flex flex-col gap-3">
            {(["source", "medium"] as const).map((k) => {
              const v = valor[k];
              const erro =
                !VALOR_UTM.test(v.trim()) && (tentou || v.length > 0) ? ERRO_VALOR : null;
              return (
                <div key={k} className="flex flex-col gap-1.5">
                  <label htmlFor={`${id}-${k}`} className="font-mono text-xs text-muted-foreground">
                    utm_{k}
                  </label>
                  <Input
                    id={`${id}-${k}`}
                    value={v}
                    readOnly={leitura}
                    onChange={(e) => onValor({ ...valor, [k]: e.target.value })}
                    aria-invalid={erro ? true : undefined}
                    aria-describedby={erro ? `${id}-${k}-erro` : undefined}
                    className={cn(campo, "h-10 font-mono text-sm")}
                  />
                  {erro && <MensagemErro id={`${id}-${k}-erro`}>{erro}</MensagemErro>}
                </div>
              );
            })}
          </div>
          <PreviaLink
            link={previa.data}
            carregando={previa.isPending}
            erro={previa.error}
            nota={canal === "instagram" ? NOTA_INSTAGRAM : undefined}
          />
        </div>
      </section>
    </CardWf>
  );
}
