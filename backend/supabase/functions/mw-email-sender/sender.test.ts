// deno test supabase/functions/mw-email-sender/
import { assert, assertEquals } from "jsr:@std/assert@1";
import type { ResendResponse } from "../mw-email-domain/resend.ts";
import { BODY_DEADLINE_MS } from "../_shared/http.ts";
import { FOOTER_REASON } from "./message.ts";
import {
  classify,
  createHandler,
  type Deps,
  paced,
  pointed,
  redactEmails,
  type RpcResult,
  type Summary,
} from "./sender.ts";

const SECRET = "segredo-do-cron";
const FRONT = "https://wolflowv1.lovable.app";
const UNSUB = "https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-email-unsubscribe";
const CAMP = "11111111-1111-4111-8111-111111111111";
const CAMP2 = "22222222-2222-4222-8222-222222222222";
const WS = "Loja <Isca> & Cia";
// iscas: nenhuma pode aparecer no log nem na resposta
const BAITS = ["isca.pessoa", "Isca Nome", "Assunto isca", "Rua Isca", "/descadastro", "mw-email-unsubscribe?t=", "re_isca", "Motivo Isca"];
const token = (i: number) => i.toString(16).padStart(2, "0").repeat(32);
const sha256Hex = async (text: string) =>
  Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))),
    (b) => b.toString(16).padStart(2, "0")).join("");

function payload(campaignId: string, batchNo: number, n: number, extra: Record<string, unknown> = {}) {
  return {
    status: "claimed",
    campaign_id: campaignId,
    batch_no: batchNo,
    idempotency_key: `mw-camp-${campaignId}-${batchNo}`,
    attempts: 0,
    from: { name: "Loja Isca", local: "ofertas", domain: "news.loja.com.br" },
    reply_to: "atendimento@loja.com.br",
    subject: "Assunto isca {{first_name}}",
    preheader: "Pré {{first_name|\"cliente\"}}",
    html: '<html><body><p>Oi {{first_name|"cliente"}}</p></body></html>',
    text: 'Oi {{first_name|"cliente"}}',
    company_address: "Rua Isca, 10, Recife",
    recipients: Array.from({ length: n }, (_, i) => ({
      id: `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`,
      position: i,
      email: `isca.pessoa${i}@example.com`,
      first_name: i === 0 ? "<script>alert(1)</script>" : `Isca Nome ${i}`,
      name: "Isca Nome Completo",
      custom: {},
      unsubscribe_token: token(i + 1),
    })),
    ...extra,
  };
}

type Call = { fn: string; args: Record<string, unknown> };
type Sent = { key: string; body: string };

function world(handlers: Record<string, (args: Record<string, unknown>) => unknown>, resend: (n: number) => ResendResponse) {
  const calls: Call[] = [];
  const sent: Sent[] = [];
  const logs: Record<string, unknown>[] = [];
  let t = 1_000_000;
  const deps: Deps = {
    cronSecret: SECRET,
    frontUrl: FRONT,
    unsubscribeUrl: UNSUB,
    hasResendKey: true,
    rpc(fn, args) {
      calls.push({ fn, args });
      const h = handlers[fn];
      if (!h) return Promise.resolve({ data: null, error: { code: "PGRST202", message: `sem ${fn}` } } as RpcResult);
      try {
        return Promise.resolve({ data: h(args), error: null });
      } catch (err) {
        return Promise.resolve({ data: null, error: err });
      }
    },
    sendBatch(key, body) {
      sent.push({ key, body });
      return Promise.resolve(resend(sent.length));
    },
    log: (_level, entry) => logs.push(entry),
    now: () => t,
    sleep: (ms) => {
      t += ms;
      return Promise.resolve();
    },
  };
  return { deps, calls, sent, logs, advance: (ms: number) => (t += ms) };
}

const cron = (body: BodyInit | null = "{}", headers: Record<string, string> = {}) =>
  new Request("http://local/functions/v1/mw-email-sender", {
    method: "POST",
    headers: { "x-mw-cron-secret": SECRET, "content-type": "application/json", ...headers },
    body,
  });

async function run(deps: Deps): Promise<{ status: number; body: Summary & { erro?: string } }> {
  const res = await createHandler(deps)(cron());
  return { status: res.status, body: await res.json() };
}

const ok = (n: number): ResendResponse => ({
  status: 200,
  body: { data: Array.from({ length: n }, (_, i) => ({ id: `re_isca_${i}` })) },
  retryAfter: null,
});
const fail = (status: number, name?: string): ResendResponse => ({
  status,
  body: name ? { statusCode: status, name, message: "isca.pessoa0@example.com Assunto isca re_isca" } : null,
  retryAfter: null,
});

function noLeak(...texts: string[]) {
  for (const text of texts) {
    for (const bait of BAITS) assertEquals(text.includes(bait), false, `vazou "${bait}" em ${text.slice(0, 120)}`);
    for (let i = 1; i <= 100; i++) assertEquals(text.includes(token(i)), false, "vazou token");
  }
}

// uma campanha com um lote de n: next devolve a campanha uma vez e depois []
function oneBatch(n: number, resend: (k: number) => ResendResponse, claim: () => unknown = () => payload(CAMP, 1, n)) {
  let rounds = 0;
  return world({
    email_sender_lease: () => true,
    email_sender_release: () => true,
    email_sender_next: () => (rounds++ === 0 ? [{ campaign_id: CAMP, action: "claim", workspace_name: WS }] : []),
    email_campaign_claim_batch: claim,
    email_campaign_batch_result: () => ({ applied: true, state: "x" }),
  }, resend);
}

Deno.test("lote de 100: um POST com a chave do lote, os ids na ordem das posições e o sha256 do corpo enviado", async () => {
  const w = oneBatch(100, () => ok(100));
  const { status, body } = await run(w.deps);
  assertEquals([status, body.lotes, body.enviados, body.chamadas_resend, body.ocupado], [200, 1, 100, 1, false]);
  assertEquals(w.sent.length, 1);
  assertEquals(w.sent[0].key, `mw-camp-${CAMP}-1`);
  const emails = JSON.parse(w.sent[0].body);
  assertEquals(emails.length, 100);
  const result = w.calls.find((c) => c.fn === "email_campaign_batch_result")!.args;
  assertEquals(result, {
    p_campaign_id: CAMP,
    p_batch_no: 1,
    p_idempotency_key: `mw-camp-${CAMP}-1`,
    p_payload_sha256: await sha256Hex(w.sent[0].body),
    p_outcome: "sent",
    p_resend_ids: Array.from({ length: 100 }, (_, i) => `re_isca_${i}`),
    p_error_code: null,
  });
  // lease pego com o requestId e solto no fim, uma vez
  const lease = w.calls.filter((c) => c.fn === "email_sender_lease");
  const release = w.calls.filter((c) => c.fn === "email_sender_release");
  assertEquals([lease[0].args.p_seconds, release.length, release[0].args.p_owner], [60, 1, body.requestId]);
  assertEquals(lease[0].args.p_owner, body.requestId);
  noLeak(JSON.stringify(w.logs), JSON.stringify(body));
});

Deno.test("todo e-mail: remetente, para, rodapé (motivo, endereço e link), cabeçalhos List-Unsubscribe e reply_to", async () => {
  const w = oneBatch(3, () => ok(3));
  await run(w.deps);
  const emails = JSON.parse(w.sent[0].body);
  for (const [i, e] of emails.entries()) {
    const t = token(i + 1);
    const page = `${FRONT}/descadastro?t=${t}`;
    assertEquals(e.from, '"Loja Isca" <ofertas@news.loja.com.br>');
    assertEquals(e.to, [`isca.pessoa${i}@example.com`]);
    assertEquals(e.reply_to, "atendimento@loja.com.br");
    assertEquals(e.headers, { "List-Unsubscribe": `<${UNSUB}?t=${t}>`, "List-Unsubscribe-Post": "List-Unsubscribe=One-Click" });
    // rodapé no HTML antes do </body>, com o nome do workspace escapado, o endereço e o link "Descadastrar"
    assert(e.html.includes("comunicações de Loja &lt;Isca&gt; &amp; Cia."), "motivo escapado");
    assert(e.html.includes("<p style=\"margin:0 0 8px\">Rua Isca, 10, Recife</p>"), "endereço");
    assert(e.html.includes(`<a href="${page}" style="color:#666666;text-decoration:underline">Descadastrar</a>`), "link");
    assert(e.html.indexOf("Descadastrar") < e.html.indexOf("</body>"), "antes do </body>");
    assertEquals(e.text.endsWith(`\n\n---\n${FOOTER_REASON(WS)}\nRua Isca, 10, Recife\nDescadastrar: ${page}\n`), true);
  }
});

Deno.test("rodapé personalizado (B5.4h): a frase congelada no HTML escapada e no texto; sem frase, o padrão com o nome congelado", async () => {
  const reason = 'Motivo Isca: você comprou na <Loja> & "Cia".';
  const w = oneBatch(2, () => ok(2), () => payload(CAMP, 1, 2, { footer_reason: reason, workspace_name: "Nome Congelado" }));
  await run(w.deps);
  for (const e of JSON.parse(w.sent[0].body)) {
    assert(e.html.includes('<p style="margin:0 0 8px">Motivo Isca: você comprou na &lt;Loja&gt; &amp; &quot;Cia&quot;.</p>'),
      "frase escapada");
    assertEquals([e.html.includes("<Loja>"), e.html.includes("comunicações de")], [false, false]);
    assert(e.text.includes(`\n\n---\n${reason}\nRua Isca, 10, Recife\nDescadastrar: ${FRONT}/descadastro?t=`), "frase no texto");
  }
  noLeak(JSON.stringify(w.logs));
  const frozen = oneBatch(1, () => ok(1), () => payload(CAMP, 1, 1, { footer_reason: null, workspace_name: "Nome <Congelado>" }));
  await run(frozen.deps);
  const [f] = JSON.parse(frozen.sent[0].body);
  assert(f.html.includes("comunicações de Nome &lt;Congelado&gt;.") && !f.html.includes(WS), "padrão com o nome congelado");
  assert(f.text.includes(`\n---\n${FOOTER_REASON("Nome <Congelado>")}\n`), "texto com o nome congelado");
});

Deno.test("lote montado antes da B5.4h: payload sem os campos novos e com os dois null dá o corpo byte a byte igual (nome atual)", async () => {
  const bodies: string[] = [];
  for (const extra of [{}, { footer_reason: null, workspace_name: null }]) {
    const w = oneBatch(3, () => ok(3), () => payload(CAMP, 4, 3, extra));
    await run(w.deps);
    bodies.push(w.sent[0].body);
  }
  assertEquals(bodies[0], bodies[1]);
  assert(JSON.parse(bodies[0])[0].text.includes(`\n---\n${FOOTER_REASON(WS)}\n`), "padrão com o nome atual");
});

Deno.test("variáveis: no HTML o valor vai escapado; no texto e no assunto, cru; pré-cabeçalho oculto depois do <body>", async () => {
  const w = oneBatch(2, () => ok(2));
  await run(w.deps);
  const [first, second] = JSON.parse(w.sent[0].body);
  assert(first.html.includes("<p>Oi &lt;script&gt;alert(1)&lt;/script&gt;</p>"), first.html);
  assertEquals(first.html.includes("<script>"), false);
  assertEquals(first.text.startsWith("Oi <script>alert(1)</script>"), true);
  assertEquals(first.subject, "Assunto isca <script>alert(1)</script>");
  assert(first.html.startsWith('<html><body><div style="display:none;max-height:0;overflow:hidden;mso-hide:all" ' +
    'aria-hidden="true">Pré &lt;script&gt;alert(1)&lt;/script&gt;</div><p>'), first.html.slice(0, 200));
  assertEquals(second.subject, "Assunto isca Isca Nome 1");
});

Deno.test("repetição (retry): a mesma chave e o mesmo corpo, byte a byte, e o mesmo sha256", async () => {
  const bodies: string[] = [];
  const shas: unknown[] = [];
  for (const status of ["claimed", "retry"]) {
    const w = oneBatch(100, () => fail(503), () => payload(CAMP, 7, 100, { status }));
    await run(w.deps);
    bodies.push(w.sent[0].body);
    assertEquals(w.sent[0].key, `mw-camp-${CAMP}-7`);
    shas.push(w.calls.find((c) => c.fn === "email_campaign_batch_result")!.args.p_payload_sha256);
  }
  assertEquals([bodies[0] === bodies[1], shas[0] === shas[1]], [true, true]);
});

Deno.test("respostas do Resend: 429, 409 (concorrente e corpo diferente), 5xx, rede, 2xx fora da forma, 403 e 4xx", async () => {
  const cases: [ResendResponse, string, string][] = [
    [fail(429, "rate_limit_exceeded"), "rate_limited", "rate_limit_exceeded"],
    [fail(409, "concurrent_idempotent_requests"), "transient", "concurrent_idempotent_requests"],
    [fail(409, "invalid_idempotent_request"), "transient", "invalid_idempotent_request"],
    [fail(503), "transient", "http_503"],
    [{ status: null, body: null, retryAfter: null }, "transient", "rede"],
    [{ status: 200, body: { data: [{ id: "re_1" }] }, retryAfter: null }, "transient", "resposta_invalida"],
    // B30: o 403 validation_error é do domínio de teste do Resend, não de um endereço: o lote todo falha
    [fail(403, "validation_error"), "failed", "validation_error"],
    [fail(422, "invalid_parameter"), "failed", "invalid_parameter"],
    [fail(400, "nome-inventado"), "failed", "desconhecido"],
  ];
  for (const [res, outcome, code] of cases) {
    const w = oneBatch(2, () => res);
    const { body } = await run(w.deps);
    const args = w.calls.find((c) => c.fn === "email_campaign_batch_result")!.args;
    assertEquals([args.p_outcome, args.p_error_code, args.p_resend_ids], [outcome, code, null], code);
    assertEquals(body.rate_limited + body.transientes + body.falhas, 1, code);
    noLeak(JSON.stringify(w.logs), JSON.stringify(body));
  }
});

Deno.test("429 para a execução: a 2ª campanha da rodada não é pega", async () => {
  const w = world({
    email_sender_lease: () => true,
    email_sender_release: () => true,
    email_sender_next: () => [
      { campaign_id: CAMP, action: "claim", workspace_name: WS },
      { campaign_id: CAMP2, action: "claim", workspace_name: WS },
    ],
    email_campaign_claim_batch: (a) => payload(String(a.p_campaign_id), 1, 2),
    email_campaign_batch_result: () => ({ applied: true }),
  }, () => fail(429, "rate_limit_exceeded"));
  const { body } = await run(w.deps);
  assertEquals([body.rate_limited, w.sent.length], [1, 1]);
  assertEquals(w.calls.filter((c) => c.fn === "email_campaign_claim_batch").map((c) => c.args.p_campaign_id), [CAMP]);
});

Deno.test("chave do Resend recusada (401): nada gravado no lote (não queima) e a execução para", async () => {
  for (const res of [fail(401, "missing_api_key"), fail(403, "restricted_api_key"), fail(401)]) {
    const w = oneBatch(2, () => res);
    const { body } = await run(w.deps);
    assertEquals(w.calls.some((c) => c.fn === "email_campaign_batch_result"), false);
    assertEquals([body.erros, body.lotes, body.falhas], [1, 0, 0]);
    noLeak(JSON.stringify(w.logs));
  }
});

Deno.test("gate closed e gate test recusado: nenhuma chamada ao Resend", async () => {
  for (const status of ["gate_closed", "gate_test_refused"]) {
    const w = oneBatch(2, () => ok(2), () => ({ status }));
    const { body } = await run(w.deps);
    assertEquals([w.sent.length, body.chamadas_resend, body.gate_closed + body.gate_test_recusado], [0, 0, 1]);
    assertEquals(w.calls.some((c) => c.fn === "email_campaign_batch_result"), false);
  }
});

Deno.test("start e finish: agendada vencida começa; fila vazia fecha a campanha", async () => {
  let rounds = 0;
  const w = world({
    email_sender_lease: () => true,
    email_sender_release: () => true,
    email_sender_next: () =>
      rounds++ === 0
        ? [{ campaign_id: CAMP, action: "start", workspace_name: WS }, { campaign_id: CAMP2, action: "claim", workspace_name: WS }]
        : [],
    email_campaign_start: () => ({ started: true, status: "sending", queued: 3 }),
    email_campaign_claim_batch: () => ({ status: "empty" }),
    email_campaign_finish: () => ({ status: "done", finished: true, sent: 3 }),
  }, () => ok(1));
  const { body } = await run(w.deps);
  assertEquals([body.iniciadas, body.fechadas, w.sent.length], [1, 1, 0]);
  assertEquals(w.calls.filter((c) => c.fn !== "email_sender_lease").map((c) => c.fn), [
    "email_sender_next", "email_campaign_start", "email_campaign_claim_batch", "email_campaign_finish",
    "email_sender_next", "email_sender_release",
  ]);
});

Deno.test("lease: ocupado não faz nada; perdido no meio para; 2 execuções juntas, só uma trabalha", async () => {
  const busy = world({ email_sender_lease: () => false }, () => ok(1));
  const r1 = await run(busy.deps);
  assertEquals([r1.status, r1.body.ocupado, busy.calls.map((c) => c.fn)], [200, true, ["email_sender_lease"]]);

  let leases = 0;
  const lost = world({
    email_sender_lease: () => ++leases === 1,
    email_sender_release: () => false,
    email_sender_next: () => [{ campaign_id: CAMP, action: "claim", workspace_name: WS }],
    email_campaign_claim_batch: () => ({ status: "skipped_only" }),
  }, () => ok(1));
  await run(lost.deps);
  assertEquals(lost.calls.filter((c) => c.fn === "email_sender_next").length, 1);

  // lease de um dono só, como o banco: a 2ª execução que chega com o lease tomado fica ocupada
  let owner: unknown = null;
  let next = 0;
  const shared = world({
    email_sender_lease: (a) => (owner === null || owner === a.p_owner ? ((owner = a.p_owner), true) : false),
    email_sender_release: (a) => (owner === a.p_owner ? ((owner = null), true) : false),
    email_sender_next: () => (next++ === 0 ? [{ campaign_id: CAMP, action: "claim", workspace_name: WS }] : []),
    email_campaign_claim_batch: () => payload(CAMP, 1, 2),
    email_campaign_batch_result: () => ({ applied: true }),
  }, () => ok(2));
  const [a, b] = await Promise.all([run(shared.deps), run(shared.deps)]);
  assertEquals([a.body.ocupado, b.body.ocupado].sort(), [false, true]);
  assertEquals([shared.sent.length, owner], [1, null]);
});

Deno.test("lote fora do formato: não envia, registra o código e segue para a próxima campanha", async () => {
  let rounds = 0;
  const w = world({
    email_sender_lease: () => true,
    email_sender_release: () => true,
    email_sender_next: () =>
      rounds++ === 0
        ? [{ campaign_id: CAMP, action: "claim", workspace_name: WS }, { campaign_id: CAMP2, action: "claim", workspace_name: WS }]
        : [],
    email_campaign_claim_batch: (a) =>
      a.p_campaign_id === CAMP ? payload(CAMP, 1, 2, { idempotency_key: "outra-chave" }) : payload(CAMP2, 1, 2),
    email_campaign_batch_result: () => ({ applied: true }),
  }, () => ok(2));
  const { body } = await run(w.deps);
  assertEquals([body.erros, body.lotes, w.sent.length, w.sent[0].key], [1, 1, 1, `mw-camp-${CAMP2}-1`]);
  const err = w.logs.find((l) => l.msg === "mw-email-sender: campanha")!;
  assertEquals([err.campaign_id, err.codigo], [CAMP, "Error"]);
  // outras recusas do contrato: posição fora de ordem, token curto, e-mail com vírgula, html ausente
  for (const bad of [
    { recipients: [{ ...payload(CAMP, 1, 1).recipients[0], position: 1 }] },
    { recipients: [{ ...payload(CAMP, 1, 1).recipients[0], unsubscribe_token: "abc" }] },
    { recipients: [{ ...payload(CAMP, 1, 1).recipients[0], email: "a@b.com,c@d.com" }] },
    { html: null },
    { campaign_id: CAMP2 },
    // B5.4h: frase curta, longa ou fora do tipo; nome vazio ou fora do tipo
    { footer_reason: "curta" },
    { footer_reason: "x".repeat(301) },
    { footer_reason: 42 },
    { workspace_name: "" },
    { workspace_name: 7 },
  ]) {
    const x = oneBatch(1, () => ok(1), () => payload(CAMP, 1, 1, bad));
    const r = await run(x.deps);
    assertEquals([r.body.erros, x.sent.length], [1, 0], JSON.stringify(bad).slice(0, 60));
  }
});

Deno.test("lote grande demais para a memória: failed (lote_grande) sem chamar o Resend", async () => {
  const w = oneBatch(2, () => ok(2));
  w.deps.config = { maxBatchBytes: 1_000 };
  const { body } = await run(w.deps);
  const args = w.calls.find((c) => c.fn === "email_campaign_batch_result")!.args;
  assertEquals([w.sent.length, args.p_outcome, args.p_error_code, body.falhas], [0, "failed", "lote_grande", 1]);
});

Deno.test("progresso sem fim (skipped_only): para no limite de rodadas", async () => {
  const w = world({
    email_sender_lease: () => true,
    email_sender_release: () => true,
    email_sender_next: () => [{ campaign_id: CAMP, action: "claim", workspace_name: WS }],
    email_campaign_claim_batch: () => ({ status: "skipped_only" }),
  }, () => ok(1));
  w.deps.config = { maxRounds: 5 };
  await run(w.deps);
  assertEquals(w.calls.filter((c) => c.fn === "email_sender_next").length, 5);
});

Deno.test("orçamento: sem 12 s sobrando, não começa outra campanha", async () => {
  const w = world({
    email_sender_lease: () => true,
    email_sender_release: () => true,
    email_sender_next: () => [{ campaign_id: CAMP, action: "claim", workspace_name: WS }],
    email_campaign_claim_batch: () => {
      w.advance(20_000);
      return { status: "skipped_only" };
    },
  }, () => ok(1));
  await run(w.deps);
  // 45 s: 1ª (sobram 45), 2ª (25), 3ª não (5 < 12)
  assertEquals(w.calls.filter((c) => c.fn === "email_campaign_claim_batch").length, 2);
});

Deno.test("entrada: 405, 401 sem segredo ou errado, 413, 408 no prazo absoluto, config ausente; nada chama o banco", async () => {
  const w = oneBatch(1, () => ok(1));
  const h = createHandler(w.deps);
  assertEquals((await h(new Request("http://local/x", { method: "GET" }))).status, 405);
  assertEquals((await h(cron("{}", { "x-mw-cron-secret": "" }))).status, 401);
  assertEquals((await h(cron("{}", { "x-mw-cron-secret": "errado" }))).status, 401);
  const big = await h(cron(new Uint8Array(1_048_577)));
  assertEquals([big.status, await big.json()], [413, { error: "A requisição passa de 1 MB." }]);
  // corpo parado: a entrada vê t; a leitura começa com 50 ms de prazo
  let first = true;
  const slowDeps: Deps = { ...w.deps, now: () => (first ? ((first = false), 0) : BODY_DEADLINE_MS - 50) };
  const stalled = new ReadableStream<Uint8Array>({ pull: () => new Promise<void>(() => {}) });
  const slow = await createHandler(slowDeps)(cron(stalled));
  assertEquals([slow.status, await slow.json()], [408, { error: "A requisição demorou demais." }]);
  for (const bad of [
    { frontUrl: "" },
    { frontUrl: "http://wolflowv1.lovable.app" },
    { frontUrl: `${FRONT}/` },
    { frontUrl: `${FRONT}/x` },
    { unsubscribeUrl: "https://x.supabase.co/functions/v1/outra" },
    { unsubscribeUrl: `${UNSUB}?t=1` },
    { hasResendKey: false },
  ]) {
    const res = await createHandler({ ...w.deps, ...bad })(cron());
    assertEquals([res.status, (await res.json()).erro], [500, "config"], JSON.stringify(bad));
  }
  assertEquals([w.calls.length, w.sent.length], [0, 0]);
  noLeak(JSON.stringify(w.logs));
});

Deno.test("ritmo: no máximo uma chamada ao Resend a cada 250 ms (4 por segundo)", async () => {
  let t = 0;
  const at: number[] = [];
  const send = paced(() => {
    at.push(t);
    return Promise.resolve(ok(1));
  }, () => t, (ms) => {
    t += ms;
    return Promise.resolve();
  }, 250);
  for (let i = 0; i < 4; i++) await send("k", "b");
  assertEquals(at, [0, 250, 500, 750]);
});

Deno.test("classify: o código vem só de lista permitida ou de literal, nunca do texto do Resend", () => {
  const leak = { statusCode: 422, name: "isca.pessoa0@example.com", message: "re_isca" };
  assertEquals(classify({ status: 422, body: leak, retryAfter: null }, 1), { outcome: "failed", code: "desconhecido" });
  assertEquals(classify({ status: 418, body: null, retryAfter: null }, 1), { outcome: "failed", code: "http_418" });
  assertEquals(classify({ status: 302, body: null, retryAfter: null }, 1), { outcome: "transient", code: "http_302" });
});

Deno.test("variáveis vêm do payload do claim (congeladas na 1ª montagem): o corpo usa exatamente as do payload", async () => {
  const frozen = (n: number) => {
    const p = payload(CAMP, 1, n, { html: '<html><body><p>{{first_name}} {{custom.plano}}</p></body></html>' });
    p.recipients[0].first_name = "Ana";
    (p.recipients[0] as Record<string, unknown>).custom = { plano: { type: "text", value: "ouro" } };
    return p;
  };
  const a = oneBatch(1, () => fail(503), () => frozen(1));
  const b = oneBatch(1, () => ok(1), () => ({ ...frozen(1), status: "retry", attempts: 1 }));
  await run(a.deps);
  await run(b.deps);
  const [first] = JSON.parse(a.sent[0].body);
  assert(first.html.includes("<p>Ana ouro</p>"), first.html.slice(0, 200));
  // a repetição com as mesmas variáveis congeladas manda o mesmo corpo e o mesmo sha256
  assertEquals(a.sent[0].body, b.sent[0].body);
  const sha = (w: typeof a) => w.calls.find((c) => c.fn === "email_campaign_batch_result")!.args.p_payload_sha256;
  assertEquals(sha(a), sha(b));
});

Deno.test("e-mail sozinho acima do teto: só o lote dele vira failed (lote_grande), sem Resend; o lote seguinte sai", async () => {
  let claims = 0;
  let rounds = 0;
  const big = payload(CAMP, 2, 1);
  (big.recipients[0] as Record<string, unknown>).custom = { big: { type: "text", value: "x".repeat(30_000) } };
  const w = world({
    email_sender_lease: () => true,
    email_sender_release: () => true,
    email_sender_next: () => (rounds++ < 2 ? [{ campaign_id: CAMP, action: "claim", workspace_name: WS }] : []),
    email_campaign_claim_batch: () => (++claims === 1 ? big : payload(CAMP, 3, 2)),
    email_campaign_batch_result: () => ({ applied: true }),
  }, () => ok(2));
  w.deps.config = { maxBatchBytes: 20_000 };
  const { body } = await run(w.deps);
  const results = w.calls.filter((c) => c.fn === "email_campaign_batch_result").map((c) => [c.args.p_batch_no, c.args.p_outcome, c.args.p_error_code]);
  assertEquals(results, [[2, "failed", "lote_grande"], [3, "sent", null]]);
  assertEquals([w.sent.length, w.sent[0].key, body.falhas, body.lotes], [1, `mw-camp-${CAMP}-3`, 1, 1]);
  noLeak(JSON.stringify(w.logs));
});

// B30: lote recusado com validation_error (400 ou 422)
const rejected = (status: number, message: string): ResendResponse => ({
  status,
  body: { statusCode: status, name: "validation_error", message },
  retryAfter: null,
});
function rejectedBatch(n: number, res: ResendResponse) {
  let rounds = 0;
  return world({
    email_sender_lease: () => true,
    email_sender_release: () => true,
    email_sender_next: () => (rounds++ === 0 ? [{ campaign_id: CAMP, action: "claim", workspace_name: WS }] : []),
    email_campaign_claim_batch: () => payload(CAMP, 1, n),
    email_campaign_batch_result: () => ({ applied: true }),
    email_campaign_batch_rejected: () => ({ applied: true, state: "split", failed: 0, requeued: n }),
  }, () => res);
}

Deno.test("B30: validation_error sem endereço apontado: a recusa vai para o banco sem posições, com a chave e o sha256 do corpo; nenhum resultado de lote", async () => {
  for (const status of [400, 422]) {
    const w = rejectedBatch(3, rejected(status, "Invalid `to` field. The email address needs to follow the `email@example.com` format."));
    const { status: st, body } = await run(w.deps);
    const call = w.calls.find((c) => c.fn === "email_campaign_batch_rejected")!;
    assertEquals(call.args, {
      p_campaign_id: CAMP,
      p_batch_no: 1,
      p_idempotency_key: `mw-camp-${CAMP}-1`,
      p_payload_sha256: await sha256Hex(w.sent[0].body),
      p_positions: [],
    });
    assertEquals(w.calls.some((c) => c.fn === "email_campaign_batch_result"), false);
    assertEquals([st, body.recusados, body.falhas, body.lotes, body.erros], [200, 1, 0, 0, 0]);
    const log = w.logs.find((l) => l.resultado === "rejected")!;
    assertEquals([log.codigo, log.apontados, log.estado], ["validation_error", 0, "split"]);
    assertEquals(log.resend_mensagem, "Invalid `to` field. The email address needs to follow the `<e-mail>` format.");
    noLeak(JSON.stringify(w.logs), JSON.stringify(body));
  }
});

Deno.test("B30: validation_error que aponta o endereço: só a posição dele (nem a do e-mail que só começa igual); o e-mail sai do log", async () => {
  const w = rejectedBatch(12, rejected(422, "Invalid `to` field: `ISCA.PESSOA1@example.com`. Use a real address."));
  const { body } = await run(w.deps);
  assertEquals(w.calls.find((c) => c.fn === "email_campaign_batch_rejected")!.args.p_positions, [1]);
  const log = w.logs.find((l) => l.resultado === "rejected")!;
  assertEquals([log.apontados, log.resend_mensagem], [1, "Invalid `to` field: `<e-mail>`. Use a real address."]);
  assertEquals(body.recusados, 1);
  noLeak(JSON.stringify(w.logs), JSON.stringify(body));
});

Deno.test("B30: pointed acha o e-mail inteiro (aspas, crase, ponto final, maiúsculas) e não o pedaço; redactEmails tira todo e-mail e corta em 300", () => {
  const rs = ["a@x.com", "ba@x.com", "a@x.com.br", "c@y.org"].map((email, position) => ({ position, email }));
  assertEquals(pointed("bad: 'A@X.COM'.", rs), [0]);
  assertEquals(pointed("`ba@x.com` and a@x.com.br", rs), [1, 2]);
  assertEquals(pointed("c@y.org.", rs), [3]);
  assertEquals(pointed("xc@y.org c@y.organic", rs), []);
  assertEquals(pointed("", rs), []);
  assertEquals(redactEmails("to: <a@x.com>, \"b.c+d@sub.y.org\"  e\tf"), "to: <<e-mail>>, \"<e-mail>\" e f");
  assertEquals(redactEmails("x".repeat(400)).length, 300);
});

Deno.test("B30: classify: 400 e 422 validation_error = rejected; 403 validation_error e 422 de outro nome = failed", () => {
  assertEquals(classify(rejected(422, "x"), 1), { outcome: "rejected", code: "validation_error" });
  assertEquals(classify(rejected(400, "x"), 1), { outcome: "rejected", code: "validation_error" });
  assertEquals(classify(rejected(403, "x"), 1), { outcome: "failed", code: "validation_error" });
  assertEquals(classify(fail(422, "invalid_parameter"), 1), { outcome: "failed", code: "invalid_parameter" });
});

Deno.test("auditoria 15/11: a mensagem que cita o reply_to ou o remetente não aponta o destinatário com esse e-mail", async () => {
  const p = payload(CAMP, 1, 3);
  (p.recipients[1] as Record<string, unknown>).email = "Atendimento@Loja.com.br";
  (p.recipients[2] as Record<string, unknown>).email = "ofertas@news.loja.com.br";
  let rounds = 0;
  const w = world({
    email_sender_lease: () => true,
    email_sender_release: () => true,
    email_sender_next: () => (rounds++ === 0 ? [{ campaign_id: CAMP, action: "claim", workspace_name: WS }] : []),
    email_campaign_claim_batch: () => p,
    email_campaign_batch_rejected: () => ({ applied: true, state: "split", failed: 1, requeued: 2 }),
  }, () => rejected(422, "Invalid `reply_to`: atendimento@loja.com.br; invalid `from`: ofertas@news.loja.com.br; invalid `to`: isca.pessoa0@example.com"));
  await run(w.deps);
  assertEquals(w.calls.find((c) => c.fn === "email_campaign_batch_rejected")!.args.p_positions, [0]);
});

Deno.test("auditoria 15/11: pointed ignora o destinatário com o e-mail da campanha (sem caixa); null não conta", () => {
  const rs = ["a@x.com", "r@x.com", "f@x.com"].map((email, position) => ({ position, email }));
  const msg = "a@x.com r@x.com f@x.com";
  assertEquals(pointed(msg, rs), [0, 1, 2]);
  assertEquals(pointed(msg, rs, ["F@X.COM", "r@x.com"]), [0]);
  assertEquals(pointed(msg, rs, [null, "f@x.com"]), [0, 1]);
});
