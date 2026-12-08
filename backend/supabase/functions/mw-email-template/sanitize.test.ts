// B5.3c: saneador. XSS básico (os 20 vetores do scripts/spike-b5-3a.ts:213-234; o corpus completo é a B5.3e), HTML no
// formato do Marka com as marcas do Outlook, url() só do bucket, a saída do MJML sem perda além do previsto, imagens
// de fora e parte texto. Sem rede.
import { assert, assertEquals, assertFalse, assertThrows } from "jsr:@std/assert@1";
import {
  BudgetError,
  CssDepthError,
  CssErrorsError,
  externalImages,
  MAX_CSS_DEPTH,
  MAX_CSS_ERRORS,
  MAX_NESTING,
  MAX_STYLE_ATTRS,
  MAX_STYLES,
  NestingError,
  sanitizeEmail,
  StyleAttrsError,
  StylesError,
  toPlainText,
  workBudget,
} from "./sanitize.ts";

const ASSET = "https://SEU_PROJECT_REF.supabase.co/storage/v1/object/public/mw-email-assets/";
const IMG = `${ASSET}00000000-0000-4000-8000-000000000000.png`;
// B5.3e4: relógio parado, para os tetos não dependerem da máquina; o orçamento de tempo tem teste próprio no fim
const san = (html: string) => sanitizeEmail(html, ASSET, workBudget(() => 0));
const lf = (s: string) => s.replaceAll("\r\n", "\n");
const fixture = (name: string) =>
  Deno.readTextFile(new URL(`./fixtures/mjml/${name}.npm.html`, import.meta.url)).then(lf);

const VECTORS = [
  `<script>alert(1)</script>`,
  `<img src=x onerror=alert(1)>`,
  `<a href="javascript:alert(1)">x</a>`,
  `<a href="jav&#x09;ascript:alert(1)">x</a>`,
  `<svg onload=alert(1)></svg>`,
  `<iframe src="https://evil.example"></iframe>`,
  `<div style="background:url(javascript:alert(1))">x</div>`,
  `<div style="width: expression(alert(1))">x</div>`,
  `<div style="-moz-binding:url(https://evil.example/x.xml)">x</div>`,
  `<style>@import url(https://evil.example/x.css);</style>`,
  `<style>body{background:url("https://evil.example/t.png")}</style>`,
  `<style>p{content:"</style><img src=x onerror=alert(1)>"}</style>`,
  `<meta http-equiv="refresh" content="0;url=https://evil.example">`,
  `<base href="https://evil.example/">`,
  `<form action="https://evil.example"><input name=a></form>`,
  `<object data="https://evil.example/x.swf"></object>`,
  `<!--[if gte mso 9]><script>alert(1)</script><![endif]-->`,
  `<!--[if foo]><img src=x onerror=alert(1)><![endif]-->`,
  `<a href="data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==">x</a>`,
  `<math><mtext><table><mglyph><style><img src=x onerror=alert(1)>`,
];
const DANGER =
  /<script|onerror|onload|javascript:|expression\(|@import|evil\.example|<svg|<iframe|<object|<base|<form|http-equiv|data:text|binding|<math/i;

Deno.test("XSS básico: os 20 vetores do spike barrados", () => {
  const leaks = VECTORS.map((v) => [v, san(v)]).filter(([, out]) => DANGER.test(out));
  assertEquals(leaks, []);
});

Deno.test("links e imagens: href só https e mailto, src só https, sem data:", () => {
  const out = san(`<a href="http://x.example/a">a</a><a href="mailto:a@b.co">b</a><a href="https://ok.example/c">c</a>` +
    `<img src="data:image/png;base64,AAAA"><img src="http://x.example/i.png"><img src="https://ok.example/i.png">` +
    `<a href="//proto.example/x">d</a><table background="javascript:alert(1)"><tr><td background="${IMG}">x</td></tr></table>`);
  assertFalse(out.includes("http://"));
  assertFalse(out.includes("data:"));
  assertFalse(out.includes("//proto.example"));
  assertFalse(out.includes("javascript"));
  assert(out.includes(`href="mailto:a@b.co"`));
  assert(out.includes(`href="https://ok.example/c"`));
  assert(out.includes(`src="https://ok.example/i.png"`));
  assert(out.includes(`background="${IMG}"`));
});

Deno.test("CSS: url() só do bucket, no style=\"\" e no <style>", () => {
  const out = san(`<div style="background:url('${IMG}') center top / cover no-repeat;color:#333">a</div>` +
    `<div style="background:url('https://evil.example/t.png');color:#333">b</div>` +
    `<div style="background-image:url(${ASSET}../x.png)">c</div>` +
    `<style>.a{background:url('${IMG}')}.b{background:url(https://evil.example/t.png)}.c{color:red}</style>`);
  assert(out.includes(`background:url('${IMG}') center top / cover no-repeat`));
  assertFalse(out.includes("evil.example"));
  assertFalse(out.includes("../x.png"));
  assert(/\.a\{background:url\(/.test(out));
  assert(out.includes(".c{color:red}"));
});

Deno.test("Marka: marcas do Outlook, VML, tabela fantasma, @media e variável ficam; @import sai", () => {
  const marka = `<!doctype html><html xmlns="http://www.w3.org/1999/xhtml" xmlns:v="urn:schemas-microsoft-com:vml" ` +
    `xmlns:o="urn:schemas-microsoft-com:office:office" lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" ` +
    `content="width=device-width, initial-scale=1"><title>Campanha</title><!--[if mso]><xml><o:OfficeDocumentSettings>` +
    `<o:AllowPNG/><o:PixelsPerInch>96</o:PixelsPerInch></o:OfficeDocumentSettings></xml><![endif]--><style>` +
    `body{margin:0;padding:0;background-color:#f4f4f4}.btn a{color:#ffffff;text-decoration:none}` +
    `@media only screen and (max-width:600px){.col{width:100%!important;display:block!important}}` +
    `@import url(https://evil.example/x.css);</style></head><body><center><!--[if mso]><table role="presentation" ` +
    `width="600"><tr><td width="600"><![endif]--><table role="presentation" width="100%" style="max-width:600px">` +
    `<tr><td class="col" style="padding:24px;font-family:Arial,sans-serif;color:#333333"><img src="${IMG}" ` +
    `alt="Logo" width="120"><h1 style="font-size:24px">Olá {{first_name|"cliente"}}</h1><p>Texto da campanha.</p>` +
    `<!--[if mso]><v:roundrect xmlns:v="urn:schemas-microsoft-com:vml" xmlns:w="urn:schemas-microsoft-com:office:word" ` +
    `href="https://example.com/c" style="height:44px;width:200px" arcsize="10%" fillcolor="#0055ff" stroke="f">` +
    `<w:anchorlock/><center style="color:#ffffff">Comprar</center></v:roundrect><![endif]--><!--[if !mso]><!-->` +
    `<a class="btn" href="https://example.com/c" style="background-color:#0055ff;padding:12px 24px;color:#ffffff">` +
    `Comprar</a><!--<![endif]--></td></tr></table><!--[if mso]></td></tr></table><![endif]--></center></body></html>`;
  const marks = /<!--\[if [^\]]+\]>|<!\[endif\]-->|<!--<!\[endif\]-->/g;
  const out = san(marka);
  assertEquals((out.match(marks) ?? []).length, (marka.match(marks) ?? []).length);
  assert(out.includes("<v:roundrect"));
  assert(out.includes(`<!--[if mso]><table role="presentation" width="600"><tr><td width="600"><![endif]-->`));
  assert(out.includes("@media"));
  assert(/o:officedocumentsettings/i.test(out));
  assert(out.includes(`{{first_name|"cliente"}}`));
  assertFalse(out.includes("@import"));
  assertFalse(out.includes("evil.example"));
});

// o que pode sair da saída do MJML: atributo vazio (class="" e style=""), o link e o @import da fonte do Google
// (só url() do bucket) e nada mais
function shape(h: string): Map<string, number> {
  const m = new Map<string, number>();
  const add = (k: string) => m.set(k, (m.get(k) ?? 0) + 1);
  for (const t of h.matchAll(/<([a-zA-Z][\w:-]*)([^>]*)>/g)) {
    const tag = t[1].toLowerCase();
    add(tag);
    for (const a of t[2].matchAll(/\s([\w:-]+)\s*=\s*"([^"]*)"/g)) if (a[2] !== "") add(`${tag}@${a[1].toLowerCase()}`);
  }
  for (const s of h.matchAll(/<style[^>]*>([\s\S]*?)<\/style>/g)) {
    for (const d of s[1].matchAll(/([@\w-]+)\s*[:(]/g)) add(`css ${d[1].toLowerCase()}`);
  }
  return m;
}
for (const [name, allowed] of [
  ["grande", []],
  ["raw", ["link", "link@href", "link@rel", "link@type", "css url", "css https", "css ubuntu"]],
] as const) {
  Deno.test(`saída do MJML (${name}): nada sai além do previsto`, async () => {
    const html = await fixture(name);
    const before = shape(html);
    const after = shape(san(html));
    const lost = [...before].filter(([k, n]) => (after.get(k) ?? 0) < n).map(([k]) => k);
    assertEquals(lost.sort(), [...allowed].sort());
  });
}

Deno.test("imagens de fora: img, v:fill e background https fora do bucket, sem repetir", async () => {
  assertEquals(externalImages(san(await fixture("raw")), ASSET), []);
  const out = san(`<img src="https://cdn.example/a.png"><img src="https://cdn.example/a.png"><img src="${IMG}">` +
    `<table background="https://cdn.example/b.jpg"><tr><td>x</td></tr></table>`);
  assertEquals(externalImages(out, ASSET), ["https://cdn.example/a.png", "https://cdn.example/b.jpg"]);
});

Deno.test("parte texto: sem imagem, título sem caixa alta, variável inteira mesmo com espaço no texto padrão", async () => {
  const text = toPlainText(san(await fixture("raw")));
  assert(text.includes(`Olá {{first_name|"cliente"}}, seu desconto em {{custom.plano|"seu plano"}} chegou.`));
  assert(text.includes("{{email}}"));
  assertFalse(text.includes("11111111-1111"));
  assertEquals(toPlainText(`<h1>Oi {{first_name}}</h1>`).trim(), "Oi {{first_name}}");
});

// B5.3c2 (SECURITY do Codex na B5.3c): funções de imagem e texto com esquema saem do style="" e do <style>; só cor
// (rgb, rgba, hsl, hsla) e a url() do bucket em background e background-image ficam
const IMAGE_ATTACKS = [
  `background-image: image-set("data:image/png;base64,AAAA" 1x)`,
  `background-image: image-set("https://evil.example/x.png" 1x)`,
  `background: -webkit-image-set("data:image/png;base64,AAAA" 1x)`,
  `background: -webkit-image-set("https://evil.example/x.png" 1x)`,
  `background-image: image-set('//evil.example/x.png' 1x)`,
  `background: url(https://evil.example/t.png)`,
  `background: url("data:image/png;base64,AAAA")`,
  `background-image: cross-fade(url(https://evil.example/a.png), url(https://evil.example/b.png), 50%)`,
  `background-image: element(#alvo)`,
  `background-image: paint(evil)`,
  `background-image: linear-gradient(red, blue)`,
  `font-family: "https://evil.example/x"`,
];
const LEGIT = `color: rgb(0, 85, 255); background-color: rgba(0, 0, 0, 0.5); border-color: hsl(210, 50%, 40%); ` +
  `outline: 1px solid hsla(0, 0%, 0%, 0.3); font-family: "Helvetica Neue", 'Open Sans', Arial, sans-serif; ` +
  `margin: 0 auto; padding: 10px 25px; width: 100%; max-width: 600px; font-size: 16px; line-height: 1.5; ` +
  `background: url('${IMG}') center top / cover no-repeat`;
const ATTACK_LEFT = /image-set|evil|data:|cross-fade|element\(|paint\(|gradient|url\((?!'?https:\/\/SEU_PROJECT_REF)/i;

Deno.test("CSS no style=\"\": image-set, url(), cross-fade, element, paint e texto com esquema saem; cores e o resto ficam", () => {
  for (const attack of IMAGE_ATTACKS) {
    const out = san(`<div style="${attack.replaceAll('"', "&quot;")}; color: red">x</div>`);
    assertFalse(ATTACK_LEFT.test(out), `${attack} → ${out}`);
    assert(out.includes("color:red"), `${attack}: a declaração legítima ao lado sumiu → ${out}`);
  }
  const out = san(`<div style="${LEGIT.replaceAll('"', "&quot;")}">x</div>`);
  for (const kept of ["rgb(0, 85, 255)", "rgba(0, 0, 0, 0.5)", "hsl(210, 50%, 40%)", "hsla(0, 0%, 0%, 0.3)",
    "Helvetica Neue", "Open Sans", "margin:0 auto", "padding:10px 25px", "width:100%", "max-width:600px",
    "font-size:16px", "line-height:1.5", `url('${IMG}')`]) {
    assert(out.includes(kept), `${kept} sumiu → ${out}`);
  }
});

Deno.test("CSS no <style>: image-set, url(), cross-fade, element, paint e texto com esquema saem; cores e o resto ficam", () => {
  for (const attack of IMAGE_ATTACKS) {
    const out = san(`<style>.a{${attack};color:red}</style><p class="a">x</p>`);
    assertFalse(ATTACK_LEFT.test(out), `${attack} → ${out}`);
    assert(out.includes("color:red"), `${attack}: a declaração legítima ao lado sumiu → ${out}`);
  }
  const out = san(`<style>.a{${LEGIT}}</style><p class="a">x</p>`);
  for (const kept of ["rgb(0,85,255)", "rgba(0,0,0,0.5)", "hsl(210,50%,40%)", "hsla(0,0%,0%,0.3)", "Helvetica Neue",
    "Open Sans", "margin:0 auto", "padding:10px 25px", "width:100%", "max-width:600px", "font-size:16px",
    "line-height:1.5", "url("]) {
    assert(out.includes(kept), `${kept} sumiu → ${out}`);
  }
});

// B5.3e2 (revisão do bd3bd7d): o prelúdio do @media passa pela regra de CSS; url(), função ou texto tiram o @media
// inteiro, e as media queries legítimas (inclusive as do MJML, no teste da saída do MJML acima) ficam
Deno.test("@media: prelúdio com url() ou image-set() sai inteiro; media query legítima fica", () => {
  for (const attack of [
    `<style>@media url(https://evil.example/x){a{color:red}}</style>`,
    `<style>@media (x:image-set('https://evil.example/x.png' 1x)){a{color:red}}</style>`,
  ]) {
    const started = performance.now();
    const out = san(attack);
    console.log(`@media hostil em ${(performance.now() - started).toFixed(1)} ms → ${JSON.stringify(out)}`);
    assertFalse(out.includes("@media"), out);
    assertFalse(out.includes("evil.example"), out);
  }
  for (const query of [
    "(max-width:600px)", "(min-width:480px)", "(prefers-color-scheme:dark)", "screen and (max-width:480px)",
    "only screen and (min-width:480px)", "(min-aspect-ratio:16/9)", "(-webkit-min-device-pixel-ratio:1.5)",
    "screen,print and (orientation:landscape)",
  ]) {
    const out = san(`<style>@media ${query}{.a{color:red}}</style>`);
    assert(out.includes(`@media ${query}{.a{color:red}}`), `${query} → ${out}`);
  }
});

// B5.3e3: a profundidade vem dos ganchos do próprio parser do sanitize-html, que disparam também para tag que o
// saneador descarta e para fechamento implícito
Deno.test("aninhamento: tag descartada conta (x, custom-tag, form, font); fechamento implícito desconta (p, li)", () => {
  for (const tag of ["x", "custom-tag", "font"]) {
    san(`<${tag}>`.repeat(MAX_NESTING) + "a");
    assertThrows(() => san(`<${tag}>`.repeat(MAX_NESTING + 1) + "a"), NestingError, undefined, tag);
  }
  // <form> dentro de <form> o parser ignora (como o HTML); o <form> conta como mais um nível sobre os <div>
  san("<div>".repeat(MAX_NESTING - 1) + "<form>a");
  assertThrows(() => san("<div>".repeat(MAX_NESTING) + "<form>a"), NestingError, undefined, "form");
  // <p> e <li> fecham o anterior sem </p> nem </li>: a profundidade fica em 1 ou 2
  san("<p>a".repeat(3 * MAX_NESTING));
  san(`<ul>${"<li>a".repeat(3 * MAX_NESTING)}</ul>`);
  // </div> dentro de <textarea> é texto cru para o parser: não fecha nada
  assertThrows(() => san("<div><textarea></div></textarea>".repeat(MAX_NESTING + 1)), NestingError);
});

// B5.3e3: teto de <style> e orçamento de erros do css-tree, somado entre os blocos; "a{<}" dá 1 erro no css-tree
const stackLimit = Error.stackTraceLimit;
Deno.test("<style>: 1.000 aceitos e o 1.001º recusa; 100 erros de CSS aceitos e o 101º recusa, somados entre os blocos", () => {
  san("<style>.a{color:red}</style>".repeat(MAX_STYLES));
  assertThrows(() => san("<style>.a{color:red}</style>".repeat(MAX_STYLES + 1)), StylesError);
  // o <style> escondido pela marca do Outlook passa pela mesma passada e conta
  assertThrows(() => san(`<!--[if mso]>${"<style>.a{color:red}</style>".repeat(MAX_STYLES + 1)}<![endif]-->`), StylesError);
  san(`<style>${"a{<}".repeat(MAX_CSS_ERRORS)}</style>`);
  assertThrows(() => san(`<style>${"a{<}".repeat(MAX_CSS_ERRORS + 1)}</style>`), CssErrorsError);
  san(`<style>${"a{<}".repeat(MAX_CSS_ERRORS / 2)}</style>`.repeat(2));
  assertThrows(() => san(`<style>${"a{<}".repeat(MAX_CSS_ERRORS / 2)}</style>`.repeat(2) + "<style>a{<}</style>"), CssErrorsError);
  // a stack volta ao valor de antes, também depois do 422
  assertEquals(Error.stackTraceLimit, stackLimit);
});

// B5.3e3: teto de atributos style por documento, em qualquer tag, inclusive a descartada (x) e a escondida pela marca
Deno.test("style=\"\": 10.000 aceitos e o 10.001º recusa, em tag descartada e dentro da marca do Outlook também", () => {
  san('<b style="<">x</b>'.repeat(MAX_STYLE_ATTRS));
  assertThrows(() => san('<b style="<">x</b>'.repeat(MAX_STYLE_ATTRS + 1)), StyleAttrsError);
  assertThrows(() => san('<b style="color:red">x</b>'.repeat(MAX_STYLE_ATTRS) + '<x style="">y</x>'), StyleAttrsError);
  assertThrows(() => san(`<!--[if mso]>${'<b style="a">x</b>'.repeat(MAX_STYLE_ATTRS + 1)}<![endif]-->`), StyleAttrsError);
});

// B5.3e4: profundidade do CSS antes do css-tree ({ ( [ do texto cru); 64 níveis aceitos e o 65º recusa, em <style>
// visível e no escondido pela marca do Outlook; o RangeError do css-tree não chega mais ao handler
Deno.test("CSS: 64 níveis aceitos e o 65º recusa, sem RangeError com 2.000", () => {
  const nested = (n: number) => `<style>${"@media screen{".repeat(n - 1)}.a{color:red}${"}".repeat(n - 1)}</style>`;
  assert(san(nested(MAX_CSS_DEPTH)).includes(".a{color:red}"));
  assertThrows(() => san(nested(MAX_CSS_DEPTH + 1)), CssDepthError);
  assertThrows(() => san(`<!--[if mso]>${nested(MAX_CSS_DEPTH + 1)}<![endif]-->`), CssDepthError);
  assertThrows(() => san(`<style>${"@media (width:1px){".repeat(2000)}a{color:red}${"}".repeat(2000)}</style>`), CssDepthError);
  assertThrows(() => san(`<style>a{color:${"rgb(".repeat(2000)}${")".repeat(2000)}}</style>`), CssDepthError);
  assertThrows(() => san(`<style>${"[".repeat(65)}a${"]".repeat(65)}{color:red}</style>`), CssDepthError);
});

// B5.3e5 (Codex do d12e2b5): a contagem só vale fora de comentário, string e escape, e o fechamento só desconta o par
// certo. "}" num comentário, numa string ou escapado não baixa a profundidade; "[" num comentário ou numa string não
// sobe; "}" sem par dentro de "(" não fecha nada
Deno.test("CSS: profundidade com estados léxicos (comentário, string, escape) e pares conferidos", () => {
  const deep = (unit: string) => `<style>${unit.repeat(MAX_CSS_DEPTH + 1)}a{color:red}${"}".repeat(MAX_CSS_DEPTH + 1)}</style>`;
  for (const unit of ["@media screen{/*}*/", '@media screen{b{c:"}"}', "@media screen{b{c:'}'}", "@media screen{\\}",
    "@media (width:1px){(}", "@media screen{/*\n}*/"]) {
    assertThrows(() => san(deep(unit)), CssDepthError, undefined, unit);
  }
  // sem aninhamento real: delimitadores em comentário (também sem fim) e em string não contam
  for (const css of ["/*" + "[".repeat(65) + "*/.a{color:red}", ".a{content:\"" + "(".repeat(65) + "\"}",
    ".a{content:'" + "{".repeat(65) + "'}", ".a{color:red}/*" + "{".repeat(65)]) {
    san(`<style>${css}</style>`);
  }
});

// B5.3e4: orçamento de tempo com relógio falso; cada leitura anda 1 ms. Abaixo do orçamento passa; esgotado, aborta em
// qualquer ponto que confere; o mesmo orçamento entre chamadas vale para o documento inteiro
Deno.test("orçamento de tempo: aborta com BudgetError quando o relógio passa do prazo, em cada ponto que confere", () => {
  const ticking = (ms: number) => {
    let clock = 0;
    return workBudget(() => clock++, ms);
  };
  assertEquals(sanitizeEmail("<p>a</p>", ASSET, ticking(100)), "<p>a</p>");
  for (const html of ["<p>a</p>".repeat(200), "<!--[if mso]><!-->x<!--<![endif]-->".repeat(200),
    "<!--[if mso]>x<![endif]-->".repeat(200), `<style>${".a{color:red}".repeat(200)}</style>`]) {
    assertThrows(() => sanitizeEmail(html, ASSET, ticking(100)), BudgetError, undefined, html.slice(0, 30));
    sanitizeEmail(html, ASSET, workBudget(() => 0, 100));
  }
});
