// Variáveis do modelo de e-mail (desenho §2.4; nomes da regex da migration 20261018120000:38): {{nome}} ou
// {{nome|"texto padrão"}}, sem espaço dentro das chaves; nomes first_name, name, email e custom.<chave>; texto padrão
// até 100 caracteres, sem chaves, aspas, < nem >. Em atributo o HTML saneado traz &quot; no lugar das aspas: os dois
// delimitadores valem. Três conferências: (1) gramática e nomes no source, com linha e coluna; (2) custom.<chave> que
// não existe no workspace; (3) no HTML saneado, só em texto e em alt/title (nunca em link, imagem, style, <style> ou
// comentário). A troca roda depois do saneador, com o valor escapado no HTML; o texto padrão entra como está no HTML.
// Também usado pelo envio da B5.4 (decisão D5 da B5.3c: fica aqui até lá).

export const NAMES = ["first_name", "name", "email"];
const MAX_FALLBACK = 100;
const MAX_KEY = 64;
// nome geral (para separar "inválida" de "desconhecida") e texto padrão entre " ou &quot;
const GENERAL =
  /\{\{([a-z_][a-z0-9_]*(?:\.[^\s{}|"&<>]{1,64})?)(?:\|(?:"([^{}"<>\r\n]*)"|&quot;((?:(?!&quot;)[^{}"<>\r\n])*)&quot;))?\}\}/y;
const ANY = new RegExp(GENERAL.source, "g");
const TEXT_ANY = /\{\{([a-z_][a-z0-9_]*(?:\.[^\s{}|"&<>]{1,64})?)(?:\|"([^{}"<>\r\n]*)")?\}\}/g;
// marcas do Outlook (transparentes), comentário, <style> e tag; o resto é texto
const TOKENS =
  /<!--\[if [^\]]*\]><!-->|<!--<!\[endif\]-->|<!--\[if [^\]]*\]>|<!\[endif\]-->|<!--[\s\S]*?-->|<style\b[^>]*>[\s\S]*?<\/style\s*>|<[^>]*>/gi;
const TEXT_ATTRS = new Set(["alt", "title"]);

export type VarError = { error: string; line: number | null; column: number | null };
export type ScanResult = { ok: true; variables: string[]; customKeys: string[] } | { ok: false; err: VarError };
export type FieldValue = { type: string; value: unknown };
export type Contact = {
  first_name: string | null;
  name: string | null;
  email: string | null;
  custom: Record<string, FieldValue>;
};

export const MSG = {
  invalid: (raw: string) => `Variável inválida: ${raw}.`,
  unknown: (raw: string) => `Variável desconhecida: ${raw}. Use first_name, name, email ou custom.<chave>.`,
  fallback: (raw: string) => `O texto padrão da variável pode ter até 100 caracteres: ${raw}.`,
  custom: (name: string) => `Campo personalizado não encontrado: ${name}.`,
  context: (raw: string) => `Variável não pode ficar em link, imagem ou estilo: ${raw}.`,
};

const decode = (s: string) =>
  s.replaceAll("&quot;", '"').replaceAll("&#39;", "'").replaceAll("&lt;", "<").replaceAll("&gt;", ">")
    .replaceAll("&amp;", "&");
const isKnown = (name: string) =>
  NAMES.includes(name) || (name.startsWith("custom.") && name.length - 7 >= 1 && name.length - 7 <= MAX_KEY);

// B5.3e5 (Codex do d12e2b5, SECURITY): a posição recalculava o prefixo inteiro a cada variável (quadrático: 64.000
// variáveis em 512 KB levavam ~12 s). Agora o índice de linhas é montado uma vez por texto e a posição sai por busca
// binária
function lineIndex(text: string): (index: number) => { line: number; column: number } {
  const starts = [0];
  for (let i = text.indexOf("\n"); i >= 0; i = text.indexOf("\n", i + 1)) starts.push(i + 1);
  return (index) => {
    let lo = 0;
    let hi = starts.length - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= index) lo = mid;
      else hi = mid - 1;
    }
    return { line: lo + 1, column: index - starts[lo] + 1 };
  };
}

// tick: conferência do orçamento de tempo de quem chama (o build), chamada dentro dos laços; lança para abortar
export type Tick = () => void;
const noTick: Tick = () => {};

// trecho para a mensagem: do {{ até o }} (ou 40 caracteres), numa linha só
function snippet(text: string, index: number): string {
  const end = text.indexOf("}}", index);
  const cut = end >= 0 && end - index <= 120 ? end + 2 : index + 40;
  return text.slice(index, cut).split(/\r?\n/)[0];
}

// (1) e (2) no source: todo {{ abre uma variável válida de nome conhecido; customKeys para o (2), sem repetir
export function scanSource(source: string, tick: Tick = noTick): ScanResult {
  const variables = new Set<string>();
  const customKeys = new Set<string>();
  for (let i = source.indexOf("{{"); i >= 0; i = source.indexOf("{{", i + 2)) {
    tick();
    GENERAL.lastIndex = i;
    const m = GENERAL.exec(source);
    // a posição só é calculada no erro (uma vez)
    const at = () => lineIndex(source)(i);
    if (!m) return { ok: false, err: { error: MSG.invalid(snippet(source, i)), ...at() } };
    if (!isKnown(m[1])) return { ok: false, err: { error: MSG.unknown(m[0]), ...at() } };
    if (decode(m[2] ?? m[3] ?? "").length > MAX_FALLBACK) return { ok: false, err: { error: MSG.fallback(m[0]), ...at() } };
    variables.add(m[1]);
    if (m[1].startsWith("custom.")) customKeys.add(m[1].slice(7));
  }
  return { ok: true, variables: [...variables], customKeys: [...customKeys] };
}

// (2) custom.<chave> fora do workspace, na 1ª ocorrência do source
export function missingCustom(source: string, used: string[], existing: Set<string>, tick: Tick = noTick): VarError | null {
  const key = used.find((k) => !existing.has(k));
  if (key === undefined) return null;
  const name = `custom.${key}`;
  return { error: MSG.custom(name), ...locate(source, name, false, tick) };
}

// posição no source da variável recusada no HTML; preferTag: a 1ª dentro de uma tag. B5.3e5: o último "<" e o último
// ">" antes de cada ocorrência saem de uma varredura só, para a frente (o lastIndexOf por ocorrência era quadrático)
function locate(
  source: string,
  name: string,
  preferTag: boolean,
  tick: Tick,
): { line: number | null; column: number | null } {
  let first = -1;
  let scanned = 0;
  let lastLt = -1;
  let lastGt = -1;
  for (let i = source.indexOf(`{{${name}`); i >= 0; i = source.indexOf(`{{${name}`, i + 2)) {
    tick();
    if (first < 0) first = i;
    if (!preferTag) return lineIndex(source)(i);
    for (; scanned < i; scanned++) {
      const c = source.charCodeAt(scanned);
      if (c === 0x3c) lastLt = scanned;
      else if (c === 0x3e) lastGt = scanned;
    }
    if (lastLt > lastGt) return lineIndex(source)(i);
  }
  return first < 0 ? { line: null, column: null } : lineIndex(source)(first);
}

// (3) no HTML saneado: contexto de cada {{; variables é a lista gravada (sem repetir, na ordem)
export function scanHtml(html: string, source: string, tick: Tick = noTick): ScanResult {
  const variables = new Set<string>();
  const customKeys = new Set<string>();
  const accept = (text: string, i: number, preferTag: boolean): VarError | null => {
    GENERAL.lastIndex = i;
    const m = GENERAL.exec(text);
    if (!m || !isKnown(m[1]) || decode(m[2] ?? m[3] ?? "").length > MAX_FALLBACK) {
      const raw = decode(snippet(text, i));
      const name = /^\{\{([^|}]*)/.exec(raw)?.[1] ?? "";
      return { error: MSG.invalid(raw), ...locate(source, name, preferTag, tick) };
    }
    variables.add(m[1]);
    if (m[1].startsWith("custom.")) customKeys.add(m[1].slice(7));
    return null;
  };
  const refuse = (text: string, i: number, preferTag: boolean): VarError => {
    const raw = decode(snippet(text, i));
    return { error: MSG.context(raw), ...locate(source, /^\{\{([^|}]*)/.exec(raw)?.[1] ?? "", preferTag, tick) };
  };
  const inText = (text: string): VarError | null => {
    for (let i = text.indexOf("{{"); i >= 0; i = text.indexOf("{{", i + 2)) {
      tick();
      const err = accept(text, i, false);
      if (err) return err;
    }
    return null;
  };

  let last = 0;
  for (const t of html.matchAll(TOKENS)) {
    tick();
    const err = inText(html.slice(last, t.index));
    if (err) return { ok: false, err };
    last = t.index + t[0].length;
    const token = t[0];
    if (!token.includes("{{")) continue;
    if (!token.startsWith("<") || token.startsWith("<!") || /^<style\b/i.test(token)) {
      return { ok: false, err: refuse(token, token.indexOf("{{"), false) };
    }
    // tag: só dentro do valor de alt ou title
    const allowed: [number, number][] = [];
    for (const a of token.matchAll(/\s([^\s="'<>\/]+)="([^"]*)"/g)) {
      if (TEXT_ATTRS.has(a[1].toLowerCase())) {
        const start = a.index + a[0].length - a[2].length - 1;
        allowed.push([start, start + a[2].length]);
      }
    }
    // B5.3e5: o recorte do token até o fim do atributo é feito uma vez por atributo (por variável era quadrático)
    const cut = new Map<number, string>();
    for (let i = token.indexOf("{{"); i >= 0; i = token.indexOf("{{", i + 2)) {
      tick();
      const range = allowed.find(([s, e]) => i >= s && i < e);
      if (!range) return { ok: false, err: refuse(token, i, true) };
      if (!cut.has(range[1])) cut.set(range[1], token.slice(0, range[1]));
      const err = accept(cut.get(range[1])!, i, true);
      if (err) return { ok: false, err };
    }
  }
  const err = inText(html.slice(last));
  if (err) return { ok: false, err };
  return { ok: true, variables: [...variables], customKeys: [...customKeys] };
}

// 1234.5 → "1.234,5" sem depender do ICU do runtime; notação exponencial fica como está
function formatNumber(n: number): string {
  const s = String(n);
  if (!/^-?\d+(\.\d+)?$/.test(s)) return s;
  const [int, dec] = s.replace("-", "").split(".");
  const grouped = int.replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  return `${n < 0 ? "-" : ""}${grouped}${dec ? `,${dec}` : ""}`;
}

function formatField(field: FieldValue | undefined): string {
  const v = field?.value;
  if (v === null || v === undefined) return "";
  if (field?.type === "number" && typeof v === "number") return formatNumber(v);
  if (field?.type === "boolean" && typeof v === "boolean") return v ? "sim" : "não";
  if (field?.type === "date" && typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v)) {
    const [y, m, d] = v.split("-");
    return `${d}/${m}/${y}`;
  }
  return typeof v === "string" ? v : String(v);
}

// valor da variável para o contato (sem contato: vazio, e vale o texto padrão)
export function valueOf(name: string, contact: Contact | null): string {
  if (!contact) return "";
  // first_name: o first_name, senão a 1ª palavra do name (mw-job-worker/engine.ts:854)
  if (name === "first_name") return contact.first_name?.trim() || contact.name?.trim().split(/\s+/)[0] || "";
  if (name === "name") return contact.name?.trim() ?? "";
  if (name === "email") return contact.email?.trim() ?? "";
  return formatField(contact.custom[name.slice(7)]);
}

const escapeHtml = (s: string) =>
  s.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");

// troca no HTML saneado (já conferido pelo scanHtml): valor escapado; texto padrão como está no HTML
export function renderHtml(html: string, contact: Contact | null): string {
  return html.replace(ANY, (_, name: string, q?: string, e?: string) => {
    const value = valueOf(name, contact);
    return value ? escapeHtml(value) : (q ?? e ?? "");
  });
}

// troca na parte texto: valor e texto padrão crus
export function renderText(text: string, contact: Contact | null): string {
  return text.replace(TEXT_ANY, (_, name: string, fallback?: string) => valueOf(name, contact) || (fallback ?? ""));
}
