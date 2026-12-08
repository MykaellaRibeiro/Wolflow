// B26b: diagnóstico da conversão de um frame do Figma (puro, sem rede): quantos textos, botões e imagens o MJML tem, o
// que caiu em imagem (fallback) com o motivo, e quantos textos visíveis do frame ficaram editáveis (não estão dentro de
// uma camada que virou imagem). Usado pelos testes das fixtures reais (C:/mw-previa/b26) e pela prova.
import { convertFrame, type FigmaNode } from "./convert.ts";

export type Diagnostico = {
  ok: boolean;
  reason?: string;
  textos: number;
  botoes: number;
  imagens: number;
  divisores: number;
  fallback: { nome: string; motivo: string; tipo: string; filhos: string }[];
  textosVisiveis: number;
  textosEditaveis: number;
  editaveisPct: number;
};

const visible = (n: FigmaNode) => n.visible !== false;

function index(n: FigmaNode, map: Map<string, FigmaNode>) {
  map.set(n.id, n);
  for (const c of n.children ?? []) index(c, map);
}

// os textos visíveis (com caracteres) debaixo de um nó visível
function texts(n: FigmaNode, out: FigmaNode[] = []): FigmaNode[] {
  if (!visible(n)) return out;
  if (n.type === "TEXT" && (n.characters ?? "").trim() !== "") out.push(n);
  for (const c of n.children ?? []) texts(c, out);
  return out;
}

export function diagnosticar(root: FigmaNode): Diagnostico {
  const conv = convertFrame(root);
  const all = texts(root);
  if (!conv.ok) {
    return { ok: false, reason: conv.reason, textos: 0, botoes: 0, imagens: 0, divisores: 0, fallback: [],
      textosVisiveis: all.length, textosEditaveis: 0, editaveisPct: 0 };
  }
  const map = new Map<string, FigmaNode>();
  index(root, map);
  const count = (tag: string) => (conv.mjml.match(new RegExp(`<${tag}\\b`, "g")) ?? []).length;
  // textos dentro de uma camada que virou imagem não são editáveis
  const lost = new Set<string>();
  for (const f of conv.fallback) {
    const n = map.get(f.id);
    if (n) for (const t of texts(n)) lost.add(t.id);
  }
  const editaveis = all.filter((t) => !lost.has(t.id)).length;
  return {
    ok: true,
    textos: count("mj-text"),
    botoes: count("mj-button"),
    imagens: conv.images.length,
    divisores: count("mj-divider"),
    fallback: conv.fallback.map((f) => {
      const n = map.get(f.id);
      const kidTypes = [...new Set((n?.children ?? []).filter(visible).map((k) => k.type))].join("/");
      return { nome: f.nome, motivo: f.motivo, tipo: n?.type ?? "?", filhos: kidTypes };
    }),
    textosVisiveis: all.length,
    textosEditaveis: editaveis,
    editaveisPct: all.length ? Math.round((editaveis / all.length) * 100) : 100,
  };
}

if (import.meta.main) {
  for (const file of Deno.args) {
    const d = diagnosticar(JSON.parse(await Deno.readTextFile(file)) as FigmaNode);
    console.log(`\n== ${file.split(/[\\/]/).pop()}`);
    console.log(`   ${d.textos} textos, ${d.botoes} botões, ${d.imagens} imagens (${d.fallback.length} fallback), ` +
      `${d.divisores} divisores; textos visíveis editáveis: ${d.textosEditaveis} de ${d.textosVisiveis} (${d.editaveisPct}%)`);
    for (const f of d.fallback) console.log(`   - ${f.motivo}: ${f.tipo} "${f.nome.slice(0, 40)}" (filhos: ${f.filhos || "nenhum"})`);
  }
}
