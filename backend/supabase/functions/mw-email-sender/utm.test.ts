// B16: UTM automática no e-mail (deno test supabase/functions/mw-email-sender/). As mesmas regras do manywolf.utm_apply
// (supabase/tests/b16_utm.sql, item a), com os mesmos exemplos; a UTM entra depois do renderHtml e do renderText e antes
// do rodapé (o descadastro nunca é tocado); payload sem utm = e-mail igual ao de antes.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { type Batch, buildEmails, estimatedBytes, type Links, parseBatch } from "./message.ts";
import { parseUtm, type Utm, utmHtml, utmText, utmUrl } from "./utm.ts";

const FRONT = "https://wolflowv1.lovable.app";
const UNSUB = "https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-email-unsubscribe";
const LINKS: Links = { front: FRONT, unsubscribe: UNSUB };
const OWN = [FRONT, UNSUB];
const CAMP = "11111111-1111-4111-8111-111111111111";
const U: Utm = { source: "whatsapp", medium: "grupo-vip", campaign: "c", content: null, skipHosts: [] };
const Q = "utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=c&utm_content=link-1";

Deno.test("B16 utmUrl: as regras do utm_apply, com os exemplos do b16_utm.sql", () => {
  const cases: [string, string, Partial<Utm>?, number?][] = [
    ["https://loja.com.br/oferta", `https://loja.com.br/oferta?${Q}`],
    ["https://loja.com.br/p?cor=azul&cor=verde", `https://loja.com.br/p?cor=azul&cor=verde&${Q}`],
    ["https://loja.com.br/p?", `https://loja.com.br/p?${Q}`],
    ["https://loja.com.br/p?x=1#preco?y=2", `https://loja.com.br/p?x=1&${Q}#preco?y=2`],
    ["http://loja.com.br", `http://loja.com.br?${Q.replace("link-1", "link-3")}`, {}, 3],
    ["https://loja.com.br/?UTM_Source=ig", "https://loja.com.br/?UTM_Source=ig"],
    ["https://loja.com.br/#utm_campaign=x", "https://loja.com.br/#utm_campaign=x"],
    ["mailto:a@loja.com.br", "mailto:a@loja.com.br"],
    ["ftp://loja.com.br/a", "ftp://loja.com.br/a"],
    [`https://loja.com.br/${"a".repeat(2000)}`, `https://loja.com.br/${"a".repeat(2000)}`],
    ["https://abc.supabase.co/functions/v1/mw-link/AbCdEfGhIj", "https://abc.supabase.co/functions/v1/mw-link/AbCdEfGhIj"],
    ["https://wa.me/5581999999999", "https://wa.me/5581999999999"],
    ["https://chat.whatsapp.com/AbC", "https://chat.whatsapp.com/AbC"],
    ["https://api.whatsapp.com/send?phone=1", "https://api.whatsapp.com/send?phone=1"],
    ["https://bit.ly/xyz", "https://bit.ly/xyz"],
    ["https://www.bit.ly/xyz", "https://www.bit.ly/xyz"],
    ["https://tinyurl.com/xyz", "https://tinyurl.com/xyz"],
    ["https://linktr.ee/loja", "https://linktr.ee/loja"],
    ["https://notbit.ly/a", `https://notbit.ly/a?${Q}`],
    ["https://links.loja.com.br/a", "https://links.loja.com.br/a", { skipHosts: ["links.loja.com.br"] }],
    ["https://loja.com.br", `https://loja.com.br?${Q.replace("link-1", "banner")}`, { content: "banner" }],
    // nossos: o front inteiro (descadastro) e a Edge de descadastro
    [`${FRONT}/descadastro?t=abc`, `${FRONT}/descadastro?t=abc`],
    [`${UNSUB}?t=abc`, `${UNSUB}?t=abc`],
  ];
  for (const [url, want, extra, pos] of cases) {
    assertEquals(utmUrl(url, { ...U, ...extra }, pos ?? 1, OWN), want, url);
  }
});

// a posição conta todo href http/https (o que fica sem UTM também conta; mailto não), como a posição do WhatsApp
Deno.test("B16 utmHtml: só href http/https de <a>, numerados na ordem, & como &amp;, utm_ existente intacto", () => {
  const html = '<p><a href="https://loja.com.br/a?x=1&amp;y=2">A</a> <a class="b" href=\'https://loja.com.br/b#topo\'>B</a> ' +
    '<a href="mailto:a@b.com">M</a> <a href="https://loja.com.br/c?utm_medium=x">C</a> <img src="https://loja.com.br/i.png"> ' +
    `<a href="https://wa.me/1">W</a> <a href="https://loja.com.br/d">D</a></p>`;
  const q = (n: number) => Q.replace("link-1", `link-${n}`).replaceAll("&", "&amp;");
  assertEquals(utmHtml(html, U, OWN),
    `<p><a href="https://loja.com.br/a?x=1&amp;y=2&amp;${q(1)}">A</a> <a class="b" href='https://loja.com.br/b?${q(2)}#topo'>B</a> ` +
      '<a href="mailto:a@b.com">M</a> <a href="https://loja.com.br/c?utm_medium=x">C</a> <img src="https://loja.com.br/i.png"> ' +
      `<a href="https://wa.me/1">W</a> <a href="https://loja.com.br/d?${q(5)}">D</a></p>`);
});

Deno.test("B16 utmText: os links da parte texto, numerados, sem a pontuação do fim", () => {
  const text = "Veja https://loja.com.br/a, e (https://loja.com.br/b). Fale: https://wa.me/1";
  const q = (n: number) => Q.replace("link-1", `link-${n}`);
  assertEquals(utmText(text, U, OWN),
    `Veja https://loja.com.br/a?${q(1)}, e (https://loja.com.br/b?${q(2)}). Fale: https://wa.me/1`);
});

Deno.test("B16 parseUtm: ausente ou null = sem UTM; fora do contrato = inválido", () => {
  assertEquals(parseUtm(undefined), null);
  assertEquals(parseUtm(null), null);
  assertEquals(parseUtm({ source: "wolflow", medium: "email", campaign: "lancamento-nov", content: null,
    skip_hosts: ["links.loja.com.br"] }), { source: "wolflow", medium: "email", campaign: "lancamento-nov", content: null,
      skipHosts: ["links.loja.com.br"] });
  for (const bad of [{}, { source: "Wolf Flow", medium: "email", campaign: "c" }, { source: "a", medium: "b" }, "x",
    { source: "a", medium: "b", campaign: "c", content: 1 }, { source: "a", medium: "b", campaign: "c", skip_hosts: [1] }]) {
    assertEquals(parseUtm(bad), undefined, JSON.stringify(bad));
  }
});

// payload do claim como o sender.test.ts monta, com links no modelo e uma variável com link. No HTML a variável nunca
// fica dentro de link (o validador do modelo só a aceita em texto, alt e title: mw-email-template/variables.ts:5): ali
// ela sai como texto e não ganha UTM; na parte texto ela vira link e ganha, depois da troca
function payload(extra: Record<string, unknown> = {}) {
  return {
    status: "claimed",
    campaign_id: CAMP,
    batch_no: 1,
    idempotency_key: `mw-camp-${CAMP}-1`,
    attempts: 0,
    from: { name: "Loja", local: "ofertas", domain: "news.loja.com.br" },
    reply_to: null,
    subject: "Oferta",
    preheader: null,
    html: '<html><body><p><a href="https://loja.com.br/a">A</a> Site: {{custom.site}}</p></body></html>',
    text: "Veja https://loja.com.br/a e {{custom.site}}",
    company_address: "Rua A, 10, Recife",
    recipients: [0, 1].map((i) => ({
      id: `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`,
      position: i,
      email: `p${i}@example.com`,
      first_name: null,
      name: null,
      custom: { site: { type: "text", value: `https://cliente${i}.com.br/?a=1&b=2` } },
      unsubscribe_token: String(i + 1).repeat(64).slice(0, 64),
    })),
    ...extra,
  };
}
const EMAIL_UTM = { source: "wolflow", medium: "email", campaign: "lancamento-nov", content: null, skip_hosts: [] };

Deno.test("B16 buildEmails: UTM depois das variáveis e antes do rodapé; descadastro intacto; repetição igual", () => {
  const batch = parseBatch(payload({ utm: EMAIL_UTM }), CAMP) as Batch;
  assert(batch !== null);
  const [a, b] = buildEmails(batch, "Loja", LINKS);
  const q = (n: number) => `utm_source=wolflow&utm_medium=email&utm_campaign=lancamento-nov&utm_content=link-${n}`;
  assert(a.html.includes(`<a href="https://loja.com.br/a?${q(1).replaceAll("&", "&amp;")}">A</a>`), a.html);
  // no HTML a variável sai como texto escapado, sem UTM; na parte texto, já trocada, ganha a UTM por destinatário
  assert(a.html.includes("Site: https://cliente0.com.br/?a=1&amp;b=2</p>"), a.html);
  assert(a.text.startsWith(`Veja https://loja.com.br/a?${q(1)} e https://cliente0.com.br/?a=1&b=2&${q(2)}`), a.text);
  assert(b.text.startsWith(`Veja https://loja.com.br/a?${q(1)} e https://cliente1.com.br/?a=1&b=2&${q(2)}`), b.text);
  // rodapé: o link de descadastro sem UTM, no HTML e no texto
  const page = `${FRONT}/descadastro?t=${"1".repeat(64)}`;
  assert(a.html.includes(`<a href="${page}" style=`), "descadastro no HTML");
  assert(a.text.endsWith(`Descadastrar: ${page}\n`), "descadastro no texto");
  assert(!a.html.includes(`${page}&`) && !a.html.includes(`${page}?utm`), "descadastro sem UTM");
  // retry: o mesmo payload dá o mesmo corpo
  const again = buildEmails(parseBatch(payload({ utm: EMAIL_UTM, status: "retry" }), CAMP) as Batch, "Loja", LINKS);
  assertEquals(JSON.stringify(again), JSON.stringify([a, b]));
});

Deno.test("B16 sem utm no payload (ou null, ou o lote do envio de teste): o mesmo e-mail de antes", () => {
  const before = buildEmails(parseBatch(payload(), CAMP) as Batch, "Loja", LINKS);
  const nulled = buildEmails(parseBatch(payload({ utm: null }), CAMP) as Batch, "Loja", LINKS);
  assertEquals(JSON.stringify(nulled), JSON.stringify(before));
  assert(!before[0].html.includes("utm_") && !before[0].text.includes("utm_"));
  // o envio de teste monta o Batch sem o campo utm (mw-email-send-test/handler.ts): sem UTM
  const testBatch = { ...(parseBatch(payload(), CAMP) as Batch) };
  delete (testBatch as { utm?: unknown }).utm;
  assert(!buildEmails(testBatch, "Loja", LINKS)[0].html.includes("utm_"));
  // utm fora do contrato: lote inválido
  assertEquals(parseBatch(payload({ utm: { source: "Wolf" } }), CAMP), null);
});

Deno.test("B16 estimatedBytes: conta o acréscimo da UTM e cobre o que o buildEmails gera", () => {
  const plain = parseBatch(payload(), CAMP) as Batch;
  const withUtm = parseBatch(payload({ utm: EMAIL_UTM }), CAMP) as Batch;
  assert(estimatedBytes(withUtm) > estimatedBytes(plain));
  const enc = new TextEncoder();
  const grow = (b: Batch) =>
    buildEmails(b, "Loja", LINKS).reduce((s, e) => s + enc.encode(e.html).length + enc.encode(e.text).length, 0);
  assert(estimatedBytes(withUtm) - estimatedBytes(plain) >= grow(withUtm) - grow(plain));
});

// B16b: utm_id com o código da campanha, com os exemplos do b16b_utm_id.sql (item a)
const UI: Utm = { ...U, id: "w-1a2b3c4d" };
const LONG = `https://loja.com.br/${"a".repeat(1940)}`;

Deno.test("B16b utmUrl: utm_id depois do utm_content e antes do #; utm_id existente intacto; teto com o acréscimo", () => {
  const cases: [string, string, Utm, number?][] = [
    ["https://loja.com.br/a", `https://loja.com.br/a?${Q}&utm_id=w-1a2b3c4d`, UI],
    ["https://loja.com.br/p?x=1#preco", `https://loja.com.br/p?x=1&${Q.replace("link-1", "link-2")}&utm_id=w-1a2b3c4d#preco`,
      UI, 2],
    ["https://loja.com.br/a?utm_id=meu", "https://loja.com.br/a?utm_id=meu", UI],
    ["https://loja.com.br/a?x=1&UTM_ID=meu", "https://loja.com.br/a?x=1&UTM_ID=meu", UI],
    ["https://loja.com.br/a?utm_source=ig", "https://loja.com.br/a?utm_source=ig", UI],
    [LONG, `${LONG}?${Q}`, U],
    [LONG, LONG, UI],
    ["https://loja.com.br/a", `https://loja.com.br/a?${Q}`, U],
  ];
  for (const [url, want, utm, pos] of cases) assertEquals(utmUrl(url, utm, pos ?? 1, OWN), want, url.slice(0, 60));
  // no HTML, com &amp;
  assertEquals(utmHtml('<a href="https://loja.com.br/a">A</a>', UI, OWN),
    `<a href="https://loja.com.br/a?${Q.replaceAll("&", "&amp;")}&amp;utm_id=w-1a2b3c4d">A</a>`);
});

Deno.test("B16b parseUtm: id e-/w-/d- com 8 hex; fora disso, inválido; sem id, como antes", () => {
  for (const id of ["e-0123abcd", "w-ffffffff", "d-00000000"]) {
    assertEquals(parseUtm({ ...EMAIL_UTM, id })?.id, id);
  }
  assertEquals(parseUtm({ ...EMAIL_UTM, id: null })?.id, undefined);
  for (const id of ["x-0123abcd", "e-0123ABCD", "e-0123abc", "e-0123abcde", 1]) {
    assertEquals(parseUtm({ ...EMAIL_UTM, id }), undefined, String(id));
  }
});

Deno.test("B16b buildEmails: o código congelado sai em todo link com UTM, igual na repetição; descadastro sem", () => {
  const utm = { ...EMAIL_UTM, id: "e-11111111" };
  const [a] = buildEmails(parseBatch(payload({ utm }), CAMP) as Batch, "Loja", LINKS);
  const q = (n: number) => `utm_source=wolflow&utm_medium=email&utm_campaign=lancamento-nov&utm_content=link-${n}&utm_id=e-11111111`;
  assert(a.html.includes(`<a href="https://loja.com.br/a?${q(1).replaceAll("&", "&amp;")}">A</a>`), a.html);
  assert(a.text.startsWith(`Veja https://loja.com.br/a?${q(1)} e https://cliente0.com.br/?a=1&b=2&${q(2)}`), a.text);
  assert(!a.text.includes("descadastro?t=" + "1".repeat(64) + "&"), "descadastro sem UTM");
  const again = buildEmails(parseBatch(payload({ utm, status: "retry" }), CAMP) as Batch, "Loja", LINKS);
  assertEquals(JSON.stringify(again[0]), JSON.stringify(a));
  // o teto de memória cobre o acréscimo do utm_id
  const plain = parseBatch(payload(), CAMP) as Batch;
  const withId = parseBatch(payload({ utm }), CAMP) as Batch;
  const enc = new TextEncoder();
  const grow = (b: Batch) =>
    buildEmails(b, "Loja", LINKS).reduce((sum, e) => sum + enc.encode(e.html).length + enc.encode(e.text).length, 0);
  assert(estimatedBytes(withId) - estimatedBytes(plain) >= grow(withId) - grow(plain));
  assert(estimatedBytes(withId) > estimatedBytes(parseBatch(payload({ utm: EMAIL_UTM }), CAMP) as Batch));
});
