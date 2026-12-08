// deno test --allow-env=MW_ALLOWED_ORIGINS supabase/functions/mw-email-send-test/
import { assert, assertEquals } from "jsr:@std/assert@1";
import { BODY_DEADLINE_MS } from "../_shared/http.ts";
import type { ResendResponse } from "../mw-email-domain/resend.ts";
import { createHandler, type Deps, MSG, type RpcResult } from "./handler.ts";

const USER = "aaaaaaaa-0000-4000-8000-000000000001";
const M2 = "bbbbbbbb-0000-4000-8000-000000000002";
const CAMP = "cccccccc-0000-4000-8000-000000000003";
const TEST = "dddddddd-0000-4000-8000-000000000004";
const FRONT = "https://wolflowv1.lovable.app";
const UNSUB = "https://SEU_PROJECT_REF.supabase.co/functions/v1/mw-email-unsubscribe";
const BASE = "http://local/functions/v1/mw-email-send-test";
// iscas: nenhuma pode aparecer no log nem na resposta de erro
const BAITS = ["isca.membro", "Isca Loja", "Assunto isca", "Rua Isca", "re_isca", "/descadastro", "?t=", "Motivo Isca"];

function prepared(n = 2, extra: Record<string, unknown> = {}) {
  return {
    test_id: TEST,
    idempotency_key: `mw-test-${TEST}`,
    campaign_id: CAMP,
    workspace_name: "Loja <Isca>",
    from: { name: "Isca Loja", local: "contato", domain: "news.loja.com.br" },
    reply_to: null,
    subject: '[Teste] Assunto isca {{first_name|"cliente"}}',
    preheader: null,
    html: '<html><body><p>Oi {{first_name|"cliente"}} ({{email}})</p></body></html>',
    text: 'Oi {{first_name|"cliente"}}',
    company_address: "Rua Isca, 10",
    recipients: [USER, M2].slice(0, n).map((id, i) => ({ user_id: id, email: `isca.membro${i}@wolfgestao.com` })),
    ...extra,
  };
}

function world(
  opts: {
    prepare?: () => RpcResult;
    prepareTpl?: () => RpcResult;
    prepareTo?: () => RpcResult;
    resend?: () => ResendResponse;
    result?: () => RpcResult;
  } = {},
) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const sent: { key: string; body: string }[] = [];
  const logs: Record<string, unknown>[] = [];
  const deps: Deps = {
    userId: (jwt) => Promise.resolve(jwt === "jwt-ok" ? USER : null),
    rpc(fn, args) {
      calls.push({ fn, args });
      if (fn === "email_campaign_test_prepare") return Promise.resolve(opts.prepare?.() ?? { data: prepared(), error: null });
      if (fn === "email_test_template_prepare") {
        return Promise.resolve(opts.prepareTpl?.() ?? { data: preparedTpl(), error: null });
      }
      if (fn === "email_test_prepare_to") return Promise.resolve(opts.prepareTo?.() ?? { data: preparedTo(), error: null });
      return Promise.resolve(opts.result?.() ?? { data: { applied: true }, error: null });
    },
    sendBatch(key, body) {
      sent.push({ key, body });
      return Promise.resolve(opts.resend?.() ?? {
        status: 200,
        body: { data: JSON.parse(body).map((_: unknown, i: number) => ({ id: `re_isca_${i}` })) },
        retryAfter: null,
      });
    },
    frontUrl: FRONT,
    unsubscribeUrl: UNSUB,
    hasResendKey: true,
    log: (entry) => logs.push(entry),
  };
  return { deps, calls, sent, logs };
}

const post = (body: BodyInit | null, headers: Record<string, string> = { authorization: "Bearer jwt-ok" }) =>
  new Request(BASE, { method: "POST", headers: { "content-type": "application/json", ...headers }, body });
const valid = (extra: Record<string, unknown> = {}) => JSON.stringify({ campaign_id: CAMP, member_ids: [USER, M2], ...extra });

function noLeak(...texts: string[]) {
  for (const t of texts) for (const b of BAITS) assertEquals(t.includes(b), false, `vazou "${b}": ${t.slice(0, 120)}`);
}

Deno.test("envio: o usuário vem do JWT (não do corpo); 1 POST com a chave mw-test-<id>; resultado sent; 200 com a contagem", async () => {
  const w = world();
  const res = await createHandler(w.deps)(post(valid({ user_id: M2 })));
  assertEquals([res.status, await res.json()], [200, { enviados: 2 }]);
  assertEquals(w.calls[0], {
    fn: "email_campaign_test_prepare",
    args: { p_user_id: USER, p_campaign_id: CAMP, p_member_ids: [USER, M2] },
  });
  assertEquals(w.calls[1], { fn: "email_campaign_test_result", args: { p_test_id: TEST, p_outcome: "sent", p_error_code: null } });
  assertEquals([w.sent.length, w.sent[0].key], [1, `mw-test-${TEST}`]);
  noLeak(JSON.stringify(w.logs));
});

Deno.test("e-mail de teste: assunto [Teste], {{email}} do membro, outras variáveis com o padrão, rodapé e token que não é do banco", async () => {
  const w = world();
  await createHandler(w.deps)(post(valid()));
  const emails = JSON.parse(w.sent[0].body);
  const tokens = new Set<string>();
  for (const [i, e] of emails.entries()) {
    assertEquals(e.to, [`isca.membro${i}@wolfgestao.com`]);
    assertEquals(e.subject, "[Teste] Assunto isca cliente");
    assert(e.html.includes(`<p>Oi cliente (isca.membro${i}@wolfgestao.com)</p>`), e.html.slice(0, 200));
    assert(e.html.includes("comunicações de Loja &lt;Isca&gt;.") && e.html.includes("Rua Isca, 10"), "rodapé");
    const t = /descadastro\?t=([0-9a-f]{64})"/.exec(e.html)?.[1];
    assert(t, "token no link do rodapé");
    assertEquals(e.headers, { "List-Unsubscribe": `<${UNSUB}?t=${t}>`, "List-Unsubscribe-Post": "List-Unsubscribe=One-Click" });
    tokens.add(t!);
  }
  assertEquals(tokens.size, 2);
  // o token não foi ao banco: nenhuma chamada leva o token
  for (const t of tokens) assertEquals(JSON.stringify(w.calls).includes(t), false);
});

Deno.test("rodapé do teste (B5.4h): a frase que o prepare devolve, escapada no HTML e crua no texto; null ou ausente, o padrão", async () => {
  const reason = "Motivo Isca do <teste> & cia.";
  const w = world({ prepare: () => ({ data: prepared(2, { footer_reason: reason }), error: null }) });
  const res = await createHandler(w.deps)(post(valid()));
  assertEquals(res.status, 200);
  for (const e of JSON.parse(w.sent[0].body)) {
    assert(e.html.includes("Motivo Isca do &lt;teste&gt; &amp; cia.") && !e.html.includes("<teste>"), "frase escapada");
    assertEquals(e.html.includes("comunicações de"), false);
    assert(e.text.includes(`\n---\n${reason}\nRua Isca, 10\n`), "frase no texto");
  }
  noLeak(JSON.stringify(w.logs));
  for (const extra of [{ footer_reason: null }, {}]) {
    const d = world({ prepare: () => ({ data: prepared(2, extra), error: null }) });
    await createHandler(d.deps)(post(valid()));
    const [e] = JSON.parse(d.sent[0].body);
    assert(e.html.includes("comunicações de Loja &lt;Isca&gt;."), "padrão com o nome atual");
  }
});

Deno.test("recusas do banco: P0002 404, 42501 403, gate e os 22023 400, teto 429, com o texto da lista; nada vai ao Resend", async () => {
  const cases: [string, string, number][] = [
    ["P0002", "Campanha não encontrada.", 404],
    ["42501", "Só admin e editor podem criar e enviar campanhas.", 403],
    ["22023", "O envio de e-mails está desligado no momento.", 400],
    ["22023", "Escolha de 1 a 5 membros do workspace.", 400],
    ["22023", "Esta campanha não aceita mais envio de teste.", 400],
    ["22023", "Escolha um modelo salvo.", 400],
    ["22023", "Dados da campanha inválidos.", 400],
    ["22023", "Cadastre o endereço da empresa antes de enviar o teste.", 400],
    // B3e: membro descadastrado no workspace
    ["22023", "Este e-mail descadastrou e não recebe envios deste workspace.", 400],
    ["22023", "O domínio de envio precisa estar verificado.", 400],
    ["53400", "Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.", 429],
  ];
  for (const [code, message, status] of cases) {
    const w = world({ prepare: () => ({ data: null, error: { code, message } }) });
    const res = await createHandler(w.deps)(post(valid()));
    assertEquals([res.status, (await res.json()).error], [status, message], message);
    assertEquals([w.sent.length, w.calls.length], [0, 1]);
  }
  // texto fora da lista com código conhecido: o padrão do código, sem refletir a mensagem
  const w = world({ prepare: () => ({ data: null, error: { code: "22023", message: "isca.membro0@wolfgestao.com" } }) });
  const res = await createHandler(w.deps)(post(valid()));
  assertEquals([res.status, await res.json()], [400, { error: "Dados inválidos." }]);
});

Deno.test("erro desconhecido do banco: 500 genérico; o log só tem o código", async () => {
  const w = world({ prepare: () => ({ data: null, error: { code: "XX000", message: "falhou para isca.membro0@wolfgestao.com" } }) });
  const res = await createHandler(w.deps)(post(valid()));
  assertEquals([res.status, await res.json()], [500, { error: MSG.internal }]);
  assertEquals([w.logs.length, w.logs[0].codigo, w.sent.length], [1, "XX000", 0]);
  noLeak(JSON.stringify(w.logs));
});

Deno.test("Resend falhando (5xx, rede, 422, 401): 502, resultado failed com o código, sem retry", async () => {
  const cases: [ResendResponse, string][] = [
    [{ status: 503, body: null, retryAfter: null }, "http_503"],
    [{ status: null, body: null, retryAfter: null }, "rede"],
    [{ status: 422, body: { name: "validation_error", message: "Assunto isca" }, retryAfter: null }, "validation_error"],
    [{ status: 401, body: { name: "missing_api_key" }, retryAfter: null }, "missing_api_key"],
    [{ status: 200, body: { data: [{ id: "re_1" }] }, retryAfter: null }, "resposta_invalida"],
  ];
  for (const [r, code] of cases) {
    const w = world({ resend: () => r });
    const res = await createHandler(w.deps)(post(valid()));
    assertEquals([res.status, await res.json()], [502, { error: MSG.provider }], code);
    assertEquals(w.calls[1], { fn: "email_campaign_test_result", args: { p_test_id: TEST, p_outcome: "failed", p_error_code: code } });
    assertEquals(w.sent.length, 1);
    noLeak(JSON.stringify(w.logs));
  }
});

Deno.test("conteúdo do banco fora do formato: nada vai ao Resend, a reserva fica failed (payload_invalido), 500", async () => {
  for (const bad of [
    { idempotency_key: "mw-camp-x" },
    { subject: "Sem prefixo" },
    { recipients: [{ user_id: USER, email: "a@b.com,c@d.com" }, { user_id: M2, email: "x@y.com" }] },
    { recipients: [{ user_id: M2, email: "x@y.com" }, { user_id: USER, email: "z@y.com" }] },
    { recipients: [{ user_id: USER, email: "x@y.com" }] },
    { campaign_id: TEST },
    // B5.4h: frase curta ou fora do tipo
    { footer_reason: "curta" },
    { footer_reason: 5 },
  ]) {
    const w = world({ prepare: () => ({ data: prepared(2, bad), error: null }) });
    const res = await createHandler(w.deps)(post(valid()));
    assertEquals([res.status, w.sent.length], [500, 0], JSON.stringify(bad).slice(0, 60));
    assertEquals(w.calls[1], {
      fn: "email_campaign_test_result",
      args: { p_test_id: TEST, p_outcome: "failed", p_error_code: "payload_invalido" },
    });
  }
});

Deno.test("resultado não gravado depois do envio: a resposta segue 200 e o log tem o código", async () => {
  const w = world({ result: () => ({ data: null, error: { code: "57014", message: "isca" } }) });
  const res = await createHandler(w.deps)(post(valid()));
  assertEquals([res.status, w.logs.length, w.logs[0].codigo], [200, 1, "57014"]);
});

Deno.test("entrada: OPTIONS, 405, 401 (sem token, token inválido), 400 (corpo inválido), config ausente; nada chama o banco", async () => {
  const w = world();
  const h = createHandler(w.deps);
  const pre = await h(new Request(BASE, { method: "OPTIONS", headers: { origin: "http://localhost:8080" } }));
  assertEquals([pre.status, pre.headers.get("access-control-allow-origin")], [204, "http://localhost:8080"]);
  assertEquals((await h(new Request(BASE, { method: "GET" }))).status, 405);
  for (const headers of [{}, { authorization: "Bearer jwt-ruim" }, { authorization: "Bearer " }] as Record<string, string>[]) {
    const res = await h(post(valid(), headers));
    assertEquals([res.status, await res.json()], [401, { error: MSG.login }], JSON.stringify(headers));
  }
  for (const body of [
    "{",
    "[]",
    JSON.stringify({ member_ids: [USER] }),
    JSON.stringify({ campaign_id: "x", member_ids: [USER] }),
    JSON.stringify({ campaign_id: CAMP, member_ids: USER }),
    JSON.stringify({ campaign_id: CAMP, member_ids: [USER, "x"] }),
    JSON.stringify({ campaign_id: CAMP, member_ids: Array.from({ length: 51 }, () => USER) }),
  ]) {
    const res = await h(post(body));
    assertEquals([res.status, await res.json()], [400, { error: MSG.invalid }], body.slice(0, 40));
  }
  for (const bad of [{ frontUrl: "" }, { frontUrl: `${FRONT}/` }, { unsubscribeUrl: "https://x.co/functions/v1/outra" },
    { hasResendKey: false }]) {
    const res = await createHandler({ ...w.deps, ...bad })(post(valid()));
    assertEquals([res.status, await res.json()], [500, { error: MSG.internal }], JSON.stringify(bad));
  }
  assertEquals([w.calls.length, w.sent.length], [0, 0]);
});

Deno.test("corpo: 413 depois de ler até o fim; 408 no prazo absoluto desde a entrada (relógio injetado); nada chama o banco", async () => {
  const w = world();
  let read = 0;
  let i = 0;
  const big = new ReadableStream<Uint8Array>({
    pull(c) {
      if (i++ < 3) {
        read += 600_000;
        c.enqueue(new Uint8Array(600_000));
      } else c.close();
    },
  });
  const r413 = await createHandler(w.deps)(post(big));
  assertEquals([r413.status, await r413.json(), read], [413, { error: MSG.tooLarge }, 1_800_000]);
  const times = [0, BODY_DEADLINE_MS - 50];
  let cancelled = false;
  const stalled = new ReadableStream<Uint8Array>({
    pull: () => new Promise<void>(() => {}),
    cancel() {
      cancelled = true;
    },
  });
  const start = Date.now();
  const r408 = await createHandler({ ...w.deps, now: () => times.shift() ?? BODY_DEADLINE_MS })(post(stalled));
  assertEquals([r408.status, await r408.json(), cancelled], [408, { error: MSG.slow }, true]);
  assert(Date.now() - start < 1_000);
  assertEquals([w.calls.length, w.sent.length], [0, 0]);
});

// B3t: teste de modelo ({template_id}); iscas próprias: e-mail de login e nome do modelo
const TPL = "eeeeeeee-0000-4000-8000-000000000005";
const TPL_BAITS = ["isca.login", "Modelo Isca", "Loja Isca", "Rua Isca"];

function preparedTpl(extra: Record<string, unknown> = {}) {
  return {
    test_id: TEST,
    idempotency_key: `mw-test-${TEST}`,
    template_id: TPL,
    workspace_name: "Loja Isca",
    from: { name: "Loja Isca", local: "contato", domain: "news.loja.com.br" },
    reply_to: null,
    subject: "[Teste] Modelo Isca",
    preheader: null,
    html: '<html><body><p>Oi {{first_name}} {{name}} / {{first_name|"cliente"}} ({{email}}) {{custom.cidade}} ' +
      '{{custom.plano|"básico"}}</p><img alt="{{name}}" src="https://x.com/a.png"></body></html>',
    text: 'Oi {{first_name}} {{name|"Fulano"}} {{email}} {{custom.cidade}}',
    company_address: "Rua Isca, 10",
    footer_reason: null,
    recipients: [{ user_id: USER, email: "isca.login@wolfgestao.com" }],
    ...extra,
  };
}

const tpl = (extra: Record<string, unknown> = {}) => JSON.stringify({ template_id: TPL, ...extra });

function noLeakTpl(...texts: string[]) {
  for (const t of texts) for (const b of TPL_BAITS) assertEquals(t.includes(b), false, `vazou "${b}": ${t.slice(0, 120)}`);
}

Deno.test("modelo: {template_id} chama email_test_template_prepare com o usuário do JWT; 1 e-mail para o login; sent; 200", async () => {
  const w = world();
  const res = await createHandler(w.deps)(post(tpl({ user_id: M2 })));
  assertEquals([res.status, await res.json()], [200, { enviados: 1 }]);
  assertEquals(w.calls[0], { fn: "email_test_template_prepare", args: { p_user_id: USER, p_template_id: TPL } });
  assertEquals(w.calls[1], { fn: "email_campaign_test_result", args: { p_test_id: TEST, p_outcome: "sent", p_error_code: null } });
  const emails = JSON.parse(w.sent[0].body);
  assertEquals([w.sent.length, w.sent[0].key, emails.length], [1, `mw-test-${TEST}`, 1]);
  assertEquals(emails[0].to, ["isca.login@wolfgestao.com"]);
  assertEquals(emails[0].from, '"Loja Isca" <contato@news.loja.com.br>');
  assertEquals(emails[0].subject, "[Teste] Modelo Isca");
  assertEquals("reply_to" in emails[0], false);
  noLeakTpl(JSON.stringify(w.logs));
});

Deno.test("modelo: template_id junto de campaign_id ou member_ids, ou fora do formato, dá 400 sem chamar o banco", async () => {
  for (const body of [tpl({ campaign_id: CAMP }), tpl({ member_ids: [USER] }), JSON.stringify({ template_id: "x" }),
    JSON.stringify({ template_id: 1 })]) {
    const w = world();
    const res = await createHandler(w.deps)(post(body));
    assertEquals([res.status, await res.json()], [400, { error: MSG.invalid }], body);
    assertEquals([w.calls.length, w.sent.length], [0, 0]);
  }
});

Deno.test("modelo: variáveis: {{email}} é o login; sem texto padrão, Maria, Maria Silva e exemplo; com texto padrão, o padrão", async () => {
  const w = world();
  await createHandler(w.deps)(post(tpl()));
  const [e] = JSON.parse(w.sent[0].body);
  assert(e.html.includes("<p>Oi Maria Maria Silva / cliente (isca.login@wolfgestao.com) exemplo básico</p>"), e.html.slice(0, 300));
  assert(e.html.includes('alt="Maria Silva"'), "variável no alt");
  assert(e.text.startsWith("Oi Maria Fulano isca.login@wolfgestao.com exemplo\n"), e.text.slice(0, 120));
});

Deno.test("modelo: rodapé com o endereço e a frase padrão; token de descadastro aleatório que não vai ao banco", async () => {
  const w = world();
  await createHandler(w.deps)(post(tpl()));
  const [e] = JSON.parse(w.sent[0].body);
  assert(e.html.includes("comunicações de Loja Isca.") && e.html.includes("Rua Isca, 10"), "rodapé");
  const t = /descadastro\?t=([0-9a-f]{64})"/.exec(e.html)?.[1];
  assert(t, "token no link do rodapé");
  assertEquals(e.headers, { "List-Unsubscribe": `<${UNSUB}?t=${t}>`, "List-Unsubscribe-Post": "List-Unsubscribe=One-Click" });
  assertEquals(JSON.stringify(w.calls).includes(t!), false);
  const again = world();
  await createHandler(again.deps)(post(tpl()));
  assertEquals(JSON.parse(again.sent[0].body)[0].html.includes(t!), false);
});

Deno.test("modelo: erros do banco com o HTTP e o texto da lista; texto fora da lista vira o padrão; nada sai", async () => {
  const cases: [string, string, number, string][] = [
    ["P0002", "Modelo não encontrado.", 404, "Modelo não encontrado."],
    ["42501", "Só admin e editor podem editar modelos de e-mail.", 403, "Só admin e editor podem editar modelos de e-mail."],
    ["22023", "O envio de e-mails está desligado no momento.", 400, "O envio de e-mails está desligado no momento."],
    ["22023", "Cadastre o endereço da empresa antes de enviar o teste.", 400,
      "Cadastre o endereço da empresa antes de enviar o teste."],
    ["22023", "Este e-mail descadastrou e não recebe envios deste workspace.", 400,
      "Este e-mail descadastrou e não recebe envios deste workspace."],
    ["22023", "O domínio de envio precisa estar verificado.", 400, "O domínio de envio precisa estar verificado."],
    ["53400", "Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.", 429,
      "Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde."],
    ["P0002", "Modelo Isca isca.login@wolfgestao.com", 404, "Não encontrado."],
  ];
  for (const [code, message, status, text] of cases) {
    const w = world({ prepareTpl: () => ({ data: null, error: { code, message } }) });
    const res = await createHandler(w.deps)(post(tpl()));
    assertEquals([res.status, await res.json()], [status, { error: text }], message);
    assertEquals(w.sent.length, 0);
    noLeakTpl(JSON.stringify(w.logs));
  }
});

Deno.test("modelo: resposta do banco fora do formato vira failed e 500, sem envio", async () => {
  const OTHER = "ffffffff-0000-4000-8000-000000000006";
  const bad: Record<string, unknown>[] = [
    { template_id: OTHER },
    { subject: "Modelo Isca" },
    { recipients: [{ user_id: M2, email: "isca.login@wolfgestao.com" }] },
    { recipients: [{ user_id: USER, email: "isca.login@wolfgestao.com" }, { user_id: M2, email: "isca.outro@x.com" }] },
    { reply_to: "isca.login@wolfgestao.com" },
    { preheader: "pré" },
    { campaign_id: CAMP, template_id: undefined },
  ];
  for (const extra of bad) {
    const w = world({ prepareTpl: () => ({ data: preparedTpl(extra), error: null }) });
    const res = await createHandler(w.deps)(post(tpl()));
    assertEquals([res.status, await res.json()], [500, { error: MSG.internal }], JSON.stringify(extra));
    assertEquals(w.sent.length, 0);
    assertEquals(w.calls.at(-1), {
      fn: "email_campaign_test_result",
      args: { p_test_id: TEST, p_outcome: "failed", p_error_code: "payload_invalido" },
    });
    noLeakTpl(JSON.stringify(w.logs));
  }
});

Deno.test("modelo: falha do provedor vira failed com o código e 502; o log só com códigos", async () => {
  const w = world({ resend: () => ({ status: 422, body: { name: "validation_error", message: "Modelo Isca isca.login" }, retryAfter: null }) });
  const res = await createHandler(w.deps)(post(tpl()));
  assertEquals([res.status, await res.json()], [502, { error: MSG.provider }]);
  assertEquals(w.calls.at(-1)?.args.p_outcome, "failed");
  noLeakTpl(JSON.stringify(w.logs), JSON.stringify(w.calls));
});

// ---------- B36: teste para endereços digitados ----------
const TYPED = [" Ana.Isca@Cliente.com.br ", "bia.isca@cliente.com.br"];
function preparedTo(extra: Record<string, unknown> = {}) {
  return {
    ...preparedTpl(),
    campaign_id: null,
    recipients: [{ email: "ana.isca@cliente.com.br" }, { email: "bia.isca@cliente.com.br" }],
    skipped: [],
    ...extra,
  };
}
const typed = (extra: Record<string, unknown> = {}) => JSON.stringify({ template_id: TPL, emails: TYPED, ...extra });
const isca = (t: string) => assertEquals(/isca@cliente|Isca@Cliente/.test(t), false, `vazou o endereço: ${t.slice(0, 160)}`);

Deno.test("B36 modelo: {template_id, emails} chama email_test_prepare_to; 1 e-mail por endereço, com os exemplos; 200 com pulados", async () => {
  const w = world();
  const res = await createHandler(w.deps)(post(typed({ user_id: M2 })));
  assertEquals([res.status, await res.json()], [200, { enviados: 2, pulados: [] }]);
  assertEquals(w.calls[0], { fn: "email_test_prepare_to",
    args: { p_user_id: USER, p_template_id: TPL, p_campaign_id: null, p_emails: TYPED } });
  assertEquals(w.calls[1], { fn: "email_campaign_test_result", args: { p_test_id: TEST, p_outcome: "sent", p_error_code: null } });
  const emails = JSON.parse(w.sent[0].body);
  assertEquals(emails.map((e: { to: string[] }) => e.to), [["ana.isca@cliente.com.br"], ["bia.isca@cliente.com.br"]]);
  assertEquals([emails[0].subject, "reply_to" in emails[0]], ["[Teste] Modelo Isca", false]);
  assert(emails[0].html.includes("Oi Maria Maria Silva"), emails[0].html.slice(0, 200));
  isca(JSON.stringify(w.logs));
});

Deno.test("B36 campanha: {campaign_id, emails} manda com a resposta-para da campanha; pulados com o motivo na resposta", async () => {
  const skipped = [{ email: "saiu.isca@cliente.com.br", motivo: "Descadastrou e não recebe envios deste workspace." }];
  const w = world({ prepareTo: () => ({ data: preparedTo({ template_id: null, campaign_id: CAMP, reply_to: "sac@loja.com.br",
    recipients: [{ email: "ana.isca@cliente.com.br" }], skipped }), error: null }) });
  const res = await createHandler(w.deps)(post(JSON.stringify({ campaign_id: CAMP, emails: ["ana.isca@cliente.com.br",
    "saiu.isca@cliente.com.br"] })));
  assertEquals([res.status, await res.json()], [200, { enviados: 1, pulados: skipped }]);
  assertEquals(w.calls[0].args, { p_user_id: USER, p_template_id: null, p_campaign_id: CAMP,
    p_emails: ["ana.isca@cliente.com.br", "saiu.isca@cliente.com.br"] });
  assertEquals(JSON.parse(w.sent[0].body)[0].reply_to, "sac@loja.com.br");
  isca(JSON.stringify(w.logs));
});

Deno.test("B36: todos pulados: 200 com enviados 0 e os pulados; nada vai ao Resend nem ao resultado", async () => {
  const skipped = [{ email: "saiu.isca@cliente.com.br", motivo: "Descadastrou e não recebe envios deste workspace." }];
  const w = world({ prepareTo: () => ({ data: { test_id: null, recipients: [], skipped }, error: null }) });
  const res = await createHandler(w.deps)(post(typed({ emails: ["saiu.isca@cliente.com.br"] })));
  assertEquals([res.status, await res.json()], [200, { enviados: 0, pulados: skipped }]);
  assertEquals([w.sent.length, w.calls.map((c) => c.fn)], [0, ["email_test_prepare_to"]]);
});

Deno.test("B36: inválido e repetido pela posição: 400 com o endereço digitado (sem espaço nas pontas); sem envio e sem log", async () => {
  for (const [data, text] of [[{ invalid: 1 }, "E-mail inválido: Ana.Isca@Cliente.com.br."],
    [{ repeated: 2 }, "E-mail repetido: bia.isca@cliente.com.br."]] as const) {
    const w = world({ prepareTo: () => ({ data, error: null }) });
    const res = await createHandler(w.deps)(post(typed()));
    assertEquals([res.status, await res.json()], [400, { error: text }]);
    assertEquals(w.sent.length, 0);
    isca(JSON.stringify(w.logs));
  }
});

Deno.test("B36: erros do banco (de 1 a 5, viewer, trava, teto) com o HTTP e o texto da lista; a resposta fora do formato vira 500", async () => {
  const cases: [string, string, number][] = [
    ["22023", "Escolha de 1 a 5 e-mails.", 400],
    ["42501", "Só admin e editor podem editar modelos de e-mail.", 403],
    ["22023", "O envio de e-mail deste workspace ainda está em liberação pela Wolf.", 400],
    ["53400", "Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.", 429],
  ];
  for (const [code, message, status] of cases) {
    const w = world({ prepareTo: () => ({ data: null, error: { code, message } }) });
    const res = await createHandler(w.deps)(post(typed()));
    assertEquals([res.status, await res.json()], [status, { error: message }], message);
    assertEquals(w.sent.length, 0);
  }
  const bad = world({ prepareTo: () => ({ data: preparedTo({ recipients: [{ email: "sem arroba" }] }), error: null }) });
  const res = await createHandler(bad.deps)(post(typed()));
  assertEquals(res.status, 500);
  assertEquals(bad.calls.map((c) => [c.fn, c.args.p_error_code ?? null]),
    [["email_test_prepare_to", null], ["email_campaign_test_result", "payload_invalido"]]);
  isca(JSON.stringify(bad.logs));
});

Deno.test("B36 entrada: emails com member_ids, com modelo e campanha, sem nenhum, fora de lista de textos ou acima de 50: 400 sem banco", async () => {
  const w = world();
  for (const body of [
    { template_id: TPL, emails: TYPED, member_ids: [USER] },
    { template_id: TPL, campaign_id: CAMP, emails: TYPED },
    { emails: TYPED },
    { template_id: TPL, emails: "a@b.com" },
    { template_id: TPL, emails: [1] },
    { template_id: TPL, emails: Array(51).fill("a@b.com") },
    { template_id: TPL, emails: ["a".repeat(321)] },
    { template_id: "nao-e-uuid", emails: TYPED },
  ]) {
    const res = await createHandler(w.deps)(post(JSON.stringify(body)));
    assertEquals([res.status, await res.json()], [400, { error: MSG.invalid }], JSON.stringify(body).slice(0, 80));
  }
  assertEquals(w.calls.length, 0);
});
