import { assertEquals } from "jsr:@std/assert@1";
import { accepted, contentMime, extensionOf, type Kind, matches, normalizeMime } from "./sniff.ts";

const ascii = (text: string) => new TextEncoder().encode(text);
const bytes = (...values: number[]) => Uint8Array.from(values);
const cat = (...parts: Uint8Array[]) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let offset = 0;
  for (const p of parts) {
    out.set(p, offset);
    offset += p.length;
  }
  return out;
};

// início de arquivo de cada formato aceito
const SAMPLES: [Kind, string, string, Uint8Array][] = [
  ["image", "image/png", "png", bytes(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0)],
  ["image", "image/jpeg", "jpg", bytes(0xff, 0xd8, 0xff, 0xe0, 0, 0x10)],
  ["file", "application/pdf", "pdf", ascii("%PDF-1.7\n")],
  ["video", "video/mp4", "mp4", cat(bytes(0, 0, 0, 0x20), ascii("ftypisom"))],
  ["video", "video/ogg", "ogg", ascii("OggS\0\x02")],
  ["video", "video/x-msvideo", "avi", ascii("RIFF\x10\0\0\0AVI LIST")],
  ["video", "video/quicktime", "mov", cat(bytes(0, 0, 0, 0x14), ascii("ftypqt  "))],
  ["video", "video/webm", "webm", bytes(0x1a, 0x45, 0xdf, 0xa3, 0x9f)],
  ["audio", "audio/aac", "aac", bytes(0xff, 0xf1, 0x50, 0x80)],
  ["audio", "audio/mp4", "m4a", cat(bytes(0, 0, 0, 0x20), ascii("ftypM4A "))],
  ["audio", "audio/wav", "wav", ascii("RIFF\x24\0\0\0WAVEfmt ")],
];

Deno.test("os 11 pares aceitos, com a extensão da flow_asset_ext e os bytes da família", () => {
  for (const [kind, mime, ext, head] of SAMPLES) {
    assertEquals([accepted(kind, mime), extensionOf(mime), matches(mime, head)], [true, ext, true], mime);
  }
});

Deno.test("par incoerente, GIF e mime fora da lista recusados", () => {
  assertEquals(accepted("video", "audio/mp4"), false);
  assertEquals(accepted("audio", "video/mp4"), false);
  assertEquals(accepted("image", "image/gif"), false);
  assertEquals(accepted("file", "application/zip"), false);
  assertEquals(extensionOf("image/gif"), "bin");
});

Deno.test("bytes de outra família não passam pelo mime declarado", () => {
  const byMime = new Map(SAMPLES.map(([, mime, , head]) => [mime, head]));
  assertEquals(matches("image/png", byMime.get("image/jpeg")!), false);
  assertEquals(matches("application/pdf", byMime.get("image/png")!), false);
  assertEquals(matches("audio/wav", byMime.get("video/x-msvideo")!), false);
  assertEquals(matches("video/webm", byMime.get("video/ogg")!), false);
  assertEquals(matches("audio/aac", byMime.get("image/jpeg")!), false);
  assertEquals(matches("image/png", ascii("GIF89a")), false);
  assertEquals(matches("image/png", new Uint8Array()), false);
  assertEquals(matches("image/gif", ascii("GIF89a")), false);
});

Deno.test("normalizeMime: minúsculas, sem parâmetros, x-m4a e x-wav convertidos", () => {
  assertEquals(normalizeMime("audio/x-m4a"), "audio/mp4");
  assertEquals(normalizeMime("AUDIO/X-WAV"), "audio/wav");
  assertEquals(normalizeMime(" video/mp4; codecs=avc1 "), "video/mp4");
  assertEquals(normalizeMime("image/PNG"), "image/png");
});

// import-url (B3.20b2): o mime pelos bytes; o content-type do servidor só desempata dentro da mesma família e kind
Deno.test("contentMime: cada formato pelo conteúdo, com e sem content-type; ISO BMFF desempata pelo declarado", () => {
  for (const [kind, mime, , sample] of SAMPLES) {
    assertEquals(contentMime(kind, sample, mime), mime, `${mime} declarado`);
    assertEquals(contentMime(kind, sample, "application/octet-stream") !== null, true, `${mime} sem declarado útil`);
  }
  const mp4 = cat(bytes(0, 0, 0, 0x20), ascii("ftypisom"));
  assertEquals(contentMime("video", mp4, null), "video/mp4");
  assertEquals(contentMime("video", mp4, "video/quicktime"), "video/quicktime");
  assertEquals(contentMime("video", mp4, "audio/mp4"), "video/mp4");
  assertEquals(contentMime("audio", mp4, null), "audio/mp4");
  // declarado de outra família não vale: o conteúdo manda
  assertEquals(contentMime("image", bytes(0xff, 0xd8, 0xff, 0xe0), "image/png"), "image/jpeg");
  // bytes de outro kind ou de formato fora da lista
  assertEquals(contentMime("file", bytes(0xff, 0xd8, 0xff, 0xe0), "application/pdf"), null);
  assertEquals(contentMime("image", ascii("GIF89a"), "image/gif"), null);
  assertEquals(contentMime("image", new Uint8Array(0), "image/png"), null);
});
