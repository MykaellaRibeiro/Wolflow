import { assert, assertEquals } from "jsr:@std/assert@1";
import { FakeTime } from "jsr:@std/testing@1/time";
import { createWebhookHandler, type WebhookDeps } from "./handler.ts";

const SECRET = "segredo-teste";

async function sign(body: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(SECRET), { name: "HMAC", hash: "SHA-256" }, false, [
    "sign",
  ]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body)));
  return "sha256=" + Array.from(mac, (b) => b.toString(16).padStart(2, "0")).join("");
}

async function post(body: string, signature?: string): Promise<Request> {
  return new Request("http://localhost/mw-ig-webhook", {
    method: "POST",
    headers: { "x-hub-signature-256": signature ?? await sign(body) },
    body,
  });
}

const comment = (id: string) =>
  JSON.stringify({
    object: "instagram",
    entry: [{ id: "ig1", time: 1, changes: [{ field: "comments", value: { id, text: "quero", from: { id: "c1" } } }] }],
  });

// banco falso com o unique (provider, event_id) e (dedupe_key): repetido não volta como inserido
function world(wake: () => Promise<Response>) {
  const events = new Map<string, number>();
  const jobs = new Set<string>();
  const pending: Promise<unknown>[] = [];
  let wakes = 0;
  const deps: WebhookDeps = {
    appSecret: SECRET,
    verifyToken: undefined,
    insertEvents: (rows) => {
      const fresh = rows.filter((r) => !events.has(r.event_id));
      fresh.forEach((r) => events.set(r.event_id, events.size + 1));
      return Promise.resolve({ data: fresh.map((r) => ({ id: events.get(r.event_id)! })), error: null });
    },
    selectEventIds: (eventIds) =>
      Promise.resolve({ data: eventIds.filter((e) => events.has(e)).map((e) => ({ id: events.get(e)! })), error: null }),
    insertJobs: (rows) => {
      const fresh = rows.filter((r) => !jobs.has(r.dedupe_key));
      fresh.forEach((r) => jobs.add(r.dedupe_key));
      return Promise.resolve({ data: fresh.map((_, i) => ({ id: i + 1 })), error: null });
    },
    wake: () => {
      wakes++;
      return wake();
    },
    waitUntil: (p) => pending.push(p),
  };
  return { handler: createWebhookHandler(deps), pending, wakes: () => wakes };
}

Deno.test("jobs novos acordam o worker uma vez; evento duplicado não acorda", async () => {
  const w = world(() => Promise.resolve(new Response("ok")));

  const first = await w.handler(await post(comment("cm1")));
  await Promise.all(w.pending);
  assertEquals(first.status, 200);
  assertEquals(w.wakes(), 1);

  const again = await w.handler(await post(comment("cm1")));
  await Promise.all(w.pending);
  assertEquals(again.status, 200);
  assertEquals(w.wakes(), 1);
});

Deno.test("acordar com HTTP 500 ou exceção: webhook ainda responde 200", async () => {
  for (const wake of [() => Promise.resolve(new Response("erro", { status: 500 })), () => Promise.reject(new TypeError("rede"))]) {
    const w = world(wake);

    const res = await w.handler(await post(comment("cm2")));
    await Promise.all(w.pending);

    assertEquals(res.status, 200);
    assertEquals(w.wakes(), 1);
  }
});

Deno.test("sem assinatura válida: 401 e nada gravado nem acordado", async () => {
  const w = world(() => Promise.resolve(new Response("ok")));

  const res = await w.handler(await post(comment("cm3"), "sha256=00"));

  assertEquals(res.status, 401);
  assertEquals(w.pending.length, 0);
});

// ---- B10a: nunca perder evento, nunca duplicar, entrada pública com teto e prazo, log só com código ----
const BAIT = "maria.souza@exemplo.com https://x.exemplo/?token=EAAGcanario";
const BAIT_RE = /maria|souza|x\.exemplo|token=|EAAG/i;

type Opts = {
  failEvents?: number;
  failJobs?: number;
  wake?: () => Promise<Response>;
  // B10g: as primeiras N gravações de evento confirmam no banco e a resposta se perde (erro de transporte)
  commitThenError?: number;
  // B10g: a gravação do evento (ou do job) nunca responde
  stallEvents?: boolean;
  stallJobs?: boolean;
  // B10g2: a 1ª gravação de evento só confirma no banco quando o orçamento a aborta (a resposta não chega)
  commitOnAbort?: boolean;
  // B10g2: a leitura dos ids dos eventos já gravados nunca responde
  stallSelect?: boolean;
};

// banco falso com os uniques; as primeiras `failEvents` gravações de evento (e `failJobs` de job) falham com isca
function store(opts: Opts = {}) {
  const events = new Map<string, number>();
  const jobs = new Set<string>();
  const pending: Promise<unknown>[] = [];
  let eventCalls = 0;
  let jobCalls = 0;
  // B10g2: hora (do relógio do teste) da última gravação de evento pedida, que é quando o prazo de 10 s começa
  let eventWriteAt = NaN;
  const deps: WebhookDeps = {
    appSecret: SECRET,
    verifyToken: undefined,
    insertEvents: (rows, signal) => {
      eventCalls++;
      eventWriteAt = Date.now();
      if (opts.stallEvents) return new Promise(() => {});
      if (opts.commitOnAbort && eventCalls === 1) {
        return new Promise((_resolve, reject) =>
          signal.addEventListener("abort", () => {
            rows.filter((r) => !events.has(r.event_id)).forEach((r) => events.set(r.event_id, events.size + 1));
            reject(new DOMException("aborted", "AbortError"));
          })
        );
      }
      if (eventCalls <= (opts.failEvents ?? 0)) {
        return Promise.resolve({ data: null, error: { code: "57014", message: `banco caiu ${BAIT}` } });
      }
      const fresh = rows.filter((r) => !events.has(r.event_id));
      fresh.forEach((r) => events.set(r.event_id, events.size + 1));
      if (eventCalls <= (opts.failEvents ?? 0) + (opts.commitThenError ?? 0)) return Promise.reject(new TypeError(`transporte ${BAIT}`));
      return Promise.resolve({ data: fresh.map((r) => ({ id: events.get(r.event_id)! })), error: null });
    },
    selectEventIds: (eventIds) => {
      if (opts.stallSelect) return new Promise(() => {});
      return Promise.resolve({ data: eventIds.filter((e) => events.has(e)).map((e) => ({ id: events.get(e)! })), error: null });
    },
    insertJobs: (rows) => {
      jobCalls++;
      if (opts.stallJobs) return new Promise(() => {});
      if (jobCalls <= (opts.failJobs ?? 0)) return Promise.reject(new TypeError(`rede ${BAIT}`));
      const fresh = rows.filter((r) => !jobs.has(r.dedupe_key));
      fresh.forEach((r) => jobs.add(r.dedupe_key));
      return Promise.resolve({ data: fresh.map((_, i) => ({ id: i + 1 })), error: null });
    },
    wake: opts.wake ?? (() => Promise.resolve(new Response("ok"))),
    waitUntil: (p) => pending.push(p),
  };
  return {
    handler: createWebhookHandler(deps),
    pending,
    events,
    jobs,
    writes: () => eventCalls + jobCalls,
    eventWriteAt: () => eventWriteAt,
    // varredura de órfãos, como manywolf.sweep_orphan_webhook_events: job process_event para evento sem job
    sweep: () => {
      let n = 0;
      for (const id of events.values()) {
        const key = `process_event:${id}`;
        if (!jobs.has(key)) {
          jobs.add(key);
          n++;
        }
      }
      return n;
    },
  };
}

// captura console.log, warn e error durante fn
async function captureLogs<T>(fn: () => Promise<T>): Promise<{ result: T; logs: string }> {
  const lines: string[] = [];
  const saved = { log: console.log, warn: console.warn, error: console.error };
  console.log = console.warn = console.error = (...a: unknown[]) => void lines.push(a.map(String).join(" "));
  try {
    return { result: await fn(), logs: lines.join("\n") };
  } finally {
    Object.assign(console, saved);
  }
}

// corpo em stream que marca se alguém leu
function watched(text: string) {
  let pulled = false;
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      pulled = true;
      controller.enqueue(new TextEncoder().encode(text));
      controller.close();
    },
  }, { highWaterMark: 0 });
  return { body, pulled: () => pulled };
}

Deno.test("B10a: gravação do evento falha → 503; a retransmissão grava; no fim 1 evento e 1 job", async () => {
  const s = store({ failEvents: 1 });
  const { result: first } = await captureLogs(async () => (await s.handler(await post(comment("cm10")))).status);
  assertEquals([first, s.events.size, s.jobs.size], [503, 0, 0]);
  const again = await s.handler(await post(comment("cm10")));
  await Promise.all(s.pending);
  assertEquals([again.status, s.events.size, s.jobs.size], [200, 1, 1]);
});

Deno.test("B10a: o mesmo evento 2 vezes com o banco normal → 200 e 200, 1 evento e 1 job", async () => {
  const s = store();
  const a = await s.handler(await post(comment("cm11")));
  const b = await s.handler(await post(comment("cm11")));
  await Promise.all(s.pending);
  assertEquals([a.status, b.status, s.events.size, s.jobs.size], [200, 200, 1, 1]);
});

Deno.test("B10a: assinatura ausente ou malformada → 401 sem ler o corpo e sem escrita", async () => {
  for (const signature of [null, "sha256=00", "sha1=" + "a".repeat(40), "sha256=" + "z".repeat(64), "abc"]) {
    const s = store();
    const w = watched(comment("cm12"));
    const headers: Record<string, string> = {};
    if (signature !== null) headers["x-hub-signature-256"] = signature;
    const { result: res } = await captureLogs(() =>
      s.handler(new Request("http://localhost/mw-ig-webhook", { method: "POST", headers, body: w.body }))
    );
    assertEquals([res.status, w.pulled(), s.writes()], [401, false, 0], String(signature));
  }
});

Deno.test("B10a: corpo assinado acima de 1 MB → 413 sem escrita", async () => {
  const s = store();
  const big = JSON.stringify({ ...JSON.parse(comment("cm13")), pad: "x".repeat(1_048_576) });
  const { result: res } = await captureLogs(async () => await s.handler(await post(big)));
  assertEquals([res.status, s.writes()], [413, 0]);
});

Deno.test("B10a: corpo que nunca termina → 408 dentro do prazo de 60 s, sem escrita", async () => {
  using time = new FakeTime();
  const s = store();
  let sent = false;
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (sent) return new Promise<void>(() => {});
      sent = true;
      controller.enqueue(new Uint8Array([0x7b]));
    },
  });
  const started = Date.now();
  const pending = s.handler(new Request("http://localhost/mw-ig-webhook", {
    method: "POST",
    headers: { "x-hub-signature-256": "sha256=" + "a".repeat(64) },
    body,
  }));
  let res: Response | null = null;
  pending.then((r) => (res = r));
  for (let i = 0; i < 1_200 && res === null; i++) await time.tickAsync(100);
  assert(res !== null, "a resposta não saiu em 120 s");
  assert(Date.now() - started <= 60_100, `resposta aos ${Date.now() - started} ms`);
  assertEquals([(res as Response).status, s.writes()], [408, 0]);
});

Deno.test("B10a: erro do banco e da rede com iscas → o log só tem etapa e código", async () => {
  const cases: Opts[] = [{ failEvents: 1 }, { failJobs: 1 }, { wake: () => Promise.reject(new TypeError(`rede ${BAIT}`)) }];
  for (const opts of cases) {
    const s = store(opts);
    const { logs } = await captureLogs(async () => {
      await s.handler(await post(comment("cm14")));
      await Promise.all(s.pending);
    });
    assert(!BAIT_RE.test(logs), logs);
    assert(/"etapa"/.test(logs), logs);
  }
});

Deno.test("B10a: evento gravado e falha depois (job ou acordar) → continua 200", async () => {
  const jobsFail = store({ failJobs: 1 });
  const { result: a } = await captureLogs(async () => (await jobsFail.handler(await post(comment("cm15")))).status);
  // o evento ficou gravado: a varredura de órfãos (sweep_orphan_webhook_events) cria o job
  assertEquals([a, jobsFail.events.size, jobsFail.jobs.size], [200, 1, 0]);
  const wakeFails = store({ wake: () => Promise.resolve(new Response("erro", { status: 500 })) });
  const { result: b } = await captureLogs(async () => {
    const status = (await wakeFails.handler(await post(comment("cm16")))).status;
    await Promise.all(wakeFails.pending);
    return status;
  });
  assertEquals([b, wakeFails.events.size, wakeFails.jobs.size], [200, 1, 1]);
});

// ---- B10g: HMAC nos bytes recebidos, orçamento de 10 s na gravação, confirmação perdida, lote misto e varredura ----
async function signBytes(bytes: Uint8Array): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(SECRET), { name: "HMAC", hash: "SHA-256" }, false, [
    "sign",
  ]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, bytes as Uint8Array<ArrayBuffer>));
  return "sha256=" + Array.from(mac, (b) => b.toString(16).padStart(2, "0")).join("");
}
const concat = (...parts: Uint8Array[]) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let o = 0;
  for (const p of parts) {
    out.set(p, o);
    o += p.length;
  }
  return out;
};
const enc = (s: string) => new TextEncoder().encode(s);
const postBytes = (bytes: Uint8Array, signature: string) =>
  new Request("http://localhost/mw-ig-webhook", { method: "POST", headers: { "x-hub-signature-256": signature }, body: bytes as Uint8Array<ArrayBuffer> });
// comentário com um byte UTF-8 inválido (0xFF) dentro do texto
const invalidUtf8 = (id: string) =>
  concat(
    enc(`{"object":"instagram","entry":[{"id":"ig1","time":1,"changes":[{"field":"comments","value":{"id":"${id}","text":"q`),
    new Uint8Array([0xff]),
    enc(`","from":{"id":"c1"}}}]}]}`),
  );
const BOM = new Uint8Array([0xef, 0xbb, 0xbf]);

Deno.test("B10g: a HMAC é conferida nos bytes recebidos (corpo com BOM e com UTF-8 inválido assinados pela Meta)", async () => {
  for (const [label, bytes] of [["BOM", concat(BOM, enc(comment("cm20")))], ["UTF-8 inválido", invalidUtf8("cm21")]] as const) {
    const s = store();
    const { result: res } = await captureLogs(async () => await s.handler(postBytes(bytes, await signBytes(bytes))));
    await Promise.all(s.pending);
    assertEquals([res.status, s.events.size, s.jobs.size], [200, 1, 1], label);
  }
});

Deno.test("B10g: assinatura do texto normalizado não vale para bytes diferentes (BOM)", async () => {
  const s = store();
  const bytes = concat(BOM, enc(comment("cm22")));
  // assinatura sobre o texto sem o BOM, como o TextDecoder o deixaria
  const { result: res } = await captureLogs(async () => await s.handler(postBytes(bytes, await sign(comment("cm22")))));
  assertEquals([res.status, s.writes()], [401, 0]);
});

// avança o FakeTime de 100 ms em 100 ms até a resposta sair (no máximo 30 s)
async function settleWebhook(time: FakeTime, pending: Promise<Response>): Promise<Response> {
  let res: Response | null = null;
  pending.then((r) => (res = r));
  for (let i = 0; i < 300 && res === null; i++) await time.tickAsync(100);
  assert(res !== null, "a resposta não saiu em 30 s");
  return res;
}

Deno.test("B10g: gravação do evento parada → 503 em até 10 s; gravação do job parada → 200 em até 10 s (a varredura cria o job)", async () => {
  for (const [label, opts, status, events] of [
    ["evento parado", { stallEvents: true }, 503, 0],
    ["job parado", { stallJobs: true }, 200, 1],
  ] as const) {
    using time = new FakeTime();
    const s = store(opts);
    const req = await post(comment("cm23"));
    const { result: res } = await captureLogs(() => settleWebhook(time, s.handler(req)));
    // B10g2: contado de quando o prazo começa (a gravação do evento), não de antes do handler: a leitura do corpo e a
    // HMAC são async de verdade e o relógio falso andava 1 ou 2 passos nelas (10.200 ms em rodadas isoladas)
    const elapsed = Date.now() - s.eventWriteAt();
    assert(elapsed <= 10_100, `${label}: resposta aos ${elapsed} ms do início do prazo`);
    assertEquals([res.status, s.events.size, s.jobs.size], [status, events, 0], label);
  }
});

Deno.test("B10g: com o banco normal, o p95 da resposta fica abaixo de 1 s", async () => {
  const s = store();
  const times: number[] = [];
  for (let i = 0; i < 20; i++) {
    const req = await post(comment(`cm-p95-${i}`));
    const t0 = performance.now();
    await captureLogs(() => s.handler(req));
    times.push(performance.now() - t0);
  }
  await Promise.all(s.pending);
  times.sort((a, b) => a - b);
  assert(times[Math.ceil(0.95 * times.length) - 1] < 1_000, `p95 ${times[18]} ms`);
  assertEquals([s.events.size, s.jobs.size], [20, 20]);
});

// B10g2 (Codex na B10g, handler.ts:168): a retransmissão de um evento já gravado cria o job dele na hora, pela mesma
// dedupe_key, sem esperar a varredura
Deno.test("B10g2: commit seguido de erro de transporte → 503; a retransmissão dá 200 e o job já existe, sem varredura", async () => {
  const s = store({ commitThenError: 1 });
  const first = await captureLogs(async () => (await s.handler(await post(comment("cm24")))).status);
  assertEquals([first.result, s.events.size, s.jobs.size], [503, 1, 0]);
  const again = await captureLogs(async () => {
    const status = (await s.handler(await post(comment("cm24")))).status;
    await Promise.all(s.pending);
    return status;
  });
  assertEquals([again.result, s.events.size, [...s.jobs]], [200, 1, [`process_event:${[...s.events.values()][0]}`]]);
  // a varredura, se rodar depois, não cria outro
  assertEquals([s.sweep(), s.jobs.size], [0, 1]);
});

Deno.test("B10g2: gravação que confirma depois do aborto (503) e 2 reenvios ao mesmo tempo → 1 evento e 1 job", async () => {
  using time = new FakeTime();
  const s = store({ commitOnAbort: true });
  const { result: first } = await captureLogs(async () => await settleWebhook(time, s.handler(await post(comment("cm27")))));
  assertEquals([first.status, s.events.size, s.jobs.size], [503, 1, 0]);
  const { result: both } = await captureLogs(async () => {
    const reqs = [await post(comment("cm27")), await post(comment("cm27"))];
    return await Promise.all(reqs.map((r) => s.handler(r)));
  });
  await Promise.all(s.pending);
  assertEquals([both.map((r) => r.status), s.events.size, [...s.jobs]], [[200, 200], 1, [`process_event:${[...s.events.values()][0]}`]]);
});

Deno.test("B10g2: lote misto com 1 evento órfão antigo e 1 evento novo → 1 job para cada, sem varredura", async () => {
  // o órfão: evento gravado e job recusado (200; antes desta etapa só a varredura criaria o job)
  const s = store({ failJobs: 1 });
  await captureLogs(async () => await s.handler(await post(comment("cm28"))));
  assertEquals([s.events.size, s.jobs.size], [1, 0]);
  const batch = JSON.stringify({
    object: "instagram",
    entry: [
      { id: "ig1", time: 1, changes: [{ field: "comments", value: { id: "cm28", text: "quero", from: { id: "c1" } } }] },
      { id: "ig1", time: 2, changes: [{ field: "comments", value: { id: "cm29", text: "quero", from: { id: "c2" } } }] },
    ],
  });
  const { result: res } = await captureLogs(async () => await s.handler(await post(batch)));
  await Promise.all(s.pending);
  assertEquals([res.status, s.events.size, [...s.jobs].sort()], [200, 2, ["process_event:1", "process_event:2"]]);
  assertEquals(s.sweep(), 0);
});

Deno.test("B10g2: leitura dos eventos já gravados parada → 200 dentro dos 10 s, como antes (a varredura cobre)", async () => {
  using time = new FakeTime();
  const s = store({ failJobs: 1, stallSelect: true });
  await captureLogs(async () => await s.handler(await post(comment("cm30"))));
  const req = await post(comment("cm30"));
  const { result: res } = await captureLogs(() => settleWebhook(time, s.handler(req)));
  const elapsed = Date.now() - s.eventWriteAt();
  assert(elapsed <= 10_100, `resposta aos ${elapsed} ms do início do prazo`);
  assertEquals([res.status, s.events.size, s.jobs.size], [200, 1, 0]);
  assertEquals([s.sweep(), s.jobs.size], [1, 1]);
});

// Nota do Codex na B10g: tirar o .abortSignal(signal) de uma chamada ao banco no index.ts não era pego. O index.ts sobe
// o servidor ao ser importado, então a conferência é no código: toda chamada ao banco termina com o signal do orçamento
Deno.test("B10g2: toda chamada ao banco no index.ts leva o abortSignal do orçamento", async () => {
  const src = (await Deno.readTextFile(new URL("./index.ts", import.meta.url))).replaceAll("\r\n", "\n");
  const calls = [...src.matchAll(/\.from\("(\w+)"\)([\s\S]*?);/g)];
  // B42c: e a leitura de ig_accounts (a conta viva do evento)
  assertEquals(calls.map((c) => c[1]).sort(), ["ig_accounts", "jobs", "webhook_events", "webhook_events"]);
  for (const [, table, chain] of calls) assert(/\.abortSignal\(signal\)\s*$/.test(chain), `${table} sem o abortSignal: ${chain}`);
});

Deno.test("B10g: lote misto (evento já gravado e evento novo no mesmo POST) → 1 evento e 1 job por identidade", async () => {
  const s = store();
  await captureLogs(async () => await s.handler(await post(comment("cm25"))));
  const batch = JSON.stringify({
    object: "instagram",
    entry: [
      { id: "ig1", time: 1, changes: [{ field: "comments", value: { id: "cm25", text: "quero", from: { id: "c1" } } }] },
      { id: "ig1", time: 2, changes: [{ field: "comments", value: { id: "cm26", text: "quero", from: { id: "c2" } } }] },
    ],
  });
  for (let i = 0; i < 2; i++) await captureLogs(async () => await s.handler(await post(batch)));
  await Promise.all(s.pending);
  assertEquals([s.events.size, s.jobs.size, s.sweep()], [2, 2, 0]);
});

// B42c (W100): o evento de conta que não existe mais ou está desconectada não é gravado
function liveWorld(live: (ids: string[]) => Promise<{ data: string[] | null; error: unknown }>) {
  const inserted: string[] = [];
  const asked: string[][] = [];
  const deps: WebhookDeps = {
    appSecret: SECRET,
    verifyToken: undefined,
    liveEntries: (ids) => {
      asked.push(ids);
      return live(ids);
    },
    insertEvents: (rows) => {
      rows.forEach((r) => inserted.push((r.payload as { entry_id: string }).entry_id));
      return Promise.resolve({ data: rows.map((_, i) => ({ id: i + 1 })), error: null });
    },
    selectEventIds: () => Promise.resolve({ data: [], error: null }),
    insertJobs: (rows) => Promise.resolve({ data: rows.map((_, i) => ({ id: i + 1 })), error: null }),
    wake: () => Promise.resolve(new Response("ok")),
    waitUntil: () => {},
  };
  return { handler: createWebhookHandler(deps), inserted, asked };
}
const twoAccounts = JSON.stringify({
  object: "instagram",
  entry: [
    { id: "viva", time: 1, changes: [{ field: "comments", value: { id: "c-v", text: "oi", from: { id: "p1" } } }] },
    { id: "apagada", time: 1, changes: [{ field: "comments", value: { id: "c-a", text: "oi", from: { id: "p2" } } }] },
  ],
});

Deno.test("B42c: só o evento da conta viva é gravado; o da conta que não existe mais é descartado com 200", async () => {
  const w = liveWorld((ids) => Promise.resolve({ data: ids.filter((i) => i === "viva"), error: null }));
  const res = await w.handler(await post(twoAccounts));
  assertEquals(res.status, 200);
  assertEquals(w.inserted, ["viva"]);
  assertEquals(w.asked[0].sort(), ["apagada", "viva"]);
});

Deno.test("B42c: nenhuma conta viva: 200 sem gravar nada", async () => {
  const w = liveWorld(() => Promise.resolve({ data: [], error: null }));
  assertEquals((await w.handler(await post(twoAccounts))).status, 200);
  assertEquals(w.inserted, []);
});

Deno.test("B42c: a leitura das contas falha: grava tudo como antes (a retenção cobre)", async () => {
  const w = liveWorld(() => Promise.resolve({ data: null, error: { code: "57014" } }));
  assertEquals((await w.handler(await post(twoAccounts))).status, 200);
  assertEquals(w.inserted.sort(), ["apagada", "viva"]);
});
