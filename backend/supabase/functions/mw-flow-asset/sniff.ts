// Tipos de anexo do fluxo (B3.20a): os mesmos pares (kind, mime) da manywolf.flow_asset_ext, os tetos em bytes
// decimais da Meta e a família do arquivo pelos bytes iniciais. O mime declarado vale só se os bytes forem da família.

export type Kind = "image" | "file" | "video" | "audio";
type Family = "png" | "jpeg" | "pdf" | "isobmff" | "ogg" | "avi" | "wav" | "webm" | "aac";

export const KINDS: Kind[] = ["image", "file", "video", "audio"];

// igual à flow_asset_reserve: imagem até 8000000; PDF, vídeo e áudio até 25000000
export const MAX_BYTES: Record<Kind, number> = { image: 8_000_000, file: 25_000_000, video: 25_000_000, audio: 25_000_000 };

// mime aceito → kind, família e extensão; mp4, mov e m4a são o mesmo contêiner (ISO BMFF)
const TYPES: Record<string, { kind: Kind; family: Family; ext: string }> = {
  "image/png": { kind: "image", family: "png", ext: "png" },
  "image/jpeg": { kind: "image", family: "jpeg", ext: "jpg" },
  "application/pdf": { kind: "file", family: "pdf", ext: "pdf" },
  "video/mp4": { kind: "video", family: "isobmff", ext: "mp4" },
  "video/ogg": { kind: "video", family: "ogg", ext: "ogg" },
  "video/x-msvideo": { kind: "video", family: "avi", ext: "avi" },
  "video/quicktime": { kind: "video", family: "isobmff", ext: "mov" },
  "video/webm": { kind: "video", family: "webm", ext: "webm" },
  "audio/aac": { kind: "audio", family: "aac", ext: "aac" },
  "audio/mp4": { kind: "audio", family: "isobmff", ext: "m4a" },
  "audio/wav": { kind: "audio", family: "wav", ext: "wav" },
};

// nomes que o navegador manda para os mesmos formatos
const ALIASES: Record<string, string> = { "audio/x-m4a": "audio/mp4", "audio/x-wav": "audio/wav" };

export function isKind(value: unknown): value is Kind {
  return typeof value === "string" && (KINDS as string[]).includes(value);
}

// minúsculas, sem parâmetros (;codecs=...), com a troca dos apelidos
export function normalizeMime(raw: string): string {
  const base = raw.split(";")[0].trim().toLowerCase();
  return ALIASES[base] ?? base;
}

export function accepted(kind: Kind, mime: string): boolean {
  return TYPES[mime]?.kind === kind;
}

// extensão do objeto, a mesma da flow_asset_ext; "bin" fora da lista
export function extensionOf(mime: string): string {
  return TYPES[mime]?.ext ?? "bin";
}

// os bytes iniciais são da família do mime declarado
export function matches(mime: string, bytes: Uint8Array): boolean {
  const expected = TYPES[mime]?.family;
  return expected !== undefined && family(bytes) === expected;
}

// import-url (B3.20b2): o mime do arquivo baixado pelo conteúdo real. O content-type do servidor só vale se for um mime
// aceito para o kind e da mesma família dos bytes; senão, o 1º mime da lista com o kind e a família (mp4 para vídeo e
// m4a para áudio no ISO BMFF). null = os bytes não são de nenhum formato aceito para o kind
export function contentMime(kind: Kind, bytes: Uint8Array, declared: string | null): string | null {
  const found = family(bytes);
  if (found === null) return null;
  const mime = declared === null ? "" : normalizeMime(declared);
  if (TYPES[mime]?.kind === kind && TYPES[mime].family === found) return mime;
  return Object.entries(TYPES).find(([, t]) => t.kind === kind && t.family === found)?.[0] ?? null;
}

function family(b: Uint8Array): Family | null {
  const ascii = (from: number, to: number) => String.fromCharCode(...b.subarray(from, to));
  if (b.length >= 8 && [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a].every((v, i) => b[i] === v)) return "png";
  if (b.length >= 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return "jpeg";
  if (b.length >= 5 && ascii(0, 5) === "%PDF-") return "pdf";
  if (b.length >= 8 && ascii(4, 8) === "ftyp") return "isobmff";
  if (b.length >= 4 && ascii(0, 4) === "OggS") return "ogg";
  if (b.length >= 12 && ascii(0, 4) === "RIFF") {
    const form = ascii(8, 12);
    if (form === "AVI ") return "avi";
    if (form === "WAVE") return "wav";
    return null;
  }
  if (b.length >= 4 && b[0] === 0x1a && b[1] === 0x45 && b[2] === 0xdf && b[3] === 0xa3) return "webm";
  // ADTS (sincronia 0xFFF, camada 00) ou ADIF
  if (b.length >= 2 && b[0] === 0xff && (b[1] & 0xf6) === 0xf0) return "aac";
  if (b.length >= 4 && ascii(0, 4) === "ADIF") return "aac";
  return null;
}
