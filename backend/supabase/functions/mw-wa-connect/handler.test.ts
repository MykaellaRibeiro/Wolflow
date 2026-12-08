import { assert, assertEquals } from "jsr:@std/assert@1";
import type { EvolutionResponse } from "./evolution.ts";
import { type BeginResult, createHandler, MSG, type StartResult } from "./handler.ts";

const WS = "11111111-1111-4111-8111-111111111111";
const ACC = "22222222-2222-4222-8222-222222222222";
const INSTANCE = `mw-${ACC}`;
const QR = "data:image/png;base64,iVBORw0KGgo=";
// isca: segredo, telefone e URL em mensagem de erro e em corpo da Evolution; nada disso pode ir para log ou resposta
const BAIT = ["token=segredo", "5581977776666", "https://interno.exemplo.com/caminho"];

type Setup = {
  role?: string | null;
  start?: StartResult | Error;
  begin?: BeginResult | Error;
  finish?: string[];
  create?: EvolutionResponse[];
  connect?: EvolutionResponse[];
  logout?: EvolutionResponse[];
  remove?: EvolutionResponse[];
  now?: () => number;
};

function setup(s: Setup = {}) {
  const calls: string[] = [];
  const starts: [string, string | null][] = [];
  const logs: Record<string, unknown>[] = [];
  // cada chamada consome a próxima resposta da fila
  const evo = (name: string, queue: EvolutionResponse[] = []) => (instance: string) => {
    calls.push(`${name}:${instance}`);
    return Promise.resolve(queue.shift() ?? { status: 500, body: null });
  };
  const handler = createHandler({
    userId: (jwt) => Promise.resolve(jwt === "jwt" ? "user-1" : null),
    role: () => Promise.resolve(s.role === undefined ? "admin" : s.role),
    startConnection: (workspaceId, waAccountId) => {
      starts.push([workspaceId, waAccountId]);
      if (s.start instanceof Error) return Promise.reject(s.start);
      return Promise.resolve(s.start ?? { wa_account_id: ACC, evolution_instance: INSTANCE, result: "created" });
    },
    beginAction: (workspaceId, waAccountId, action) => {
      calls.push(`begin:${action}:${workspaceId}:${waAccountId}`);
      if (s.begin instanceof Error) return Promise.reject(s.begin);
      return Promise.resolve(s.begin ?? { result: "ok", evolution_instance: INSTANCE });
    },
    finishAction: (workspaceId, waAccountId, action, ok) => {
      calls.push(`finish:${action}:${ok}:${workspaceId === WS && waAccountId === ACC}`);
      const fallback = action === "disconnect" ? (ok ? "disconnected" : "cleared") : "removed";
      return Promise.resolve(s.finish?.shift() ?? fallback);
    },
    evolution: {
      create: evo("create", s.create),
      connect: evo("connect", s.connect),
      logout: evo("logout", s.logout),
      remove: evo("delete", s.remove),
    },
    log: (entry) => logs.push(entry),
    now: s.now,
  });
  return { handler, calls, starts, logs };
}

function post(body: unknown, jwt: string | null = "jwt"): Request {
  return new Request("http://local/mw-wa-connect", {
    method: "POST",
    headers: jwt === null ? {} : { authorization: `Bearer ${jwt}` },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

const start = (result: string): StartResult => ({ wa_account_id: ACC, evolution_instance: INSTANCE, result });
const disconnect = { action: "disconnect", workspace_id: WS, wa_account_id: ACC };
const remove = { action: "remove", workspace_id: WS, wa_account_id: ACC };

Deno.test("sem JWT ou JWT inválido: 401 e nada chamado", async () => {
  const s = setup();
  for (const jwt of [null, "outro"]) {
    const res = await s.handler(post({ workspace_id: WS }, jwt));
    assertEquals(res.status, 401);
  }
  assertEquals(s.starts.length, 0);
  assertEquals(s.calls.length, 0);
});

Deno.test("corpo inválido: 400 e nada chamado (ação desconhecida, disconnect e remove sem wa_account_id)", async () => {
  const s = setup();
  for (
    const body of [
      "{",
      "[]",
      { workspace_id: "x" },
      { workspace_id: WS, wa_account_id: "x" },
      {},
      { action: "apagar", workspace_id: WS, wa_account_id: ACC },
      { action: 1, workspace_id: WS },
      { action: "disconnect", workspace_id: WS },
      { action: "remove", workspace_id: WS, wa_account_id: null },
    ]
  ) {
    const res = await s.handler(post(body));
    assertEquals(res.status, 400, JSON.stringify(body));
    assertEquals((await res.json()).error, MSG.invalid);
  }
  assertEquals(s.starts.length, 0);
  assertEquals(s.calls.length, 0);
});

Deno.test("quem não é membro (ou workspace inexistente): 404 nas 3 ações e nada chamado", async () => {
  const s = setup({ role: null });
  for (const body of [{ workspace_id: WS }, disconnect, remove]) {
    const res = await s.handler(post(body));
    assertEquals(res.status, 404, JSON.stringify(body));
    assertEquals(await res.json(), { error: "Workspace não encontrado." });
  }
  assertEquals(s.starts.length, 0);
  assertEquals(s.calls.length, 0);
});

Deno.test("B42: empresa arquivada: 403 com o código workspace_archived nas 3 ações e nada chamado", async () => {
  const s = setup({ role: "workspace_archived" });
  for (const body of [{ workspace_id: WS }, disconnect, remove]) {
    const res = await s.handler(post(body));
    assertEquals(res.status, 403, JSON.stringify(body));
    assertEquals(await res.json(), { error: "Esta empresa está arquivada.", codigo: "workspace_archived" });
  }
  assertEquals(s.starts.length, 0);
  assertEquals(s.calls.length, 0);
});

Deno.test("membro sem ser admin: 403 com o texto de cada ação e nada chamado", async () => {
  for (const role of ["editor", "agent", "viewer"]) {
    const s = setup({ role });
    const connect = await s.handler(post({ workspace_id: WS }));
    assertEquals([connect.status, (await connect.json()).error], [403, "Só o admin do workspace pode conectar um número de WhatsApp."]);
    for (const body of [disconnect, remove]) {
      const res = await s.handler(post(body));
      assertEquals([res.status, (await res.json()).error], [403, "Só o admin do workspace pode gerenciar números de WhatsApp."]);
    }
    assertEquals(s.starts.length, 0);
    assertEquals(s.calls.length, 0);
  }
});

Deno.test("connect explícito igual ao padrão; not_found 404, limit_reached 409 e already_connected 200 sem a Evolution", async () => {
  for (const [result, status] of [["not_found", 404], ["limit_reached", 409], ["already_connected", 200]] as const) {
    for (const body of [{ workspace_id: WS, wa_account_id: ACC }, { action: "connect", workspace_id: WS, wa_account_id: ACC }]) {
      const s = setup({ start: start(result) });
      const res = await s.handler(post(body));
      assertEquals(res.status, status, result);
      assertEquals(s.starts, [[WS, ACC]]);
      assertEquals(s.calls.length, 0);
      if (result === "already_connected") assertEquals(await res.json(), { wa_account_id: ACC, status: "connected" });
      if (result === "limit_reached") assertEquals((await res.json()).error, MSG.limit);
    }
  }
});

Deno.test("conta nova: cria a instância e devolve o QR, que não vai para o log", async () => {
  const s = setup({ create: [{ status: 201, body: { hash: "token", qrcode: { base64: QR } } }] });

  const res = await s.handler(post({ workspace_id: WS }));

  assertEquals(res.status, 200);
  assertEquals(await res.json(), { wa_account_id: ACC, status: "pending_qr", qr: QR });
  assertEquals(s.starts, [[WS, null]]);
  assertEquals(s.calls, [`create:${INSTANCE}`]);
  assertEquals(JSON.stringify(s.logs).includes(QR), false);
  assertEquals(JSON.stringify(s.logs).includes("token"), false);
});

Deno.test("conta existente: QR novo pelo connect; instância que sumiu (404) é recriada", async () => {
  const s1 = setup({ start: start("pending"), connect: [{ status: 200, body: { base64: QR, count: 1 } }] });
  const res1 = await s1.handler(post({ workspace_id: WS, wa_account_id: ACC }));
  assertEquals(res1.status, 200);
  assertEquals((await res1.json()).qr, QR);
  assertEquals(s1.calls, [`connect:${INSTANCE}`]);

  const s2 = setup({
    start: start("reconnecting"),
    connect: [{ status: 404, body: null }],
    create: [{ status: 201, body: { qrcode: { base64: QR } } }],
  });
  const res2 = await s2.handler(post({ workspace_id: WS, wa_account_id: ACC }));
  assertEquals(res2.status, 200);
  assertEquals(s2.calls, [`connect:${INSTANCE}`, `create:${INSTANCE}`]);
});

Deno.test("reconectar com a instância ainda logada: logout e connect de novo", async () => {
  const s = setup({
    start: start("reconnecting"),
    connect: [
      { status: 200, body: { instance: { instanceName: INSTANCE, state: "open" } } },
      { status: 200, body: { base64: QR } },
    ],
    logout: [{ status: 200, body: { status: "SUCCESS" } }],
  });

  const res = await s.handler(post({ workspace_id: WS, wa_account_id: ACC }));

  assertEquals(res.status, 200);
  assertEquals((await res.json()).qr, QR);
  assertEquals(s.calls, [`connect:${INSTANCE}`, `logout:${INSTANCE}`, `connect:${INSTANCE}`]);
});

Deno.test("Evolution fora ou sem QR: 502 com o id da conta para tentar de novo, sem retry na chamada", async () => {
  for (const create of [{ status: null, body: null }, { status: 500, body: null }, { status: 201, body: { qrcode: {} } }]) {
    const s = setup({ create: [create] });
    const res = await s.handler(post({ workspace_id: WS }));
    assertEquals(res.status, 502);
    assertEquals((await res.json()).wa_account_id, ACC);
    assertEquals(s.calls.length, 1);
  }
});

Deno.test("disconnect: logout 2xx, 400 (não conectada) e 404 (não existe) desconectam; ordem begin, logout, finish", async () => {
  for (const status of [200, 400, 404]) {
    const s = setup({ logout: [{ status, body: null }] });
    const res = await s.handler(post(disconnect));
    assertEquals(res.status, 200, String(status));
    assertEquals(await res.json(), { wa_account_id: ACC, status: "disconnected" });
    assertEquals(s.calls, [`begin:disconnect:${WS}:${ACC}`, `logout:${INSTANCE}`, "finish:disconnect:true:true"]);
  }
});

Deno.test("disconnect: Evolution falhou (5xx, rede, 401, 403): 502, o finish só limpa a marca, sem retry", async () => {
  for (const status of [500, 503, null, 401, 403]) {
    const s = setup({ logout: [{ status, body: { message: BAIT.join(" ") } }] });
    const res = await s.handler(post(disconnect));
    assertEquals(res.status, 502, String(status));
    const text = await res.text();
    assertEquals(JSON.parse(text), { error: "Não foi possível desconectar agora. Tente de novo." });
    assertEquals(s.calls, [`begin:disconnect:${WS}:${ACC}`, `logout:${INSTANCE}`, "finish:disconnect:false:true"]);
    assert(s.logs.some((l) => l.etapa === "logout" && l.status === status));
    for (const b of BAIT) assert(![text, JSON.stringify(s.logs)].some((t) => t.includes(b)), `contém ${b}`);
  }
});

Deno.test("disconnect: já desconectado 409 e número sumido 404, sem chamar a Evolution", async () => {
  const s1 = setup({ begin: { result: "already_disconnected", evolution_instance: null } });
  const res1 = await s1.handler(post(disconnect));
  assertEquals([res1.status, await res1.json()], [409, { error: "Este número já está desconectado." }]);
  assertEquals(s1.calls, [`begin:disconnect:${WS}:${ACC}`]);

  const s2 = setup({ begin: { result: "not_found", evolution_instance: null } });
  const res2 = await s2.handler(post(disconnect));
  assertEquals([res2.status, await res2.json()], [404, { error: "Número de WhatsApp não encontrado." }]);
  assertEquals(s2.calls, [`begin:disconnect:${WS}:${ACC}`]);

  // removido entre o begin e o finish
  const s3 = setup({ logout: [{ status: 200, body: null }], finish: ["not_found"] });
  const res3 = await s3.handler(post(disconnect));
  assertEquals(res3.status, 404);
});

Deno.test("remove: delete 2xx e 404 removem; resposta removed true; ordem begin, delete, finish", async () => {
  for (const status of [200, 201, 404]) {
    const s = setup({ remove: [{ status, body: null }] });
    const res = await s.handler(post(remove));
    assertEquals(res.status, 200, String(status));
    assertEquals(await res.json(), { wa_account_id: ACC, removed: true });
    assertEquals(s.calls, [`begin:remove:${WS}:${ACC}`, `delete:${INSTANCE}`, "finish:remove:true:true"]);
  }
});

Deno.test("remove: de connected ou pending_qr 409 sem chamar a Evolution; removido de novo 404", async () => {
  const s1 = setup({ begin: { result: "not_disconnected", evolution_instance: null } });
  const res1 = await s1.handler(post(remove));
  assertEquals([res1.status, await res1.json()], [409, { error: "Desconecte o número antes de remover." }]);
  assertEquals(s1.calls, [`begin:remove:${WS}:${ACC}`]);

  const s2 = setup({ begin: { result: "not_found", evolution_instance: null } });
  const res2 = await s2.handler(post(remove));
  assertEquals([res2.status, await res2.json()], [404, { error: "Número de WhatsApp não encontrado." }]);

  // reconectado entre o begin e o finish
  const s3 = setup({ remove: [{ status: 200, body: null }], finish: ["not_disconnected"] });
  const res3 = await s3.handler(post(remove));
  assertEquals(res3.status, 409);
});

Deno.test("remove: Evolution falhou (5xx, rede, 400, 401): 502 sem o finish (o banco não muda)", async () => {
  for (const status of [500, null, 400, 401]) {
    const s = setup({ remove: [{ status, body: { message: BAIT.join(" ") } }] });
    const res = await s.handler(post(remove));
    assertEquals(res.status, 502, String(status));
    const text = await res.text();
    assertEquals(JSON.parse(text), { error: "Não foi possível remover agora. Tente de novo." });
    assertEquals(s.calls, [`begin:remove:${WS}:${ACC}`, `delete:${INSTANCE}`]);
    for (const b of BAIT) assert(![text, JSON.stringify(s.logs)].some((t) => t.includes(b)), `contém ${b}`);
  }
});

Deno.test("isca: erro de banco nas 3 ações vira 500 genérico; o log leva só o código, sem a mensagem", async () => {
  const err = Object.assign(new Error(`falhou com ${BAIT.join(" e ")}`), { code: "57014", details: BAIT.join(" ") });
  for (const [s, body] of [[setup({ start: err }), { workspace_id: WS }], [setup({ begin: err }), disconnect], [setup({ begin: err }), remove]] as const) {
    const res = await s.handler(post(body));
    assertEquals(res.status, 500);
    const text = await res.text();
    assertEquals(JSON.parse(text), { error: "Não foi possível conectar agora. Tente de novo." });
    assert(s.logs.some((l) => JSON.stringify(l).includes("57014")));
    for (const b of BAIT) assert(![text, JSON.stringify(s.logs)].some((t) => t.includes(b)), `contém ${b}`);
    assertEquals(s.calls.filter((c) => !c.startsWith("begin")).length, 0);
  }
});

Deno.test("corpo acima de 1 MB: 413 com o texto, nada chamado (com e sem Content-Length)", async () => {
  const big = JSON.stringify({ ...disconnect, x: "a".repeat(1_048_577) });
  for (const withLength of [true, false]) {
    const s = setup();
    const body = withLength ? big : new ReadableStream<Uint8Array>({
      start(c) {
        c.enqueue(new TextEncoder().encode(big));
        c.close();
      },
    });
    const res = await s.handler(new Request("http://local/mw-wa-connect", {
      method: "POST",
      headers: { authorization: "Bearer jwt" },
      body,
    }));
    assertEquals([res.status, await res.json()], [413, { error: "A requisição passa de 1 MB." }]);
    assertEquals(s.calls.length, 0);
  }
});

Deno.test("prazo vencido (relógio desde a entrada): 408 com o texto, nada chamado", async () => {
  // a entrada lê o relógio em 0; a leitura do corpo já começa no fim do prazo
  let t = 0;
  const s = setup({ now: () => (t++ === 0 ? 0 : 60_000) });
  const res = await s.handler(new Request("http://local/mw-wa-connect", {
    method: "POST",
    headers: { authorization: "Bearer jwt" },
    body: new ReadableStream<Uint8Array>({ pull: () => new Promise(() => {}) }),
  }));
  assertEquals([res.status, await res.json()], [408, { error: "A requisição demorou demais." }]);
  assertEquals(s.calls.length, 0);
});

// 100 MB em pedaços de 64 KB: lido até o fim descartando acima do teto (readJson do _shared), memória viva cresce menos
// de 20 MB. A medida precisa do gc() forçado. B42b (W098): o teste falhava quando rodado sem --v8-flags=--expose-gc (o
// assert exigia a flag; a Edge não tem bug). Agora: com a flag, mede aqui (rss com gc() a cada 16 pedaços); sem ela,
// mede num subprocesso com --expose-gc (heap + external, como a mw-email-template), o que pede --allow-run e
// --allow-read; sem essas permissões, o teste fica ignorado (nunca falha por falta de flag).
const GC = (globalThis as { gc?: () => void }).gc;
const CAN_SPAWN = Deno.permissions.querySync({ name: "run" }).state === "granted" &&
  Deno.permissions.querySync({ name: "read" }).state === "granted";
Deno.test({
  name: "corpo de 100 MB: 413 depois de ler até o fim, memória cresce menos de 20 MB",
  ignore: !GC && !CAN_SPAWN,
  fn: async () => {
    if (!GC) return await memoryInSubprocess();
    const gc = GC;
    const TOTAL = 100 * 1024 * 1024;
    const s = setup();
    let sent = 0;
    let pulls = 0;
    gc();
    const before = Deno.memoryUsage().rss;
    let peak = before;
    const stream = new ReadableStream<Uint8Array>({
      pull(c) {
        if (sent >= TOTAL) return c.close();
        if (++pulls % 16 === 0) {
          gc();
          peak = Math.max(peak, Deno.memoryUsage().rss);
        }
        sent += 65_536;
        c.enqueue(new Uint8Array(65_536).fill(0x20));
      },
    });
    const res = await s.handler(new Request("http://local/mw-wa-connect", {
      method: "POST",
      headers: { authorization: "Bearer jwt" },
      body: stream,
    }));
    gc();
    peak = Math.max(peak, Deno.memoryUsage().rss);
    const growthMb = (peak - before) / 1024 / 1024;
    assertEquals([res.status, sent], [413, TOTAL]);
    await res.body?.cancel();
    assert(growthMb < 20, `memória cresceu ${growthMb.toFixed(1)} MB`);
  },
});

// a mesma medida num processo com --expose-gc (só o handler, com dependências que não chegam a ser chamadas)
async function memoryInSubprocess(): Promise<void> {
  const code = `
    const { createHandler } = await import(${JSON.stringify(new URL("./handler.ts", import.meta.url).href)});
    const no = () => Promise.reject(new Error("não deveria ser chamado"));
    const handler = createHandler({
      userId: (jwt) => Promise.resolve(jwt === "jwt" ? "user-1" : null),
      role: no, startConnection: no, beginAction: no, finishAction: no,
      evolution: { create: no, connect: no, logout: no, remove: no },
      log: () => {},
    });
    const TOTAL = 100 * 1024 * 1024;
    const live = () => { const m = Deno.memoryUsage(); return m.heapUsed + m.external; };
    gc();
    const base = live();
    let peak = 0;
    let sent = 0;
    let pulls = 0;
    const body = new ReadableStream({
      pull(c) {
        if (sent >= TOTAL) return c.close();
        if (++pulls % 16 === 0) { gc(); peak = Math.max(peak, live() - base); }
        sent += 65536;
        c.enqueue(new Uint8Array(65536).fill(0x20));
      },
    });
    const res = await handler(new Request("http://local/mw-wa-connect", {
      method: "POST", headers: { authorization: "Bearer jwt" }, body,
    }));
    await res.body?.cancel();
    gc();
    peak = Math.max(peak, live() - base);
    console.log(JSON.stringify({ status: res.status, sent, peakMb: peak / 1048576 }));
  `;
  const out = await new Deno.Command(Deno.execPath(), {
    args: ["eval", "--v8-flags=--expose-gc", code],
    stdout: "piped",
    stderr: "piped",
  }).output();
  assert(out.success, new TextDecoder().decode(out.stderr));
  const r = JSON.parse(new TextDecoder().decode(out.stdout).trim().split("\n").pop()!);
  assertEquals([r.status, r.sent], [413, 100 * 1024 * 1024]);
  assert(r.peakMb < 20, `memória viva cresceu ${r.peakMb.toFixed(1)} MB`);
}

Deno.test("OPTIONS 204 e GET 405", async () => {
  const s = setup();
  assertEquals((await s.handler(new Request("http://local/mw-wa-connect", { method: "OPTIONS" }))).status, 204);
  assertEquals((await s.handler(new Request("http://local/mw-wa-connect"))).status, 405);
});
