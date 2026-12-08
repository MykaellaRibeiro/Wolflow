// deno test supabase/functions/mw-workspace-purge/handler.test.ts
import { assert, assertEquals } from "jsr:@std/assert@1";
import { createHandler, type Deps, failureMail, isReservedDomain, type Mail } from "./handler.ts";
import type { UnsubscribeResult } from "../_shared/ig-unsubscribe.ts";

const SECRET = "segredo";
const WS = "b0000000-0000-4000-8000-000000000001";
const ID = "d0000000-0000-4000-8000-000000000001";
const TOKEN = "e0000000-0000-4000-8000-000000000001";

type Call = { fn: string; args: Record<string, unknown> };

function claimRun(over: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    kind: "run",
    id: ID,
    token: TOKEN,
    workspace_id: WS,
    attempt: 1,
    steps: {},
    protected: false,
    whatsapp: [{ id: "x", instance: "mw-abc" }],
    domains: [{ id: "y", name: "loja.com.br", resend_domain_id: "rs-1" }],
    files: [
      { bucket: "mw-email-assets", paths: ["0eb94988-aceb-400d-a750-abfa1a4faf45.png"] },
      { bucket: "mw-flow-assets", paths: [`${WS}/0eb94988-aceb-400d-a750-abfa1a4faf45.png`] },
      { bucket: "mw-group-pictures", paths: [`gp-${"a".repeat(32)}.jpg`] },
      { bucket: "mw-contact-imports", paths: [`${WS}/0eb94988-aceb-400d-a750-abfa1a4faf45/source.csv`] },
    ],
    prefixes: [{ bucket: "mw-flow-assets", prefix: `${WS}/` }, { bucket: "mw-contact-imports", prefix: `${WS}/` }],
    ...over,
  };
}

type Opts = {
  claims?: unknown[];
  evolutionRemove?: number | null;
  resendList?: { status: number | null; body: unknown };
  resendRemove?: number | null;
  storageRemove?: boolean;
  listed?: string[];
  failResult?: unknown;
  rpcError?: Record<string, unknown>;
  clock?: number[];
  // B42c: os tokens que a workspace_deletion_ig_tokens devolve e o que o Meta responde
  igTokens?: unknown;
  meta?: UnsubscribeResult;
};

function setup(o: Opts = {}) {
  const calls: Call[] = [];
  const order: string[] = [];
  const mails: Mail[] = [];
  const logs: Record<string, unknown>[] = [];
  const removed: Record<string, string[]> = {};
  const claims = [...(o.claims ?? [claimRun(), null])];
  let t = 0;
  const clock = o.clock ? [...o.clock] : null;
  const deps: Deps = {
    cronSecret: SECRET,
    rpc(fn, args) {
      calls.push({ fn, args });
      if (fn === "workspace_deletion_claim") return Promise.resolve({ data: claims.shift() ?? null, error: null });
      order.push(fn === "workspace_deletion_step" ? `step:${args.p_step}` : fn);
      if (o.rpcError && o.rpcError.fn === fn) return Promise.resolve({ data: null, error: o.rpcError.error });
      if (fn === "workspace_deletion_ig_tokens") {
        return Promise.resolve({ data: o.igTokens ?? [{ id: "ig-1", token: "tk-segredo-1" }], error: null });
      }
      if (fn === "workspace_deletion_fail") {
        return Promise.resolve({ data: o.failResult ?? { notify: false, status: "pending" }, error: null });
      }
      return Promise.resolve({ data: { status: "ok" }, error: null });
    },
    evolution: {
      logout(instance) {
        order.push(`logout:${instance}`);
        return Promise.resolve({ status: 400, body: null });
      },
      remove(instance) {
        order.push(`evolution:${instance}`);
        return Promise.resolve({ status: o.evolutionRemove === undefined ? 200 : o.evolutionRemove, body: null });
      },
    },
    resend: {
      list(after) {
        order.push(`resend_list:${after ?? ""}`);
        const r = o.resendList ?? { status: 200, body: { data: [{ id: "rs-2", name: "LOJA.com.br" }, { id: "rs-9", name: "outra.com" }], has_more: false } };
        return Promise.resolve({ ...r, retryAfter: null });
      },
      remove(id) {
        order.push(`resend:${id}`);
        return Promise.resolve({ status: o.resendRemove === undefined ? 200 : o.resendRemove, body: null, retryAfter: null });
      },
    },
    storage: {
      remove(bucket, paths) {
        order.push(`storage:${bucket}`);
        (removed[bucket] ??= []).push(...paths);
        return Promise.resolve({ ok: o.storageRemove ?? true, status: o.storageRemove === false ? 500 : 200 });
      },
      list(bucket, folder) {
        order.push(`list:${bucket}:${folder}`);
        return Promise.resolve({ ok: true, status: 200, paths: o.listed ?? [`${folder}/sobra.png`, "outro/x.png"], truncated: false });
      },
    },
    meta: {
      unsubscribe(token) {
        order.push(`meta:${token}`);
        return Promise.resolve(o.meta ?? { result: "cancelada" });
      },
    },
    sendMail(mail) {
      mails.push(mail);
      return Promise.resolve({ ok: true, code: "http_200" });
    },
    log: (_level, entry) => logs.push(entry),
    now: () => clock ? (clock.length > 1 ? clock.shift()! : clock[0]) : t++,
  };
  return { handler: createHandler(deps), calls, order, mails, logs, removed };
}

const post = (secret = SECRET) =>
  new Request("http://x/", { method: "POST", headers: { "x-mw-cron-secret": secret } });

Deno.test("sem o segredo do cron: 401; GET: 405; nada chamado", async () => {
  const s = setup();
  assertEquals((await s.handler(post("errado"))).status, 401);
  assertEquals((await s.handler(new Request("http://x/"))).status, 405);
  assertEquals(s.calls, []);
});

Deno.test("caminho feliz: a, b, c, d e e nesta ordem; o banco só no fim", async () => {
  const s = setup();
  const res = await s.handler(post());
  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals([body.empresas, body.concluidas, body.falhas], [1, 1, 0]);
  assertEquals(s.order, [
    "logout:mw-abc", "evolution:mw-abc", "step:whatsapp",
    "workspace_deletion_ig_tokens", "meta:tk-segredo-1", "step:instagram_meta",
    "workspace_deletion_instagram",
    "resend_list:", "resend:rs-1", "resend:rs-2", "step:email",
    "storage:mw-email-assets", "storage:mw-flow-assets", "storage:mw-group-pictures", "storage:mw-contact-imports",
    "list:mw-flow-assets:" + WS, "storage:mw-flow-assets", "list:mw-contact-imports:" + WS, "storage:mw-contact-imports",
    "step:storage",
    "workspace_deletion_finish",
  ]);
  // o que a listagem trouxe fora de <workspace>/ não é apagado
  assert(!Object.values(s.removed).flat().includes("outro/x.png"));
  assert(s.removed["mw-flow-assets"].includes(`${WS}/sobra.png`));
  const step = s.calls.find((c) => c.fn === "workspace_deletion_step" && c.args.p_step === "storage")!;
  assertEquals(step.args, { p_id: ID, p_token: TOKEN, p_step: "storage", p_counts: { arquivos: 6 } });
  assertEquals(s.mails, []);
});

Deno.test("falha transitória da Evolution: para, avisa o banco e não apaga nada depois", async () => {
  const s = setup({ evolutionRemove: 503 });
  await s.handler(post());
  assertEquals(s.order, ["logout:mw-abc", "evolution:mw-abc", "workspace_deletion_fail"]);
  const fail = s.calls.find((c) => c.fn === "workspace_deletion_fail")!;
  assertEquals(fail.args, { p_id: ID, p_token: TOKEN, p_step: "whatsapp", p_code: "evolution_503", p_transient: true });
  assert(!s.order.includes("workspace_deletion_finish") && !s.order.some((x) => x.startsWith("resend")));
  assertEquals(s.mails, []);
});

Deno.test("falha que não é transitória (401) e o banco diz notify: e-mail a quem pediu, sem apagar o banco", async () => {
  const s = setup({
    evolutionRemove: 401,
    failResult: { notify: true, status: "failed", id: ID, name: "Loja <Teste>", step: "whatsapp", error: "evolution_401", email: "ana@wolfgestao.com" },
  });
  const body = await (await s.handler(post())).json();
  assertEquals([body.falhas, body.avisos], [1, 1]);
  const fail = s.calls.find((c) => c.fn === "workspace_deletion_fail")!;
  assertEquals([fail.args.p_code, fail.args.p_transient], ["evolution_401", false]);
  assertEquals(s.mails.length, 1);
  assertEquals(s.mails[0].to, "ana@wolfgestao.com");
  assertEquals(s.mails[0].subject, "Não foi possível apagar a empresa Loja <Teste>");
  assert(s.mails[0].html.includes("Loja &lt;Teste&gt;") && s.mails[0].text.includes("no passo WhatsApp"));
  assert(!s.order.includes("workspace_deletion_finish"));
  // log sem e-mail nem nome
  assert(!JSON.stringify(s.logs).includes("ana@") && !JSON.stringify(s.logs).includes("Loja"));
});

Deno.test("Evolution sem resposta: evolution_rede, transitória; 404 vale como apagada", async () => {
  const rede = setup({ evolutionRemove: null });
  await rede.handler(post());
  const fail = rede.calls.find((c) => c.fn === "workspace_deletion_fail")!;
  assertEquals([fail.args.p_code, fail.args.p_transient], ["evolution_rede", true]);
  const gone = setup({ evolutionRemove: 404 });
  await gone.handler(post());
  assert(gone.order.includes("workspace_deletion_finish"));
});

Deno.test("repetição: passos 'ok' não rodam de novo; 404 do Resend vale", async () => {
  const s = setup({
    claims: [claimRun({ steps: { whatsapp: { status: "ok" }, instagram: { status: "ok" } } }), null],
    resendRemove: 404,
  });
  await s.handler(post());
  assert(!s.order.some((x) => x.startsWith("evolution") || x.startsWith("logout")));
  assert(!s.order.includes("workspace_deletion_instagram"));
  assertEquals(s.order.at(-1), "workspace_deletion_finish");
});

Deno.test("domínio numa raiz reservada: para sem chamar o Resend, não transitória", async () => {
  for (const name of ["news.wolfaceleradora.com", "WOLFGESTAO.COM.", "x.y.wolfgestao.com"]) {
    const s = setup({ claims: [claimRun({ domains: [{ id: "y", name, resend_domain_id: "rs-w" }] }), null] });
    await s.handler(post());
    assert(!s.order.some((x) => x.startsWith("resend")), name);
    const fail = s.calls.find((c) => c.fn === "workspace_deletion_fail")!;
    assertEquals([fail.args.p_step, fail.args.p_code, fail.args.p_transient], ["email", "dominio_reservado", false]);
    assert(!s.order.includes("workspace_deletion_finish"));
  }
  assertEquals(isReservedDomain("wolfaceleradora.com.br"), false);
  assertEquals(isReservedDomain("notwolfgestao.com"), false);
});

Deno.test("empresa da Wolf (protected): para antes de qualquer chamada", async () => {
  const s = setup({ claims: [claimRun({ protected: true }), null] });
  await s.handler(post());
  assertEquals(s.order, ["workspace_deletion_fail"]);
  const fail = s.calls.find((c) => c.fn === "workspace_deletion_fail")!;
  assertEquals([fail.args.p_step, fail.args.p_code, fail.args.p_transient], ["database", "empresa_wolf", false]);
});

Deno.test("Resend fora no list: resend_500 transitória; storage falha: para antes do banco", async () => {
  const r = setup({ resendList: { status: 500, body: null } });
  await r.handler(post());
  const f1 = r.calls.find((c) => c.fn === "workspace_deletion_fail")!;
  assertEquals([f1.args.p_step, f1.args.p_code, f1.args.p_transient], ["email", "resend_500", true]);
  const st = setup({ storageRemove: false });
  await st.handler(post());
  const f2 = st.calls.find((c) => c.fn === "workspace_deletion_fail")!;
  assertEquals([f2.args.p_step, f2.args.p_code, f2.args.p_transient], ["storage", "storage_500", true]);
  assert(!st.order.includes("workspace_deletion_finish"));
});

Deno.test("caminho fora do formato do bucket ou prefixo de outro workspace: para sem apagar", async () => {
  const outro = "b0000000-0000-4000-8000-000000000002";
  const bad = [
    { files: [{ bucket: "mw-flow-assets", paths: [`${outro}/a.png`] }] },
    { files: [{ bucket: "mw-flow-assets", paths: [`${WS}/../x`] }] },
    { files: [{ bucket: "mw-email-assets", paths: ["pasta/a.png"] }] },
    { files: [{ bucket: "outro-bucket", paths: ["a"] }] },
    { files: [], prefixes: [{ bucket: "mw-flow-assets", prefix: "" }] },
    { files: [], prefixes: [{ bucket: "mw-email-assets", prefix: `${WS}/` }] },
  ];
  for (const over of bad) {
    const s = setup({ claims: [claimRun({ steps: { whatsapp: { status: "ok" }, instagram: { status: "ok" }, email: { status: "ok" } }, ...over }), null] });
    await s.handler(post());
    const fail = s.calls.find((c) => c.fn === "workspace_deletion_fail")!;
    assertEquals([fail.args.p_code, fail.args.p_transient], ["storage_caminho", false], JSON.stringify(over));
    assert(!s.order.includes("workspace_deletion_finish"));
  }
});

Deno.test("a vez perdida (PT409) no passo: para sem gravar falha", async () => {
  const s = setup({ rpcError: { fn: "workspace_deletion_instagram", error: { code: "PT409", message: "x" } } });
  await s.handler(post());
  assert(!s.order.includes("workspace_deletion_fail"));
  assert(!s.order.includes("workspace_deletion_finish"));
});

Deno.test("sem tempo para o próximo passo: 'prazo' (transitória) e para", async () => {
  // a execução começa em 0; o 1º passo já encontra 45 s gastos
  const s = setup({ clock: [0, 0, 45_000] });
  await s.handler(post());
  const fail = s.calls.find((c) => c.fn === "workspace_deletion_fail")!;
  assertEquals([fail.args.p_step, fail.args.p_code, fail.args.p_transient], ["whatsapp", "prazo", true]);
  assert(!s.order.some((x) => x.startsWith("evolution")));
});

Deno.test("aviso de quem esgotou as tentativas (kind notify) e kind done", async () => {
  const s = setup({
    claims: [{ kind: "notify", id: ID, name: "Loja", step: null, error: "timeout", email: "ana@wolfgestao.com" },
      { kind: "done", id: ID }, null],
  });
  const body = await (await s.handler(post())).json();
  assertEquals([body.empresas, body.avisos, body.falhas], [2, 1, 1]);
  assertEquals(s.mails[0].text.includes("antes de terminar"), true);
  // e-mail fora de @wolfgestao.com não recebe
  const x = setup({ claims: [{ kind: "notify", id: ID, name: "Loja", step: null, error: "timeout", email: "a@b.com" }, null] });
  await x.handler(post());
  assertEquals(x.mails, []);
});

Deno.test("até 3 empresas por execução", async () => {
  const s = setup({ claims: [claimRun(), claimRun(), claimRun(), claimRun()] });
  const body = await (await s.handler(post())).json();
  assertEquals([body.empresas, body.concluidas], [3, 3]);
});

Deno.test("texto do aviso sem travessão", () => {
  const m = failureMail("ana@wolfgestao.com", "Loja", "storage", "storage_500");
  assert(!/[—–]/.test(m.subject + m.text + m.html));
  assert(m.text.includes("no passo arquivos (código storage_500)"));
});

Deno.test("B42c: a assinatura no Meta sai antes do token; token vencido conta como feito; o token não vai para log", async () => {
  const s = setup({ igTokens: [{ id: "a", token: "tk-a" }, { id: "b", token: "tk-b" }], meta: { result: "token_vencido" } });
  await s.handler(post());
  assert(s.order.indexOf("meta:tk-b") < s.order.indexOf("workspace_deletion_instagram"));
  const step = s.calls.find((c) => c.fn === "workspace_deletion_step" && c.args.p_step === "instagram_meta")!;
  assertEquals(step.args.p_counts, { contas: 2, canceladas: 0, tokens_vencidos: 2, meta_recusou: 0, tentativas: 0 });
  assertEquals(s.order.at(-1), "workspace_deletion_finish");
  assert(!JSON.stringify(s.logs).includes("tk-"));
});

Deno.test("B42c: sem conta com token, o passo instagram_meta fica ok com 0 e o Meta não é chamado", async () => {
  const s = setup({ igTokens: [] });
  await s.handler(post());
  assert(!s.order.some((x) => x.startsWith("meta:")));
  const step = s.calls.find((c) => c.fn === "workspace_deletion_step" && c.args.p_step === "instagram_meta")!;
  assertEquals(step.args.p_counts, { contas: 0, canceladas: 0, tokens_vencidos: 0, meta_recusou: 0, tentativas: 0 });
});

Deno.test("B42c: Meta com falha passageira volta para a fila no passo instagram antes da última tentativa", async () => {
  const p = setup({ meta: { result: "passageira", code: "meta_503" } });
  await p.handler(post());
  const f1 = p.calls.find((c) => c.fn === "workspace_deletion_fail")!;
  assertEquals([f1.args.p_step, f1.args.p_code, f1.args.p_transient], ["instagram", "meta_503", true]);
  assert(!p.order.includes("workspace_deletion_instagram") && !p.order.includes("step:instagram_meta"));
});

Deno.test("W107: recusa definitiva e falha passageira na última tentativa seguem a exclusão com o motivo", async () => {
  const d = setup({ meta: { result: "definitiva", code: "meta_400_100" } });
  await d.handler(post());
  assert(!d.order.includes("workspace_deletion_fail"));
  assertEquals(d.calls.find((c) => c.fn === "workspace_deletion_step" && c.args.p_step === "instagram_meta")!.args.p_counts,
    { contas: 1, canceladas: 0, tokens_vencidos: 0, meta_recusou: 1, tentativas: 0 });
  assert(d.order.indexOf("step:instagram_meta") < d.order.indexOf("workspace_deletion_instagram"));
  assertEquals(d.order.at(-1), "workspace_deletion_finish");
  const t = setup({ claims: [claimRun({ attempt: 5 }), null], meta: { result: "passageira", code: "meta_503" } });
  await t.handler(post());
  assert(!t.order.includes("workspace_deletion_fail"));
  assertEquals(t.calls.find((c) => c.fn === "workspace_deletion_step" && c.args.p_step === "instagram_meta")!.args.p_counts,
    { contas: 1, canceladas: 0, tokens_vencidos: 0, meta_recusou: 0, tentativas: 1 });
  assertEquals(t.order.at(-1), "workspace_deletion_finish");
});

Deno.test("B42c: resposta da lista de tokens fora do formato ou erro do banco: para antes do Meta", async () => {
  const bad = setup({ igTokens: [{ id: "a" }] });
  await bad.handler(post());
  const f1 = bad.calls.find((c) => c.fn === "workspace_deletion_fail")!;
  assertEquals([f1.args.p_step, f1.args.p_code, f1.args.p_transient], ["instagram", "instagram_banco", false]);
  const err = setup({ rpcError: { fn: "workspace_deletion_ig_tokens", error: { code: "PGRST202", message: "x" } } });
  await err.handler(post());
  const f2 = err.calls.find((c) => c.fn === "workspace_deletion_fail")!;
  assertEquals([f2.args.p_code, f2.args.p_transient], ["instagram_banco", true]);
  assert(!err.order.some((x) => x.startsWith("meta:")));
});
