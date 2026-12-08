// deno test supabase/functions/mw-link/handler.test.ts: redirecionamento dos links rastreados (B11), sem rede e sem
// banco: só o destino gravado (nunca parâmetro da URL), só http e https, robô não conta como pessoa, código fora do
// formato não chega ao banco, log sem link, user-agent ou código.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { createHandler, DEFAULT_PUBLIC_BASE, type EntryResult, isBot, publicBase } from "./handler.ts";

const CODE = "AbC123xyz9";
const TARGET = "https://exemplo.com.br/oferta?x=1&y=2";
const BROWSER = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36 ISCA-UA";

function setup(open: (code: string, bot: boolean) => Promise<string | null> = () => Promise.resolve(TARGET)) {
  const calls: [string, boolean][] = [];
  const logs: string[] = [];
  const handler = createHandler({
    open: (code, bot) => (calls.push([code, bot]), open(code, bot)),
    log: (entry) => logs.push(JSON.stringify(entry)),
  });
  const get = (path: string, ua: string | null = BROWSER, method = "GET") =>
    handler(new Request(`https://isca.supabase.co/functions/v1/mw-link/${path}`, {
      method,
      headers: ua === null ? {} : { "user-agent": ua },
    }));
  return { get, calls, logs };
}

Deno.test("pessoa: 302 para o destino gravado, sem cache; o clique conta como pessoa", async () => {
  const t = setup();
  const res = await t.get(CODE);
  assertEquals([res.status, res.headers.get("location"), res.headers.get("cache-control")], [302, TARGET, "no-store"]);
  assertEquals(t.calls, [[CODE, false]]);
});

Deno.test("parâmetro na URL nunca vira destino: o redirecionamento é sempre o gravado", async () => {
  const t = setup();
  for (const q of ["?url=https://evil.com", "?to=https%3A%2F%2Fevil.com", "?redirect=javascript:alert(1)"]) {
    const res = await t.get(`${CODE}${q}`);
    assertEquals([res.status, res.headers.get("location")], [302, TARGET], q);
  }
});

Deno.test("destino fora de http e https (javascript:, data:, ftp:) nunca redireciona: 404", async () => {
  for (const bad of ["javascript:alert(1)", "data:text/html,oi", "ftp://exemplo.com.br/a", "não é url", "//evil.com"]) {
    const t = setup(() => Promise.resolve(bad));
    const res = await t.get(CODE);
    assertEquals([res.status, res.headers.get("location")], [404, null], bad);
  }
});

Deno.test("robô (HEAD, sem Mozilla/, bot, preview, WhatsApp, facebookexternalhit) não conta como pessoa e é redirecionado", async () => {
  const cases: [string | null, string][] = [
    [BROWSER, "HEAD"],
    [null, "GET"],
    ["curl/8.4.0", "GET"],
    ["WhatsApp/2.24.1 A", "GET"],
    ["facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)", "GET"],
    ["Mozilla/5.0 (compatible; Googlebot/2.1)", "GET"],
    ["Mozilla/5.0 (Macintosh) TelegramBot (like TwitterBot)", "GET"],
    ["Mozilla/5.0 link Preview", "GET"],
    ["Mozilla/5.0 WhatsApp", "GET"],
  ];
  for (const [ua, method] of cases) {
    const t = setup();
    const res = await t.get(CODE, ua, method);
    assertEquals([res.status, t.calls], [302, [[CODE, true]]], `${method} ${ua}`);
  }
  assertEquals(isBot(new Request("https://x/", { headers: { "user-agent": BROWSER } })), false);
});

Deno.test("código fora do formato ou caminho a mais: 404 sem chamar o banco", async () => {
  const t = setup();
  for (const path of ["abc", `${CODE}x`, "AbC123xyz!", `${CODE}/extra`, "", `../${CODE}`]) {
    const res = await t.get(path);
    assertEquals(res.status, 404, path);
  }
  assertEquals(t.calls, []);
});

Deno.test("código inexistente: 404; banco com erro: 503; método fora de GET, HEAD, POST e OPTIONS: 405", async () => {
  const none = setup(() => Promise.resolve(null));
  assertEquals((await none.get(CODE)).status, 404);
  const down = setup(() => Promise.reject(Object.assign(new Error(`caiu ${TARGET}`), { code: "PGRST000" })));
  assertEquals((await down.get(CODE)).status, 503);
  const put = setup();
  assertEquals([(await put.get(CODE, BROWSER, "PUT")).status, put.calls], [405, []]);
  // B11h: POST é o modo JSON; sem Origin permitida, 403 sem chamar o banco
  const post = setup();
  assertEquals([(await post.get(CODE, BROWSER, "POST")).status, post.calls], [403, []]);
});

Deno.test("log sem link, user-agent nem código", async () => {
  const t = setup(() => Promise.reject(new Error(`caiu ${TARGET} ${BROWSER}`)));
  await t.get(CODE);
  const ok = setup();
  await ok.get(CODE);
  const logs = [...t.logs, ...ok.logs].join("\n");
  assert(logs.length > 0);
  for (const bait of [TARGET, "exemplo.com.br", "ISCA-UA", CODE]) assertEquals(logs.includes(bait), false, bait);
});

// B11b: a regra de robô é aproximada (decisão da dona de 28/10); estes 2 casos do Codex ficam fixados como são hoje
Deno.test("B11b: métrica aproximada: navegador do app com WhatsApp/ no user-agent conta como robô; prévia com user-agent comum conta como pessoa", async () => {
  const human = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36 WhatsApp/2.24.20";
  const preview = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120 Safari/537.36";
  const t = setup();
  for (const ua of [human, preview]) {
    const res = await t.get(CODE, ua);
    assertEquals([res.status, res.headers.get("location")], [302, TARGET]);
  }
  assertEquals(t.calls, [[CODE, true], [CODE, false]]);
  assertEquals([isBot(new Request("https://x/", { headers: { "user-agent": human } })),
    isBot(new Request("https://x/", { headers: { "user-agent": preview } }))], [true, false]);
});

// B19a: link de entrada dos grupos automáticos (código de 12)
const ENTRY = "EnTr12abcXYZ";
const INVITE_URL = "https://chat.whatsapp.com/SEGREDOconviteABCDEF12";

function entrySetup(openEntry: (code: string, bot: boolean) => Promise<EntryResult | null>) {
  const calls: string[] = [];
  const logs: string[] = [];
  const handler = createHandler({
    open: (code, bot) => (calls.push(`open:${code}:${bot}`), Promise.resolve(TARGET)),
    openEntry: (code, bot) => (calls.push(`entry:${code}:${bot}`), openEntry(code, bot)),
    log: (entry) => logs.push(JSON.stringify(entry)),
  });
  const get = (path: string, ua = BROWSER, method = "GET") =>
    handler(new Request(`https://isca.supabase.co/functions/v1/mw-link/${path}`, { method, headers: { "user-agent": ua } }));
  return { get, calls, logs };
}

Deno.test("B19a: código de 12 vai ao link de entrada e o de 10 ao rastreado; sem colisão; o de 11 e o de 13 dão 404", async () => {
  const t = entrySetup(() => Promise.resolve({ result: "redirect", url: INVITE_URL }));
  const res = await t.get(ENTRY);
  assertEquals([res.status, res.headers.get("location"), res.headers.get("cache-control")], [302, INVITE_URL, "no-store"]);
  assertEquals((await t.get(CODE)).headers.get("location"), TARGET);
  for (const bad of [`${CODE}x`, `${ENTRY}x`]) assertEquals((await t.get(bad)).status, 404, bad);
  assertEquals(t.calls, [`entry:${ENTRY}:false`, `open:${CODE}:false`]);
});

Deno.test("B19a: robô no link de entrada é redirecionado e vai como robô", async () => {
  const t = entrySetup(() => Promise.resolve({ result: "redirect", url: INVITE_URL }));
  const res = await t.get(ENTRY, "WhatsApp/2.24.1 A");
  assertEquals([res.status, t.calls], [302, [`entry:${ENTRY}:true`]]);
});

Deno.test("B19a: cheio, indisponível, não achado, erro do banco e destino fora de chat.whatsapp.com nunca redirecionam", async () => {
  const cases: [EntryResult | null | Error, number, string][] = [
    [{ result: "full" }, 503, "Este grupo está cheio. Tente de novo em alguns minutos."],
    [{ result: "unavailable" }, 503, "Link indisponível agora. Tente de novo em instantes."],
    [{ result: "not_found" }, 404, "Link não encontrado."],
    [null, 404, "Link não encontrado."],
    [new Error(`caiu ${INVITE_URL}`), 503, "Link indisponível agora. Tente de novo em instantes."],
    [{ result: "redirect", url: "https://evil.com/SEGREDOconviteABCDEF12" }, 404, "Link não encontrado."],
    [{ result: "redirect", url: "http://chat.whatsapp.com/SEGREDOconviteABCDEF12" }, 404, "Link não encontrado."],
    [{ result: "redirect", url: `${INVITE_URL}?x=https://evil.com` }, 404, "Link não encontrado."],
  ];
  for (const [r, status, text] of cases) {
    const t = entrySetup(() => r instanceof Error ? Promise.reject(r) : Promise.resolve(r));
    const res = await t.get(ENTRY);
    assertEquals([res.status, res.headers.get("location"), await res.text()], [status, null, text], JSON.stringify(r));
  }
});

Deno.test("B19a: log do link de entrada sem convite, código nem user-agent", async () => {
  const ok = entrySetup(() => Promise.resolve({ result: "redirect", url: INVITE_URL }));
  await ok.get(ENTRY);
  const err = entrySetup(() => Promise.reject(new Error(`caiu ${INVITE_URL} ${ENTRY}`)));
  await err.get(ENTRY);
  const full = entrySetup(() => Promise.resolve({ result: "full" }));
  await full.get(ENTRY);
  const logs = [...ok.logs, ...err.logs, ...full.logs].join("\n");
  assert(logs.includes("redirecionado") && logs.includes("cheio"));
  for (const bait of ["SEGREDOconvite", "chat.whatsapp.com", ENTRY, "ISCA-UA"]) assertEquals(logs.includes(bait), false, bait);
});

// ---------- B11h: modo JSON da rota /l/:code do front ----------

const FRONT = "https://wolflowv1.lovable.app";
const PREVIEW = "https://id-preview--SEU_PROJECT_ID.lovable.app";

function jsonSetup(open: (code: string, bot: boolean) => Promise<string | null> = () => Promise.resolve(TARGET)) {
  const calls: [string, boolean][] = [];
  const logs: string[] = [];
  const handler = createHandler({
    open: (code, bot) => (calls.push([code, bot]), open(code, bot)),
    log: (entry) => logs.push(JSON.stringify(entry)),
    origins: [FRONT, PREVIEW],
  });
  const post = (body: string, origin: string | null = FRONT, ua = BROWSER, path = "") =>
    handler(new Request(`https://isca.supabase.co/functions/v1/mw-link${path}`, {
      method: "POST",
      headers: { "user-agent": ua, "content-type": "application/json", ...(origin === null ? {} : { origin }) },
      body,
    }));
  const preflight = (origin: string | null) =>
    handler(new Request("https://isca.supabase.co/functions/v1/mw-link", {
      method: "OPTIONS",
      headers: origin === null ? {} : { origin, "access-control-request-method": "POST" },
    }));
  return { post, preflight, calls, logs };
}

Deno.test("B11h: POST com o código, do front: 200 só com o url gravado; o clique conta como pessoa; CORS da origem", async () => {
  for (const origin of [FRONT, PREVIEW]) {
    const t = jsonSetup();
    const res = await t.post(JSON.stringify({ code: CODE }), origin);
    assertEquals(res.status, 200);
    assertEquals(await res.json(), { url: TARGET });
    assertEquals(res.headers.get("access-control-allow-origin"), origin);
    assertEquals([res.headers.get("cache-control"), res.headers.get("content-type")], ["no-store", "application/json; charset=utf-8"]);
    assertEquals(t.calls, [[CODE, false]]);
  }
});

Deno.test("B11h: robô pelos mesmos critérios do GET; parâmetro nunca vira destino", async () => {
  const t = jsonSetup();
  await t.post(JSON.stringify({ code: CODE }), FRONT, "WhatsApp/2.23 Mozilla/5.0");
  await t.post(JSON.stringify({ code: CODE, url: "https://evil.com" }), FRONT, "curl/8.0");
  assertEquals(t.calls, [[CODE, true], [CODE, true]]);
  const res = await t.post(JSON.stringify({ code: CODE, url: "https://evil.com", target: "https://evil.com" }));
  assertEquals(await res.json(), { url: TARGET });
});

Deno.test("B11h: origem fora da lista, sem origem ou parecida: 403 sem CORS e sem chamar o banco", async () => {
  for (const origin of [null, "https://evil.com", "https://wolflowv1.lovable.app.evil.com", "http://wolflowv1.lovable.app",
    "https://id-preview--outro.lovable.app", "null"]) {
    const t = jsonSetup();
    const res = await t.post(JSON.stringify({ code: CODE }), origin);
    assertEquals([res.status, res.headers.get("access-control-allow-origin"), t.calls.length], [403, null, 0], String(origin));
    assertEquals(await res.json(), {});
  }
});

Deno.test("B11h: código fora do formato, de entrada (12), inexistente ou destino que não é http: 404 {} sem expor nada", async () => {
  const bad = jsonSetup();
  for (const body of [{ code: "curto" }, { code: "AbC123xyz9AB" }, { code: 1234567890 }, {}, { code: "AbC123xyz!" }]) {
    const res = await bad.post(JSON.stringify(body));
    assertEquals([res.status, await res.json()], [404, {}], JSON.stringify(body));
  }
  assertEquals(bad.calls.length, 0);
  for (const target of [null, "javascript:alert(1)", "data:text/html,x", "ftp://a.com/x"]) {
    const t = jsonSetup(() => Promise.resolve(target));
    const res = await t.post(JSON.stringify({ code: CODE }));
    assertEquals([res.status, await res.json()], [404, {}], String(target));
  }
  const down = jsonSetup(() => Promise.reject(Object.assign(new Error(`caiu ${TARGET}`), { code: "PGRST000" })));
  const res = await down.post(JSON.stringify({ code: CODE }));
  assertEquals([res.status, await res.json()], [503, {}]);
  assertEquals(down.logs.join("\n").includes(TARGET), false);
});

Deno.test("B11h: corpo inválido 400, acima de 1 KB 413, caminho com código no POST 404; nada chega ao banco", async () => {
  const t = jsonSetup();
  assertEquals((await t.post("não é json")).status, 400);
  assertEquals((await t.post(JSON.stringify({ code: CODE, x: "y".repeat(1100) }))).status, 413);
  assertEquals((await t.post(JSON.stringify({ code: CODE }), FRONT, BROWSER, `/${CODE}`)).status, 404);
  assertEquals(t.calls.length, 0);
});

Deno.test("B11h: preflight do front 204 com POST e content-type; de fora 403 sem CORS", async () => {
  const t = jsonSetup();
  const ok = await t.preflight(FRONT);
  assertEquals([ok.status, ok.headers.get("access-control-allow-origin"), ok.headers.get("access-control-allow-methods"),
    ok.headers.get("access-control-allow-headers")], [204, FRONT, "POST", "content-type"]);
  for (const origin of ["https://evil.com", null]) {
    const no = await t.preflight(origin);
    assertEquals([no.status, no.headers.get("access-control-allow-origin")], [403, null], String(origin));
  }
  assertEquals(t.calls.length, 0);
});

Deno.test("B11h: log do modo JSON sem link, user-agent nem código", async () => {
  const t = jsonSetup();
  await t.post(JSON.stringify({ code: CODE }));
  await t.post(JSON.stringify({ code: CODE }), "https://evil.com");
  const logs = t.logs.join("\n");
  assert(logs.includes("devolvido") && logs.includes("origem_recusada"), logs);
  for (const bait of [TARGET, CODE, "ISCA-UA", "evil.com"]) assertEquals(logs.includes(bait), false, bait);
});

// B11h2 (auditoria de 14/11)
Deno.test("B11h2: destino com acento, espaço ou quebra de linha sai normalizado (new URL().href) no 302 e no JSON", async () => {
  const raw = "https://exemplo.com.br/promoção?x=á b#seção";
  const href = new URL(raw).href;
  assertEquals(href, "https://exemplo.com.br/promo%C3%A7%C3%A3o?x=%C3%A1%20b#se%C3%A7%C3%A3o");
  for (const target of [raw, "https://exemplo.com.br/a" + String.fromCharCode(13, 10) + "Set-Cookie: x=1"]) {
    const res = await setup(() => Promise.resolve(target)).get(CODE);
    assertEquals([res.status, res.headers.get("location"), res.headers.get("set-cookie")],
      [302, new URL(target).href, null], JSON.stringify(target));
    const j = await jsonSetup(() => Promise.resolve(target)).post(JSON.stringify({ code: CODE }));
    assertEquals([j.status, await j.json()], [200, { url: new URL(target).href }], JSON.stringify(target));
  }
});

Deno.test("B11h2: corpo lido pelo reader até 1 KB em bytes: sem content-length, para de ler no teto; acento conta em bytes", async () => {
  let pulled = 0;
  const chunk = new TextEncoder().encode("y".repeat(512));
  const stream = new ReadableStream<Uint8Array>({
    pull(c) {
      pulled++;
      if (pulled > 1000) c.close();
      else c.enqueue(chunk);
    },
  });
  const t = jsonSetup();
  const handler = createHandler({ open: () => Promise.resolve(TARGET), log: () => {}, origins: [FRONT] });
  const res = await handler(new Request("https://isca.supabase.co/functions/v1/mw-link", {
    method: "POST",
    headers: { "user-agent": BROWSER, "content-type": "application/json", origin: FRONT },
    body: stream,
    duplex: "half",
  } as RequestInit));
  assertEquals(res.status, 413);
  assert(pulled <= 4, `leu ${pulled} pedaços`);
  // 520 "á" = 1040 bytes (cabe em 1024 caracteres, não em 1024 bytes)
  const accent = JSON.stringify({ code: CODE, x: "á".repeat(520) });
  assert(accent.length <= 1024 && new TextEncoder().encode(accent).byteLength > 1024);
  assertEquals((await t.post(accent)).status, 413);
  // até 1 KB em bytes continua valendo
  assertEquals((await t.post(JSON.stringify({ code: CODE, x: "á".repeat(400) }))).status, 200);
  assertEquals(t.calls.length, 1);
});

// ---------- B39: links públicos com nome legível ----------
const LOJA = "rei-da-cutelaria";
const DESTINO = "https://loja.com.br/colecao-verao?utm_source=whatsapp&utm_campaign=lancamento-nov";
function namedSetup(opts: {
  named?: (slug: string, name: string) => Promise<string | null>;
  entry?: () => Promise<EntryResult | null>;
  base?: () => string | null;
  origins?: () => string[];
} = {}) {
  const calls: [string, string, string, boolean][] = [];
  const logs: string[] = [];
  const handler = createHandler({
    open: () => Promise.reject(new Error("open não deveria ser chamado")),
    openNamed: (slug, name, bot) => (calls.push(["l", slug, name, bot]), (opts.named ?? (() => Promise.resolve(DESTINO)))(slug, name)),
    openEntryNamed: (slug, name, bot) => (calls.push(["g", slug, name, bot]),
      (opts.entry ?? (() => Promise.resolve({ result: "redirect", url: INVITE_URL } as EntryResult)))()),
    base: opts.base ?? (() => DEFAULT_PUBLIC_BASE),
    log: (entry) => logs.push(JSON.stringify(entry)),
    origins: opts.origins ?? (() => [FRONT]),
  });
  const post = (body: unknown, ua = BROWSER, origin = FRONT) =>
    handler(new Request("https://isca.supabase.co/functions/v1/mw-link", {
      method: "POST",
      headers: { "user-agent": ua, "content-type": "application/json", origin },
      body: JSON.stringify(body),
    }));
  return { post, calls, logs };
}

Deno.test("B39 l: {tipo l, loja, nome} devolve o destino com a UTM (só aqui); robô pelos critérios de hoje; o código da B11i também vale", async () => {
  const t = namedSetup();
  const res = await t.post({ tipo: "l", loja: LOJA, nome: "colecao-verao" });
  assertEquals([res.status, await res.json()], [200, { url: DESTINO }]);
  await t.post({ tipo: "l", loja: LOJA, nome: "colecao-verao" }, "WhatsApp/2.23 Mozilla/5.0");
  await t.post({ tipo: "l", loja: "qualquer", nome: CODE });
  assertEquals(t.calls, [["l", LOJA, "colecao-verao", false], ["l", LOJA, "colecao-verao", true], ["l", "qualquer", CODE, false]]);
  const logs = t.logs.join("\n");
  assertEquals([logs.includes(LOJA), logs.includes("colecao-verao"), logs.includes("utm_")], [false, false, false]);
});

Deno.test("B39 l: loja ou nome fora do formato: 404 {} sem banco; nome inexistente 404; destino fora de http 404; banco com erro 503", async () => {
  const bad = namedSetup();
  for (const body of [
    { tipo: "l", loja: "Rei", nome: "x" }, { tipo: "l", loja: LOJA, nome: "a/b" }, { tipo: "l", loja: LOJA, nome: "x".repeat(41) },
    { tipo: "l", loja: LOJA, nome: "colecao?utm_source=x" }, { tipo: "l", loja: LOJA }, { tipo: "l", nome: "x" },
    { tipo: "l", loja: LOJA, nome: 1 }, { tipo: "g", loja: LOJA, nome: CODE },
  ]) {
    const res = await bad.post(body);
    assertEquals([res.status, await res.json()], [404, {}], JSON.stringify(body));
  }
  assertEquals(bad.calls.length, 0);
  for (const [named, status] of [[() => Promise.resolve(null), 404], [() => Promise.resolve("javascript:alert(1)"), 404],
    [() => Promise.reject(Object.assign(new Error("caiu"), { code: "PGRST000" })), 503]] as const) {
    const t = namedSetup({ named });
    const res = await t.post({ tipo: "l", loja: LOJA, nome: "colecao-verao" });
    assertEquals([res.status, await res.json()], [status, {}]);
  }
});

Deno.test("B39 g: o convite do grupo da vez; cheio e indisponível 503 com o texto; fora de chat.whatsapp.com e inexistente 404; log sem convite", async () => {
  const ok = namedSetup();
  const res = await ok.post({ tipo: "g", loja: LOJA, nome: "turma-vip" }, "facebookexternalhit/1.1");
  assertEquals([res.status, await res.json()], [200, { url: INVITE_URL }]);
  assertEquals(ok.calls, [["g", LOJA, "turma-vip", true]]);
  assertEquals(ok.logs.join("").includes(INVITE_URL.split("/").pop()!), false);
  const cases: [EntryResult | null, number, Record<string, string>][] = [
    [{ result: "full" }, 503, { erro: "Este grupo está cheio. Tente de novo em alguns minutos." }],
    [{ result: "unavailable" }, 503, { erro: "Link indisponível agora. Tente de novo em instantes." }],
    [{ result: "redirect", url: "https://evil.com/x" }, 404, {}],
    [{ result: "not_found" }, 404, {}],
    [null, 404, {}],
  ];
  for (const [r, status, body] of cases) {
    const t = namedSetup({ entry: () => Promise.resolve(r) });
    const res2 = await t.post({ tipo: "g", loja: LOJA, nome: "turma-vip" });
    assertEquals([res2.status, await res2.json()], [status, body], JSON.stringify(r));
  }
});

Deno.test("B39 base: {acao base} devolve a base pública de agora; trocar a base e as origens vale no pedido seguinte (sem deploy)", async () => {
  let base: string | null = "https://wolflowv1.lovable.app";
  let origins = [FRONT];
  const t = namedSetup({ base: () => base, origins: () => origins });
  assertEquals(await (await t.post({ acao: "base" })).json(), { base: "https://wolflowv1.lovable.app" });
  base = "https://links.loja.com.br";
  origins = [FRONT, "https://links.loja.com.br"];
  assertEquals(await (await t.post({ acao: "base" })).json(), { base: "https://links.loja.com.br" });
  const novo = await t.post({ acao: "base" }, BROWSER, "https://links.loja.com.br");
  assertEquals([novo.status, novo.headers.get("access-control-allow-origin")], [200, "https://links.loja.com.br"]);
  base = null;
  assertEquals((await t.post({ acao: "base" })).status, 503);
});

Deno.test("B39 publicBase: MW_PUBLIC_BASE_URL; sem ela, o MW_LINK_BASE_URL sem o /l/; sem nenhuma, o padrão; fora do formato, null", () => {
  assertEquals(publicBase(undefined, undefined), "https://wolflowv1.lovable.app");
  assertEquals(publicBase(" https://links.loja.com.br/ ", "https://outra.com/l/"), "https://links.loja.com.br");
  assertEquals(publicBase("", "https://links.loja.com.br/l/"), "https://links.loja.com.br");
  for (const bad of ["http://x.com", "https://x.com/?a=1", "https://u:p@x.com", "nada"]) assertEquals(publicBase(bad, undefined), null, bad);
});

// B42 (W087 e W090): a guarda por IP. world simula o banco: os pares (ip, chave) já vistos e os misses por IP
function guardSetup(opts: { ip?: string | null; named?: (slug: string, name: string) => Promise<string | null>; guardError?: boolean } = {}) {
  const calls: [string, string, string, boolean][] = [];
  const opened: [string, boolean][] = [];
  const seen = new Set<string>();
  const misses: Record<string, number> = {};
  const guards: [string, string | null][] = [];
  const logs: string[] = [];
  const handler = createHandler({
    open: (code, bot) => (opened.push([code, bot]), Promise.resolve(code === CODE ? TARGET : null)),
    openEntry: (code, bot) => (opened.push([code, bot]), Promise.resolve({ result: "redirect", url: INVITE_URL } as EntryResult)),
    openNamed: (slug, name, bot) => (calls.push(["l", slug, name, bot]), (opts.named ?? (() => Promise.resolve(DESTINO)))(slug, name)),
    openEntryNamed: (slug, name, bot) => (calls.push(["g", slug, name, bot]), Promise.resolve(null)),
    log: (entry) => logs.push(JSON.stringify(entry)),
    origins: () => [FRONT],
    ipHash: () => Promise.resolve(opts.ip === undefined ? "a".repeat(32) : opts.ip),
    guard: (ip, key) => {
      guards.push([ip, key]);
      if (opts.guardError) return Promise.reject(new Error("banco fora"));
      const blocked = (misses[ip] ?? 0) >= 30;
      if (blocked || key === null) return Promise.resolve({ blocked, repeat: false });
      const k = `${ip}|${key}`;
      const repeat = seen.has(k);
      seen.add(k);
      return Promise.resolve({ blocked: false, repeat });
    },
    miss: (ip) => (misses[ip] = (misses[ip] ?? 0) + 1, Promise.resolve()),
  });
  const post = (body: unknown, ua = BROWSER) =>
    handler(new Request("https://isca.supabase.co/functions/v1/mw-link", {
      method: "POST",
      headers: { "user-agent": ua, "content-type": "application/json", origin: FRONT },
      body: JSON.stringify(body),
    }));
  const get = (path: string, ua = BROWSER) =>
    handler(new Request(`https://isca.supabase.co/functions/v1/mw-link/${path}`, { headers: { "user-agent": ua } }));
  return { post, get, calls, opened, misses, guards, logs };
}

Deno.test("B42 W087: o mesmo IP no mesmo link conta como pessoa só na 1ª vez (o resto como robô); outro link conta", async () => {
  const t = guardSetup();
  for (let i = 0; i < 3; i++) await t.post({ tipo: "g", loja: LOJA, nome: "turma-vip" });
  await t.post({ tipo: "g", loja: LOJA, nome: "turma-vip-2" });
  assertEquals(t.calls.map((c) => c[3]), [false, true, true, false]);
  // nos códigos (GET e JSON) também
  await t.get(CODE);
  await t.get(CODE);
  await t.post({ code: CODE });
  assertEquals(t.opened, [[CODE, false], [CODE, true], [CODE, true]]);
  // robô não gasta a vez da pessoa (vai sem chave)
  await t.post({ tipo: "l", loja: LOJA, nome: "colecao" }, "curl/8");
  await t.post({ tipo: "l", loja: LOJA, nome: "colecao" });
  assertEquals(t.calls.slice(-2).map((c) => c[3]), [true, false]);
  assertEquals(t.guards.find((g) => g[1] === null)?.[0], "a".repeat(32));
});

Deno.test("B42 W087: mais de 30 não encontrados do IP em 10 min: 429 sem abrir (o modo JSON e o GET)", async () => {
  const t = guardSetup({ named: () => Promise.resolve(null) });
  for (let i = 0; i < 30; i++) {
    const r = await t.post({ tipo: "l", loja: LOJA, nome: `nao-existe-${i}` });
    assertEquals(r.status, 404);
  }
  assertEquals(t.misses["a".repeat(32)], 30);
  const before = t.calls.length;
  const json = await t.post({ tipo: "l", loja: LOJA, nome: "mais-um" });
  assertEquals([json.status, await json.json()], [429, { erro: "Muitas tentativas agora. Tente de novo em alguns minutos." }]);
  const page = await t.get(CODE);
  assertEquals([page.status, await page.text()], [429, "Muitas tentativas agora. Tente de novo em alguns minutos."]);
  assertEquals(t.calls.length, before);
});

Deno.test("B42 W087: sem IP ou com a guarda fora do ar, o link abre como antes (sem 429 e sem marcar repetição)", async () => {
  const sem = guardSetup({ ip: null });
  await sem.post({ tipo: "g", loja: LOJA, nome: "turma-vip" });
  await sem.post({ tipo: "g", loja: LOJA, nome: "turma-vip" });
  assertEquals([sem.calls.map((c) => c[3]), sem.guards.length], [[false, false], 0]);
  const fora = guardSetup({ guardError: true });
  const r = await fora.post({ tipo: "l", loja: LOJA, nome: "colecao" });
  assertEquals(r.status, 200);
  assert(fora.logs.some((l) => l.includes('"etapa":"guarda"')));
  // o log nunca leva o hash do IP
  assert(!fora.logs.join("\n").includes("a".repeat(32)));
});

Deno.test("B42 W090: no link antigo da B11i (nome = código de 10) o slug com -- vale; no nome novo, não", async () => {
  const t = guardSetup();
  const old = await t.post({ tipo: "l", loja: "minha--loja", nome: CODE });
  assertEquals(old.status, 200);
  assertEquals(t.calls.at(-1), ["l", "minha--loja", CODE, false]);
  const nova = await t.post({ tipo: "l", loja: "minha--loja", nome: "colecao" });
  assertEquals(nova.status, 404);
  for (const loja of ["-loja", "loja-", "Loja", "lo ja", "a".repeat(41)]) {
    assertEquals((await t.post({ tipo: "l", loja, nome: CODE })).status, 404, loja);
  }
});
