// deno test -A supabase/functions/mw-email-template/editables.test.ts (B26a): os itens editáveis (MJML e HTML pronto),
// as trocas de texto e link pelos ids (escapadas; o resto do source igual), os avisos ("...", imagem de fora, botão sem
// link), a marca da prévia, a XSS na troca passando pelo MESMO caminho do salvar (buildTemplate: MJML e saneador) e as
// ações edit, editaveis e preview com marcar na Edge (revisão, 409, 422, 404 de outro workspace, papel).
import { assert, assertEquals, assertThrows } from "jsr:@std/assert@1";
import { applyEdits, EDIT_MSG, listEditables, markSource, nestingTooDeep } from "./editables.ts";
import { MAX_NESTING, NestingError } from "./sanitize.ts";
import { buildTemplate } from "./build.ts";
import { createHandler, type Deps, type RpcResult } from "./handler.ts";

const ASSET = "https://proj.supabase.co/storage/v1/object/public/mw-email-assets/";
const MJML = `<mjml><mj-body><mj-section><mj-column>` +
  `<mj-text font-size="18px">Olá {{first_name|"cliente"}}<br/>linha 2</mj-text>` +
  `<mj-image src="${ASSET}a.png" width="600px" />` +
  `<mj-button background-color="#111111">Comprar</mj-button>` +
  `<mj-image src="https://outro.com/b.png" href="https://loja.com/x..." />` +
  `<mj-text>Rodapé</mj-text>` +
  `</mj-column></mj-section></mj-body></mjml>`;
const HTML = `<html><head><style>p{color:red}</style><title>t</title></head><body><table><tr>` +
  `<td><p>Olá <b>Ana</b></p></td><td>Direto</td></tr></table>` +
  `<a href="https://loja.com/a">Ver oferta</a>` +
  `<a href="https://loja.com/b"><img src="${ASSET}c.png" alt=""></a>` +
  `<img src="https://cdn.figma.com/x…/img.png">` +
  `<a href="#">Sem link</a><script>var x = "não";</script></body></html>`;
const deps = { assetBase: ASSET, customFields: () => Promise.resolve([]) };

Deno.test("B26a MJML: itens por ordem (t, b, i), textos legíveis e os avisos", () => {
  const r = listEditables("blocks", MJML, ASSET);
  assertEquals(r.items.map((i) => i.id), ["t1", "i1", "b1", "i2", "t2"]);
  assertEquals(r.items[0], { id: "t1", tipo: "texto", texto: `Olá {{first_name|"cliente"}}\nlinha 2` });
  assertEquals(r.items[2], { id: "b1", tipo: "botao", texto: "Comprar", link: null });
  assertEquals(r.items[3], { id: "i2", tipo: "imagem", link: "https://loja.com/x...", src: "https://outro.com/b.png" });
  assertEquals(r.warnings, [
    { type: "button_no_link", id: "b1", rotulo: "Comprar" },
    { type: "link_truncated", id: "i2", link: "https://loja.com/x..." },
    { type: "image_not_ours", id: "i2", src: "https://outro.com/b.png" },
  ]);
});

Deno.test("B26a HTML: <a> vira botão, <img> com o link do <a> em volta, texto direto fora de <a>; script e style fora", () => {
  const r = listEditables("html", HTML, ASSET);
  assertEquals(r.items, [
    { id: "t1", tipo: "texto", texto: "Olá Ana" },
    { id: "t2", tipo: "texto", texto: "Direto" },
    { id: "b1", tipo: "botao", texto: "Ver oferta", link: "https://loja.com/a" },
    { id: "b2", tipo: "botao", link: "https://loja.com/b" },
    { id: "i1", tipo: "imagem", link: "https://loja.com/b", src: `${ASSET}c.png` },
    { id: "i2", tipo: "imagem", link: null, src: "https://cdn.figma.com/x…/img.png" },
    // auditoria de 15/11: o link que não passa no LINK_RE não sai para o front
    { id: "b3", tipo: "botao", texto: "Sem link", link: null },
  ]);
  assertEquals(r.warnings, [
    { type: "image_truncated", id: "i2", src: "https://cdn.figma.com/x…/img.png" },
    { type: "button_no_link", id: "b3", rotulo: "Sem link" },
  ]);
});

Deno.test("B26a trocas: texto escapado, link novo, imagem embrulhada num <a>; o resto do source igual byte a byte", () => {
  const m = applyEdits("blocks", MJML, [{ id: "t2", texto: "Fim & <tchau>\nlinha" }, { id: "b1", link: "https://loja.com/c" },
    { id: "i1", link: "https://loja.com/i" }]);
  assert("source" in m);
  assert(m.source.includes(`<mj-text>Fim &amp; &lt;tchau&gt;<br />linha</mj-text>`));
  assert(m.source.includes(`<mj-button background-color="#111111" href="https://loja.com/c">Comprar</mj-button>`));
  assert(m.source.includes(`<mj-image src="${ASSET}a.png" width="600px" href="https://loja.com/i" />`));
  assert(m.source.startsWith(MJML.slice(0, MJML.indexOf("<mj-image"))));
  const h = applyEdits("html", HTML, [{ id: "i2", link: "https://loja.com/z" }, { id: "b1", texto: "Comprar já", link: "https://loja.com/n" }]);
  assert("source" in h);
  assert(h.source.includes(`<a href="https://loja.com/z"><img src="https://cdn.figma.com/x…/img.png"></a>`));
  assert(h.source.includes(`<a href="https://loja.com/n">Comprar já</a>`));
  assert(h.source.includes(`<script>var x = "não";</script>`) && h.source.includes("<style>p{color:red}</style>"));
});

Deno.test("B26a recusas da troca: id, tipo, link, texto, sobreposição e quantidade", () => {
  const err = (kind: "blocks" | "html", src: string, edits: unknown) => {
    const r = applyEdits(kind, src, edits);
    return "error" in r ? r.error : "ok";
  };
  assertEquals(err("blocks", MJML, [{ id: "t9", texto: "x" }]), "not_found");
  assertEquals(err("blocks", MJML, [{ id: "i1", texto: "x" }]), "no_text");
  // B26f: texto aceita link; tirar o link de texto sem link é no_link; tirar (null) de botão ou imagem é link inválido
  assertEquals(err("blocks", MJML, [{ id: "t1", link: null }]), "no_link");
  assertEquals(err("blocks", MJML, [{ id: "b1", link: null }]), "link_invalid");
  assertEquals(err("html", HTML, [{ id: "b2", texto: "x" }]), "no_text");
  for (const link of ["javascript:alert(1)", "http://x.com", "https://x.com\" onclick=\"a", "https://x .com", "https://<x>",
    `https://${"a".repeat(2041)}`, "", " https://x.com", "data:text/html,<script>"]) {
    assertEquals(err("blocks", MJML, [{ id: "b1", link }]), "link_invalid", link);
  }
  assertEquals(err("blocks", MJML, [{ id: "t1", texto: "a".repeat(5001) }]), "text_long");
  assertEquals(err("blocks", MJML, [{ id: "t1", texto: "a\u0000b" }]), "text_invalid");
  assertEquals(err("blocks", MJML, [{ id: "t1", texto: 3 }]), "text_invalid");
  assertEquals(err("blocks", MJML, [{ id: "t1" }]), "empty");
  assertEquals(err("blocks", MJML, []), "empty");
  assertEquals(err("blocks", MJML, Array.from({ length: 201 }, () => ({ id: "t1", texto: "x" }))), "too_many");
  assertEquals(err("blocks", MJML, [{ id: "t1", texto: "a" }, { id: "t1", texto: "b" }]), "overlap");
  // auditoria de 15/11: o texto de uma célula com um link dentro é só o nó de texto direto; texto e link não se cruzam
  const cell = `<table><tr><td>Oi <a href="https://x.com">aqui</a></td></tr></table>`;
  const both = applyEdits("html", cell, [{ id: "t1", texto: "Novo" }, { id: "b1", link: "https://y.com" }]);
  assertEquals(both, { source: `<table><tr><td>Novo <a href="https://y.com">aqui</a></td></tr></table>` });
  assertEquals(err("html", cell, [{ id: "b1", texto: "a" }, { id: "b1", link: "https://y.com" }]), "ok");
  assertEquals(err("html", `<p>Oi</p>`, [{ id: "t1", texto: "a" }, { id: "t1", link: "https://y.com" }]), "overlap");
  assertEquals(Object.keys(EDIT_MSG).length, 9);
});

// B26f: texto e link no mesmo item, nos 2 tipos de modelo; o link envolve o conteúdo num <a class="mw-link"> com a cor
// do bloco e sem sublinhado; tirar o link volta ao source de antes, byte a byte
Deno.test("B26f MJML: o texto ganha link, troca o texto e o link mantendo o outro, e perde o link voltando ao de antes", async () => {
  const src = `<mjml><mj-body><mj-section><mj-column>` +
    `<mj-text color="#444444" font-size="11px">PULSEIRA <b>STYLE</b> INFINITO</mj-text>` +
    `<mj-button href="#">CONFERIR AGORA</mj-button></mj-column></mj-section></mj-body></mjml>`;
  const a = applyEdits("blocks", src, [{ id: "t1", link: "https://loja.com/p" }]);
  assert("source" in a);
  const wrapped = `<mj-text color="#444444" font-size="11px"><a href="https://loja.com/p" class="mw-link" ` +
    `style="color:#444444;text-decoration:none">PULSEIRA <b>STYLE</b> INFINITO</a></mj-text>`;
  assert(a.source.includes(wrapped), a.source);
  // um item só: o texto com o link (o <a> não vira botão)
  const list = listEditables("blocks", a.source, ASSET);
  assertEquals(list.items.map((i) => i.id), ["t1", "b1"]);
  assertEquals(list.items[0], { id: "t1", tipo: "texto", texto: "PULSEIRA STYLE INFINITO", link: "https://loja.com/p" });
  // troca o texto: o link fica; troca o link: o texto fica
  const b = applyEdits("blocks", a.source, [{ id: "t1", texto: "COLAR & ANEL" }]);
  assert("source" in b && b.source.includes(`style="color:#444444;text-decoration:none">COLAR &amp; ANEL</a></mj-text>`), JSON.stringify(b));
  const c = applyEdits("blocks", b.source, [{ id: "t1", link: "https://loja.com/q" }]);
  assert("source" in c && c.source.includes(`<a href="https://loja.com/q" class="mw-link"`) && c.source.includes("COLAR &amp; ANEL</a>"));
  // tirar o link: volta ao texto (o de agora), sem <a>; do original, volta ao source de antes byte a byte
  const d = applyEdits("blocks", c.source, [{ id: "t1", link: null }]);
  assert("source" in d && d.source.includes(`<mj-text color="#444444" font-size="11px">COLAR &amp; ANEL</mj-text>`), JSON.stringify(d));
  const back = applyEdits("blocks", a.source, [{ id: "t1", link: null }]);
  assertEquals("source" in back ? back.source : back, src);
  // um <a> que já estava no texto (sem a marca) não é o link do item: o texto fica sem link
  const own = `<mjml><mj-body><mj-section><mj-column><mj-text><a href="https://x.com">Ver</a></mj-text></mj-column></mj-section></mj-body></mjml>`;
  assertEquals(listEditables("blocks", own, ASSET).items, [{ id: "t1", tipo: "texto", texto: "Ver" }]);
  // texto e link na mesma troca
  const e = applyEdits("blocks", src, [{ id: "t1", texto: "Novo", link: "https://loja.com/n" }]);
  assert("source" in e && e.source.includes(`<a href="https://loja.com/n" class="mw-link" style="color:#444444;text-decoration:none">Novo</a>`));
  // o link passa pelo MJML e pelo saneador
  const built = await buildTemplate(deps, "blocks", a.source);
  assert(!("refusal" in built));
  assert(/<a href="https:\/\/loja\.com\/p"[^>]*class="mw-link"[^>]*>PULSEIRA <b>STYLE<\/b> INFINITO<\/a>/.test(built.html), built.html);
});

Deno.test("B26f HTML pronto: o texto ganha link no mesmo item, com a cor do bloco; tirar o link volta ao de antes", () => {
  const src = `<table><tr><td style="color:#333333;font-size:12px">Oi <b>Ana</b>, veja</td>` +
    `<td><a href="https://loja.com/b">Comprar</a></td></tr></table>`;
  const a = applyEdits("html", src, [{ id: "t1", link: "https://loja.com/a" }]);
  assert("source" in a);
  assert(a.source.includes(`<td style="color:#333333;font-size:12px"><a href="https://loja.com/a" class="mw-link" ` +
    `style="color:#333333;text-decoration:none">Oi <b>Ana</b>, veja</a></td>`), a.source);
  assertEquals(listEditables("html", a.source, ASSET).items, [
    { id: "t1", tipo: "texto", texto: "Oi Ana, veja", link: "https://loja.com/a" },
    { id: "b1", tipo: "botao", texto: "Comprar", link: "https://loja.com/b" },
  ]);
  const t = applyEdits("html", a.source, [{ id: "t1", texto: "Olá" }]);
  assert("source" in t && t.source.includes(`text-decoration:none">Olá</a></td>`), JSON.stringify(t));
  const back = applyEdits("html", a.source, [{ id: "t1", link: null }]);
  assertEquals("source" in back ? back.source : back, src);
  // sem cor no bloco: a cor herdada
  const plain = applyEdits("html", `<p>Texto</p>`, [{ id: "t1", link: "https://loja.com/x" }]);
  assert("source" in plain && plain.source === `<p><a href="https://loja.com/x" class="mw-link" style="color:inherit;text-decoration:none">Texto</a></p>`,
    JSON.stringify(plain));
  // um <a> do próprio HTML (sem a marca) continua botão, não texto
  assertEquals(listEditables("html", `<p><a href="https://x.com">Ver</a></p>`, ASSET).items.map((i) => i.tipo), ["botao"]);
});

Deno.test("B26a XSS na troca: nada de script, evento ou javascript: no HTML montado pelo caminho do salvar", async () => {
  const evil = `<script>alert(1)</script><img src=x onerror=alert(1)>"><svg onload=alert(1)> {{first_name}}`;
  for (const [kind, src, ids] of [["blocks", MJML, ["t1", "b1"]], ["html", HTML, ["t1", "b1"]]] as const) {
    const r = applyEdits(kind, src, [{ id: ids[0], texto: evil }, { id: ids[1], texto: evil }]);
    assert("source" in r, kind);
    assert(!r.source.includes("<script>alert") && !r.source.includes("<img src=x"), kind);
    const built = await buildTemplate(deps, kind, r.source);
    assert(!("refusal" in built), `${kind} recusado: ${JSON.stringify(built)}`);
    const html = (built as { html: string }).html.toLowerCase();
    // o ataque só pode sobrar como texto escapado: nenhuma tag script ou svg, nenhum atributo de evento numa tag de verdade
    assert(!html.includes("<script") && !html.includes("<svg") && !/<[^>]*\son[a-z]+\s*=/.test(html) &&
      !html.includes("javascript:"), kind);
    assert(html.includes("&lt;script&gt;alert(1)&lt;/script&gt;"), kind);
  }
});

Deno.test("B26a prévia: a classe mw-e-<id> em cada editável sobrevive ao MJML e ao saneador; o source salvo não muda", async () => {
  for (const [kind, src, ids] of [["blocks", MJML, ["t1", "t2", "b1", "i1", "i2"]],
    ["html", HTML, ["t1", "t2", "b1", "b2", "b3", "i1", "i2"]]] as const) {
    const marked = markSource(kind, src);
    const built = await buildTemplate(deps, kind, marked);
    assert(!("refusal" in built), kind);
    const html = (built as { html: string }).html;
    for (const id of ids) assert(html.includes(`mw-e-${id}`), `${kind} ${id}`);
    assertEquals(listEditables(kind, marked, ASSET).items.map((i) => i.id), listEditables(kind, src, ASSET).items.map((i) => i.id));
  }
});

// ---------- a Edge: edit, editaveis e preview com marcar ----------
const WS = "11111111-1111-4111-8111-111111111111";
const W2 = "22222222-2222-4222-8222-222222222222";
const USER = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const T1 = "33333333-3333-4333-8333-333333333333";
const TW2 = "44444444-4444-4444-8444-444444444444";
type Row = { id: string; workspace_id: string; kind: string; name: string; source: string; html: string; text: string;
  revision: number };

function world(role = "editor") {
  const rows = new Map<string, Row>([
    [T1, { id: T1, workspace_id: WS, kind: "blocks", name: "Oferta", source: MJML, html: "<p>x</p>", text: "x", revision: 3 }],
    [TW2, { id: TW2, workspace_id: W2, kind: "html", name: "w2", source: HTML, html: "<p>y</p>", text: "y", revision: 1 }],
  ]);
  const saves: Record<string, unknown>[] = [];
  const ok = (data: unknown): Promise<RpcResult> => Promise.resolve({ data, error: null });
  const d: Deps = {
    forUser: () => ({
      userId: () => Promise.resolve(USER),
      rpc(fn, args) {
        if (fn === "email_template_access") {
          return role === "editor" ? ok(WS) : Promise.resolve({ data: null, error: { code: "42501", message: "Só admin e editor podem editar modelos de e-mail." } });
        }
        if (fn === "email_template_get") {
          const t = rows.get(String(args.p_id));
          return t ? ok({ ...t, variables: [] }) : Promise.resolve({ data: null, error: { code: "P0002", message: "Modelo não encontrado." } });
        }
        throw new Error(`rpc ${fn}`);
      },
      customFields: () => Promise.resolve([]),
      contact: () => Promise.resolve(null),
      fieldValues: () => Promise.resolve([]),
    }),
    service: {
      rpc(fn, args) {
        if (fn !== "email_template_save") throw new Error(`svc ${fn}`);
        saves.push(args);
        const t = rows.get(String(args.p_id))!;
        if (t.revision !== args.p_expected_revision) return ok([{ status: "conflict", id: t.id, revision: t.revision }]);
        Object.assign(t, { source: args.p_source, html: args.p_html, text: args.p_text, revision: t.revision + 1 });
        return ok([{ status: "saved", id: t.id, revision: t.revision }]);
      },
      upload: () => Promise.resolve({ error: null }),
    },
    assetBase: ASSET,
    log: () => {},
    fetchImage: () => Promise.resolve({ ok: false, codigo: "network_error" }),
  };
  const call = async (action: string, body: unknown) => {
    const res = await createHandler(d)(new Request(`http://local/mw-email-template/${action}?workspace_id=${WS}`, {
      method: "POST",
      headers: { authorization: "Bearer jwt", "content-type": "application/json" },
      body: JSON.stringify(body),
    }));
    return { status: res.status, body: await res.json() };
  };
  return { call, rows, saves };
}

Deno.test("B26a Edge edit: troca e grava com a revisão; devolve o modelo e os editáveis novos", async () => {
  const w = world();
  const r = await w.call("edit", { template_id: T1, revision: 3, edits: [{ id: "t2", texto: "Até logo" }, { id: "b1", link: "https://loja.com/c" }] });
  assertEquals(r.status, 200);
  assertEquals(r.body.template.revision, 4);
  assert(String(r.body.template.html).includes("Até logo"));
  assertEquals(r.body.editaveis.items.find((i: { id: string }) => i.id === "b1").link, "https://loja.com/c");
  assertEquals(r.body.editaveis.warnings.some((x: { type: string }) => x.type === "button_no_link"), false);
  assertEquals([w.saves.length, w.saves[0].p_expected_revision, w.saves[0].p_kind, w.saves[0].p_name], [1, 3, "blocks", "Oferta"]);
  assert(String(w.saves[0].p_source).includes("<mj-text>Até logo</mj-text>"));
});

Deno.test("B26a Edge edit: revisão velha 409 sem gravar; id desconhecido 422; outro workspace 404; corpo errado 400; papel 403", async () => {
  const w = world();
  const stale = await w.call("edit", { template_id: T1, revision: 2, edits: [{ id: "t1", texto: "x" }] });
  assertEquals([stale.status, stale.body.revision], [409, 3]);
  const unknown = await w.call("edit", { template_id: T1, revision: 3, edits: [{ id: "t9", texto: "x" }] });
  assertEquals([unknown.status, unknown.body.error], [422, EDIT_MSG.not_found]);
  const badLink = await w.call("edit", { template_id: T1, revision: 3, edits: [{ id: "b1", link: "javascript:alert(1)" }] });
  assertEquals([badLink.status, badLink.body.error], [422, EDIT_MSG.link_invalid]);
  const other = await w.call("edit", { template_id: TW2, revision: 1, edits: [{ id: "t1", texto: "x" }] });
  assertEquals(other.status, 404);
  const bad = await w.call("edit", { template_id: T1, edits: [] });
  assertEquals(bad.status, 400);
  assertEquals(w.saves.length, 0);
  const viewer = await world("viewer").call("edit", { template_id: T1, revision: 3, edits: [{ id: "t1", texto: "x" }] });
  assertEquals(viewer.status, 403);
});

Deno.test("B26a Edge editaveis e preview com marcar", async () => {
  const w = world();
  const e = await w.call("editaveis", { template_id: T1 });
  assertEquals([e.status, e.body.revision, e.body.items.length, e.body.warnings.length], [200, 3, 5, 3]);
  const p = await w.call("preview", { template_id: T1, marcar: true });
  assertEquals(p.status, 200);
  for (const id of ["t1", "t2", "b1", "i1", "i2"]) assert(String(p.body.html).includes(`mw-e-${id}`), id);
  const plain = await w.call("preview", { template_id: T1 });
  assertEquals(plain.body.html, "<p>x</p>");
  const wrong = await w.call("preview", { template_id: T1, marcar: "sim" });
  assertEquals(wrong.status, 400);
  assertEquals(w.rows.get(T1)!.source, MJML);
});

// ---------- auditoria de 15/11 ----------
Deno.test("auditoria 15/11 (1): texto com bloco dentro edita só o nó de texto direto; a tabela e o rodapé ficam", () => {
  const src = `<div> Oi <table><tr><td><a href="https://loja.com/c">Comprar</a></td></tr></table>` +
    `<p>rodape <a href="https://loja.com/u">Descadastrar</a></p></div>`;
  assertEquals(listEditables("html", src, ASSET).items, [
    { id: "t1", tipo: "texto", texto: "Oi" },
    { id: "b1", tipo: "botao", texto: "Comprar", link: "https://loja.com/c" },
    { id: "t2", tipo: "texto", texto: "rodape" },
    { id: "b2", tipo: "botao", texto: "Descadastrar", link: "https://loja.com/u" },
  ]);
  assertEquals(applyEdits("html", src, [{ id: "t1", texto: "Olá" }]), { source: src.replace(" Oi ", " Olá ") });
  assertEquals(applyEdits("html", src, [{ id: "t2", texto: "Rodapé" }]), { source: src.replace("rodape ", "Rodapé ") });
  // tudo inline (texto e formatação) continua o elemento inteiro
  assertEquals(applyEdits("html", `<p>Oi <b>Ana</b></p>`, [{ id: "t1", texto: "Olá" }]), { source: `<p>Olá</p>` });
  // o link dentro da formatação também segura: só o nó de texto direto
  const deep = `<p>Oi <span><a href="https://x.com">aqui</a></span></p>`;
  assertEquals(applyEdits("html", deep, [{ id: "t1", texto: "Olá" }]), { source: deep.replace("Oi ", "Olá ") });
});

Deno.test("auditoria 15/11 (2): href sem aspas, com aspas simples e href=\"...\" dentro de outro atributo, pelas posições", () => {
  const unq = `<p><a href=https://old.com>Ver</a></p>`;
  assertEquals(applyEdits("html", unq, [{ id: "b1", link: "https://new.com" }]),
    { source: `<p><a href="https://new.com">Ver</a></p>` });
  const sq = `<a href='https://old.com' class=x>Ver</a>`;
  assertEquals(applyEdits("html", sq, [{ id: "b1", link: "https://new.com" }]),
    { source: `<a class=x href="https://new.com">Ver</a>` });
  const inside = `<a title='veja href="https://fake.com"' href="https://old.com">Ver</a>`;
  assertEquals(applyEdits("html", inside, [{ id: "b1", link: "https://new.com" }]),
    { source: `<a title='veja href="https://fake.com"' href="https://new.com">Ver</a>` });
  const mj = `<mj-button href=https://old.com>Comprar</mj-button><mj-image src='${ASSET}a.png' href=https://old.com/i />`;
  assertEquals(listEditables("blocks", mj, ASSET).items.map((i) => i.link), ["https://old.com", "https://old.com/i"]);
  assertEquals(applyEdits("blocks", mj, [{ id: "b1", link: "https://new.com" }]),
    { source: `<mj-button href="https://new.com">Comprar</mj-button><mj-image src='${ASSET}a.png' href=https://old.com/i />` });
  // B26f: o link do texto com o href sem aspas
  const tl = `<p><a class=mw-link href=https://old.com>Oi</a></p>`;
  assertEquals(applyEdits("html", tl, [{ id: "t1", link: "https://new.com" }]),
    { source: `<p><a class=mw-link href="https://new.com">Oi</a></p>` });
  // atributo repetido: vale o 1º (como o navegador) e a troca deixa um só
  const dup = `<mj-button href="https://a.com" href="https://b.com">X</mj-button>`;
  assertEquals(listEditables("blocks", dup, ASSET).items[0].link, "https://a.com");
  assertEquals(applyEdits("blocks", dup, [{ id: "b1", link: "https://new.com" }]),
    { source: `<mj-button href="https://new.com">X</mj-button>` });
  // a marca da prévia na tag com class sem aspas: uma class só, com o valor de antes
  assertEquals(markSource("html", `<p class=x>Oi</p>`), `<p class="x mw-e-t1">Oi</p>`);
});

Deno.test("auditoria 15/11 (11): <mj-text/> autofechado fica de fora; MJML lido em tempo linear", () => {
  const mj = `<mj-text/><mj-text>Oi</mj-text>`;
  assertEquals(listEditables("blocks", mj, ASSET).items, [{ id: "t1", tipo: "texto", texto: "Oi" }]);
  assertEquals(applyEdits("blocks", mj, [{ id: "t1", texto: "Olá" }]), { source: `<mj-text/><mj-text>Olá</mj-text>` });
  const many = "<mj-text>".repeat(8_000);
  const t0 = performance.now();
  assertEquals(listEditables("blocks", many, ASSET).items, []);
  const ms = performance.now() - t0;
  assert(ms < 300, `${ms} ms`);
});

Deno.test("auditoria 15/11 (11): HTML aninhado acima do teto do saneador dá NestingError, sem estourar a pilha", () => {
  const deep = "<div>".repeat(50_000) + "x";
  assertThrows(() => markSource("html", deep), NestingError);
  assertThrows(() => listEditables("html", deep, ASSET), NestingError);
  assertEquals(listEditables("html", "<div>".repeat(1_999) + "x" + "</div>".repeat(1_999), ASSET).items,
    [{ id: "t1", tipo: "texto", texto: "x" }]);
});

Deno.test("auditoria 15/11 (11): link com caractere de controle ou de formatação recusado; link e src fora do LINK_RE não saem", () => {
  for (const link of ["https://x.com/​", "https://x.com/‮", "https://x.com/\u0001", "https://x.com/\u007f",
    "https://x­.com"]) {
    assertEquals(applyEdits("blocks", MJML, [{ id: "b1", link }]), { error: "link_invalid" }, JSON.stringify(link));
  }
  const src = `<a href="javascript:alert(1)">x</a><a href="https://ok.com/​">y</a>` +
    `<img src="data:image/png;base64,AAAA"><img src="http://x.com/a.png">`;
  const r = listEditables("html", src, ASSET);
  assertEquals(r.items, [
    { id: "b1", tipo: "botao", texto: "x", link: null },
    { id: "b2", tipo: "botao", texto: "y", link: null },
    { id: "i1", tipo: "imagem", link: null, src: "" },
    { id: "i2", tipo: "imagem", link: null, src: "" },
  ]);
  assertEquals(r.warnings.filter((x) => x.type === "image_not_ours"),
    [{ type: "image_not_ours", id: "i1", src: "" }, { type: "image_not_ours", id: "i2", src: "" }]);
});

Deno.test("auditoria 15/11 (11) Edge: prévia com marcar de HTML aninhado demais e de MJML acima de 50 KB dá 422, nunca 500", async () => {
  const w = world();
  const deep = await w.call("preview", { kind: "html", source: "<div>".repeat(50_000) + "x", marcar: true });
  assertEquals([deep.status, deep.body.error], [422, "O HTML tem elementos aninhados demais."]);
  const big = await w.call("preview", {
    kind: "blocks",
    source: `<mjml><mj-body><mj-text>${"a".repeat(60_000)}</mj-text></mj-body></mjml>`,
    marcar: true,
  });
  assertEquals([big.status, big.body.error], [422, "O modelo em blocos pode ter até 50 KB."]);
});

Deno.test("auditoria 15/11 (14) Edge: a lista de editáveis e a prévia marcada são só para admin e editor (403)", async () => {
  const v = world("viewer");
  assertEquals((await v.call("editaveis", { template_id: T1 })).status, 403);
  assertEquals((await v.call("preview", { template_id: T1, marcar: true })).status, 403);
});

// B37 (reconferência da [C], 16/11): a profundidade contada linearmente antes do parser
Deno.test("B37 Edge: prévia marcada com \"<a href=x>y\" repetido até 253 KB dá 422 em menos de 200 ms, sem o parser", async () => {
  const w = world();
  const unit = "<a href=x>y";
  const source = unit.repeat(Math.floor(253 * 1024 / unit.length));
  const t0 = performance.now();
  const res = await w.call("preview", { kind: "html", source, marcar: true });
  const ms = performance.now() - t0;
  assertEquals([res.status, res.body.error], [422, "O HTML tem elementos aninhados demais."]);
  assert(ms < 200, `${Math.round(ms)} ms`);
});

Deno.test("B37 nestingTooDeep: acima do teto só com tags abertas de verdade; comentário, miolo cru, void, autofechada e irmãs não somam", () => {
  const n = MAX_NESTING + 1;
  assertEquals(nestingTooDeep("<div>".repeat(n)), true);
  assertEquals(nestingTooDeep("<DIV class='a>b'>".repeat(n)), true);
  assertEquals(nestingTooDeep("<div>".repeat(MAX_NESTING)), false);
  for (const ok of [
    "<div></div>".repeat(n),
    `<!--${"<div>".repeat(n)}-->`,
    `<style>${"<div>".repeat(n)}</style>`,
    `<STYLE>${"<div>".repeat(n)}</Style><p>x</p>`,
    "<br>".repeat(n) + "<img src=a>".repeat(n),
    "<div/>".repeat(n),
    "<p>a".repeat(n),
    "<table><tr><td>a".repeat(1) + "<td>b".repeat(n) + "</table>",
    "<ul>" + "<li>x".repeat(n) + "</ul>",
    "a < b ".repeat(n),
    // fecho fora de ordem: desempilha até a mesma tag
    ("<div><span>" + "</div>").repeat(n),
  ]) {
    assertEquals(nestingTooDeep(ok), false, ok.slice(0, 40));
  }
  // o mesmo resultado do laço com o parser num modelo de verdade: nada a recusar
  const real = Deno.readTextFileSync(new URL("./fixtures/html/pronto.html", import.meta.url));
  assertEquals(nestingTooDeep(real), false);
});

Deno.test("B37: varredura linear: 256 KB de \"<\" soltos e de miolo cru em menos de 200 ms", () => {
  for (const source of ["<".repeat(262_000), "<style>" + "a".repeat(262_000), "<!--" + "<".repeat(262_000)]) {
    const t0 = performance.now();
    assertEquals(nestingTooDeep(source), false);
    assert(performance.now() - t0 < 200, source.slice(0, 10));
  }
});
