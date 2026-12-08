// deno test --allow-read supabase/functions/mw-email-template/outer-bg.test.ts: o fundo de fora da peça (B35), sem rede
import { assert, assertEquals } from "jsr:@std/assert@1";
import { clearOuterBackground } from "./outer-bg.ts";
import { MAX_NESTING } from "./sanitize.ts";

// LF: o checkout no Windows grava o fixture com CRLF
const marka = Deno.readTextFileSync(new URL("./fixtures/html/marka-fundo.html", import.meta.url)).replaceAll(String.fromCharCode(13, 10), String.fromCharCode(10));
// a peça (a tabela de 600 com tudo dentro), do 1º <table width="600" até o fim dela
const piece = (html: string) => {
  const start = html.indexOf('<table role="presentation" width="600"');
  return html.slice(start, html.indexOf("</table>\n</td>\n</tr>\n</table>\n</div>", start));
};

Deno.test("B35 Marka: sai o cinza do <body>, do <div>, da tabela e da célula de fora e o <v:background>; o creme de dentro fica igual", () => {
  const out = clearOuterBackground(marka);
  assert(out !== null);
  assertEquals(out.includes("#444444"), false, out);
  assertEquals(out.includes("v:background"), false);
  assertEquals(piece(out), piece(marka));
  assert(piece(marka).includes("#f5efe3") && piece(marka).includes("#e8dcc8"));
  // o resto das tags de fora fica (margem, largura, alinhamento)
  assert(out.includes('<body style="margin:0;padding:0">'), out);
  assert(out.includes('<div style="width:100%">'), out);
  assert(out.includes('<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">'), out);
  assert(out.includes('<td align="center" style="padding:0">'), out);
  // 2ª vez: nada a tirar
  assertEquals(clearOuterBackground(out), null);
});

Deno.test("B35: HTML sem fundo de fora não muda", () => {
  const sem = marka.replaceAll(' bgcolor="#444444"', "").replaceAll("background-color:#444444;", "")
    .replace("background:#444444;", "").replace(/<!--\[if gte mso 9\]>[\s\S]*?<!\[endif\]-->\n/, "");
  assertEquals(sem.includes("#444444"), false);
  assertEquals(clearOuterBackground(sem), null);
});

Deno.test("B35: peça com o bloco principal em width 100% (sem bloco de largura fixa com fundo próprio) não muda", () => {
  const cheia = `<html><body style="background-color:#444444"><table width="100%" bgcolor="#f5efe3"><tr><td>` +
    `<p>Conteúdo</p></td></tr></table></body></html>`;
  assertEquals(clearOuterBackground(cheia), null);
  // o 100% com a cor da marca e um 600 de dentro SEM fundo próprio: a cor de fora aparece na peça, não mexe
  const semFundo = `<html><body><table width="100%" bgcolor="#f5efe3"><tr><td><table width="600"><tr><td>Oi</td></tr>` +
    `</table></td></tr></table></body></html>`;
  assertEquals(clearOuterBackground(semFundo), null);
});

Deno.test("B35: sem onde a peça começa com segurança, não mexe", () => {
  const casos = [
    // sem <body>
    `<div style="background-color:#444444"><table width="600" bgcolor="#fff"><tr><td>x</td></tr></table></div>`,
    // wrapper com largura que não é 100%
    `<body bgcolor="#444"><div style="width:90%;background-color:#444"><table width="600" bgcolor="#fff"><tr><td>x</td></tr></table></div></body>`,
    // largura fora da faixa de peça (300 px)
    `<body bgcolor="#444"><table width="300" bgcolor="#fff"><tr><td>x</td></tr></table></body>`,
    // peça dentro de algo que não é wrapper (<p>)
    `<body bgcolor="#444"><p><span><table width="600" bgcolor="#fff"><tr><td>x</td></tr></table></span></p></body>`,
    // aninhamento acima do teto do saneador
    `<body bgcolor="#444">${"<div>".repeat(MAX_NESTING + 2)}<table width="600" bgcolor="#fff"><tr><td>x</td></tr></table></body>`,
  ];
  for (const html of casos) assertEquals(clearOuterBackground(html), null, html.slice(0, 80));
});

Deno.test("B35: max-width em px também marca a peça; o atributo background do <body> sai; o <v:background> autofechado sai", () => {
  const html = `<body background="https://x.com/f.png" style="background:#222"><!--[if gte mso 9]><v:background fill="t" />` +
    `<![endif]--><div style="max-width:640px;margin:0 auto;background-color:#ffffff">x</div></body>`;
  assertEquals(clearOuterBackground(html),
    `<body><!--[if gte mso 9]><![endif]--><div style="max-width:640px;margin:0 auto;background-color:#ffffff">x</div></body>`);
});
