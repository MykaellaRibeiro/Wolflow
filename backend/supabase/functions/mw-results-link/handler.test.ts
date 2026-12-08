// deno test supabase/functions/mw-results-link/ (B22): o mesmo 404 para token fora do formato, inexistente, vencido,
// desligado e de campanha arquivada (o banco devolve null nos 4 últimos); 429 no limite; 503 no erro do banco; os
// cabeçalhos privados em toda resposta; o token e o hash nunca no log; a Edge manda ao banco só o sha256 do token.
import { assert, assertEquals, assertThrows } from "jsr:@std/assert@1";
import {
  createHandler,
  type Deps,
  type OpenResult,
  parseOpen,
  picturePaths,
  PRIVATE_HEADERS,
  sha256Hex,
  withPictures,
} from "./handler.ts";

const TOKEN = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde";
const ORIGIN = "http://localhost:8080";
const RESULT = { campanha: { nome: "Lançamento", fuso: "America/Recife" }, etapas: [], vendas: null };

// B22d: sign assina cada caminho (ou lança, com signError)
function world(answer: (hash: string) => Promise<OpenResult | null>, signError = false) {
  const logs: string[] = [];
  const seen: string[] = [];
  const signed: string[][] = [];
  const deps: Deps = {
    open: (hash) => (seen.push(hash), answer(hash)),
    sign: (paths) => {
      signed.push(paths);
      if (signError) return Promise.reject(new Error("storage fora"));
      return Promise.resolve(Object.fromEntries(paths.map((p) => [p, `https://x.supabase.co/sign/${p}?token=t`])));
    },
    log: (e) => logs.push(JSON.stringify(e)),
  };
  return { handler: createHandler(deps), logs, seen, signed };
}

const get = (token: string | null, extra: Record<string, string> = {}) =>
  new Request("https://x.supabase.co/functions/v1/mw-results-link", {
    method: "GET",
    headers: { origin: ORIGIN, ...(token === null ? {} : { authorization: `Bearer ${token}` }), ...extra },
  });

async function snap(res: Response) {
  const h: Record<string, string | null> = {};
  for (const k of [...Object.keys(PRIVATE_HEADERS), "content-type", "access-control-allow-origin", "vary", "retry-after"]) {
    h[k.toLowerCase()] = res.headers.get(k);
  }
  return { status: res.status, body: await res.text(), headers: h };
}

Deno.test("B22 mw-results-link: token válido devolve o resultado, com os cabeçalhos privados; o banco só vê o sha256", async () => {
  const w = world(() => Promise.resolve({ status: "ok", resultado: RESULT }));
  const res = await w.handler(get(TOKEN));
  const s = await snap(res);
  assertEquals(s.status, 200);
  assertEquals(JSON.parse(s.body), { resultado: RESULT });
  assertEquals([s.headers["x-robots-tag"], s.headers["referrer-policy"], s.headers["cache-control"]],
    ["noindex", "no-referrer", "no-store"]);
  assertEquals(s.headers["access-control-allow-origin"], ORIGIN);
  assertEquals(w.seen, [await sha256Hex(TOKEN)]);
  assert(/^[0-9a-f]{64}$/.test(w.seen[0]));
});

Deno.test("B22 mw-results-link: o MESMO 404 para fora do formato, sem token, inexistente, vencido, desligado e arquivada", async () => {
  const notFound = world(() => Promise.resolve(null));
  const cases = [
    await snap(await notFound.handler(get(TOKEN))),
    await snap(await notFound.handler(get(TOKEN.slice(1)))),
    await snap(await notFound.handler(get(`${TOKEN}!`))),
    await snap(await notFound.handler(get(null))),
    await snap(await notFound.handler(get(TOKEN, { authorization: `Basic ${TOKEN}` }))),
  ];
  for (const c of cases) assertEquals(c, cases[0]);
  assertEquals(cases[0].status, 404);
  assertEquals(JSON.parse(cases[0].body), { erro: "Link não encontrado ou fora do prazo." });
  // fora do formato não chega ao banco
  assertEquals(notFound.seen.length, 1);
});

Deno.test("B22 mw-results-link: limite 429 com Retry-After; erro do banco 503; contrato errado 503; nunca 500", async () => {
  const limit = await snap(await world(() => Promise.resolve({ status: "limite" })).handler(get(TOKEN)));
  assertEquals([limit.status, limit.headers["retry-after"], limit.headers["cache-control"]], [429, "60", "no-store"]);
  const boom = world(() => Promise.reject(Object.assign(new Error(`falhou ${TOKEN}`), { code: "57014" })));
  const down = await snap(await boom.handler(get(TOKEN)));
  assertEquals([down.status, JSON.parse(down.body)], [503, { erro: "Não foi possível carregar os resultados. Tente de novo." }]);
  assertEquals(boom.logs, [JSON.stringify({ msg: "mw-results-link", resultado: "erro", codigo: "57014" })]);
  assertEquals(parseOpen(null), null);
  assertEquals(parseOpen({ status: "limite" }), { status: "limite" });
  for (const bad of [{ status: "ok" }, { status: "outro" }, "x", [1]]) assertThrows(() => parseOpen(bad));
});

Deno.test("B22b mw-results-link: o relatório (tipo relatorio) passa como o banco devolve, com os mesmos cabeçalhos; o 404 é o mesmo", async () => {
  const report = {
    tipo: "relatorio",
    fuso: "America/Recife",
    periodo: { de: "2026-11-01", ate: "2026-11-10" },
    vence_em: "2026-12-10T10:00",
    grupos: [{ nome: "Turma 1", entradas: 1, saidas: 1, tempo_medio_segundos: 7200, ainda_no_grupo: 1, ja_estavam: 0, votos: 1 }],
    total: { entradas: 1, saidas: 1, tempo_medio_segundos: 7200, ainda_no_grupo: 1, ja_estavam: 0, votos: 1 },
    campanhas: [{ ...RESULT, vendas: undefined }],
  };
  const w = world(() => Promise.resolve({ status: "ok", resultado: report }));
  const s = await snap(await w.handler(get(TOKEN)));
  assertEquals([s.status, JSON.parse(s.body)], [200, { resultado: JSON.parse(JSON.stringify(report)) }]);
  assertEquals([s.headers["x-robots-tag"], s.headers["referrer-policy"], s.headers["cache-control"]],
    ["noindex", "no-referrer", "no-store"]);
  const gone = await snap(await world(() => Promise.resolve(null)).handler(get(TOKEN)));
  const bad = await snap(await world(() => Promise.resolve(null)).handler(get("x")));
  assertEquals(gone, bad);
  assertEquals(gone.status, 404);
});

Deno.test("B22 mw-results-link: o token e o hash nunca no log; OPTIONS 204; outro método 405", async () => {
  const w = world(() => Promise.resolve({ status: "ok", resultado: RESULT }));
  await w.handler(get(TOKEN));
  await w.handler(get("curto"));
  const hash = await sha256Hex(TOKEN);
  const all = w.logs.join("\n");
  assert(!all.includes(TOKEN) && !all.includes(hash) && !all.includes("curto"), all);
  const pre = await w.handler(new Request("https://x/mw-results-link", { method: "OPTIONS", headers: { origin: ORIGIN } }));
  assertEquals([pre.status, pre.headers.get("cache-control")], [204, "no-store"]);
  // B42: o POST é o link novo (o código no corpo); outro método 405
  const put = await w.handler(new Request("https://x/mw-results-link", { method: "PUT", headers: { origin: ORIGIN } }));
  assertEquals([put.status, put.headers.get("x-robots-tag")], [405, "noindex"]);
});

// ---- B22d: a foto do grupo por URL assinada; o caminho nunca sai
const PIC = `gp-${"a".repeat(32)}.jpg`;
const PANEL = {
  tipo: "relatorio",
  grupos: [{ nome: "Turma 1", foto_path: PIC, entradas: 1 }, { nome: "Turma 2", foto_path: null, entradas: 0 }],
  campanhas: [{ nome: "Lançamento", grupos: [{ nome: "Turma 1", foto_path: PIC }] }],
  cliques: null,
};

Deno.test("B22d mw-results-link: foto_path vira foto (URL assinada), sem foto fica null; o caminho não sai; 1 assinatura por objeto", async () => {
  const w = world(() => Promise.resolve({ status: "ok", resultado: PANEL }));
  const res = await w.handler(get(TOKEN));
  const body = await res.text();
  assertEquals(res.status, 200);
  const url = `https://x.supabase.co/sign/${PIC}?token=t`;
  assertEquals(JSON.parse(body).resultado, {
    tipo: "relatorio",
    grupos: [{ nome: "Turma 1", foto: url, entradas: 1 }, { nome: "Turma 2", foto: null, entradas: 0 }],
    campanhas: [{ nome: "Lançamento", grupos: [{ nome: "Turma 1", foto: url }] }],
    cliques: null,
  });
  assert(!body.includes("foto_path"));
  assertEquals(w.signed, [[PIC]]);
  assert(!w.logs.join("\n").includes(PIC), w.logs.join("\n"));
});

Deno.test("B22d mw-results-link: a assinatura que falha não derruba a página (foto null); sem foto, não assina", async () => {
  const w = world(() => Promise.resolve({ status: "ok", resultado: PANEL }), true);
  const res = await w.handler(get(TOKEN));
  const body = JSON.parse(await res.text());
  assertEquals([res.status, body.resultado.grupos[0].foto, body.resultado.campanhas[0].grupos[0].foto], [200, null, null]);
  assert(w.logs.some((l) => l.includes('"etapa":"foto"')), w.logs.join("\n"));
  // o link da B22 (sem foto) não chama a assinatura
  const b22 = world(() => Promise.resolve({ status: "ok", resultado: RESULT }));
  await b22.handler(get(TOKEN));
  assertEquals(b22.signed, []);
  // as funções puras
  assertEquals([...picturePaths(PANEL)], [PIC]);
  assertEquals(withPictures({ a: [{ foto_path: "x" }] }, {}), { a: [{ foto: null }] });
});

// ---------- B39: /r/<slug>/<nome>-<código> ----------
const CODE12 = "Ab3dEf6hIj9k";
function namedWorld(answer: (slug: string, name: string, hash: string) => Promise<OpenResult | null>) {
  const seen: [string, string, string][] = [];
  const old: string[] = [];
  const logs: string[] = [];
  const deps: Deps = {
    open: (hash) => (old.push(hash), Promise.resolve({ status: "ok", resultado: RESULT })),
    openNamed: (slug, name, hash) => (seen.push([slug, name, hash]), answer(slug, name, hash)),
    sign: () => Promise.resolve({}),
    log: (e) => logs.push(JSON.stringify(e)),
  };
  return { handler: createHandler(deps), seen, old, logs };
}

Deno.test("B39 mw-results-link: <slug>/<nome>-<código> abre pela wa_results_link_open_named com o sha256 só do código", async () => {
  const w = namedWorld(() => Promise.resolve({ status: "ok", resultado: RESULT }));
  const res = await w.handler(get(`rei-da-cutelaria/lancamento-nov-${CODE12}`));
  assertEquals([res.status, await res.json()], [200, { resultado: RESULT }]);
  assertEquals(w.seen, [["rei-da-cutelaria", "lancamento-nov", await sha256Hex(CODE12)]]);
  assertEquals(w.old, []);
  const logs = w.logs.join("");
  assertEquals([logs.includes(CODE12), logs.includes("lancamento-nov"), logs.includes(await sha256Hex(CODE12))], [false, false, false]);
});

Deno.test("B39 mw-results-link: sem o código certo, o nome ou a empresa: o MESMO 404 (não enumera); fora do formato nem chega ao banco", async () => {
  const w = namedWorld(() => Promise.resolve(null));
  const cases = [
    await snap(await w.handler(get(`rei-da-cutelaria/lancamento-nov-${CODE12}`))),
    await snap(await w.handler(get(`rei-da-cutelaria/lancamento-nov-${CODE12.slice(1)}`))),
    await snap(await w.handler(get(`rei-da-cutelaria/lancamento-nov`))),
    await snap(await w.handler(get(`Rei/lancamento-nov-${CODE12}`))),
    await snap(await w.handler(get(`rei-da-cutelaria/${"a".repeat(41)}-${CODE12}`))),
    await snap(await w.handler(get(`rei/da/cutelaria-${CODE12}`))),
    await snap(await w.handler(get(TOKEN))),
  ];
  for (const c of cases.slice(0, 6)) assertEquals(c, cases[0]);
  assertEquals([cases[0].status, JSON.parse(cases[0].body)], [404, { erro: "Link não encontrado ou fora do prazo." }]);
  assertEquals(w.seen.length, 1);
  // o token de 43 de antes continua pela wa_results_link_open
  assertEquals([cases[6].status, w.old.length], [200, 1]);
});

Deno.test("B39 mw-results-link: o código de 12 sozinho (o /resultados#<token> da tela de antes com o token novo) abre pela open de antes", async () => {
  const w = namedWorld(() => Promise.resolve(null));
  const res = await w.handler(get(CODE12));
  assertEquals(res.status, 200);
  assertEquals([w.old, w.seen.length], [[await sha256Hex(CODE12)], 0]);
});

// ---------- B42: /r/<slug>/<nome>#<código>: o código no corpo do POST ----------
const postBody = (body: unknown) =>
  new Request("https://x.supabase.co/functions/v1/mw-results-link", {
    method: "POST",
    headers: { origin: ORIGIN, "content-type": "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });

Deno.test("B42 mw-results-link: POST { loja, nome, codigo } abre pela wa_results_link_open_named com o sha256 só do código", async () => {
  const w = namedWorld(() => Promise.resolve({ status: "ok", resultado: RESULT }));
  const res = await w.handler(postBody({ loja: "rei-da-cutelaria", nome: "lancamento-nov", codigo: CODE12 }));
  assertEquals([res.status, await res.json(), res.headers.get("x-robots-tag")], [200, { resultado: RESULT }, "noindex"]);
  assertEquals(w.seen, [["rei-da-cutelaria", "lancamento-nov", await sha256Hex(CODE12)]]);
  assertEquals(w.old, []);
  assert(!w.logs.join("").includes(CODE12));
});

Deno.test("B42 mw-results-link: POST fora do formato (sem código, código curto, loja com maiúscula, corpo quebrado): o MESMO 404 sem banco", async () => {
  const w = namedWorld(() => Promise.resolve(null));
  const bodies: unknown[] = [
    { loja: "rei-da-cutelaria", nome: "lancamento-nov" },
    { loja: "rei-da-cutelaria", nome: "lancamento-nov", codigo: CODE12.slice(1) },
    { loja: "Rei", nome: "lancamento-nov", codigo: CODE12 },
    { loja: "rei", nome: "a".repeat(41), codigo: CODE12 },
    { token: TOKEN },
    "{quebrado",
    [],
  ];
  const all = [];
  for (const b of bodies) all.push(await snap(await w.handler(postBody(b))));
  for (const c of all) assertEquals(c, all[0]);
  assertEquals(all[0].status, 404);
  assertEquals([w.seen.length, w.old.length], [0, 0]);
  // código certo, nome errado: o banco diz null e é o mesmo 404 (não enumera)
  const r = await snap(await w.handler(postBody({ loja: "rei", nome: "outro", codigo: CODE12 })));
  assertEquals(r, all[0]);
});
