import { assertEquals } from "jsr:@std/assert@1";
import { createHandler, DB_TEXTS, type DbError, type Deps, type DomainRow, MSG, type RpcResult, toAscii } from "./handler.ts";
import { createResend, type ResendClient, type ResendResponse } from "./resend.ts";

const WS = "11111111-1111-4111-8111-111111111111";
const KEY = "re_test_SEGREDO";
const NAME = "news.cliente.com.br";
const RESEND_ID = "4dd369bc-aa82-4ff3-97de-514ae3000ee0";
const RECORDS = [
  { record: "SPF", name: "send", type: "MX", ttl: "Auto", status: "not_started", value: "feedback-smtp", priority: 10 },
  { record: "DKIM", name: "resend._domainkey", type: "TXT", ttl: "Auto", status: "not_started", value: "p=abc" },
];
const DOMAIN = { object: "domain", id: RESEND_ID, name: NAME, status: "not_started", region: "sa-east-1", records: RECORDS };
const SEEN_BEFORE = "2026-10-23T10:00:00.000001+00:00";
const SEEN_AFTER_BEGIN = "2026-10-23T12:00:00.000002+00:00";
const REGISTERED = r(403, { statusCode: 403, name: "validation_error", message: `The \`${NAME}\` domain has been registered already.` });

type Row = DomainRow & {
  workspace_id: string;
  removing?: boolean;
  token?: string | null;
  removingFrom?: string | null;
  tracking?: { subdomain: unknown; open: unknown; click: unknown };
  // B3d2: último número entregue pela email_domain_check_ticket
  checkSeq?: number;
};
type Queues = Record<"create" | "list" | "get" | "verify" | "remove", ResendResponse[]>;
type Setup = {
  accessError?: DbError;
  reserveError?: DbError;
  recentVerify?: boolean;
  row?: Partial<Row>;
  resend?: Partial<Queues>;
  // cliente do Resend de verdade (com fetch falso), para o teste da chave
  realResend?: ResendClient;
  domainError?: DbError;
  // claim já feito na linha do setup, há N ms (B5.2c)
  claimedAgo?: number;
  // resposta fixa do claim
  claim?: string;
  // o attach encontra a linha mudada: vinculada a outro domínio ou removida
  attachSteal?: boolean;
  attachRemoves?: boolean;
  // relógio do prazo de leitura do corpo (B5.3c3)
  now?: () => number;
  // B5.4g: campanha viva com o domínio (o begin recusa); só no delete (corrida depois do begin); abort que falha
  live?: boolean;
  liveAtDelete?: boolean;
  abortError?: DbError;
  // a linha some entre a leitura e o begin
  beginGone?: boolean;
  // B5.4g2: banco de antes da 20261203120000 (begin devolve true, sem token); partial que falha; finish com o token de
  // outra tentativa
  legacyDb?: boolean;
  partialError?: DbError;
  finishSteal?: boolean;
  // o list do Resend só responde depois deste portão
  listGate?: Promise<void>;
  // B3d: resposta da apply_check e erro da set_tracking (42883 = banco de antes da 20270102120000)
  applyCheck?: string;
  setTrackingError?: DbError;
  // B3d2: a linha some antes do número da leitura (a ticket devolve nulo)
  ticketGone?: boolean;
};
const LIVE = "Há campanhas agendadas ou em andamento com este domínio. Cancele-as ou espere terminar antes de remover.";

const LIST = (...data: { id: string; name: string }[]) => r(200, { object: "list", has_more: false, data });

function r(status: number | null, body: unknown = null, retryAfter: number | null = null): ResendResponse {
  return { status, body, retryAfter };
}

function setup(s: Setup = {}) {
  const rows = new Map<string, Row>();
  if (s.row) {
    const row: Row = {
      id: "d-1",
      workspace_id: WS,
      name: NAME,
      status: "not_started",
      resend_domain_id: RESEND_ID,
      records: RECORDS,
      verify_requested_at: SEEN_BEFORE,
      ...s.row,
    };
    rows.set(row.id, row);
  }
  const calls: string[] = [];
  const svcArgs: { fn: string; args: Record<string, unknown> }[] = [];
  const logs: Record<string, unknown>[] = [];
  const q: Queues = { create: [], list: [], get: [], verify: [], remove: [], ...s.resend };
  const next = (name: keyof Queues, arg: string) => {
    calls.push(`${name}:${arg}`);
    // um tique antes de responder, como a rede
    const wait = name === "list" && s.listGate ? s.listGate : Promise.resolve();
    return wait.then(() => new Promise<ResendResponse>((resolve) => setTimeout(() => resolve(q[name].shift() ?? r(500)), 0)));
  };
  const resend: ResendClient = s.realResend ?? {
    create: (n) => next("create", n),
    list: (after) => next("list", after ?? "-"),
    get: (id) => next("get", id),
    verify: (id) => next("verify", id),
    remove: (id) => next("remove", id),
  };
  const byWs = () => [...rows.values()].find((row) => row.workspace_id === WS) ?? null;
  const ok = (data: unknown): Promise<RpcResult> => Promise.resolve({ data, error: null });
  const fail = (error: DbError): Promise<RpcResult> => Promise.resolve({ data: null, error });
  let seq = 0;
  // relógio do claim (ms) e hora do último claim por linha, como provider_call_at
  let clock = 1_000_000;
  const claims = new Map<string, number>();
  if (s.row && s.claimedAgo !== undefined) claims.set(s.row.id ?? "d-1", clock - s.claimedAgo);

  const deps: Deps = {
    forUser: (jwt) => ({
      userId: () => Promise.resolve(jwt === "jwt" ? "user-1" : null),
      rpc(fn, args) {
        calls.push(`rpc:${fn}`);
        if (fn === "email_domain_access") return s.accessError ? fail(s.accessError) : ok(args.p_workspace_id);
        if (fn === "email_domain_reserve") {
          if (s.reserveError) return fail(s.reserveError);
          const current = byWs();
          if (current && current.name === args.p_name && current.status === "creating") {
            return ok([{ id: current.id, name: current.name, status: "creating", resend_domain_id: null }]);
          }
          if (current) return fail({ code: "22023", message: "Este workspace já tem um domínio de envio." });
          const row: Row = {
            id: `d-${++seq}`,
            workspace_id: WS,
            name: String(args.p_name),
            status: "creating",
            resend_domain_id: null,
            records: [],
            verify_requested_at: null,
          };
          rows.set(row.id, row);
          return ok([{ id: row.id, name: row.name, status: "creating", resend_domain_id: null }]);
        }
        throw new Error(`rpc inesperada ${fn}`);
      },
    }),
    service: {
      domain() {
        if (s.domainError) return Promise.reject(s.domainError);
        const row = byWs();
        return Promise.resolve(row ? { ...row } : null);
      },
      rpc(fn, args) {
        calls.push(`svc:${fn}:${args.p_reason ?? ""}`);
        svcArgs.push({ fn, args });
        const row = rows.get(String(args.p_id));
        if (fn === "email_domain_claim_create") {
          if (s.claim) return ok(s.claim);
          if (!row || row.status !== "creating") return ok("gone");
          const prev = claims.get(row.id);
          if (prev !== undefined && clock - prev < 30_000) return ok("busy");
          claims.set(row.id, clock);
          return ok(prev === undefined ? "first" : "retry");
        }
        if (fn === "email_domain_attach") {
          if (row && s.attachSteal) Object.assign(row, { resend_domain_id: "outro-id", status: "not_started" });
          if (row && s.attachRemoves) {
            rows.delete(row.id);
            return ok(false);
          }
          if (!row || row.status !== "creating") return ok(false);
          Object.assign(row, { resend_domain_id: args.p_resend_domain_id, status: args.p_status, records: args.p_records });
          return ok(true);
        }
        if (fn === "email_domain_begin_verify") {
          if (!row) return fail({ code: "P0002", message: "Domínio de envio não encontrado." });
          if (row.status === "creating") {
            return fail({ code: "22023", message: "O domínio ainda está sendo cadastrado. Tente de novo em instantes." });
          }
          // como o banco: quem chama o Resend troca o verify_requested_at e não o devolve
          if (!s.recentVerify) row.verify_requested_at = SEEN_AFTER_BEGIN;
          return ok([{ call_provider: !s.recentVerify, status: row.status }]);
        }
        if (fn === "email_domain_check_ticket") {
          if (!row || s.ticketGone) return ok(null);
          row.checkSeq = (row.checkSeq ?? 0) + 1;
          return ok(row.checkSeq);
        }
        if (fn === "email_domain_apply_check") {
          if (!row) return ok("gone");
          if (row.verify_requested_at !== args.p_seen) return ok("stale");
          Object.assign(row, { status: args.p_status, records: args.p_records });
          return ok(s.applyCheck ?? "applied");
        }
        if (fn === "email_domain_set_tracking") {
          if (s.setTrackingError) return fail(s.setTrackingError);
          if (!row || row.workspace_id !== args.p_workspace_id) return ok("gone");
          Object.assign(row, { tracking: { subdomain: args.p_subdomain, open: args.p_open, click: args.p_click } });
          return ok("applied");
        }
        if (fn === "email_domain_mark_verify") {
          if (!row) return ok(false);
          row.status = "pending";
          return ok(true);
        }
        if (fn.startsWith("email_domain_delete_")) {
          const target = rows.get(String(args.p_domain_id));
          const mine = target && target.workspace_id === args.p_workspace_id ? target : undefined;
          // banco de antes da 20261203120000: abort sem token; o resto exige o token da tentativa (B5.4g2)
          const owns = mine?.removing === true && (s.legacyDb || mine.token === args.p_token);
          if (fn === "email_domain_delete_abort" || fn === "email_domain_delete_partial") {
            const error = fn === "email_domain_delete_abort" ? s.abortError : s.partialError;
            if (error) return fail(error);
            if (!mine || !owns) return ok(false);
            if (fn === "email_domain_delete_abort") mine.status = mine.removingFrom ?? mine.status;
            Object.assign(mine, { removing: false, token: null, removingFrom: null });
            return ok(true);
          }
          if (fn === "email_domain_delete_finish") {
            if (!mine) return ok(false);
            if (!owns || s.finishSteal) return fail({ code: "PT409", message: MSG.removing });
            if (args.p_reason === "released" && mine.status !== "creating") {
              Object.assign(mine, { removing: false, token: null });
              return ok(false);
            }
            if (s.liveAtDelete) return fail({ code: "22023", message: LIVE });
            rows.delete(mine.id);
            return ok(true);
          }
          if (!mine || s.beginGone) return fail({ code: "P0002", message: "Domínio de envio não encontrado." });
          if (mine.removing && !s.legacyDb) return fail({ code: "PT409", message: MSG.removing });
          if (s.live) return fail({ code: "22023", message: LIVE });
          mine.removing = true;
          if (s.legacyDb) return ok(true);
          mine.removingFrom = ["creating", "removing"].includes(mine.status) ? null : mine.status;
          if (mine.status !== "creating") mine.status = "removing";
          mine.token = crypto.randomUUID();
          return ok(mine.token);
        }
        if (fn === "email_domain_delete") {
          if (s.liveAtDelete) return fail({ code: "22023", message: LIVE });
          if (!row || (args.p_reason === "released" && row.status !== "creating")) return ok(false);
          rows.delete(row.id);
          return ok(true);
        }
        throw new Error(`rpc inesperada ${fn}`);
      },
    },
    resend,
    log: (entry) => logs.push(entry),
    now: s.now,
  };
  const advance = (ms: number) => {
    clock += ms;
  };
  return { handler: createHandler(deps), rows, calls, svcArgs, logs, byWs, advance };
}

function req(action: string, o: { body?: unknown; jwt?: string | null; ws?: string; method?: string } = {}): Request {
  const headers: Record<string, string> = { "content-type": "application/json", origin: "http://localhost:8080" };
  if (o.jwt !== null) headers.authorization = `Bearer ${o.jwt ?? "jwt"}`;
  return new Request(`http://local/mw-email-domain/${action}?workspace_id=${o.ws ?? WS}`, {
    method: o.method ?? "POST",
    headers,
    body: o.method === "GET" || o.method === "OPTIONS" ? undefined : JSON.stringify(o.body ?? {}),
  });
}

async function call(h: (req: Request) => Promise<Response>, request: Request) {
  const res = await h(request);
  const text = await res.text();
  return { status: res.status, headers: res.headers, text, body: text ? JSON.parse(text) : null };
}

const steps = (logs: Record<string, unknown>[]) => logs.map((l) => l.step).filter(Boolean);

// ---------- portas: método, login, ação, workspace e ordem dos erros do banco ----------

Deno.test("OPTIONS 204 com CORS e Retry-After exposto; GET 405", async () => {
  const s = setup();
  const pre = await s.handler(req("create", { method: "OPTIONS" }));
  assertEquals(pre.status, 204);
  assertEquals(pre.headers.get("access-control-allow-origin"), "http://localhost:8080");
  assertEquals(pre.headers.get("access-control-expose-headers"), "Retry-After");
  assertEquals((await call(s.handler, req("create", { method: "GET" }))).status, 405);
});

Deno.test("sem login 401, ação desconhecida 404, workspace_id inválido 400", async () => {
  const s = setup();
  assertEquals((await call(s.handler, req("create", { jwt: null }))).body, { error: MSG.login });
  assertEquals((await call(s.handler, req("create", { jwt: "outro" }))).status, 401);
  assertEquals((await call(s.handler, req("apagar"))).status, 404);
  assertEquals((await call(s.handler, req("create", { ws: "x" }))).body, { error: MSG.invalid });
  assertEquals(s.calls, []);
});

Deno.test("ordem do banco: P0002 → 404 e 42501 → 403 antes do corpo; 22023 do reserve → 400", async () => {
  const p0002 = setup({ accessError: { code: "P0002", message: "Workspace não encontrado." } });
  assertEquals(await call(p0002.handler, req("create", { body: "lixo" })).then((x) => [x.status, x.body.error]), [
    404,
    "Workspace não encontrado.",
  ]);
  const denied = setup({ accessError: { code: "42501", message: "Só o admin do workspace pode gerenciar o domínio de envio." } });
  for (const action of ["create", "verify", "remove"]) {
    const res = await call(denied.handler, req(action, { body: { name: NAME } }));
    assertEquals([res.status, res.body.error], [403, "Só o admin do workspace pode gerenciar o domínio de envio."]);
  }
  assertEquals(denied.calls.filter((c) => !c.startsWith("rpc:email_domain_access")), []);
  const invalid = setup({ reserveError: { code: "22023", message: "Domínio inválido. Use um nome como news.suaempresa.com.br." } });
  const res = await call(invalid.handler, req("create", { body: { name: "x.resend.dev" } }));
  assertEquals([res.status, res.body.error], [400, "Domínio inválido. Use um nome como news.suaempresa.com.br."]);
  assertEquals(invalid.calls.some((c) => c.startsWith("create:")), false);
});

Deno.test("create: corpo sem nome 400; nome com credencial, porta ou caminho recusado antes do banco", async () => {
  const s = setup();
  assertEquals((await call(s.handler, req("create", { body: {} }))).body, { error: MSG.invalid });
  for (const name of ["user@cliente.com.br", "cliente.com.br:25", "cliente.com.br/x", "", "   "]) {
    assertEquals((await call(s.handler, req("create", { body: { name } }))).body, { error: MSG.badName });
  }
  assertEquals(s.calls.filter((c) => c !== "rpc:email_domain_access"), []);
});

Deno.test("toAscii: IDN vira punycode e maiúscula vira minúscula", () => {
  assertEquals(toAscii(" Notícias.Cliente.com.br "), "xn--notcias-9ya.cliente.com.br");
  assertEquals(toAscii("NEWS.Cliente.com.br."), "news.cliente.com.br.");
  assertEquals(toAscii("a b.com.br"), null);
});

// a mensagem do erro de dependência nunca vai para a resposta nem para o log: o errorInfo do _shared/http.ts
// devolve só o código (correção da pasta do Instagram); este teste só passa com essa versão
Deno.test("500: erro de banco sem detalhe na resposta nem no log; log só com o código", async () => {
  const s = setup({
    domainError: {
      code: "XX000",
      message: "detalhe interno em https://x.supabase.co/rest/v1/email_domains?token=segredo para dono@example.com",
    },
  });
  const res = await call(s.handler, req("verify"));
  assertEquals([res.status, res.body.error], [500, MSG.internal]);
  assertEquals(res.text.includes("detalhe interno"), false);
  // B3.20b1b: o log leva só o código (errorInfo do _shared/http.ts), nunca a mensagem da dependência
  assertEquals([s.logs[0].codigo, JSON.stringify(s.logs).includes("detalhe interno")], ["XX000", false]);
  // a resposta e o JSON inteiro do log: nada de path, URL, token nem e-mail (B5.3c2)
  assertEquals(/detalhe interno|token=|https?:\/\/|email_domains\?|@example\.com/.test(res.text + JSON.stringify(s.logs)), false);
});

// B5.3c3: o prazo do readJson conta desde a entrada e o 408 dele não vira 400; o cancel não é esperado
Deno.test("create: leitura parada depois do prazo desde a entrada vira 408, sem reserva", async () => {
  let first = true;
  const s = setup({ now: () => (first ? (first = false, 0) : 60_000) });
  let canceled = false;
  const stalled = new ReadableStream<Uint8Array>({
    pull: () => new Promise<void>(() => {}),
    cancel() {
      canceled = true;
      return new Promise<void>(() => {});
    },
  });
  const res = await call(s.handler, new Request(`http://local/mw-email-domain/create?workspace_id=${WS}`, {
    method: "POST",
    headers: { authorization: "Bearer jwt", "content-type": "application/json" },
    body: stalled,
  }));
  assertEquals([res.status, res.body], [408, { error: MSG.slow }]);
  assertEquals(canceled, true);
  assertEquals(s.calls.filter((c) => c !== "rpc:email_domain_access"), []);
});

// B5.3c3: name do Resend que lança ao ser lido (getter) vira "desconhecido" no log, sem derrubar o pedido
Deno.test("Resend: name que lança ao ser lido vira desconhecido no log", async () => {
  const body = {
    message: "x",
    get name(): string {
      throw new Error("dono@example.com");
    },
  };
  const s = setup({ resend: { create: [r(503, body)] } });
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals(res.status, 502);
  assertEquals(s.logs.map((l) => l.resend_error).filter(Boolean), ["desconhecido"]);
  assertEquals(JSON.stringify(s.logs).includes("@example.com"), false);
});

// B5.3c3: o name do erro do Resend vai para o log só por lista permitida; fora dela, "desconhecido"
Deno.test("Resend: name fora da lista vira desconhecido no log; o da lista fica", async () => {
  for (const [name, logged] of [["erro_do_cliente_5581999999999", "desconhecido"], ["service_unavailable", "service_unavailable"]]) {
    const s = setup({ resend: { create: [r(503, { name, message: "texto livre com dono@example.com" })] } });
    await call(s.handler, req("create", { body: { name: NAME } }));
    assertEquals(s.logs.map((l) => l.resend_error).filter(Boolean), [logged], name);
    assertEquals(/5581999999999|@example\.com|texto livre/.test(JSON.stringify(s.logs)), false, name);
  }
});

// ---------- create ----------

Deno.test("create: sucesso grava pelo attach e devolve 201 com os registros", async () => {
  const s = setup({ resend: { create: [r(200, DOMAIN)] } });
  const res = await call(s.handler, req("create", { body: { name: "NEWS.Cliente.com.br" } }));
  assertEquals(res.status, 201);
  assertEquals(res.body, { domain: { id: "d-1", name: NAME, status: "not_started", records: RECORDS } });
  assertEquals(s.calls, [
    "rpc:email_domain_access",
    "rpc:email_domain_reserve",
    "svc:email_domain_claim_create:",
    `create:${NAME}`,
    "svc:email_domain_attach:",
    "svc:email_domain_set_tracking:",
  ]);
  assertEquals(s.byWs()?.resend_domain_id, RESEND_ID);
});

Deno.test("create: 400 e 422 do Resend liberam a reserva e dizem domínio inválido", async () => {
  for (const status of [400, 422]) {
    const s = setup({ resend: { create: [r(status, { name: "validation_error", message: "Invalid domain" })] } });
    const res = await call(s.handler, req("create", { body: { name: NAME } }));
    assertEquals([res.status, res.body.error], [400, MSG.badName]);
    assertEquals(s.rows.size, 0);
    assertEquals(s.calls.includes("svc:email_domain_delete:released"), true);
  }
});

Deno.test("create: 403 genérico e 404 liberam a reserva e dão 502 com log", async () => {
  for (const res0 of [r(403, { name: "restricted_api_key", message: "This API key is restricted" }), r(404, { name: "not_found" })]) {
    const s = setup({ resend: { create: [res0] } });
    const res = await call(s.handler, req("create", { body: { name: NAME } }));
    assertEquals([res.status, res.body.error], [502, MSG.provider]);
    assertEquals(s.rows.size, 0);
    assertEquals(steps(s.logs), ["resend_create_refused"]);
  }
});

Deno.test("create: limite de domínios do plano → 409 próprio, reserva liberada e log resend_domain_limit", async () => {
  const s = setup({ resend: { create: [r(403, { name: "validation_error", message: "You have reached your domain limit. Upgrade your plan." })] } });
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals([res.status, res.body.error], [409, MSG.limit]);
  assertEquals(s.rows.size, 0);
  assertEquals(steps(s.logs), ["resend_domain_limit"]);
  assertEquals(s.logs[0].resend_status, 403);
  assertEquals(s.logs[0].resend_error, "validation_error");
});

Deno.test("create: 429 libera a reserva e devolve Retry-After (do Resend, 60 sem header, teto 300)", async () => {
  for (const [after, expected] of [[7, 7], [null, 60], [9999, 300]] as const) {
    const s = setup({ resend: { create: [r(429, { name: "rate_limit_exceeded" }, after)] } });
    const res = await call(s.handler, req("create", { body: { name: NAME } }));
    assertEquals([res.status, res.body], [429, { error: MSG.rate, retry_after: expected }]);
    assertEquals(res.headers.get("retry-after"), String(expected));
    assertEquals(s.rows.size, 0);
  }
});

Deno.test("create: 5xx, timeout e 200 inesperado deixam a linha em creating e dão 502", async () => {
  for (const [res0, step] of [
    [r(503, { name: "service_unavailable" }), "resend_create_unknown"],
    [r(null), "resend_create_unknown"],
    [r(200, { ...DOMAIN, status: "novo" }), "resend_create_unexpected"],
    [r(200, { ...DOMAIN, name: "outro.com.br" }), "resend_create_unexpected"],
  ] as const) {
    const s = setup({ resend: { create: [res0] } });
    const res = await call(s.handler, req("create", { body: { name: NAME } }));
    assertEquals([res.status, res.body.error], [502, MSG.provider]);
    assertEquals(s.byWs()?.status, "creating");
    assertEquals(steps(s.logs), [step]);
  }
});

Deno.test("create: nova tentativa em menos de 30 s depois do timeout → 409 sem chamar o Resend", async () => {
  const s = setup({ resend: { create: [r(null)] } });
  assertEquals((await call(s.handler, req("create", { body: { name: NAME } }))).status, 502);
  s.advance(29_000);
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals([res.status, res.body.error], [409, MSG.busy]);
  assertEquals(s.calls.filter((c) => c.startsWith("create:")).length, 1);
  assertEquals(s.byWs()?.status, "creating");
});

Deno.test("create: retry depois de 30 s acha o nome no list (2ª página) e vincula com 200, sem create novo", async () => {
  const s = setup({
    resend: {
      create: [r(null)],
      list: [
        r(200, { object: "list", has_more: true, data: [{ id: "x-1", name: "outro.com.br" }] }),
        LIST({ id: RESEND_ID, name: NAME }),
      ],
      get: [r(200, DOMAIN)],
    },
  });
  assertEquals((await call(s.handler, req("create", { body: { name: NAME } }))).status, 502);
  s.advance(31_000);
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals([res.status, res.body.domain.id, res.body.domain.status], [200, "d-1", "not_started"]);
  assertEquals(s.calls.filter((c) => /^(list|get|create|remove):/.test(c)), [
    `create:${NAME}`,
    "list:-",
    "list:x-1",
    `get:${RESEND_ID}`,
  ]);
  assertEquals(s.byWs()?.resend_domain_id, RESEND_ID);
});

Deno.test("create: retry com 2 domínios de mesmo nome vincula o 1º e apaga o outro", async () => {
  const s = setup({
    resend: {
      create: [r(null)],
      list: [LIST({ id: RESEND_ID, name: NAME }, { id: "dup-2", name: NAME })],
      get: [r(200, DOMAIN)],
      remove: [r(200, { deleted: true })],
    },
  });
  await call(s.handler, req("create", { body: { name: NAME } }));
  s.advance(31_000);
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals([res.status, res.body.domain.id], [200, "d-1"]);
  assertEquals(s.calls.filter((c) => /^(get|create|remove):/.test(c)), [`create:${NAME}`, `get:${RESEND_ID}`, "remove:dup-2"]);
  assertEquals(s.byWs()?.resend_domain_id, RESEND_ID);
});

Deno.test("create: retry que não acha o nome cria de novo", async () => {
  const s = setup({ resend: { create: [r(null), r(200, DOMAIN)], list: [LIST()] } });
  await call(s.handler, req("create", { body: { name: NAME } }));
  s.advance(31_000);
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals(res.status, 201);
  assertEquals(s.calls.filter((c) => c.startsWith("create:")).length, 2);
});

Deno.test("create: nome repetido que não está no nosso list → reserva liberada e 409 genérico", async () => {
  const s = setup({ resend: { create: [REGISTERED], list: [r(200, { object: "list", has_more: false, data: [] })] } });
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals([res.status, res.body.error], [409, MSG.unavailable]);
  assertEquals(s.rows.size, 0);
});

Deno.test("create: reconcile com list em 429 ou 500 não libera a reserva", async () => {
  const limited = setup({ resend: { create: [REGISTERED], list: [r(429, null, 5)] } });
  const res = await call(limited.handler, req("create", { body: { name: NAME } }));
  assertEquals([res.status, res.body.retry_after], [429, 5]);
  assertEquals(limited.byWs()?.status, "creating");
  const broken = setup({ resend: { create: [REGISTERED], list: [r(200, { inesperado: true })] } });
  assertEquals((await call(broken.handler, req("create", { body: { name: NAME } }))).status, 502);
  assertEquals(broken.byWs()?.status, "creating");
});

Deno.test("create: duplo clique chama o Resend 1 vez; a outra resposta é 409 já está sendo cadastrado", async () => {
  // o Resend falso aceitaria os dois creates, como o de verdade (prova real da entrega 2)
  const s = setup({ resend: { create: [r(200, DOMAIN), r(200, { ...DOMAIN, id: "dup-2" })] } });
  const [a, b] = await Promise.all([
    call(s.handler, req("create", { body: { name: NAME } })),
    call(s.handler, req("create", { body: { name: NAME } })),
  ]);
  assertEquals([a.status, b.status].sort(), [201, 409]);
  assertEquals([a, b].find((x) => x.status === 409)?.body, { error: MSG.busy });
  assertEquals(s.calls.filter((c) => c.startsWith("create:")).length, 1);
  assertEquals(s.rows.size, 1);
  assertEquals(s.byWs()?.resend_domain_id, RESEND_ID);
});

Deno.test("create: attach recusado com a linha vinculada a outro domínio → apaga o criado e 200 com a linha", async () => {
  const s = setup({ attachSteal: true, resend: { create: [r(200, DOMAIN)], remove: [r(200, { deleted: true })] } });
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals([res.status, res.body.domain.id], [200, "d-1"]);
  assertEquals(s.calls.includes(`remove:${RESEND_ID}`), true);
  assertEquals(s.byWs()?.resend_domain_id, "outro-id");
});

Deno.test("create: attach recusado com a linha removida → apaga o criado e 409, sem 500", async () => {
  const s = setup({ attachRemoves: true, resend: { create: [r(200, DOMAIN)], remove: [r(500)] } });
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals([res.status, res.body.error], [409, MSG.changedCreate]);
  assertEquals(s.calls.includes(`remove:${RESEND_ID}`), true);
  assertEquals(steps(s.logs), ["resend_extra_remove_failed"]);
});

Deno.test("create: claim gone com a linha ainda em creating → 409 sem chamar o Resend", async () => {
  const s = setup({ claim: "gone" });
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals([res.status, res.body.error], [409, MSG.changedCreate]);
  assertEquals(s.calls.some((c) => c.startsWith("create:")), false);
});

Deno.test("create: claim fora do contrato → 500 genérico, sem chamar o Resend", async () => {
  const s = setup({ claim: "talvez" });
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals([res.status, res.body.error], [500, MSG.internal]);
  assertEquals(s.calls.some((c) => c.startsWith("create:")), false);
});

// ---------- verify ----------

Deno.test("verify: chama o Resend, marca pending e devolve called_provider true", async () => {
  const s = setup({ row: {}, resend: { verify: [r(200, { object: "domain", id: RESEND_ID })] } });
  const res = await call(s.handler, req("verify"));
  assertEquals(res.status, 200);
  assertEquals(res.body, { domain: { id: "d-1", name: NAME, status: "pending", records: RECORDS }, called_provider: true });
  assertEquals(s.calls.filter((c) => !c.startsWith("rpc:")), [
    "svc:email_domain_begin_verify:",
    `verify:${RESEND_ID}`,
    "svc:email_domain_mark_verify:",
  ]);
});

Deno.test("verify: dentro de 60 s não chama o Resend", async () => {
  const s = setup({ row: { status: "pending" }, recentVerify: true });
  const res = await call(s.handler, req("verify"));
  assertEquals([res.status, res.body.called_provider, res.body.domain.status], [200, false, "pending"]);
  assertEquals(s.calls.some((c) => c.startsWith("verify:")), false);
});

Deno.test("verify: sem domínio 404, em creating 400 do banco", async () => {
  assertEquals((await call(setup().handler, req("verify"))).body, { error: MSG.none });
  const s = setup({ row: { status: "creating", resend_domain_id: null } });
  const res = await call(s.handler, req("verify"));
  assertEquals([res.status, res.body.error], [400, "O domínio ainda está sendo cadastrado. Tente de novo em instantes."]);
});

Deno.test("verify: 404 do Resend → 409, 429 → 429, 500 e timeout → 502, sem marcar pending", async () => {
  for (const [res0, status] of [[r(404), 409], [r(429, null, 3), 429], [r(500), 502], [r(null), 502]] as const) {
    const s = setup({ row: {}, resend: { verify: [res0] } });
    assertEquals((await call(s.handler, req("verify"))).status, status);
    assertEquals(s.byWs()?.status, "not_started");
    assertEquals(s.calls.includes("svc:email_domain_mark_verify:"), false);
  }
});

// ---------- remove ----------

Deno.test("remove: DELETE no Resend e linha removida; 404 do Resend conta como removido", async () => {
  for (const res0 of [r(200, { object: "domain", id: RESEND_ID, deleted: true }), r(404)]) {
    const s = setup({ row: {}, resend: { list: [LIST({ id: RESEND_ID, name: NAME })], remove: [res0] } });
    const res = await call(s.handler, req("remove"));
    assertEquals([res.status, res.body], [200, { removed: true }]);
    assertEquals(s.rows.size, 0);
    assertEquals(s.calls.filter((c) => !c.startsWith("rpc:")), [
      "svc:email_domain_delete_begin:",
      "list:-",
      `remove:${RESEND_ID}`,
      "svc:email_domain_delete_finish:removed",
    ]);
  }
});

Deno.test("remove: apaga também o domínio órfão com o mesmo nome (duplo clique antigo)", async () => {
  const s = setup({
    row: {},
    resend: {
      list: [LIST({ id: RESEND_ID, name: NAME }, { id: "dup-2", name: NAME }, { id: "x-1", name: "outro.com.br" })],
      remove: [r(200, { deleted: true }), r(200, { deleted: true })],
    },
  });
  assertEquals((await call(s.handler, req("remove"))).body, { removed: true });
  assertEquals(s.calls.filter((c) => c.startsWith("remove:")), [`remove:${RESEND_ID}`, "remove:dup-2"]);
});

Deno.test("remove: 500 e 429 no 1º DELETE → abort (a marca sai, o status volta), a linha fica, nada de finish", async () => {
  for (const [res0, status] of [[r(500), 502], [r(429, null, 2), 429]] as const) {
    const s = setup({ row: {}, resend: { list: [LIST()], remove: [res0] } });
    assertEquals((await call(s.handler, req("remove"))).status, status);
    assertEquals([s.rows.size, s.byWs()?.removing, s.byWs()?.status], [1, false, "not_started"]);
    assertEquals(s.calls.filter((c) => c.startsWith("svc:")), ["svc:email_domain_delete_begin:", "svc:email_domain_delete_abort:"]);
  }
  // B5.4g2: 1º DELETE sem resposta pode ter apagado → partial; a linha fica em removing, sem marca
  const timeout = setup({ row: {}, resend: { list: [LIST()], remove: [r(null)] } });
  assertEquals((await call(timeout.handler, req("remove"))).status, 502);
  assertEquals([timeout.rows.size, timeout.byWs()?.removing, timeout.byWs()?.status], [1, false, "removing"]);
  assertEquals(timeout.calls.filter((c) => c.startsWith("svc:")), [
    "svc:email_domain_delete_begin:",
    "svc:email_domain_delete_partial:",
  ]);
  // list que falha também: abort e 502
  const list = setup({ row: {}, resend: { list: [r(503)] } });
  assertEquals((await call(list.handler, req("remove"))).status, 502);
  assertEquals([list.rows.size, list.byWs()?.removing, list.calls.includes("svc:email_domain_delete_abort:")], [1, false, true]);
});

// ---------- B5.4g2: achados do Codex na B5.4g (7e06cef) ----------

Deno.test("remove (Codex 1): 1º DELETE 200 e 2º 503 → 502 com partial; a linha não volta a valer; a próxima remoção conclui", async () => {
  const s = setup({
    row: { status: "verified" },
    resend: {
      list: [LIST({ id: RESEND_ID, name: NAME }, { id: "dup-2", name: NAME }), LIST({ id: "dup-2", name: NAME })],
      remove: [r(200, { deleted: true }), r(503), r(404), r(200, { deleted: true })],
    },
  });
  const first = await call(s.handler, req("remove"));
  assertEquals([first.status, first.body], [502, { error: MSG.provider }]);
  assertEquals([s.rows.size, s.byWs()?.status, s.byWs()?.removing, s.byWs()?.removingFrom], [1, "removing", false, null]);
  assertEquals(s.calls.includes("svc:email_domain_delete_abort:"), false);
  // removido pela metade: o verify não chama o Resend nem volta a pending
  const v = await call(s.handler, req("verify"));
  assertEquals([v.status, v.body.domain.status, v.body.called_provider], [200, "removing", false]);
  assertEquals(s.calls.some((c) => c.startsWith("verify:") || c.includes("begin_verify")), false);
  // a próxima remoção apaga o que falta (o 1º já foi: 404 conta como removido) e leva a linha
  const again = await call(s.handler, req("remove"));
  assertEquals([again.status, again.body], [200, { removed: true }]);
  assertEquals(s.rows.size, 0);
  assertEquals(s.calls.filter((c) => c.startsWith("remove:")), [`remove:${RESEND_ID}`, "remove:dup-2", `remove:${RESEND_ID}`, "remove:dup-2"]);
});

Deno.test("remove (Codex 2): 2ª remoção com a 1ª em andamento → 409 sem Resend nem abort; a marca da 1ª fica até o fim", async () => {
  let release = () => {};
  const listGate = new Promise<void>((resolve) => (release = resolve));
  const s = setup({
    row: { status: "verified" },
    listGate,
    resend: { list: [LIST({ id: RESEND_ID, name: NAME })], remove: [r(200, { deleted: true })] },
  });
  // a 1ª para no list (portão): a 2ª chega com a 1ª entre o begin e o DELETE
  const pa = call(s.handler, req("remove"));
  while (!s.calls.includes("list:-")) await new Promise((resolve) => setTimeout(resolve, 0));
  const b = await call(s.handler, req("remove"));
  assertEquals([b.status, b.body], [409, { error: MSG.removing }]);
  assertEquals([s.byWs()?.removing, s.byWs()?.status], [true, "removing"]);
  assertEquals(s.calls.filter((c) => c === "svc:email_domain_delete_abort:" || c === "svc:email_domain_delete_partial:"), []);
  release();
  const a = await pa;
  assertEquals([a.status, a.body], [200, { removed: true }]);
  assertEquals(s.rows.size, 0);
});

Deno.test("remove: finish com o token de outra tentativa → 409; partial que falha vai para o log só com o código", async () => {
  const steal = setup({ row: {}, finishSteal: true, resend: { list: [LIST()], remove: [r(200)] } });
  const res = await call(steal.handler, req("remove"));
  assertEquals([res.status, res.body], [409, { error: MSG.removing }]);
  assertEquals(steal.rows.size, 1);
  const s = setup({
    row: {},
    partialError: { code: "XX000", message: `falha ${NAME} ${RESEND_ID} isca` },
    resend: { list: [LIST({ id: "dup-2", name: NAME })], remove: [r(200), r(500, { name: "internal_server_error", message: `isca ${NAME}` })] },
  });
  assertEquals((await call(s.handler, req("remove"))).status, 502);
  const logs = JSON.stringify(s.logs);
  assertEquals([logs.includes("partial não gravado"), logs.includes("XX000")], [true, true]);
  for (const bait of [NAME, RESEND_ID, "isca"]) assertEquals(logs.includes(bait), false, bait);
});

Deno.test("remove no banco de antes da 20261203120000 (begin true): o caminho da B5.4g, sem token e sem partial", async () => {
  const ok = setup({ row: {}, legacyDb: true, resend: { list: [LIST()], remove: [r(200)] } });
  assertEquals((await call(ok.handler, req("remove"))).body, { removed: true });
  assertEquals(ok.calls.filter((c) => c.startsWith("svc:")), ["svc:email_domain_delete_begin:", "svc:email_domain_delete:removed"]);
  const half = setup({
    row: {},
    legacyDb: true,
    resend: { list: [LIST({ id: "dup-2", name: NAME })], remove: [r(200), r(503)] },
  });
  assertEquals((await call(half.handler, req("remove"))).status, 502);
  assertEquals(half.calls.filter((c) => c.startsWith("svc:")), ["svc:email_domain_delete_begin:", "svc:email_domain_delete_abort:"]);
  assertEquals(half.byWs()?.removing, false);
});

Deno.test("remove com campanha viva: 400 com o texto, sem chamar o Resend, linha intacta e sem marca", async () => {
  const s = setup({ row: {}, live: true, resend: { list: [LIST({ id: RESEND_ID, name: NAME })], remove: [r(200)] } });
  const res = await call(s.handler, req("remove"));
  assertEquals([res.status, res.body], [400, { error: LIVE }]);
  assertEquals(DB_TEXTS["22023"].includes(LIVE), true);
  assertEquals(s.calls.some((c) => /^(list|remove|get):/.test(c)), false);
  assertEquals([s.rows.size, s.byWs()?.removing], [1, undefined]);
  assertEquals(s.calls.filter((c) => c.startsWith("svc:")), ["svc:email_domain_delete_begin:"]);
});

Deno.test("remove: delete recusa no fim (campanha viva depois do begin) → 400 com o texto; begin sem linha → 404", async () => {
  const late = setup({ row: {}, liveAtDelete: true, resend: { list: [LIST()], remove: [r(200)] } });
  const res = await call(late.handler, req("remove"));
  assertEquals([res.status, res.body], [400, { error: LIVE }]);
  assertEquals(late.rows.size, 1);
  // a linha some entre a leitura e o begin: 404 com o texto do P0002, sem chamar o Resend
  const s = setup({ row: {}, beginGone: true });
  const gone = await call(s.handler, req("remove"));
  assertEquals([gone.status, gone.body], [404, { error: "Domínio de envio não encontrado." }]);
  assertEquals(s.calls.some((c) => /^(list|remove|get):/.test(c)), false);
});

Deno.test("remove: abort que falha vai para o log só com o código; a resposta segue 502", async () => {
  const s = setup({
    row: {},
    abortError: { code: "XX000", message: `falha ${NAME} ${RESEND_ID} isca` },
    resend: { list: [LIST()], remove: [r(500, { statusCode: 500, name: "internal_server_error", message: `isca ${NAME}` })] },
  });
  assertEquals((await call(s.handler, req("remove"))).status, 502);
  const logs = JSON.stringify(s.logs);
  assertEquals([logs.includes("abort não gravado"), logs.includes("XX000")], [true, true]);
  for (const bait of [NAME, RESEND_ID, "isca"]) assertEquals(logs.includes(bait), false, bait);
});

Deno.test("remove: sem domínio 404", async () => {
  assertEquals((await call(setup().handler, req("remove"))).body, { error: MSG.none });
});

Deno.test("remove em creating: achou no list → DELETE e removed; não achou → released sem DELETE", async () => {
  const found = setup({
    row: { status: "creating", resend_domain_id: null },
    resend: {
      list: [r(200, { object: "list", has_more: false, data: [{ id: RESEND_ID, name: NAME }] })],
      get: [r(200, DOMAIN)],
      remove: [r(200, { deleted: true })],
    },
  });
  assertEquals((await call(found.handler, req("remove"))).body, { removed: true });
  assertEquals(found.calls.filter((c) => !c.startsWith("rpc:")), [
    "svc:email_domain_claim_create:",
    "svc:email_domain_delete_begin:",
    "list:-",
    `remove:${RESEND_ID}`,
    "svc:email_domain_delete_finish:removed",
  ]);
  const missing = setup({
    row: { status: "creating", resend_domain_id: null },
    resend: { list: [r(200, { object: "list", has_more: false, data: [] })] },
  });
  assertEquals((await call(missing.handler, req("remove"))).body, { removed: true });
  assertEquals(missing.calls.filter((c) => !c.startsWith("rpc:")), [
    "svc:email_domain_claim_create:",
    "svc:email_domain_delete_begin:",
    "list:-",
    "svc:email_domain_delete_finish:released",
  ]);
  const broken = setup({ row: { status: "creating", resend_domain_id: null }, resend: { list: [r(503)] } });
  assertEquals((await call(broken.handler, req("remove"))).status, 502);
  assertEquals([broken.rows.size, broken.byWs()?.removing], [1, false]);
});

Deno.test("remove em creating com create em andamento (claim há menos de 30 s) → 409 sem chamar o Resend", async () => {
  const s = setup({ row: { status: "creating", resend_domain_id: null }, claimedAgo: 5_000 });
  const res = await call(s.handler, req("remove"));
  assertEquals([res.status, res.body.error], [409, MSG.busyRemove]);
  assertEquals(s.calls.some((c) => /^(list|remove):/.test(c)), false);
  assertEquals(s.rows.size, 1);
});

// ---------- a chave nunca sai ----------

Deno.test("a chave do Resend nunca aparece no log nem na resposta, mesmo se o Resend a devolver no erro", async () => {
  const statuses = [200, 400, 403, 404, 422, 429, 500];
  for (const status of statuses) {
    for (const action of ["create", "verify", "remove"]) {
      // o Resend falso devolve no corpo o header que recebeu
      const fakeFetch = ((_url: string, init?: RequestInit) => {
        const auth = (init?.headers as Record<string, string>).Authorization;
        const body = status === 200
          ? { ...DOMAIN, message: auth, object: "list", has_more: false, data: [] }
          : { name: auth, message: `${auth} domain limit` };
        return Promise.resolve(new Response(JSON.stringify(body), { status, headers: { "retry-after": "1" } }));
      }) as typeof fetch;
      const s = setup({
        row: action === "create" ? undefined : {},
        realResend: createResend({ apiKey: KEY, fetch: fakeFetch, timeoutMs: 1000 }),
      });
      const res = await call(s.handler, req(action, { body: { name: NAME } }));
      assertEquals(res.text.includes(KEY), false, `${action} ${status} resposta`);
      assertEquals(JSON.stringify(s.logs).includes(KEY), false, `${action} ${status} log`);
    }
  }
});

// B5.3c3b (revisão do bd3bd7d): do erro do banco só chega ao usuário texto da lista fechada; o resto vira o texto fixo
// do código (ex.: o "permission denied for table manywolf.x" do PostgREST)
Deno.test("erro do banco: texto fora da lista vira o texto fixo do código; cada texto da lista passa intacto", async () => {
  const access = (error: DbError) => call(setup({ accessError: error }).handler, req("verify"));
  for (
    const [code, status, fixed] of [
      ["P0002", 404, "Não encontrado."],
      ["42501", 403, "Você não tem permissão para isso."],
      ["22023", 400, MSG.invalid],
      ["PT409", 409, MSG.removing],
    ] as const
  ) {
    const leak = await access({ code, message: "permission denied for table manywolf.x" });
    assertEquals([leak.status, leak.body], [status, { error: fixed }], code);
    assertEquals(/permission|manywolf/.test(leak.text), false, code);
    for (const text of DB_TEXTS[code]) {
      const ours = await access({ code, message: text });
      assertEquals([ours.status, ours.body], [status, { error: text }], text);
    }
  }
});

// B5.3c3b: create responde 413 e 408 como o readJson (antes, corpo acima de 1 MB virava 400); o 408 está no teste da
// leitura parada acima
Deno.test("create: corpo de 1 MB + 1 (com e sem Content-Length) é 413 com o texto próprio, sem reserva", async () => {
  for (const withLength of [true, false]) {
    const s = setup();
    const body = JSON.stringify({ name: NAME, x: "a".repeat(1_048_577) });
    const headers: Record<string, string> = { authorization: "Bearer jwt", "content-type": "application/json" };
    if (withLength) headers["content-length"] = String(new TextEncoder().encode(body).byteLength);
    const res = await call(s.handler, new Request(`http://local/mw-email-domain/create?workspace_id=${WS}`, { method: "POST", headers, body }));
    assertEquals([res.status, res.body], [413, { error: MSG.tooLarge }], String(withLength));
    assertEquals(s.calls.filter((c) => c !== "rpc:email_domain_access"), []);
  }
});

// ---------- B3d: rastreio de aberturas e cliques (sem PATCH; o estado vem do GET) ----------

const TRACKING_REC = (status: string) => ({
  record: "Tracking",
  name: `links.${NAME}`,
  type: "CNAME",
  ttl: "Auto",
  status,
  value: "links1.resend-dns.com",
});
const tracked = (o: { status?: string; sub?: unknown; open?: unknown; click?: unknown; cname?: string | null } = {}) => ({
  ...DOMAIN,
  status: o.status ?? "verified",
  tracking_subdomain: o.sub === undefined ? "links" : o.sub,
  open_tracking: o.open === undefined ? true : o.open,
  click_tracking: o.click === undefined ? true : o.click,
  records: o.cname === null ? RECORDS : [...RECORDS, TRACKING_REC(o.cname ?? "verified")],
});
const svc = (s: { svcArgs: { fn: string; args: Record<string, unknown> }[] }, fn: string) =>
  s.svcArgs.filter((c) => c.fn === fn).map((c) => c.args);

Deno.test("verify com a linha verified: GET, apply_check com o verify_requested_at relido, set_tracking; sem PATCH", async () => {
  const s = setup({ row: { status: "verified" }, resend: { get: [r(200, tracked())] } });
  const res = await call(s.handler, req("verify"));
  assertEquals(res.status, 200);
  assertEquals(res.body.tracking, { subdomain: "links", open: true, click: true, cname_status: "verified", active: true });
  assertEquals([res.body.called_provider, res.body.domain.status], [true, "verified"]);
  assertEquals(res.body.domain.records, [...RECORDS, TRACKING_REC("verified")]);
  assertEquals(s.calls.filter((c) => !c.startsWith("rpc:")), [
    "svc:email_domain_begin_verify:",
    "svc:email_domain_check_ticket:",
    `get:${RESEND_ID}`,
    "svc:email_domain_apply_check:",
    "svc:email_domain_set_tracking:",
  ]);
  assertEquals(svc(s, "email_domain_apply_check"), [{
    p_id: "d-1",
    p_seen: SEEN_AFTER_BEGIN,
    p_status: "verified",
    p_records: [...RECORDS, TRACKING_REC("verified")],
    p_seq: 1,
  }]);
  assertEquals(svc(s, "email_domain_set_tracking"), [{
    p_id: "d-1",
    p_workspace_id: WS,
    p_subdomain: "links",
    p_open: true,
    p_click: true,
    p_seq: 1,
  }]);
  assertEquals(s.byWs()?.status, "verified");
});

Deno.test("verify com CNAME pendente ou rastreio desligado no Resend: active false, lido do GET", async () => {
  const cases: [Parameters<typeof tracked>[0], Record<string, unknown>][] = [
    [{ cname: "pending" }, { subdomain: "links", open: true, click: true, cname_status: "pending", active: false }],
    [{ cname: "not_started" }, { subdomain: "links", open: true, click: true, cname_status: "not_started", active: false }],
    [{ open: false }, { subdomain: "links", open: false, click: true, cname_status: "verified", active: false }],
    [{ click: false }, { subdomain: "links", open: true, click: false, cname_status: "verified", active: false }],
  ];
  for (const [o, expected] of cases) {
    const s = setup({ row: { status: "verified" }, resend: { get: [r(200, tracked(o))] } });
    const res = await call(s.handler, req("verify"));
    assertEquals([res.status, res.body.tracking], [200, expected], JSON.stringify(o));
  }
});

Deno.test("domínio verificado sem subdomínio no Resend (legado): nenhum PATCH, desligado, set_tracking com nulo", async () => {
  const s = setup({
    row: { status: "verified" },
    resend: { get: [r(200, tracked({ sub: null, open: false, click: false, cname: null }))] },
  });
  const res = await call(s.handler, req("verify"));
  assertEquals(res.body.tracking, { subdomain: null, open: false, click: false, cname_status: null, active: false });
  assertEquals(s.calls.filter((c) => !c.startsWith("rpc:") && !c.startsWith("svc:")), [`get:${RESEND_ID}`]);
  assertEquals(svc(s, "email_domain_set_tracking")[0].p_subdomain, null);
});

Deno.test("subdomínio diferente de links (configurado no Resend): mantido, sem trocar", async () => {
  const s = setup({ row: { status: "verified" }, resend: { get: [r(200, tracked({ sub: "track" }))] } });
  const res = await call(s.handler, req("verify"));
  assertEquals(res.body.tracking.subdomain, "track");
  assertEquals(svc(s, "email_domain_set_tracking")[0].p_subdomain, "track");
  assertEquals(s.calls.filter((c) => !c.startsWith("rpc:") && !c.startsWith("svc:")), [`get:${RESEND_ID}`]);
});

Deno.test("verify verified com GET 404 → 409, 429 → 429, 500, timeout e resposta de outro domínio → 502; nada gravado", async () => {
  const cases: [ResendResponse, number][] = [
    [r(404), 409],
    [r(429, null, 9), 429],
    [r(500, { statusCode: 500, name: "application_error", message: `isca ${NAME} ${KEY}` }), 502],
    [r(null), 502],
    [r(200, { ...tracked(), id: "outro-id" }), 502],
    [r(200, { foo: 1 }), 502],
  ];
  for (const [got, status] of cases) {
    const s = setup({ row: { status: "verified" }, resend: { get: [got] } });
    const res = await call(s.handler, req("verify"));
    assertEquals(res.status, status, JSON.stringify(got.body));
    assertEquals(res.body.tracking, undefined);
    assertEquals([svc(s, "email_domain_apply_check").length, svc(s, "email_domain_set_tracking").length], [0, 0]);
    const logs = JSON.stringify(s.logs);
    assertEquals([logs.includes(NAME), logs.includes(KEY)], [false, false]);
  }
});

Deno.test("set_tracking ausente (42883, antes da migration) ou com erro: a resposta não muda; o log só com o código", async () => {
  for (const code of ["42883", "XX000"]) {
    const s = setup({
      row: { status: "verified" },
      resend: { get: [r(200, tracked())] },
      setTrackingError: { code, message: `function manywolf.email_domain_set_tracking ${NAME}` },
    });
    const res = await call(s.handler, req("verify"));
    assertEquals([res.status, res.body.tracking.active], [200, true], code);
    const logs = JSON.stringify(s.logs);
    assertEquals([logs.includes(code), logs.includes(NAME)], [true, false], code);
  }
  const c = setup({
    resend: { create: [r(200, tracked({ status: "not_started", cname: "not_started" }))] },
    setTrackingError: { code: "42883", message: "x" },
  });
  const created = await call(c.handler, req("create", { body: { name: NAME } }));
  assertEquals(created.status, 201);
});

Deno.test("create grava o rastreio devolvido pelo Resend logo depois do attach", async () => {
  const s = setup({ resend: { create: [r(200, tracked({ status: "not_started", cname: "not_started" }))] } });
  const res = await call(s.handler, req("create", { body: { name: NAME } }));
  assertEquals(res.status, 201);
  assertEquals(svc(s, "email_domain_set_tracking"), [{
    p_id: "d-1",
    p_workspace_id: WS,
    p_subdomain: "links",
    p_open: true,
    p_click: true,
  }]);
});

Deno.test("B3d2: o número da leitura vem antes do GET e vai na apply_check e na set_tracking", async () => {
  const s = setup({ row: { status: "verified", checkSeq: 41 }, resend: { get: [r(200, tracked())] } });
  const res = await call(s.handler, req("verify"));
  assertEquals(res.status, 200);
  const order = s.calls.filter((c) => !c.startsWith("rpc:"));
  assertEquals(order.indexOf("svc:email_domain_check_ticket:") < order.indexOf(`get:${RESEND_ID}`), true);
  assertEquals([svc(s, "email_domain_apply_check")[0].p_seq, svc(s, "email_domain_set_tracking")[0].p_seq], [42, 42]);
});

Deno.test("B3d2: apply_check stale ou gone não grava o rastreio; a resposta não muda", async () => {
  for (const result of ["stale", "gone"]) {
    const s = setup({ row: { status: "verified" }, resend: { get: [r(200, tracked())] }, applyCheck: result });
    const res = await call(s.handler, req("verify"));
    assertEquals([res.status, res.body.tracking.active], [200, true], result);
    assertEquals(svc(s, "email_domain_apply_check").length, 1, result);
    assertEquals(svc(s, "email_domain_set_tracking").length, 0, result);
  }
});

Deno.test("B3d2: apply_check com resposta fora de applied, stale e gone: 500 sem gravar o rastreio", async () => {
  const s = setup({ row: { status: "verified" }, resend: { get: [r(200, tracked())] }, applyCheck: "outra" });
  const res = await call(s.handler, req("verify"));
  assertEquals(res.status, 500);
  assertEquals(svc(s, "email_domain_set_tracking").length, 0);
});

Deno.test("B3d2: linha some antes do número da leitura: 404 sem GET nem gravação", async () => {
  const s = setup({ row: { status: "verified" }, resend: { get: [r(200, tracked())] }, ticketGone: true });
  const res = await call(s.handler, req("verify"));
  assertEquals([res.status, res.body.error], [404, MSG.none]);
  assertEquals(s.calls.some((c) => c.startsWith("get:")), false);
  assertEquals([svc(s, "email_domain_apply_check").length, svc(s, "email_domain_set_tracking").length], [0, 0]);
});

Deno.test("verify fora de verified continua igual (sem GET); dentro de 60 s não chama nada", async () => {
  const s = setup({ row: {}, resend: { verify: [r(200, { object: "domain", id: RESEND_ID })] } });
  const res0 = await call(s.handler, req("verify"));
  assertEquals([res0.body.tracking, s.calls.some((c) => c.startsWith("get:"))], [undefined, false]);
  const quiet = setup({ row: { status: "verified" }, recentVerify: true });
  const res = await call(quiet.handler, req("verify"));
  assertEquals([res.body.called_provider, quiet.calls.some((c) => c.startsWith("get:"))], [false, false]);
});
