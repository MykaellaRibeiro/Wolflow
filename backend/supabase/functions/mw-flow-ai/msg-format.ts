// B18e: o formato das mensagens de texto do manual de mensagens da Wolf (v3, seção 2), conferido pelo código nos 2
// geradores (o "Gerar com IA", wa-campaign.ts, e o lançamento, wa-launch-plan.ts). Funções puras.
// - a 1ª linha é curta (até FIRST_LINE_MAX) e tem emoji; depois dela, uma linha em branco;
// - o corpo em blocos de 1 a 3 frases, separados por linha em branco; nenhuma mensagem acima de PARAGRAPH_MAX caracteres
//   sem quebra de linha;
// - lista com uma linha por item, começando com "• " ou "1. " (nunca "- " ou "* ");
// - de 1 a 3 emojis, no começo ou no fim da linha (nunca no meio da frase);
// - de 120 a 600 caracteres (com lista, até 800);
// - caixa alta só em destaque curto (nunca a mensagem toda nem 5 palavras seguidas);
// - sem travessão.
// formatProblems devolve os problemas (códigos, para o novo pedido à IA e o log); fixFormat corrige no código o que dá
// (quebra nas frases, emoji, travessão, caixa alta), para a 2ª saída ainda fora do formato não derrubar o rascunho.
// B18f: a legenda de foto ou vídeo passa pela mesma checagem, com 0 a 3 emojis (minEmoji 0: a 1ª linha não precisa
// de emoji); na correção, a mensagem acima do limite é cortada no fim de um bloco (o bloco com link fica: sai o bloco
// antes dele); a curta fica como está.

export const FIRST_LINE_MAX = 70;
export const PARAGRAPH_MAX = 180;
export const MIN_CHARS = 120;
export const MAX_CHARS = 600;
export const MAX_CHARS_LIST = 800;
export const EMOJI_MIN = 1;
export const EMOJI_MAX = 3;
const FALLBACK_EMOJI = "✨";

// as regras para o pedido à IA (as mesmas que o código confere)
export const FORMAT_RULES = [
  "Formato de toda mensagem de texto (o código confere e recusa o que estiver fora):",
  "- a primeira linha é curta (até 70 caracteres) e tem 1 emoji, no fim (ou no começo); depois dela, uma linha em branco;",
  "- o corpo vem em blocos de 1 a 3 frases curtas, com uma linha em branco entre um bloco e outro; nunca um parágrafo",
  "  único longo;",
  "- lista: uma linha por item, começando com \"• \"; passo a passo com \"1. \", \"2. \", \"3. \";",
  "- de 1 a 3 emojis por mensagem, sempre no começo ou no fim de uma linha, nunca no meio da frase;",
  "- legenda de foto ou vídeo: o mesmo formato, com 0 a 3 emojis;",
  "- de 120 a 600 caracteres (mensagem de lista ou de regras até 800);",
  "- caixa alta só em destaque curto (por exemplo \"É HOJE!\"), nunca no texto todo;",
  "- sem travessão: use vírgula, ponto ou dois-pontos.",
].join("\n");

export const FORMAT_ERROR_TEXT: Record<string, string> = {
  primeira_linha: "a primeira linha precisa ser curta, com emoji, e vir seguida de uma linha em branco",
  paragrafo: "parágrafo único longo: separe em blocos de 1 a 3 frases com linha em branco",
  bloco: "bloco com mais de 3 frases: separe com linha em branco",
  lista: "lista com item começando por \"- \" ou \"* \": use \"• \" ou \"1. \"",
  emoji: "de 1 a 3 emojis por mensagem",
  emoji_meio: "emoji no meio da frase: só no começo ou no fim da linha",
  tamanho: "de 120 a 600 caracteres (com lista, até 800)",
  caixa_alta: "caixa alta só em destaque curto",
  travessao: "sem travessão",
};

const seg = new Intl.Segmenter("pt-BR", { granularity: "grapheme" });
const graphemes = (s: string) => [...seg.segment(s)].map((x) => x.segment);
const isEmoji = (g: string) => /\p{Extended_Pictographic}/u.test(g);
const chars = (s: string) => [...s].length;
const LIST_OK = /^(•\s|\d+\.\s)/;
const LIST_BAD = /^[-*]\s/;
const DASH = /[—–]/;

const blocksOf = (text: string) => text.split(/\n[ \t]*\n/).map((b) => b.trim()).filter((b) => b !== "");
const isListBlock = (b: string) => b.split("\n").every((l) => LIST_OK.test(l.trim()));
// frases: o que termina em . ! ? ou … seguido de espaço ou do fim (o ponto do número e do link não conta)
export function sentencesOf(block: string): string[] {
  return block.replace(/\n/g, " ").split(/(?<=[.!?…])\s+/).map((s) => s.trim()).filter((s) => /\p{L}/u.test(s));
}

// emoji no começo ou no fim da linha: só emojis, espaços e pontuação antes dele (ou depois)
function emojiInMiddle(line: string): boolean {
  const g = graphemes(line.trim());
  const filler = (x: string) => isEmoji(x) || /^[\s.,!?:;️‍]$/u.test(x);
  return g.some((x, i) => isEmoji(x) && !g.slice(0, i).every(filler) && !g.slice(i + 1).every(filler));
}

function capsProblem(text: string): boolean {
  const letters = [...text].filter((c) => /\p{L}/u.test(c));
  const upper = letters.filter((c) => c === c.toLocaleUpperCase("pt-BR") && c !== c.toLocaleLowerCase("pt-BR"));
  if (letters.length >= 20 && upper.length / letters.length > 0.6) return true;
  let run = 0;
  for (const tok of text.split(/\s+/)) {
    const l = [...tok].filter((c) => /\p{L}/u.test(c));
    if (l.length < 2) continue;
    run = l.every((c) => c === c.toLocaleUpperCase("pt-BR") && c !== c.toLocaleLowerCase("pt-BR")) ? run + 1 : 0;
    if (run >= 5) return true;
  }
  return false;
}

export type FormatOpts = { minEmoji?: number };

// os problemas de formato de uma mensagem de texto (vazio: está no formato); minEmoji 0 na legenda (B18f)
export function formatProblems(raw: string, opts: FormatOpts = {}): string[] {
  const minEmoji = opts.minEmoji ?? EMOJI_MIN;
  const text = raw.replace(/\r\n/g, "\n").trim();
  const out = new Set<string>();
  const lines = text.split("\n");
  const first = lines[0].trim();
  const hasList = lines.some((l) => LIST_OK.test(l.trim()));
  if (!first || chars(first) > FIRST_LINE_MAX || (minEmoji > 0 && !graphemes(first).some(isEmoji)) || lines.length < 3 ||
    lines[1].trim() !== "") {
    out.add("primeira_linha");
  }
  if (chars(text) > PARAGRAPH_MAX && !text.includes("\n")) out.add("paragrafo");
  for (const b of blocksOf(text)) {
    if (!isListBlock(b) && sentencesOf(b.split("\n").filter((l) => !LIST_OK.test(l.trim())).join("\n")).length > 3) {
      out.add("bloco");
    }
  }
  if (lines.some((l) => LIST_BAD.test(l.trim()))) out.add("lista");
  const emojis = graphemes(text).filter(isEmoji).length;
  if (emojis < minEmoji || emojis > EMOJI_MAX) out.add("emoji");
  if (lines.some(emojiInMiddle)) out.add("emoji_meio");
  const n = chars(text);
  if (n < MIN_CHARS || n > (hasList ? MAX_CHARS_LIST : MAX_CHARS)) out.add("tamanho");
  if (capsProblem(text)) out.add("caixa_alta");
  if (DASH.test(text)) out.add("travessao");
  return [...out];
}

// o texto do erro de uma mensagem (para o novo pedido à IA)
export function formatErrorText(problems: string[]): string {
  return `fora do formato do manual: ${problems.map((p) => FORMAT_ERROR_TEXT[p] ?? p).join("; ")}`;
}

// caixa alta vira frase normal; os links ficam como estão (o código confere o link exato)
function sentenceCase(s: string): string {
  const links: string[] = [];
  const masked = s.replace(/https?:\/\/[^\s<>"'`]+/gi, (u) => `\u0000${links.push(u) - 1}\u0000`);
  const low = masked.toLocaleLowerCase("pt-BR")
    .replace(/(^|[.!?…]\s+|\n\s*(?:[-*•]\s+|\d+\.\s+)?)(\p{L})/gu, (_m, a: string, b: string) =>
      a + b.toLocaleUpperCase("pt-BR"));
  return low.replace(/\u0000(\d+)\u0000/g, (_m, i: string) => links[Number(i)]);
}

// corrige no código o que dá: travessão vira vírgula; caixa alta vira frase normal; a 1ª frase vira a 1ª linha e o resto
// vai em blocos de até 2 frases (as listas ficam como estão; "- " e "* " viram "• "); emojis no meio vão para o fim da
// linha, os acima de 3 saem e, sem emoji na 1ª linha, ela ganha um (na legenda, minEmoji 0, não ganha). B18f: acima
// do limite, corta por blocos (fitSize); a curta fica
export function fixFormat(raw: string, opts: FormatOpts = {}): string {
  const minEmoji = opts.minEmoji ?? EMOJI_MIN;
  let text = raw.replace(/\r\n/g, "\n").trim().replace(/\s*[—–]\s*/g, ", ");
  if (capsProblem(text)) text = sentenceCase(text);
  text = text.split("\n").map((l) => (LIST_BAD.test(l.trim()) ? l.trim().replace(LIST_BAD, "• ") : l)).join("\n");
  // emoji no meio da linha vai para o fim dela
  text = text.split("\n").map((l) => {
    if (!emojiInMiddle(l)) return l;
    const g = graphemes(l);
    const moved = g.filter(isEmoji);
    return `${g.filter((x) => !isEmoji(x)).join("").replace(/\s{2,}/g, " ").trimEnd()} ${moved.join("")}`;
  }).join("\n");
  // blocos: a 1ª frase sozinha na 1ª linha; os blocos de texto em grupos de até 2 frases
  const out: string[] = [];
  for (const b of blocksOf(text)) {
    if (isListBlock(b)) {
      out.push(b);
      continue;
    }
    // linhas de lista dentro de um bloco de texto viram um bloco à parte
    const lines = b.split("\n");
    let prose: string[] = [];
    const flush = () => {
      const s = sentencesOf(prose.join("\n"));
      prose = [];
      if (s.length === 0) return;
      if (out.length === 0) out.push(s.shift()!);
      for (let i = 0; i < s.length; i += 2) out.push(s.slice(i, i + 2).join(" "));
    };
    let list: string[] = [];
    for (const l of lines) {
      if (LIST_OK.test(l.trim())) {
        flush();
        list.push(l.trim());
      } else {
        if (list.length) out.push(list.join("\n"));
        list = [];
        prose.push(l);
      }
    }
    flush();
    if (list.length) out.push(list.join("\n"));
  }
  // emojis: no máximo 3; a 1ª linha com 1
  let firstLine = out[0] ?? "";
  if (minEmoji > 0 && !graphemes(firstLine).some(isEmoji)) {
    const total = graphemes(out.join("\n")).filter(isEmoji).length;
    if (total >= EMOJI_MAX) {
      // tira o último emoji do resto para caber o da 1ª linha
      for (let i = out.length - 1; i > 0; i--) {
        const g = graphemes(out[i]);
        const at = g.map(isEmoji).lastIndexOf(true);
        if (at >= 0) {
          out[i] = [...g.slice(0, at), ...g.slice(at + 1)].join("").replace(/\s+$/g, "").replace(/ {2,}/g, " ");
          break;
        }
      }
    }
    firstLine = `${firstLine} ${FALLBACK_EMOJI}`;
    out[0] = firstLine;
  }
  let seen = 0;
  const joined = fitSize(out).join("\n\n");
  return graphemes(joined).filter((g) => !(isEmoji(g) && ++seen > EMOJI_MAX)).join("").replace(/ +\n/g, "\n")
    .replace(/[ \t]{2,}/g, " ").trim();
}

// B18f: o corte por tamanho (só na correção): acima de 600 (800 com lista), sai o último bloco; se o último tem link,
// sai o bloco sem link mais perto antes dele. A 1ª linha nunca sai; sem bloco que possa sair, fica como está
export function fitSize(blocks: string[]): string[] {
  const out = [...blocks];
  const hasLink = (b: string) => /https?:\/\//i.test(b);
  const limit = () => (out.some((b) => b.split("\n").some((l) => LIST_OK.test(l.trim()))) ? MAX_CHARS_LIST : MAX_CHARS);
  while (chars(out.join("\n\n")) > limit()) {
    let i = out.length - 1;
    while (i > 0 && hasLink(out[i])) i--;
    if (i <= 0) break;
    out.splice(i, 1);
  }
  return out;
}
