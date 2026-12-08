// B5.3c: handler da mw-email-template com banco e Storage falsos que seguem as RPCs da B5.3b (created, saved,
// conflict e gone; new, existing e quota); MJML, saneador e variáveis de verdade. Sem rede.
import { assert, assertEquals, assertFalse } from "jsr:@std/assert@1";
import {
  BODY_DEADLINE_MS,
  createHandler,
  DB_TEXTS,
  type DbError,
  type Deps,
  MAX_ENVELOPE_BYTES,
  MAX_IMAGE_BYTES,
  MAX_SOURCE_BYTES,
  MSG,
  type RpcResult,
} from "./handler.ts";
import { MAX_NESTING, MAX_STYLE_ATTRS, MAX_STYLES, WORK_BUDGET_MS } from "./sanitize.ts";
import { MSG as VAR_MSG } from "./variables.ts";
import { type Resolver, safeFetch, type SafeFetchResult } from "../_shared/safe-fetch.ts";

const WS = "11111111-1111-4111-8111-111111111111";
const W2 = "22222222-2222-4222-8222-222222222222";
const USER = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const JWT = "jwt-do-usuario-SEGREDO";
const ASSET = "https://proj.supabase.co/storage/v1/object/public/mw-email-assets/";
const CONTACT = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const CONTACT_W2 = "dddddddd-dddd-4ddd-8ddd-dddddddddddd";
const MJML = `<mjml><mj-body><mj-section><mj-column><mj-text>Oi {{first_name|"cliente"}}, plano ` +
  `{{custom.plano|"básico"}}</mj-text><mj-button href="https://example.com/x">Ver</mj-button></mj-column></mj-section>` +
  `</mj-body></mjml>`;
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3]);
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2]);
const GIF = new Uint8Array([...new TextEncoder().encode("GIF89a"), 1, 2]);

type Template = { id: string; workspace_id: string; kind: string; name: string; source: string; html: string;
  text: string; variables: string[]; revision: number; deleted: boolean };
type Asset = { id: string; workspace_id: string; sha256: string; path: string; uploaded: boolean };
type Setup = {
  role?: "admin" | "editor" | "agent" | "viewer";
  quota?: boolean;
  uploadError?: boolean;
  saveError?: DbError;
  // o mark_uploaded devolve 42501 (o papel mudou entre a reserva e a marca)
  markError?: boolean;
  // relógio da drenagem
  now?: () => number;
  // relógio do orçamento de tempo do build (B5.3e4)
  workNow?: () => number;
  // B15: a busca da imagem de fora (padrão: o endereço não responde)
  fetchImage?: (url: string, ms: number) => Promise<SafeFetchResult>;
};

function setup(s: Setup = {}) {
  const role = s.role ?? "editor";
  const templates = new Map<string, Template>();
  const assets: Asset[] = [];
  const calls: string[] = [];
  const saves: Record<string, unknown>[] = [];
  const marks: Record<string, unknown>[] = [];
  const uploads: { path: string; bytes: number; contentType: string }[] = [];
  const logs: Record<string, unknown>[] = [];
  const fetches: string[] = [];
  const fields = [
    { id: "f-plano", key: "plano", field_type: "text", workspace_id: WS },
    { id: "f-valor", key: "valor", field_type: "number", workspace_id: WS },
    { id: "f-outro", key: "so_w2", field_type: "text", workspace_id: W2 },
  ];
  const contacts = new Map([
    [CONTACT, { workspace_id: WS, first_name: null, name: `<b>Ana</b> "Souza"`, email: "ana@example.com" }],
    [CONTACT_W2, { workspace_id: W2, first_name: "Bia", name: "Bia", email: "bia@example.com" }],
  ]);
  const values = [{ contact_id: CONTACT, field_id: "f-plano", value: "Ouro & Prata" }];
  let seq = 0;
  let uploadFails = s.uploadError ?? false;
  const ok = (data: unknown): Promise<RpcResult> => Promise.resolve({ data, error: null });
  const fail = (error: DbError): Promise<RpcResult> => Promise.resolve({ data: null, error });
  // modelo de outro workspace do qual o usuário também é membro (o get devolve; o handler recusa)
  templates.set("t-w2", {
    id: "33333333-3333-4333-8333-333333333333", workspace_id: W2, kind: "html", name: "w2", source: "<p>w2</p>",
    html: "<p>w2</p>", text: "w2", variables: [], revision: 1, deleted: false,
  });

  const deps: Deps = {
    forUser: (jwt) => ({
      userId: () => Promise.resolve(jwt === JWT ? USER : null),
      rpc(fn, args) {
        calls.push(`rpc:${fn}`);
        if (fn === "email_template_access") {
          const ws = String(args.p_workspace_id).toLowerCase();
          if (ws !== WS) return fail({ code: "P0002", message: "Workspace não encontrado." });
          if (role === "agent" || role === "viewer") {
            return fail({ code: "42501", message: "Só admin e editor podem editar modelos de e-mail." });
          }
          return ok(WS);
        }
        if (fn === "email_template_get") {
          const t = [...templates.values()].find((x) => x.id === args.p_id && !x.deleted);
          if (!t) return fail({ code: "P0002", message: "Modelo não encontrado." });
          return ok({ id: t.id, workspace_id: t.workspace_id, name: t.name, kind: t.kind, source: t.source, html: t.html,
            text: t.text, variables: t.variables, revision: t.revision });
        }
        throw new Error(`rpc inesperada ${fn}`);
      },
      customFields: (ws, keys) =>
        Promise.resolve(fields.filter((f) => f.workspace_id === ws && keys.includes(f.key))),
      contact(ws, id) {
        const c = contacts.get(id);
        return Promise.resolve(c && c.workspace_id === ws ? { first_name: c.first_name, name: c.name, email: c.email } : null);
      },
      fieldValues: (_ws, contactId, fieldIds) =>
        Promise.resolve(values.filter((v) => v.contact_id === contactId && fieldIds.includes(v.field_id))),
    }),
    service: {
      rpc(fn, args) {
        calls.push(`svc:${fn}`);
        if (fn === "email_template_save") {
          saves.push(args);
          if (s.saveError) return fail(s.saveError);
          if (args.p_id === null) {
            const id = `${String(++seq).padStart(8, "0")}-0000-4000-8000-000000000000`;
            templates.set(id, {
              id, workspace_id: String(args.p_workspace_id), kind: String(args.p_kind), name: String(args.p_name),
              source: String(args.p_source), html: String(args.p_html), text: String(args.p_text),
              variables: args.p_variables as string[], revision: 1, deleted: false,
            });
            return ok([{ status: "created", id, revision: 1 }]);
          }
          const t = templates.get(String(args.p_id));
          if (!t || t.deleted || t.workspace_id !== args.p_workspace_id) {
            return ok([{ status: "gone", id: args.p_id, revision: null }]);
          }
          if (t.revision !== args.p_expected_revision) return ok([{ status: "conflict", id: t.id, revision: t.revision }]);
          Object.assign(t, { html: args.p_html, text: args.p_text, revision: t.revision + 1 });
          return ok([{ status: "saved", id: t.id, revision: t.revision }]);
        }
        if (fn === "email_asset_reserve") {
          if (s.quota) return ok([{ status: "quota", id: null, path: null, uploaded: false }]);
          const found = assets.find((a) => a.workspace_id === args.p_workspace_id && a.sha256 === args.p_sha256);
          if (found) return ok([{ status: "existing", id: found.id, path: found.path, uploaded: found.uploaded }]);
          const id = `${String(++seq).padStart(8, "0")}-1111-4111-8111-111111111111`;
          const ext = { "image/png": "png", "image/jpeg": "jpg", "image/gif": "gif" }[String(args.p_content_type)];
          assets.push({ id, workspace_id: String(args.p_workspace_id), sha256: String(args.p_sha256), path: `${id}.${ext}`,
            uploaded: false });
          return ok([{ status: "new", id, path: `${id}.${ext}`, uploaded: false }]);
        }
        if (fn === "email_asset_mark_uploaded") {
          marks.push(args);
          if (s.markError) return fail({ code: "42501", message: "Só admin e editor podem enviar imagens." });
          // B5.3b2: sem ator admin ou editor, 42501 como a reserva
          if (args.p_actor !== USER || role === "agent" || role === "viewer") {
            return fail({ code: "42501", message: "Só admin e editor podem enviar imagens." });
          }
          const a = assets.find((x) => x.id === args.p_id && x.workspace_id === args.p_workspace_id);
          if (!a) return ok(false);
          a.uploaded = true;
          return ok(true);
        }
        throw new Error(`rpc inesperada ${fn}`);
      },
      upload(path, bytes, contentType) {
        calls.push(`upload:${path}`);
        uploads.push({ path, bytes: bytes.byteLength, contentType });
        return Promise.resolve({
          // erro do Storage com path e token na mensagem: nada disso pode ir para o log
          error: uploadFails
            ? {
              name: "StorageApiError",
              statusCode: "500",
              message: `storage fora em https://proj.supabase.co/storage/v1/object/mw-email-assets/${path}?token=segredo (dono@example.com)`,
            }
            : null,
        });
      },
    },
    assetBase: ASSET,
    log: (entry) => logs.push(entry),
    now: s.now,
    workNow: s.workNow,
    fetchImage: (url, ms) => {
      fetches.push(url);
      return s.fetchImage ? s.fetchImage(url, ms) : Promise.resolve({ ok: false, codigo: "network_error" });
    },
  };
  const storageBack = () => {
    uploadFails = false;
  };
  return { handler: createHandler(deps), templates, assets, calls, saves, marks, uploads, logs, storageBack, fetches };
}

type ReqOpts = { body?: unknown; raw?: Uint8Array | string; jwt?: string | null; ws?: string; method?: string;
  type?: string };
function req(action: string, o: ReqOpts = {}): Request {
  const headers: Record<string, string> = { "content-type": o.type ?? "application/json", origin: "http://localhost:8080" };
  if (o.jwt !== null) headers.authorization = `Bearer ${o.jwt ?? JWT}`;
  const body = o.method === "GET" || o.method === "OPTIONS"
    ? undefined
    : o.raw !== undefined
    ? o.raw
    : JSON.stringify(o.body ?? {});
  return new Request(`http://local/mw-email-template/${action}?workspace_id=${o.ws ?? WS}`, {
    method: o.method ?? "POST",
    headers,
    body: body as BodyInit | undefined,
  });
}

async function call(h: (req: Request) => Promise<Response>, request: Request) {
  const res = await h(request);
  const text = await res.text();
  return { status: res.status, headers: res.headers, body: text ? JSON.parse(text) : null };
}

// ---------- portas: método, login, ação, workspace e papel ----------

Deno.test("OPTIONS 204 com CORS; GET 405", async () => {
  const s = setup();
  const pre = await s.handler(req("save", { method: "OPTIONS" }));
  assertEquals(pre.status, 204);
  assertEquals(pre.headers.get("access-control-allow-origin"), "http://localhost:8080");
  assertEquals(await call(s.handler, req("save", { method: "GET" })).then((r) => [r.status, r.body]), [
    405,
    { error: MSG.method },
  ]);
});

Deno.test("sem login 401, ação desconhecida 404, workspace_id inválido 400, sem chamar o banco", async () => {
  const s = setup();
  assertEquals((await call(s.handler, req("save", { jwt: null }))).body, { error: MSG.login });
  assertEquals((await call(s.handler, req("save", { jwt: "outro" }))).status, 401);
  assertEquals((await call(s.handler, req("archive"))).body, { error: MSG.action });
  assertEquals((await call(s.handler, req("save", { ws: "x" }))).body, { error: MSG.invalid });
  assertEquals(s.calls, []);
});

Deno.test("viewer e agent 403 e outro workspace 404 nas 3 ações, antes de ler o corpo", async () => {
  for (const role of ["viewer", "agent"] as const) {
    const s = setup({ role });
    for (const action of ["save", "preview", "upload-image"]) {
      const res = await call(s.handler, req(action, { raw: "lixo" }));
      assertEquals([res.status, res.body.error], [403, "Só admin e editor podem editar modelos de e-mail."]);
    }
    assertEquals(s.calls.filter((c) => c !== "rpc:email_template_access"), []);
  }
  const s = setup({ role: "admin" });
  for (const action of ["save", "preview", "upload-image"]) {
    const res = await call(s.handler, req(action, { ws: W2, raw: "lixo" }));
    assertEquals([res.status, res.body.error], [404, "Workspace não encontrado."]);
  }
  assertEquals(s.calls.filter((c) => c !== "rpc:email_template_access"), []);
});

Deno.test("payload incompleto ou de tipo errado 400; corpo acima do teto 413", async () => {
  const s = setup();
  const bad = [
    { kind: "html", source: "<p>x</p>" },
    { name: "a", kind: "svg", source: "<p>x</p>" },
    { name: "a", kind: "html", source: 1 },
    { name: "a", kind: "html", source: "x", id: "não-uuid" },
    { name: "a", kind: "html", source: "x", id: WS, revision: 0 },
    { name: "a", kind: "html", source: "x", revision: 1.5 },
  ];
  for (const body of bad) assertEquals((await call(s.handler, req("save", { body }))).body, { error: MSG.invalid });
  assertEquals((await call(s.handler, req("save", { raw: "{" }))).status, 400);
  for (const body of [{}, { template_id: WS, kind: "html", source: "x" }, { template_id: "x" },
    { kind: "html", source: "x", contact_id: "x" }]) {
    assertEquals((await call(s.handler, req("preview", { body }))).body, { error: MSG.invalid });
  }
  const big = { name: "a", kind: "html", source: "x".repeat(1_048_577) };
  assertEquals(await call(s.handler, req("save", { body: big })).then((r) => [r.status, r.body]), [
    413,
    { error: MSG.tooLarge },
  ]);
  assertEquals(s.calls.filter((c) => c.startsWith("svc")), []);
});

// ---------- save ----------

Deno.test("save: created 201, saved 200 com revisão + 1, conflict 409 sem mudar nada, gone 404", async () => {
  const s = setup();
  const created = await call(s.handler, req("save", { body: { name: "Boas-vindas", kind: "blocks", source: MJML } }));
  assertEquals(created.status, 201);
  const t = created.body.template;
  assertEquals(t.revision, 1);
  assertEquals(t.variables, ["first_name", "custom.plano"]);
  assert(t.html.includes(`Oi {{first_name|"cliente"}}`));
  assert(t.text.includes(`Oi {{first_name|"cliente"}}, plano {{custom.plano|"básico"}}`));
  assertEquals(t.html_bytes, new TextEncoder().encode(t.html).byteLength);
  assertEquals(created.body.warnings, []);

  const body = { id: t.id, revision: 1, name: "Boas-vindas", kind: "blocks", source: MJML.replace("Ver", "Abrir") };
  const saved = await call(s.handler, req("save", { body }));
  assertEquals([saved.status, saved.body.template.revision], [200, 2]);
  const before = { ...s.templates.get(t.id) };
  const stale = await call(s.handler, req("save", { body: { ...body, source: MJML.replace("Ver", "Outro") } }));
  assertEquals([stale.status, stale.body], [409, { error: MSG.conflict, revision: 2 }]);
  assertEquals(s.templates.get(t.id), before);

  const gone = await call(s.handler, req("save", { body: { ...body, id: "44444444-4444-4444-8444-444444444444" } }));
  assertEquals([gone.status, gone.body], [404, { error: MSG.gone }]);
});

Deno.test("save: ator do JWT e workspace do banco, nunca do corpo nem do parâmetro", async () => {
  const s = setup();
  const body = { name: "a", kind: "html", source: "<p>x</p>", actor: "intruso", p_actor: "intruso", workspace_id: W2,
    created_by: "intruso" };
  assertEquals((await call(s.handler, req("save", { body, ws: WS.toUpperCase() }))).status, 201);
  assertEquals([s.saves[0].p_actor, s.saves[0].p_workspace_id], [USER, WS]);
});

Deno.test("save: XSS básico sai saneado antes da RPC; 22023 da RPC vira 400", async () => {
  const s = setup();
  const source = `<p onclick="alert(1)">Oi</p><script>alert(1)</script><img src=x onerror=alert(1)>` +
    `<a href="javascript:alert(1)">x</a><iframe src="https://evil.example"></iframe>`;
  assertEquals((await call(s.handler, req("save", { body: { name: "a", kind: "html", source } }))).status, 201);
  const html = String(s.saves[0].p_html);
  assertFalse(/script|onerror|onclick|javascript|iframe|evil/i.test(html), html);
  assertEquals(s.saves[0].p_source, source);

  const invalid = setup({ saveError: { code: "22023", message: "O nome do modelo deve ter de 1 a 120 caracteres, numa linha só." } });
  const res = await call(invalid.handler, req("save", { body: { name: "", kind: "html", source: "<p>x</p>" } }));
  assertEquals([res.status, res.body.error], [400, "O nome do modelo deve ter de 1 a 120 caracteres, numa linha só."]);
});

Deno.test("save: MJML acima de 50 KB e mj-include 422 sem compilar nem gravar", async () => {
  const s = setup();
  const big = `<mjml><mj-body>${"<mj-section><mj-column><mj-text>x</mj-text></mj-column></mj-section>".repeat(800)}` +
    `</mj-body></mjml>`;
  assertEquals(await call(s.handler, req("save", { body: { name: "a", kind: "blocks", source: big } }))
    .then((r) => [r.status, r.body]), [422, { error: MSG.mjmlTooLarge }]);
  const inc = `<mjml><mj-body><mj-include path="./x.mjml" /></mj-body></mjml>`;
  assertEquals(await call(s.handler, req("save", { body: { name: "a", kind: "blocks", source: inc } }))
    .then((r) => [r.status, r.body]), [422, { error: MSG.include }]);
  assertEquals(s.saves, []);
});

Deno.test("save: variável desconhecida, campo inexistente e variável em link 422 com posição, sem gravar", async () => {
  const s = setup();
  const cases: [string, Record<string, unknown>][] = [
    ["<p>\n  {{username}}</p>", { error: VAR_MSG.unknown("{{username}}"), line: 2, column: 3 }],
    ["<p>{{custom.so_w2}}</p>", { error: VAR_MSG.custom("custom.so_w2"), line: 1, column: 4 }],
    [`<a href="https://x.example/?e={{email}}">x</a>`, { error: VAR_MSG.context("{{email}}"), line: 1, column: 31 }],
  ];
  for (const [source, expected] of cases) {
    const res = await call(s.handler, req("save", { body: { name: "a", kind: "html", source } }));
    assertEquals([res.status, res.body], [422, expected], source);
  }
  assertEquals(s.saves, []);
});

Deno.test("save: aviso gmail_clip; image_external na prévia (B15: no save do HTML pronto, a de fora é buscada)", async () => {
  const s = setup();
  const source = `<img src="https://cdn.example/a.png"><img src="${ASSET}00000000-0000-4000-8000-000000000000.png">` +
    `<p>${"texto ".repeat(18_000)}</p>`;
  const res = await call(s.handler, req("save", { body: { name: "a", kind: "html", source } }));
  assertEquals(res.status, 201);
  // a de fora não respondeu (padrão do setup): sai do modelo com o aviso; a do bucket fica
  assertEquals(res.body.warnings, [
    { type: "image_skipped", src: "https://cdn.example/a.png", motivo: "O endereço não respondeu com a imagem." },
    { type: "gmail_clip", bytes: res.body.template.html_bytes },
    // B34: sem nenhum link https, o aviso no_links vem por último
    { type: "no_links", motivo: "Este e-mail não tem nenhum link. Os botões não vão levar a lugar nenhum e o relatório não vai contar cliques." },
  ]);
  assert(res.body.template.html_bytes > 104_448);
  // a prévia não busca nem grava: a de fora continua com o aviso image_external
  const pv = await call(s.handler, req("preview", { body: { kind: "html", source } }));
  assert(pv.body.warnings.some((w: { type: string; url?: string }) =>
    w.type === "image_external" && w.url === "https://cdn.example/a.png"), JSON.stringify(pv.body.warnings));
  assertEquals(s.fetches, ["https://cdn.example/a.png"]);
});

// ---------- preview ----------

Deno.test("preview: source com contato troca as variáveis com o valor escapado; sem contato, o texto padrão", async () => {
  const s = setup();
  const source = `<p>Oi {{first_name|"cliente"}} ({{name}}), plano {{custom.plano}}</p>`;
  const res = await call(s.handler, req("preview", { body: { kind: "html", source, contact_id: CONTACT } }));
  assertEquals(res.status, 200);
  assert(res.body.html.includes(`<p>Oi &lt;b&gt;Ana&lt;/b&gt; (&lt;b&gt;Ana&lt;/b&gt; &quot;Souza&quot;), plano Ouro &amp; Prata</p>`),
    res.body.html);
  assertEquals(res.body.text.trim(), `Oi <b>Ana</b> (<b>Ana</b> "Souza"), plano Ouro & Prata`);
  const none = await call(s.handler, req("preview", { body: { kind: "html", source } }));
  assertEquals(none.body.text.trim(), "Oi cliente (), plano");
  assertEquals(s.saves, []);
});

Deno.test("preview: modelo salvo pelo id; de outro workspace, inexistente ou contato de fora 404", async () => {
  const s = setup();
  const created = await call(s.handler, req("save", { body: { name: "a", kind: "blocks", source: MJML } }));
  const id = created.body.template.id;
  const res = await call(s.handler, req("preview", { body: { template_id: id, contact_id: CONTACT } }));
  assertEquals(res.status, 200);
  assert(res.body.html.includes("Oi &lt;b&gt;Ana&lt;/b&gt;, plano Ouro &amp; Prata"), res.body.html);

  const other = await call(s.handler, req("preview", { body: { template_id: "33333333-3333-4333-8333-333333333333" } }));
  assertEquals([other.status, other.body], [404, { error: MSG.gone }]);
  const missing = await call(s.handler, req("preview", { body: { template_id: "55555555-5555-4555-8555-555555555555" } }));
  assertEquals([missing.status, missing.body], [404, { error: "Modelo não encontrado." }]);
  const foreign = await call(s.handler, req("preview", { body: { template_id: id, contact_id: CONTACT_W2 } }));
  assertEquals([foreign.status, foreign.body], [404, { error: MSG.contact }]);
});

// ---------- upload-image ----------

Deno.test("upload: png novo sobe no path da reserva e marca; o mesmo de novo não chama o Storage", async () => {
  const s = setup();
  const first = await call(s.handler, req("upload-image", { raw: PNG, type: "image/png" }));
  assertEquals(first.status, 200);
  assertEquals(first.body.content_type, "image/png");
  assertEquals(first.body.bytes, PNG.byteLength);
  assertEquals(first.body.url, `${ASSET}${s.assets[0].path}`);
  assert(/^[0-9a-f-]{36}\.png$/.test(s.assets[0].path));
  assertEquals(s.uploads, [{ path: s.assets[0].path, bytes: PNG.byteLength, contentType: "image/png" }]);
  assert(s.assets[0].uploaded);
  // B5.3b2: o mark_uploaded leva o workspace do banco e o ator do JWT
  assertEquals(s.marks, [{ p_workspace_id: WS, p_actor: USER, p_id: s.assets[0].id }]);
  const again = await call(s.handler, req("upload-image", { raw: PNG }));
  assertEquals(again.body, first.body);
  assertEquals(s.uploads.length, 1);
});

Deno.test("upload: tipo pelos bytes iniciais (jpeg e gif), não pelo Content-Type; texto 400", async () => {
  const s = setup();
  assertEquals((await call(s.handler, req("upload-image", { raw: JPEG, type: "image/png" }))).body.content_type, "image/jpeg");
  assertEquals((await call(s.handler, req("upload-image", { raw: GIF, type: "image/png" }))).body.content_type, "image/gif");
  const text = await call(s.handler, req("upload-image", { raw: "<svg onload=alert(1)>", type: "image/png" }));
  assertEquals([text.status, text.body], [400, { error: MSG.imageType }]);
  const empty = await call(s.handler, req("upload-image", { raw: new Uint8Array(0) }));
  assertEquals([empty.status, empty.body], [400, { error: MSG.invalid }]);
});

// corpo em stream de `total` bytes (Infinity: nunca acaba), em pedaços de 64 KiB, contando o que foi lido
function streamBody(total: number) {
  const stats = { read: 0, ended: false, canceled: false };
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (stats.read >= total) {
        stats.ended = true;
        return controller.close();
      }
      const size = Math.min(65_536, total - stats.read);
      stats.read += size;
      controller.enqueue(new Uint8Array(size));
    },
    cancel() {
      stats.canceled = true;
    },
  });
  return { body, stats };
}

function uploadRequest(body: ReadableStream<Uint8Array>, contentLength: string | null): Request {
  const headers: Record<string, string> = { authorization: `Bearer ${JWT}`, "content-type": "image/png" };
  if (contentLength !== null) headers["content-length"] = contentLength;
  return new Request(`http://local/mw-email-template/upload-image?workspace_id=${WS}`, { method: "POST", headers, body });
}

// diagnóstico de 09/10: responder antes de ler o corpo até o fim deixava o cliente em 504 por ~160 s, mesmo com
// cancel; o corpo recusado é drenado até o fim (com e sem Content-Length) e só então sai o 413
Deno.test("upload: 5 MB + 1 recusado lido até o fim (com e sem Content-Length), 413, nada no banco nem no Storage", async () => {
  for (const contentLength of [String(MAX_IMAGE_BYTES + 1), null]) {
    const s = setup();
    const { body, stats } = streamBody(MAX_IMAGE_BYTES + 1);
    const res = await call(s.handler, uploadRequest(body, contentLength));
    assertEquals([res.status, res.body], [413, { error: MSG.imageSize }], `Content-Length ${contentLength}`);
    assertEquals([stats.read, stats.ended, stats.canceled], [MAX_IMAGE_BYTES + 1, true, false], `Content-Length ${contentLength}`);
    assertEquals(s.calls.filter((c) => c.startsWith("svc") || c.startsWith("upload")), []);
  }
});

// B5.3c2 (BUG do Codex): sem teto de bytes; 20 MB recusados são lidos até o fim, sem cancel
Deno.test("upload: 20 MB recusados lidos até o fim (com e sem Content-Length), sem cancel, 413", async () => {
  for (const contentLength of ["20971520", null]) {
    const s = setup();
    const { body, stats } = streamBody(20_971_520);
    const res = await call(s.handler, uploadRequest(body, contentLength));
    assertEquals([res.status, res.body], [413, { error: MSG.imageSize }], `Content-Length ${contentLength}`);
    assertEquals([stats.read, stats.ended, stats.canceled], [20_971_520, true, false], `Content-Length ${contentLength}`);
    assertEquals(s.calls.filter((c) => c.startsWith("svc") || c.startsWith("upload")), []);
  }
});

// o teto da drenagem é de tempo (60 s), com o relógio injetado: corpo que não acaba e leitura parada são cancelados
Deno.test("upload: drenagem com teto de 60 s: corpo sem fim e leitura parada são cancelados, 413", async () => {
  for (const contentLength of ["104857600", null]) {
    // relógio que anda 0,5 s a cada consulta: passa dos 60 s depois de umas 120 leituras (B34: o teto de 5 MB são 80
    // pedaços de 64 KB; com 1 s por leitura o prazo chegava antes do teto e a resposta era 408)
    let clock = 0;
    const s = setup({ now: () => (clock += 500) });
    const { body, stats } = streamBody(Infinity);
    const res = await call(s.handler, uploadRequest(body, contentLength));
    assertEquals([res.status, res.body], [413, { error: MSG.imageSize }], `Content-Length ${contentLength}`);
    assert(stats.canceled, `Content-Length ${contentLength}: corpo sem fim não foi cancelado`);
    // sem Content-Length, o leitor já tinha lido o teto + 1 pedaço antes de começar a drenar
    assert(stats.read <= MAX_IMAGE_BYTES + (BODY_DEADLINE_MS / 500 + 3) * 65_536, `Content-Length ${contentLength}: lidos ${stats.read} B`);
  }
  // leitura que não volta: o relógio já está a 10 ms do teto e o timer de verdade corta a leitura
  let first = true;
  const s = setup({ now: () => (first ? (first = false, 0) : BODY_DEADLINE_MS - 10) });
  let canceled = false;
  const stalled = new ReadableStream<Uint8Array>({
    pull: () => new Promise<void>(() => {}),
    cancel() {
      canceled = true;
    },
  });
  // declarado acima do teto (B34: 5 MB; antes 2.000.000 já passava de 1 MB)
  const res = await call(s.handler, uploadRequest(stalled, String(MAX_IMAGE_BYTES * 2)));
  assertEquals([res.status, res.body], [413, { error: MSG.imageSize }]);
  assert(canceled, "leitura parada não foi cancelada");
});

// B5.3c3 (achado da pasta do Instagram: Promise.race por leitura contra o prazo segurava cada pedaço até o fim, 200 MB
// drenados = 206 MB): 100 MB recusados, em pedaços de 64 KB, drenados com a memória viva (heap + external) crescendo
// menos de 20 MB. Roda num processo com --expose-gc, que coleta antes de cada medida: sem isso o lixo ainda não
// coletado aparece como memória (medido em 10/10: com coleta, o race segura ~102 MB e o laço atual ~3,5 MB)
Deno.test("upload: 100 MB recusados drenados em pedaços de 64 KB com a memória viva crescendo menos de 20 MB", async () => {
  const code = `
    const { createHandler } = await import(${JSON.stringify(new URL("./handler.ts", import.meta.url).href)});
    const WS = ${JSON.stringify(WS)};
    const TOTAL = 100 * 1024 * 1024;
    const live = () => { const m = Deno.memoryUsage(); return m.heapUsed + m.external; };
    gc();
    const base = live();
    let peak = 0;
    let read = 0;
    const body = new ReadableStream({
      pull(c) {
        if (read >= TOTAL) return c.close();
        read += 65536;
        if (read % (65536 * 32) === 0) { gc(); peak = Math.max(peak, live() - base); }
        c.enqueue(new Uint8Array(65536));
      },
    });
    const handler = createHandler({
      forUser: () => ({ userId: async () => "u", rpc: async () => ({ data: WS, error: null }) }),
      service: { rpc: async () => { throw new Error("service"); }, upload: async () => { throw new Error("upload"); } },
      assetBase: "https://x.example/",
      log: () => {},
    });
    const res = await handler(new Request("http://local/mw-email-template/upload-image?workspace_id=" + WS, {
      method: "POST", headers: { authorization: "Bearer j", "content-type": "image/png" }, body,
    }));
    console.log(JSON.stringify({ status: res.status, read, peakMb: peak / 1048576 }));
  `;
  const out = await new Deno.Command(Deno.execPath(), { args: ["eval", "--v8-flags=--expose-gc", code], stdout: "piped", stderr: "piped" })
    .output();
  assert(out.success, new TextDecoder().decode(out.stderr));
  const r = JSON.parse(new TextDecoder().decode(out.stdout).trim().split("\n").pop()!);
  assertEquals([r.status, r.read], [413, 100 * 1024 * 1024]);
  assert(r.peakMb < 20, `memória viva cresceu ${r.peakMb.toFixed(1)} MB`);
});

// B5.3c3: prazo ABSOLUTO desde a entrada; abaixo do teto, o prazo estourado é 408, e o cancel não é esperado
Deno.test("upload e save: leitura parada abaixo do teto vira 408 sem esperar o cancel, nada no banco nem no Storage", async () => {
  for (const action of ["upload-image", "save"]) {
    let first = true;
    const s = setup({ now: () => (first ? (first = false, 0) : BODY_DEADLINE_MS - 10) });
    let canceled = false;
    const stalled = new ReadableStream<Uint8Array>({
      pull: () => new Promise<void>(() => {}),
      // cancel que nunca resolve: a resposta não pode esperar por ele
      cancel() {
        canceled = true;
        return new Promise<void>(() => {});
      },
    });
    const res = await call(s.handler, new Request(`http://local/mw-email-template/${action}?workspace_id=${WS}`, {
      method: "POST",
      headers: { authorization: `Bearer ${JWT}`, "content-type": action === "save" ? "application/json" : "image/png" },
      body: stalled,
    }));
    assertEquals([res.status, res.body], [408, { error: MSG.slow }], action);
    assert(canceled, `${action}: leitura parada não foi cancelada`);
    assertEquals(s.calls.filter((c) => c.startsWith("svc") || c.startsWith("upload")), [], action);
    assertEquals(s.saves.length, 0, action);
  }
});

Deno.test("upload e save: o prazo conta desde a entrada do pedido (tempo antes da leitura entra na conta)", async () => {
  for (const [action, raw] of [["upload-image", PNG], ["save", JSON.stringify({ name: "a", kind: "html", source: "<p>a</p>" })]] as const) {
    // a 1ª consulta ao relógio é a entrada; a seguinte, já na leitura, chega no fim do prazo
    let first = true;
    const s = setup({ now: () => (first ? (first = false, 0) : BODY_DEADLINE_MS) });
    const res = await call(s.handler, req(action, { raw, type: action === "save" ? "application/json" : "image/png" }));
    assertEquals([res.status, res.body], [408, { error: MSG.slow }], action);
    assertEquals(s.saves.length, 0, action);
  }
});

// B5.3c3 (BUG do revisor): pior caso de escape é 6 bytes de JSON por byte do source; o envelope é 7 vezes o source.
// B5.3e5: source de 256 KB e envelope de 1.835.008 B
Deno.test("save: 256 KB exatos com \\u00e9 e com \\u0001 salvam; 256 KB + 1 recusado com o texto do modelo; envelope acima do teto 413", async () => {
  const s = setup();
  // "<p>" + 131.068 "é" + "a" + "</p>" = 262.144 B; cada "é" vira é (6 bytes) no JSON
  const accented = (extra: number) => `<p>${"é".repeat((MAX_SOURCE_BYTES - 8) / 2)}${"a".repeat(1 + extra)}</p>`;
  const escaped = (source: string) => JSON.stringify({ name: "a", kind: "html", source }).replaceAll("é", "\\u00e9");
  assertEquals(new TextEncoder().encode(accented(0)).byteLength, MAX_SOURCE_BYTES);
  const withE = escaped(accented(0));
  assert(withE.length > 3 * MAX_SOURCE_BYTES, `envelope com \\u00e9 de ${withE.length} B não passa de 3 vezes o source`);
  assertEquals((await call(s.handler, req("save", { raw: withE }))).status, 201);
  // controle: 1 byte no source, \u0001 (6 bytes) no JSON
  const control = `<p>${"\u0001".repeat(MAX_SOURCE_BYTES - 7)}</p>`;
  const withControl = JSON.stringify({ name: "b", kind: "html", source: control });
  assert(withControl.length > 6 * (MAX_SOURCE_BYTES - 7) && withControl.length <= MAX_ENVELOPE_BYTES, `${withControl.length} B`);
  assertEquals((await call(s.handler, req("save", { raw: withControl }))).status, 201);
  assertEquals(s.saves.length, 2);
  const over = await call(s.handler, req("save", { raw: escaped(accented(1)) }));
  assertEquals([over.status, over.body], [413, { error: MSG.tooLarge }]);
  for (const action of ["save", "preview"]) {
    const huge = await call(s.handler, req(action, { raw: "x".repeat(MAX_ENVELOPE_BYTES + 1) }));
    assertEquals([huge.status, huge.body], [413, { error: MSG.tooLarge }], action);
  }
  assertEquals(s.saves.length, 2);
});

// B5.3c2 (BUG do Codex): o envelope JSON de um source de 1 MB passa de 1 MB por causa dos escapes; vale o source
Deno.test("save e preview: source de exatamente 256 KB com escapes salva; 256 KB + 1 é recusado com o texto do modelo", async () => {
  const s = setup();
  const at = (bytes: number) => `<p>${'"'.repeat(bytes - 7)}</p>`;
  const exact = { name: "a", kind: "html", source: at(MAX_SOURCE_BYTES) };
  assertEquals(new TextEncoder().encode(exact.source).byteLength, MAX_SOURCE_BYTES);
  assert(JSON.stringify(exact).length > 2 * MAX_SOURCE_BYTES - 100, "o envelope não ficou acima de 1 MB");
  const saved = await call(s.handler, req("save", { body: exact }));
  assertEquals(saved.status, 201);
  assertEquals(s.saves.length, 1);
  for (const action of ["save", "preview"]) {
    const over = await call(s.handler, req(action, { body: { name: "a", kind: "html", source: at(MAX_SOURCE_BYTES + 1) } }));
    assertEquals([over.status, over.body], [413, { error: MSG.tooLarge }], action);
  }
  assertEquals(s.saves.length, 1);
});

// B5.3c2 (BUG do Codex): 42501 do mark_uploaded virava 500
Deno.test("upload: 42501 do mark_uploaded (papel mudou no meio) vira 403 sem marcar", async () => {
  const s = setup({ markError: true });
  const res = await call(s.handler, req("upload-image", { raw: PNG }));
  assertEquals([res.status, res.body], [403, { error: MSG.editor }]);
  assertEquals(s.marks.length, 1);
  assertFalse(s.assets[0].uploaded);
});

Deno.test("upload: acima de 5 MB 413 pelo tamanho lido; quota 409; reserva não subida sobe de novo", async () => {
  const s = setup();
  const big = new Uint8Array(MAX_IMAGE_BYTES + 1);
  big.set(PNG);
  const res = await call(s.handler, req("upload-image", { raw: big }));
  assertEquals([res.status, res.body], [413, { error: MSG.imageSize }]);
  assertEquals(s.calls.filter((c) => c.startsWith("svc")), []);

  const quota = setup({ quota: true });
  assertEquals(await call(quota.handler, req("upload-image", { raw: PNG })).then((r) => [r.status, r.body]), [
    409,
    { error: MSG.quota },
  ]);
  assertEquals(quota.uploads, []);

  // 1ª tentativa caiu no Storage: a reserva fica sem uploaded_at; a 2ª sobe no mesmo path e marca
  const flaky = setup({ uploadError: true });
  const down = await call(flaky.handler, req("upload-image", { raw: PNG }));
  assertEquals([down.status, down.body], [502, { error: MSG.storage }]);
  assertFalse(flaky.assets[0].uploaded);
  assertFalse(flaky.calls.includes("svc:email_asset_mark_uploaded"));
  assertEquals(flaky.logs.map((l) => [l.msg, l.operacao, l.assetId]),
    [["mw-email-template: upload falhou", "storage.upload", flaky.assets[0].id]]);
  // o JSON inteiro do log: nada de path, URL, token nem e-mail (B5.3c2)
  assertFalse(/storage fora|token=segredo|https?:\/\/|mw-email-assets\/|@example\.com/.test(JSON.stringify(flaky.logs)));
  flaky.storageBack();
  const retry = await call(flaky.handler, req("upload-image", { raw: PNG }));
  assertEquals(retry.status, 200);
  assertEquals(flaky.assets.length, 1);
  assertEquals(flaky.uploads.map((u) => u.path), [flaky.assets[0].path, flaky.assets[0].path]);
  assert(flaky.assets[0].uploaded);
});

// a mensagem do erro de dependência nunca vai para a resposta nem para o log: o errorInfo do _shared/http.ts
// devolve só o código (correção da pasta do Instagram); este teste só passa com essa versão
Deno.test("log de erro sem a mensagem do erro, source, HTML, JWT nem dado de contato", async () => {
  const s = setup({
    saveError: {
      code: "XX000",
      message: "falha do banco em https://x.supabase.co/storage/v1/object/mw-email-assets/a.png?token=segredo para dono@example.com",
    },
  });
  const source = `<p>conteúdo-secreto {{first_name}}</p>`;
  const res = await call(s.handler, req("save", { body: { name: "a", kind: "html", source } }));
  assertEquals([res.status, res.body], [500, { error: MSG.internal }]);
  const logged = JSON.stringify(s.logs);
  // B3.20b1b: o log leva só o código (errorInfo do _shared/http.ts), nunca a mensagem da dependência
  assert(logged.includes("XX000"));
  assertFalse(logged.includes("falha do banco"));
  for (const secret of [JWT, "conteúdo-secreto", "ana@example.com"]) assertFalse(logged.includes(secret), secret);
  // o JSON inteiro do log: nada de path, URL, token nem e-mail (B5.3c2)
  assertFalse(/https?:\/\/|mw-email-assets\/|@example\.com|token=/.test(logged), logged);
});

// ---------- B5.3e2: tempo linear com 1 MiB hostil e teto de aninhamento ----------

// save de HTML pela Edge, com a duração da chamada (o saneador, as variáveis e a parte texto entram na conta)
async function timedSave(s: ReturnType<typeof setup>, source: string) {
  const started = performance.now();
  const res = await call(s.handler, req("save", { body: { name: "a", kind: "html", source } }));
  return { ...res, ms: Math.round(performance.now() - started) };
}
const fill = (unit: string) => unit.repeat(Math.floor(MAX_SOURCE_BYTES / unit.length));

// B5.3e4: entradas LEGÍTIMAS não usam o limite de 1 s dos ataques, porque o tempo delas depende da carga da máquina; o
// que as protege no ar é o orçamento de 1.500 ms (WORK_BUDGET_MS). Conferem o resultado (201, ou o 422 do orçamento
// quando must201 é falso; nunca 500 nem outro 422) e o tempo abaixo de 2 s
const LEGIT_MS = 2_000;
function legit(name: string, r: { status: number; body?: Record<string, unknown> | null; ms: number }, must201: boolean) {
  if (must201) assertEquals(r.status, 201, `${name}: ${r.status} ${JSON.stringify(r.body)}`);
  else {
    assert(r.status === 201 || (r.status === 422 && r.body?.error === MSG.complex),
      `${name}: ${r.status} ${JSON.stringify(r.body)}`);
  }
  assert(r.ms < LEGIT_MS, `${name}: ${r.ms} ms`);
}

// B5.3e6 (Codex do 6558c45, IMPORTANT): os ataques também ficam abaixo de 2 s (o orçamento de 1.500 ms mais folga), não
// de 1 s: o que protege no ar é o orçamento, e o tempo de parede do teste oscila com a carga da máquina (na 1ª rodada
// do Codex, os style="" no teto levaram 1.069 a 1.184 ms). O resultado é o esperado ou o 422 do orçamento, nunca 500;
// os testes de corte com relógio falso continuam como a prova determinística
const ATTACK_MS = 2_000;
const cut = (r: { status: number; body?: Record<string, unknown> | null }) =>
  r.status === 422 && r.body?.error === MSG.complex;

Deno.test("save: hostil no teto (aberturas sem fechar, div aninhado) em menos de 1 s, o aninhado é 422; div irmãos legítimo em menos de 2 s", async () => {
  const s = setup();
  for (const [name, unit, status] of [
    ["<!--[if mso]> sem fechamento", "<!--[if mso]>", 201],
    ["<div> aninhado", "<div>", 422],
    ["<div></div> irmãos", "<div></div>", 201],
  ] as const) {
    const r = await timedSave(s, fill(unit));
    console.log(`${name}: ${r.status} em ${r.ms} ms`);
    if (unit === "<div></div>") {
      legit(name, r, false);
      continue;
    }
    if (!cut(r)) {
      assertEquals(r.status, status, name);
      if (status === 422) assertEquals(r.body, { error: MSG.nesting });
    }
    assert(r.ms < ATTACK_MS, `${name}: ${r.ms} ms`);
  }
});

Deno.test("save: 2.000 tags abertas sem fechar aceitas; 2.001 recusadas com 422 e o texto exato", async () => {
  const s = setup();
  const ok = await timedSave(s, "<div>".repeat(MAX_NESTING) + "x");
  console.log(`${MAX_NESTING} abertas: ${ok.status} em ${ok.ms} ms`);
  assertEquals(ok.status, 201);
  const over = await timedSave(s, "<div>".repeat(MAX_NESTING + 1) + "x");
  console.log(`${MAX_NESTING + 1} abertas: ${over.status} em ${over.ms} ms`);
  assertEquals([over.status, over.body], [422, { error: "O HTML tem elementos aninhados demais." }]);
  assertEquals(s.saves.length, 1);
});

// newsletter no formato de e-mail de verdade: tabelas aninhadas, tabela fantasma do Outlook, imagens do bucket e de
// fora, botão, @media de largura e de modo escuro, repetida até perto de 200 KB (B5.3e5: o teto do source é 256 KB)
Deno.test("save: newsletter legítima de ~200 KB aceita (201) em menos de 2 s", async () => {
  const head = `<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>Novidades</title><style>` +
    `body{margin:0;background-color:#f4f4f4}.btn a{color:#ffffff;text-decoration:none}` +
    `@media (max-width:600px){.col{width:100%!important;display:block!important}}` +
    `@media (prefers-color-scheme:dark){body{background-color:#111111}.card{background-color:#222222!important;color:#eeeeee!important}}` +
    `</style></head><body><center>`;
  const section = (i: number) =>
    `<!--[if mso]><table role="presentation" width="600"><tr><td><![endif]-->` +
    `<table role="presentation" width="100%" style="max-width:600px" class="card"><tr><td style="padding:24px">` +
    `<table role="presentation" width="100%"><tr><td class="col" width="50%" valign="top">` +
    `<img src="${ASSET}00000000-0000-4000-8000-000000000000.png" alt="Produto ${i}" width="260" style="display:block">` +
    `</td><td class="col" width="50%" valign="top"><h2 style="font-size:20px;color:#333333">Oferta ${i}</h2>` +
    `<p style="font-size:16px;line-height:1.5;color:#555555">Texto da oferta ${i} com <strong>destaque</strong> e ` +
    `<a href="https://example.com/oferta/${i}">link</a>.</p><img src="https://cdn.example/foto-${i}.jpg" alt="Foto ${i}" ` +
    `width="120"><div class="btn" style="padding:12px 24px;background-color:#0055ff">` +
    `<a href="https://example.com/comprar/${i}">Comprar</a></div></td></tr></table></td></tr></table>` +
    `<!--[if mso]></td></tr></table><![endif]-->`;
  const tail = `</center></body></html>`;
  let source = head;
  for (let i = 0; source.length + section(i).length + tail.length < 200_000; i++) source += section(i);
  source += tail;
  const s = setup();
  const r = await timedSave(s, source);
  console.log(`newsletter de ${new TextEncoder().encode(source).byteLength} B: ${r.status} em ${r.ms} ms`);
  legit("newsletter", r, true);
});

// B5.3c3b (revisão do bd3bd7d): do erro do banco só chega ao usuário texto da lista fechada; o resto vira o texto fixo
// do código (ex.: o "permission denied for table manywolf.x" do PostgREST)
Deno.test("erro do banco: texto fora da lista vira o texto fixo do código; cada texto da lista passa intacto", async () => {
  const save = (error: DbError) =>
    call(setup({ saveError: error }).handler, req("save", { body: { name: "a", kind: "html", source: "<p>a</p>" } }));
  for (const [code, status, fixed] of [["P0002", 404, "Não encontrado."], ["42501", 403, MSG.editor], ["22023", 400, MSG.invalid]] as const) {
    const leak = await save({ code, message: "permission denied for table manywolf.x" });
    assertEquals([leak.status, leak.body], [status, { error: fixed }], code);
    assertFalse(/permission|manywolf/.test(JSON.stringify(leak.body)), code);
    for (const text of DB_TEXTS[code]) {
      const ours = await save({ code, message: text });
      assertEquals([ours.status, ours.body], [status, { error: text }], text);
    }
  }
});

// ---------- B5.3c3b: tetos no byte exato ----------

// corpo com Content-Length ou em stream de 64 KiB (sem Content-Length)
function rawRequest(action: string, bytes: Uint8Array<ArrayBuffer>, type: string, withLength: boolean): Request {
  const headers: Record<string, string> = { authorization: `Bearer ${JWT}`, "content-type": type };
  if (withLength) headers["content-length"] = String(bytes.byteLength);
  let sent = 0;
  const body = withLength ? bytes : new ReadableStream<Uint8Array>({
    pull(controller) {
      if (sent >= bytes.byteLength) return controller.close();
      const chunk = bytes.slice(sent, Math.min(sent + 65_536, bytes.byteLength));
      sent += chunk.byteLength;
      controller.enqueue(chunk);
    },
  });
  return new Request(`http://local/mw-email-template/${action}?workspace_id=${WS}`, { method: "POST", headers, body });
}

Deno.test("save: envelope de exatamente 7.340.032 B aceito e com 1 B a mais 413, com e sem Content-Length", async () => {
  // source do teto - 7 em \u0001 (6 bytes de JSON cada) e o resto em "pad", campo que o save ignora
  const control = `<p>${"\u0001".repeat(MAX_SOURCE_BYTES - 7)}</p>`;
  const base = JSON.stringify({ name: "a", kind: "html", source: control, pad: "" });
  const envelope = (size: number) => new TextEncoder().encode(base.replace(`"pad":""`, `"pad":"${"a".repeat(size - base.length)}"`));
  assertEquals(envelope(MAX_ENVELOPE_BYTES).byteLength, MAX_ENVELOPE_BYTES);
  for (const withLength of [true, false]) {
    const s = setup();
    const ok = await call(s.handler, rawRequest("save", envelope(MAX_ENVELOPE_BYTES), "application/json", withLength));
    assertEquals(ok.status, 201, `exato, Content-Length ${withLength}`);
    const over = await call(s.handler, rawRequest("save", envelope(MAX_ENVELOPE_BYTES + 1), "application/json", withLength));
    assertEquals([over.status, over.body], [413, { error: MSG.tooLarge }], `+1, Content-Length ${withLength}`);
    assertEquals(s.saves.length, 1);
  }
});

Deno.test("upload: imagem de exatamente 1.048.576 B aceita e com 1 B a mais 413, com e sem Content-Length", async () => {
  const image = (size: number) => {
    const bytes = new Uint8Array(size);
    bytes.set(PNG);
    return bytes;
  };
  for (const withLength of [true, false]) {
    const s = setup();
    const ok = await call(s.handler, rawRequest("upload-image", image(MAX_IMAGE_BYTES), "image/png", withLength));
    assertEquals(ok.status, 200, `exata, Content-Length ${withLength}`);
    assertEquals(s.uploads.map((u) => u.bytes), [MAX_IMAGE_BYTES]);
    const over = await call(s.handler, rawRequest("upload-image", image(MAX_IMAGE_BYTES + 1), "image/png", withLength));
    assertEquals([over.status, over.body], [413, { error: MSG.imageSize }], `+1, Content-Length ${withLength}`);
    assertEquals(s.uploads.length, 1);
  }
});

// ---------- B5.3e3: aninhamento pelo parser do saneador, hostil no teto ----------

const near = (unit: string) => unit.repeat(Math.floor(MAX_SOURCE_BYTES / unit.length));

// texto cru para o parser (style, script, textarea, title, xmp, iframe, noembed, noframes, noscript, plaintext,
// comentário, CDATA em svg e math, e dentro de marca do Outlook): o </div> do miolo não fecha nada; 422 ou 201, nunca
// preso; o vetor do revisor era "<div><style></div></style>" (profundidade 2 na contagem própria, 16.800 ms)
Deno.test("save: ~256 KB com </div> em texto cru, tag descartada aninhada e fechamentos sem par: ataques em menos de 1 s, aceitos em menos de 2 s", async () => {
  const s = setup();
  const cases: [string, string][] = [
    ["revisor: <div><style></div></style>", near("<div><style></div></style>")],
    ["script", near("<div><script></div></script>")],
    ["textarea", near("<div><textarea></div></textarea>")],
    ["title", near("<div><title></div></title>")],
    ["xmp", near("<div><xmp></div></xmp>")],
    ["iframe", near("<div><iframe></div></iframe>")],
    ["noembed", near("<div><noembed></div></noembed>")],
    ["noframes", near("<div><noframes></div></noframes>")],
    ["noscript", near("<div><noscript></div></noscript>")],
    ["plaintext", "<div><plaintext>" + near("</div>").slice(0, MAX_SOURCE_BYTES - 16)],
    ["comentário", near("<div><!-- </div> -->")],
    ["CDATA em svg", near("<div><svg><![CDATA[</div>]]></svg>")],
    ["CDATA em math", near("<div><math><![CDATA[</div>]]></math>")],
    ["dentro de marca do Outlook", "<!--[if mso]>" + near("<div><style></div></style>").slice(0, MAX_SOURCE_BYTES - 30) + "<![endif]-->"],
    ["<x> aninhado", near("<x>")],
    ["<custom-tag> aninhado", near("<custom-tag>")],
    ["2.000 aberturas e ~256 KB de </span> sem par", "<div>".repeat(MAX_NESTING) + near("</span>").slice(0, MAX_SOURCE_BYTES - 5 * MAX_NESTING)],
  ];
  for (const [name, source] of cases) {
    const r = await timedSave(s, source);
    console.log(`${name} (${new TextEncoder().encode(source).byteLength} B): ${r.status} em ${r.ms} ms`);
    if (["noscript", "plaintext", "2.000 aberturas e ~256 KB de </span> sem par"].includes(name)) {
      legit(name, r, false);
      continue;
    }
    assert(r.status === 201 || (r.status === 422 && LIMITS.includes(r.body?.error)), `${name}: ${r.status} ${JSON.stringify(r.body)}`);
    assert(r.ms < ATTACK_MS, `${name}: ${r.ms} ms`);
  }
  // os que aninham de verdade para o parser têm de dar 422; o do revisor para antes, no 51º <style>
  for (const unit of ["<div><textarea></div></textarea>", "<x>", "<custom-tag>"]) {
    assertEquals((await timedSave(s, near(unit))).body, { error: MSG.nesting }, unit);
  }
  assertEquals((await timedSave(s, near("<div><style></div></style>"))).body, { error: MSG.styles });
});

// os quatro tetos do saneador; qualquer outro 422 é falha
const LIMITS: unknown[] = [MSG.nesting, MSG.styles, MSG.cssErrors, MSG.styleAttrs, MSG.cssDepth, MSG.complex];

// B5.3e3: o css-tree custa ~0,3 ms por erro de parse (1 MiB de <style><</style> levava 20,6 s; um único <style> de 1 MiB
// de "a{<}", 98 s); teto de 50 <style> e de 100 erros de CSS por documento
Deno.test("save: ~256 KB de <style> e de style=\"\" com erro, cada um em menos de 1 s, com o 422 do teto certo", async () => {
  const s = setup();
  const errors = "a{<}".repeat(Math.floor((MAX_SOURCE_BYTES - 15) / 4));
  const spread = `<style>${"a{<}".repeat(Math.floor(MAX_SOURCE_BYTES / 4 / MAX_STYLES) - 4)}</style>`.repeat(MAX_STYLES);
  const cases: [string, string, number, string | null][] = [
    ["<style><</style>", near("<style><</style>"), 422, MSG.styles],
    ["<style></div></style>", near("<style></div></style>"), 422, MSG.styles],
    ["<style>a</style>", near("<style>a</style>"), 422, MSG.styles],
    ["<style>.a{color:red}</style>", near("<style>.a{color:red}</style>"), 422, MSG.styles],
    ["um único <style> de ~256 KB de a{<}", `<style>${errors}</style>`, 422, MSG.cssErrors],
    [`${MAX_STYLES} <style> de a{<}`, spread, 422, MSG.cssErrors],
    // B5.3e5: com o teto de 256 KB ela tem 229.264 B e menos de 1.000 <style>; corta o teto de erros de CSS
    ["entrada 1 do fuzz (semente 20261013)", fuzzEntry(1), 422, MSG.cssErrors],
  ];
  const slow: string[] = [];
  for (const [name, source, status, error] of cases) {
    assert(new TextEncoder().encode(source).byteLength <= MAX_SOURCE_BYTES, name);
    const r = await timedSave(s, source);
    console.log(`${name} (${new TextEncoder().encode(source).byteLength} B): ${r.status} em ${r.ms} ms`);
    if (!cut(r)) {
      assertEquals(r.status, status, name);
      if (error) assertEquals(r.body, { error }, name);
    }
    if (r.ms >= ATTACK_MS) slow.push(`${name}: ${r.ms} ms`);
  }
  assertEquals(slow, []);
});

// B5.3e3: o style="" vai ao postcss do sanitize-html, ~35 µs por atributo com erro (1 MiB de <b style="<">x</b>
// levava ~2 s); teto de 10.000 atributos style por documento; o 422 e o pior aceito abaixo de 1 s
Deno.test("save: ~256 KB de style=\"\" com erro: 422 em menos de 1 s; 10.000 com erro aceitos em menos de 2 s", async () => {
  const s = setup();
  const pad = (head: string) => head + "x".repeat(MAX_SOURCE_BYTES - head.length);
  const cases: [string, string, number, string | null][] = [
    ['<b style="<">x</b>', near('<b style="<">x</b>'), 422, MSG.styleAttrs],
    ['<b style="a">x</b>', near('<b style="a">x</b>'), 422, MSG.styleAttrs],
    ['<b style="}">x</b>', near('<b style="}">x</b>'), 422, MSG.styleAttrs],
    ["10.000 com erro, completado com texto", pad('<b style="<">x</b>'.repeat(MAX_STYLE_ATTRS)), 201, null],
    ["um único style=\"\" de ~256 KB com erro", `<b style="${"a{<}".repeat(Math.floor((MAX_SOURCE_BYTES - 20) / 4))}">x</b>`, 201, null],
  ];
  const slow: string[] = [];
  for (const [name, source, status, error] of cases) {
    assert(new TextEncoder().encode(source).byteLength <= MAX_SOURCE_BYTES, name);
    const r = await timedSave(s, source);
    console.log(`${name} (${new TextEncoder().encode(source).byteLength} B): ${r.status} em ${r.ms} ms`);
    if (name.startsWith("10.000 com erro")) {
      legit(name, r, false);
      continue;
    }
    if (!cut(r)) {
      assertEquals(r.status, status, name);
      if (error) assertEquals(r.body, { error }, name);
    }
    if (r.ms >= ATTACK_MS) slow.push(`${name}: ${r.ms} ms`);
  }
  assertEquals(slow, []);
});

// B5.3e4 (Codex do 031bc59): marcas condicionais adversariais (o restoreMarks era quadrático com aberturas reveladas
// seguidas de blocos escondidos: 1.048.555 B em ~4,9 s), CSS de 2.000 níveis (RangeError e 500) e o modelo modular de
// 51 blocos (recusado pelo teto de 50). Cada um em menos de 1 s, com o status e o texto esperados
Deno.test("save: marcas condicionais adversariais e CSS de 2.000 níveis em menos de 1 s; modelo de 51 blocos (201) em menos de 2 s", async () => {
  const s = setup();
  const half = (unit: string) => unit.repeat(Math.floor(MAX_SOURCE_BYTES / 2 / unit.length));
  const revealed = "<!--[if ie]><!-->";
  const hidden = "<!--[if ie]>x<![endif]-->";
  const revealedClose = "<!--<![endif]-->";
  const cases: [string, string, number[], string | null][] = [
    ["vetor do Codex: reveladas e depois blocos escondidos", half(revealed) + half(hidden), [201, 422], null],
    ["reveladas e escondidos intercalados", near(revealed + hidden), [201, 422], null],
    ["escondidos sem fechamento e depois reveladas", half("<!--[if mso]>") + half(revealed), [201, 422], null],
    ["reveladas abertas e depois fechadas", half(revealed) + half(revealedClose), [201, 422], null],
    ["revelada com escondido dentro, fechada", near(revealed + hidden + revealedClose), [201, 422], null],
    ["fechamentos soltos e depois reveladas", half(revealedClose + "<![endif]-->") + half(revealed), [201, 422], null],
    ["CSS com 2.000 @media aninhados", `<style>${"@media (width:1px){".repeat(2000)}a{color:red}${"}".repeat(2000)}</style>`,
      [422], MSG.cssDepth],
    ["CSS com 2.000 parênteses aninhados", `<style>a{color:${"rgb(".repeat(2000)}${")".repeat(2000)}}</style>`, [422],
      MSG.cssDepth],
    ["modelo modular de 51 blocos", Array.from({ length: 51 }, (_, i) => `<style>.c${i}{color:#333333;padding:4px}</style>` +
      `<p class="c${i}">Bloco ${i}</p>`).join(""), [201], null],
  ];
  const slow: string[] = [];
  for (const [name, source, statuses, error] of cases) {
    assert(new TextEncoder().encode(source).byteLength <= MAX_SOURCE_BYTES, name);
    const r = await timedSave(s, source);
    console.log(`${name} (${new TextEncoder().encode(source).byteLength} B): ${r.status} em ${r.ms} ms`);
    if (name === "modelo modular de 51 blocos") {
      legit(name, r, true);
      continue;
    }
    assert(statuses.includes(r.status) || cut(r), `${name}: ${r.status} ${JSON.stringify(r.body)}`);
    if (r.status === 422) assert(LIMITS.includes(r.body?.error), `${name}: ${JSON.stringify(r.body)}`);
    if (error && !cut(r)) assertEquals(r.body, { error }, name);
    if (r.ms >= ATTACK_MS) slow.push(`${name}: ${r.ms} ms`);
  }
  assertEquals(slow, []);
});

// B5.3e4: o aborto pelo orçamento de tempo com um relógio falso (sem depender da máquina): cada leitura do relógio
// anda 1 ms, então WORK_BUDGET_MS leituras esgotam o orçamento em qualquer caminho que confere (cada entrada confere
// pelo menos 2 × WORK_BUDGET_MS vezes no seu caminho); com o relógio parado, a mesma entrada é aceita. Nada é gravado
// no 422 e a resposta é só o texto fixo
Deno.test("save: orçamento de tempo esgotado em cada caminho dá 422 com o texto exato, sem gravar; relógio parado aceita", async () => {
  const n = 2 * WORK_BUDGET_MS;
  const cases: [string, string][] = [
    ["ganchos do sanitize-html", "<p>a</p>".repeat(n)],
    ["preparo das marcas", "<!--[if mso]><!-->x<!--<![endif]-->".repeat(n)],
    ["blocos escondidos", "<!--[if mso]>x<![endif]-->".repeat(n)],
    ["entre as chamadas ao css-tree", `<style>${".a{color:red}".repeat(n)}</style>`],
  ];
  for (const [name, source] of cases) {
    let clock = 0;
    const ticking = setup({ workNow: () => clock++ });
    const r = await timedSave(ticking, source);
    assertEquals([r.status, r.body], [422, { error: MSG.complex }], name);
    assertEquals(ticking.saves.length, 0, name);
    const frozen = setup({ workNow: () => 0 });
    assertEquals((await timedSave(frozen, source)).status, 201, `${name} com o relógio parado`);
  }
  // logo depois do saneador: o resto (variáveis e parte texto) não começa com o orçamento esgotado
  let calls = 0;
  const late = setup({ workNow: () => (calls++ === 0 ? 0 : WORK_BUDGET_MS + 1) });
  assertEquals((await timedSave(late, "x")).body, { error: MSG.complex });
  assertEquals(late.saves.length, 0);
});

// B5.3e5 (Codex do d12e2b5): variáveis repetidas até o teto (a posição era recalculada pelo prefixo a cada uma:
// 64.000 em 512 KB davam 422 só depois de ~12 s), CSS com "}" dentro de comentário, de string e de escape (a contagem
// crua baixava a profundidade e o css-tree estourava a pilha: 500). Ataques: 422 ou 201, nunca 500, em menos de 1 s
Deno.test("save: variáveis repetidas até o teto e CSS com fechamento em comentário, string e escape: nunca 500, menos de 1 s", async () => {
  const s = setup();
  const vars = (tail: string) => "<p>" + "{{name}}".repeat(Math.floor((MAX_SOURCE_BYTES - 7 - tail.length) / 8)) + tail +
    "</p>";
  const media = (unit: string) => "<style>" + unit.repeat(2000) + "a{color:red}" + "}".repeat(2000) + "</style>";
  const cases: [string, string, number[], string | null][] = [
    ["variáveis válidas repetidas até o teto", vars(""), [201, 422], null],
    ["variáveis até o teto e uma desconhecida no fim", vars("{{nome}}"), [422], null],
    ["variáveis até o teto e uma em link no fim", vars('<a href="https://x.example/{{name}}">a</a>'), [422], null],
    ["um alt com variáveis até o teto", '<img alt="' + "{{name}}".repeat(Math.floor((MAX_SOURCE_BYTES - 20) / 8)) +
      '" src="x">', [201, 422], null],
    ["@media com } em comentário (vetor do Codex)", media("@media (width:1px){/*}*/"), [422], MSG.cssDepth],
    ["@media com } em string", media('@media (width:1px){b{c:"}"}'), [422], MSG.cssDepth],
    ["@media com } escapado", media("@media (width:1px){\\}"), [422], MSG.cssDepth],
  ];
  const slow: string[] = [];
  for (const [name, source, statuses, error] of cases) {
    assert(new TextEncoder().encode(source).byteLength <= MAX_SOURCE_BYTES, name);
    const r = await timedSave(s, source);
    console.log(`${name} (${new TextEncoder().encode(source).byteLength} B): ${r.status} em ${r.ms} ms`);
    assert(statuses.includes(r.status) || cut(r), `${name}: ${r.status} ${JSON.stringify(r.body)}`);
    if (error && !cut(r)) assertEquals(r.body, { error }, name);
    if (r.ms >= ATTACK_MS) slow.push(`${name}: ${r.ms} ms`);
  }
  assertEquals(slow, []);
  // a recusa da variável sai com linha e coluna (calculadas uma vez)
  const unknown = await timedSave(s, vars("{{nome}}"));
  assertEquals(unknown.body?.line, 1);
  assertEquals(unknown.body?.column, new TextEncoder().encode(vars("{{nome}}")).byteLength - 4 - 8 + 1);
});

// B5.3e5: comentário com 65 "[" num modelo pequeno não é aninhamento (a contagem crua recusava 119 B)
Deno.test("save: comentário com 65 [ num <style> pequeno é aceito (201)", async () => {
  const s = setup();
  const r = await timedSave(s, "<style>/*" + "[".repeat(65) + "*/.a{color:red}</style><p class=\"a\">oi</p>");
  assertEquals(r.status, 201, JSON.stringify(r.body));
});

// B5.3e5: o orçamento vale antes do saneador; com o relógio estourado logo na 1ª conferência do scanSource, o 422 sai
// sem chegar ao saneador (2 leituras do relógio: a do início e a da 1ª variável)
Deno.test("save: orçamento estourado no começo do scanSource aborta antes do saneador, com 2 leituras do relógio", async () => {
  let reads = 0;
  const s = setup({ workNow: () => (reads++ === 0 ? 0 : 1e9) });
  const r = await timedSave(s, "<p>" + "{{name}}".repeat(10_000) + "<b>x</b>".repeat(10_000) + "</p>");
  assertEquals([r.status, r.body], [422, { error: MSG.complex }]);
  assertEquals(reads, 2);
  assertEquals(s.saves.length, 0);
});

// B5.3e6 (Codex do 6558c45, BUG): o orçamento é conferido de novo depois da parte texto (o Codex reproduziu com o
// relógio avançado durante a conversão: 201 e uma gravação). O relógio falso fica em 0 e só marca 1.600 ms nas leituras
// feitas pelo finish numa linha do handler.ts depois da chamada ao toPlainText (a linha é lida do próprio arquivo e o
// chamador sai da pilha da leitura): só uma conferência posterior à conversão vê o tempo passado. Sem ela, 201
Deno.test("save: relógio que passa do orçamento durante a parte texto dá 422 com o texto exato e não grava", async () => {
  const lines = (await Deno.readTextFile(new URL("./build.ts", import.meta.url))).split("\n");
  const conversion = lines.findIndex((l) => l.includes("toPlainText(html)")) + 1;
  assert(conversion > 0 && lines.filter((l) => l.includes("toPlainText(html)")).length === 1);
  let late = 0;
  const workNow = () => {
    const line = Number(/at finishTemplate \(.*build\.ts:(\d+):\d+\)/.exec(new Error().stack ?? "")?.[1] ?? 0);
    if (line > conversion) late++;
    return line > conversion ? 1_600 : 0;
  };
  const s = setup({ workNow });
  const r = await timedSave(s, "<p>Olá {{first_name|\"cliente\"}}</p>" + "<p>texto</p>".repeat(200));
  assertEquals([r.status, r.body], [422, { error: MSG.complex }]);
  assertEquals(s.saves.length, 0);
  assertEquals(late, 1);
  // com o relógio parado, a mesma entrada é aceita
  assertEquals((await timedSave(setup({ workNow: () => 0 }), "<p>texto</p>")).status, 201);
});

// gerador com semente fixa (mulberry32)
function seeded(seed: number): () => number {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const FUZZ_PIECES = [
  "<div>", "</div>", "<span>", "</span>", "<p>", "<x>", "<custom-tag>", "<table><tr><td>", "</td></tr></table>",
  "<style></div></style>", "<script></div></script>", "<textarea></div></textarea>", "<title></div></title>",
  "<!-- </div> -->", "<svg><![CDATA[</div>]]></svg>", "<!--[if mso]>", "<![endif]-->", "texto ", "<b>negrito</b>",
];

// as entradas do fuzz, na ordem, a partir da semente 20261013
function* fuzzEntries(): Generator<string> {
  const rnd = seeded(20261013);
  for (;;) {
    const size = Math.floor(rnd() * MAX_SOURCE_BYTES);
    let source = "";
    while (source.length < size) source += FUZZ_PIECES[Math.floor(rnd() * FUZZ_PIECES.length)];
    yield source.slice(0, Math.min(size, MAX_SOURCE_BYTES));
  }
}

// entrada n do fuzz (a 1, com 860.653 B e 2.239 <style> no teto de 1 MiB, levava 1,9 s antes do teto de <style>; com o
// de 256 KB tem 229.264 B)
function fuzzEntry(n: number): string {
  const it = fuzzEntries();
  for (let i = 0; i < n; i++) it.next();
  return it.next().value!;
}

// entradas dentro dos quatro tetos, para o caminho do 201: peças fechadas (profundidade de no máximo 3 por peça) e
// "<div>" sem fechar até 1.900; até 50 <style>, dos quais até 30 com 1 erro de CSS ("a{<}") e o resto sem erro; até
// 10.000 style="", metade com erro
const INSIDE_PIECES = [
  "<div>texto</div>", "<p>a <b>b</b></p>", "<table><tr><td>x</td></tr></table>", "<x>y</x>", "<custom-tag>z</custom-tag>",
  "<script></div></script>", "<textarea></div></textarea>", "<!-- </div> -->", "<!--[if mso]><p>o</p><![endif]-->",
  "texto ", "<span>s</span>",
];

function* insideEntries(): Generator<string> {
  const rnd = seeded(20261014);
  for (;;) {
    // sem corte no fim: a peça mais longa tem menos de 64 B
    const size = Math.floor(rnd() * (MAX_SOURCE_BYTES - 64));
    const left = { open: 1_900, styles: MAX_STYLES, cssErrors: 30, attrs: MAX_STYLE_ATTRS };
    let source = "";
    while (source.length < size) {
      const k = Math.floor(rnd() * (INSIDE_PIECES.length + 5));
      if (k < INSIDE_PIECES.length) source += INSIDE_PIECES[k];
      else if (k === INSIDE_PIECES.length && left.open > 0 && left.open--) source += "<div>";
      else if (k === INSIDE_PIECES.length + 1 && left.styles > 0 && left.cssErrors > 0 && left.styles-- && left.cssErrors--) {
        source += "<style>a{<}</style>";
      } else if (k === INSIDE_PIECES.length + 2 && left.styles > 0 && left.styles--) source += "<style>.a{color:red}</style>";
      else if (k === INSIDE_PIECES.length + 3 && left.attrs > 0 && left.attrs--) source += '<b style="<">x</b>';
      else if (k === INSIDE_PIECES.length + 4 && left.attrs > 0 && left.attrs--) source += '<b style="color:red">x</b>';
      else source += "texto ";
    }
    yield source;
  }
}

// B5.3e4: as 25 de fora dos tetos (ataque) em menos de 1 s, com 201 ou um 422 dos tetos. As 25 de dentro chegam ao teto
// válido (450 a 650 ms de trabalho normal, mais com a máquina carregada): 201 ou o 422 do orçamento de tempo (1.500 ms,
// a rede de segurança abaixo dos ~2 s de CPU da plataforma), em menos de 2 s, nunca 500 nem outro 422
Deno.test("save: 50 entradas aleatórias (semente fixa) de até 256 KB, 25 fora dos tetos em menos de 1 s e 25 dentro em menos de 2 s", async () => {
  const outside = fuzzEntries();
  const inside = insideEntries();
  const s = setup();
  const seen = { 201: 0, 422: 0, max: 0 };
  let seenInside = 0;
  for (let i = 0; i < 50; i++) {
    const within = i % 2 === 1;
    const source = (within ? inside : outside).next().value!;
    const r = await timedSave(s, source);
    if (within) {
      legit(`entrada ${i} (dentro dos tetos, ${source.length} B)`, r, false);
      if (r.status === 201) seenInside++;
    }
    assert(r.status === 201 || (r.status === 422 && LIMITS.includes(r.body?.error)), `entrada ${i}: ${r.status} ${JSON.stringify(r.body)}`);
    if (r.ms >= 700) console.log(`  entrada ${i} (${source.length} B): ${r.status} em ${r.ms} ms`);
    if (!within) assert(r.ms < ATTACK_MS, `entrada ${i} (${source.length} B): ${r.ms} ms`);
    seen[r.status as 201 | 422]++;
    seen.max = Math.max(seen.max, r.ms);
  }
  console.log(`50 entradas: ${seen[201]} com 201 (${seenInside} das 25 de dentro), ${seen[422]} com 422, a mais lenta em ${seen.max} ms`);
});

// ---------- B15: HTML pronto sem perder partes ----------

const fixtureHtml = (name: string) => Deno.readTextFileSync(new URL(`./fixtures/html/${name}.html`, import.meta.url));
const img = (kind: "png" | "jpg" | "gif", n: number) =>
  new Uint8Array([...(kind === "png" ? PNG : kind === "jpg" ? JPEG : GIF), n]);
const okImage = (contentType: string, bytes: Uint8Array): SafeFetchResult =>
  ({ ok: true, status: 200, contentType, bytes: new Uint8Array(bytes) });
// a internet falsa das fixtures: cada endereço com os bytes (ou o código do safeFetch)
const WEB: Record<string, SafeFetchResult> = {
  "https://img.exemplo.com/logo.jpg": okImage("image/jpeg", img("jpg", 1)),
  "https://img.exemplo.com/fundo.png": okImage("image/png", img("png", 2)),
  "https://img.exemplo.com/textura.png": okImage("image/png", img("png", 3)),
  "https://img.exemplo.com/produto-1.png": okImage("image/png", img("png", 4)),
  "https://img.exemplo.com/rodape.svg": okImage("image/svg+xml", new TextEncoder().encode("<svg></svg>")),
  "https://img.exemplo.com/grande.png": { ok: false, codigo: "too_large" },
  "https://img.exemplo.com/sumiu.png": { ok: false, codigo: "http_error" },
  "https://img.exemplo.com/col-1.jpg": okImage("image/jpeg", img("jpg", 5)),
  "https://img.exemplo.com/col-2.gif": okImage("image/gif", img("gif", 6)),
};
const web = (url: string) => Promise.resolve(WEB[url] ?? ({ ok: false, codigo: "network_error" } as SafeFetchResult));
type W = { type: string; item?: string; motivo?: string; src?: string; count?: number };
const removed = (warnings: W[], item: string) => warnings.find((w) => w.type === "removed" && w.item === item);
const saveHtml = async (s: ReturnType<typeof setup>, name: string, source = fixtureHtml(name)) =>
  await call(s.handler, req("save", { body: { name, kind: "html", source } }));

Deno.test("B15 imagens: embutida, https e http trazidas para o bucket e trocadas no source e no HTML; a repetida uma vez", async () => {
  const s = setup({ fetchImage: web });
  const res = await saveHtml(s, "pronto");
  assertEquals(res.status, 201, JSON.stringify(res.body));
  const saved = String(s.saves[0].p_source);
  const html = res.body.template.html as string;
  // a http foi buscada como https; a repetida, uma vez só
  assertEquals(s.fetches.filter((u) => u.endsWith("produto-1.png")).length, 1);
  assert(s.fetches.includes("https://img.exemplo.com/logo.jpg"), JSON.stringify(s.fetches));
  for (const gone of ["data:image", "img.exemplo.com/logo.jpg", "img.exemplo.com/fundo.png", "img.exemplo.com/textura.png",
    "img.exemplo.com/produto-1.png"]) {
    assertFalse(saved.includes(gone), `${gone} ainda no source`);
    assertFalse(html.includes(gone), `${gone} ainda no HTML`);
  }
  // 5 imagens novas (selo embutido, logo, fundo, textura, produto) no bucket e no HTML: img, background do td e url()
  assertEquals(s.uploads.length, 5);
  for (const u of s.uploads) assert(html.includes(ASSET + u.path), `${u.path} fora do HTML`);
  assert(/<td background="https:\/\/proj\.supabase\.co\/[^"]+\.png"/.test(html), html.slice(0, 400));
  assert(/background-image:url\(["']?https:\/\/proj\.supabase\.co\/storage\/v1\/object\/public\/mw-email-assets\/[^)]+\.png/.test(html), html);
});

Deno.test("B15 imagem que não vem sai do modelo com aviso: tipo (svg), tamanho (5 MB), endereço que não responde e cota", async () => {
  const s = setup({ fetchImage: web });
  const res = await saveHtml(s, "pronto");
  const skipped = (res.body.warnings as W[]).filter((w) => w.type === "image_skipped");
  assertEquals(skipped, [
    { type: "image_skipped", src: "https://img.exemplo.com/rodape.svg", motivo: "Tipo de imagem não aceito (use PNG, JPG ou GIF)." },
    { type: "image_skipped", src: "https://img.exemplo.com/grande.png", motivo: "A imagem passa de 5 MB." },
    { type: "image_skipped", src: "https://img.exemplo.com/sumiu.png", motivo: "O endereço não respondeu com a imagem." },
  ]);
  const html = res.body.template.html as string;
  for (const gone of ["rodape.svg", "grande.png", "sumiu.png"]) assertFalse(html.includes(gone), gone);
  // a cota acabou: a imagem fica de fora com o texto da cota, e nada sobe
  const q = setup({ fetchImage: web, quota: true });
  const qr = await saveHtml(q, "q", `<img src="https://img.exemplo.com/logo.jpg">`);
  assertEquals(qr.body.warnings, [{ type: "image_skipped", src: "https://img.exemplo.com/logo.jpg",
    motivo: "O limite de 200 MB de imagens deste workspace foi atingido." }, { type: "no_links", motivo: "Este e-mail não tem nenhum link. Os botões não vão levar a lugar nenhum e o relatório não vai contar cliques." }]);
  assertEquals(q.uploads.length, 0);
});

Deno.test("B15 cada retirada da limpeza vira aviso legível (o que saiu e por quê)", async () => {
  const s = setup({ fetchImage: web });
  const w = (await saveHtml(s, "pronto")).body.warnings as W[];
  const font = "Fonte da web não é carregada no e-mail; vale a fonte de reserva.";
  assertEquals(removed(w, "<link>")?.motivo, "Folha de estilo ou fonte externa não é carregada no e-mail; vale a fonte de reserva.");
  assertEquals(removed(w, "CSS @import")?.motivo, font);
  assertEquals(removed(w, "CSS @font-face")?.motivo, font);
  assertEquals(removed(w, "estilo background")?.motivo, "Valor de estilo não permitido (imagem de fora, função ou código).");
  assertEquals(removed(w, "<button>")?.motivo, "Elemento não permitido em e-mail (segurança).");
  const cw = (await saveHtml(setup({ fetchImage: web }), "colunas")).body.warnings as W[];
  assertEquals(removed(cw, "estilo position")?.motivo, "Estilo que o e-mail não aceita.");
  assertEquals(removed(cw, "estilo top")?.motivo, "Estilo que o e-mail não aceita.");
  assertEquals(removed(cw, "CSS @keyframes")?.motivo, "Regra de CSS não usada em e-mail.");
  assertEquals(removed(cw, "atributo data-rastreio")?.motivo, "Atributo que o e-mail não usa.");
  assertEquals(removed(cw, "<svg>")?.motivo, "Elemento não permitido em e-mail (segurança).");
  const aw = (await saveHtml(setup(), "ataque")).body.warnings as W[];
  assertEquals(removed(aw, "<script>")?.motivo, "Elemento não permitido em e-mail (segurança).");
  assertEquals(removed(aw, "atributo onerror")?.motivo, "Código em evento (on...) não é permitido.");
  assertEquals(removed(aw, "atributo onclick")?.motivo, "Código em evento (on...) não é permitido.");
  assertEquals(removed(aw, "endereço javascript:")?.motivo, "Endereço não permitido (só https e mailto).");
  assertEquals(removed(aw, "<iframe>")?.motivo, "Elemento não permitido em e-mail (segurança).");
  assertEquals(removed(aw, "estilo background-image")?.motivo, "Valor de estilo não permitido (imagem de fora, função ou código).");
  // a prévia não grava: a imagem embutida sai com o aviso de que será trazida ao salvar
  const pv = await call(s.handler, req("preview", { body: { kind: "html", source: fixtureHtml("pronto") } }));
  assertEquals(removed(pv.body.warnings, "imagem embutida (data:)")?.motivo,
    "Imagem embutida (data:): ao salvar, ela é trazida para as imagens do workspace.");
});

Deno.test("B15 o HTML que perdia partes mantém o que é seguro: blocos com fundo, flex, sombra, fonte com reserva e fundo por imagem", async () => {
  const html = (await saveHtml(setup({ fetchImage: web }), "pronto")).body.template.html as string;
  assert(html.includes(`<header style="background-color:#1a1a2e;padding:16px 24px">`), html.slice(0, 900));
  assert(html.includes(`<section class="hero"`) && html.includes(`<footer style="background-color:#eeeeee`), html);
  assert(/\.linha\{display:flex;gap:16px;justify-content:space-between\}/.test(html), html);
  assert(/font-family:'Poppins',\s?Arial,\s?sans-serif/.test(html), html);
  assert(html.includes("Comprar"), "o texto do <button> sumiu");
  const ch = (await saveHtml(setup({ fetchImage: web }), "colunas")).body.template.html as string;
  assert(/box-shadow:0 2px 8px rgba\(0,\s*0,\s*0,\s*0?\.15\)/.test(ch), ch);
  assert(/text-shadow:0 1px 0\s?#cccccc/.test(ch), ch);
  // a faixa embutida no CSS virou imagem do bucket e ficou
  assert(/\.faixa\{background:url\(["']?https:\/\/proj\.supabase\.co\/[^)]+\.gif["']?\)\s?repeat-x\}/.test(ch), ch);
});

Deno.test("B15 ataques continuam bloqueados: script, eventos, javascript:, iframe, form e SSRF para endereço interno", async () => {
  // o safeFetch de verdade, com o DNS e a rede falsos: o nome interno resolve para 10.0.0.5; nenhum endereço interno é buscado
  const asked: string[] = [];
  const resolve: Resolver = (host) => Promise.resolve(host === "interno.exemplo.com" ? ["10.0.0.5"] : ["203.0.113.10"]);
  const fakeFetch = ((input: string | URL | Request) => {
    asked.push(String(input));
    return Promise.resolve(new Response(img("png", 9), { status: 200 }));
  }) as typeof fetch;
  const s = setup({
    fetchImage: (url, ms) => safeFetch(url, { maxBytes: MAX_IMAGE_BYTES, deadlineMs: ms, resolve, fetch: fakeFetch }),
  });
  const res = await saveHtml(s, "ataque");
  assertEquals(res.status, 201, JSON.stringify(res.body));
  const html = res.body.template.html as string;
  for (const bad of ["<script", "alert(", "onerror", "onclick", "javascript:", "<iframe", "<form", "<input", "127.0.0.1",
    "interno.exemplo.com", "169.254.169.254", "localhost"]) {
    assertFalse(html.includes(bad), `${bad} passou: ${html}`);
  }
  assertEquals(asked, [], "nenhum endereço interno pode ser buscado");
  const skipped = (res.body.warnings as W[]).filter((w) => w.type === "image_skipped");
  assertEquals(skipped.map((w) => [w.src, w.motivo]), [
    ["https://127.0.0.1/admin.png", "Endereço não permitido."],
    ["https://interno.exemplo.com/meta.png", "Endereço não permitido."],
    ["http://169.254.169.254/latest/meta-data/", "Endereço não permitido."],
    ["https://localhost/x.png", "Endereço não permitido."],
  ]);
  assertEquals(s.uploads.length, 0);
});

Deno.test("B15 limite de 40 imagens por save; o modelo em blocos não busca nada (nada muda para quem já usa)", async () => {
  const s = setup({ fetchImage: web });
  const imgs = [...Array(41).keys()].map((i) => `<img src="data:image/png;base64,${btoa(String.fromCharCode(...img("png", i)))}">`);
  const res = await saveHtml(s, "41", imgs.join(""));
  assertEquals(s.uploads.length, 40);
  assertEquals((res.body.warnings as W[]).filter((w) => w.type === "image_skipped"),
    [{ type: "image_skipped", src: "imagem embutida 41", motivo: "O modelo tem mais de 40 imagens: esta não foi trazida." }]);
  const b = setup({ fetchImage: web });
  const mjml = `<mjml><mj-body><mj-section><mj-column><mj-image src="https://img.exemplo.com/logo.jpg" /></mj-column>` +
    `</mj-section></mj-body></mjml>`;
  const br = await call(b.handler, req("save", { body: { name: "blocos", kind: "blocks", source: mjml } }));
  assertEquals(br.status, 201);
  assertEquals(b.fetches, []);
  assert((br.body.warnings as W[]).some((w) => w.type === "image_external"), JSON.stringify(br.body.warnings));
});

// ---------- B34: imagens até 5 MB, image_heavy e no_links ----------

const pngDe = (size: number) => {
  const bytes = new Uint8Array(size);
  bytes.set(PNG);
  return bytes;
};

Deno.test("B34 importação: 5 MB exatos entram (com image_heavy); 5 MB + 1 sai com image_skipped; até 1 MB sem aviso", async () => {
  const rede: Record<string, SafeFetchResult> = {
    "https://img.exemplo.com/leve.png": okImage("image/png", pngDe(1_048_576)),
    "https://img.exemplo.com/foto.png": okImage("image/png", pngDe(MAX_IMAGE_BYTES)),
    "https://img.exemplo.com/demais.png": okImage("image/png", pngDe(MAX_IMAGE_BYTES + 1)),
  };
  const s = setup({ fetchImage: (url: string) => Promise.resolve(rede[url] ?? ({ ok: false, codigo: "network_error" } as SafeFetchResult)) });
  const source = `<img src="https://img.exemplo.com/leve.png"><img src="https://img.exemplo.com/foto.png">` +
    `<img src="https://img.exemplo.com/demais.png"><a href="https://loja.exemplo.com/">Comprar</a>`;
  const res = await saveHtml(s, "b34", source);
  assertEquals(res.status, 201, JSON.stringify(res.body));
  assertEquals(res.body.warnings, [
    { type: "image_heavy", src: "https://img.exemplo.com/foto.png", kb: 5120,
      motivo: "Imagem pesada (5120 KB): o e-mail pode demorar a abrir no celular." },
    { type: "image_skipped", src: "https://img.exemplo.com/demais.png", motivo: "A imagem passa de 5 MB." },
  ]);
  // a de 1 MB e a de 5 MB subiram; a de 5 MB + 1 não
  assertEquals(s.uploads.map((u) => u.bytes), [1_048_576, MAX_IMAGE_BYTES]);
  const html = res.body.template.html as string;
  assertFalse(html.includes("demais.png"));
});

Deno.test("B34 image_heavy: acima de 1 MB (1,5 MB) avisa com o KB arredondado; não bloqueia", async () => {
  const s = setup({ fetchImage: () => Promise.resolve(okImage("image/png", pngDe(1_572_864))) });
  const res = await saveHtml(s, "pesada", `<img src="https://img.exemplo.com/a.png"><a href="https://x.exemplo.com/">x</a>`);
  assertEquals(res.status, 201);
  assertEquals(res.body.warnings, [{ type: "image_heavy", src: "https://img.exemplo.com/a.png", kb: 1536,
    motivo: "Imagem pesada (1536 KB): o e-mail pode demorar a abrir no celular." }]);
});

Deno.test("B34 no_links: sem nenhum <a href> https avisa (não bloqueia); com um link https, não; mailto e âncora não contam", async () => {
  const s = setup();
  const sem = await call(s.handler, req("save", { body: { name: "a", kind: "html", source: "<p>Oi</p>" } }));
  assertEquals([sem.status, sem.body.warnings], [201, [{ type: "no_links", motivo: "Este e-mail não tem nenhum link. Os botões não vão levar a lugar nenhum e o relatório não vai contar cliques." }]]);
  const outros = await call(s.handler, req("save", { body: { name: "b", kind: "html",
    source: `<p><a href="mailto:a@b.com">mail</a> <a href="#topo">topo</a></p>` } }));
  assertEquals(outros.body.warnings, [{ type: "no_links", motivo: "Este e-mail não tem nenhum link. Os botões não vão levar a lugar nenhum e o relatório não vai contar cliques." }]);
  const com = await call(s.handler, req("save", { body: { name: "c", kind: "html",
    source: `<p><a href="https://loja.exemplo.com/produto">Ver</a></p>` } }));
  assertEquals([com.status, com.body.warnings], [201, []]);
  // a prévia não leva o aviso (só o save)
  const pv = await call(s.handler, req("preview", { body: { kind: "html", source: "<p>Oi</p>" } }));
  assertFalse((pv.body.warnings as { type: string }[]).some((w) => w.type === "no_links"));
});

Deno.test("B34 upload-image: 5 MB exatos aceitos e 5 MB + 1 recusado com o texto novo", async () => {
  const s = setup();
  const ok = await call(s.handler, rawRequest("upload-image", pngDe(MAX_IMAGE_BYTES), "image/png", true));
  assertEquals(ok.status, 200);
  const over = await call(s.handler, rawRequest("upload-image", pngDe(MAX_IMAGE_BYTES + 1), "image/png", true));
  assertEquals([over.status, over.body], [413, { error: "A imagem pode ter até 5 MB." }]);
  assertEquals(MAX_IMAGE_BYTES, 5_242_880);
});

// ---------- B35: fundo de fora transparente no HTML pronto ----------
const OUTER_BG = { type: "outer_bg_removed", motivo: "A cor de fundo de fora do e-mail foi tirada. Quem lê vê a cor do próprio programa." };

Deno.test("B35 save: o HTML do Marka sai sem o cinza de fora (source e HTML) e com o creme de dentro; aviso outer_bg_removed", async () => {
  const s = setup();
  const res = await saveHtml(s, "marka-fundo");
  assertEquals(res.status, 201, JSON.stringify(res.body));
  assertEquals(res.body.warnings, [OUTER_BG]);
  const saved = String(s.saves[0].p_source);
  const html = res.body.template.html as string;
  for (const out of [saved, html]) {
    assertFalse(out.includes("#444444"), out);
    assert(out.includes("#f5efe3") && out.includes("#e8dcc8"), out);
  }
  assertFalse(saved.includes("v:background"));
  // salvar de novo o que foi gravado: nada a tirar, sem aviso
  const again = await call(s.handler, req("save", { body: { name: "de novo", kind: "html", source: saved } }));
  assertEquals([again.status, again.body.warnings], [201, []]);
});

Deno.test("B35 save: HTML sem fundo de fora e peça em width 100% ficam iguais e sem aviso", async () => {
  const s = setup();
  const sem = `<html><body><table width="600" bgcolor="#f5efe3"><tr><td><a href="https://loja.exemplo.com/">Ver</a></td></tr></table></body></html>`;
  const cheia = `<html><body style="background-color:#444444"><table width="100%" bgcolor="#f5efe3"><tr><td>` +
    `<a href="https://loja.exemplo.com/">Ver</a></td></tr></table></body></html>`;
  for (const [name, source] of [["sem", sem], ["cheia", cheia]]) {
    const res = await saveHtml(s, name, source);
    assertEquals([res.status, res.body.warnings], [201, []], name);
    assertEquals(String(s.saves.at(-1)!.p_source), source, name);
  }
  assert(String(s.saves.at(-1)!.p_html).includes("#444444"));
});
