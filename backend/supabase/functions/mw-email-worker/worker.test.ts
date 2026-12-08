import { assert, assertEquals } from "jsr:@std/assert@1";
import type { ResendClient, ResendResponse } from "../mw-email-domain/resend.ts";
import { createHandler, type Deps, type DomainRow, KIND, paced, type RpcResult, secretMatches } from "./worker.ts";

const SECRET = "mw-cron-SEGREDO-de-teste";
const WS = "11111111-1111-4111-8111-111111111111";
const ID = "22222222-2222-4222-8222-222222222222";
const RESEND_ID = "4dd369bc-aa82-4ff3-97de-514ae3000ee0";
const OTHER_ID = "5ee369bc-aa82-4ff3-97de-514ae3000ee1";
const NAME = "news.cliente.com.br";
const SEEN = "2026-10-07T14:00:00.123456+00:00";
const RECORDS = [
  { record: "DKIM", name: "resend._domainkey.news", type: "TXT", ttl: "Auto", status: "verified", value: "p=abc" },
];
const T0 = 1_800_000_000_000;

type Call = { fn: string; args: Record<string, unknown> };
type Setup = {
  action?: string;
  row?: Partial<DomainRow> | null;
  // respostas do Resend por método, na ordem
  resend?: Partial<Record<keyof ResendClient, ResendResponse[]>>;
  // respostas fixas de RPC por nome (o resto tem resposta padrão)
  rpc?: Record<string, RpcResult>;
  jobs?: number;
  // linha lida de novo depois do attach recusado ou do 404
  rowAfter?: Partial<DomainRow> | null;
  config?: Deps["config"];
  // DNS falso por nome: registros TXT, "nx" (não existe) ou "erro" (falha de DNS); nome ausente = "nx"
  dns?: Record<string, string[][] | "nx" | "erro">;
};

function r(status: number | null, body: unknown = null, retryAfter: number | null = null): ResendResponse {
  return { status, body, retryAfter };
}
const domainBody = (status: string, id = RESEND_ID) => ({ object: "domain", id, name: NAME, status, records: RECORDS });
const list = (...data: { id: string; name: string }[]) => r(200, { object: "list", has_more: false, data });

function setup(s: Setup = {}) {
  let clock = T0;
  const calls: Call[] = [];
  const resendCalls: { method: string; arg: string; at: number }[] = [];
  const logs: string[] = [];
  const dnsCalls: string[] = [];
  let jobsLeft = s.jobs ?? 1;
  let reads = 0;
  const row: DomainRow | null = s.row === null ? null : {
    id: ID,
    workspace_id: WS,
    name: NAME,
    status: "pending",
    resend_domain_id: RESEND_ID,
    verify_requested_at: SEEN,
    ...s.row,
  };
  const q = { create: [], list: [], get: [], verify: [], remove: [], ...s.resend } as Record<string, ResendResponse[]>;
  const fake = (method: string) => (arg: string | null) => {
    resendCalls.push({ method, arg: arg ?? "-", at: clock });
    return Promise.resolve(q[method].shift() ?? r(500));
  };
  const resend: ResendClient = {
    create: fake("create"),
    list: fake("list"),
    get: fake("get"),
    verify: fake("verify"),
    remove: fake("remove"),
  };
  const defaults: Record<string, RpcResult> = {
    enqueue_email_domain_checks: { data: 3, error: null },
    finish_job: { data: "done", error: null },
    reschedule_job: { data: "pending", error: null },
    email_domain_apply_check: { data: "applied", error: null },
    email_domain_mark_missing: { data: "applied", error: null },
    email_domain_begin_verify: { data: [{ call_provider: true, status: "not_started" }], error: null },
    email_domain_mark_verify: { data: true, error: null },
    email_domain_claim_create: { data: "first", error: null },
    email_domain_attach: { data: true, error: null },
    email_domain_delete: { data: true, error: null },
    notify_workspace: { data: true, error: null },
    email_domain_set_dmarc: { data: "applied", error: null },
    email_domain_set_tracking: { data: "applied", error: null },
    email_domain_check_ticket: { data: 7, error: null },
  };
  const deps: Deps = {
    cronSecret: SECRET,
    rpc(fn, args) {
      calls.push({ fn, args });
      if (fn === "claim_jobs") {
        if (jobsLeft <= 0) return Promise.resolve({ data: [], error: null });
        jobsLeft--;
        return Promise.resolve({
          data: [{
            id: 100 + jobsLeft,
            workspace_id: WS,
            kind: KIND,
            payload: { email_domain_id: ID, action: s.action ?? "check" },
            claim_token: "tok",
          }],
          error: null,
        });
      }
      return Promise.resolve(s.rpc?.[fn] ?? defaults[fn] ?? { data: null, error: { message: `rpc ${fn} inesperada` } });
    },
    domain(id, ws) {
      calls.push({ fn: "domain", args: { id, ws } });
      reads++;
      if (reads > 1 && s.rowAfter !== undefined) {
        return Promise.resolve(s.rowAfter === null || !row ? null : { ...row, ...s.rowAfter });
      }
      return Promise.resolve(row);
    },
    resend,
    resolveTxt(name) {
      dnsCalls.push(name);
      const v = s.dns?.[name] ?? "nx";
      if (v === "nx") return Promise.reject(new Deno.errors.NotFound(`no record ${name}`));
      if (v === "erro") return Promise.reject(new Error(`dns timeout ${name}`));
      return Promise.resolve(v);
    },
    log: (level, entry) => logs.push(`${level} ${JSON.stringify(entry)}`),
    now: () => clock,
    sleep: (ms) => {
      clock += ms;
      return Promise.resolve();
    },
    config: s.config,
  };
  const handler = createHandler(deps);
  const post = (secret?: string, method = "POST") =>
    handler(new Request("https://x.supabase.co/functions/v1/mw-email-worker", {
      method,
      headers: secret === undefined ? {} : { "x-mw-cron-secret": secret },
    }));
  const fns = () => calls.map((c) => c.fn);
  const args = (fn: string) => calls.filter((c) => c.fn === fn).map((c) => c.args);
  return { deps, post, calls, fns, args, resendCalls, logs, dnsCalls };
}

// --- segredo do cron ---

Deno.test("sem header, header errado, de outro tamanho ou vazio: 401 sem RPC, sem Resend e sem o segredo no log", async () => {
  for (const given of [undefined, "mw-cron-SEGREDO-de-testX", "curto", SECRET + "a", ""]) {
    const t = setup();
    const res = await t.post(given);
    assertEquals(res.status, 401);
    assertEquals(await res.text(), "unauthorized");
    assertEquals(t.calls.length, 0);
    assertEquals(t.resendCalls.length, 0);
    assert(!t.logs.join("\n").includes(SECRET));
  }
});

Deno.test("segredo não configurado: 401 mesmo com header vazio", async () => {
  const t = setup();
  const handler = createHandler({ ...t.deps, cronSecret: "" });
  const res = await handler(new Request("https://x/", { method: "POST", headers: { "x-mw-cron-secret": "" } }));
  assertEquals(res.status, 401);
  assertEquals(t.calls.length, 0);
});

Deno.test("GET: 405 sem RPC", async () => {
  const t = setup();
  assertEquals((await t.post(SECRET, "GET")).status, 405);
  assertEquals(t.calls.length, 0);
});

Deno.test("secretMatches: igual true; diferente no conteúdo ou no tamanho false", async () => {
  assertEquals(await secretMatches(SECRET, SECRET), true);
  assertEquals(await secretMatches("mw-cron-SEGREDO-de-testX", SECRET), false);
  assertEquals(await secretMatches(SECRET + SECRET, SECRET), false);
  assertEquals(await secretMatches("", SECRET), false);
});

Deno.test("segredo certo: enqueue, claim só de email_domain_check, resumo sem o segredo", async () => {
  const t = setup({ resend: { get: [r(200, domainBody("pending"))] } });
  const res = await t.post(SECRET);
  assertEquals(res.status, 200);
  const summary = await res.json();
  assertEquals([summary.enfileirados, summary.pegos, summary.concluidos], [3, 1, 1]);
  assertEquals(t.fns()[0], "enqueue_email_domain_checks");
  for (const a of t.args("claim_jobs")) assertEquals(a.p_kinds, [KIND]);
  assert(!t.logs.join("\n").includes(SECRET));
});

// --- check ---

Deno.test("check: 1 GET e apply_check com o verify_requested_at lido antes do GET", async () => {
  const t = setup({ resend: { get: [r(200, domainBody("verified"))] } });
  await t.post(SECRET);
  assertEquals(t.resendCalls.map((c) => `${c.method}:${c.arg}`), [`get:${RESEND_ID}`]);
  assertEquals(t.args("email_domain_apply_check"), [{ p_id: ID, p_seen: SEEN, p_status: "verified", p_records: RECORDS, p_seq: 7 }]);
  assertEquals(t.args("finish_job")[0].p_ok, true);
  // log sem nome do domínio nem registros
  assert(!t.logs.join("\n").includes(NAME) && !t.logs.join("\n").includes("p=abc"));
});

Deno.test("check stale (verify no meio): job concluído, sem retry", async () => {
  const t = setup({
    resend: { get: [r(200, domainBody("failed"))] },
    rpc: { email_domain_apply_check: { data: "stale", error: null } },
  });
  await t.post(SECRET);
  assertEquals(t.args("finish_job"), [{ p_id: 100, p_claim_token: "tok", p_ok: true, p_error: null, p_retry: true }]);
});

Deno.test("check 404: mark_missing com o seen, job concluído", async () => {
  const t = setup({ resend: { get: [r(404)] } });
  await t.post(SECRET);
  assertEquals(t.args("email_domain_mark_missing"), [{ p_id: ID, p_seen: SEEN }]);
  assertEquals(t.args("email_domain_apply_check").length, 0);
  assertEquals(t.args("finish_job")[0].p_ok, true);
});

Deno.test("check 429: reagenda no Retry-After sem finish e encerra a execução", async () => {
  const t = setup({ jobs: 2, resend: { get: [r(429, null, 42)] } });
  await t.post(SECRET);
  assertEquals(t.args("reschedule_job"), [{
    p_id: 101,
    p_claim_token: "tok",
    p_run_at: new Date(T0 + 42_000).toISOString(),
  }]);
  assertEquals(t.args("finish_job").length, 0);
  assertEquals(t.args("claim_jobs").length, 1);
});

Deno.test("check 5xx e rede: retry; 400: definitivo; resposta sem o id da linha: retry", async () => {
  for (const [resp, retry] of [[r(503), true], [r(null), true], [r(400), false], [r(200, domainBody("pending", OTHER_ID)), true]] as const) {
    const t = setup({ resend: { get: [resp] } });
    await t.post(SECRET);
    const f = t.args("finish_job")[0];
    assertEquals([f.p_ok, f.p_retry], [false, retry]);
    assertEquals(t.args("email_domain_apply_check").length, 0);
  }
});

Deno.test("check de linha removida ou em creating: concluído sem Resend", async () => {
  for (const row of [null, { status: "creating", resend_domain_id: null }]) {
    const t = setup({ row });
    await t.post(SECRET);
    assertEquals(t.resendCalls.length, 0);
    assertEquals(t.args("finish_job")[0].p_ok, true);
  }
});

// --- DMARC no check (B5.4f) ---

const DMARC_OK = [["v=DMARC1; p=none; rua=mailto:dmarc@", "cliente.com.br"]];

Deno.test("dmarc: TXT do próprio domínio → ok, antes do GET do Resend; nota com o status; log sem o nome", async () => {
  const t = setup({ dns: { [`_dmarc.${NAME}`]: DMARC_OK }, resend: { get: [r(200, domainBody("verified"))] } });
  await t.post(SECRET);
  assertEquals(t.dnsCalls, [`_dmarc.${NAME}`]);
  assertEquals(t.args("email_domain_set_dmarc"), [{ p_id: ID, p_workspace_id: WS, p_status: "ok" }]);
  const order = t.fns();
  assert(order.indexOf("email_domain_set_dmarc") < order.indexOf("email_domain_apply_check"));
  const f = t.args("finish_job")[0];
  assertEquals([f.p_ok, f.p_error], [true, null]);
  assert(!t.logs.join("\n").includes(NAME) && !t.logs.join("\n").includes("cliente.com.br"));
});

Deno.test("dmarc: sem no subdomínio, cai no organizacional (cliente.com.br); com ele ok, sem ele missing", async () => {
  const ok = setup({ dns: { "_dmarc.cliente.com.br": DMARC_OK }, resend: { get: [r(200, domainBody("verified"))] } });
  await ok.post(SECRET);
  assertEquals(ok.dnsCalls, [`_dmarc.${NAME}`, "_dmarc.cliente.com.br"]);
  assertEquals(ok.args("email_domain_set_dmarc")[0].p_status, "ok");
  const missing = setup({ resend: { get: [r(200, domainBody("verified"))] } });
  await missing.post(SECRET);
  assertEquals(missing.args("email_domain_set_dmarc")[0].p_status, "missing");
  assertEquals(missing.args("finish_job")[0].p_ok, true);
});

Deno.test("dmarc: erro de DNS → unknown (o banco decide não trocar); o check do Resend segue normal", async () => {
  const t = setup({ dns: { [`_dmarc.${NAME}`]: "erro" }, resend: { get: [r(200, domainBody("verified"))] } });
  await t.post(SECRET);
  assertEquals(t.args("email_domain_set_dmarc")[0].p_status, "unknown");
  assertEquals(t.args("email_domain_apply_check").length, 1);
  assertEquals(t.args("finish_job")[0].p_ok, true);
});

Deno.test("dmarc: erro ao gravar vai para o log só com código, e o job conclui; 404 do Resend também grava o DMARC", async () => {
  const t = setup({
    dns: { [`_dmarc.${NAME}`]: DMARC_OK },
    resend: { get: [r(200, domainBody("verified"))] },
    rpc: { email_domain_set_dmarc: { data: null, error: { message: `falha com ${NAME} ISCA-DMARC`, code: "XX000" } } },
  });
  await t.post(SECRET);
  const logs = t.logs.join("\n");
  assert(logs.includes("dmarc não gravado") && logs.includes("XX000"));
  assert(!logs.includes(NAME) && !logs.includes("ISCA-DMARC"));
  assertEquals(t.args("email_domain_apply_check").length, 1);
  assertEquals(t.args("finish_job")[0].p_ok, true);
  const gone = setup({ resend: { get: [r(404)] } });
  await gone.post(SECRET);
  assertEquals(gone.args("email_domain_set_dmarc")[0].p_status, "missing");
  assertEquals(gone.args("email_domain_mark_missing").length, 1);
});

Deno.test("dmarc: em creating não consulta DNS; verify e reconcile não consultam DNS", async () => {
  const t = setup({ row: { status: "creating", resend_domain_id: null } });
  await t.post(SECRET);
  assertEquals([t.dnsCalls.length, t.args("email_domain_set_dmarc").length], [0, 0]);
  const v = setup({ action: "verify", row: { status: "not_started", verify_requested_at: null }, resend: { verify: [r(200, { object: "domain", id: RESEND_ID })] } });
  await v.post(SECRET);
  assertEquals([v.dnsCalls.length, v.args("email_domain_set_dmarc").length], [0, 0]);
});

// --- verify ---

Deno.test("verify de not_started: begin_verify, 1 POST verify e mark_verify", async () => {
  const t = setup({ action: "verify", row: { status: "not_started", verify_requested_at: null }, resend: { verify: [r(200, { object: "domain", id: RESEND_ID })] } });
  await t.post(SECRET);
  assertEquals(t.resendCalls.map((c) => c.method), ["verify"]);
  assertEquals(t.args("email_domain_mark_verify"), [{ p_id: ID }]);
  assertEquals(t.args("finish_job")[0].p_ok, true);
});

Deno.test("verify com begin_verify false (clique há menos de 60 s): sem chamar o Resend", async () => {
  const t = setup({
    action: "verify",
    row: { status: "not_started" },
    rpc: { email_domain_begin_verify: { data: [{ call_provider: false, status: "not_started" }], error: null } },
  });
  await t.post(SECRET);
  assertEquals(t.resendCalls.length, 0);
  assertEquals(t.args("email_domain_mark_verify").length, 0);
  assertEquals(t.args("finish_job")[0].p_ok, true);
});

Deno.test("verify de linha que já saiu de not_started (o clique verificou): sem begin_verify e sem Resend", async () => {
  const t = setup({ action: "verify", row: { status: "pending" } });
  await t.post(SECRET);
  assertEquals(t.args("email_domain_begin_verify").length, 0);
  assertEquals(t.resendCalls.length, 0);
});

Deno.test("verify 404: mark_missing com o verify_requested_at relido depois do begin_verify", async () => {
  const after = "2026-10-07T15:00:00.000001+00:00";
  const t = setup({ action: "verify", row: { status: "not_started" }, rowAfter: { verify_requested_at: after }, resend: { verify: [r(404)] } });
  await t.post(SECRET);
  assertEquals(t.args("email_domain_mark_missing"), [{ p_id: ID, p_seen: after }]);
  assertEquals(t.args("email_domain_mark_verify").length, 0);
});

// --- reconcile ---

Deno.test("reconcile busy: reagenda em 60 s sem Resend e segue a execução", async () => {
  const t = setup({
    action: "reconcile",
    jobs: 2,
    row: { status: "creating", resend_domain_id: null },
    rpc: { email_domain_claim_create: { data: "busy", error: null } },
  });
  await t.post(SECRET);
  assertEquals(t.resendCalls.length, 0);
  assertEquals(t.args("reschedule_job")[0].p_run_at, new Date(T0 + 60_000).toISOString());
  assertEquals(t.args("claim_jobs").length, 3);
});

Deno.test("reconcile gone: concluído sem Resend", async () => {
  const t = setup({
    action: "reconcile",
    row: { status: "creating", resend_domain_id: null },
    rpc: { email_domain_claim_create: { data: "gone", error: null } },
  });
  await t.post(SECRET);
  assertEquals(t.resendCalls.length, 0);
  assertEquals(t.args("finish_job")[0].p_ok, true);
});

Deno.test("reconcile sem domínio no Resend: libera a reserva e avisa 1 vez", async () => {
  const t = setup({ action: "reconcile", row: { status: "creating", resend_domain_id: null }, resend: { list: [list({ id: OTHER_ID, name: "outro.com.br" })] } });
  await t.post(SECRET);
  assertEquals(t.resendCalls.map((c) => c.method), ["list"]);
  assertEquals(t.args("email_domain_delete"), [{ p_id: ID, p_reason: "released" }]);
  assertEquals(t.args("notify_workspace"), [{
    p_workspace_id: WS,
    p_kind: "email_domain_released",
    p_body: `O cadastro do domínio de envio ${NAME} não terminou. Cadastre de novo.`,
  }]);
});

Deno.test("reconcile com 2 domínios do nome: vincula o primeiro e apaga o outro", async () => {
  const t = setup({
    action: "reconcile",
    row: { status: "creating", resend_domain_id: null },
    resend: { list: [list({ id: RESEND_ID, name: NAME }, { id: OTHER_ID, name: NAME })], get: [r(200, domainBody("not_started"))], remove: [r(200)] },
  });
  await t.post(SECRET);
  assertEquals(t.resendCalls.map((c) => `${c.method}:${c.arg}`), ["list:-", `get:${RESEND_ID}`, `remove:${OTHER_ID}`]);
  assertEquals(t.args("email_domain_attach"), [{ p_id: ID, p_resend_domain_id: RESEND_ID, p_status: "not_started", p_records: RECORDS }]);
});

Deno.test("reconcile com attach recusado e a linha vinculada a outro: apaga o domínio achado", async () => {
  const t = setup({
    action: "reconcile",
    row: { status: "creating", resend_domain_id: null },
    rowAfter: { status: "pending", resend_domain_id: OTHER_ID },
    rpc: { email_domain_attach: { data: false, error: null } },
    resend: { list: [list({ id: RESEND_ID, name: NAME })], get: [r(200, domainBody("not_started"))], remove: [r(200)] },
  });
  await t.post(SECRET);
  assertEquals(t.resendCalls.map((c) => `${c.method}:${c.arg}`).at(-1), `remove:${RESEND_ID}`);
  assertEquals(t.args("finish_job")[0].p_ok, true);
});

Deno.test("reconcile com list 503: retry, sem liberar", async () => {
  const t = setup({ action: "reconcile", row: { status: "creating", resend_domain_id: null }, resend: { list: [r(503)] } });
  await t.post(SECRET);
  assertEquals(t.args("email_domain_delete").length, 0);
  assertEquals(t.args("finish_job")[0].p_retry, true);
});

// --- expire ---

Deno.test("expire com o Resend dizendo verified: aplica o status e não apaga", async () => {
  const t = setup({ action: "expire", row: { status: "pending" }, resend: { get: [r(200, domainBody("verified"))] } });
  await t.post(SECRET);
  assertEquals(t.args("email_domain_apply_check")[0].p_status, "verified");
  assertEquals(t.args("email_domain_delete").length, 0);
  assertEquals(t.resendCalls.map((c) => c.method), ["get"]);
});

Deno.test("expire de pending: apaga no Resend todo domínio do nome e depois a linha (expired)", async () => {
  const t = setup({
    action: "expire",
    row: { status: "pending" },
    resend: { get: [r(200, domainBody("pending"))], list: [list({ id: RESEND_ID, name: NAME }, { id: OTHER_ID, name: NAME })], remove: [r(200), r(404)] },
  });
  await t.post(SECRET);
  assertEquals(t.resendCalls.map((c) => `${c.method}:${c.arg}`), [`get:${RESEND_ID}`, "list:-", `remove:${RESEND_ID}`, `remove:${OTHER_ID}`]);
  assertEquals(t.args("email_domain_delete"), [{ p_id: ID, p_reason: "expired" }]);
});

Deno.test("expire com DELETE 500: retry e a linha fica", async () => {
  const t = setup({ action: "expire", row: { status: "failed" }, resend: { get: [r(200, domainBody("failed"))], list: [list()], remove: [r(500)] } });
  await t.post(SECRET);
  assertEquals(t.args("email_domain_delete").length, 0);
  assertEquals(t.args("finish_job")[0].p_retry, true);
});

// --- fila, prazo e ritmo ---

// --- rastreio no check (B3d) ---

const trackedBody = (sub: unknown, open: unknown, click: unknown) => ({
  ...domainBody("verified"),
  tracking_subdomain: sub,
  open_tracking: open,
  click_tracking: click,
});

Deno.test("rastreio: o check grava subdomínio, abertura e clique do GET depois da apply_check; nota com o resultado", async () => {
  const t = setup({ resend: { get: [r(200, trackedBody("links", true, false))] } });
  await t.post(SECRET);
  assertEquals(t.args("email_domain_set_tracking"), [{
    p_id: ID,
    p_workspace_id: WS,
    p_subdomain: "links",
    p_open: true,
    p_click: false,
    p_seq: 7,
  }]);
  const order = t.fns();
  assert(order.indexOf("email_domain_apply_check") < order.indexOf("email_domain_set_tracking"));
  const f = t.args("finish_job")[0];
  assertEquals([f.p_ok, f.p_error], [true, null]);
  // sem os campos no GET (domínio sem rastreio): grava nulo
  const none = setup({ resend: { get: [r(200, domainBody("verified"))] } });
  await none.post(SECRET);
  assertEquals(none.args("email_domain_set_tracking")[0], { p_id: ID, p_workspace_id: WS, p_subdomain: null, p_open: null, p_click: null, p_seq: 7 });
});

Deno.test("rastreio: erro ao gravar (42883 antes da migration, ou outro) só vai para o log com o código; o job conclui", async () => {
  for (const code of ["42883", "XX000"]) {
    const t = setup({
      resend: { get: [r(200, trackedBody("links", true, true))] },
      rpc: { email_domain_set_tracking: { data: null, error: { message: `falha com ${NAME} ISCA-TRACKING`, code } } },
    });
    await t.post(SECRET);
    const logs = t.logs.join("\n");
    assert(logs.includes("rastreio não gravado") && logs.includes(code), code);
    assert(!logs.includes(NAME) && !logs.includes("ISCA-TRACKING"), code);
    assertEquals(t.args("finish_job")[0].p_ok, true, code);
  }
});

Deno.test("rastreio: 404, falha do GET, stale e linha em creating não gravam rastreio", async () => {
  for (const s of [
    { resend: { get: [r(404)] } },
    { resend: { get: [r(503)] } },
    { resend: { get: [r(200, trackedBody("links", true, true))] }, rpc: { email_domain_apply_check: { data: "stale", error: null } } },
    { row: { status: "creating", resend_domain_id: null } },
  ] as Setup[]) {
    const t = setup(s);
    await t.post(SECRET);
    assertEquals(t.args("email_domain_set_tracking").length, 0, JSON.stringify(s));
  }
});

// --- número da leitura (B3d2) ---

Deno.test("B3d2: check pede o número antes do GET e o leva na apply_check e na set_tracking", async () => {
  const t = setup({ resend: { get: [r(200, trackedBody("links", true, true))] } });
  await t.post(SECRET);
  const order = t.fns();
  assert(order.indexOf("email_domain_check_ticket") >= 0 && order.indexOf("email_domain_check_ticket") < order.indexOf("email_domain_apply_check"));
  assertEquals(t.args("email_domain_check_ticket"), [{ p_id: ID }]);
  assertEquals([t.args("email_domain_apply_check")[0].p_seq, t.args("email_domain_set_tracking")[0].p_seq], [7, 7]);
  // que o número vem antes do GET, o teste da ticket nula prova (sem número, nenhum GET)
  assertEquals(t.resendCalls.length, 1);
});

Deno.test("B3d2: apply_check gone não grava o rastreio; o job conclui", async () => {
  const t = setup({
    resend: { get: [r(200, trackedBody("links", true, true))] },
    rpc: { email_domain_apply_check: { data: "gone", error: null } },
  });
  await t.post(SECRET);
  assertEquals(t.args("email_domain_set_tracking").length, 0);
  assertEquals(t.args("finish_job")[0].p_ok, true);
});

Deno.test("B3d2: linha some antes do número (ticket nula): sem GET, sem apply_check, job concluído", async () => {
  const t = setup({ rpc: { email_domain_check_ticket: { data: null, error: null } }, resend: { get: [r(200, domainBody("verified"))] } });
  await t.post(SECRET);
  assertEquals(t.resendCalls.length, 0);
  assertEquals(t.args("email_domain_apply_check").length, 0);
  assertEquals(t.args("finish_job")[0].p_ok, true);
});

Deno.test("B3d2: expire pede o número antes do GET e o leva na apply_check", async () => {
  const t = setup({ action: "expire", row: { status: "pending" }, resend: { get: [r(200, domainBody("verified"))] } });
  await t.post(SECRET);
  const order = t.fns();
  assert(order.indexOf("email_domain_check_ticket") >= 0 && order.indexOf("email_domain_check_ticket") < order.indexOf("email_domain_apply_check"));
  assertEquals(t.args("email_domain_apply_check")[0].p_seq, 7);
});

Deno.test("payload inválido: falha definitiva sem ler a linha", async () => {
  const t = setup({ action: "outra" });
  await t.post(SECRET);
  assertEquals(t.args("domain").length, 0);
  assertEquals(t.args("finish_job")[0].p_retry, false);
});

Deno.test("no máximo 20 jobs por execução, um claim por vez", async () => {
  const t = setup({ jobs: 30, resend: { get: Array.from({ length: 30 }, () => r(200, domainBody("pending"))) } });
  const summary = await (await t.post(SECRET)).json();
  assertEquals(summary.pegos, 20);
  for (const a of t.args("claim_jobs")) assertEquals(a.p_limit, 1);
});

Deno.test("prazo: sem 15 s de folga dos 45 s não pega outro job", async () => {
  // sem o teto de 20, cada GET espera 500 ms do anterior: o GET do job n sai em (n - 1) × 500 ms e o claim do job n
  // em (n - 2) × 500 ms; o loop só pega enquanto passaram menos de 30 s: o 61º é pego em 29,5 s e o GET dele sai em 30 s
  const t = setup({
    jobs: 100,
    config: { maxJobs: 100 },
    resend: { get: Array.from({ length: 100 }, () => r(200, domainBody("pending"))) },
  });
  const summary = await (await t.post(SECRET)).json();
  assertEquals(summary.pegos, 61);
  assertEquals(t.resendCalls.at(-1)!.at - T0, 30_000);
});

Deno.test("paced: chamadas ao Resend com pelo menos 500 ms entre elas", async () => {
  const t = setup({
    action: "expire",
    row: { status: "pending" },
    resend: { get: [r(200, domainBody("pending"))], list: [list({ id: RESEND_ID, name: NAME })], remove: [r(200)] },
  });
  await t.post(SECRET);
  const at = t.resendCalls.map((c) => c.at);
  for (let i = 1; i < at.length; i++) assert(at[i] - at[i - 1] >= 500, `intervalo ${at[i] - at[i - 1]} ms`);
});

Deno.test("paced isolado: espera só o que falta do intervalo", async () => {
  let clock = 0;
  const waits: number[] = [];
  const inner = { get: () => Promise.resolve(r(200)) } as unknown as ResendClient;
  const p = paced(inner, () => clock, (ms) => {
    waits.push(ms);
    clock += ms;
    return Promise.resolve();
  }, 500);
  await p.get("a");
  clock += 200;
  await p.get("b");
  clock += 900;
  await p.get("c");
  assertEquals(waits, [300]);
});

// --- log sem a mensagem bruta do erro de dependência (achado de segurança do Codex, junto da L.41) ---

const LEAK = { code: "XX000", message: "falhou em https://x.supabase.co/rest/v1/rpc?token=segredo para dono@example.com" };
// o JSON inteiro do log: nada de path, URL, token nem e-mail
const leaked = (text: string) => /token=|https?:\/\/|rest\/v1|@example\.com|falhou em/.test(text);

Deno.test("log sem mensagem bruta: enqueue, aviso, job e execução inteira só com o código", async () => {
  // enqueue com erro e aviso (notify_workspace) com erro, na liberação da reserva
  const a = setup({
    action: "reconcile",
    row: { status: "creating", resend_domain_id: null },
    resend: { list: [list({ id: OTHER_ID, name: "outro.com.br" })] },
    rpc: { enqueue_email_domain_checks: { data: null, error: LEAK }, notify_workspace: { data: null, error: LEAK } },
  });
  await a.post(SECRET);
  assert(!leaked(a.logs.join("\n")), a.logs.join("\n"));
  assert(a.logs.some((l) => l.includes('"operacao":"enqueue_email_domain_checks"') && l.includes('"codigo":"XX000"')));
  assert(a.logs.some((l) => l.includes('"operacao":"notify_workspace"') && l.includes('"codigo":"XX000"')));

  // RPC do job com erro: o p_error do finish_job (vai para o banco) e o log só com o código
  const b = setup({ rpc: { email_domain_apply_check: { data: null, error: { code: "40001", message: LEAK.message } } }, resend: { get: [r(200, domainBody("pending"))] } });
  await b.post(SECRET);
  const finish = b.args("finish_job")[0];
  assertEquals([finish.p_ok, finish.p_retry, finish.p_error], [false, true, "40001"]);
  assert(!leaked(b.logs.join("\n")), b.logs.join("\n"));

  // erro que derruba a execução inteira (finish_job): 500 e log só com o código
  const c = setup({ rpc: { finish_job: { data: null, error: LEAK } }, resend: { get: [r(200, domainBody("pending"))] } });
  const res = await c.post(SECRET);
  assertEquals(res.status, 500);
  assert(!leaked(c.logs.join("\n") + (await res.text())), c.logs.join("\n"));
  assert(c.logs.some((l) => l.startsWith("error ") && l.includes('"codigo":"XX000"') && !l.includes('"classe"')));
});

// B5.3c3: código por lista permitida (errorCode do _shared): nada do name, do code fora do formato, nem do nome da
// classe do erro chega ao log ou ao p_error; o name do Resend fora da lista vira "desconhecido"
Deno.test("isca: name, code e classe do erro e name do Resend não vão para o log nem para o p_error", async () => {
  const BAIT = /5581999999999|dono@example\.com|Telefone/;
  class Telefone5581999999999 extends Error {
    override name = "5581999999999";
  }
  const cases: [unknown, string][] = [
    [{ code: "dono@example.com", name: "5581999999999", message: "x" }, "desconhecido"],
    [Object.assign(new Telefone5581999999999("falhou para dono@example.com"), { code: "dono@example.com" }), "Error"],
  ];
  for (const [error, codigo] of cases) {
    const s = setup({ rpc: { email_domain_apply_check: { data: null, error: error as never } }, resend: { get: [r(200, domainBody("pending"))] } });
    await s.post(SECRET);
    assertEquals(s.args("finish_job")[0].p_error, codigo);
    assert(!BAIT.test(s.logs.join("\n")), s.logs.join("\n"));
  }
  const p = setup({ resend: { get: [r(500, { name: "cliente_5581999999999", message: "dono@example.com" })] } });
  await p.post(SECRET);
  assertEquals(p.args("finish_job")[0].p_error, "Resend get: HTTP 500 desconhecido");
  assert(!BAIT.test(p.logs.join("\n")), p.logs.join("\n"));
});
