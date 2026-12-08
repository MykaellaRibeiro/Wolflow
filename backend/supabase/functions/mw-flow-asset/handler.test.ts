import { assertEquals } from "jsr:@std/assert@1";
import { FakeTime } from "jsr:@std/testing@1/time";
import { BODY_DEADLINE_MS } from "../_shared/http.ts";
import { safeFetch, type SafeFetchResult } from "../_shared/safe-fetch.ts";
import { type AssetRow, createHandler, type DbError, MAX_READ_IDS, READ_URL_SECONDS, safeName } from "./handler.ts";

const WS = "11111111-1111-4111-8111-111111111111";
const OTHER_WS = "22222222-2222-4222-8222-222222222222";
const ASSET = "33333333-3333-4333-8333-333333333333";
const USER = "44444444-4444-4444-8444-444444444444";
const PATH = `${WS}/${ASSET}.png`;
const NOW = Date.parse("2026-10-09T12:00:00Z");
// png 1x1 válido
const PNG = Uint8Array.from(
  atob("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="),
  (c) => c.charCodeAt(0),
);

type Call = { fn: string; args: Record<string, unknown> };
type Options = {
  role?: string | null;
  reserve?: Record<string, unknown>;
  rpcError?: DbError;
  asset?: AssetRow | null;
  object?: Uint8Array<ArrayBuffer> | null;
  mark?: unknown;
  paths?: Record<string, unknown>[];
  // dependência que lança com a mensagem dada
  throwOn?: "userId" | "signedUploadUrl" | "download" | "remove";
  throwMessage?: string;
  // erro só na flow_asset_mark_uploaded
  markError?: DbError;
  // import-url: resultado do safe-fetch, ou a função inteira (para usar o safe-fetch de verdade com DNS falso)
  fetched?: SafeFetchResult;
  fetchImpl?: (url: string, maxBytes: number) => Promise<SafeFetchResult>;
};

async function sha(bytes: Uint8Array<ArrayBuffer>): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  return [...digest].map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function pngAsset(over: Partial<AssetRow> = {}): Promise<AssetRow> {
  return {
    id: ASSET,
    kind: "image",
    mime: "image/png",
    size_bytes: PNG.byteLength,
    sha256: await sha(PNG),
    original_name: "foto.png",
    path: PATH,
    uploaded_at: null,
    ...over,
  };
}

function setup(o: Options = {}) {
  const calls: Call[] = [];
  const roleChecks: string[][] = [];
  const removed: string[] = [];
  const downloads: string[] = [];
  const uploads: string[] = [];
  const stored: { path: string; size: number; type: string }[] = [];
  const fetches: { url: string; maxBytes: number }[] = [];
  const logs: Record<string, unknown>[] = [];
  let assetReads = 0;
  const role = o.role === undefined ? "admin" : o.role;
  const boom = (name: string) => o.throwOn === name ? Promise.reject(new Error(o.throwMessage ?? "falha")) : null;
  const handler = createHandler({
    forUser: (jwt) => ({
      userId: () => boom("userId") ?? Promise.resolve(jwt === "jwt" ? USER : null),
      hasRole: (ws, roles) => {
        roleChecks.push(roles);
        return Promise.resolve(ws === WS && role !== null && roles.includes(role));
      },
    }),
    service: {
      rpc: (fn, args) => {
        calls.push({ fn, args });
        if (o.rpcError) return Promise.resolve({ data: null, error: o.rpcError });
        if (fn === "flow_asset_reserve") {
          return Promise.resolve({
            data: [o.reserve ?? {
              status: "new",
              id: ASSET,
              kind: args.p_kind,
              mime: args.p_mime,
              path: PATH,
              original_name: args.p_original_name,
              uploaded: false,
            }],
            error: null,
          });
        }
        if (fn === "flow_asset_mark_uploaded") {
          return Promise.resolve(o.markError ? { data: null, error: o.markError } : { data: o.mark ?? true, error: null });
        }
        return Promise.resolve({ data: o.paths ?? [], error: null });
      },
      asset: (ws, id) => {
        assetReads++;
        return Promise.resolve(ws === WS && id === ASSET ? (o.asset ?? null) : null);
      },
    },
    storage: {
      signedUploadUrl: (path) => {
        const failed = boom("signedUploadUrl");
        if (failed) return failed;
        uploads.push(path);
        return Promise.resolve({ token: "token-1" });
      },
      download: (path) => {
        const failed = boom("download");
        if (failed) return failed;
        downloads.push(path);
        return Promise.resolve(o.object === undefined ? PNG : o.object);
      },
      remove: (path) => {
        const failed = boom("remove");
        if (failed) return failed;
        removed.push(path);
        return Promise.resolve();
      },
      signedUrls: (paths, seconds) =>
        Promise.resolve(paths.map((path) => ({ path, url: `https://signed/${path}?s=${seconds}` }))),
      upload: (path, bytes, type) => {
        stored.push({ path, size: bytes.byteLength, type });
        return Promise.resolve();
      },
    },
    fetchUrl: (url, maxBytes) => {
      fetches.push({ url, maxBytes });
      if (o.fetchImpl) return o.fetchImpl(url, maxBytes);
      return Promise.resolve(o.fetched ?? { ok: true, status: 200, contentType: "image/png", bytes: PNG });
    },
    now: () => NOW,
    log: (entry) => logs.push(entry),
  });
  return { handler, calls, roleChecks, removed, downloads, uploads, stored, fetches, logs, assetReads: () => assetReads };
}

function post(action: string, body: unknown, opts: { ws?: string; jwt?: string | null } = {}): Request {
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (opts.jwt !== null) headers.authorization = `Bearer ${opts.jwt ?? "jwt"}`;
  return new Request(`http://local/mw-flow-asset/${action}?workspace_id=${opts.ws ?? WS}`, {
    method: "POST",
    headers,
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

async function call(handler: (req: Request) => Promise<Response>, req: Request) {
  const res = await handler(req);
  return { status: res.status, body: await res.json() as Record<string, unknown> };
}

async function reserveBody(over: Record<string, unknown> = {}) {
  return {
    kind: "image",
    mime: "image/png",
    size_bytes: PNG.byteLength,
    sha256: await sha(PNG),
    original_name: "foto.png",
    ...over,
  };
}

// ---------- comuns ----------

Deno.test("OPTIONS 204, GET 405, sem JWT ou JWT inválido 401, ação desconhecida 404, workspace inválido 400", async () => {
  const { handler, calls } = setup();
  assertEquals((await handler(new Request("http://local/mw-flow-asset/reserve", { method: "OPTIONS" }))).status, 204);
  assertEquals((await handler(new Request("http://local/mw-flow-asset/reserve"))).status, 405);
  assertEquals((await call(handler, post("reserve", {}, { jwt: null }))).status, 401);
  assertEquals((await call(handler, post("reserve", {}, { jwt: "outro" }))).body, { error: "Faça login para continuar." });
  assertEquals((await call(handler, post("upload", {}))).body, { error: "Ação não encontrada." });
  assertEquals((await call(handler, post("reserve", {}, { ws: "x" }))).body, { error: "Requisição inválida." });
  assertEquals(calls.length, 0);
});

Deno.test("não membro ou outro workspace 404 sem service_role; viewer e agent 403 em reserve e confirm", async () => {
  for (const [role, ws] of [[null, WS], ["admin", OTHER_WS]] as const) {
    const { handler, calls, assetReads } = setup({ role });
    for (const action of ["reserve", "confirm", "read-urls"]) {
      const res = await call(handler, post(action, {}, { ws }));
      assertEquals(res, { status: 404, body: { error: "Workspace não encontrado." } }, `${role} ${action}`);
    }
    assertEquals(calls.length + assetReads(), 0);
  }
  for (const role of ["viewer", "agent"]) {
    const { handler, calls, assetReads } = setup({ role });
    for (const action of ["reserve", "confirm"]) {
      const res = await call(handler, post(action, await reserveBody()));
      assertEquals(res, { status: 403, body: { error: "Só admin e editor podem enviar arquivos." } }, `${role} ${action}`);
    }
    assertEquals(calls.length + assetReads(), 0);
  }
});

Deno.test("corpo acima de 1 MB: 413", async () => {
  const { handler, calls } = setup();
  const res = await call(handler, post("reserve", JSON.stringify({ x: "a".repeat(1_048_600) })));
  assertEquals(res, { status: 413, body: { error: "A requisição passa de 1 MB." } });
  assertEquals(calls.length, 0);
});

// ---------- reserve ----------

Deno.test("reserve new: ator do JWT, URL de upload com path, token e content_type", async () => {
  for (const role of ["admin", "editor"]) {
    const { handler, calls, uploads } = setup({ role });
    const res = await call(handler, post("reserve", await reserveBody({ sha256: (await sha(PNG)).toUpperCase() })));
    assertEquals(res.status, 200, role);
    assertEquals(res.body, {
      status: "new",
      asset: { id: ASSET, kind: "image", mime: "image/png", original_name: "foto.png", uploaded: false },
      upload: { path: PATH, token: "token-1", content_type: "image/png" },
    });
    assertEquals(calls, [{
      fn: "flow_asset_reserve",
      args: {
        p_workspace_id: WS,
        p_actor: USER,
        p_kind: "image",
        p_mime: "image/png",
        p_size_bytes: PNG.byteLength,
        p_sha256: await sha(PNG),
        p_original_name: "foto.png",
      },
    }]);
    assertEquals(uploads, [PATH]);
  }
});

Deno.test("reserve existing: não enviado ganha URL nova; enviado volta sem upload (não sobe de novo)", async () => {
  const base = { id: ASSET, kind: "image", mime: "image/png", path: PATH, original_name: "antigo.png" };
  const pending = setup({ reserve: { status: "existing", ...base, uploaded: false } });
  const res1 = await call(pending.handler, post("reserve", await reserveBody()));
  assertEquals(res1.body.upload, { path: PATH, token: "token-1", content_type: "image/png" });
  assertEquals((res1.body.asset as Record<string, unknown>).original_name, "antigo.png");
  const done = setup({ reserve: { status: "existing", ...base, uploaded: true } });
  const res2 = await call(done.handler, post("reserve", await reserveBody()));
  assertEquals(res2.status, 200);
  assertEquals(res2.body.upload, null);
  assertEquals((res2.body.asset as Record<string, unknown>).uploaded, true);
  assertEquals(done.uploads, []);
});

Deno.test("reserve: payload incompleto 400; tipo fora ou trocado 415; mimes do navegador convertidos", async () => {
  const { handler, calls } = setup();
  for (const over of [{ kind: "sticker" }, { mime: 1 }, { size_bytes: "10" }, { size_bytes: 1.5 }, { sha256: "abc" },
    { original_name: null }]) {
    assertEquals((await call(handler, post("reserve", await reserveBody(over)))).status, 400, JSON.stringify(over));
  }
  for (const [kind, mime] of [["image", "image/gif"], ["video", "audio/mp4"], ["audio", "video/mp4"],
    ["file", "text/html"], ["audio", "audio/mpeg"]]) {
    const res = await call(handler, post("reserve", await reserveBody({ kind, mime })));
    assertEquals(res.status, 415, `${kind} ${mime}`);
  }
  assertEquals(calls.length, 0);
  for (const [raw, normalized] of [["audio/x-m4a", "audio/mp4"], ["Audio/X-WAV; codecs=1", "audio/wav"]]) {
    await call(handler, post("reserve", await reserveBody({ kind: "audio", mime: raw, original_name: "a" })));
    assertEquals(calls.at(-1)?.args.p_mime, normalized);
  }
});

Deno.test("reserve: 8000000 e 25000000 aceitos; 8000001, 25000001 e 0 dão 413", async () => {
  const { handler, calls } = setup();
  for (const [kind, mime, size] of [["image", "image/jpeg", 8_000_000], ["file", "application/pdf", 25_000_000]] as const) {
    assertEquals((await call(handler, post("reserve", await reserveBody({ kind, mime, size_bytes: size })))).status, 200);
  }
  for (const [kind, mime, size] of [["image", "image/png", 8_000_001], ["file", "application/pdf", 25_000_001],
    ["video", "video/mp4", 0]] as const) {
    const res = await call(handler, post("reserve", await reserveBody({ kind, mime, size_bytes: size })));
    assertEquals(res, { status: 413, body: { error: "A imagem pode ter até 8 MB; PDF, vídeo e áudio, até 25 MB." } });
  }
  assertEquals(calls.length, 2);
});

Deno.test("reserve: quota 409 sem URL; RPC 42501 403, P0002 404, 22023 400", async () => {
  const quota = setup({ reserve: { status: "quota", id: null, kind: null, mime: null, path: null, uploaded: false } });
  const res = await call(quota.handler, post("reserve", await reserveBody()));
  assertEquals(res, { status: 409, body: { error: "Este workspace chegou ao limite de 1 GB em arquivos." } });
  assertEquals(quota.uploads, []);
  for (const [code, status] of [["42501", 403], ["P0002", 404], ["22023", 400]] as const) {
    const { handler } = setup({ rpcError: { code, message: "x" } });
    assertEquals((await call(handler, post("reserve", await reserveBody()))).status, status, code);
  }
  const { handler } = setup({ rpcError: { code: "XX000", message: "x" } });
  assertEquals((await call(handler, post("reserve", await reserveBody()))).status, 500);
});

Deno.test("safeName: fim do caminho, sem controle, até 200 com a extensão, vazio vira arquivo.<ext>", () => {
  assertEquals(safeName("C:\\fotos\\pasta/foto.png", "image/png"), "foto.png");
  assertEquals(safeName("linha\r\nquebrada\t.pdf", "application/pdf"), "linhaquebrada.pdf");
  assertEquals(safeName("  /  ", "audio/mp4"), "arquivo.m4a");
  assertEquals(safeName("\u0000\u0007", "video/ogg"), "arquivo.ogg");
  const long = safeName(`${"n".repeat(300)}.jpeg`, "image/jpeg");
  assertEquals([Array.from(long).length, long.endsWith(".jpeg")], [200, true]);
  assertEquals(Array.from(safeName("ç".repeat(250), "image/png")).length, 200);
  assertEquals(safeName("cafe\u0301.png", "image/png"), "café.png");
});

// ---------- confirm ----------

Deno.test("confirm ok: baixa, confere e marca com o ator do JWT", async () => {
  const { handler, calls, downloads, removed } = setup({ asset: await pngAsset() });
  const res = await call(handler, post("confirm", { asset_id: ASSET.toUpperCase() }));
  assertEquals(res, {
    status: 200,
    body: { asset: { id: ASSET, kind: "image", mime: "image/png", original_name: "foto.png", uploaded: true } },
  });
  assertEquals(downloads, [PATH]);
  assertEquals(removed, []);
  assertEquals(calls, [{ fn: "flow_asset_mark_uploaded", args: { p_workspace_id: WS, p_actor: USER, p_asset_id: ASSET } }]);
});

Deno.test("confirm já enviado: 200 sem baixar nem marcar", async () => {
  const { handler, calls, downloads } = setup({ asset: await pngAsset({ uploaded_at: "2026-10-09T11:00:00Z" }) });
  assertEquals((await call(handler, post("confirm", { asset_id: ASSET }))).status, 200);
  assertEquals([downloads.length, calls.length], [0, 0]);
});

Deno.test("confirm: id inválido 400; de outro workspace ou inexistente 404; objeto ausente 409", async () => {
  const empty = setup({ asset: null });
  assertEquals((await call(empty.handler, post("confirm", { asset_id: "x" }))).status, 400);
  assertEquals((await call(empty.handler, post("confirm", { asset_id: ASSET }))).body, { error: "Arquivo não encontrado." });
  const missing = setup({ asset: await pngAsset(), object: null });
  const res = await call(missing.handler, post("confirm", { asset_id: ASSET }));
  assertEquals(res, { status: 409, body: { error: "O arquivo ainda não chegou. Envie de novo." } });
  assertEquals([missing.removed.length, missing.calls.length], [0, 0]);
});

Deno.test("confirm do Codex: PNG reservado com 1 byte e 8000001 bytes enviados → 422 e objeto apagado", async () => {
  const big = new Uint8Array(8_000_001);
  big.set(PNG);
  const { handler, calls, removed } = setup({ asset: await pngAsset({ size_bytes: 1 }), object: big });
  const res = await call(handler, post("confirm", { asset_id: ASSET }));
  assertEquals(res, { status: 422, body: { error: "O arquivo enviado não confere com o reservado. Envie de novo." } });
  assertEquals(removed, [PATH]);
  assertEquals(calls.length, 0);
});

Deno.test("confirm: tipo pelos bytes ou sha256 diferente → 422, objeto apagado, nada marcado", async () => {
  const pdf = new TextEncoder().encode("%PDF-1.7 ".padEnd(PNG.byteLength, "x"));
  const changed = PNG.slice();
  changed[changed.length - 1] ^= 0xff;
  for (const object of [pdf, changed]) {
    const { handler, calls, removed } = setup({ asset: await pngAsset(), object });
    assertEquals((await call(handler, post("confirm", { asset_id: ASSET }))).status, 422);
    assertEquals([removed, calls.length], [[PATH], 0]);
  }
});

Deno.test("confirm: mark recusado 403 (papel mudou) ou false 404", async () => {
  const denied = setup({ asset: await pngAsset(), rpcError: { code: "42501", message: "x" } });
  assertEquals((await call(denied.handler, post("confirm", { asset_id: ASSET }))).status, 403);
  const gone = setup({ asset: await pngAsset(), mark: false });
  assertEquals((await call(gone.handler, post("confirm", { asset_id: ASSET }))).status, 404);
});

Deno.test("confirm: reserva vencida sem cota (mark 53400) → 409 com o texto da cota da reserva, objeto mantido, sem log", async () => {
  const full = setup({ asset: await pngAsset(), rpcError: { code: "53400", message: LEAK } });
  const res = await call(full.handler, post("confirm", { asset_id: ASSET }));
  assertEquals(res, { status: 409, body: { error: "Este workspace chegou ao limite de 1 GB em arquivos." } });
  assertEquals(full.calls.map((c) => c.fn), ["flow_asset_mark_uploaded"]);
  assertEquals([full.removed, full.logs], [[], []]);
  // o mesmo texto e status da cota na reserva
  const quota = setup({ reserve: { status: "quota", id: null, kind: null, mime: null, path: null, uploaded: false } });
  const reserved = await call(quota.handler, post("reserve", await reserveBody()));
  assertEquals(reserved, res);
});

// ---------- read-urls ----------

Deno.test("read-urls: todo membro lê; só os devolvidos pelo paths, 10 min", async () => {
  for (const role of ["viewer", "agent", "editor", "admin"]) {
    const { handler, calls } = setup({ role, paths: [{ id: ASSET, kind: "image", mime: "image/png", path: PATH }] });
    const other = "55555555-5555-4555-8555-555555555555";
    const res = await call(handler, post("read-urls", { asset_ids: [ASSET, other, ASSET.toUpperCase()] }));
    assertEquals(res, {
      status: 200,
      body: {
        items: [{
          asset_id: ASSET,
          url: `https://signed/${PATH}?s=${READ_URL_SECONDS}`,
          expires_at: new Date(NOW + READ_URL_SECONDS * 1000).toISOString(),
        }],
      },
    }, role);
    assertEquals(calls, [{ fn: "flow_asset_paths", args: { p_workspace_id: WS, p_asset_ids: [ASSET, other] } }]);
  }
});

Deno.test("read-urls: nada encontrado vem vazio; 0, 51 ou id inválido dão 400", async () => {
  const { handler, calls } = setup();
  assertEquals((await call(handler, post("read-urls", { asset_ids: [ASSET] }))).body, { items: [] });
  const many = Array.from({ length: MAX_READ_IDS + 1 }, (_, i) => `${String(i).padStart(8, "0")}-1111-4111-8111-111111111111`);
  for (const asset_ids of [[], many, ["x"], "x"]) {
    assertEquals((await call(handler, post("read-urls", { asset_ids }))).status, 400);
  }
  assertEquals(calls.length, 1);
});

// ---------- log de erro ----------

const LEAK = "GET /ws/abc.png?token=segredo";

function assertSafeLog(logs: Record<string, unknown>[], op: string, action: string): void {
  assertEquals(logs.length, 1);
  const text = JSON.stringify(logs);
  for (const bad of ["token", "segredo", "abc.png", "/ws/", PATH, "GET "]) {
    assertEquals(text.includes(bad), false, `log com "${bad}": ${text}`);
  }
  assertEquals({ op: logs[0].op, code: logs[0].code, action: logs[0].action }, { op, code: "Error", action });
  assertEquals(Object.keys(logs[0]).sort(), ["action", "code", "msg", "op", "requestId"]);
}

Deno.test("log: Storage que lança com URL e token no upload assinado, no download e no remove: só operação e código", async () => {
  const changed = PNG.slice();
  changed[changed.length - 1] ^= 0xff;
  const cases = [
    { throwOn: "signedUploadUrl", action: "reserve", body: await reserveBody(), op: "storage.signed_upload_url" },
    { throwOn: "download", action: "confirm", body: { asset_id: ASSET }, op: "storage.download" },
    { throwOn: "remove", action: "confirm", body: { asset_id: ASSET }, op: "storage.remove", object: changed },
  ] as const;
  for (const c of cases) {
    const { handler, logs } = setup({
      throwOn: c.throwOn,
      throwMessage: LEAK,
      asset: await pngAsset(),
      object: "object" in c ? c.object : undefined,
    });
    const res = await call(handler, post(c.action, c.body));
    assertEquals(res, { status: 500, body: { error: "Não foi possível concluir agora. Tente de novo." } }, c.op);
    assertSafeLog(logs, c.op, c.action);
  }
});

Deno.test("log: erro de RPC fora do padrão vai com o SQLSTATE, sem a mensagem", async () => {
  const { handler, logs } = setup({ rpcError: { code: "XX000", message: LEAK } });
  assertEquals((await call(handler, post("reserve", await reserveBody()))).status, 500);
  const text = JSON.stringify(logs);
  assertEquals([text.includes("segredo"), text.includes("token")], [false, false]);
  assertEquals({ op: logs[0].op, code: logs[0].code }, { op: "rpc.flow_asset_reserve", code: "XX000" });
});

Deno.test("log: ação vinda da URL só entra se for conhecida", async () => {
  const { handler, logs } = setup({ throwOn: "userId", throwMessage: LEAK });
  const res = await handler(new Request("http://local/mw-flow-asset/token=segredo?workspace_id=" + WS, {
    method: "POST",
    headers: { authorization: "Bearer jwt" },
    body: "{}",
  }));
  assertEquals(res.status, 500);
  assertEquals({ op: logs[0].op, action: logs[0].action }, { op: "auth.get_user", action: "desconhecida" });
  assertEquals(JSON.stringify(logs).includes("segredo"), false);
});

// ---------- corpo parado ----------

Deno.test("corpo que manda 1 byte e para: 408 \"A requisição demorou demais.\" no prazo de 60 s do readJson", async () => {
  using time = new FakeTime();
  const { handler, calls } = setup();
  let sent = false;
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (!sent) {
        sent = true;
        controller.enqueue(new Uint8Array([0x7b]));
        return;
      }
      return new Promise<void>(() => {});
    },
  });
  const pending = handler(new Request(`http://local/mw-flow-asset/reserve?workspace_id=${WS}`, {
    method: "POST",
    headers: { authorization: "Bearer jwt", "content-type": "application/json" },
    body,
  }));
  await time.runMicrotasks();
  await time.tickAsync(BODY_DEADLINE_MS);
  const res = await pending;
  assertEquals([res.status, await res.json()], [408, { error: "A requisição demorou demais." }]);
  assertEquals(calls.length, 0);
});

// ---------- import-url (B3.20b2) ----------

const PDF = new TextEncoder().encode("%PDF-1.4\n%teste\n") as Uint8Array<ArrayBuffer>;
const LINK = "https://arquivos.exemplo.com/pasta/foto%20nova.png";
const TYPE_TEXT = "Use imagem PNG ou JPG, PDF, vídeo (MP4, OGG, AVI, MOV, WEBM) ou áudio (AAC, M4A, WAV, MP4).";
const QUOTA_TEXT = "Este workspace chegou ao limite de 1 GB em arquivos.";

Deno.test("import-url new: tipo pelo conteúdo (o content-type do servidor não basta), reserva, bucket e mark", async () => {
  const s = setup({ fetched: { ok: true, status: 200, contentType: "application/octet-stream", bytes: PNG } });
  const res = await call(s.handler, post("import-url", { url: LINK, kind: "image" }));
  assertEquals(res, {
    status: 200,
    body: {
      status: "new",
      asset: { id: ASSET, kind: "image", mime: "image/png", original_name: "foto nova.png", uploaded: true },
      upload: null,
    },
  });
  assertEquals(s.fetches, [{ url: LINK, maxBytes: 8_000_000 }]);
  assertEquals(s.calls, [
    {
      fn: "flow_asset_reserve",
      args: {
        p_workspace_id: WS,
        p_actor: USER,
        p_kind: "image",
        p_mime: "image/png",
        p_size_bytes: PNG.byteLength,
        p_sha256: await sha(PNG),
        p_original_name: "foto nova.png",
      },
    },
    { fn: "flow_asset_mark_uploaded", args: { p_workspace_id: WS, p_actor: USER, p_asset_id: ASSET } },
  ]);
  assertEquals(s.stored, [{ path: PATH, size: PNG.byteLength, type: "image/png" }]);
  assertEquals([s.uploads, s.logs], [[], []]);
});

Deno.test("import-url: teto do kind no safe-fetch (PDF 25.000.000) e nome vazio vira arquivo.<ext>", async () => {
  const s = setup({ fetched: { ok: true, status: 200, contentType: "application/pdf", bytes: PDF } });
  const res = await call(s.handler, post("import-url", { url: "https://a.exemplo.com/", kind: "file" }));
  assertEquals([res.status, (res.body.asset as Record<string, unknown>).mime], [200, "application/pdf"]);
  assertEquals([s.fetches[0].maxBytes, s.calls[0].args.p_original_name], [25_000_000, "arquivo.pdf"]);
});

Deno.test("import-url existing: enviado volta sem bucket nem mark; não enviado grava e marca; mime de outra família recusa", async () => {
  const row = { status: "existing", id: ASSET, kind: "image", mime: "image/png", path: PATH, original_name: "a.png" };
  const done = setup({ reserve: { ...row, uploaded: true } });
  const r1 = await call(done.handler, post("import-url", { url: LINK, kind: "image" }));
  assertEquals([r1.status, r1.body.status, done.stored, done.calls.map((c) => c.fn)],
    [200, "existing", [], ["flow_asset_reserve"]]);
  const pending = setup({ reserve: { ...row, uploaded: false } });
  const r2 = await call(pending.handler, post("import-url", { url: LINK, kind: "image" }));
  assertEquals([r2.status, r2.body.status, pending.stored.length, pending.calls.map((c) => c.fn)],
    [200, "existing", 1, ["flow_asset_reserve", "flow_asset_mark_uploaded"]]);
  const wrong = setup({ reserve: { ...row, mime: "image/jpeg", uploaded: false } });
  const r3 = await call(wrong.handler, post("import-url", { url: LINK, kind: "image" }));
  assertEquals([r3, wrong.stored, wrong.calls.map((c) => c.fn)],
    [{ status: 422, body: { error: TYPE_TEXT } }, [], ["flow_asset_reserve"]]);
});

Deno.test("import-url: conteúdo que não bate com o kind → 422 com o texto de tipo do upload, sem reservar", async () => {
  const cases: [string, Uint8Array<ArrayBuffer>, string | null][] = [
    ["file", PNG, "application/pdf"],
    ["image", PDF, "image/png"],
    ["video", PNG, "video/mp4"],
    ["image", new TextEncoder().encode("<html>") as Uint8Array<ArrayBuffer>, "image/png"],
    ["image", new Uint8Array(0), "image/png"],
  ];
  for (const [kind, bytes, contentType] of cases) {
    const s = setup({ fetched: { ok: true, status: 200, contentType, bytes } });
    const res = await call(s.handler, post("import-url", { url: LINK, kind }));
    assertEquals([res, s.calls.length, s.stored.length], [{ status: 422, body: { error: TYPE_TEXT } }, 0, 0], kind);
  }
});

Deno.test("import-url: cada código do safe-fetch vira o status e o texto combinados, com só o código no log", async () => {
  const blocked = "Esse link não pode ser usado. Use um link https público.";
  const failed = "Não foi possível baixar o arquivo desse link.";
  const cases: [SafeFetchResult, number, string][] = [
    [{ ok: false, codigo: "invalid_url" }, 422, blocked],
    [{ ok: false, codigo: "blocked_host" }, 422, blocked],
    [{ ok: false, codigo: "dns_failed" }, 422, failed],
    [{ ok: false, codigo: "too_many_redirects" }, 422, failed],
    [{ ok: false, codigo: "http_error" }, 422, failed],
    [{ ok: false, codigo: "network_error" }, 422, failed],
    [{ ok: false, codigo: "timeout" }, 408, "O link demorou demais para responder."],
    [{ ok: false, codigo: "too_large" }, 413, "A imagem pode ter até 8 MB; PDF, vídeo e áudio, até 25 MB."],
  ];
  for (const [fetched, status, error] of cases) {
    const s = setup({ fetched });
    const res = await call(s.handler, post("import-url", { url: LINK, kind: "image" }));
    assertEquals([res, s.calls.length], [{ status, body: { error } }, 0], JSON.stringify(fetched));
    assertEquals(s.logs.map((l) => l.codigo), [fetched.ok ? null : fetched.codigo]);
  }
});

Deno.test("import-url: isca no log com o safe-fetch de verdade (URL, host e token nunca no log, só o código)", async () => {
  const isca = "https://segredo-interno.exemplo.com/x.png?token=abc123";
  const s = setup({
    fetchImpl: (url, maxBytes) =>
      safeFetch(url, {
        maxBytes,
        resolve: () => Promise.resolve(["10.0.0.9"]),
        fetch: (() => Promise.reject(new Error(`não devia buscar ${url}`))) as unknown as typeof fetch,
      }),
  });
  const res = await call(s.handler, post("import-url", { url: isca, kind: "image" }));
  assertEquals(res, { status: 422, body: { error: "Esse link não pode ser usado. Use um link https público." } });
  const text = JSON.stringify(s.logs);
  for (const bad of ["segredo", "exemplo", "token", "abc123", "x.png", "10.0.0.9"]) {
    assertEquals(text.includes(bad), false, `log com "${bad}": ${text}`);
  }
  assertEquals([Object.keys(s.logs[0]).sort(), s.logs[0].codigo], [["codigo", "msg", "requestId"], "blocked_host"]);
});

Deno.test("import-url: viewer e agent 403 sem buscar; não membro 404; corpo inválido 400 sem buscar", async () => {
  for (const role of ["viewer", "agent"]) {
    const s = setup({ role });
    const res = await call(s.handler, post("import-url", { url: LINK, kind: "image" }));
    assertEquals([res, s.fetches.length], [{ status: 403, body: { error: "Só admin e editor podem enviar arquivos." } }, 0]);
  }
  const outsider = setup({ role: null });
  assertEquals((await call(outsider.handler, post("import-url", { url: LINK, kind: "image" }))).status, 404);
  const bodies = [
    { kind: "image" },
    { url: LINK },
    { url: LINK, kind: "pdf" },
    { url: 12, kind: "image" },
    { url: `https://a.exemplo.com/${"a".repeat(2100)}`, kind: "image" },
  ];
  for (const body of bodies) {
    const s = setup();
    const res = await call(s.handler, post("import-url", body));
    assertEquals([res.status, s.fetches.length], [400, 0], JSON.stringify(body).slice(0, 60));
  }
});

Deno.test("import-url: cota na reserva e na confirmação (53400) dão o mesmo 409 do upload", async () => {
  const r1 = setup({ reserve: { status: "quota", id: null, kind: null, mime: null, path: null, uploaded: false } });
  const res1 = await call(r1.handler, post("import-url", { url: LINK, kind: "image" }));
  assertEquals([res1, r1.stored], [{ status: 409, body: { error: QUOTA_TEXT } }, []]);
  const r2 = setup({ markError: { code: "53400", message: "x" } });
  const res2 = await call(r2.handler, post("import-url", { url: LINK, kind: "image" }));
  assertEquals([res2, r2.calls.map((c) => c.fn), r2.logs], [
    { status: 409, body: { error: QUOTA_TEXT } },
    ["flow_asset_reserve", "flow_asset_mark_uploaded"],
    [],
  ]);
});
