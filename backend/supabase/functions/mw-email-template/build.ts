// Montagem do modelo de e-mail (B5.3c; extraída do handler na B4 para a mw-email-figma usar o mesmo caminho, decisão
// da dona de 23/10): source → HTML saneado, parte texto, variáveis e avisos, com o orçamento de tempo (B5.3e4 e
// B5.3e5) valendo em todas as etapas. Sem Request nem Response: a recusa volta como { refusal } com o corpo da resposta
// 422 (o texto, ou a variável com linha e coluna); o resto é defeito e sobe.
import { compileMjml, hasInclude, MAX_MJML_BYTES, type MjmlWarning } from "./mjml.ts";
import {
  type Budget,
  BudgetError,
  CssDepthError,
  CssErrorsError,
  externalImages,
  NestingError,
  sanitizeEmail,
  spend,
  StyleAttrsError,
  StylesError,
  toPlainText,
  workBudget,
} from "./sanitize.ts";
import { missingCustom, scanHtml, scanSource, type Tick, type VarError } from "./variables.ts";

export type CustomField = { id: string; key: string; field_type: string };
// B15: removed = o que o saneador tirou (agrupado pelo item e pelo motivo, com a contagem); image_skipped = imagem do
// HTML pronto que não foi trazida para as imagens do workspace (ficou de fora do modelo)
export type Warning =
  | MjmlWarning
  | { type: "gmail_clip"; bytes: number }
  | { type: "image_external"; url: string }
  | { type: "removed"; item: string; count: number; motivo: string }
  | { type: "image_skipped"; src: string; motivo: string }
  // B34: imagem trazida acima de 1 MB (até 5 MB) e modelo sem nenhum link https (no save)
  | { type: "image_heavy"; src: string; kb: number; motivo: string }
  | { type: "no_links"; motivo: string }
  // B35: a cor de fundo de fora da peça saiu no save (outer-bg.ts)
  | { type: "outer_bg_removed"; motivo: string };
export type Built = {
  html: string;
  text: string;
  variables: string[];
  fields: CustomField[];
  warnings: Warning[];
};
export type Refusal = { refusal: { error: string } | VarError };
export type BuildDeps = {
  // URL pública do bucket com a barra final
  assetBase: string;
  // relógio do orçamento de tempo (o teste injeta); padrão performance.now
  workNow?: () => number;
  // campos personalizados do workspace com as chaves pedidas (já filtrados pelo workspace)
  customFields(keys: string[]): Promise<CustomField[]>;
};

// B5.3e5: o HTML que o MJML gera (até ~10 vezes o MJML de até 50 KB) segue com 1 MB
export const MAX_HTML_BYTES = 1_048_576;
// o Gmail corta a mensagem acima de 102 KB
export const GMAIL_CLIP_BYTES = 104_448;
export const BUILD_MSG = {
  // B5.3e5: só o HTML gerado pelo MJML (modelo em blocos); o banco recusa com o mesmo texto acima de 1 MB
  htmlTooLarge: "O modelo pode ter até 1 MB.",
  mjmlTooLarge: "O modelo em blocos pode ter até 50 KB.",
  include: "O modelo não pode usar mj-include. Cole o conteúdo no próprio modelo.",
  compile: "Não foi possível compilar o modelo. Confira o MJML.",
  nesting: "O HTML tem elementos aninhados demais.",
  styles: "O modelo tem blocos de estilo demais.",
  cssErrors: "O CSS do modelo tem erros demais.",
  styleAttrs: "O modelo tem estilos demais.",
  cssDepth: "O CSS do modelo tem níveis demais.",
  complex: "O modelo é complexo demais para processar. Simplifique e tente de novo.",
};

const byteLength = (s: string) => new TextEncoder().encode(s).byteLength;
const refused = (error: string): Refusal => ({ refusal: { error } });

// B15: no máximo MAX_REMOVED avisos de retirada, na ordem em que apareceram; o resto entra num último, "outros"
export const MAX_REMOVED = 50;
function removedCollector() {
  const seen = new Map<string, { item: string; motivo: string; count: number }>();
  return {
    add: (item: string, motivo: string) => {
      const key = `${item}\u0000${motivo}`;
      const got = seen.get(key);
      if (got) got.count++;
      else seen.set(key, { item, motivo, count: 1 });
    },
    warnings: (): Warning[] => {
      const all = [...seen.values()];
      const head = all.slice(0, MAX_REMOVED).map((r) => ({ type: "removed" as const, ...r }));
      const rest = all.slice(MAX_REMOVED).reduce((n, r) => n + r.count, 0);
      return rest > 0 ? [...head, { type: "removed", item: "outros", count: rest, motivo: "Outras retiradas." }] : head;
    },
  };
}

// as recusas do build por teto ou pelo orçamento de tempo, com o texto para o usuário; o resto é defeito
function refusal(err: unknown): string | null {
  // B5.3e3: aninhamento, quantidade de <style>, erros de CSS e atributos style acima do teto
  if (err instanceof NestingError) return BUILD_MSG.nesting;
  if (err instanceof StylesError) return BUILD_MSG.styles;
  if (err instanceof CssErrorsError) return BUILD_MSG.cssErrors;
  if (err instanceof StyleAttrsError) return BUILD_MSG.styleAttrs;
  // B5.3e4: CSS aninhado acima de 64 níveis (ou pilha estourada no css-tree) e orçamento de tempo esgotado
  if (err instanceof CssDepthError) return BUILD_MSG.cssDepth;
  if (err instanceof BudgetError) return BUILD_MSG.complex;
  return null;
}

// source → HTML saneado, parte texto, variáveis e avisos. B5.3e4: o orçamento de tempo começa aqui, antes do MJML.
// B5.3e5 (Codex do d12e2b5, SECURITY): ele vale em todas as etapas, antes, durante e depois do saneador
export async function buildTemplate(deps: BuildDeps, kind: string, source: string): Promise<Built | Refusal> {
  const budget = workBudget(deps.workNow);
  try {
    return await buildWithin(deps, kind, source, budget);
  } catch (err) {
    const text = refusal(err);
    if (text) return refused(text);
    throw err;
  }
}

async function buildWithin(deps: BuildDeps, kind: string, source: string, budget: Budget): Promise<Built | Refusal> {
  const tick = () => spend(budget);
  const warnings: Warning[] = [];
  let html = source;
  if (kind === "blocks") {
    if (byteLength(source) > MAX_MJML_BYTES) return refused(BUILD_MSG.mjmlTooLarge);
    if (hasInclude(source)) return refused(BUILD_MSG.include);
    const compiled = compileMjml(source);
    if (!compiled.ok) return refused(BUILD_MSG.compile);
    html = compiled.html;
    warnings.push(...compiled.warnings);
    tick();
  }
  const scanned = scanSource(source, tick);
  if (!scanned.ok) return { refusal: scanned.err };
  // antes do saneador: o HTML que o MJML gera (o source já foi limitado a 256 KB) acima de 1 MB não é saneado
  if (byteLength(html) > MAX_HTML_BYTES) return refused(BUILD_MSG.htmlTooLarge);
  // B15: os avisos de retirada só no HTML pronto; no modelo em blocos, o que sai é padrão do MJML (fonte, cursor do
  // botão), não do conteúdo, e a resposta continua como antes
  const removed = removedCollector();
  const clean = sanitizeEmail(html, deps.assetBase, budget, removed.add);
  if (kind === "html") warnings.push(...removed.warnings());
  tick();
  return await finishTemplate(deps, clean, source, warnings, null, tick);
}

// conferência do HTML saneado (contexto das variáveis e campos do workspace), parte texto e avisos; tick: o orçamento
// do build (a prévia de um modelo salvo não tem)
export async function finishTemplate(
  deps: BuildDeps,
  html: string,
  source: string,
  warnings: Warning[],
  text: string | null,
  tick: Tick = () => {},
): Promise<Built | Refusal> {
  const inHtml = scanHtml(html, source, tick);
  if (!inHtml.ok) return { refusal: inHtml.err };
  const inSource = scanSource(source, tick);
  const keys = [...new Set([...inHtml.customKeys, ...(inSource.ok ? inSource.customKeys : [])])];
  const fields = keys.length ? await deps.customFields(keys) : [];
  const missing = missingCustom(source, keys, new Set(fields.map((f) => f.key)), tick);
  if (missing) return { refusal: missing };

  const bytes = byteLength(html);
  if (bytes > GMAIL_CLIP_BYTES) warnings.push({ type: "gmail_clip", bytes });
  for (const url of externalImages(html, deps.assetBase)) warnings.push({ type: "image_external", url });
  tick();
  // B5.3e6 (Codex do 6558c45, BUG): o orçamento é conferido de novo depois da parte texto; sem isso, uma conversão que
  // passasse do orçamento ainda gravava o modelo. As etapas síncronas não são interrompidas por dentro: o orçamento é
  // conferido entre elas (com o source até 256 KB, a maior etapa medida fica abaixo dele)
  const plain = text ?? toPlainText(html);
  tick();
  return { html, text: plain, variables: inHtml.variables, fields, warnings };
}

// tipo pelos bytes iniciais; o Content-Type do pedido não vale
export function sniffImage(bytes: Uint8Array): "image/png" | "image/jpeg" | "image/gif" | null {
  const starts = (sig: number[]) => sig.every((b, i) => bytes[i] === b);
  if (starts([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) return "image/png";
  if (starts([0xff, 0xd8, 0xff])) return "image/jpeg";
  if (starts([0x47, 0x49, 0x46, 0x38]) && (bytes[4] === 0x37 || bytes[4] === 0x39) && bytes[5] === 0x61) {
    return "image/gif";
  }
  return null;
}
