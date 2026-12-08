// Leitura do CSV da importação de contatos (B5.1): decodificação, separador, mapeamento de colunas e normalização de
// e-mail, telefone, nome, tags e campos; e o CSV de erros. Sem rede nem banco: a Edge e os testes usam as mesmas
// funções, e a prévia e a gravação leem o arquivo do mesmo jeito.
import { CsvParseStream, stringify } from "jsr:@std/csv@1";

export const MAX_FILE_BYTES = 10 * 1024 * 1024;
export const MAX_ROWS = 50_000;
// tetos por linha, os mesmos que import_contacts_batch recusa (migration 20261003130000)
export const MAX_TEXT = 1000;
export const MAX_TAG = 50;
export const MAX_TAGS_PER_ROW = 50;
export const MAX_FIELDS = 50;

export type Encoding = "utf-8" | "windows-1252";
export const ENCODINGS: readonly Encoding[] = ["utf-8", "windows-1252"];
export type FieldType = "text" | "number" | "date" | "boolean";
export type FieldValue = string | number | boolean;
// índice das colunas do arquivo (0 = primeira)
export type Mapping = {
  email: number;
  name: number | null;
  phone: number | null;
  tags: number[];
  fields: { column: number; key: string }[];
  // B28: a tag da lista CSV da campanha de e-mail, em toda linha (só quando veio; sem ela, o mapeamento de antes)
  fixed_tag?: string;
};
export type Sheet = { separator: string; headers: string[]; rows: string[][] };
export type Issue = "email_invalid" | "duplicate_in_file" | "too_many_columns";
export type Warning = "phone_invalid" | "field_invalid" | "name_invalid" | "tag_invalid" | "tags_limit";
export type ImportRow =
  | { issue: Issue }
  | {
    email: string;
    name: string | null;
    phone: string | null;
    tags: string[];
    fields: Record<string, FieldValue>;
    warnings: Warning[];
  };

// mesma regra de manywolf.email_is_valid (migration 20261003120000), depois de minúsculas
export const EMAIL_RE =
  /^[a-z0-9!#$%&'*+/=?^_`{|}~-]+(\.[a-z0-9!#$%&'*+/=?^_`{|}~-]+)*@([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]([a-z0-9-]*[a-z0-9])?$/;
// B30: domínio reservado (example.com/.net/.org, .test, .invalid, .example, .localhost e subdomínios), a mesma regra de
// manywolf.email_is_reserved (migration 20270169120000): o contato entra, mas a campanha pula (skipped_invalid)
export const RESERVED_DOMAIN_RE = /(^|\.)(example\.(com|net|org)|test|invalid|example|localhost)$/;
export function isReservedEmail(email: string): boolean {
  return RESERVED_DOMAIN_RE.test(email.toLowerCase().split("@")[1] ?? "");
}
const INVISIBLE = /[​-‍⁠﻿]/g;
const FORMULA = /^[=+\-@\t\r]/;
// bytes sem caractere no windows-1252
const CP1252_UNDEFINED = new Set([0x81, 0x8d, 0x8f, 0x90, 0x9d]);
const STREAM_CHUNK = 65_536;

export const REASON_TEXT: Record<string, string> = {
  email_invalid: "E-mail inválido",
  duplicate_in_file: "E-mail repetido no arquivo",
  too_many_columns: "Linha com mais colunas que o cabeçalho",
  blocked: "E-mail bloqueado (descadastrado, devolvido ou spam)",
  phone_conflict: "Telefone já é de outro contato",
  phone_invalid: "Telefone inválido, importado sem o telefone",
  field_invalid: "Campo com valor inválido, importado sem o campo",
  name_invalid: "Nome com mais de 1.000 caracteres, importado sem o nome",
  tag_invalid: "Tag com mais de 50 caracteres, importado sem a tag",
  tags_limit: "Passou do limite de tags (50 por linha ou 50 novas por importação), importado sem as excedentes",
};

export function isEncoding(value: unknown): value is Encoding {
  return value === "utf-8" || value === "windows-1252";
}

// codificação sem a escolha de quem importa: UTF-8 válido é UTF-8. Fora disso, "ambiguous" quando o arquivo cabe no
// windows-1252 (planilha exportada no Windows): quem importa escolhe pela amostra lida dos dois jeitos. null = nem
// UTF-8 nem windows-1252
export function detectEncoding(bytes: Uint8Array): "utf-8" | "ambiguous" | null {
  try {
    new TextDecoder("utf-8", { fatal: true }).decode(bytes);
    return "utf-8";
  } catch {
    return bytes.some((b) => CP1252_UNDEFINED.has(b)) ? null : "ambiguous";
  }
}

// texto na codificação detectada ou escolhida (o BOM do UTF-8 sai); byte que não é UTF-8 vira �
export function decode(bytes: Uint8Array, encoding: Encoding): string {
  return new TextDecoder(encoding).decode(bytes);
}

// separador mais frequente no cabeçalho entre ; , e tab; linha toda em branco não conta. Não guarda registros além da
// 50.001ª; o decode do arquivo inteiro é limitado pelo teto de 10 MB. null = arquivo ilegível
export async function readSheet(text: string): Promise<Sheet | "too_many_rows" | null> {
  const firstLine = text.split(/\r?\n/, 1)[0] ?? "";
  const count = (sep: string) => firstLine.split(sep).length - 1;
  const separator = [";", "\t"].reduce((best, sep) => count(sep) > count(best) ? sep : best, ",");
  let offset = 0;
  const source = new ReadableStream<string>({
    pull(controller) {
      if (offset >= text.length) return controller.close();
      controller.enqueue(text.slice(offset, offset + STREAM_CHUNK));
      offset += STREAM_CHUNK;
    },
  });
  const filled: string[][] = [];
  try {
    for await (const record of source.pipeThrough(new CsvParseStream({ separator, lazyQuotes: true }))) {
      if (!record.some((cell) => cell.trim() !== "")) continue;
      filled.push(record);
      // cabeçalho + 50.001 linhas: o for await sai e cancela o fluxo
      if (filled.length > MAX_ROWS + 1) return "too_many_rows";
    }
  } catch {
    return null;
  }
  if (filled.length === 0) return null;
  const [headers, ...rows] = filled;
  return { separator, headers: headers.map((h) => h.trim()), rows };
}

// formato do mapeamento vindo do front ou guardado na importação; colunas dentro do arquivo
export function parseMapping(value: unknown, columns: number): Mapping | null {
  if (typeof value !== "object" || value === null || Array.isArray(value)) return null;
  const m = value as Record<string, unknown>;
  const isColumn = (v: unknown): v is number => Number.isInteger(v) && (v as number) >= 0 && (v as number) < columns;
  const optional = (v: unknown) => v === undefined || v === null ? null : isColumn(v) ? v : undefined;
  const name = optional(m.name);
  const phone = optional(m.phone);
  const tags = m.tags === undefined ? [] : m.tags;
  const fields = m.fields === undefined ? [] : m.fields;
  if (!isColumn(m.email) || name === undefined || phone === undefined) return null;
  if (!Array.isArray(tags) || tags.length > MAX_TAGS_PER_ROW || !tags.every(isColumn)) return null;
  if (!Array.isArray(fields) || fields.length > MAX_FIELDS) return null;
  // B28: 1 a 50 caracteres depois de juntar os espaços, sem , ; | (os separadores de tag da célula)
  let fixed: string | undefined;
  if (m.fixed_tag !== undefined && m.fixed_tag !== null) {
    if (typeof m.fixed_tag !== "string") return null;
    fixed = m.fixed_tag.replace(/\s+/g, " ").trim();
    if (fixed === "" || fixed.length > MAX_TAG || /[,;|]/.test(fixed)) return null;
  }
  const parsedFields: Mapping["fields"] = [];
  for (const f of fields) {
    if (typeof f !== "object" || f === null) return null;
    const { column, key } = f as Record<string, unknown>;
    if (!isColumn(column) || typeof key !== "string" || key === "") return null;
    parsedFields.push({ column, key });
  }
  return { email: m.email, name, phone, tags, fields: parsedFields, ...(fixed ? { fixed_tag: fixed } : {}) };
}

// minúsculas, sem espaço nas pontas nem caractere invisível; o ponto do Gmail fica. null = inválido
export function normalizeEmail(raw: string): string | null {
  const email = raw.replace(INVISIBLE, "").trim().toLowerCase();
  if (email.length > 254 || email.split("@")[0].length > 64 || !EMAIL_RE.test(email)) return null;
  return email;
}

// +E.164. Sem + ou 00, 10 ou 11 dígitos são do Brasil (DDD + número); 0 de longa distância sai. null = inválido
export function normalizePhone(raw: string): string | null {
  const text = raw.trim();
  let digits = text.replace(/\D/g, "");
  if (text.startsWith("00")) {
    digits = digits.slice(2);
  } else if (!text.startsWith("+")) {
    digits = digits.replace(/^0+/, "");
    if (digits.length === 10 || digits.length === 11) digits = "55" + digits;
    else if (!(digits.startsWith("55") && (digits.length === 12 || digits.length === 13))) return null;
  }
  if (digits.startsWith("55")) return brazil(digits.slice(2));
  return /^[1-9][0-9]{7,14}$/.test(digits) ? `+${digits}` : null;
}

// DDD + número local. Celular: 9 dígitos começando por 9; com 8 dígitos começando de 6 a 9 é celular sem o 9 e
// ganha o 9. Fixo: 8 dígitos começando de 2 a 5, fica como está
function brazil(national: string): string | null {
  const m = national.match(/^([1-9][1-9])([0-9]{8,9})$/);
  if (!m) return null;
  const [, ddd, local] = m;
  if (local.length === 9) return local.startsWith("9") ? `+55${ddd}${local}` : null;
  if (/^[6-9]/.test(local)) return `+55${ddd}9${local}`;
  return /^[2-5]/.test(local) ? `+55${ddd}${local}` : null;
}

export function normalizeName(raw: string): string | null {
  return raw.replace(/\s+/g, " ").trim() || null;
}

// valor da célula pelo tipo do campo (o banco confere de novo). null = inválido
export function convertField(type: FieldType, raw: string): FieldValue | null {
  const text = raw.trim();
  if (type === "text") return text;
  if (type === "number") {
    let s = text.replace(/\s/g, "");
    const comma = s.lastIndexOf(",");
    const dot = s.lastIndexOf(".");
    // 1.234,56 (vírgula decimal) ou 1,234.56; só ponto é decimal
    if (comma > dot) s = s.replace(/\./g, "").replace(",", ".");
    else if (comma >= 0) s = s.replace(/,/g, "");
    if (!/^-?[0-9]+(\.[0-9]+)?$/.test(s)) return null;
    const n = Number(s);
    return Number.isFinite(n) ? n : null;
  }
  if (type === "boolean") {
    const v = text.toLowerCase();
    if (["sim", "s", "true", "verdadeiro", "1", "yes"].includes(v)) return true;
    if (["não", "nao", "n", "false", "falso", "0", "no"].includes(v)) return false;
    return null;
  }
  // data: DD/MM/AAAA ou AAAA-MM-DD de dia que existe, gravada como AAAA-MM-DD
  const br = text.match(/^([0-9]{1,2})\/([0-9]{1,2})\/([0-9]{4})$/);
  const iso = text.match(/^([0-9]{4})-([0-9]{2})-([0-9]{2})$/);
  const [y, mo, d] = br ? [br[3], br[2], br[1]] : iso ? [iso[1], iso[2], iso[3]] : [];
  if (!y) return null;
  const date = new Date(Date.UTC(Number(y), Number(mo) - 1, Number(d)));
  if (date.getUTCFullYear() !== Number(y) || date.getUTCMonth() !== Number(mo) - 1 || date.getUTCDate() !== Number(d)) {
    return null;
  }
  return date.toISOString().slice(0, 10);
}

// tags de uma célula separadas por vírgula, ponto e vírgula ou barra vertical; repetida com outra caixa sai
function splitTags(raw: string): string[] {
  const seen = new Set<string>();
  const tags: string[] = [];
  for (const part of raw.split(/[,;|]/)) {
    const tag = part.replace(/\s+/g, " ").trim();
    if (tag && !seen.has(tag.toLowerCase())) {
      seen.add(tag.toLowerCase());
      tags.push(tag);
    }
  }
  return tags;
}

// células depois da última coluna do cabeçalho com algum conteúdo (separador sobrando no fim não conta)
function hasExtraCells(row: string[], width: number): boolean {
  return row.slice(width).some((cell) => cell.trim() !== "");
}

// uma linha por linha do arquivo, na mesma ordem: linha com mais colunas que o cabeçalho, e-mail inválido e repetido
// (a 1ª fica) só com o motivo. Texto acima de 1.000 caracteres, tag acima de 50 e tags acima de 50 por linha saem
// com aviso: o lote nunca leva o que a RPC recusa
export function classify(sheet: Sheet, mapping: Mapping, fieldTypes: Map<string, FieldType>): ImportRow[] {
  const seen = new Set<string>();
  return sheet.rows.map((row): ImportRow => {
    if (hasExtraCells(row, sheet.headers.length)) return { issue: "too_many_columns" };
    const cell = (i: number | null) => i === null ? "" : row[i] ?? "";
    const email = normalizeEmail(cell(mapping.email));
    if (!email) return { issue: "email_invalid" };
    if (seen.has(email)) return { issue: "duplicate_in_file" };
    seen.add(email);

    const warnings = new Set<Warning>();
    const rawPhone = cell(mapping.phone).trim();
    const phone = rawPhone ? normalizePhone(rawPhone) : null;
    if (rawPhone && !phone) warnings.add("phone_invalid");

    let name = normalizeName(cell(mapping.name));
    if (name !== null && name.length > MAX_TEXT) {
      name = null;
      warnings.add("name_invalid");
    }

    const allTags = splitTags(mapping.tags.map((i) => cell(i)).join(","));
    const shortTags = allTags.filter((t) => t.length <= MAX_TAG);
    if (shortTags.length < allTags.length) warnings.add("tag_invalid");
    // B28: a tag fixa vem primeiro (nunca sai pelo limite) e a igual da coluna, com outra caixa, não repete
    const fixed = mapping.fixed_tag;
    const rowTags = fixed ? [fixed, ...shortTags.filter((t) => t.toLowerCase() !== fixed.toLowerCase())] : shortTags;
    if (rowTags.length > MAX_TAGS_PER_ROW) warnings.add("tags_limit");
    const tags = rowTags.slice(0, MAX_TAGS_PER_ROW);

    const fields: Record<string, FieldValue> = {};
    for (const f of mapping.fields) {
      const raw = cell(f.column);
      if (raw.trim() === "") continue;
      const type = fieldTypes.get(f.key);
      const value = type ? convertField(type, raw) : null;
      if (value === null || (typeof value === "string" && value.length > MAX_TEXT)) warnings.add("field_invalid");
      else fields[f.key] = value;
    }
    return { email, name, phone, tags, fields, warnings: [...warnings] };
  });
}

// célula que o Excel ou o Sheets leria como fórmula sai com ' na frente
export function safeCell(value: string): string {
  return FORMULA.test(value) ? `'${value}` : value;
}

// linha com a largura do cabeçalho: falta vira célula vazia; sobra em branco no fim sai; sobra com conteúdo vai junta
// na última coluna, com o separador do arquivo, sem perder nada
function fitRow(row: string[], width: number, separator: string): string[] {
  const cells = [...row];
  while (cells.length > width && cells[cells.length - 1].trim() === "") cells.pop();
  if (cells.length > width) return [...cells.slice(0, width - 1), cells.slice(width - 1).join(separator)];
  return [...cells, ...Array<string>(width - cells.length).fill("")];
}

// CSV de erros: motivo na 1ª coluna e a linha original na largura do cabeçalho, no separador do arquivo, com BOM para
// o Excel; toda linha com o mesmo número de colunas
export function errorsCsv(sheet: Sheet, issues: Map<number, string[]>): string {
  const width = sheet.headers.length;
  const lines = [["motivo", ...sheet.headers].map(safeCell)];
  for (const [line, reasons] of [...issues].sort((a, b) => a[0] - b[0])) {
    const text = reasons.map((r) => REASON_TEXT[r] ?? r).join("; ");
    lines.push([text, ...fitRow(sheet.rows[line - 1] ?? [], width, sheet.separator)].map(safeCell));
  }
  return stringify(lines, { separator: sheet.separator, bom: true });
}

export async function sha256Hex(bytes: Uint8Array<ArrayBuffer>): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
