// Matcher de gatilhos (B2.4). Função pura, sem banco e sem rede.
// Usado pelo engine (B2.5), que dispara o primeiro gatilho devolvido.
// Formato dos gatilhos: tabela manywolf.flow_triggers.
// post_mode next (B3.14): sem bound_media_id casa em qualquer post só pelas palavras, e o worker vincula antes de
// disparar (bind_next_trigger); vinculado vale como post específico.

export type TriggerCandidate = {
  id: string;
  kind: "ig_comment" | "ig_dm_keyword";
  media_id: string | null;
  post_mode: "any" | "specific" | "next";
  bound_media_id: string | null;
  keywords: string[];
  match_mode: "contains" | "exact" | "any";
  created_at: string;
};

export type IncomingEvent =
  | { type: "comment"; text: string; media_id: string }
  | { type: "dm"; text: string };

// limite do comentário no Instagram, em caracteres (code points)
const TEXT_MAX = 2200;
const MODE_RANK = { exact: 0, contains: 1, any: 2 } as const;
// mesmas regras do validador do grafo (B2.2)
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const KEYWORDS_MAX = 20;
const KEYWORD_MAX = 50;
const MEDIA_ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;
// timestamptz do Postgres em UTC: data, T ou espaço, hora, fração de 0 a 6 dígitos, Z ou +00
const CREATED_AT_PATTERN = /^(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2}:\d{2})(?:\.(\d{1,6}))?(?:Z|\+00(?::?00)?)$/;
const MARK = /\p{M}/u;
const LETTER = /\p{L}/u;
const LATIN = /\p{Script=Latin}/u;

// Minúsculas, sem acento latino, só letras e números separados por um espaço. Nunca lança.
// Marca combinante só sai depois de letra latina: sinais de outras escritas (दिन, நன்றி) ficam.
export function normalizeText(text: string): string {
  try {
    let out = "";
    // última base: marca depois de latino, emoji ou símbolo sai; depois de letra de outra escrita fica
    let keepMarks = false;
    for (const ch of text.toLowerCase().normalize("NFD")) {
      if (MARK.test(ch)) {
        if (keepMarks) out += ch;
        continue;
      }
      keepMarks = LETTER.test(ch) && !LATIN.test(ch);
      out += ch;
    }
    return out
      .normalize("NFC")
      .replace(/[^\p{L}\p{N}\p{M}]+/gu, " ")
      .trim();
  } catch {
    return "";
  }
}

// Só os gatilhos que casam, ordenados por prioridade. Nunca lança.
export function matchTriggers(event: IncomingEvent, triggers: TriggerCandidate[]): TriggerCandidate[] {
  try {
    if (!isValidEvent(event)) return [];
    const kind = event.type === "comment" ? "ig_comment" : "ig_dm_keyword";
    const mediaId = event.type === "comment" ? event.media_id : null;
    // com espaço nas pontas, " palavra " só casa palavra inteira
    const padded = ` ${normalizeText(head(event.text, TEXT_MAX))} `;

    const matched = triggers.filter((t) => {
      // gatilho malformado sai sozinho; os outros seguem
      if (!isValidTrigger(t)) return false;
      if (t.kind !== kind) return false;
      const target = targetMedia(t);
      if (target !== null && target !== mediaId) return false;
      if (t.match_mode === "any") return true;
      const words = t.keywords.map(normalizeText).filter((k) => k !== "");
      if (t.match_mode === "exact") return words.some((k) => padded === ` ${k} `);
      if (t.match_mode === "contains") return words.some((k) => padded.includes(` ${k} `));
      return false;
    });

    return matched.sort((a, b) =>
      postRank(a) - postRank(b) ||
      MODE_RANK[a.match_mode] - MODE_RANK[b.match_mode] ||
      compareText(dateKey(a.created_at) ?? "", dateKey(b.created_at) ?? "") ||
      compareText(a.id, b.id)
    );
  } catch {
    return [];
  }
}

// post que o gatilho exige; null = qualquer post (any, ou next ainda sem vínculo)
function targetMedia(t: TriggerCandidate): string | null {
  return t.post_mode === "next" ? t.bound_media_id : t.media_id;
}

// post específico ou vinculado, depois next sem vínculo, depois qualquer post
function postRank(t: TriggerCandidate): number {
  if (targetMedia(t) !== null) return 0;
  return t.post_mode === "next" ? 1 : 2;
}

function isValidEvent(value: unknown): value is IncomingEvent {
  if (!isObj(value) || typeof value.text !== "string") return false;
  if (value.type === "comment") return typeof value.media_id === "string";
  return value.type === "dm";
}

function isValidTrigger(value: unknown): value is TriggerCandidate {
  if (!isObj(value)) return false;
  if (typeof value.id !== "string" || !UUID_PATTERN.test(value.id)) return false;
  if (value.kind !== "ig_comment" && value.kind !== "ig_dm_keyword") return false;
  if (!isMediaIdOrNull(value.media_id) || !isMediaIdOrNull(value.bound_media_id)) return false;
  // mesmas combinações dos checks de flow_triggers
  if (value.post_mode === "any") {
    if (value.media_id !== null || value.bound_media_id !== null) return false;
  } else if (value.post_mode === "specific") {
    if (value.kind !== "ig_comment" || value.media_id === null || value.bound_media_id !== null) return false;
  } else if (value.post_mode === "next") {
    if (value.kind !== "ig_comment" || value.media_id !== null) return false;
  } else {
    return false;
  }
  if (typeof value.created_at !== "string" || dateKey(value.created_at) === null) return false;

  const keywords: unknown = value.keywords;
  if (!Array.isArray(keywords)) return false;
  if (value.match_mode === "any") return keywords.length === 0;
  if (value.match_mode !== "contains" && value.match_mode !== "exact") return false;
  // quantidade antes de olhar qualquer keyword
  if (keywords.length < 1 || keywords.length > KEYWORDS_MAX) return false;
  for (let i = 0; i < keywords.length; i++) {
    const k: unknown = keywords[i];
    if (typeof k !== "string" || !codePointsBetween(k, 1, KEYWORD_MAX)) return false;
  }
  return true;
}

function isMediaIdOrNull(value: unknown): boolean {
  return value === null || (typeof value === "string" && MEDIA_ID_PATTERN.test(value));
}

// chave ordenável como texto: fração completada até 6 dígitos (microssegundos do timestamptz).
// null = formato diferente ou data fora do calendário.
function dateKey(value: string): string | null {
  const m = CREATED_AT_PATTERN.exec(value);
  if (!m) return null;
  const [year, month, day] = m[1].split("-").map(Number);
  const [hour, minute, second] = m[2].split(":").map(Number);
  if (month < 1 || month > 12 || day < 1 || day > daysInMonth(year, month)) return null;
  if (hour > 23 || minute > 59 || second > 59) return null;
  return `${m[1]}T${m[2]}.${(m[3] ?? "").padEnd(6, "0")}`;
}

function daysInMonth(year: number, month: number): number {
  if (month === 2) return (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0 ? 29 : 28;
  return [4, 6, 9, 11].includes(month) ? 30 : 31;
}

// primeiros max code points, parando cedo
function head(text: string, max: number): string {
  let end = 0;
  let count = 0;
  for (const ch of text) {
    if (count === max) break;
    end += ch.length;
    count++;
  }
  return text.slice(0, end);
}

// conta code points e para ao passar do limite
function codePointsBetween(text: string, min: number, max: number): boolean {
  let count = 0;
  for (const _ of text) {
    if (++count > max) return false;
  }
  return count >= min;
}

function compareText(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function isObj(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
