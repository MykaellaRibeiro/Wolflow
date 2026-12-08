// B5.3c: variáveis do modelo (desenho §2.4). Gramática e nomes no source com linha e coluna, custom.<chave> do
// workspace, contexto no HTML saneado (texto, alt e title; nunca link, imagem, estilo ou comentário), troca com o
// valor escapado e o texto padrão, regra do first_name e formatos. Sem rede.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { sanitizeEmail } from "./sanitize.ts";
import {
  type Contact,
  missingCustom,
  MSG,
  renderHtml,
  renderText,
  scanHtml,
  scanSource,
  valueOf,
  type VarError,
} from "./variables.ts";

const ASSET = "https://SEU_PROJECT_REF.supabase.co/storage/v1/object/public/mw-email-assets/";
const contact = (over: Partial<Contact> = {}): Contact => ({
  first_name: null,
  name: "Maria Clara Souza",
  email: "maria@example.com",
  custom: {},
  ...over,
});
function failed(r: ReturnType<typeof scanSource>): VarError {
  assert(!r.ok, "esperava recusa");
  return r.err;
}
// HTML como fica depois do saneador, e o mesmo texto como source
const html = (source: string) => scanHtml(sanitizeEmail(source, ASSET), source);

Deno.test("source: variáveis válidas, sem repetir, com as chaves custom", () => {
  const r = scanSource(`Oi {{first_name|"cliente"}} {{name}} {{email}} {{custom.plano}} {{first_name}} ` +
    `{{custom.vence|&quot;logo&quot;}} {{name|""}}`);
  assert(r.ok);
  assertEquals(r.variables, ["first_name", "name", "email", "custom.plano", "custom.vence"]);
  assertEquals(r.customKeys, ["plano", "vence"]);
  assertEquals(scanSource("sem variável"), { ok: true, variables: [], customKeys: [] });
});

Deno.test("source: inválida e desconhecida com linha e coluna", () => {
  assertEquals(failed(scanSource(`linha 1\n  oi {{ first_name }}`)), {
    error: MSG.invalid("{{ first_name }}"),
    line: 2,
    column: 6,
  });
  assertEquals(failed(scanSource(`{{username}}`)), { error: MSG.unknown("{{username}}"), line: 1, column: 1 });
  for (const bad of [`{{first_name|cliente}}`, `{{first_name|"a"b"}}`, `{{first_name|"<b>"}}`, `{{custom.}}`,
    `{{first_name`, `{{first_name|"x\ny"}}`, `{{FIRST_NAME}}`]) {
    assertEquals(failed(scanSource(bad)).error.startsWith("Variável inválida"), true, bad);
  }
  assertEquals(failed(scanSource(`{{custom.${"k".repeat(65)}}}`)).error.startsWith("Variável inválida"), true);
});

Deno.test("source: texto padrão até 100 caracteres (entidades contam como 1)", () => {
  assert(scanSource(`{{name|"${"a".repeat(100)}"}}`).ok);
  assert(scanSource(`{{name|"${"&amp;".repeat(100)}"}}`).ok);
  const raw = `{{name|"${"a".repeat(101)}"}}`;
  assertEquals(failed(scanSource(raw)), { error: MSG.fallback(raw), line: 1, column: 1 });
});

Deno.test("custom.<chave> que não existe no workspace: 422 na 1ª ocorrência", () => {
  const source = `<p>{{custom.plano}}</p>\n<p>{{custom.sumiu|"x"}}</p>`;
  assertEquals(missingCustom(source, ["plano", "sumiu"], new Set(["plano"])), {
    error: MSG.custom("custom.sumiu"),
    line: 2,
    column: 4,
  });
  assertEquals(missingCustom(source, ["plano"], new Set(["plano"])), null);
});

Deno.test("HTML saneado: texto, alt e title aceitos; aspas em atributo viram &quot;", () => {
  const r = html(`<title>{{first_name}}</title><p>Oi {{first_name|"cliente"}}</p>` +
    `<img src="${ASSET}00000000-0000-4000-8000-000000000000.png" alt='Oi {{name|"amigo"}}' title="{{email}}">` +
    `<!--[if mso]><p>{{custom.plano}}</p><![endif]-->`);
  assert(r.ok, JSON.stringify(r));
  assertEquals(r.variables, ["first_name", "name", "email", "custom.plano"]);
});

Deno.test("HTML saneado: link e imagem recusados com a posição no source", () => {
  const cases: [string, string, number, number][] = [
    [`<p>ok {{email}}</p>\n<a href="https://x.example/?e={{email}}">x</a>`, "{{email}}", 2, 31],
    [`<img src="https://x.example/{{name}}.png">`, "{{name}}", 1, 29],
  ];
  for (const [source, raw, line, column] of cases) {
    const r = html(source);
    assert(!r.ok, source);
    assertEquals(r.err, { error: MSG.context(raw), line, column }, source);
  }
});

// o saneador já tira variável de style="" e de <style> ({ fora dos caracteres aceitos; comentário de CSS some); a
// conferência do contexto fica de rede de segurança para o que passar
Deno.test("estilo e comentário: o saneador tira, e o scanHtml recusa se passar", () => {
  for (const source of [`<p style="color:{{custom.cor}}">x</p>`, `<style>.a{color:red}/*{{name}}*/</style><p>x</p>`]) {
    assert(!sanitizeEmail(source, ASSET).includes("{{"), source);
  }
  const cases: [string, string, number, number][] = [
    [`<p style="color:{{custom.cor}}">x</p>`, "{{custom.cor}}", 1, 17],
    [`<style>.a{color:red}/*{{name}}*/</style><p>x</p>`, "{{name}}", 1, 23],
    [`<p>x</p><!-- {{email}} -->`, "{{email}}", 1, 14],
  ];
  for (const [source, raw, line, column] of cases) {
    const r = scanHtml(source, source);
    assert(!r.ok, source);
    assertEquals(r.err, { error: MSG.context(raw), line, column }, source);
  }
});

Deno.test("HTML saneado: alt com aspas que o MJML quebrou vira variável inválida", () => {
  // o MJML não escapa aspas: alt='Oi {{first_name|"amigo"}}' sai alt="Oi {{first_name|"amigo"}}"
  const source = `<mj-image alt='Oi {{first_name|"amigo"}}' />`;
  const broken = `<img alt="Oi {{first_name|"amigo"}}" src="${ASSET}00000000-0000-4000-8000-000000000000.png">`;
  const r = scanHtml(sanitizeEmail(broken, ASSET), source);
  assert(!r.ok);
  assert(r.err.error.startsWith("Variável inválida: {{first_name|"), r.err.error);
  assertEquals([r.err.line, r.err.column], [1, 19]);
});

Deno.test("valor: first_name cai para a 1ª palavra do name; formatos do custom pelo tipo", () => {
  assertEquals(valueOf("first_name", contact()), "Maria");
  assertEquals(valueOf("first_name", contact({ first_name: " Mari " })), "Mari");
  assertEquals(valueOf("first_name", contact({ name: null })), "");
  assertEquals(valueOf("first_name", null), "");
  const c = contact({
    custom: {
      n: { type: "number", value: 1234.5 },
      neg: { type: "number", value: -1234567 },
      d: { type: "date", value: "2026-10-08" },
      b: { type: "boolean", value: true },
      f: { type: "boolean", value: false },
      t: { type: "text", value: "Ouro" },
      vazio: { type: "text", value: null },
    },
  });
  assertEquals(
    ["n", "neg", "d", "b", "f", "t", "vazio", "ausente"].map((k) => valueOf(`custom.${k}`, c)),
    ["1.234,5", "-1.234.567", "08/10/2026", "sim", "não", "Ouro", "", ""],
  );
});

Deno.test("troca no HTML: valor escapado, texto padrão como está, nos dois delimitadores", () => {
  const clean = sanitizeEmail(
    `<p>Oi {{first_name|"cliente & cia"}}, {{custom.plano|"seu plano"}}</p>` +
      `<img src="${ASSET}00000000-0000-4000-8000-000000000000.png" alt='{{name|"amigo"}}'>`,
    ASSET,
  );
  const evil = contact({ first_name: `<b>"x'&`, name: `"><script>` });
  const out = renderHtml(clean, evil);
  assert(out.includes(`<p>Oi &lt;b&gt;&quot;x&#39;&amp;, seu plano</p>`), out);
  assert(out.includes(`alt="&quot;&gt;&lt;script&gt;"`), out);
  const empty = renderHtml(clean, null);
  assert(empty.includes(`<p>Oi cliente &amp; cia, seu plano</p>`), empty);
  assert(empty.includes(`alt="amigo"`), empty);
});

Deno.test("troca no texto: valor e texto padrão crus", () => {
  assertEquals(renderText(`Oi {{first_name|"cliente & cia"}} ({{email}})`, contact({ email: "a<b>@x.co" })),
    "Oi Maria (a<b>@x.co)");
  assertEquals(renderText(`Oi {{first_name|"cliente & cia"}} ({{email}})`, null), "Oi cliente & cia ()");
});
