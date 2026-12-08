// deno test --allow-env --allow-read supabase/functions/mw-flow-ai/handler.test.ts
// B6: rascunho por IA com banco, IA e relógio simulados (nada sai da máquina). handler: roteiro e post viram fluxo em
// rascunho válido; JSON inválido e grafo inválido viram failed sem fluxo; 429, 5xx e timeout retentam pela fila e viram
// failed na última tentativa; prazo de 55 s desde a entrada, com banco lento e a IA no prazo recebido (B6b); draft
// cujo job ficou dead vira failed; conta do gatilho pelo adaptador real (db.ts) sobre um PostgREST simulado; falha
// permanente ao criar vira failed e a passageira regrava sem chamar a IA; chamada direta só de admin ou editor do workspace do draft, e
// só daquele draft; o mesmo draft não é processado 2 vezes; nenhum caminho chama a publish_flow_version; iscas no
// roteiro e na resposta da IA fora do log, do error_message e do last_error. anthropic.ts: o SDK de verdade sobre um
// fetch simulado (formato do pedido, tokens, recusa, JSON inválido, 429, 5xx, 529, 4xx, rede e timeout).
import { assert, assertEquals } from "jsr:@std/assert@1";
import { FakeTime } from "jsr:@std/testing@1/time";
import { createClient } from "npm:@supabase/supabase-js@2";
import { validateFlowGraph } from "../_shared/flow-graph.ts";
import { createServiceDb } from "./db.ts";
import {
  createGenerator,
  DEFAULT_MODEL,
  type GenInput,
  type GenResult,
  optionsFromEnv,
  PLAN_SCHEMA,
} from "./anthropic.ts";
import {
  AI_TIMEOUT_MS,
  buildGraph,
  createHandler,
  type DbError,
  type DraftRow,
  flowName,
  graphErrors,
  isTransientDb,
  type Job,
  MESSAGES,
  type MediaRow,
} from "./handler.ts";

const WS = "11111111-1111-4111-8111-111111111111";
const WS2 = "22222222-2222-4222-8222-222222222222";
const ACC = "33333333-3333-4333-8333-333333333333";
const ACC_POST = "44444444-4444-4444-8444-444444444444";
const SECRET = "segredo-do-cron";
const BAIT = "Key (email)=(maria.souza@exemplo.com) telefone 5581999990000 https://x.exemplo/?token=EAAGcanario";
const BAIT_RE = /maria|souza|5581999990000|x\.exemplo|token=|EAAG|Key \(/i;
const ROTEIRO = "Comenta GUIA que eu te mando o material completo no direct: https://exemplo.com/guia";

type DraftState = DraftRow & {
  error_message: string | null;
  flow_id: string | null;
};
type JobState = Job & {
  kind: string;
  status: string;
  dedupe_key: string;
  next_run_at: number;
  last_error: string | null;
  locked_at: number | null;
};
// o supabase-js devolve o abort do fetch como erro sem SQLSTATE
const ABORT: DbError = { code: "20", message: "AbortError: signal is aborted without reason" };
const LOCK_MS = 10 * 60_000;
type User = { id: string; roles: Map<string, string> };

function okPlan(extra: Record<string, unknown> = {}) {
  return {
    keywords: ["GUIA"],
    public_replies: ["Te mandei no direct!"],
    messages: [
      { text: "Oi! Aqui está o guia completo.", link_title: "Abrir guia", link_url: "https://exemplo.com/guia" },
      { text: "Qualquer dúvida, responde aqui.", link_title: null, link_url: null },
    ],
    ...extra,
  };
}
const genOk = (plan: unknown = okPlan()): GenResult => ({ ok: true, plan, tokensIn: 120, tokensOut: 80 });
const genFail = (kind: Exclude<GenResult, { ok: true }>["kind"], code: string): GenResult => ({
  ok: false,
  kind,
  code,
  tokensIn: 0,
  tokensOut: 0,
});

function world(
  opts: {
    firstAccount?: (workspaceId: string, ms: number) => Promise<string | null>;
    // relógio do banco simulado mais o tempo do FakeTime (o prazo do readJson corre nele)
    fakeTime?: boolean;
  } = {},
) {
  let clock = 1_000_000;
  const t0 = Date.now();
  const drafts = new Map<string, DraftState>();
  const jobs: JobState[] = [];
  const flows: { id: string; workspace_id: string; name: string; graph: unknown }[] = [];
  const medias = new Map<string, MediaRow & { workspace_id: string }>();
  const accounts = new Map<string, string>([[WS, ACC]]);
  const users = new Map<string, User>();
  const calls: string[] = [];
  const logs: string[] = [];
  const genCalls: { input: GenInput; timeoutMs: number }[] = [];
  let genImpl: (input: GenInput, timeoutMs: number) => GenResult | Promise<GenResult> = () => genOk();
  // passo do relógio em cada leitura do draft (simula banco lento)
  let draftDelayMs = 0;
  // banco lento em toda chamada: leva dbDelayMs; com prazo menor, o abort corta no prazo
  let dbDelayMs = 0;
  // erros da create_ai_draft_flow, um por chamada, na ordem
  const createErrors: string[] = [];
  // erros da savePlan, um por chamada, na ordem
  const savePlanErrors: string[] = [];
  // erros da draftFailed, um por chamada, na ordem
  const draftFailedErrors: string[] = [];
  // create_ai_draft_flow que grava e devolve o erro (resposta perdida depois do commit), um por chamada
  const createAfterCommit: string[] = [];
  let nextJobId = 1;

  // null: a chamada termina; ABORT: o prazo cortou
  const db = (ms: number): DbError | null => {
    assert(ms > 0 && ms <= 10_000, `prazo da chamada fora de (0, 10 s]: ${ms}`);
    if (dbDelayMs > ms) {
      clock += ms;
      return ABORT;
    }
    clock += dbDelayMs;
    return null;
  };
  const claim = (j: JobState) => {
    j.status = "running";
    j.attempts += 1;
    j.claim_token = crypto.randomUUID();
    j.locked_at = clock;
    return { ...j };
  };
  const err = (code: string): { data: null; error: DbError } => ({ data: null, error: { code, message: "erro" } });

  const rpc = (fn: string, args: Record<string, unknown>, ms: number) => {
    calls.push(fn);
    const cut = db(ms);
    if (cut) return Promise.resolve({ data: null, error: cut });
    if (fn === "fail_orphan_ai_flow_drafts") {
      let n = 0;
      for (const d of drafts.values()) {
        const j = jobs.find((x) => x.dedupe_key === `ai_flow_draft:${d.id}` && x.kind === "ai_flow_draft");
        if (["pending", "running"].includes(d.status) && (!j || j.status === "dead")) {
          Object.assign(d, { status: "failed", error_message: MESSAGES.generic });
          n++;
        }
      }
      return Promise.resolve({ data: n, error: null });
    }
    if (fn === "claim_jobs") {
      // recuperação dos presos, como a claim_jobs: lock de mais de 10 min; esgotado vira dead
      for (const j of jobs) {
        if (j.status !== "running" || j.locked_at === null || j.locked_at >= clock - LOCK_MS) continue;
        Object.assign(j, { status: j.attempts >= j.max_attempts ? "dead" : "pending", locked_at: null, claim_token: "" });
      }
      const taken = new Set<string>();
      const out = [];
      for (const j of jobs) {
        if (out.length >= Number(args.p_limit)) break;
        if (j.kind !== "ai_flow_draft" || j.status !== "pending" || j.next_run_at > clock) continue;
        if (j.attempts >= j.max_attempts || taken.has(j.workspace_id)) continue;
        taken.add(j.workspace_id);
        out.push(claim(j));
      }
      return Promise.resolve({ data: out, error: null });
    }
    if (fn === "claim_ai_flow_draft") {
      const j = jobs.find((x) =>
        x.dedupe_key === `ai_flow_draft:${args.p_draft_id}` && x.status === "pending" && x.next_run_at <= clock &&
        x.attempts < x.max_attempts
      );
      return Promise.resolve({ data: j ? [claim(j)] : [], error: null });
    }
    if (fn === "finish_job") {
      const j = jobs.find((x) => x.id === args.p_id && x.status === "running" && x.claim_token === args.p_claim_token);
      if (!j) return Promise.resolve({ data: "not_owner", error: null });
      if (args.p_ok) {
        j.status = "done";
        j.last_error = null;
      } else if (!args.p_retry || j.attempts >= j.max_attempts) {
        j.status = "dead";
        j.last_error = String(args.p_error);
      } else {
        j.status = "pending";
        j.next_run_at = clock + 30_000;
        j.last_error = String(args.p_error);
      }
      return Promise.resolve({ data: j.status, error: null });
    }
    if (fn === "create_ai_draft_flow") {
      const j = jobs.find((x) =>
        x.id === args.p_job_id && x.status === "running" && x.claim_token === args.p_claim_token &&
        x.dedupe_key === `ai_flow_draft:${args.p_draft_id}`
      );
      if (!j) return Promise.resolve(err("42501"));
      const forced = createErrors.shift();
      if (forced) return Promise.resolve(err(forced));
      const d = drafts.get(String(args.p_draft_id));
      if (!d) return Promise.resolve(err("P0002"));
      if (d.flow_id) return Promise.resolve({ data: d.flow_id, error: null });
      if (d.status !== "running") return Promise.resolve(err("22023"));
      const id = crypto.randomUUID();
      flows.push({ id, workspace_id: d.workspace_id, name: String(args.p_name), graph: args.p_graph });
      Object.assign(d, {
        flow_id: id,
        status: "done",
        tokens_in: Number(args.p_tokens_in),
        tokens_out: Number(args.p_tokens_out),
      });
      const lost = createAfterCommit.shift();
      if (lost) return Promise.resolve(err(lost));
      return Promise.resolve({ data: id, error: null });
    }
    return Promise.resolve(err("PGRST202"));
  };

  const deps = {
    cronSecret: SECRET,
    service: {
      rpc,
      draftToRunning(draftId: string, workspaceId: string, ms: number) {
        const cut = db(ms);
        if (cut) return Promise.reject(cut);
        clock += draftDelayMs;
        const d = drafts.get(draftId);
        if (!d || d.workspace_id !== workspaceId || !["pending", "running"].includes(d.status)) {
          return Promise.resolve(null);
        }
        d.status = "running";
        return Promise.resolve({ ...d } as DraftRow);
      },
      savePlan(draftId: string, workspaceId: string, plan: unknown, tokensIn: number, tokensOut: number, ms: number) {
        calls.push("savePlan");
        const cut = db(ms);
        if (cut) return Promise.reject(cut);
        const forced = savePlanErrors.shift();
        if (forced) return Promise.reject({ code: forced, message: "erro" });
        const d = drafts.get(draftId);
        if (d && d.workspace_id === workspaceId && d.status === "running") {
          Object.assign(d, { ai_plan: structuredClone(plan), tokens_in: tokensIn, tokens_out: tokensOut });
        }
        return Promise.resolve();
      },
      draftFailed(draftId: string, workspaceId: string, message: string, tokensIn: number, tokensOut: number, ms: number) {
        const cut = db(ms);
        if (cut) return Promise.reject(cut);
        const forced = draftFailedErrors.shift();
        if (forced) return Promise.reject({ code: forced, message: "erro" });
        const d = drafts.get(draftId);
        if (d && d.workspace_id === workspaceId && d.status === "running") {
          Object.assign(d, { status: "failed", error_message: message, tokens_in: tokensIn, tokens_out: tokensOut });
        }
        return Promise.resolve();
      },
      draftState(draftId: string, workspaceId: string, ms: number) {
        calls.push("draftState");
        const cut = db(ms);
        if (cut) return Promise.reject(cut);
        const d = drafts.get(draftId);
        return Promise.resolve(d && d.workspace_id === workspaceId ? { status: d.status, flow_id: d.flow_id ?? null } : null);
      },
      media(workspaceId: string, mediaId: string, ms: number) {
        const cut = db(ms);
        if (cut) return Promise.reject(cut);
        const m = medias.get(mediaId);
        return Promise.resolve(m && m.workspace_id === workspaceId ? m : null);
      },
      firstAccount(workspaceId: string, ms: number) {
        const cut = db(ms);
        if (cut) return Promise.reject(cut);
        return opts.firstAccount ? opts.firstAccount(workspaceId, ms) : Promise.resolve(accounts.get(workspaceId) ?? null);
      },
    },
    forUser(jwt: string) {
      const u = users.get(jwt);
      const call = <T>(ms: number, value: T) => {
        const cut = db(ms);
        return cut ? Promise.reject(cut) : Promise.resolve(value);
      };
      return {
        userId: (ms: number) => call(ms, u?.id ?? null),
        draftWorkspace(draftId: string, ms: number) {
          const d = drafts.get(draftId);
          return call(ms, d && u?.roles.has(d.workspace_id) ? d.workspace_id : null);
        },
        canEdit: (ws: string, ms: number) => call(ms, ["admin", "editor"].includes(u?.roles.get(ws) ?? "")),
      };
    },
    generate(input: GenInput, timeoutMs: number) {
      genCalls.push({ input, timeoutMs });
      return Promise.resolve(genImpl(input, timeoutMs));
    },
    // B18: o rascunho do Instagram nunca lê página nem pede campanha
    generateCampaign: () => Promise.reject(new Error("campanha do WhatsApp chamada no rascunho do Instagram")),
    fetchPage: () => Promise.reject(new Error("página lida no rascunho do Instagram")),
    log: (_level: string, entry: Record<string, unknown>) => void logs.push(JSON.stringify(entry)),
    now: () => (opts.fakeTime ? clock + Date.now() - t0 : clock),
  };
  const handler = createHandler(deps);

  return {
    drafts,
    jobs,
    flows,
    medias,
    accounts,
    users,
    calls,
    logs,
    genCalls,
    handler,
    set gen(f: typeof genImpl) {
      genImpl = f;
    },
    set draftDelay(ms: number) {
      draftDelayMs = ms;
    },
    set dbDelay(ms: number) {
      dbDelayMs = ms;
    },
    createErrors,
    savePlanErrors,
    draftFailedErrors,
    createAfterCommit,
    get clock() {
      return clock;
    },
    now: () => deps.now(),
    advance(ms: number) {
      clock += ms;
    },
    addDraft(d: { ws?: string; type: "post" | "roteiro"; media?: string; text?: string; status?: string }): string {
      const id = crypto.randomUUID();
      const ws = d.ws ?? WS;
      drafts.set(id, {
        id,
        workspace_id: ws,
        source_type: d.type,
        media_id: d.media ?? null,
        source_text: d.text ?? null,
        status: d.status ?? "pending",
        error_message: null,
        tokens_in: null,
        tokens_out: null,
        ai_plan: null,
        flow_id: null,
      });
      jobs.push({
        id: nextJobId++,
        workspace_id: ws,
        kind: "ai_flow_draft",
        payload: { draft_id: id },
        claim_token: "",
        attempts: 0,
        max_attempts: 5,
        status: "pending",
        dedupe_key: `ai_flow_draft:${id}`,
        next_run_at: clock,
        last_error: null,
        locked_at: null,
      });
      return id;
    },
    jobOf(draftId: string) {
      return jobs.find((j) => j.dedupe_key === `ai_flow_draft:${draftId}`)!;
    },
    cron(secret = SECRET) {
      return handler(new Request("http://x/mw-flow-ai", {
        method: "POST",
        headers: { "x-mw-cron-secret": secret, "content-type": "application/json" },
        body: "{}",
      }));
    },
    direct(jwt: string | null, body: unknown) {
      const headers: Record<string, string> = { "content-type": "application/json" };
      if (jwt) headers.authorization = `Bearer ${jwt}`;
      return handler(new Request("http://x/mw-flow-ai", { method: "POST", headers, body: JSON.stringify(body) }));
    },
    // tudo que sai: log, error_message e last_error
    exposed() {
      return [
        ...logs,
        ...[...drafts.values()].map((d) => d.error_message ?? ""),
        ...jobs.map((j) => j.last_error ?? ""),
      ].join("\n");
    },
  };
}

type Node = { id: string; type: string; data: Record<string, unknown> };
const nodesOf = (graph: unknown) => (graph as { nodes: Node[] }).nodes;

Deno.test("roteiro vira fluxo em rascunho válido pelo cron; gatilho no próximo post da conta; nada publica", async () => {
  const w = world();
  const d = w.addDraft({ type: "roteiro", text: `  ${ROTEIRO}  ` });
  const res = await w.cron();
  assertEquals(await res.json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 });
  const draft = w.drafts.get(d)!;
  assertEquals([draft.status, draft.tokens_in, draft.tokens_out, w.flows.length], ["done", 120, 80, 1]);
  const flow = w.flows[0];
  assertEquals(flow.workspace_id, WS);
  assertEquals(flow.name, flowName(ROTEIRO));
  assert(validateFlowGraph(flow.graph).ok);
  const nodes = nodesOf(flow.graph);
  assertEquals(nodes.map((n) => n.type), ["trigger", "public_reply", "send_message", "send_message"]);
  assertEquals(nodes[0].data, {
    kind: "ig_comment",
    ig_account_id: ACC,
    keywords: ["GUIA"],
    match_mode: "contains",
    post_mode: "next",
  });
  // o link está escrito no roteiro: vira botão de link
  assertEquals(nodes[2].data.buttons, [{ id: "l1", title: "Abrir guia", type: "url", url: "https://exemplo.com/guia" }]);
  assertEquals(w.jobOf(d).status, "done");
  assertEquals(w.genCalls[0].input, { sourceType: "roteiro", mediaType: null, text: ROTEIRO });
  assert(w.genCalls[0].timeoutMs <= AI_TIMEOUT_MS);
  assert(!w.calls.includes("publish_flow_version"));
});

Deno.test("post: vão só a legenda e o tipo da ig_media; gatilho no post escolhido, com a conta do post", async () => {
  const w = world();
  w.medias.set("17890000000000001", {
    workspace_id: WS,
    caption: "Comenta EBOOK para receber",
    media_type: "VIDEO",
    ig_account_id: ACC_POST,
  });
  const d = w.addDraft({ type: "post", media: "17890000000000001" });
  await w.cron();
  assertEquals(w.genCalls[0].input, { sourceType: "post", mediaType: "VIDEO", text: "Comenta EBOOK para receber" });
  const nodes = nodesOf(w.flows[0].graph);
  assertEquals(nodes[0].data.ig_account_id, ACC_POST);
  assertEquals([nodes[0].data.post_mode, nodes[0].data.media_id], ["specific", "17890000000000001"]);
  // o link não está na legenda: a IA não inventa link, a mensagem sai sem botão
  assertEquals(nodes[2].data.buttons, undefined);
  assertEquals(w.drafts.get(d)!.status, "done");
});

Deno.test("sem origem: post sem legenda, post que sumiu e roteiro sem conta conectada viram failed sem chamar a IA", async () => {
  const w = world();
  w.medias.set("m-vazio", { workspace_id: WS, caption: "  ", media_type: "IMAGE", ig_account_id: ACC });
  const semLegenda = w.addDraft({ type: "post", media: "m-vazio" });
  const sumiu = w.addDraft({ ws: WS2, type: "post", media: "m-outro" });
  const semConta = w.addDraft({ ws: "55555555-5555-4555-8555-555555555555", type: "roteiro", text: ROTEIRO });
  await w.cron();
  assertEquals(w.genCalls.length, 0);
  assertEquals(
    [semLegenda, sumiu, semConta].map((id) => w.drafts.get(id)!.error_message),
    [MESSAGES.no_caption, MESSAGES.no_post, MESSAGES.no_account],
  );
  assertEquals([semLegenda, sumiu, semConta].map((id) => w.jobOf(id).status), ["dead", "dead", "dead"]);
  assertEquals(w.flows.length, 0);
});

Deno.test("JSON inválido da IA e recusa: failed na hora, sem fluxo e sem retentar", async () => {
  for (const [kind, code, message] of [
    ["invalid", "json_invalido", MESSAGES.invalid],
    ["refused", "recusa", MESSAGES.generic],
  ] as const) {
    const w = world();
    w.gen = () => genFail(kind, code);
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    await w.cron();
    assertEquals([w.drafts.get(d)!.status, w.drafts.get(d)!.error_message], ["failed", message]);
    assertEquals([w.jobOf(d).status, w.jobOf(d).last_error, w.flows.length], ["dead", `falha: ${code}`, 0]);
  }
});

Deno.test("grafo inválido (texto acima de 1000, sem palavra-chave, plano fora do formato): failed e o fluxo NÃO é criado", async () => {
  for (const plan of [
    okPlan({ messages: [{ text: "a".repeat(1001), link_title: null, link_url: null }] }),
    okPlan({ keywords: [] }),
    okPlan({ messages: [], public_replies: [] }),
    { keywords: "GUIA" },
    "texto solto",
  ]) {
    const w = world();
    w.gen = () => genOk(plan);
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    await w.cron();
    assertEquals([w.drafts.get(d)!.status, w.drafts.get(d)!.error_message], ["failed", MESSAGES.invalid], JSON.stringify(plan));
    assert(!w.calls.includes("create_ai_draft_flow"));
    assertEquals([w.flows.length, w.jobOf(d).status], [0, "dead"]);
  }
});

Deno.test("anexo nunca vem da IA: grafo com anexo é recusado pelo mesmo validador", () => {
  const graph = buildGraph(okPlan(), ROTEIRO, { accountId: ACC, mediaId: null })!;
  const nodes = nodesOf(graph);
  nodes[2].data = { attachments: [{ type: "image", asset_id: crypto.randomUUID() }] };
  delete nodes[2].data.buttons;
  // o validador aceita a forma do anexo; o handler recusa por não ser arquivo do workspace
  assert(validateFlowGraph(graph).ok);
  assertEquals(graphErrors(graph).map((e) => e.code), ["attachment_asset"]);
  assertEquals(graphErrors(buildGraph(okPlan(), ROTEIRO, { accountId: ACC, mediaId: null })!), []);
});

Deno.test("429, 5xx e timeout retentam pela fila (draft segue running); na 5ª tentativa viram failed com o motivo", async () => {
  for (const [kind, code, message] of [
    ["rate_limit", "http_429", MESSAGES.rate_limit],
    ["transient", "http_529", MESSAGES.generic],
    ["timeout", "timeout", MESSAGES.timeout],
  ] as const) {
    const w = world();
    w.gen = () => genFail(kind, code);
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    await w.cron();
    const job = w.jobOf(d);
    assertEquals([job.status, job.attempts, w.drafts.get(d)!.status, job.last_error], ["pending", 1, "running", `falha: ${code}`]);
    for (let i = 2; i <= 5; i++) {
      w.advance(60_000);
      await w.cron();
    }
    assertEquals([job.status, job.attempts], ["dead", 5]);
    assertEquals([w.drafts.get(d)!.status, w.drafts.get(d)!.error_message], ["failed", message]);
    assertEquals(w.genCalls.length, 5);
  }
});

Deno.test("prazo de 55 s desde a entrada: a IA recebe o que sobra menos 10 s; sem 5 s para ela, não chama e retenta", async () => {
  const w = world();
  w.draftDelay = 20_000;
  w.addDraft({ type: "roteiro", text: ROTEIRO });
  await w.cron();
  assertEquals(w.genCalls[0].timeoutMs, 55_000 - 20_000 - 10_000);
  const late = world();
  late.draftDelay = 46_000;
  const d = late.addDraft({ type: "roteiro", text: ROTEIRO });
  await late.cron();
  assertEquals(late.genCalls.length, 0);
  assertEquals([late.jobOf(d).status, late.jobOf(d).last_error], ["pending", "falha: prazo"]);
});

Deno.test("chamada direta: sem JWT, JWT inválido, viewer, outro workspace e corpo inválido recusados", async () => {
  const w = world();
  w.users.set("jwt-viewer", { id: "u1", roles: new Map([[WS, "viewer"]]) });
  w.users.set("jwt-outro", { id: "u2", roles: new Map([[WS2, "admin"]]) });
  w.users.set("jwt-editor", { id: "u3", roles: new Map([[WS, "editor"]]) });
  const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
  const statuses = [
    (await w.direct(null, { draft_id: d })).status,
    (await w.direct("jwt-falso", { draft_id: d })).status,
    (await w.direct("jwt-viewer", { draft_id: d })).status,
    (await w.direct("jwt-outro", { draft_id: d })).status,
    (await w.direct("jwt-editor", { draft_id: "nao-e-uuid" })).status,
    (await w.direct("jwt-editor", { workspace_id: WS })).status,
  ];
  assertEquals(statuses, [401, 401, 403, 404, 400, 400]);
  assertEquals([w.genCalls.length, w.jobOf(d).status, w.drafts.get(d)!.status], [0, "pending", "pending"]);
  assert(!w.calls.includes("claim_ai_flow_draft"));
});

Deno.test("chamada direta do editor processa só aquele draft; de novo, não processa outra vez", async () => {
  const w = world();
  w.users.set("jwt-editor", { id: "u3", roles: new Map([[WS, "editor"]]) });
  const d1 = w.addDraft({ type: "roteiro", text: ROTEIRO });
  const d2 = w.addDraft({ type: "roteiro", text: ROTEIRO });
  const res = await w.direct("jwt-editor", { draft_id: d1 });
  assertEquals([res.status, (await res.json()).resultado], [200, "done"]);
  assertEquals([w.drafts.get(d1)!.status, w.drafts.get(d2)!.status, w.jobOf(d2).status], ["done", "pending", "pending"]);
  const again = await w.direct("jwt-editor", { draft_id: d1 });
  assertEquals([again.status, (await again.json()).processado], [202, false]);
  assertEquals([w.flows.length, w.genCalls.length], [1, 1]);
});

Deno.test("o mesmo draft não é processado 2 vezes: draft já feito ou descartado com job pendente não chama a IA", async () => {
  for (const status of ["done", "discarded", "accepted"]) {
    const w = world();
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO, status });
    await w.cron();
    assertEquals([w.genCalls.length, w.flows.length, w.jobOf(d).status, w.drafts.get(d)!.status], [0, 0, "done", status]);
  }
});

Deno.test("cron: segredo errado 401; um job por workspace por rodada e até 3 por rodada", async () => {
  const w = world();
  assertEquals((await w.cron("errado")).status, 401);
  for (const ws of [WS, WS, "66666666-6666-4666-8666-666666666666", "77777777-7777-4777-8777-777777777777",
    "88888888-8888-4888-8888-888888888888"]) {
    w.accounts.set(ws, ACC);
    w.addDraft({ ws, type: "roteiro", text: ROTEIRO });
  }
  assertEquals(await (await w.cron()).json(), { pegos: 3, feitos: 3, falhas: 0, retentar: 0 });
});

Deno.test("nenhum caminho chama a publish_flow_version: nem as chamadas, nem o código da mw-flow-ai", async () => {
  const w = world();
  w.addDraft({ type: "roteiro", text: ROTEIRO });
  w.gen = () => genOk();
  await w.cron();
  assert(!w.calls.some((c) => c.includes("publish")), w.calls.join(","));
  for (const f of ["handler.ts", "index.ts", "anthropic.ts", "db.ts"]) {
    const src = Deno.readTextFileSync(new URL(`./${f}`, import.meta.url));
    const code = src.split("\n").filter((l) => !l.trim().startsWith("//")).join("\n");
    assert(!/publish/i.test(code), `${f} cita publish fora de comentário`);
  }
});

Deno.test("iscas no roteiro e na resposta da IA ficam fora do log, do error_message e do last_error", async () => {
  // sucesso com a isca no roteiro e no plano
  const ok = world();
  ok.gen = () => genOk(okPlan({ public_replies: [BAIT] }));
  ok.addDraft({ type: "roteiro", text: `${ROTEIRO} ${BAIT}` });
  await ok.cron();
  assertEquals(ok.flows.length, 1);
  assert(!BAIT_RE.test(ok.exposed()), ok.exposed());
  // grafo inválido com a isca na resposta
  const bad = world();
  bad.gen = () => genOk(okPlan({ messages: [{ text: `${BAIT} ${"a".repeat(1001)}`, link_title: BAIT, link_url: BAIT }] }));
  bad.addDraft({ type: "roteiro", text: BAIT });
  await bad.cron();
  assertEquals(bad.flows.length, 0);
  assert(!BAIT_RE.test(bad.exposed()), bad.exposed());
  // erro de banco com a isca na mensagem
  const db = world();
  const d = db.addDraft({ type: "roteiro", text: BAIT });
  db.gen = () => {
    throw Object.assign(new Error(BAIT), { code: BAIT });
  };
  await db.cron();
  assertEquals(db.jobOf(d).status, "pending");
  assert(!BAIT_RE.test(db.exposed()), db.exposed());
});

Deno.test("nome do fluxo: \"Rascunho IA: \" e o começo da origem, até 40 caracteres, aparado", () => {
  assertEquals(flowName("  Comenta   GUIA\nque eu te mando  "), "Rascunho IA: Comenta GUIA que eu te mando");
  assertEquals(flowName("a".repeat(39) + " bcd"), `Rascunho IA: ${"a".repeat(39)}`);
  assertEquals([...flowName("é".repeat(80))].length, "Rascunho IA: ".length + 40);
});

// ---- B6b: correções do Codex na B6 (aca3d9b) ----

Deno.test("B6b prazo: banco de 9 s por chamada e a IA no prazo recebido; resposta antes de 60 s, direta e pelo cron", async () => {
  for (const path of ["direta", "cron"] as const) {
    const w = world();
    w.users.set("jwt-editor", { id: "u3", roles: new Map([[WS, "editor"]]) });
    w.dbDelay = 9_000;
    // a IA levaria 30 s, mas respeita o prazo recebido
    w.gen = (_input, timeoutMs) => {
      w.advance(Math.min(30_000, timeoutMs));
      return timeoutMs < 30_000 ? genFail("timeout", "timeout") : genOk();
    };
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    const started = w.clock;
    const res = path === "direta" ? await w.direct("jwt-editor", { draft_id: d }) : await w.cron();
    await res.body?.cancel();
    const elapsed = w.clock - started;
    assert(elapsed <= 55_000, `${path}: resposta aos ${elapsed} ms`);
    assert(w.genCalls.every((c) => c.timeoutMs >= 5_000 && c.timeoutMs <= AI_TIMEOUT_MS), path);
    assertEquals(w.flows.length, 0, path);
  }
});

Deno.test("B6b draft preso: 5ª tentativa interrompida e lock envelhecido; o cron põe o draft em failed com o texto fixo", async () => {
  const w = world();
  const preso = w.addDraft({ type: "roteiro", text: ROTEIRO });
  const vivo = w.addDraft({ ws: WS2, type: "roteiro", text: ROTEIRO });
  // a Edge caiu no meio da 5ª tentativa, antes de registrar a falha: job running com 5 de 5, draft running
  const job = w.jobOf(preso);
  Object.assign(job, { status: "running", attempts: 5, claim_token: crypto.randomUUID(), locked_at: w.clock });
  w.drafts.get(preso)!.status = "running";
  w.advance(LOCK_MS + 60_000);
  // o vivo é pego agora (lock novo) e fica com a IA em timeout: running e pending, não muda
  w.gen = () => genFail("timeout", "timeout");
  w.accounts.set(WS2, ACC);
  await w.cron();
  assertEquals([job.status, w.drafts.get(preso)!.status, w.drafts.get(preso)!.error_message], [
    "dead",
    "failed",
    "Não foi possível gerar. Tente de novo ou monte manualmente.",
  ]);
  assertEquals([w.jobOf(vivo).status, w.drafts.get(vivo)!.status], ["pending", "running"]);
  assert(w.calls.indexOf("claim_jobs") < w.calls.indexOf("fail_orphan_ai_flow_drafts"));
});

// B6c: corpo que chega inteiro só depois de `afterMs` (FakeTime); null: manda 1 byte e para
function slowBody(text: string, afterMs: number | null): ReadableStream<Uint8Array> {
  let sent = false;
  return new ReadableStream<Uint8Array>({
    pull(controller) {
      if (sent) return new Promise<void>(() => {});
      sent = true;
      if (afterMs === null) {
        controller.enqueue(new Uint8Array([0x7b]));
        return;
      }
      return new Promise<void>((resolve) =>
        setTimeout(() => {
          controller.enqueue(new TextEncoder().encode(text));
          controller.close();
          resolve();
        }, afterMs)
      );
    },
  });
}

// avança o FakeTime de 100 ms em 100 ms até a resposta sair (no máximo 120 s); a duração medida passa da real em até
// 1 passo
const STEP_MS = 100;
async function settle(time: FakeTime, pending: Promise<Response>): Promise<Response> {
  let res: Response | null = null;
  pending.then((r) => (res = r));
  for (let i = 0; i < 120_000 / STEP_MS && res === null; i++) await time.tickAsync(STEP_MS);
  assert(res !== null, "a resposta não saiu em 120 s");
  return res;
}

Deno.test("B6c corpo lento depois da autenticação de 9 s: resposta até 55 s, 408 e nenhum fluxo", async () => {
  using time = new FakeTime();
  const w = world({ fakeTime: true });
  w.users.set("jwt-editor", { id: "u3", roles: new Map([[WS, "editor"]]) });
  const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
  w.dbDelay = 9_000;
  const started = w.now();
  const res = await settle(time, w.handler(new Request("http://x/mw-flow-ai", {
    method: "POST",
    headers: { authorization: "Bearer jwt-editor", "content-type": "application/json" },
    body: slowBody(JSON.stringify({ draft_id: d }), 55_000),
  })));
  const elapsed = w.now() - started;
  assert(elapsed <= 55_000 + STEP_MS, `resposta aos ${elapsed} ms`);
  assertEquals([res.status, await res.json()], [408, { error: "A requisição demorou demais." }]);
  assertEquals([w.flows.length, w.genCalls.length, w.calls.includes("claim_ai_flow_draft")], [0, 0, false]);
});

Deno.test("B6c corpo lento no cron: resposta até 55 s, 408, sem claim e nenhum fluxo", async () => {
  using time = new FakeTime();
  const w = world({ fakeTime: true });
  w.addDraft({ type: "roteiro", text: ROTEIRO });
  const started = w.now();
  const res = await settle(time, w.handler(new Request("http://x/mw-flow-ai", {
    method: "POST",
    headers: { "x-mw-cron-secret": SECRET, "content-type": "application/json" },
    body: slowBody("{}", null),
  })));
  const elapsed = w.now() - started;
  assert(elapsed <= 55_000 + STEP_MS, `resposta aos ${elapsed} ms`);
  assertEquals([res.status, await res.json()], [408, { error: "A requisição demorou demais." }]);
  assertEquals([w.flows.length, w.genCalls.length, w.calls.includes("claim_jobs")], [0, 0, false]);
});

// PostgREST simulado só para ig_accounts: filtros eq e in, ordem e colunas, como o banco devolve
function accountsDb(rows: { id: string; workspace_id: string; status: string; connected_at: string }[]) {
  const fetchFn = ((input: string | URL | Request) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    assertEquals(url.pathname, "/rest/v1/ig_accounts");
    let out = rows.slice() as Record<string, string>[];
    for (const [k, v] of url.searchParams) {
      if (k === "select" || k === "order") continue;
      if (v.startsWith("eq.")) out = out.filter((r) => r[k] === v.slice(3));
      else if (v.startsWith("in.(") && v.endsWith(")")) out = out.filter((r) => v.slice(4, -1).split(",").includes(r[k]));
      else throw new Error(`filtro não simulado: ${k}=${v}`);
    }
    const order = (url.searchParams.get("order") ?? "").split(",").filter(Boolean).map((o) => o.split("."));
    out.sort((a, b) => {
      for (const [k, dir] of order) {
        const c = a[k].localeCompare(b[k]);
        if (c !== 0) return dir === "desc" ? -c : c;
      }
      return 0;
    });
    const cols = (url.searchParams.get("select") ?? "").split(",");
    return Promise.resolve(Response.json(out.map((r) => Object.fromEntries(cols.map((c) => [c, r[c]])))));
  }) as typeof fetch;
  return createServiceDb(createClient("http://banco.simulado", "chave", {
    db: { schema: "manywolf" },
    global: { fetch: fetchFn },
    auth: { persistSession: false, autoRefreshToken: false },
  }));
}

Deno.test("B6b conta do gatilho pelo adaptador real: connected mais antiga, senão needs_reconnect mais antiga, nunca disconnected", async () => {
  const acc = (n: number) => `${n}${n}${n}${n}${n}${n}${n}${n}-0000-4000-8000-00000000000${n}`;
  const at = (day: number) => `2026-10-0${day}T12:00:00+00:00`;
  const cases: [string, { id: string; workspace_id: string; status: string; connected_at: string }[], string | null][] = [
    ["só disconnected", [
      { id: acc(1), workspace_id: WS, status: "disconnected", connected_at: at(1) },
      { id: acc(2), workspace_id: WS, status: "disconnected", connected_at: at(2) },
    ], null],
    ["2 connected", [
      { id: acc(3), workspace_id: WS, status: "connected", connected_at: at(5) },
      { id: acc(4), workspace_id: WS, status: "connected", connected_at: at(3) },
    ], acc(4)],
    ["só needs_reconnect", [
      { id: acc(5), workspace_id: WS, status: "needs_reconnect", connected_at: at(4) },
      { id: acc(6), workspace_id: WS, status: "needs_reconnect", connected_at: at(2) },
    ], acc(6)],
    ["connected mais nova que needs_reconnect e disconnected", [
      { id: acc(7), workspace_id: WS, status: "disconnected", connected_at: at(1) },
      { id: acc(8), workspace_id: WS, status: "needs_reconnect", connected_at: at(2) },
      { id: acc(9), workspace_id: WS, status: "connected", connected_at: at(6) },
      { id: acc(1), workspace_id: WS2, status: "connected", connected_at: at(1) },
    ], acc(9)],
  ];
  for (const [label, rows, expected] of cases) {
    const svc = accountsDb(rows);
    const w = world({ firstAccount: (ws, ms) => svc.firstAccount(ws, ms) });
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    await w.cron();
    if (expected === null) {
      assertEquals([w.drafts.get(d)!.status, w.drafts.get(d)!.error_message], ["failed", MESSAGES.no_account], label);
      assertEquals(MESSAGES.no_account, "Conecte uma conta do Instagram para gerar o rascunho.");
      assertEquals([w.genCalls.length, w.flows.length], [0, 0], label);
    } else {
      assertEquals(nodesOf(w.flows[0].graph)[0].data.ig_account_id, expected, label);
    }
  }
});

Deno.test("B6b falha permanente ao criar o fluxo (22023, 42501, P0002): failed na hora, sem 2ª chamada à IA", async () => {
  for (const code of ["22023", "42501", "P0002"]) {
    const w = world();
    w.createErrors.push(code);
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    await w.cron();
    assertEquals([w.drafts.get(d)!.status, w.drafts.get(d)!.error_message], ["failed", MESSAGES.generic], code);
    assertEquals([w.jobOf(d).status, w.jobOf(d).last_error, w.flows.length], ["dead", `falha: ${code}`, 0], code);
    w.advance(60_000);
    await w.cron();
    assertEquals(w.genCalls.length, 1, code);
  }
});

Deno.test("B6b falha passageira ao criar o fluxo: o plano fica no draft e a 2ª tentativa grava sem chamar a IA", async () => {
  for (const code of ["40001", "57014", ABORT.code!]) {
    const w = world();
    w.createErrors.push(code);
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    await w.cron();
    const draft = w.drafts.get(d)!;
    assertEquals([w.jobOf(d).status, draft.status, draft.ai_plan, draft.tokens_in], ["pending", "running", okPlan(), 120], code);
    w.advance(60_000);
    assertEquals(await (await w.cron()).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 }, code);
    assertEquals([draft.status, draft.tokens_in, draft.tokens_out, w.flows.length, w.genCalls.length], ["done", 120, 80, 1, 1], code);
    assertEquals(w.calls.filter((c) => c === "savePlan").length, 1, code);
    assert(validateFlowGraph(w.flows[0].graph).ok);
  }
});

Deno.test("B10d falha passageira ao gravar o plano: o fluxo sai com o plano em memória, sem 2ª chamada à IA", async () => {
  for (const code of ["40001", "57014", ABORT.code!]) {
    const w = world();
    w.savePlanErrors.push(code);
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    assertEquals(await (await w.cron()).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 }, code);
    const draft = w.drafts.get(d)!;
    assertEquals([draft.status, draft.ai_plan, w.jobOf(d).status, w.flows.length], ["done", null, "done", 1], code);
    assert(validateFlowGraph(w.flows[0].graph).ok);
    w.advance(60_000);
    await w.cron();
    assertEquals([w.genCalls.length, w.flows.length], [1, 1], code);
  }
});

Deno.test("B10d plano não gravado e falha ao criar o fluxo: failed na hora, sem retentar nem chamar a IA de novo", async () => {
  for (const [planCode, createCode] of [["40001", "40001"], ["40001", "57014"], ["57014", "22023"]]) {
    const w = world();
    w.savePlanErrors.push(planCode);
    w.createErrors.push(createCode);
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    await w.cron();
    const label = `${planCode}/${createCode}`;
    assertEquals([w.drafts.get(d)!.status, w.drafts.get(d)!.error_message], ["failed", MESSAGES.generic], label);
    assertEquals([w.jobOf(d).status, w.jobOf(d).last_error, w.flows.length], ["dead", `falha: ${createCode}`, 0], label);
    w.advance(60_000);
    await w.cron();
    assertEquals(w.genCalls.length, 1, label);
  }
});

Deno.test("B10d2 plano não gravado, criação e draftFailed falham: job dead sem retentar e 1 chamada à IA", async () => {
  for (const code of ["40001", "57014", ABORT.code!]) {
    const w = world();
    w.savePlanErrors.push(code);
    w.createErrors.push(code);
    w.draftFailedErrors.push(code);
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    await w.cron();
    // o abort (code "20") vai para o last_error como "desconhecido", pelo errorCode
    const lastError = `falha: ${code === ABORT.code ? "desconhecido" : code}`;
    assertEquals([w.jobOf(d).status, w.jobOf(d).last_error, w.flows.length], ["dead", lastError, 0], code);
    w.advance(60_000);
    await w.cron();
    // o draft que ficou running é fechado pela fail_orphan_ai_flow_drafts (job dead), com o texto do 03-FLUXO
    assertEquals([w.drafts.get(d)!.status, w.drafts.get(d)!.error_message], ["failed", MESSAGES.generic], code);
    assertEquals([w.genCalls.length, w.flows.length], [1, 0], code);
  }
});

Deno.test("B10d2 plano não gravado e resposta perdida depois do commit: relê o draft e fecha done, sem log failed", async () => {
  for (const code of ["40001", "57014", ABORT.code!]) {
    const w = world();
    w.savePlanErrors.push(code);
    w.createAfterCommit.push(code);
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    assertEquals(await (await w.cron()).json(), { pegos: 1, feitos: 1, falhas: 0, retentar: 0 }, code);
    const draft = w.drafts.get(d)!;
    assertEquals([w.jobOf(d).status, w.jobOf(d).last_error, draft.status, w.flows.length], ["done", null, "done", 1], code);
    assertEquals(draft.flow_id, w.flows[0].id, code);
    assertEquals(w.logs.filter((l) => JSON.parse(l).resultado === "failed"), [], code);
    assertEquals(w.calls.filter((c) => c === "draftState").length, 1, code);
    w.advance(60_000);
    await w.cron();
    assertEquals([w.genCalls.length, w.flows.length], [1, 1], code);
  }
});

Deno.test("B10d2 texto da falha genérica é o do 03-FLUXO", () => {
  assertEquals(MESSAGES.generic, "Não foi possível gerar. Tente de novo ou monte manualmente.");
});

Deno.test("B6b isTransientDb: passageiros pela lista; o resto é permanente", () => {
  for (const e of [{ code: "40001" }, { code: "40P01" }, { code: "57014" }, { code: "53300" }, { code: "08006" },
    { code: "PGRST003" }, { code: "" }, { code: "20" }, { status: 503 }, new TypeError("rede"),
    new DOMException("x", "AbortError")]) {
    assert(isTransientDb(e), JSON.stringify(e));
  }
  for (const e of [{ code: "22023" }, { code: "42501" }, { code: "P0002" }, { code: "23505" }, { code: "PGRST202" },
    { code: "42703" }, { status: 400 }]) {
    assert(!isTransientDb(e), JSON.stringify(e));
  }
});

// ---- anthropic.ts: o SDK oficial sobre um fetch simulado ----
type Sent = { url: string; headers: Headers; body: Record<string, unknown> };

function fakeApi(respond: (sent: Sent, signal?: AbortSignal | null) => Promise<Response>) {
  const sent: Sent[] = [];
  const fetchFn = (async (input: string | URL | Request, init?: RequestInit) => {
    const req = input instanceof Request ? input : new Request(String(input), init);
    const s = {
      url: req.url,
      headers: new Headers(init?.headers ?? req.headers),
      body: JSON.parse(String(init?.body ?? (await req.text()) ?? "{}")),
    };
    sent.push(s);
    return await respond(s, init?.signal ?? req.signal);
  }) as typeof fetch;
  return { sent, fetchFn };
}
const message = (text: string, stop = "end_turn") =>
  Response.json({
    id: "msg_1",
    type: "message",
    role: "assistant",
    model: "modelo-de-teste",
    content: [{ type: "text", text }],
    stop_reason: stop,
    stop_sequence: null,
    usage: { input_tokens: 321, output_tokens: 123 },
  });
const apiError = (status: number, type: string) =>
  Response.json({ type: "error", error: { type, message: BAIT } }, { status });
const input: GenInput = { sourceType: "roteiro", mediaType: null, text: ROTEIRO };

Deno.test("anthropic: pedido só com o modelo do secret e saída estruturada, sem modelo de reserva; plano e tokens lidos", async () => {
  const api = fakeApi(() => Promise.resolve(message(JSON.stringify(okPlan()))));
  const gen = createGenerator({ apiKey: "chave-de-teste", model: "modelo-de-teste", fetch: api.fetchFn });
  const r = await gen(input, 30_000);
  assertEquals(r, { ok: true, plan: okPlan(), tokensIn: 321, tokensOut: 123 });
  const s = api.sent[0];
  assertEquals([s.body.model, s.body.max_tokens], ["modelo-de-teste", 8000]);
  assertEquals(s.body.output_config, { effort: "low", format: { type: "json_schema", schema: PLAN_SCHEMA } });
  assertEquals(s.headers.get("x-api-key"), "chave-de-teste");
  assertEquals([s.body.fallbacks, s.headers.get("anthropic-beta"), new URL(s.url).search], [undefined, null, ""]);
  assert(JSON.stringify(s.body.messages).includes("<origem>"));
  assertEquals(api.sent.length, 1);
});

Deno.test("recusa do modelo: failed com o motivo genérico, sem fluxo e sem segunda chamada a outro modelo", async () => {
  const w = world();
  const api = fakeApi(() => Promise.resolve(message("{}", "refusal")));
  const gen = createGenerator({ apiKey: "k", model: "modelo-do-secret", fetch: api.fetchFn });
  w.gen = (i, t) => gen(i, t);
  const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
  await w.cron();
  assertEquals([w.drafts.get(d)!.status, w.drafts.get(d)!.error_message], ["failed", MESSAGES.generic]);
  assertEquals([w.flows.length, w.jobOf(d).status, w.jobOf(d).last_error], [0, "dead", "falha: recusa"]);
  assertEquals(api.sent.map((s) => [s.body.model, s.body.fallbacks]), [["modelo-do-secret", undefined]]);
});

Deno.test("anthropic: recusa, JSON inválido e max_tokens não viram plano", async () => {
  for (const [res, kind, code] of [
    [message("{}", "refusal"), "refused", "recusa"],
    [message(`texto ${BAIT}`), "invalid", "json_invalido"],
    [message('{"keywords": [', "max_tokens"), "invalid", "max_tokens"],
  ] as const) {
    const api = fakeApi(() => Promise.resolve(res.clone()));
    const r = await createGenerator({ apiKey: "k", model: "m", fetch: api.fetchFn })(input, 30_000);
    assertEquals(r.ok ? null : [r.kind, r.code, r.tokensIn], [kind, code, 321]);
    assert(!BAIT_RE.test(JSON.stringify(r)));
  }
});

Deno.test("anthropic: 429, 5xx e 529 são transitórios; 4xx é fatal; rede e timeout; nenhuma retentativa no HTTP", async () => {
  const cases: [() => Promise<Response>, string, string][] = [
    [() => Promise.resolve(apiError(429, "rate_limit_error")), "rate_limit", "http_429"],
    [() => Promise.resolve(apiError(500, "api_error")), "transient", "http_500"],
    [() => Promise.resolve(apiError(529, "overloaded_error")), "transient", "http_529"],
    [() => Promise.resolve(apiError(400, "invalid_request_error")), "fatal", "http_400"],
    [() => Promise.resolve(apiError(401, "authentication_error")), "fatal", "http_401"],
    [() => Promise.reject(new TypeError(BAIT)), "transient", "rede"],
  ];
  for (const [respond, kind, code] of cases) {
    const api = fakeApi(respond);
    const r = await createGenerator({ apiKey: "k", model: "m", fetch: api.fetchFn })(input, 30_000);
    assertEquals(r.ok ? null : [r.kind, r.code], [kind, code]);
    assertEquals(api.sent.length, 1);
    assert(!BAIT_RE.test(JSON.stringify(r)));
  }
  // resposta que não chega: o prazo da chamada corta
  const hang = fakeApi((_s, signal) =>
    new Promise((_resolve, reject) => {
      signal?.addEventListener("abort", () => reject(new DOMException("abortado", "AbortError")));
    })
  );
  const started = Date.now();
  const r = await createGenerator({ apiKey: "k", model: "m", fetch: hang.fetchFn })(input, 200);
  assertEquals(r.ok ? null : [r.kind, r.code], ["timeout", "timeout"]);
  assert(Date.now() - started < 5_000);
});

Deno.test("secrets: chave do ANTHROPIC_API_KEY; modelo padrão sem o MW_ANTHROPIC_MODEL; o do secret quando existe", () => {
  const env = (vars: Record<string, string>) => (name: string) => vars[name];
  assertEquals(optionsFromEnv(env({ ANTHROPIC_API_KEY: "chave-compartilhada" })), {
    apiKey: "chave-compartilhada",
    model: "claude-sonnet-5-5",
  });
  assertEquals(DEFAULT_MODEL, "claude-sonnet-5-5");
  assertEquals(
    optionsFromEnv(env({ ANTHROPIC_API_KEY: "k", MW_ANTHROPIC_MODEL: "modelo-do-secret" })).model,
    "modelo-do-secret",
  );
  assertEquals(optionsFromEnv(env({ ANTHROPIC_API_KEY: "k", MW_ANTHROPIC_MODEL: "  " })).model, "claude-sonnet-5-5");
  // o nome antigo da chave não vale
  assertEquals(optionsFromEnv(env({ MW_ANTHROPIC_API_KEY: "antiga" })).apiKey, "");
});

Deno.test("anthropic: sem chave ou modelo, não chama a API", async () => {
  const api = fakeApi(() => Promise.resolve(message("{}")));
  const r = await createGenerator({ apiKey: "", model: "m", fetch: api.fetchFn })(input, 30_000);
  assertEquals([r.ok ? null : r.code, api.sent.length], ["sem_configuracao", 0]);
});

// ---- B6d: a Anthropic entrega os cabeçalhos na hora e o corpo nunca termina (nem com o abort) ----
function stuckApi() {
  return fakeApi(() =>
    Promise.resolve(
      new Response(
        new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode('{"id":"msg_1",'));
          },
        }),
        { status: 200, headers: { "content-type": "application/json" } },
      ),
    )
  );
}

Deno.test("B6d corpo da Anthropic que não termina: a Edge responde até 55 s, direta e pelo cron; retry e 0 fluxos", async () => {
  for (const path of ["direta", "cron"] as const) {
    using time = new FakeTime();
    const w = world({ fakeTime: true });
    const api = stuckApi();
    const gen = createGenerator({ apiKey: "k", model: "m", fetch: api.fetchFn });
    w.gen = (i, t) => gen(i, t);
    w.users.set("jwt-editor", { id: "u3", roles: new Map([[WS, "editor"]]) });
    const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
    const started = w.now();
    const res = await settle(time, path === "direta" ? w.direct("jwt-editor", { draft_id: d }) : w.cron());
    const elapsed = w.now() - started;
    assert(elapsed <= 55_000 + STEP_MS, `${path}: resposta aos ${elapsed} ms`);
    const body = await res.json();
    assertEquals([res.status, path === "direta" ? body.resultado : body.retentar], [200, path === "direta" ? "retry" : 1], path);
    // o job volta para a fila pelo caminho normal (pending, 1 tentativa, motivo de prazo), não fica preso em running
    const job = w.jobOf(d);
    assertEquals([job.status, job.attempts, job.last_error, w.drafts.get(d)!.status], ["pending", 1, "falha: timeout", "running"], path);
    assertEquals([w.flows.length, api.sent.length], [0, 1], path);
  }
});

Deno.test("B6d cron 2 vezes com o corpo parado: 0 fluxos e 1 chamada à IA por tentativa", async () => {
  using time = new FakeTime();
  const w = world({ fakeTime: true });
  const api = stuckApi();
  const gen = createGenerator({ apiKey: "k", model: "m", fetch: api.fetchFn });
  w.gen = (i, t) => gen(i, t);
  const d = w.addDraft({ type: "roteiro", text: ROTEIRO });
  for (let i = 1; i <= 2; i++) {
    if (i === 2) w.advance(60_000);
    const res = await settle(time, w.cron());
    assertEquals(await res.json(), { pegos: 1, feitos: 0, falhas: 0, retentar: 1 }, `rodada ${i}`);
    assertEquals([w.jobOf(d).attempts, api.sent.length, w.genCalls.length, w.flows.length], [i, i, i, 0], `rodada ${i}`);
  }
});

// ---- B10d (SUGGESTION do Codex da B6d): o fetch simulado observa o signal ----
// timers criados durante a chamada que nem dispararam nem foram limpos
function trackTimers() {
  const realSet = globalThis.setTimeout;
  const realClear = globalThis.clearTimeout;
  const active = new Set<unknown>();
  globalThis.setTimeout = ((fn: () => void, ms?: number) => {
    const id = realSet(() => {
      active.delete(id);
      fn();
    }, ms);
    active.add(id);
    return id;
  }) as typeof setTimeout;
  globalThis.clearTimeout = ((id?: ReturnType<typeof setTimeout>) => {
    if (id !== undefined) active.delete(id);
    realClear(id);
  }) as typeof clearTimeout;
  return {
    active,
    [Symbol.dispose]() {
      globalThis.setTimeout = realSet;
      globalThis.clearTimeout = realClear;
    },
  };
}

// corpo que só termina com o abort: o signal recebido derruba a leitura, como no fetch de verdade
function abortAwareApi(respond: "ok" | "erro" | "parado") {
  const seen = { aborted: false, readRejected: false };
  let readSettled: () => void = () => {};
  const readDone = new Promise<void>((resolve) => (readSettled = resolve));
  const api = fakeApi((_s, signal) => {
    signal?.addEventListener("abort", () => (seen.aborted = true));
    if (respond === "ok") return Promise.resolve(message(JSON.stringify(okPlan())));
    if (respond === "erro") return Promise.resolve(apiError(500, "api_error"));
    const res = new Response(
      new ReadableStream<Uint8Array>({
        start(controller) {
          controller.enqueue(new TextEncoder().encode('{"id":"msg_1",'));
          signal?.addEventListener("abort", () => controller.error(new DOMException("abortado", "AbortError")));
        },
      }),
      { status: 200, headers: { "content-type": "application/json" } },
    );
    for (const k of ["json", "text", "arrayBuffer"] as const) {
      const read = res[k].bind(res) as () => Promise<unknown>;
      (res as unknown as Record<string, () => Promise<unknown>>)[k] = () =>
        read().then((v) => {
          readSettled();
          return v;
        }, (e) => {
          seen.readRejected = true;
          readSettled();
          throw e;
        });
    }
    return Promise.resolve(res);
  });
  return { ...api, seen, readDone };
}

Deno.test("B10d anthropic: prazo cancela pelo signal e a leitura parada rejeita; sem timer pendente após sucesso e erro", async () => {
  // corpo parado: o abort chega ao fetch, a leitura rejeita e nenhum timer fica para trás
  {
    using timers = trackTimers();
    const api = abortAwareApi("parado");
    const r = await createGenerator({ apiKey: "k", model: "m", fetch: api.fetchFn })(input, 200);
    assertEquals(r.ok ? null : [r.kind, r.code], ["timeout", "timeout"]);
    let wait: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([api.readDone, new Promise((resolve) => (wait = setTimeout(resolve, 2_000)))]);
    clearTimeout(wait);
    assertEquals([api.seen.aborted, api.seen.readRejected, api.sent.length], [true, true, 1]);
    assertEquals(timers.active.size, 0, "timer pendente depois do prazo");
  }
  // sucesso e erro HTTP: sem abort e sem timer pendente
  for (const respond of ["ok", "erro"] as const) {
    using timers = trackTimers();
    const api = abortAwareApi(respond);
    const r = await createGenerator({ apiKey: "k", model: "m", fetch: api.fetchFn })(input, 30_000);
    assertEquals(r.ok ? "ok" : [r.kind, r.code], respond === "ok" ? "ok" : ["transient", "http_500"], respond);
    assertEquals([api.seen.aborted, timers.active.size], [false, 0], respond);
  }
});
