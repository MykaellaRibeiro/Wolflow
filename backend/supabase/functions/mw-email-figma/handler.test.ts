// deno test --allow-read supabase/functions/mw-email-figma/: a Edge da importação do Figma (B4) com banco, Figma,
// download e relógio falsos. Iscas: o token, a chave do arquivo, os textos e os links do Figma nunca vão para o log.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { buildTemplate } from "../mw-email-template/build.ts";
import { type FigmaNode } from "./convert.ts";
import type { FigmaClient, FigmaResult } from "./figma.ts";
import { nodeFrom } from "./figma.ts";
import {
  createHandler,
  type Deps,
  FIGMA_LIMIT,
  FIGMA_WAIT,
  IMAGE_MESSAGES,
  type Job,
  MESSAGES,
  MOTIVO_SEM_IMAGEM,
  type RpcResult,
} from "./handler.ts";

const SECRET = "segredo-cron-isca";
const TOKEN = "figd_isca_token_123";
const WS = "aaaaaaaa-0000-4000-8000-000000000001";
const USER = "bbbbbbbb-0000-4000-8000-000000000002";
const IMP = "cccccccc-0000-4000-8000-000000000003";
const TPL = "dddddddd-0000-4000-8000-000000000004";
const KEY = "AbCdEfGhIj12";
const ASSETS = "https://isca.supabase.co/storage/v1/object/public/mw-email-assets/";
const BAITS = [TOKEN, KEY, "Boas-vindas", "Olá", "wolfgestao.com/oferta", "amazonaws", "Coluna A", SECRET];
const PNG = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const JPG = [0xff, 0xd8, 0xff, 0xe0];

const fixture = (name: string) =>
  JSON.parse(Deno.readTextFileSync(new URL(`./fixtures/figma/${name}.json`, import.meta.url))) as unknown;
const okFrame = () => nodeFrom(fixture("frame-ok"), "1:2") as FigmaNode;
const okImages = () => (fixture("images") as { images: Record<string, string> }).images;

type Opts = {
  node?: () => FigmaResult<FigmaNode>;
  images?: (ids: string[], scale: number, format: string) => FigmaResult<Record<string, string | null>>;
  download?: (url: string, ms: number) => { ok: true; status: number; contentType: string | null; bytes: Uint8Array<ArrayBuffer> } | {
    ok: false;
    codigo: "too_large" | "http_error" | "timeout" | "network_error" | "blocked_host";
  };
  reserve?: () => RpcResult;
  finish?: () => RpcResult;
  attempts?: number;
  // B4f3: o last_error da tentativa anterior e o pedido já apagado (skipped)
  lastError?: string;
  gone?: boolean;
  canEdit?: boolean;
  visible?: boolean;
  claim?: Job[];
  now?: () => number;
  // auditoria 15/11: a reschedule_job falha
  rescheduleError?: boolean;
};

function world(o: Opts = {}) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const failed: string[] = [];
  const uploads: string[] = [];
  const logs: Record<string, unknown>[] = [];
  const figmaCalls: string[] = [];
  const kept: [number, string, string][] = [];
  const waiting: string[] = [];
  let assetN = 0;
  const job: Job = {
    id: 7,
    workspace_id: WS,
    payload: { import_id: IMP },
    claim_token: "eeeeeeee-0000-4000-8000-000000000005",
    attempts: o.attempts ?? 1,
    max_attempts: 5,
    last_error: o.lastError ?? null,
  };
  const figma: FigmaClient = {
    node: (key, node) => {
      figmaCalls.push(`node ${key} ${node}`);
      return Promise.resolve(o.node?.() ?? { ok: true, value: okFrame() });
    },
    // B4f: a escala fora de 2 aparece na chamada e nas URLs devolvidas (o download falso distingue); B26d: o jpg também
    images: (_key, ids, _ms, scale = 2, format = "png") => {
      figmaCalls.push(`images ${ids.join(",")}${scale !== 2 ? ` @${scale}` : ""}${format === "jpg" ? " jpg" : ""}`);
      const r = o.images?.(ids, scale, format) ?? { ok: true, value: okImages() };
      if (!r.ok) return Promise.resolve(r);
      const q = [scale !== 2 ? `escala=${scale}` : "", format === "jpg" ? "jpg" : ""].filter(Boolean).join("&");
      return Promise.resolve({
        ok: true,
        value: Object.fromEntries(Object.entries(r.value).map(([k, v]) => [k, v === null || !q ? v : `${v}?${q}`])),
      });
    },
  };
  const deps: Deps = {
    cronSecret: SECRET,
    hasFigmaToken: true,
    assetBase: ASSETS,
    figma,
    download: (url, ms) =>
      Promise.resolve(
        o.download?.(url, ms) ??
          { ok: true, status: 200, contentType: "image/png",
            bytes: new Uint8Array([...(url.includes("jpg") ? JPG : PNG), url.length, 1, 2, 3]) },
      ),
    service: {
      rpc(fn, args) {
        calls.push({ fn, args });
        if (fn === "claim_jobs") return Promise.resolve({ data: o.claim ?? [job], error: null });
        if (fn === "claim_figma_import") return Promise.resolve({ data: o.claim ?? [job], error: null });
        if (fn === "fail_orphan_figma_imports") return Promise.resolve({ data: 0, error: null });
        if (fn === "email_asset_reserve") {
          return Promise.resolve(o.reserve?.() ?? {
            data: [{ status: "new", id: `f0000000-0000-4000-8000-00000000000${++assetN}`, path: `a${assetN}.png`, uploaded: false }],
            error: null,
          });
        }
        if (fn === "email_asset_mark_uploaded") return Promise.resolve({ data: true, error: null });
        if (fn === "finish_figma_import") return Promise.resolve(o.finish?.() ?? { data: TPL, error: null });
        if (fn === "finish_job") return Promise.resolve({ data: "done", error: null });
        if (fn === "reschedule_job") {
          return Promise.resolve(o.rescheduleError ? { data: null, error: { code: "57014", message: "x" } } : { data: "pending", error: null });
        }
        return Promise.reject(new Error(fn));
      },
      importToRunning: (id, ws) =>
        Promise.resolve(id === IMP && ws === WS && !o.gone
          ? { id: IMP, workspace_id: WS, file_key: KEY, node_id: "1:2", status: "running", created_by: USER }
          : null),
      importFailed: (_id, _ws, message) => (failed.push(message), Promise.resolve()),
      importWaiting: (id, ws, message) => (waiting.push(`${id === IMP && ws === WS} ${message}`), Promise.resolve()),
      customFields: () => Promise.resolve([]),
      upload: (path) => (uploads.push(path), Promise.resolve({ error: null })),
      keepJobError: (id, ws, err) => (kept.push([id, ws, err]), Promise.resolve()),
    },
    forUser: (jwt) => ({
      userId: () => Promise.resolve(jwt === "jwt-ok" ? USER : null),
      importWorkspace: () => Promise.resolve(o.visible === false ? null : WS),
      canEdit: () => Promise.resolve(o.canEdit ?? true),
    }),
    log: (entry) => logs.push(entry),
    now: o.now ?? Date.now,
  };
  const finishJob = () => calls.filter((c) => c.fn === "finish_job").map((c) => c.args);
  return { deps, calls, failed, uploads, logs, figmaCalls, finishJob, job, kept, waiting };
}

const cron = (secret = SECRET) =>
  new Request("http://local/functions/v1/mw-email-figma", {
    method: "POST",
    headers: { "content-type": "application/json", "x-mw-cron-secret": secret },
    body: "{}",
  });
const direct = (body: unknown, jwt = "jwt-ok") =>
  new Request("http://local/functions/v1/mw-email-figma", {
    method: "POST",
    headers: { "content-type": "application/json", authorization: `Bearer ${jwt}` },
    body: JSON.stringify(body),
  });

function noLeak(...texts: string[]) {
  for (const t of texts) for (const b of BAITS) assertEquals(t.includes(b), false, `vazou "${b}": ${t.slice(0, 160)}`);
}

Deno.test("cron: segredo errado 401; certo pega figma_import pela claim_jobs, importa e termina o job", async () => {
  const w = world();
  assertEquals((await createHandler(w.deps)(cron("errado"))).status, 401);
  const res = await createHandler(w.deps)(cron());
  assertEquals([res.status, await res.json()], [200, { pegos: 1, feitos: 1, falhas: 0, retentar: 0 }]);
  assertEquals(w.calls.find((c) => c.fn === "claim_jobs")?.args, { p_kinds: ["figma_import"], p_limit: 2, p_per_workspace: 1 });
  // B26b: o botão com variável no link vira botão com "#" (não é mais imagem): 2 imagens
  assertEquals(w.figmaCalls, [`node ${KEY} 1:2`, "images 1:5,1:13"]);
  // as imagens são baixadas em paralelo (handler.ts:327) e chegam à reserva em qualquer ordem: valem o conjunto e a
  // quantidade, não a ordem
  assertEquals([...w.uploads].sort(), ["a1.png", "a2.png"]);
  const fin = w.calls.find((c) => c.fn === "finish_figma_import")?.args as Record<string, unknown>;
  assertEquals([fin.p_import_id, fin.p_job_id, fin.p_claim_token, fin.p_name], [IMP, 7, w.job.claim_token, "email/Boas-vindas"]);
  // cada imagem do MJML é uma das enviadas, cada uma 1 vez; a "Foto" aponta para uma delas
  const srcs = [...String(fin.p_source).matchAll(/<mj-image src="([^"]+)"/g)].map((m) => m[1]);
  assertEquals([...srcs].sort(), w.uploads.map((path) => ASSETS + path).sort(), String(fin.p_source));
  const foto = /<mj-image src="([^"]+)" alt="Foto"[^>]*\/>/.exec(String(fin.p_source))?.[1];
  assert(foto !== undefined && w.uploads.some((path) => ASSETS + path === foto), String(fin.p_source));
  assertEquals(String(fin.p_source).includes("__MWIMG_"), false);
  assertEquals(fin.p_fallback, [{ id: "1:13", nome: "Logo vetor", motivo: "camada fora da convenção" }]);
  assert(String(fin.p_source).includes('<mj-button href="#"'), String(fin.p_source));
  assertEquals(fin.p_variables, ["first_name"]);
  assertEquals(w.finishJob(), [{ p_id: 7, p_claim_token: w.job.claim_token, p_ok: true, p_error: null, p_retry: false }]);
  assertEquals(w.failed, []);
  noLeak(JSON.stringify(w.logs));
});

Deno.test("B4f 4 imagens: escala 2; a que passa de 1 MB nela vem de novo menor (B26d: 1,5), só ela, e termina", async () => {
  const big = okImages()["1:5"];
  const w = world({ download: (url) => url === big ? { ok: false, codigo: "too_large" } : undefined as never });
  const res = await createHandler(w.deps)(cron());
  assertEquals(await res.json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  assertEquals(w.figmaCalls, [`node ${KEY} 1:2`, "images 1:5,1:13", "images 1:5 @1.5"]);
  assertEquals(w.uploads.length, 2);
  const fin = w.calls.find((c) => c.fn === "finish_figma_import")?.args as Record<string, unknown>;
  assertEquals(String(fin.p_source).includes("__MWIMG_"), false);
  assertEquals(w.failed, []);
});

// B4f2 (Codex, BUG 2): 40 imagens, relógio falso; os 6 downloads de um lote correm juntos (cada um termina em início do
// lote + duração, ou no teto ms com timeout); na escala 2 cada um leva big ms e passa de 1 MB, na escala 1 leva one ms
// B4f3: nodeMs = quanto a leitura do frame leva no relógio falso
function slowWorld(big: number, one: number, attempts = 1, nodeMs = 0) {
  const ids = [...Array(40).keys()].map((i) => `9:${i}`);
  const frame: FigmaNode = {
    id: "1:2",
    name: "email/Lentas",
    type: "FRAME",
    absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 1 },
    children: [{
      id: "8:1",
      name: "S",
      type: "FRAME",
      layoutMode: "VERTICAL",
      children: ids.map((id, i) => ({ id, name: `F${i}`, type: "RECTANGLE", fills: [{ type: "IMAGE" }] })),
    }],
  };
  let t = 0;
  let start = 0;
  const w = world({
    attempts,
    node: () => (t += nodeMs, { ok: true, value: frame }),
    images: () => ({ ok: true, value: Object.fromEntries(ids.map((id) => [id, `https://isca-img.local/${id}`])) }),
    now: () => (start = t),
    download: (url, ms) => {
      const scale1 = url.endsWith("?escala=1");
      const took = scale1 ? one : big;
      t = Math.max(t, start + Math.min(took, ms));
      if (took > ms) return { ok: false, codigo: "timeout" };
      return scale1 ? undefined as never : { ok: false, codigo: "too_large" };
    },
  });
  return { ...w, ids, clock: () => t };
}

Deno.test("B4f2 muitas imagens lentas na escala 2: a escala 2 tem janela própria e a importação termina antes dos 55 s", async () => {
  // B4 (só escala 1): 7 lotes de 2 s = 14 s; B4f: 7 lotes de 8 s na escala 2 estouram o prazo em toda tentativa
  const w = slowWorld(8_000, 2_000);
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  assert(w.clock() < 55_000, String(w.clock()));
  assertEquals(w.figmaCalls, [`node ${KEY} 1:2`, `images ${w.ids.join(",")}`, `images ${w.ids.join(",")} @1`]);
  assertEquals(w.uploads.length, 40);
  assertEquals(w.failed, []);
});

Deno.test("B4f2 na repetição pela fila, só escala 1: termina sempre que a B4 terminaria", async () => {
  // B4: 7 lotes de 7 s na escala 1 = 49 s, dentro do prazo. A 1ª tentativa gasta a janela da escala 2 e volta para a
  // fila; a 2ª vai direto à escala 1, como a B4, e termina
  const first = slowWorld(8_000, 7_000);
  assertEquals(await (await createHandler(first.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 0, retentar: 1 });
  const second = slowWorld(8_000, 7_000, 2);
  assertEquals(await (await createHandler(second.deps)(cron())).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  assert(second.clock() < 55_000, String(second.clock()));
  assertEquals(second.figmaCalls, [`node ${KEY} 1:2`, `images ${second.ids.join(",")} @1`]);
  assertEquals(second.uploads.length, 40);
});

// B4f3 (meta de 30 s): a escala 2 só com o frame lido em até 10 s, e com janela de 8 s
Deno.test("B4f3 frame lido em 12 s: sem escala 2, direto à escala 1, e termina antes de 30 s", async () => {
  const w = slowWorld(8_000, 2_000, 1, 12_000);
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  assertEquals(w.figmaCalls, [`node ${KEY} 1:2`, `images ${w.ids.join(",")} @1`]);
  assert(w.clock() < 30_000, String(w.clock()));
  assertEquals(w.uploads.length, 40);
});

Deno.test("B4f3 frame lido em 3 s e escala 2 lenta: a janela corta em 8 s e termina antes de 30 s", async () => {
  // a 1ª rodada da escala 2 leva os 8 s da janela; o resto vai para a escala 1 (7 lotes de 2 s)
  const w = slowWorld(8_000, 2_000, 1, 3_000);
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  assertEquals(w.figmaCalls, [`node ${KEY} 1:2`, `images ${w.ids.join(",")}`, `images ${w.ids.join(",")} @1`]);
  assert(w.clock() < 30_000, String(w.clock()));
  assertEquals(w.uploads.length, 40);
});

Deno.test("B4f3 skipped (pedido apagado): o job fecha done e o código da tentativa anterior fica guardado", async () => {
  const w = world({ gone: true, attempts: 3, lastError: "falha: rate_limit" });
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 0, retentar: 0 });
  assertEquals(w.finishJob(), [{ p_id: 7, p_claim_token: w.job.claim_token, p_ok: true, p_error: null, p_retry: false }]);
  assertEquals(w.kept, [[7, WS, "falha: rate_limit"]]);
  assertEquals(w.figmaCalls, []);
  // sem tentativa anterior com falha, nada a guardar
  const clean = world({ gone: true });
  await createHandler(clean.deps)(cron());
  assertEquals(clean.kept, []);
  noLeak(JSON.stringify(w.logs));
});

Deno.test("o HTML gravado é o da mesma montagem do editor (MJML → limpeza → variáveis → texto)", async () => {
  const w = world();
  await createHandler(w.deps)(cron());
  const fin = w.calls.find((c) => c.fn === "finish_figma_import")?.args as Record<string, unknown>;
  const built = await buildTemplate({ assetBase: ASSETS, customFields: () => Promise.resolve([]) }, "blocks",
    String(fin.p_source));
  if ("refusal" in built) throw new Error("recusado");
  assertEquals([fin.p_html, fin.p_text], [built.html, built.text]);
});

Deno.test("chamada direta: sem login 401, corpo inválido 400, pedido de fora 404, papel 403, sem job 202, com job 200", async () => {
  assertEquals((await createHandler(world().deps)(direct({ import_id: IMP }, ""))).status, 401);
  assertEquals((await createHandler(world().deps)(direct({ import_id: IMP }, "jwt-ruim"))).status, 401);
  assertEquals((await createHandler(world().deps)(direct({ import_id: "x" }))).status, 400);
  assertEquals((await createHandler(world({ visible: false }).deps)(direct({ import_id: IMP }))).status, 404);
  assertEquals((await createHandler(world({ canEdit: false }).deps)(direct({ import_id: IMP }))).status, 403);
  const none = world({ claim: [] });
  const r202 = await createHandler(none.deps)(direct({ import_id: IMP }));
  assertEquals([r202.status, await r202.json()], [202, { import_id: IMP, processado: false }]);
  const w = world();
  const r = await createHandler(w.deps)(direct({ import_id: IMP, workspace_id: "x" }));
  assertEquals([r.status, await r.json()], [200, { import_id: IMP, processado: true, resultado: "done" }]);
  assertEquals(w.calls.find((c) => c.fn === "claim_figma_import")?.args, { p_import_id: IMP });
});

Deno.test("erros finais: o pedido vira failed com o texto da lista e o job morre sem repetir", async () => {
  const many: FigmaNode = {
    id: "1:2",
    name: "email/Muitas",
    type: "FRAME",
    absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 1 },
    children: [{
      id: "8:1",
      name: "S",
      type: "FRAME",
      layoutMode: "VERTICAL",
      children: [...Array(41).keys()].map((i) => ({ id: `9:${i}`, name: `F${i}`, type: "RECTANGLE", fills: [{ type: "IMAGE" }] })),
    }],
  };
  const badVar: FigmaNode = {
    id: "1:2",
    name: "email/Var",
    type: "FRAME",
    absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 1 },
    children: [{ id: "2:1", name: "T", type: "TEXT", characters: "Oi {{nome_inexistente}}" }],
  };
  const cases: [Opts, string][] = [
    [{ node: () => ({ ok: false, code: "forbidden", status: 403 }) }, MESSAGES.forbidden],
    [{ node: () => ({ ok: false, code: "not_found", status: 404 }) }, MESSAGES.notFound],
    [{ node: () => ({ ok: true, value: nodeFrom(fixture("frame-largura"), "1:2") as FigmaNode }) }, MESSAGES.width],
    [{ node: () => ({ ok: true, value: { ...nodeFrom(fixture("frame-nome"), "1:2") as FigmaNode, type: "GROUP" } }) },
      MESSAGES.frameType],
    [{ node: () => ({ ok: true, value: many }) }, MESSAGES.tooManyImages],
    [{ node: () => ({ ok: false, code: "too_large", status: 200 }) }, MESSAGES.tooBig],
    [{ images: () => ({ ok: false, code: "invalid", status: 200 }) }, MESSAGES.images],
    // B26d: a falha de uma imagem diz qual camada e por quê
    [{ download: () => ({ ok: false, codigo: "too_large" }) }, IMAGE_MESSAGES.size("Foto")],
    [{ download: () => ({ ok: false, codigo: "blocked_host" }) }, IMAGE_MESSAGES.host("Foto")],
    [{ download: () => ({ ok: true, status: 200, contentType: "text/html", bytes: new Uint8Array([60, 104]) }) },
      IMAGE_MESSAGES.type("Foto")],
    [{ reserve: () => ({ data: [{ status: "quota" }], error: null }) }, MESSAGES.quota],
    [{ reserve: () => ({ data: null, error: { code: "42501", message: "x" } }) }, MESSAGES.role],
    [{ node: () => ({ ok: true, value: badVar }) }, MESSAGES.refused],
    [{ finish: () => ({ data: null, error: { code: "42501", message: "x" } }) }, MESSAGES.role],
  ];
  for (const [opts, message] of cases) {
    const w = world(opts);
    const res = await createHandler(w.deps)(cron());
    assertEquals(await res.json(), { pegos: 1, feitos: 0, falhas: 1, retentar: 0 }, message);
    assertEquals(w.failed, [message]);
    const fj = w.finishJob();
    assertEquals([fj.length, fj[0].p_ok, fj[0].p_retry], [1, false, false], message);
    assert(/^falha: [a-z0-9_]+$/.test(String(fj[0].p_error)), String(fj[0].p_error));
    noLeak(JSON.stringify(w.logs), JSON.stringify(fj));
  }
});

// B26d: frame de 600 px com as camadas dadas; o Figma devolve uma URL por id
function frameWith(...layers: FigmaNode[]): Opts {
  return {
    node: () => ({
      ok: true,
      value: {
        id: "1:2",
        name: "email/B26d",
        type: "FRAME",
        absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 900 },
        children: [{ id: "8:1", name: "S", type: "FRAME", layoutMode: "VERTICAL", children: layers }],
      },
    }),
    images: (ids) => ({ ok: true, value: Object.fromEntries(ids.map((id) => [id, `https://isca-img.local/${id}`])) }),
  };
}
const solidFill = { type: "SOLID", color: { r: 0.9, g: 0.2, b: 0.1, a: 1 } };
const banner = (o: Partial<FigmaNode> = {}): FigmaNode => ({
  id: "2:1",
  name: "Banner topo",
  type: "RECTANGLE",
  absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 300 },
  fills: [solidFill, { type: "IMAGE" }],
  ...o,
});
const selo: FigmaNode = {
  id: "2:2",
  name: "Selo",
  type: "RECTANGLE",
  absoluteBoundingBox: { x: 0, y: 300, width: 72, height: 65 },
  fills: [{ type: "IMAGE" }],
};

Deno.test("B26d PNG pesado vira JPG que cabe: a camada com fundo opaco sai em JPG; a transparente continua PNG", async () => {
  // o PNG do banner passa de 1 MB em qualquer escala; o JPG cabe
  const w = world({
    ...frameWith(banner(), selo),
    download: (url) => url.includes("2:1") && !url.includes("jpg") ? { ok: false, codigo: "too_large" } : undefined as never,
  });
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  assertEquals(w.figmaCalls, [`node ${KEY} 1:2`, "images 2:1 jpg", "images 2:2"]);
  assertEquals(w.uploads.length, 2);
  const fin = w.calls.find((c) => c.fn === "finish_figma_import")?.args as Record<string, unknown>;
  assertEquals((String(fin.p_source).match(/<mj-image /g) ?? []).length, 2);
  assertEquals(w.failed, []);
});

Deno.test("B26d acima do limite reduz: até 1200 px (800 px começa em 1,5x), depois 1,25x e 1x; só então recusa", async () => {
  const wide = banner({ fills: [{ type: "IMAGE" }], absoluteBoundingBox: { x: 0, y: 0, width: 800, height: 300 } });
  // cabe só em 1x
  const w = world({
    ...frameWith(wide),
    download: (url) => url.endsWith("escala=1") ? undefined as never : { ok: false, codigo: "too_large" },
  });
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  assertEquals(w.figmaCalls, [`node ${KEY} 1:2`, "images 2:1 @1.5", "images 2:1 @1.25", "images 2:1 @1"]);
  // nem em 1x: recusa com o nome da camada
  const no = world({ ...frameWith(wide), download: () => ({ ok: false, codigo: "too_large" }) });
  assertEquals(await (await createHandler(no.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 1, retentar: 0 });
  assertEquals(no.failed, ["A imagem 'Banner topo' passou de 1 MB mesmo comprimida."]);
  assertEquals(no.finishJob()[0].p_error, "falha: imagem_grande");
});

Deno.test("B26d mensagem com o nome da camada: até 40 caracteres, sem quebra de linha, e o log sem o nome", async () => {
  const name = "Banner\ntopo da campanha de aniversário 15 anos da marca";
  const w = world({ ...frameWith(banner({ name })), download: () => ({ ok: false, codigo: "too_large" }) });
  await createHandler(w.deps)(cron());
  assertEquals(w.failed, ["A imagem 'Banner topo da campanha de aniversário 1' passou de 1 MB mesmo comprimida."]);
  assert(w.failed[0].length <= 200);
  assertEquals(JSON.stringify(w.logs).includes("Banner"), false);
});

Deno.test("B26d camada que o Figma não desenha (URL nula): pula a camada e avisa (B26g: sem chamar o Figma de novo)", async () => {
  const nullFoto = (ids: string[]) => ({
    ok: true as const,
    value: Object.fromEntries(ids.map((id) => [id, id === "1:5" ? null : okImages()[id]])),
  });
  const w = world({ images: nullFoto });
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  assertEquals(w.figmaCalls, [`node ${KEY} 1:2`, "images 1:5,1:13"]);
  const fin = w.calls.find((c) => c.fn === "finish_figma_import")?.args as Record<string, unknown>;
  const source = String(fin.p_source);
  // a "Foto" sai do modelo; a outra imagem fica; nenhum marcador sobra
  assertEquals(source.includes('alt="Foto"'), false, source);
  assertEquals((source.match(/<mj-image /g) ?? []).length, 1);
  assertEquals(source.includes("__MWIMG_"), false);
  assertEquals(fin.p_fallback, [
    { id: "1:13", nome: "Logo vetor", motivo: "camada fora da convenção" },
    { id: "1:5", nome: "Foto", motivo: MOTIVO_SEM_IMAGEM },
  ]);
  assertEquals(w.uploads.length, 1);
  assertEquals(w.failed, []);
  // a camada que já estava no aviso (fora da convenção) e também vem sem imagem aparece 1 vez, com o motivo novo
  const both = world({ images: (ids) => ({ ok: true, value: Object.fromEntries(ids.map((id) => [id, null])) }) });
  assertEquals(await (await createHandler(both.deps)(cron())).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  const fin2 = both.calls.find((c) => c.fn === "finish_figma_import")?.args as Record<string, unknown>;
  assertEquals(fin2.p_fallback, [
    { id: "1:5", nome: "Foto", motivo: MOTIVO_SEM_IMAGEM },
    { id: "1:13", nome: "Logo vetor", motivo: MOTIVO_SEM_IMAGEM },
  ]);
  assertEquals([(String(fin2.p_source).match(/<mj-image /g) ?? []).length, both.uploads.length], [0, 0]);
  // na repetição pela fila (só 1x), pula na 1ª chamada
  const again = world({ attempts: 2, images: nullFoto });
  assertEquals(await (await createHandler(again.deps)(cron())).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  assertEquals(again.figmaCalls, [`node ${KEY} 1:2`, "images 1:5,1:13 @1"]);
});

// B26g: o 429 do Figma com o limite do assento (low) ou espera longa falha na hora, com o motivo e o tempo; o log leva os
// cabeçalhos (nunca o token)
const r429 = (retryAfter: number | null, type: string | null, tier: string | null = null) =>
  ({ ok: false as const, code: "rate_limit" as const, status: 429, rate: { retryAfter, type, tier } });
Deno.test("B26g 429 low: falha na hora com o motivo e o tempo; o log com os cabeçalhos", async () => {
  const cases: [Opts, string][] = [
    [{ node: () => r429(172800, "low", "pro") }, "2 dias"],
    [{ node: () => r429(null, "low") }, ""],
    [{ images: () => r429(7200, "low") }, "2 horas"],
    [{ node: () => r429(61, "low") }, "2 minutos"],
  ];
  for (const [opts, tempo] of cases) {
    const w = world(opts);
    assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 1, retentar: 0 }, tempo);
    assertEquals(w.failed, [FIGMA_LIMIT(tempo || null)]);
    assertEquals(w.finishJob()[0].p_retry, false);
    assert(w.failed[0].length <= 200);
    const log = w.logs.find((l) => l.etapa === "figma_429");
    assert(log && "retry_after_s" in log && "limite_tipo" in log && "plano" in log, JSON.stringify(w.logs));
    noLeak(JSON.stringify(w.logs));
  }
  assertEquals(FIGMA_LIMIT("2 dias"),
    "O Figma limitou o acesso desta conta (assento de visualização). Peça um assento Dev ou Full para a conta do token, ou tente de novo em 2 dias.");
  assertEquals(FIGMA_LIMIT(null),
    "O Figma limitou o acesso desta conta (assento de visualização). Peça um assento Dev ou Full para a conta do token, ou tente de novo mais tarde.");
});

Deno.test("B26g 429 high com espera curta (até 30 s, B37) ou sem cabeçalho: repete pela fila, como antes, com o log", async () => {
  for (const opts of [{ node: () => r429(30, "high", "org") }, { node: () => r429(null, null) }, { images: () => r429(1, "high") }] as Opts[]) {
    const w = world(opts);
    assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 0, retentar: 1 });
    assertEquals(w.failed, []);
    // auditoria 15/11: a espera curta continua pela fila (finish_job com retry), sem reagendar
    assertEquals([w.calls.some((c) => c.fn === "reschedule_job"), w.finishJob()[0]?.p_retry], [false, true]);
    assert(w.logs.some((l) => l.etapa === "figma_429" && "retry_after_s" in l), JSON.stringify(w.logs));
  }
});

Deno.test("B26g chamadas ao Figma: 1 GET nodes e 1 GET images por formato, com todos os ids, na mesma escala", async () => {
  // JPG (fundo opaco), PNG de 800 px (1,5x) e PNG de 72 px (2x): antes 4 chamadas (o PNG em 2 escalas), agora 3
  const wide: FigmaNode = { ...selo, id: "2:3", name: "Largo", absoluteBoundingBox: { x: 0, y: 400, width: 800, height: 100 } };
  const w = world(frameWith(banner(), selo, wide));
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  assertEquals(w.figmaCalls, [`node ${KEY} 1:2`, "images 2:1 jpg", "images 2:2,2:3 @1.5"]);
});

Deno.test("erros passageiros repetem pela fila; na 5ª tentativa, failed com o texto genérico", async () => {
  const transient: Opts[] = [
    { node: () => ({ ok: false, code: "rate_limit", status: 429 }) },
    { node: () => ({ ok: false, code: "server", status: 502 }) },
    { node: () => ({ ok: false, code: "network", status: null }) },
    { node: () => ({ ok: false, code: "timeout", status: null }) },
    { images: () => ({ ok: false, code: "rate_limit", status: 429 }) },
    { download: () => ({ ok: false, codigo: "http_error" }) },
    { download: () => ({ ok: false, codigo: "timeout" }) },
    { finish: () => ({ data: null, error: { code: "40001", message: "x" } }) },
  ];
  for (const opts of transient) {
    const w = world(opts);
    assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 0, retentar: 1 });
    assertEquals(w.failed, []);
    assertEquals([w.finishJob()[0].p_ok, w.finishJob()[0].p_retry], [false, true]);
    const last = world({ ...opts, attempts: 5 });
    assertEquals(await (await createHandler(last.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 1, retentar: 0 });
    assertEquals(last.failed, [MESSAGES.generic]);
    assertEquals(last.finishJob()[0].p_retry, false);
  }
});

Deno.test("prazo: sem saldo antes do Figma, o job volta para a fila sem chamar o Figma", async () => {
  let t = 0;
  const w = world({ now: () => (t += 20_000) });
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 0, retentar: 1 });
  assertEquals(w.figmaCalls, []);
});

Deno.test("imagem já no bucket (dedupe): não sobe de novo e usa o mesmo caminho", async () => {
  const w = world({
    reserve: () => ({ data: [{ status: "existing", id: "f0000000-0000-4000-8000-000000000009", path: "z.png", uploaded: true }], error: null }),
  });
  await createHandler(w.deps)(cron());
  assertEquals(w.uploads, []);
  assertEquals(w.calls.filter((c) => c.fn === "email_asset_mark_uploaded").length, 0);
  assert(String(w.calls.find((c) => c.fn === "finish_figma_import")?.args.p_source).includes(`${ASSETS}z.png`));
});

Deno.test("sem token do Figma: o job volta para a fila e o log só tem o código", async () => {
  const w = world();
  w.deps.hasFigmaToken = false;
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 0, retentar: 1 });
  assertEquals(w.figmaCalls, []);
  noLeak(JSON.stringify(w.logs));
});

Deno.test("auditoria 15/11 e B37: 429 high (ou sem tipo) com espera acima de 30 s: reagenda para depois do Retry-After, sem falhar nem gastar tentativa, com o texto da espera no pedido", async () => {
  const now = 1_700_000_000_000;
  const cases: [Opts, number, string][] = [
    [{ node: () => r429(400, "high", "org"), now: () => now }, 400, "7 minutos"],
    [{ images: () => r429(7200, "high"), now: () => now }, 7200, "2 horas"],
    [{ node: () => r429(301, null), now: () => now }, 301, "6 minutos"],
    // B37: de 31 a 300 s também reagenda (antes repetia pela fila e gastava tentativa)
    [{ node: () => r429(120, "high"), now: () => now }, 120, "2 minutos"],
    [{ images: () => r429(31, null), now: () => now }, 31, "1 minuto"],
    [{ node: () => r429(300, "high"), now: () => now }, 300, "5 minutos"],
  ];
  for (const [opts, seconds, tempo] of cases) {
    const w = world(opts);
    assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 0, retentar: 1 }, tempo);
    const r = w.calls.filter((c) => c.fn === "reschedule_job").map((c) => c.args);
    assertEquals(r, [{ p_id: w.job.id, p_claim_token: w.job.claim_token, p_run_at: new Date(now + seconds * 1000).toISOString() }]);
    assertEquals([w.failed, w.finishJob(), w.waiting], [[], [], [`true ${FIGMA_WAIT(tempo)}`]]);
    assert(FIGMA_WAIT(tempo).length <= 200);
    assert(w.logs.some((l) => l.resultado === "reagendado" && l.retry_after_s === seconds), JSON.stringify(w.logs));
    noLeak(JSON.stringify(w.logs));
  }
  assertEquals(FIGMA_WAIT("2 horas"), "O Figma pediu uma pausa nas chamadas desta conta. A importação tenta de novo sozinha em 2 horas.");
  // a reschedule_job falha: repete pela fila (finish_job com retry), sem o texto da espera
  const bad = world({ node: () => r429(400, "high"), rescheduleError: true });
  assertEquals(await (await createHandler(bad.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 0, retentar: 1 });
  assertEquals([bad.finishJob()[0].p_retry, bad.waiting, bad.failed], [true, [], []]);
});

Deno.test("auditoria 15/11: frame com camadas demais falha na hora com o texto claro, sem baixar imagem", async () => {
  const root = okFrame();
  const filler: FigmaNode[] = [...Array(5000).keys()].map((i) => ({ id: `99:${i}`, name: "x", type: "RECTANGLE", visible: false }));
  const w = world({ node: () => ({ ok: true, value: { ...root, children: [...(root.children ?? []), ...filler] } }) });
  assertEquals(await (await createHandler(w.deps)(cron())).json(), { pegos: 1, feitos: 0, falhas: 1, retentar: 0 });
  assertEquals(w.failed, [MESSAGES.tooManyNodes]);
  assertEquals(MESSAGES.tooManyNodes, "O frame tem camadas demais (mais de 5.000). Divida o frame ou junte camadas no Figma e tente de novo.");
  assertEquals([w.finishJob()[0].p_retry, w.uploads.length, w.figmaCalls.length], [false, 0, 1]);
});
