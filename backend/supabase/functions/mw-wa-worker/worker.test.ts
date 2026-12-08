import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  type AccountRow,
  codeOf,
  createHandler,
  DEFAULT_CONFIG,
  type Deps,
  type GroupRow,
  KINDS,
  KINDS_AFTER_FIRST,
  type RpcResult,
  SYNC_STATE_TIMEOUT_MS,
  syncStateConfig,
} from "./worker.ts";
import { LONG_TIMEOUT_MS, TIMEOUT_MS } from "./evolution-groups.ts";

const SECRET = "mw-cron-SEGREDO-de-teste";
const WS = "11111111-1111-4111-8111-111111111111";
const ACC = "22222222-2222-4222-8222-222222222222";
const GID = "33333333-3333-4333-8333-333333333333";
const INSTANCE = `mw-${ACC}`;
const PHONE = "5581988887777";
const GROUP_JID = "120363999999999999@g.us";
const KEY = "CHAVE-GLOBAL-de-teste";
const T0 = 1_800_000_000_000;
// B11e: horário do banco devolvido pela wa_sync_ticket (formato do PostgREST para timestamptz)
const TICKET = "2027-01-15T12:00:00.123456+00:00";
// nada disto pode aparecer no log
const SECRETS = [INSTANCE, PHONE, GROUP_JID, KEY, "TOKEN-DA-INSTANCIA", "Loja Teste", "4455@lid"];
// connectionState open da instância pedida (resposta padrão do fake)
const openBody = { instance: { instanceName: INSTANCE, state: "open" } };
// findGroupInfos do grupo do job, com o nome no prefixo
const info = (participants: unknown, extra: Record<string, unknown> = {}) => ({
  id: GROUP_JID,
  subject: "MW teste 1",
  size: 3,
  participants,
  ...extra,
});
// fetchInstances e fetchProfile do número da conta
const OWNER = `${PHONE}@s.whatsapp.net`;
const mine = (extra: Record<string, unknown> = {}) => ({ name: INSTANCE, ownerJid: OWNER, ...extra });

type Call = { fn: string; args: Record<string, unknown> };
// "prazo": a chamada só termina quando o prazo (evoTimeoutMs) aborta o signal
type Reply = { status: number; body?: unknown } | "rede" | "prazo";
type Setup = {
  kind?: string;
  payload?: Record<string, unknown>;
  account?: Partial<AccountRow> | null;
  group?: Partial<GroupRow> | null;
  // respostas da Evolution por rota (connectionState, fetchAllGroups, findGroupInfos, fetchInstances, fetchProfile,
  // delete), na ordem; connectionState sem resposta própria responde open
  evo?: Record<string, Reply[]>;
  rpc?: Record<string, RpcResult | RpcResult[]>;
  jobs?: number;
  // fila com kinds, na ordem; a claim falsa respeita p_kinds (sem ela, jobs do mesmo kind)
  queue?: string[];
  // MW_WA_SYNC_ONLY_PREFIX; padrão "MW teste" (null: sem o secret)
  prefix?: string | null;
  // quanto o relógio anda a cada chamada à Evolution
  evoMs?: number;
  // B11e: relógio da Edge no início (padrão T0), para o relógio atrasado ou adiantado em relação ao banco
  clock?: number;
  // prazo das chamadas à Evolution (curto para o caso "prazo"); sem ele, os padrões de 10 s e 30 s
  evoTimeoutMs?: number;
  config?: Deps["config"];
  // erro lançado pela leitura da conta ou do grupo (banco)
  accountError?: unknown;
  groupError?: unknown;
  // B19a: URL assinada da foto (padrão null)
  signed?: string | null;
  // B22d: a foto baixada (padrão: um jpeg de 3 bytes; null = não baixou) e os erros do Storage
  picture?: { bytes: Uint8Array; type: string } | null;
  storeError?: unknown;
  removeError?: unknown;
  // auditoria 14/11: quanto o relógio anda no download da foto e em cada RPC (por nome)
  pictureMs?: number;
  rpcMs?: Record<string, number>;
};

function setup(s: Setup = {}) {
  let clock = s.clock ?? T0;
  const calls: Call[] = [];
  const evoCalls: string[] = [];
  // B19a: corpo de cada chamada à Evolution, na ordem
  const evoBodies: unknown[] = [];
  const logs: string[] = [];
  let jobsLeft = s.jobs ?? 1;
  const account: AccountRow | null = s.account === null ? null : {
    id: ACC,
    workspace_id: WS,
    provider: "evolution",
    status: "connected",
    status_reason: null,
    phone: PHONE,
    evolution_instance: INSTANCE,
    evolution_deleted_at: null,
    status_event_at: new Date(T0 - 60_000).toISOString(),
    ...s.account,
  };
  const group: GroupRow | null = s.group === null ? null : {
    id: GID,
    workspace_id: WS,
    wa_account_id: ACC,
    group_jid: GROUP_JID,
    subject: "MW teste 1",
    ...s.group,
  };
  const evo = { ...s.evo };
  const route = (url: string) => {
    for (const r of ["connectionState", "fetchAllGroups", "findGroupInfos", "fetchInstances", "fetchProfile", "delete",
      "updateGroupPicture", "updateSetting", "inviteCode", "create"]) {
      if (url.includes(`/${r}`)) return r;
    }
    return "?";
  };
  const defaults: Record<string, RpcResult> = {
    enqueue_wa_maintenance: { data: 2, error: null },
    enqueue_wa_group_sends: { data: { unknown: 0, late: 0, started: 0, done: 0, jobs: 0 }, error: null },
    finish_job: { data: "done", error: null },
    reschedule_job: { data: "pending", error: null },
    apply_wa_group_sync: {
      data: { result: "applied", groups: 1, total: 1, left: 0, member_jobs: 1 },
      error: null,
    },
    apply_wa_group_members: { data: { result: "applied", upserted: 1, left: 0 }, error: null },
    wa_sync_ticket: { data: TICKET, error: null },
    set_wa_profile_name: { data: true, error: null },
    mark_wa_instance_deleted: { data: true, error: null },
    mark_wa_group_out_of_filter: { data: true, error: null },
    wa_rotation_after_count: { data: "not_rotation", error: null },
    apply_wa_group_created: { data: "created", error: null },
    apply_wa_rotation_step: { data: "applied", error: null },
    // B22d
    enqueue_wa_group_pictures: { data: 1, error: null },
    set_wa_group_picture: { data: { result: "applied", old_path: null }, error: null },
  };
  const rpcQueue: Record<string, RpcResult[]> = {};
  for (const [k, v] of Object.entries(s.rpc ?? {})) rpcQueue[k] = Array.isArray(v) ? [...v] : [v];
  const deps: Deps = {
    cronSecret: SECRET,
    rpc(fn, args) {
      calls.push({ fn, args });
      clock += s.rpcMs?.[fn] ?? 0;
      // fila com kinds: devolve o 1º da fila cujo kind está em p_kinds, como a claim_jobs
      if (fn === "claim_jobs" && s.queue) {
        const kinds = args.p_kinds as string[];
        const i = s.queue.findIndex((k) => kinds.includes(k));
        if (i < 0) return Promise.resolve({ data: [], error: null });
        const [kind] = s.queue.splice(i, 1);
        return Promise.resolve({
          data: [{ id: 200 + s.queue.length, workspace_id: WS, kind, payload: { wa_account_id: ACC, group_id: GID },
            claim_token: "tok" }],
          error: null,
        });
      }
      if (fn === "claim_jobs" && !rpcQueue.claim_jobs) {
        if (jobsLeft <= 0) return Promise.resolve({ data: [], error: null });
        jobsLeft--;
        return Promise.resolve({
          data: [{
            id: 100 + jobsLeft,
            workspace_id: WS,
            kind: s.kind ?? "wa_group_sync",
            payload: s.payload ?? { wa_account_id: ACC, group_id: GID },
            claim_token: "tok",
          }],
          error: null,
        });
      }
      const q = rpcQueue[fn];
      const next = q && q.length > 1 ? q.shift() : q?.[0];
      return Promise.resolve(next ?? defaults[fn] ?? { data: null, error: { message: `rpc ${fn} inesperada` } });
    },
    account(id, ws) {
      calls.push({ fn: "account", args: { id, ws } });
      if (s.accountError) return Promise.reject(s.accountError);
      return Promise.resolve(account && id === account.id && ws === account.workspace_id ? account : null);
    },
    group(id, ws) {
      calls.push({ fn: "group", args: { id, ws } });
      if (s.groupError) return Promise.reject(s.groupError);
      return Promise.resolve(group && id === group.id && ws === group.workspace_id ? group : null);
    },
    evolution: {
      url: "https://evo.exemplo.com",
      apiKey: KEY,
      now: () => clock,
      timeoutMs: s.evoTimeoutMs,
      longTimeoutMs: s.evoTimeoutMs,
      fetch: (input, init) => {
        const url = String(input);
        evoCalls.push(url);
        evoBodies.push(init?.body ? JSON.parse(String(init.body)) : null);
        clock += s.evoMs ?? 0;
        const r = route(url);
        // B11e: a rota entra na ordem das chamadas (o ticket vem antes do findGroupInfos)
        calls.push({ fn: `evolution:${r}`, args: {} });
        const reply = evo[r]?.shift() ??
          (r === "connectionState" ? { status: 200, body: openBody } : { status: 500 });
        if (reply === "rede") return Promise.reject(new TypeError("rede"));
        if (reply === "prazo") {
          const signal = init?.signal as AbortSignal;
          return new Promise((_resolve, reject) => signal.addEventListener("abort", () => reject(signal.reason)));
        }
        return Promise.resolve(new Response(JSON.stringify(reply.body ?? {}), { status: reply.status }));
      },
    },
    // os kinds de grupo, membros, perfil e limpeza não usam mídia (o envio tem o send.test.ts)
    signedUrl: () => Promise.resolve(s.signed ?? null),
    // B22d: a foto do grupo (o download e o Storage simulados)
    fetchPicture(url, maxBytes) {
      calls.push({ fn: "fetchPicture", args: { url, maxBytes } });
      clock += s.pictureMs ?? 0;
      return Promise.resolve(s.picture === undefined ? { bytes: new Uint8Array([1, 2, 3]), type: "image/jpeg" } : s.picture);
    },
    storePicture(path, bytes, type) {
      calls.push({ fn: "storePicture", args: { path, type, n: bytes.length } });
      return s.storeError ? Promise.reject(s.storeError) : Promise.resolve();
    },
    removePicture(path) {
      calls.push({ fn: "removePicture", args: { path } });
      return s.removeError ? Promise.reject(s.removeError) : Promise.resolve();
    },
    syncOnlyPrefix: s.prefix === null ? "" : s.prefix ?? "MW teste",
    log: (level, entry) => logs.push(`${level} ${JSON.stringify(entry)}`),
    now: () => clock,
    config: s.config,
  };
  const handler = createHandler(deps);
  const post = (secret?: string, method = "POST") =>
    handler(new Request("https://x.supabase.co/functions/v1/mw-wa-worker", {
      method,
      headers: secret === undefined ? {} : { "x-mw-cron-secret": secret },
    }));
  const rpcs = (fn: string) => calls.filter((c) => c.fn === fn).map((c) => c.args);
  const finished = () => rpcs("finish_job")[0] as Record<string, unknown> | undefined;
  return { post, calls, rpcs, finished, evoCalls, evoBodies, logs };
}

function noSecretsInLogs(logs: string[]) {
  for (const s of SECRETS) assert(!logs.some((l) => l.includes(s)), `log contém ${s}`);
}

const groupsBody = [
  { id: GROUP_JID, subject: "MW teste 1", size: 3, announce: false, pictureUrl: "https://pps.whatsapp.net/a", owner: "x" },
  { id: "120363888888888888@g.us", subject: "Grupo real", size: 50 },
];

Deno.test("sem o segredo: 401 sem nenhuma RPC; GET 405", async () => {
  const t = setup();
  assertEquals((await t.post()).status, 401);
  assertEquals((await t.post("errado")).status, 401);
  assertEquals((await t.post(SECRET, "GET")).status, 405);
  assertEquals(t.calls.length, 0);
});

Deno.test("claim só dos kinds do WhatsApp, enqueue no começo, falha no enqueue não para", async () => {
  const t = setup({
    jobs: 0,
    rpc: { enqueue_wa_maintenance: { data: null, error: { message: "boom" } } },
  });
  const res = await t.post(SECRET);
  assertEquals(res.status, 200);
  assertEquals(t.calls[0].fn, "enqueue_wa_maintenance");
  assertEquals(t.rpcs("claim_jobs"), [{ p_kinds: KINDS, p_limit: 1, p_per_workspace: 1 }]);
  assert(t.logs.some((l) => l.includes("enqueue falhou")));
});

Deno.test("wa_group_sync: connectionState open, lista sem os campos extras e só o prefixo vai para a RPC", async () => {
  const t = setup({ evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] } });
  const body = await (await t.post(SECRET)).json();
  assertEquals(body.concluidos, 1);
  assertEquals(t.evoCalls.map((u) => u.split("/").slice(3, 5).join("/")), [
    "instance/connectionState",
    "group/fetchAllGroups",
  ]);
  assertEquals(t.rpcs("apply_wa_group_sync"), [{
    p_wa_account_id: ACC,
    p_groups: [
      { id: GROUP_JID, subject: "MW teste 1", size: 3, announce: false, pictureUrl: "https://pps.whatsapp.net/a" },
    ],
  }]);
  assertEquals(t.finished(), { p_id: 100, p_claim_token: "tok", p_ok: true, p_error: null, p_retry: true });
  noSecretsInLogs(t.logs);
});

Deno.test("wa_group_sync com o filtro de teste: o log avisa", async () => {
  const t = setup({ evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] } });
  await t.post(SECRET);
  assertEquals((t.rpcs("apply_wa_group_sync")[0].p_groups as { id: string }[]).map((g) => g.id), [GROUP_JID]);
  assert(t.logs.some((l) => l.startsWith("warn") && l.includes("filtro de teste ativo")));
});

Deno.test("sem MW_WA_SYNC_ONLY_PREFIX: grupos, membros e perfil terminam sem chamar a Evolution", async () => {
  for (const kind of ["wa_group_sync", "wa_group_members", "wa_profile_fetch"]) {
    const t = setup({ kind, prefix: null, evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] } });
    await t.post(SECRET);
    // L.39: a sincronização confere só o connectionState antes do filtro (instância sumida); nada de lista
    assertEquals(t.evoCalls.length, kind === "wa_group_sync" ? 1 : 0, kind);
    assertEquals(
      ["apply_wa_group_sync", "apply_wa_group_members", "set_wa_profile_name"].flatMap((fn) => t.rpcs(fn)).length,
      0,
    );
    assertEquals(t.finished()?.p_ok, true);
    assert(t.logs.some((l) => l.startsWith("warn") && l.includes("sincronização desligada") && l.includes(kind)));
  }
});

Deno.test("wa_group_members: grupo cujo nome atual não está no prefixo termina ok sem chamar a Evolution", async () => {
  for (const subject of ["Grupo Real", null]) {
    const t = setup({ kind: "wa_group_members", group: { subject } });
    await t.post(SECRET);
    assertEquals(t.evoCalls.length, 0);
    assertEquals(t.rpcs("apply_wa_group_members").length, 0);
    assertEquals(t.finished()?.p_ok, true);
    assert(t.logs.some((l) => l.startsWith("warn") && l.includes("grupo fora do filtro") && l.includes(GID)));
    assert(!t.logs.some((l) => l.includes("Grupo Real")));
  }
});

Deno.test("connectionState fora de open: grupos, membros e perfil terminam ok sem gravar, com log", async () => {
  for (const kind of ["wa_group_sync", "wa_group_members", "wa_profile_fetch"]) {
    for (const state of ["close", "connecting"]) {
      const t = setup({
        kind,
        evo: { connectionState: [{ status: 200, body: { instance: { instanceName: INSTANCE, state } } }] },
      });
      await t.post(SECRET);
      assertEquals(t.evoCalls.length, 1, `${kind} ${state}`);
      assertEquals(t.finished()?.p_ok, true);
      assertEquals(
        ["apply_wa_group_sync", "apply_wa_group_members", "set_wa_profile_name"].flatMap((fn) => t.rpcs(fn)).length,
        0,
      );
      assert(t.logs.some((l) => l.startsWith("warn") && l.includes("não open na Evolution") && l.includes(state)));
      noSecretsInLogs(t.logs);
    }
  }
});

Deno.test("connectionState: 404 definitivo com log; 401, 403, 400, 5xx e rede repetem; 429 reagenda", async () => {
  for (const kind of ["wa_group_sync", "wa_group_members", "wa_profile_fetch"]) {
    // 404 sem corpo JSON da Evolution (com corpo, a L.39 desconecta a conta: health.test.ts)
    const gone = setup({ kind, evo: { connectionState: [{ status: 404, body: "Not Found" }] } });
    await gone.post(SECRET);
    assertEquals(gone.evoCalls.length, 1);
    assertEquals([gone.finished()?.p_ok, gone.finished()?.p_retry], [false, false]);
    assert(gone.logs.some((l) => l.startsWith("error") && l.includes("connectionState devolveu 404")));
    noSecretsInLogs(gone.logs);

    for (const reply of [{ status: 401 }, { status: 403 }, { status: 400 }, { status: 502 }, "rede"] as Reply[]) {
      const t = setup({ kind, evo: { connectionState: [reply] } });
      await t.post(SECRET);
      assertEquals([t.evoCalls.length, t.finished()?.p_ok, t.finished()?.p_retry], [1, false, true], JSON.stringify(reply));
    }

    const limit = setup({ kind, evo: { connectionState: [{ status: 429 }] } });
    assertEquals((await (await limit.post(SECRET)).json()).reagendados, 1);
  }
});

Deno.test("connectionState 2xx fora do formato ou de outra instância: falha sem repetir, com log, sem gravar", async () => {
  const bodies = [
    { instance: { state: "open" } },
    { instance: { instanceName: INSTANCE } },
    { instance: { instanceName: INSTANCE, state: "desconhecido" } },
    { state: "open" },
    null,
  ];
  for (const body of bodies) {
    const t = setup({ evo: { connectionState: [{ status: 200, body }] } });
    await t.post(SECRET);
    assertEquals(t.evoCalls.length, 1, JSON.stringify(body));
    assertEquals([t.finished()?.p_ok, t.finished()?.p_retry], [false, false]);
    assert(t.logs.some((l) => l.startsWith("error") && l.includes("fora do formato")));
  }
  const other = setup({
    evo: { connectionState: [{ status: 200, body: { instance: { instanceName: "mw-outra-instancia", state: "open" } } }] },
  });
  await other.post(SECRET);
  assertEquals([other.evoCalls.length, other.finished()?.p_ok, other.finished()?.p_retry], [1, false, false]);
  assertEquals(other.finished()?.p_error, "Evolution connectionState: instância diferente na resposta");
  assert(other.logs.some((l) => l.startsWith("error") && l.includes("de outra instância")));
  assert(!other.logs.some((l) => l.includes("mw-outra-instancia")));
  noSecretsInLogs(other.logs);
});

Deno.test("wa_group_sync: empty_ignored vai para o log e o job termina ok", async () => {
  const t = setup({
    evo: { fetchAllGroups: [{ status: 200, body: [] }] },
    rpc: { apply_wa_group_sync: { data: { result: "empty_ignored" }, error: null } },
  });
  await t.post(SECRET);
  assertEquals(t.rpcs("apply_wa_group_sync")[0].p_groups, []);
  assert(t.logs.some((l) => l.startsWith("warn") && l.includes("lista de grupos vazia ignorada") && l.includes(ACC)));
  assertEquals(t.finished()?.p_ok, true);
});

Deno.test("B4.2a2c: prazos e conta de tempo da invocação de sincronização cabem em 150 s", () => {
  assertEquals([LONG_TIMEOUT_MS, SYNC_STATE_TIMEOUT_MS, TIMEOUT_MS], [120_000, 5_000, 10_000]);
  // connectionState + fetchAllGroups + 2 RPCs no statement_timeout de 8 s + 1 s de enqueue, claim e leitura
  assert(SYNC_STATE_TIMEOUT_MS + LONG_TIMEOUT_MS + 2 * 8_000 + 1_000 <= 145_000);
  // connectionState da sincronização: no máximo 5 s; prazo menor (teste) fica
  assertEquals(syncStateConfig({ url: "u", apiKey: "k", fetch }).timeoutMs, 5_000);
  assertEquals(syncStateConfig({ url: "u", apiKey: "k", fetch, timeoutMs: 10_000 }).timeoutMs, 5_000);
  assertEquals(syncStateConfig({ url: "u", apiKey: "k", fetch, timeoutMs: 30 }).timeoutMs, 30);
});

Deno.test("B4.2a2c: o laço não pega outro job depois do wa_group_sync; o sync só entra na 1ª claim", async () => {
  // fetchAllGroups de 35 s (acima do prazo antigo de 30 s) termina ok
  const slow = setup({ evoMs: 17_500, evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] } });
  await slow.post(SECRET);
  assertEquals([slow.finished()?.p_ok, slow.rpcs("apply_wa_group_sync").length], [true, 1]);
  // sync rápido e outros jobs na fila (com orçamento de sobra): depois do sync, nenhuma claim nova
  const t = setup({ queue: ["wa_group_sync", "wa_group_members", "wa_profile_fetch"],
    evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] } });
  const body = await (await t.post(SECRET)).json();
  assertEquals(body.pegos, 1);
  assertEquals(t.rpcs("claim_jobs"), [{ p_kinds: KINDS, p_limit: 1, p_per_workspace: 1 }]);
  // depois de um job de outro kind, as claims seguintes vêm sem o wa_group_sync: o sync que está na fila não é pego
  const m = setup({ queue: ["wa_group_members", "wa_group_sync", "wa_group_members"],
    evo: { findGroupInfos: [{ status: 200, body: info([]) }, { status: 200, body: info([]) }] } });
  const mb = await (await m.post(SECRET)).json();
  const kinds = m.rpcs("claim_jobs").map((a) => a.p_kinds);
  assertEquals(mb.pegos, 2);
  assertEquals(kinds[0], KINDS);
  assertEquals(kinds.slice(1).every((k) => JSON.stringify(k) === JSON.stringify(KINDS_AFTER_FIRST)), true);
  assertEquals(m.evoCalls.some((u) => u.includes("fetchAllGroups")), false);
  assert(!KINDS_AFTER_FIRST.includes("wa_group_sync") && KINDS_AFTER_FIRST.length === KINDS.length - 1);
});

Deno.test("B4.2a2c: o prazo de 120 s ainda estoura e grava prazo estourado com a duração", async () => {
  const t = setup({ evo: { fetchAllGroups: ["prazo"] }, evoMs: 60_000, evoTimeoutMs: 30 });
  await t.post(SECRET);
  assertEquals([t.finished()?.p_retry, t.finished()?.p_error], [true, "Evolution fetchAllGroups: prazo estourado em 60000 ms"]);
});

Deno.test("B4.2a2b: fetchAllGroups sem resposta grava prazo estourado ou erro de rede com a duração; repete igual", async () => {
  const casos: [Reply, string, string][] = [
    ["prazo", "Evolution fetchAllGroups: prazo estourado em 1500 ms", "prazo_estourado"],
    ["rede", "Evolution fetchAllGroups: erro de rede em 1500 ms", "erro_de_rede"],
  ];
  for (const [reply, texto, falha] of casos) {
    const t = setup({ evo: { fetchAllGroups: [reply] }, evoMs: 1_500, evoTimeoutMs: 30 });
    await t.post(SECRET);
    // o mapeamento de retry não muda: os dois continuam transitórios
    assertEquals([t.finished()?.p_ok, t.finished()?.p_retry, t.finished()?.p_error], [false, true, texto]);
    const log = t.logs.find((l) => l.includes("mw-wa-worker: falhou"))!;
    const entry = JSON.parse(log.slice(log.indexOf("{")));
    assertEquals([entry.falha, entry.chamada_ms, entry.erro], [falha, 1_500, texto]);
    assertEquals(typeof entry.chamada_ms, "number");
    noSecretsInLogs(t.logs);
  }
});

Deno.test("B4.2a2b: isca; instância, URL e chave plantadas não aparecem no log nem no texto gravado", async () => {
  for (const reply of ["prazo", "rede"] as Reply[]) {
    const t = setup({ evo: { fetchAllGroups: [reply] }, evoMs: 10, evoTimeoutMs: 30 });
    await t.post(SECRET);
    const gravado = String(t.finished()?.p_error);
    for (const isca of [INSTANCE, KEY, "https://evo.exemplo.com", "evo.exemplo", "fetchAllGroups/"]) {
      assert(!gravado.includes(isca), `texto gravado com ${isca}`);
      assert(!t.logs.some((l) => l.includes(isca)), `log com ${isca}`);
    }
    noSecretsInLogs(t.logs);
  }
});

Deno.test("B4.2a2b: HTTP com corpo continua igual (sem falha nem duração no texto) e connectionState sem resposta também ganha o código", async () => {
  const http = setup({ evo: { fetchAllGroups: [{ status: 502 }] }, evoMs: 7 });
  await http.post(SECRET);
  assertEquals(http.finished()?.p_error, "Evolution fetchAllGroups: HTTP 502");
  assert(!http.logs.some((l) => l.includes("chamada_ms")));
  const cs = setup({ evo: { connectionState: ["prazo"] }, evoMs: 9, evoTimeoutMs: 30 });
  await cs.post(SECRET);
  assertEquals(cs.finished()?.p_error, "Evolution connectionState: prazo estourado em 9 ms");
  assertEquals(cs.finished()?.p_retry, true);
});

Deno.test("wa_group_sync: rede, 5xx, 401 e 403 repetem; 404 e formato não; 429 reagenda", async () => {
  for (
    const [reply, retry] of [
      ["rede", true],
      [{ status: 502 }, true],
      [{ status: 401 }, true],
      [{ status: 403 }, true],
      [{ status: 404 }, false],
    ] as const
  ) {
    const t = setup({ evo: { fetchAllGroups: [reply] } });
    await t.post(SECRET);
    assertEquals(t.finished()?.p_ok, false);
    assertEquals(t.finished()?.p_retry, retry);
    assertEquals(t.rpcs("apply_wa_group_sync").length, 0);
  }
  const fmt = setup({ evo: { fetchAllGroups: [{ status: 200, body: { erro: "x" } }] } });
  await fmt.post(SECRET);
  assertEquals(fmt.finished()?.p_retry, false);
  assertEquals(fmt.finished()?.p_error, "Evolution fetchAllGroups: formato inesperado");

  const limit = setup({ evo: { fetchAllGroups: [{ status: 429 }] } });
  const body = await (await limit.post(SECRET)).json();
  assertEquals(body.reagendados, 1);
  assertEquals(limit.rpcs("reschedule_job"), [{
    p_id: 100,
    p_claim_token: "tok",
    p_run_at: new Date(T0 + 60_000).toISOString(),
  }]);
  assertEquals(limit.rpcs("finish_job").length, 0);
});

Deno.test("conta fora de connected ou de outro workspace: termina ok sem chamar a Evolution", async () => {
  const off = setup({ account: { status: "disconnected" } });
  await off.post(SECRET);
  assertEquals(off.evoCalls.length, 0);
  assertEquals(off.finished()?.p_ok, true);

  const other = setup({ account: { workspace_id: "99999999-9999-4999-8999-999999999999" } });
  await other.post(SECRET);
  assertEquals(other.evoCalls.length, 0);
  assertEquals(other.finished()?.p_ok, true);
});

Deno.test("payload inválido: falha sem repetir e sem ler a conta", async () => {
  for (const payload of [{ wa_account_id: "x" }, {}, { wa_account_id: ACC, group_id: "y" }]) {
    const t = setup({ kind: "wa_group_members", payload });
    await t.post(SECRET);
    assertEquals(t.finished()?.p_retry, false);
    assertEquals(t.finished()?.p_error, "payload inválido");
    assertEquals(t.calls.filter((c) => c.fn === "account").length, 0);
  }
});

Deno.test("wa_group_members: 1200 em 3 lotes com a mesma hora de início e p_last só no último", async () => {
  const many = Array.from({ length: 1200 }, (_, i) => ({ id: `${i}@lid`, phoneNumber: `55${i}`, isAdmin: i === 0 }));
  const t = setup({
    kind: "wa_group_members",
    evoMs: 5_000,
    evo: { findGroupInfos: [{ status: 200, body: info(many) }] },
  });
  await t.post(SECRET);
  const batches = t.rpcs("apply_wa_group_members");
  assertEquals(batches.map((b) => [(b.p_participants as unknown[]).length, b.p_last, b.p_group_id]), [
    [500, false, GID],
    [500, false, GID],
    [200, true, GID],
  ]);
  // B11e: a hora é a do ticket do banco, a mesma nos 3 lotes (antes era o relógio da Edge antes do findGroupInfos)
  assertEquals(new Set(batches.map((b) => b.p_sync_started_at)), new Set([TICKET]));
  assertEquals(
    t.evoCalls[1],
    `https://evo.exemplo.com/group/findGroupInfos/${INSTANCE}?groupJid=${encodeURIComponent(GROUP_JID)}`,
  );
  assertEquals(t.evoCalls.length, 2);
  assertEquals(t.rpcs("mark_wa_group_out_of_filter").length, 0);
  assertEquals(t.finished()?.p_ok, true);
});

// B11e (IMPORTANT do Codex na B11d, worker.ts:489): o início da leitura vem do relógio do banco, o mesmo do received_at
// dos webhooks, pedido antes do findGroupInfos; o relógio da Edge (atrasado ou adiantado) não entra
Deno.test("wa_group_members: p_sync_started_at é o ticket do banco, pedido antes do findGroupInfos, com o relógio da Edge atrasado ou adiantado", async () => {
  for (const clock of [T0 - 3_600_000, T0, T0 + 3_600_000]) {
    const t = setup({ kind: "wa_group_members", clock, evo: { findGroupInfos: [{ status: 200, body: info([OWNER]) }] } });
    await t.post(SECRET);
    const order = t.calls.map((c) => c.fn);
    assert(order.indexOf("wa_sync_ticket") >= 0, order.join(","));
    assert(order.indexOf("wa_sync_ticket") < order.indexOf("evolution:findGroupInfos"), order.join(","));
    assertEquals(t.rpcs("wa_sync_ticket"), [{}]);
    assertEquals(t.rpcs("apply_wa_group_members").map((b) => b.p_sync_started_at), [TICKET]);
    assertEquals(t.finished()?.p_ok, true);
  }
});

Deno.test("wa_group_members: ticket com erro ou fora do formato repete o job sem ler a Evolution nem gravar membros", async () => {
  for (const ticket of [{ data: null, error: { code: "57014", message: "x" } }, { data: null, error: null },
    { data: "ontem", error: null }]) {
    const t = setup({ kind: "wa_group_members", rpc: { wa_sync_ticket: ticket } });
    await t.post(SECRET);
    assertEquals(t.evoCalls.filter((u) => u.includes("/findGroupInfos")).length, 0, JSON.stringify(ticket));
    assertEquals(t.rpcs("apply_wa_group_members").length, 0);
    assertEquals([t.finished()?.p_ok, t.finished()?.p_retry], [false, true], JSON.stringify(ticket));
  }
});

// reprodução do Codex (B4.2c3, worker.ts:302): o cache ainda diz "MW teste 1", mas o grupo foi renomeado
Deno.test("wa_group_members: nome atual fora do prefixo não grava membros e zera o cache, sem logar o nome", async () => {
  for (const extra of [{ subject: "Família Silva" }, { subject: null }, { subject: undefined }, { subject: 7 }]) {
    const t = setup({
      kind: "wa_group_members",
      evo: { findGroupInfos: [{ status: 200, body: info([`${PHONE}@s.whatsapp.net`, "4455@lid"], extra) }] },
    });
    await t.post(SECRET);
    assertEquals(t.rpcs("apply_wa_group_members").length, 0, JSON.stringify(extra));
    assertEquals(t.rpcs("mark_wa_group_out_of_filter"), [{ p_group_id: GID, p_workspace_id: WS }]);
    assertEquals([t.finished()?.p_ok, t.finished()?.p_retry], [true, true]);
    assert(t.logs.some((l) => l.startsWith("warn") && l.includes("renomeado para fora do filtro") && l.includes(GID)));
    assert(!t.logs.some((l) => l.includes("Família Silva")));
    noSecretsInLogs(t.logs);
  }
});

Deno.test("wa_group_members: findGroupInfos de outro grupo ou fora do formato é definitivo sem gravar", async () => {
  const cases: [unknown, string][] = [
    [info(["1@s.whatsapp.net"], { id: "120363888888888888@g.us" }), "Evolution findGroupInfos: grupo diferente na resposta"],
    [null, "Evolution findGroupInfos: formato inesperado"],
    [[info(["1@s.whatsapp.net"])], "Evolution findGroupInfos: formato inesperado"],
    [{ id: GROUP_JID, subject: "MW teste 1" }, "Evolution findGroupInfos: formato inesperado"],
    [info({ "0": "1@s.whatsapp.net" }), "Evolution findGroupInfos: formato inesperado"],
    [info(["1@s.whatsapp.net"], { id: 123 }), "Evolution findGroupInfos: formato inesperado"],
  ];
  for (const [body, error] of cases) {
    const t = setup({ kind: "wa_group_members", evo: { findGroupInfos: [{ status: 200, body }] } });
    await t.post(SECRET);
    assertEquals([t.finished()?.p_ok, t.finished()?.p_retry, t.finished()?.p_error], [false, false, error]);
    assertEquals(t.rpcs("apply_wa_group_members").length + t.rpcs("mark_wa_group_out_of_filter").length, 0);
    assert(!t.logs.some((l) => l.includes("120363888888888888")));
  }
});

Deno.test("wa_group_members: findGroupInfos 404 definitivo, 5xx e rede repetem, 429 reagenda", async () => {
  for (const [reply, retry] of [[{ status: 404 }, false], [{ status: 503 }, true], ["rede", true]] as const) {
    const t = setup({ kind: "wa_group_members", evo: { findGroupInfos: [reply] } });
    await t.post(SECRET);
    assertEquals([t.finished()?.p_ok, t.finished()?.p_retry], [false, retry], JSON.stringify(reply));
    assertEquals(t.rpcs("apply_wa_group_members").length, 0);
  }
  const limit = setup({ kind: "wa_group_members", evo: { findGroupInfos: [{ status: 429 }] } });
  assertEquals((await (await limit.post(SECRET)).json()).reagendados, 1);
});

Deno.test("wa_group_members: groups_limit (teto de 500 ativos) termina ok no primeiro lote", async () => {
  const many = Array.from({ length: 700 }, (_, i) => `${i}@s.whatsapp.net`);
  const t = setup({
    kind: "wa_group_members",
    evo: { findGroupInfos: [{ status: 200, body: info(many) }] },
    rpc: { apply_wa_group_members: { data: { result: "groups_limit" }, error: null } },
  });
  await t.post(SECRET);
  assertEquals(t.rpcs("apply_wa_group_members").length, 1);
  assertEquals([t.finished()?.p_ok, t.finished()?.p_error], [true, null]);
  assert(t.logs.some((l) => l.startsWith("warn") && l.includes("fora dos 500 ativos")));
});

Deno.test("wa_group_members: lista vazia não grava e vai para o log", async () => {
  const t = setup({ kind: "wa_group_members", evo: { findGroupInfos: [{ status: 200, body: info([]) }] } });
  await t.post(SECRET);
  assertEquals(t.rpcs("apply_wa_group_members").length, 0);
  assert(t.logs.some((l) => l.startsWith("warn") && l.includes("lista de participantes vazia ignorada") && l.includes(GID)));
  assertEquals(t.finished()?.p_ok, true);
});

Deno.test("wa_group_members: grupo de outra conta ou sumido termina ok sem chamar a Evolution", async () => {
  for (const group of [{ wa_account_id: "44444444-4444-4444-8444-444444444444" }, null]) {
    const t = setup({ kind: "wa_group_members", group });
    await t.post(SECRET);
    assertEquals(t.evoCalls.length, 0);
    assertEquals(t.finished()?.p_ok, true);
  }
});

Deno.test("wa_group_members: conta desconectada no meio para nos lotes seguintes", async () => {
  const many = Array.from({ length: 700 }, (_, i) => `${i}@s.whatsapp.net`);
  const t = setup({
    kind: "wa_group_members",
    evo: { findGroupInfos: [{ status: 200, body: info(many) }] },
    rpc: { apply_wa_group_members: { data: { result: "account_disconnected" }, error: null } },
  });
  await t.post(SECRET);
  assertEquals(t.rpcs("apply_wa_group_members").length, 1);
  assertEquals(t.finished()?.p_ok, true);
});

Deno.test("wa_profile_fetch: só a instância pedida vale; a outra da lista é descartada", async () => {
  const t = setup({
    kind: "wa_profile_fetch",
    evo: {
      fetchInstances: [{
        status: 200,
        body: [
          { name: "mw-outra", profileName: "Outra Loja", token: "TOKEN-DA-OUTRA", ownerJid: "5511900001111@s.whatsapp.net" },
          mine({ profileName: "Loja Teste", token: "TOKEN-DA-INSTANCIA" }),
        ],
      }],
    },
  });
  await t.post(SECRET);
  assertEquals(t.rpcs("set_wa_profile_name"), [{ p_wa_account_id: ACC, p_name: "Loja Teste" }]);
  assert(t.evoCalls[1].includes(`instanceName=${INSTANCE}`));
  assertEquals(t.evoCalls.length, 2);
  noSecretsInLogs(t.logs);
});

Deno.test("wa_profile_fetch: instância pedida sem nome cai no fetchProfile do número da conta; sem nome termina ok", async () => {
  const t = setup({
    kind: "wa_profile_fetch",
    evo: {
      fetchInstances: [{ status: 200, body: [{ name: "mw-outra", profileName: "Outra Loja" }, mine()] }],
      fetchProfile: [{ status: 200, body: { wuid: OWNER, numberExists: true, name: "Perfil do Número" } }],
    },
  });
  await t.post(SECRET);
  assertEquals(t.rpcs("set_wa_profile_name"), [{ p_wa_account_id: ACC, p_name: "Perfil do Número" }]);

  const none = setup({
    kind: "wa_profile_fetch",
    evo: {
      fetchInstances: [{ status: 200, body: [mine()] }],
      fetchProfile: [{ status: 200, body: { wuid: OWNER, numberExists: true } }],
    },
  });
  await none.post(SECRET);
  assertEquals(none.rpcs("set_wa_profile_name").length, 0);
  assertEquals([none.finished()?.p_ok, none.finished()?.p_error], [true, null]);

  const down = setup({ kind: "wa_profile_fetch", evo: { fetchInstances: ["rede"] } });
  await down.post(SECRET);
  assertEquals(down.finished()?.p_retry, true);
  assertEquals(down.evoCalls.length, 2);
});

// reprodução do Codex (B4.2c3, worker.ts:375): 2xx do fetchProfile de outro número gravava o nome de terceiro
Deno.test("wa_profile_fetch: fetchProfile de outro número, sem wuid ou sem numberExists true é definitivo sem gravar", async () => {
  for (
    const body of [
      { wuid: "5511900001111@s.whatsapp.net", numberExists: true, name: "Nome de Terceiro" },
      { wuid: OWNER, numberExists: false, name: "Nome de Terceiro" },
      { wuid: OWNER, name: "Nome de Terceiro" },
      { numberExists: true, name: "Nome de Terceiro" },
      { wuid: `${PHONE}0@s.whatsapp.net`, numberExists: true, name: "Nome de Terceiro" },
      { wuid: "1234@lid", numberExists: true, name: "Nome de Terceiro" },
      {},
    ]
  ) {
    const t = setup({
      kind: "wa_profile_fetch",
      evo: { fetchInstances: [{ status: 200, body: [mine()] }], fetchProfile: [{ status: 200, body }] },
    });
    await t.post(SECRET);
    assertEquals(
      [t.finished()?.p_ok, t.finished()?.p_retry, t.finished()?.p_error],
      [false, false, "Evolution fetchProfile: número diferente na resposta"],
      JSON.stringify(body),
    );
    assertEquals(t.rpcs("set_wa_profile_name").length, 0);
    assert(t.logs.some((l) => l.startsWith("error") && l.includes("fetchProfile com outro número")));
    assert(!t.logs.some((l) => l.includes("Nome de Terceiro") || l.includes("5511900001111")));
    noSecretsInLogs(t.logs);
  }
});

Deno.test("wa_profile_fetch: fetchInstances sem ownerJid ou com outro número é definitivo, mesmo com o nome", async () => {
  for (
    const owner of [{}, { ownerJid: "5511900001111@s.whatsapp.net" }, { ownerJid: null }, { ownerJid: "x" }]
  ) {
    const t = setup({
      kind: "wa_profile_fetch",
      evo: { fetchInstances: [{ status: 200, body: [{ name: INSTANCE, profileName: "Loja Teste", ...owner }] }] },
    });
    await t.post(SECRET);
    assertEquals(
      [t.finished()?.p_ok, t.finished()?.p_retry, t.finished()?.p_error],
      [false, false, "Evolution fetchInstances: número diferente na resposta"],
      JSON.stringify(owner),
    );
    assertEquals(t.rpcs("set_wa_profile_name").length, 0);
    // não cai no fetchProfile
    assertEquals(t.evoCalls.length, 2);
    noSecretsInLogs(t.logs);
  }
});

Deno.test("wa_profile_fetch: conta sem número é definitivo sem chamar a Evolution", async () => {
  const t = setup({ kind: "wa_profile_fetch", account: { phone: null } });
  await t.post(SECRET);
  assertEquals(t.evoCalls.length, 0);
  assertEquals([t.finished()?.p_ok, t.finished()?.p_retry, t.finished()?.p_error], [false, false, "conta sem número"]);
});

Deno.test("wa_profile_fetch: sem a instância pedida, repetida ou fora do formato é definitivo, não sem nome", async () => {
  for (
    const evo of [
      { fetchInstances: [{ status: 200, body: [] }] },
      { fetchInstances: [{ status: 200, body: [{ name: "mw-outra", profileName: "Outra Loja" }] }] },
      { fetchInstances: [{ status: 200, body: [mine(), mine()] }] },
      { fetchInstances: [{ status: 200, body: mine() }] },
      { fetchInstances: [{ status: 200, body: [mine()] }], fetchProfile: [{ status: 200, body: [] }] },
    ] as Record<string, Reply[]>[]
  ) {
    const t = setup({ kind: "wa_profile_fetch", evo });
    await t.post(SECRET);
    assertEquals([t.finished()?.p_ok, t.finished()?.p_retry], [false, false], JSON.stringify(evo));
    assertEquals(t.rpcs("set_wa_profile_name").length, 0);
    assert(!t.logs.some((l) => l.includes("Outra Loja")));
  }
});

Deno.test("wa_profile_fetch: 401 e 403 repetem pelo classificador, não viram sem nome", async () => {
  for (
    const evo of [
      { fetchInstances: [{ status: 401 }] },
      { fetchInstances: [{ status: 403 }] },
      { fetchInstances: [{ status: 200, body: [mine()] }], fetchProfile: [{ status: 401 }] },
    ] as Record<string, Reply[]>[]
  ) {
    const t = setup({ kind: "wa_profile_fetch", evo });
    await t.post(SECRET);
    assertEquals([t.finished()?.p_ok, t.finished()?.p_retry], [false, true], JSON.stringify(evo));
    assertEquals(t.rpcs("set_wa_profile_name").length, 0);
  }
});

Deno.test("wa_profile_fetch: 404 no fetchInstances ou no fetchProfile é falha sem repetir, não sem nome", async () => {
  for (const evo of [
    { fetchInstances: [{ status: 404 }] } as Record<string, Reply[]>,
    { fetchInstances: [{ status: 200, body: [mine()] }], fetchProfile: [{ status: 404 }] },
  ]) {
    const t = setup({ kind: "wa_profile_fetch", evo });
    await t.post(SECRET);
    assertEquals([t.finished()?.p_ok, t.finished()?.p_retry], [false, false]);
    assertEquals(t.rpcs("set_wa_profile_name").length, 0);
    assert(t.logs.some((l) => l.startsWith("error") && l.includes("devolveu 404")));
  }
});

const expired: Partial<AccountRow> = {
  status: "disconnected",
  status_reason: "qr_expired",
  phone: null,
  status_event_at: new Date(T0 - 25 * 3600_000).toISOString(),
};

Deno.test("wa_instance_cleanup: 200 e 404 marcam; 5xx e outros 4xx repetem", async () => {
  for (const status of [200, 404]) {
    const t = setup({ kind: "wa_instance_cleanup", account: expired, evo: { delete: [{ status }] } });
    await t.post(SECRET);
    assertEquals(t.evoCalls, [`https://evo.exemplo.com/instance/delete/${INSTANCE}`]);
    assertEquals(t.rpcs("mark_wa_instance_deleted"), [{ p_wa_account_id: ACC }]);
    assertEquals(t.finished()?.p_ok, true);
  }
  for (const [status, retry] of [[503, true], [400, true], [403, true]] as const) {
    const t = setup({ kind: "wa_instance_cleanup", account: expired, evo: { delete: [{ status }] } });
    await t.post(SECRET);
    assertEquals(t.rpcs("mark_wa_instance_deleted").length, 0);
    assertEquals(t.finished()?.p_retry, retry);
  }
});

Deno.test("wa_instance_cleanup: instância fora do prefixo mw- falha sem repetir e sem chamar", async () => {
  const t = setup({ kind: "wa_instance_cleanup", account: { ...expired, evolution_instance: "outro-produto-7" } });
  await t.post(SECRET);
  assertEquals(t.evoCalls.length, 0);
  assertEquals(t.finished()?.p_ok, false);
  assertEquals(t.finished()?.p_retry, false);
  assert(t.logs.some((l) => l.startsWith("error") && l.includes("fora do prefixo mw-")));
  assert(!t.logs.some((l) => l.includes("outro-produto-7")));
});

Deno.test("wa_instance_cleanup: conta que mudou não apaga nada", async () => {
  for (const change of [
    { status: "pending_qr" },
    { status_reason: "401" },
    { phone: PHONE },
    { evolution_deleted_at: new Date(T0).toISOString() },
    { status_event_at: new Date(T0 - 23 * 3600_000).toISOString() },
  ]) {
    const t = setup({ kind: "wa_instance_cleanup", account: { ...expired, ...change } });
    await t.post(SECRET);
    assertEquals(t.evoCalls.length, 0, JSON.stringify(change));
    assertEquals(t.finished()?.p_ok, true);
  }
});

Deno.test("orçamento: job só começa com 40 s de sobra (pior job); erro de banco no job vira retry", async () => {
  assertEquals([DEFAULT_CONFIG.budgetMs, DEFAULT_CONFIG.jobReserveMs], [50_000, 40_000]);
  const t = setup({
    jobs: 5,
    evoMs: 21_000,
    evo: { fetchAllGroups: Array.from({ length: 5 }, () => ({ status: 200, body: groupsBody })) },
  });
  const body = await (await t.post(SECRET)).json();
  // 1º job em T0; depois do wa_group_sync o laço para (B4.2a2c)
  assertEquals(body.pegos, 1);

  // os outros kinds mantêm o orçamento (B4.2a2c): jobs de membros de 8 s (4 s por chamada) começam em T0 (sobra 50) e
  // em +8 s (sobra 42); em +16 s sobram 34 s, menos que a reserva de 40 s: para
  const short = setup({
    jobs: 5,
    kind: "wa_group_members",
    evoMs: 4_000,
    evo: { findGroupInfos: Array.from({ length: 5 }, () => ({ status: 200, body: info([{ id: "1@lid", phoneNumber: "551" }]) })) },
  });
  assertEquals((await (await short.post(SECRET)).json()).pegos, 2);

  const db = setup({ rpc: { apply_wa_group_sync: { data: null, error: { message: "timeout" } } } , evo: {
    fetchAllGroups: [{ status: 200, body: groupsBody }],
  } });
  await db.post(SECRET);
  assertEquals(db.finished()?.p_ok, false);
  assertEquals(db.finished()?.p_retry, true);
});

// isca: mensagem de erro de dependência com segredo, telefone e URL; nem o log nem o last_error podem ter nenhum
// dos três
const BAIT = ["token=segredo", "5581977776666", "https://interno.exemplo.com/caminho"];
const bait = (code?: string) => ({
  code,
  message: `falhou com ${BAIT.join(" e ")}`,
  details: BAIT.join(" "),
  hint: BAIT[2],
});
const noBait = (texts: string[]) => {
  for (const b of BAIT) assert(!texts.some((t) => t.includes(b)), `contém ${b}`);
};

Deno.test("isca: erro do claim_jobs devolve 500 com log só de etapa, categoria e código", async () => {
  const t = setup({ rpc: { claim_jobs: { data: null, error: bait("57014") } } });
  const res = await t.post(SECRET);
  assertEquals(res.status, 500);
  const body = await res.text();
  assert(t.logs.some((l) => l.includes('"etapa":"claim_jobs"') && l.includes('"categoria":"banco"') &&
    l.includes('"codigo":"57014"')));
  noBait([...t.logs, body]);
});

Deno.test("isca: erro do enqueue_wa_maintenance vai para o log sem a mensagem", async () => {
  const t = setup({ jobs: 0, rpc: { enqueue_wa_maintenance: { data: null, error: bait("XX000") } } });
  await t.post(SECRET);
  assert(t.logs.some((l) => l.includes("enqueue falhou") && l.includes('"codigo":"XX000"')));
  noBait(t.logs);
});

// B4.2d: com o cron rodando sozinho, o resumo da resposta diz por que a manutenção falhou, só com o código da lista
Deno.test("isca: falha do enqueue_wa_maintenance põe só o código no resumo (enqueue_codigo), sem a mensagem", async () => {
  for (const [code, expected] of [["57014", "57014"], ["isca-fora-da-lista", "desconhecido"]]) {
    const t = setup({ jobs: 0, rpc: { enqueue_wa_maintenance: { data: null, error: bait(code) } } });
    const res = await t.post(SECRET);
    assertEquals(res.status, 200);
    const text = await res.text();
    const summary = JSON.parse(text);
    assertEquals(summary.enqueue_codigo, expected);
    assertEquals(summary.enfileirados, null);
    noBait([text, ...t.logs]);
  }
  // deu certo: o campo não aparece
  const ok = setup({ jobs: 0 });
  const summary = await (await ok.post(SECRET)).json();
  assertEquals(summary.enfileirados, 2);
  assertEquals("enqueue_codigo" in summary, false);
});

Deno.test("isca: erro de banco no job vira texto fixo por etapa no last_error e no log", async () => {
  const cases: [Setup, string][] = [
    [
      {
        evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] },
        rpc: { apply_wa_group_sync: { data: null, error: bait("22P02") } },
      },
      "erro de banco em apply_wa_group_sync (22P02)",
    ],
    [
      {
        kind: "wa_group_members",
        evo: { findGroupInfos: [{ status: 200, body: info(["1@s.whatsapp.net"]) }] },
        rpc: { apply_wa_group_members: { data: null, error: bait("23502") } },
      },
      "erro de banco em apply_wa_group_members (23502)",
    ],
    [
      { accountError: Object.assign(new Error(BAIT.join(" ")), { code: "PGRST116" }) },
      "erro de banco em conta (PGRST116)",
    ],
    [{ kind: "wa_group_members", groupError: new TypeError(BAIT.join(" ")) }, "erro de banco em grupo (TypeError)"],
    [
      {
        kind: "wa_profile_fetch",
        evo: { fetchInstances: [{ status: 200, body: [mine({ profileName: "Loja Teste" })] }] },
        rpc: { set_wa_profile_name: { data: null, error: bait("42501") } },
      },
      "erro de banco em set_wa_profile_name (42501)",
    ],
    [
      {
        evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] },
        rpc: { apply_wa_group_sync: { data: { x: 1 }, error: null } },
      },
      "erro de banco em apply_wa_group_sync (SEM_RESPOSTA)",
    ],
  ];
  for (const [s, expected] of cases) {
    const t = setup(s);
    await t.post(SECRET);
    assertEquals([t.finished()?.p_ok, t.finished()?.p_retry, t.finished()?.p_error], [false, true, expected]);
    noBait([...t.logs, String(t.finished()?.p_error)]);
  }
});

Deno.test("not_owner é contado e o claim que falha devolve 500", async () => {
  const t = setup({
    evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] },
    rpc: { finish_job: { data: "not_owner", error: null } },
  });
  const body = await (await t.post(SECRET)).json();
  assertEquals([body.not_owner, body.concluidos], [1, 0]);

  const broken = setup({ rpc: { claim_jobs: { data: null, error: { message: "boom" } } } });
  assertEquals((await broken.post(SECRET)).status, 500);
});

// regra do _shared (af40407) na cópia local: código por lista permitida, nunca texto do próprio erro
Deno.test("codeOf: só código da lista permitida; texto, classe de SQLSTATE fora da lista e status fora da faixa não", () => {
  class FalhaComNome extends Error {
    override name = "token=segredo";
  }
  const cases: [unknown, string][] = [
    [{ code: "22P02", message: "x" }, "22P02"],
    [{ code: "P0002" }, "P0002"],
    [{ code: "PGRST116" }, "PGRST116"],
    [{ status: 503 }, "http_503"],
    [{ statusCode: "404" }, "http_404"],
    [new DOMException("x", "AbortError"), "AbortError"],
    [new DOMException("x", "TimeoutError"), "TimeoutError"],
    [new DOMException("x", "NotFoundError"), "DOMException"],
    [new TypeError("https://interno.exemplo.com/caminho"), "TypeError"],
    [new FalhaComNome("x"), "Error"],
    [{ code: "token=segredo" }, "desconhecido"],
    [{ code: "ZZ999" }, "desconhecido"],
    [{ code: "PGRST1160" }, "desconhecido"],
    [{ status: 1000 }, "desconhecido"],
    [{ status: 503.5 }, "desconhecido"],
    [{ statusCode: "5581" }, "desconhecido"],
    [{ name: "https://interno.exemplo.com/caminho" }, "desconhecido"],
    ["5581977776666", "desconhecido"],
    [null, "desconhecido"],
  ];
  for (const [err, expected] of cases) assertEquals(codeOf(err), expected, JSON.stringify(err));
});

Deno.test("isca: código fora da lista vira desconhecido no last_error e no log", async () => {
  const t = setup({
    evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] },
    rpc: { apply_wa_group_sync: { data: null, error: bait("token=segredo") } },
  });
  await t.post(SECRET);
  assertEquals(t.finished()?.p_error, "erro de banco em apply_wa_group_sync (desconhecido)");
  noBait([...t.logs, String(t.finished()?.p_error)]);
});

// revisão da pasta do Instagram: SQLSTATE só por código exato; cada campo lido uma vez; getter ou Proxy que lança
Deno.test("codeOf: SQLSTATE fora da lista exata, getter que troca o valor e erro que lança viram desconhecido", () => {
  let reads = 0;
  const flipping = {
    get status() {
      reads++;
      return reads === 1 ? 503 : "token=segredo";
    },
  };
  assertEquals(codeOf(flipping), "http_503");
  assertEquals(reads, 1);
  let codeReads = 0;
  const flippingCode = {
    get code() {
      codeReads++;
      return codeReads === 1 ? "57014" : "token=segredo";
    },
  };
  assertEquals(codeOf(flippingCode), "57014");
  const throwing = {
    get status(): number {
      throw new Error("token=segredo");
    },
  };
  const proxy = new Proxy({}, {
    get() {
      return undefined;
    },
    getPrototypeOf() {
      throw new Error("token=segredo");
    },
  });
  const cases: [unknown, string][] = [
    [{ code: "22000" }, "desconhecido"],
    [{ code: "42P99" }, "desconhecido"],
    [{ code: "P0003" }, "desconhecido"],
    [{ code: "57014" }, "57014"],
    [{ code: "40P01" }, "40P01"],
    [throwing, "desconhecido"],
    [proxy, "desconhecido"],
  ];
  for (const [err, expected] of cases) assertEquals(codeOf(err), expected);
});

// B4.2g: o enqueue dos disparos vem logo depois da manutenção, a cada invocação; falha dele não para e vai só com o
// código (resumo e log)
Deno.test("B4.2g: enqueue_wa_group_sends depois da manutenção; falha só com o código no resumo e no log", async () => {
  const ok = setup({ jobs: 0 });
  const okSummary = await (await ok.post(SECRET)).json();
  assertEquals(ok.calls.map((c) => c.fn).slice(0, 3), ["enqueue_wa_maintenance", "enqueue_wa_group_sends", "claim_jobs"]);
  assertEquals("disparos_codigo" in okSummary, false);
  for (const [code, expected] of [["40P01", "40P01"], ["isca-fora-da-lista", "desconhecido"]]) {
    const t = setup({ jobs: 1, kind: "wa_group_members", rpc: { enqueue_wa_group_sends: { data: null, error: bait(code) } } });
    const res = await t.post(SECRET);
    const text = await res.text();
    assertEquals(JSON.parse(text).disparos_codigo, expected);
    // os jobs da fila seguem
    assertEquals(t.rpcs("claim_jobs").length >= 1, true);
    assert(t.logs.some((l) => l.includes("enqueue dos disparos falhou") && l.includes(`"codigo":"${expected}"`)));
    noBait([text, ...t.logs]);
  }
});

Deno.test("B4.2g: wa_group_send pega a claim mesmo sem o filtro de sincronização e com a conta fora de connected", async () => {
  for (const status of ["connected", "disconnected"]) {
    const t = setup({
      kind: "wa_group_send",
      payload: { wa_account_id: ACC },
      prefix: null,
      account: { status },
      rpc: { claim_wa_group_send: { data: { result: "gate_closed" }, error: null } },
    });
    await t.post(SECRET);
    assertEquals(t.rpcs("claim_wa_group_send"), [{ p_wa_account_id: ACC, p_job_id: 100, p_claim_token: "tok" }]);
    assertEquals(t.finished(), { p_id: 100, p_claim_token: "tok", p_ok: true, p_error: null, p_retry: true });
    assertEquals(t.evoCalls, []);
  }
  assert(KINDS.includes("wa_group_send") && KINDS_AFTER_FIRST.includes("wa_group_send"));
});

// B19a: grupos automáticos (job wa_group_create)
const RG = "66666666-6666-4666-8666-666666666666";
const NEW_JID = "120363777777777777@g.us";
const INVITE = "SEGREDOconviteABCDEF12";
const SIGNED = "https://isca.supabase.co/storage/v1/object/sign/mw-flow-assets/foto.png?token=ISCA";
const createClaim = (extra: Record<string, unknown> = {}) => ({
  data: { result: "create", token: "tok-create", subject: "MW teste Turma 2", description: "Regras",
    participants: [], promote: false, ...extra },
  error: null,
});
const stepsClaim = (extra: Record<string, unknown> = {}) => ({
  data: { result: "steps", group_jid: NEW_JID, send_rule: "announcement", edit_rule: "locked", invite: true,
    picture: { bucket: "mw-flow-assets", path: "w/foto.png" }, ...extra },
  error: null,
});
const rotation = (s: Setup = {}) =>
  setup({ kind: "wa_group_create", payload: { wa_account_id: ACC, rotation_group_id: RG }, signed: SIGNED, ...s });
const evoRoutes = (t: { evoCalls: string[] }) => t.evoCalls.map((u) => u.split("?")[0].split("/").slice(3, 5).join("/"));
const ROTATION_SECRETS = [...SECRETS, NEW_JID, INVITE, SIGNED, "MW teste Turma 2", "Regras"];

Deno.test("B19a wa_group_create: create com a tentativa gravada, depois regras, convite e foto, cada etapa gravada", async () => {
  const t = rotation({
    rpc: { claim_wa_group_create: [createClaim(), stepsClaim()] },
    evo: {
      create: [{ status: 201, body: { id: NEW_JID, subject: "MW teste Turma 2", participants: [] } }],
      updateSetting: [{ status: 201, body: { updateSetting: true } }, { status: 201, body: { updateSetting: true } }],
      inviteCode: [{ status: 200, body: { inviteUrl: `https://chat.whatsapp.com/${INVITE}`, inviteCode: INVITE } }],
      updateGroupPicture: [{ status: 201, body: { update: "success" } }],
    },
  });
  await t.post(SECRET);
  assertEquals(evoRoutes(t), ["instance/connectionState", "group/create", "group/updateSetting", "group/updateSetting",
    "group/inviteCode", "group/updateGroupPicture"]);
  // o create sai uma vez, com o nome, a descrição e sem participante
  assertEquals(t.evoBodies[1], { subject: "MW teste Turma 2", participants: [], description: "Regras" });
  assertEquals(t.evoBodies.slice(2, 4), [{ groupJid: NEW_JID, action: "announcement" }, { groupJid: NEW_JID, action: "locked" }]);
  assertEquals(t.evoBodies[5], { groupJid: NEW_JID, image: SIGNED });
  assertEquals(t.rpcs("apply_wa_group_created"), [{ p_rotation_group_id: RG, p_workspace_id: WS, p_token: "tok-create",
    p_outcome: "created", p_group_jid: NEW_JID, p_code: "http_201" }]);
  assertEquals(t.rpcs("apply_wa_rotation_step").map((a) => [a.p_step, a.p_invite_code]),
    [["send_rule", null], ["edit_rule", null], ["invite", INVITE], ["picture", null]]);
  // a claim (que grava a tentativa) vem antes do create
  const order = t.calls.map((c) => c.fn);
  assert(order.indexOf("claim_wa_group_create") < order.indexOf("evolution:create"), order.join(","));
  assertEquals(t.finished()?.p_ok, true);
  for (const s of ROTATION_SECRETS) assert(!t.logs.some((l) => l.includes(s)), `log contém ${s}`);
});

Deno.test("B19a wa_group_create: com o número de apoio, ele vai no create e é promovido", async () => {
  const t = rotation({
    rpc: {
      claim_wa_group_create: [createClaim({ participants: [PHONE], promote: true }),
        { data: { result: "idle", reason: "nothing" }, error: null }],
    },
    evo: { create: [{ status: 201, body: { id: NEW_JID } }] },
  });
  await t.post(SECRET);
  assertEquals(t.evoBodies[1], { subject: "MW teste Turma 2", participants: [PHONE], description: "Regras",
    promoteParticipants: true });
  noSecretsInLogs(t.logs);
});

Deno.test("B19a wa_group_create: sem resposta, 429, 5xx ou 2xx sem o jid é unknown; 4xx é failed; nada de etapa nem 2º create", async () => {
  const cases: [Reply, string, string][] = [
    ["rede", "unknown", "rede"],
    ["prazo", "unknown", "prazo"],
    [{ status: 500 }, "unknown", "http_500"],
    [{ status: 429 }, "unknown", "http_429"],
    [{ status: 201, body: { subject: "MW teste Turma 2" } }, "unknown", "http_201"],
    [{ status: 201, body: { id: "isca@s.whatsapp.net" } }, "unknown", "http_201"],
    [{ status: 400, body: { message: ["x"] } }, "failed", "http_400"],
    [{ status: 403 }, "failed", "http_403"],
  ];
  for (const [reply, outcome, code] of cases) {
    const t = rotation({
      rpc: { claim_wa_group_create: [createClaim(), stepsClaim()] },
      evo: { create: [reply] },
      evoTimeoutMs: reply === "prazo" ? 50 : undefined,
    });
    await t.post(SECRET);
    const label = JSON.stringify(reply);
    assertEquals(t.evoCalls.filter((u) => u.includes("/group/create")).length, 1, label);
    assertEquals(t.rpcs("apply_wa_group_created").map((a) => [a.p_outcome, a.p_group_jid, a.p_code]),
      [[outcome, null, code]], label);
    assertEquals([t.rpcs("claim_wa_group_create").length, t.rpcs("apply_wa_rotation_step").length], [1, 0], label);
    assertEquals(t.finished()?.p_ok, true, label);
    noSecretsInLogs(t.logs);
  }
});

Deno.test("B19a wa_group_create: claim idle, conta fora de connected, instância fora de open ou sem tempo: nada sai", async () => {
  const idle = rotation({ rpc: { claim_wa_group_create: { data: { result: "idle", reason: "gate_closed" }, error: null } } });
  await idle.post(SECRET);
  assertEquals([evoRoutes(idle), idle.finished()?.p_ok], [["instance/connectionState"], true]);
  const off = rotation({ account: { status: "disconnected" } });
  await off.post(SECRET);
  assertEquals([off.rpcs("claim_wa_group_create").length, off.evoCalls.length], [0, 0]);
  const closed = rotation({
    evo: { connectionState: [{ status: 200, body: { instance: { instanceName: INSTANCE, state: "close" } } }] },
  });
  await closed.post(SECRET);
  assertEquals([closed.rpcs("claim_wa_group_create").length, evoRoutes(closed)], [0, ["instance/connectionState"]]);
  // sem tempo para a claim, o create inteiro e o resultado: reagenda antes de gravar a tentativa
  const late = rotation({ config: { invocationMs: 45_000 } });
  await late.post(SECRET);
  assertEquals([late.rpcs("claim_wa_group_create").length, late.rpcs("reschedule_job").length], [0, 1]);
  const bad = rotation({ payload: { wa_account_id: ACC } });
  await bad.post(SECRET);
  assertEquals([bad.rpcs("claim_wa_group_create").length, bad.finished()?.p_error], [0, "payload inválido"]);
});

Deno.test("B19a wa_group_create: sem o filtro de sincronização o job roda (a trava de criação é a da claim)", async () => {
  const t = rotation({
    prefix: null,
    rpc: { claim_wa_group_create: { data: { result: "idle", reason: "gate_closed" }, error: null } },
  });
  await t.post(SECRET);
  assertEquals(t.rpcs("claim_wa_group_create").length, 1);
});

Deno.test("B19a etapas: regra com erro repete pelo job sem gravar; convite 404 é definitivo (nunca broken); foto com erro conta e segue", async () => {
  const rule = rotation({ rpc: { claim_wa_group_create: stepsClaim() }, evo: { updateSetting: [{ status: 500 }] } });
  await rule.post(SECRET);
  assertEquals([rule.rpcs("apply_wa_rotation_step").length, rule.finished()?.p_retry, rule.finished()?.p_ok],
    [0, true, false]);
  assertEquals(rule.evoCalls.filter((u) => u.includes("/inviteCode")).length, 0);
  const invite = rotation({
    rpc: { claim_wa_group_create: stepsClaim({ send_rule: undefined, edit_rule: undefined }) },
    evo: { inviteCode: [{ status: 404 }] },
  });
  await invite.post(SECRET);
  assertEquals([invite.rpcs("apply_wa_rotation_step").length, invite.finished()?.p_retry], [0, false]);
  const odd = rotation({
    rpc: { claim_wa_group_create: stepsClaim({ send_rule: undefined, edit_rule: undefined }) },
    evo: { inviteCode: [{ status: 200, body: { inviteCode: "curto" } }] },
  });
  await odd.post(SECRET);
  assertEquals([odd.rpcs("apply_wa_rotation_step").length, odd.finished()?.p_error],
    [0, "Evolution inviteCode: formato inesperado"]);
  for (const [signed, reply] of [[null, undefined], [SIGNED, { status: 500 }]] as [string | null, Reply | undefined][]) {
    const pic = rotation({
      signed,
      rpc: { claim_wa_group_create: stepsClaim({ send_rule: undefined, edit_rule: undefined, invite: false }) },
      evo: reply ? { updateGroupPicture: [reply] } : {},
    });
    await pic.post(SECRET);
    assertEquals([pic.rpcs("apply_wa_rotation_step").map((a) => a.p_step), pic.finished()?.p_ok], [["picture_failed"], true]);
    for (const s of ROTATION_SECRETS) assert(!pic.logs.some((l) => l.includes(s)), `log contém ${s}`);
  }
  const wrong = rotation({ rpc: { claim_wa_group_create: stepsClaim({ group_jid: "isca@s.whatsapp.net" }) } });
  await wrong.post(SECRET);
  assertEquals([wrong.evoCalls.length, wrong.finished()?.p_retry], [1, false]);
});

Deno.test("B19a wa_group_members: a contagem vai para a wa_rotation_after_count; erro nela só vai para o log", async () => {
  const t = setup({
    kind: "wa_group_members",
    evo: { findGroupInfos: [{ status: 200, body: info([OWNER, "5581911112222@s.whatsapp.net"]) }] },
  });
  await t.post(SECRET);
  assertEquals(t.rpcs("wa_rotation_after_count"), [{ p_group_id: GID, p_workspace_id: WS, p_members: 2 }]);
  const err = setup({
    kind: "wa_group_members",
    evo: { findGroupInfos: [{ status: 200, body: info([OWNER]) }] },
    rpc: { wa_rotation_after_count: { data: null, error: { code: "57014", message: "isca 5581988887777" } } },
  });
  await err.post(SECRET);
  assertEquals(err.finished()?.p_ok, true);
  assert(err.logs.some((l) => l.includes("contagem do grupo automático falhou") && l.includes("57014")));
  noSecretsInLogs(err.logs);
  assert(KINDS.includes("wa_group_create") && KINDS_AFTER_FIRST.includes("wa_group_create"));
});

// L.38: conta liberada pela Wolf (sync_released_at com o número de agora igual ao liberado)
const RELEASED: Partial<AccountRow> = { sync_released_at: new Date(T0 - 3_600_000).toISOString(), sync_released_phone: PHONE };

Deno.test("L.38: conta liberada, com e sem o MW_WA_SYNC_ONLY_PREFIX: todos os grupos vão para a apply (o teto é dela)", async () => {
  for (const prefix of [undefined, null]) {
    const t = setup({ prefix, account: RELEASED, evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] } });
    await t.post(SECRET);
    const sent = t.rpcs("apply_wa_group_sync")[0]?.p_groups as { id: string }[] | undefined;
    assertEquals(sent?.map((g) => g.id), [GROUP_JID, "120363888888888888@g.us"], String(prefix));
    assertEquals(t.finished()?.p_ok, true);
    assert(!t.logs.some((l) => l.includes("Grupo real")));
  }
});

Deno.test("L.38: liberada com outro número (reconectou) ou desligada no meio: volta ao filtro de prova", async () => {
  for (const account of [{ ...RELEASED, sync_released_phone: "5581900001111" }, { sync_released_at: null }]) {
    const t = setup({ account, evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] } });
    await t.post(SECRET);
    assertEquals((t.rpcs("apply_wa_group_sync")[0]?.p_groups as { id: string }[]).map((g) => g.id), [GROUP_JID]);
    const off = setup({ account, prefix: null, evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] } });
    await off.post(SECRET);
    assertEquals(off.rpcs("apply_wa_group_sync").length, 0);
    assert(off.logs.some((l) => l.includes("sincronização desligada")));
  }
});

Deno.test("L.38: liberada, membros de grupo fora do prefixo (nome em cache e atual) gravados; perfil sem o prefixo roda", async () => {
  const t = setup({
    kind: "wa_group_members",
    prefix: null,
    account: RELEASED,
    group: { subject: "Família Silva" },
    evo: { findGroupInfos: [{ status: 200, body: info([`${PHONE}@s.whatsapp.net`, "4455@lid"], { subject: "Família Silva" }) }] },
  });
  await t.post(SECRET);
  assertEquals(t.rpcs("mark_wa_group_out_of_filter").length, 0);
  assertEquals(t.rpcs("apply_wa_group_members").length, 1);
  assertEquals(t.finished()?.p_ok, true);
  assert(!t.logs.some((l) => l.includes("Família Silva")));
  const p = setup({ kind: "wa_profile_fetch", prefix: null, account: RELEASED,
    evo: { fetchInstances: [{ status: 200, body: [mine({ profileName: "Loja Teste" })] }] } });
  await p.post(SECRET);
  assert(p.evoCalls.some((u) => u.includes("/instance/fetchInstances")));
  assert(!p.logs.some((l) => l.includes("sincronização desligada")));
});

// ---- B22d: a foto do grupo copiada para o bucket privado (wa_group_picture)
const PIC_URL = "https://pps.whatsapp.net/v/t61.24694-24/foto_n.jpg?ccb=11-4&oh=01_AQ&oe=6800";
const PIC_KEY = "https://pps.whatsapp.net/v/t61.24694-24/foto_n.jpg";
const OLD = `gp-${"d".repeat(32)}.jpg`;

Deno.test("B22d wa_group_picture: foto nova baixada, gravada com nome opaco e a chave sem a query; a antiga é apagada", async () => {
  const t = setup({ kind: "wa_group_picture", group: { picture_url: PIC_URL, picture_key: null },
    rpc: { set_wa_group_picture: { data: { result: "applied", old_path: OLD }, error: null } } });
  await t.post(SECRET);
  assertEquals([t.finished()?.p_ok, t.finished()?.p_error], [true, null]);
  assertEquals(t.rpcs("fetchPicture"), [{ url: PIC_URL, maxBytes: 1_048_576 }]);
  const stored = t.rpcs("storePicture")[0] as { path: string; type: string; n: number };
  assert(/^gp-[0-9a-f]{32}\.jpg$/.test(stored.path) && stored.type === "image/jpeg" && stored.n === 3, JSON.stringify(stored));
  assertEquals(t.rpcs("set_wa_group_picture"), [{ p_group_id: GID, p_workspace_id: WS, p_path: stored.path, p_key: PIC_KEY }]);
  assertEquals(t.rpcs("removePicture"), [{ path: OLD }]);
  // nada da Evolution, do link nem do caminho no log
  assertEquals(t.evoCalls.length, 0);
  assert(!t.logs.some((l) => l.includes("pps.whatsapp") || l.includes(stored.path) || l.includes(OLD)), t.logs.join("\n"));
  noSecretsInLogs(t.logs);
});

Deno.test("B22d wa_group_picture: mesma chave não baixa; sem link limpa e apaga a antiga; fora do filtro não faz nada", async () => {
  const same = setup({ kind: "wa_group_picture", group: { picture_url: PIC_URL, picture_key: PIC_KEY } });
  await same.post(SECRET);
  assertEquals([same.rpcs("fetchPicture").length, same.rpcs("set_wa_group_picture").length, same.finished()?.p_ok],
    [0, 0, true]);
  const gone = setup({ kind: "wa_group_picture", group: { picture_url: null, picture_key: PIC_KEY },
    rpc: { set_wa_group_picture: { data: { result: "applied", old_path: OLD }, error: null } } });
  await gone.post(SECRET);
  assertEquals([gone.rpcs("fetchPicture").length, gone.rpcs("storePicture").length], [0, 0]);
  assertEquals(gone.rpcs("set_wa_group_picture"), [{ p_group_id: GID, p_workspace_id: WS, p_path: null, p_key: null }]);
  assertEquals(gone.rpcs("removePicture"), [{ path: OLD }]);
  const out = setup({ kind: "wa_group_picture", group: { subject: "Grupo Real", picture_url: PIC_URL } });
  await out.post(SECRET);
  assertEquals([out.rpcs("fetchPicture").length, out.rpcs("set_wa_group_picture").length], [0, 0]);
});

Deno.test("B22d wa_group_picture: link fora do WhatsApp, foto que não baixa ou não é imagem: termina sem gravar", async () => {
  for (const s of [
    { group: { picture_url: "https://evil.exemplo.com/foto.jpg", picture_key: null } },
    { group: { picture_url: "https://pps.whatsapp.net.evil.com/a.jpg", picture_key: null } },
    { group: { picture_url: PIC_URL, picture_key: null }, picture: null },
    { group: { picture_url: PIC_URL, picture_key: null }, picture: { bytes: new Uint8Array([1]), type: "image/gif" } },
  ] as Setup[]) {
    const t = setup({ kind: "wa_group_picture", ...s });
    await t.post(SECRET);
    assertEquals([t.rpcs("storePicture").length, t.rpcs("set_wa_group_picture").length, t.finished()?.p_ok], [0, 0, true],
      JSON.stringify(s.group));
    assert(t.logs.some((l) => l.startsWith("warn") && l.includes("foto do grupo")), t.logs.join("\n"));
  }
});

Deno.test("B22d wa_group_picture: Storage fora repete pelo job sem gravar; apagar a antiga que falha só vai para o log", async () => {
  const down = setup({ kind: "wa_group_picture", group: { picture_url: PIC_URL, picture_key: null },
    storeError: new Error("storage fora") });
  await down.post(SECRET);
  assertEquals([down.finished()?.p_ok, down.finished()?.p_retry, down.rpcs("set_wa_group_picture").length], [false, true, 0]);
  const keep = setup({ kind: "wa_group_picture", group: { picture_url: PIC_URL, picture_key: null },
    rpc: { set_wa_group_picture: { data: { result: "applied", old_path: OLD }, error: null } }, removeError: new Error("x") });
  await keep.post(SECRET);
  assertEquals(keep.finished()?.p_ok, true);
  assert(keep.logs.some((l) => l.includes("foto antiga do grupo não apagada")), keep.logs.join("\n"));
  // grupo apagado entre a leitura e a gravação: termina ok
  const vanished = setup({ kind: "wa_group_picture", group: { picture_url: PIC_URL, picture_key: null },
    rpc: { set_wa_group_picture: { data: null, error: { code: "P0002", message: "x" } } } });
  await vanished.post(SECRET);
  assertEquals(vanished.finished()?.p_ok, true);
});

Deno.test("B22d sincronização: depois da apply_wa_group_sync, a fila das fotos; erro nela só vai para o log", async () => {
  const t = setup({ evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] } });
  await t.post(SECRET);
  assertEquals(t.rpcs("enqueue_wa_group_pictures"), [{ p_wa_account_id: ACC }]);
  const order = t.calls.map((c) => c.fn).filter((f) => f === "apply_wa_group_sync" || f === "enqueue_wa_group_pictures");
  assertEquals(order, ["apply_wa_group_sync", "enqueue_wa_group_pictures"]);
  const bad = setup({ evo: { fetchAllGroups: [{ status: 200, body: groupsBody }] },
    rpc: { enqueue_wa_group_pictures: { data: null, error: { code: "42883", message: "x" } } } });
  await bad.post(SECRET);
  assertEquals(bad.finished()?.p_ok, true);
  assert(bad.logs.some((l) => l.includes("fila das fotos dos grupos falhou")), bad.logs.join("\n"));
  // o kind novo está na claim e o payload sem grupo é inválido
  assert(KINDS.includes("wa_group_picture") && KINDS_AFTER_FIRST.includes("wa_group_picture"));
  const inval = setup({ kind: "wa_group_picture", payload: { wa_account_id: ACC } });
  await inval.post(SECRET);
  assertEquals([inval.finished()?.p_ok, inval.finished()?.p_retry], [false, false]);
});

// ---- auditoria 14/11: o prazo antes das chamadas ao Storage e a foto nova que o banco não aceitou
Deno.test("auditoria 14/11 wa_group_picture: sem tempo depois do download, o upload não começa e o job volta para a fila", async () => {
  const t = setup({ kind: "wa_group_picture", group: { picture_url: PIC_URL, picture_key: null }, pictureMs: 112_000 });
  await t.post(SECRET);
  assertEquals([t.rpcs("storePicture").length, t.rpcs("set_wa_group_picture").length, t.rpcs("reschedule_job").length],
    [0, 0, 1]);
});

Deno.test("auditoria 14/11 wa_group_picture: a foto gravada que a set_wa_group_picture não aceitou é apagada do bucket", async () => {
  for (const error of [{ code: "P0002", message: "x" }, { code: "XX000", message: "x" }]) {
    const t = setup({ kind: "wa_group_picture", group: { picture_url: PIC_URL, picture_key: null },
      rpc: { set_wa_group_picture: { data: null, error } } });
    await t.post(SECRET);
    const stored = t.rpcs("storePicture")[0] as { path: string };
    assertEquals(t.rpcs("removePicture"), [{ path: stored.path }], error.code);
    assertEquals(t.finished()?.p_ok, error.code === "P0002", error.code);
  }
  // apagar a nova que falha só vai para o log
  const t = setup({ kind: "wa_group_picture", group: { picture_url: PIC_URL, picture_key: null },
    rpc: { set_wa_group_picture: { data: null, error: { code: "XX000", message: "x" } } }, removeError: new Error("x") });
  await t.post(SECRET);
  assert(t.logs.some((l) => l.includes("foto nova do grupo não apagada")), t.logs.join("\n"));
});

Deno.test("auditoria 14/11 wa_group_create: sem tempo antes da URL assinada da foto, o Storage não é chamado e o job volta", async () => {
  const t = rotation({
    rpc: { claim_wa_group_create: stepsClaim({ send_rule: undefined, edit_rule: undefined, invite: false }) },
    rpcMs: { claim_wa_group_create: 125_000 },
  });
  await t.post(SECRET);
  assertEquals([t.rpcs("apply_wa_rotation_step").length, t.evoCalls.filter((u) => u.includes("updateGroupPicture")).length,
    t.rpcs("reschedule_job").length], [0, 0, 1]);
});
Deno.test("auditoria 14/11: o motivo do reagendamento é a chamada ao Storage que não começou", async () => {
  const pic = setup({ kind: "wa_group_picture", group: { picture_url: PIC_URL, picture_key: null }, pictureMs: 112_000 });
  await pic.post(SECRET);
  assert(pic.logs.some((l) => l.includes("sem tempo na invocação (storage)")), pic.logs.join("\n"));
  const rot = rotation({
    rpc: { claim_wa_group_create: stepsClaim({ send_rule: undefined, edit_rule: undefined, invite: false }) },
    rpcMs: { claim_wa_group_create: 125_000 },
  });
  await rot.post(SECRET);
  assert(rot.logs.some((l) => l.includes("sem tempo na invocação (signedUrl)")), rot.logs.join("\n"));
});
