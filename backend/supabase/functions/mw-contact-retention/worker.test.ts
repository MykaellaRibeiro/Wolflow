// deno test supabase/functions/mw-contact-retention/
import { assert, assertEquals } from "jsr:@std/assert@1";
import { FakeTime } from "jsr:@std/testing@1/time";
import { BATCH, CALL_MAX_MS, createHandler, DEADLINE_MS, type Deps, type RpcResult, secretMatches } from "./worker.ts";

const SECRET = "mw-cron-SEGREDO-de-teste";
const W1 = "11111111-1111-4111-8111-111111111111";
const W2 = "22222222-2222-4222-8222-222222222222";
const I1 = "aaaaaaaa-0000-4000-8000-000000000001";
const I2 = "aaaaaaaa-0000-4000-8000-000000000002";
const I3 = "aaaaaaaa-0000-4000-8000-000000000003";
// iscas: nada disto pode ir para o log nem para a resposta
const BAIT = "isca-pessoa@cliente.com.br";

type Item = { kind: string; workspace_id: string; import_id: string };

// L.17b: chamada que só responde em 60 s, ou antes se o prazo dela abortar (como o fetch com signal; o supabase-js
// devolve o abort como error, o fetch do Storage rejeita)
const SLOW_MS = 60_000;
function slow<T>(signal: AbortSignal, value: T, onAbort: (reason: unknown) => T | Promise<T>): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => resolve(value), SLOW_MS);
    signal.addEventListener("abort", () => {
      clearTimeout(timer);
      Promise.resolve().then(() => onAbort(signal.reason)).then(resolve, reject);
    }, { once: true });
  });
}
const ABORTED: RpcResult = { data: null, error: { code: "20", name: "AbortError", message: `abortado ${BAIT}` } };

type Opts = {
  pending?: Item[];
  failPaths?: string[];
  doneError?: boolean;
  dueError?: boolean;
  // L.17b: lentas (60 s); done que falha só na 1ª vez para estes ids; relógio do Date (FakeTime) no lugar do +10 ms
  slowPaths?: string[];
  slowDue?: boolean;
  slowDone?: boolean;
  doneFailOnce?: string[];
  dateClock?: boolean;
};

// banco falso: a due devolve o que ainda está pendente (sem marca ou na fila); o done tira de pendente
function world(opts: Opts = {}) {
  const pending = [...(opts.pending ?? [])];
  const calls: string[] = [];
  const logs: string[] = [];
  const failedOnce = new Set<string>();
  let t = 1_000_000;
  // hora (relógio do teste) do 1º now() do handler: o início dele, depois da conferência do segredo
  let startedAt: number | null = null;
  const deps: Deps = {
    cronSecret: SECRET,
    rpc(fn, args, signal): Promise<RpcResult> {
      calls.push(`rpc:${fn}`);
      if (fn === "contact_import_retention_due") {
        if (opts.dueError) return Promise.resolve({ data: null, error: { code: "XX000", message: `falha ${BAIT}` } });
        const due = { data: pending.slice(0, Number(args.p_limit)), error: null };
        return opts.slowDue ? slow(signal, due, () => ABORTED) : Promise.resolve(due);
      }
      if (fn === "contact_import_retention_done") {
        calls.push(`done:${args.p_kind}:${args.p_import_id}`);
        if (opts.doneError) return Promise.resolve({ data: null, error: { code: "XX000", message: `falha ${BAIT}` } });
        const id = String(args.p_import_id);
        if (opts.doneFailOnce?.includes(id) && !failedOnce.has(id)) {
          failedOnce.add(id);
          return Promise.resolve({ data: null, error: { code: "57014", message: `falha ${BAIT}` } });
        }
        if (opts.slowDone) return slow(signal, { data: "applied", error: null }, () => ABORTED);
        const i = pending.findIndex((p) => p.import_id === args.p_import_id && p.workspace_id === args.p_workspace_id);
        if (i >= 0) pending.splice(i, 1);
        return Promise.resolve({ data: i >= 0 ? "applied" : "gone", error: null });
      }
      return Promise.resolve({ data: null, error: { code: "PGRST202", message: `sem ${fn}` } });
    },
    removeObject(path, signal) {
      calls.push(`remove:${path}`);
      if (opts.failPaths?.includes(path)) return Promise.reject(new Error(`Storage caiu em ${path} ${BAIT}`));
      if (opts.slowPaths?.includes(path)) {
        return slow(signal, undefined, (reason) => Promise.reject(reason));
      }
      return Promise.resolve();
    },
    log: (level, entry) => logs.push(`${level} ${JSON.stringify(entry)}`),
    now: opts.dateClock ? () => (startedAt ??= Date.now(), Date.now()) : () => (t += 10),
  };
  const post = (secret?: string, method = "POST") =>
    createHandler(deps)(new Request("https://x.supabase.co/functions/v1/mw-contact-retention", {
      method,
      headers: secret === undefined ? {} : { "x-mw-cron-secret": secret },
      body: method === "POST" ? "{}" : undefined,
    }));
  return { deps, post, calls, logs, pending, startedAt: () => startedAt };
}

const path = (w: string, i: string) => `${w}/${i}/source.csv`;

Deno.test("segredo errado, ausente ou vazio: 401 sem chamar o banco nem o Storage; GET 405", async () => {
  for (const given of [undefined, "", "outro", SECRET + "x"]) {
    const w = world({ pending: [{ kind: "csv", workspace_id: W1, import_id: I1 }] });
    assertEquals((await w.post(given)).status, 401);
    assertEquals(w.calls.length, 0);
  }
  const g = world();
  assertEquals((await g.post(SECRET, "GET")).status, 405);
  assertEquals(await secretMatches(SECRET, SECRET), true);
  assertEquals(await secretMatches("", SECRET), false);
});

Deno.test("apaga o objeto e só depois grava a marca (csv) ou tira a fila (preview); 2ª execução apaga 0", async () => {
  const w = world({
    pending: [
      { kind: "preview", workspace_id: W1, import_id: I1 },
      { kind: "csv", workspace_id: W2, import_id: I2 },
    ],
  });
  const res = await w.post(SECRET);
  const body = await res.json();
  assertEquals([res.status, body.csv, body.previas, body.falhas], [200, 1, 1, 0]);
  assertEquals(w.calls, [
    "rpc:contact_import_retention_due",
    `remove:${path(W1, I1)}`,
    "rpc:contact_import_retention_done",
    `done:preview:${I1}`,
    `remove:${path(W2, I2)}`,
    "rpc:contact_import_retention_done",
    `done:csv:${I2}`,
  ]);
  // 2ª execução: nada pendente, nada apagado
  w.calls.length = 0;
  const again = await (await w.post(SECRET)).json();
  assertEquals([again.csv, again.previas, again.falhas], [0, 0, 0]);
  assertEquals(w.calls, ["rpc:contact_import_retention_due"]);
});

Deno.test("Storage falha: nada é marcado para aquele item, os outros seguem; o log só tem o código (isca)", async () => {
  const w = world({
    pending: [
      { kind: "csv", workspace_id: W1, import_id: I1 },
      { kind: "preview", workspace_id: W1, import_id: I2 },
    ],
    failPaths: [path(W1, I1)],
  });
  const body = await (await w.post(SECRET)).json();
  assertEquals([body.csv, body.previas, body.falhas], [0, 1, 1]);
  assertEquals(w.calls.includes(`done:csv:${I1}`), false);
  assertEquals(w.calls.includes(`done:preview:${I2}`), true);
  // o item que falhou continua pendente para a próxima execução
  assertEquals(w.pending.map((p) => p.import_id), [I1]);
  const logs = w.logs.join("\n");
  assert(logs.includes("storage_remove") && logs.includes("\"codigo\""), logs);
  for (const bait of [BAIT, I1, W1, "source.csv", "Storage caiu"]) assertEquals(logs.includes(bait), false, bait);
  assertEquals(JSON.stringify(body).includes(BAIT), false);
});

Deno.test("done com erro e due com erro: só o código no log; due com erro responde 500 sem apagar", async () => {
  const d = world({ pending: [{ kind: "csv", workspace_id: W1, import_id: I1 }], doneError: true });
  const body = await (await d.post(SECRET)).json();
  assertEquals([body.csv, body.falhas], [0, 1]);
  assertEquals(d.logs.join("\n").includes(BAIT), false);
  const e = world({ dueError: true });
  const res = await e.post(SECRET);
  assertEquals(res.status, 500);
  assertEquals(e.calls.some((c) => c.startsWith("remove:")), false);
  const logs = e.logs.join("\n");
  assert(logs.includes("XX000"));
  assertEquals(logs.includes(BAIT), false);
});

Deno.test("item fora do formato (tipo, uuid, caminho): ignorado e contado, sem apagar nada", async () => {
  const w = world({
    pending: [
      { kind: "outro", workspace_id: W1, import_id: I1 },
      { kind: "csv", workspace_id: "../../x", import_id: I2 },
      { kind: "csv", workspace_id: W1, import_id: `${I3}/../y` },
    ],
  });
  const body = await (await w.post(SECRET)).json();
  assertEquals([body.invalidos, body.csv, body.previas], [3, 0, 0]);
  assertEquals(w.calls.some((c) => c.startsWith("remove:")), false);
});

Deno.test("rodadas: com lote cheio pede de novo; para quando a rodada não apaga nada", async () => {
  const many: Item[] = Array.from({ length: BATCH + 3 }, (_, i) => ({
    kind: "csv",
    workspace_id: W1,
    import_id: `aaaaaaaa-0000-4000-8000-${String(i).padStart(12, "0")}`,
  }));
  const w = world({ pending: many });
  const body = await (await w.post(SECRET)).json();
  assertEquals([body.csv, body.rodadas], [BATCH + 3, 2]);
  // tudo falhando: uma rodada só
  const f = world({ pending: many.slice(0, 2), failPaths: many.slice(0, 2).map((m) => path(m.workspace_id, m.import_id)) });
  const fb = await (await f.post(SECRET)).json();
  assertEquals([fb.rodadas, fb.falhas], [1, 2]);
});

// ---------- L.17b: prazo por chamada (Codex na 3c1058c) ----------

// roda o handler com o relógio falso andando de TICK_MS em TICK_MS; devolve a resposta e o tempo decorrido no relógio,
// contado do início do handler (startedAt): a conferência do segredo usa crypto.subtle, que não anda com o relógio
// falso, e sob carga ticks passavam antes de o handler começar (L.17b: 50500 ms medidos com o handler em 50000)
const TICK_MS = 250;
async function drive(
  time: FakeTime,
  run: Promise<Response>,
  startedAt?: () => number | null,
): Promise<{ body: Record<string, number>; status: number; ms: number }> {
  const t0 = Date.now();
  let settled = false;
  const p = run.finally(() => (settled = true));
  while (!settled) await time.tickAsync(TICK_MS);
  const res = await p;
  return { body: await res.json(), status: res.status, ms: Date.now() - (startedAt?.() ?? t0) };
}

const csvItems = (n: number): Item[] =>
  Array.from({ length: n }, (_, i) => ({
    kind: "csv",
    workspace_id: W1,
    import_id: `aaaaaaaa-0000-4000-8000-${String(i + 1).padStart(12, "0")}`,
  }));

Deno.test("L.17b: Storage lento (60 s): responde antes do prazo, nada é marcado; a execução seguinte recupera", async () => {
  using time = new FakeTime(1_000_000);
  const items = csvItems(5);
  const w = world({ pending: items, slowPaths: items.map((i) => path(i.workspace_id, i.import_id)), dateClock: true });
  const r = await drive(time, w.post(SECRET), w.startedAt);
  assertEquals(r.status, 200);
  assert(r.ms <= DEADLINE_MS + TICK_MS && r.ms < 55_000, `${r.ms} ms`);
  assertEquals([r.body.csv, r.body.falhas], [0, 4]);
  assertEquals(w.calls.some((c) => c.startsWith("done:")), false);
  // o 5º não começa: menos de 2 s para o DELETE e 2 s para a marca
  assertEquals(w.calls.filter((c) => c.startsWith("remove:")).length, 4);
  assertEquals(w.pending.length, 5);
  for (const bait of [BAIT, W1, "source.csv"]) assertEquals(w.logs.join("\n").includes(bait), false, bait);
  const next = world({ pending: w.pending, dateClock: true });
  const again = await drive(time, next.post(SECRET));
  assertEquals([again.body.csv, again.body.falhas, next.pending.length], [5, 0, 0]);
});

Deno.test("L.17b: RPC lenta (due e done de 60 s): responde antes do prazo, sem marca falsa; a seguinte recupera", async () => {
  using time = new FakeTime(1_000_000);
  // due lenta: 500 em 15 s, sem Storage
  const d = world({ pending: csvItems(2), slowDue: true, dateClock: true });
  const rd = await drive(time, d.post(SECRET), d.startedAt);
  assertEquals(rd.status, 500);
  assert(rd.ms <= CALL_MAX_MS + TICK_MS, `${rd.ms} ms`);
  assertEquals(d.calls.some((c) => c.startsWith("remove:")), false);
  // done lenta: objeto apagado, marca cortada (e tentada de novo enquanto houver tempo); nada marcado
  const m = world({ pending: csvItems(2), slowDone: true, dateClock: true });
  const rm = await drive(time, m.post(SECRET), m.startedAt);
  assertEquals(rm.status, 200);
  assert(rm.ms <= DEADLINE_MS + TICK_MS && rm.ms < 55_000, `${rm.ms} ms`);
  assertEquals([rm.body.csv, rm.body.falhas, m.pending.length], [0, 2, 2]);
  assertEquals(m.calls.filter((c) => c.startsWith("remove:")).length, 2);
  for (const bait of [BAIT, "abortado"]) assertEquals(m.logs.join("\n").includes(bait), false, bait);
  const next = world({ pending: m.pending, dateClock: true });
  const again = await drive(time, next.post(SECRET));
  assertEquals([again.body.csv, next.pending.length], [2, 0]);
});

Deno.test("L.17b: objeto apagado e marca que falhou: a marca é refeita na mesma execução, sem novo DELETE", async () => {
  const items = csvItems(2);
  const w = world({ pending: items, doneFailOnce: [items[0].import_id] });
  const body = await (await w.post(SECRET)).json();
  assertEquals([body.csv, body.falhas, w.pending.length], [2, 0, 0]);
  const p0 = path(items[0].workspace_id, items[0].import_id);
  assertEquals(w.calls.filter((c) => c === `remove:${p0}`).length, 1);
  assertEquals(w.calls.filter((c) => c === `done:csv:${items[0].import_id}`).length, 2);
  assertEquals(w.logs.join("\n").includes(BAIT), false);
});
