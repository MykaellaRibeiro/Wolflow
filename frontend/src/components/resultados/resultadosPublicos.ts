// Resultados públicos (B22, B22b, B22d e B22e; Manywolf docs/lovable-prompts/whatsapp-6.md): GET na Edge
// mw-results-link com "Authorization: Bearer <token>", por fetch direto (o supabase.functions.invoke troca o
// Authorization). Fica fora do src/lib/api.ts de propósito, como o descadastro: importar o api.ts cria o cliente
// Supabase, que lê e renova a sessão do WolFlow guardada no navegador; a página pública não pode carregar a sessão do
// app. Só a URL vem da configuração (config.ts). O token não vai para log, query, tela nem armazenamento; sem referrer e
// sem cookies.
// Desde a B22e (Manywolf docs/pendencias-tecnicas.md, "B22e · pendências"), os dois links (o da campanha e o do cliente)
// respondem o mesmo painel, resultado.tipo "relatorio"; o formato antigo da B22 (etapas, grupos_movimento) não vem mais
// e deixa de ser lido. Leitura por lista branca: cada objeto é montado só com as chaves abaixo, e nada fora delas chega
// à tela (nem vendas, nem mensagens, nem chave nova). A estrutura é obrigatória (periodo, grupos, campanhas e, em cada
// bloco, por_dia, enquetes e cliques com links): se faltar, a resposta vira o erro da página, nunca "nada para
// mostrar". Dentro dela, número que não vier vira 0 e texto que não vier vira "" (whatsapp-6, PASSO 1).
// Desde a B32 (email-9.md, PASSO 4), o link da campanha de e-mail responde resultado.tipo "email" (lerEmail), lido pela
// mesma regra; os formatos de grupo não mudam.
import { SUPABASE_ANON_KEY, SUPABASE_URL } from "@/lib/config";

export type DiaMovimento = { dia: string; entradas: number; saidas: number };
export type EnquetePublica = {
  pergunta: string;
  votantes: number;
  opcoes: { opcao: string; votos: number }[];
};
export type CliquesPublicos = {
  total: number;
  links: { link: string; cliques: number }[];
  nota: string | null;
};
export type Bloco = {
  entradas: number;
  saidas: number;
  porDia: DiaMovimento[];
  tempoMedioSegundos: number | null;
  noGrupoHoje: number;
  enquetes: EnquetePublica[];
  cliques: CliquesPublicos;
};
export type GrupoPublico = { nome: string; foto: string | null };
export type CampanhaPublica = { nome: string; grupos: GrupoPublico[] } & Bloco;
export type RelatorioPublico = {
  periodo: { de: string; ate: string };
  venceEm: string;
  grupos: (GrupoPublico & Bloco)[];
  total: Bloco | null;
  campanhas: CampanhaPublica[];
};
/** Os números da campanha de e-mail (B32): os mesmos no detalhe (email_campaign_summary) e na página pública. Taxas em
 *  % com 1 casa, ou null sem denominador. */
export type NumerosEmail = {
  enviados: number;
  entregues: number;
  taxaEntrega: number | null;
  abertos: number;
  taxaAbertura: number | null;
  cliques: number;
  taxaClique: number | null;
  descadastros: number;
  devolucoes: number;
  spam: number;
  links: { link: string; cliques: number }[];
};
export type EmailPublico = NumerosEmail & {
  fuso: string;
  venceEm: string;
  campanha: { nome: string; enviadaEm: string | null };
};
export type RespostaPublica =
  | { tipo: "relatorio"; relatorio: RelatorioPublico }
  | { tipo: "email"; email: EmailPublico }
  | { tipo: "nao_encontrado" }
  | { tipo: "limite" }
  | { tipo: "erro" };

type Obj = Record<string, unknown>;
const obj = (v: unknown): Obj | null =>
  v && typeof v === "object" && !Array.isArray(v) ? (v as Obj) : null;
const texto = (v: unknown) => (typeof v === "string" ? v : "");
const numero = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : 0);
const DIA = /^\d{4}-\d{2}-\d{2}$/;

/** Estrutura que falta: a leitura para e a página mostra o erro. */
class FormatoInvalido extends Error {}
const exigirLista = (v: unknown): Obj[] => {
  if (!Array.isArray(v)) throw new FormatoInvalido();
  return v.map((x) => {
    const o = obj(x);
    if (!o) throw new FormatoInvalido();
    return o;
  });
};
const exigirObj = (v: unknown): Obj => {
  const o = obj(v);
  if (!o) throw new FormatoInvalido();
  return o;
};

/** Só URL https (a assinada do bucket das fotos); qualquer outra coisa vira null e a página mostra a inicial. */
function foto(v: unknown): string | null {
  if (typeof v !== "string") return null;
  try {
    return new URL(v).protocol === "https:" ? v : null;
  } catch {
    return null;
  }
}

function lerBloco(b: Obj): Bloco {
  const cliques = exigirObj(b["cliques"]);
  const tempo = b["tempo_medio_segundos"];
  return {
    entradas: numero(b["entradas"]),
    saidas: numero(b["saidas"]),
    porDia: exigirLista(b["por_dia"]).map((d) => ({
      dia: texto(d["dia"]),
      entradas: numero(d["entradas"]),
      saidas: numero(d["saidas"]),
    })),
    tempoMedioSegundos: typeof tempo === "number" && Number.isFinite(tempo) ? tempo : null,
    noGrupoHoje: numero(b["no_grupo_hoje"]),
    enquetes: exigirLista(b["enquetes"]).map((e) => ({
      pergunta: texto(e["pergunta"]),
      votantes: numero(e["votantes"]),
      opcoes: exigirLista(e["opcoes"]).map((o) => ({
        opcao: texto(o["opcao"]),
        votos: numero(o["votos"]),
      })),
    })),
    cliques: {
      total: numero(cliques["total"]),
      links: exigirLista(cliques["links"]).map((l) => ({
        link: texto(l["link"]),
        cliques: numero(l["cliques"]),
      })),
      nota: typeof cliques["nota"] === "string" && cliques["nota"] ? cliques["nota"] : null,
    },
  };
}

const lerGrupo = (g: Obj): GrupoPublico => ({ nome: texto(g["nome"]), foto: foto(g["foto"]) });

export function lerRelatorio(v: unknown): RelatorioPublico | null {
  const r = obj(v);
  if (!r || r["tipo"] !== "relatorio") return null;
  try {
    const p = exigirObj(r["periodo"]);
    const de = texto(p["de"]);
    const ate = texto(p["ate"]);
    if (!DIA.test(de) || !DIA.test(ate)) throw new FormatoInvalido();
    const total = r["total"];
    return {
      periodo: { de, ate },
      venceEm: texto(r["vence_em"]),
      grupos: exigirLista(r["grupos"]).map((g) => ({ ...lerGrupo(g), ...lerBloco(g) })),
      total: total === null || total === undefined ? null : lerBloco(exigirObj(total)),
      campanhas: exigirLista(r["campanhas"]).map((c) => ({
        nome: texto(c["nome"]),
        grupos: exigirLista(c["grupos"]).map(lerGrupo),
        ...lerBloco(c),
      })),
    };
  } catch (e) {
    if (e instanceof FormatoInvalido) return null;
    throw e;
  }
}

const taxa = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : null);

/** A campanha de e-mail (B32; email-9.md, PASSO 4), pela mesma lista branca: só as chaves abaixo chegam à tela (nada de
 *  assunto, HTML ou contato, nem chave nova). A estrutura (campanha e links) é obrigatória; número que não vier vira 0
 *  e taxa que não vier vira null. */
export function lerEmail(v: unknown): EmailPublico | null {
  const r = obj(v);
  if (!r || r["tipo"] !== "email") return null;
  try {
    const c = exigirObj(r["campanha"]);
    const enviadaEm = c["enviada_em"];
    return {
      fuso: texto(r["fuso"]),
      venceEm: texto(r["vence_em"]),
      campanha: {
        nome: texto(c["nome"]),
        enviadaEm: typeof enviadaEm === "string" && enviadaEm ? enviadaEm : null,
      },
      enviados: numero(r["enviados"]),
      entregues: numero(r["entregues"]),
      taxaEntrega: taxa(r["taxa_entrega"]),
      abertos: numero(r["abertos"]),
      taxaAbertura: taxa(r["taxa_abertura"]),
      cliques: numero(r["cliques"]),
      taxaClique: taxa(r["taxa_clique"]),
      descadastros: numero(r["descadastros"]),
      devolucoes: numero(r["devolucoes"]),
      spam: numero(r["spam"]),
      links: exigirLista(r["links"]).map((l) => ({
        link: texto(l["link"]),
        cliques: numero(l["cliques"]),
      })),
    };
  } catch (e) {
    if (e instanceof FormatoInvalido) return null;
    throw e;
  }
}

/** `signal` cancela a leitura (outro link colado na mesma aba): quem chama não usa a resposta cancelada. */
export async function abrirResultados(
  token: string,
  signal?: AbortSignal,
): Promise<RespostaPublica> {
  let res: Response;
  try {
    res = await fetch(`${SUPABASE_URL}/functions/v1/mw-results-link`, {
      method: "GET",
      headers: { Authorization: `Bearer ${token}` },
      credentials: "omit",
      cache: "no-store",
      referrerPolicy: "no-referrer",
      ...(signal ? { signal } : {}),
    });
  } catch {
    return { tipo: "erro" };
  }
  return lerResposta(res);
}

async function lerResposta(res: Response): Promise<RespostaPublica> {
  if (res.status === 404) return { tipo: "nao_encontrado" };
  if (res.status === 429) return { tipo: "limite" };
  if (res.status !== 200) return { tipo: "erro" };
  const corpo = obj(await res.json().catch(() => null));
  const relatorio = lerRelatorio(corpo?.["resultado"]);
  if (relatorio) return { tipo: "relatorio", relatorio };
  const email = lerEmail(corpo?.["resultado"]);
  return email ? { tipo: "email", email } : { tipo: "erro" };
}

/** B42 (Manywolf docs/recados-front.md:1041-1061): o link /r/<loja>/<nome>#<código>. O código (do #, que não vai ao
 *  servidor pela barra de endereço) segue só no corpo do POST, sem login; as respostas são as do GET. */
export async function abrirResultadosPorCodigo(
  link: { loja: string; nome: string; codigo: string },
  signal?: AbortSignal,
): Promise<RespostaPublica> {
  let res: Response;
  try {
    res = await fetch(`${SUPABASE_URL}/functions/v1/mw-results-link`, {
      method: "POST",
      headers: { "content-type": "application/json", apikey: SUPABASE_ANON_KEY },
      body: JSON.stringify({ loja: link.loja, nome: link.nome, codigo: link.codigo }),
      credentials: "omit",
      cache: "no-store",
      referrerPolicy: "no-referrer",
      ...(signal ? { signal } : {}),
    });
  } catch {
    return { tipo: "erro" };
  }
  return lerResposta(res);
}
