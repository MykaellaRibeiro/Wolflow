// B5.3c: arquivo vendorizado igual ao registro (vendor/README.md) e saída igual à do npm:mjml-browser 4.18.0 nos
// fixtures (scripts/gerar-fixtures-mjml.ts); mj-include; medição do teto de 50 KB. Sem rede:
//   deno test --allow-read supabase/functions/mw-email-template/
import { assert, assertEquals } from "jsr:@std/assert@1";
import { compileMjml, hasInclude, MAX_MJML_BYTES } from "./mjml.ts";
import { sanitizeEmail, toPlainText } from "./sanitize.ts";

const VENDOR_SHA256 = "34e5ebcc391a812102698ac03b28b1f8ca8a16cc6223d1e6405156740d37300d";
const VENDOR_BYTES = 1_258_068;
const FIXTURES = ["pequeno", "medio", "grande", "raw"];
const ASSET = "https://SEU_PROJECT_REF.supabase.co/storage/v1/object/public/mw-email-assets/";

// o autocrlf do repo pode trazer CRLF no checkout: compara com LF, como a regra de deploy da Operação
function withoutCr(bytes: Uint8Array): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(bytes.byteLength);
  let n = 0;
  for (let i = 0; i < bytes.byteLength; i++) {
    if (bytes[i] === 0x0d && bytes[i + 1] === 0x0a) continue;
    out[n++] = bytes[i];
  }
  return out.slice(0, n);
}
const lf = (s: string) => s.replaceAll("\r\n", "\n");
const read = (name: string) => Deno.readTextFile(new URL(`./fixtures/mjml/${name}`, import.meta.url));

Deno.test("vendorizado: sha256 e tamanho do registro", async () => {
  const bytes = withoutCr(await Deno.readFile(new URL("./vendor/mjml-browser-4.18.0.mjs", import.meta.url)));
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  assertEquals([...digest].map((b) => b.toString(16).padStart(2, "0")).join(""), VENDOR_SHA256);
  assertEquals(bytes.byteLength, VENDOR_BYTES);
});

for (const name of FIXTURES) {
  Deno.test(`igualdade com o npm:mjml-browser 4.18.0: ${name}`, async () => {
    const compiled = compileMjml(lf(await read(`${name}.mjml`)));
    assert(compiled.ok);
    assertEquals(compiled.warnings, []);
    assertEquals(compiled.html, lf(await read(`${name}.npm.html`)));
  });
}

Deno.test("mj-include detectado; erro do modo soft vira aviso com linha", () => {
  assert(hasInclude(`<mjml><mj-body><mj-include path="./x.mjml" /></mj-body></mjml>`));
  assert(hasInclude(`<MJ-INCLUDE path="x"/>`));
  assert(!hasInclude(`<mjml><mj-body><mj-text>mj-include no texto</mj-text></mj-body></mjml>`));
  const compiled = compileMjml(`<mjml><mj-body><mj-section><mj-column>\n<mj-text foo="bar">x</mj-text>` +
    `</mj-column></mj-section></mj-body></mjml>`);
  assert(compiled.ok);
  assertEquals(compiled.warnings.length, 1);
  assertEquals(compiled.warnings[0].type, "mjml");
  assertEquals(compiled.warnings[0].line, 2);
});

// teto de 50 KB (B5.3c, D4): MJML no limite, compilar e, se o HTML couber em 1 MB, sanear e gerar a parte texto.
// Medição informativa: imprime p50 e p95 e não reprova por tempo (o tempo local varia com a carga da máquina, de
// 207 a 888 ms de p95 nas rodadas de 08/10); o limite que vale é o da Edge, conferido na prova-b5-3c.ts (2 s)
Deno.test("medição informativa: MJML de 50 KB", async () => {
  const section = await read("grande.mjml").then(lf).then((s) => s.slice(s.indexOf("<mj-section"), s.indexOf("</mj-body>")));
  const one = section.slice(0, section.indexOf("</mj-section>") + "</mj-section>".length);
  const head = `<mjml><mj-body>`;
  const tail = `</mj-body></mjml>`;
  let n = 1;
  while (new TextEncoder().encode(head + one.repeat(n + 1) + tail).byteLength <= MAX_MJML_BYTES) n++;
  const source = head + one.repeat(n) + tail;
  const runs = 20;
  const compileMs: number[] = [];
  const totalMs: number[] = [];
  let htmlBytes = 0;
  for (let i = 0; i < runs; i++) {
    const t0 = performance.now();
    const compiled = compileMjml(source);
    const t1 = performance.now();
    assert(compiled.ok);
    htmlBytes = new TextEncoder().encode(compiled.html).byteLength;
    if (htmlBytes <= 1_048_576) toPlainText(sanitizeEmail(compiled.html, ASSET));
    compileMs.push(t1 - t0);
    totalMs.push(performance.now() - t0);
  }
  const at = (ms: number[], q: number) => [...ms].sort((a, b) => a - b)[Math.min(runs - 1, Math.floor(q * runs))];
  console.log(`MJML ${new TextEncoder().encode(source).byteLength} B (${n} seções), HTML ${htmlBytes} B` +
    `${htmlBytes > 1_048_576 ? " (acima de 1 MB: 422 sem sanear)" : ""}; compilar p50 ${at(compileMs, 0.5).toFixed(0)}` +
    ` ms, p95 ${at(compileMs, 0.95).toFixed(0)} ms; caminho inteiro p50 ${at(totalMs, 0.5).toFixed(0)} ms, p95 ` +
    `${at(totalMs, 0.95).toFixed(0)} ms (informativo)`);
});
