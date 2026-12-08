import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  classifyMetaError,
  isPrivateReplyAllowed,
  isWithinMessagingWindow,
  type MetaErrorCategory,
  sendMessage,
  sendPrivateReply,
  sendPublicReply,
} from "./ig-send.ts";

const TOKEN = "IGAAtokensecreto123";
const VERSION = "v26.0";

type Call = { url: string; init: RequestInit };

function fakeFetch(respond: () => Response | Promise<Response>) {
  const calls: Call[] = [];
  const fetch = (input: string | URL | Request, init?: RequestInit) => {
    calls.push({ url: String(input), init: init ?? {} });
    return Promise.resolve(respond());
  };
  return { deps: { fetch: fetch as typeof globalThis.fetch, graphVersion: VERSION }, calls };
}

const okMessage = () => Response.json({ recipient_id: "123", message_id: "mid.abc" });
const signal = () => new AbortController().signal;
const bodyOf = (call: Call) => JSON.parse(String(call.init.body));
const metaError = (status: number, code?: number, subcode?: number) => () =>
  Response.json({ error: { message: "erro da Meta", type: "OAuthException", code, error_subcode: subcode } }, { status });

function assertTokenOnlyInHeader(call: Call) {
  assertEquals(call.url.includes(TOKEN), false, "token na URL");
  assertEquals(String(call.init.body).includes(TOKEN), false, "token no corpo");
  assertEquals((call.init.headers as Record<string, string>).Authorization, `Bearer ${TOKEN}`);
}

// payload -----------------------------------------------------------------

Deno.test("private reply: recipient.comment_id, texto e metadata", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  const res = await sendPrivateReply({ token: TOKEN, commentId: "179001", text: "Oi!", signal: signal() }, deps);

  assertEquals(res, { ok: true, mid: "mid.abc", usage: { appUsage: null, businessUseCaseUsage: null } });
  assertEquals(calls.length, 1);
  assertEquals(calls[0].url, `https://graph.instagram.com/${VERSION}/me/messages`);
  assertEquals(calls[0].init.method, "POST");
  assertEquals(bodyOf(calls[0]), {
    recipient: { comment_id: "179001" },
    message: { text: "Oi!", metadata: "SENT_BY_AUTOMACOES" },
  });
  assertTokenOnlyInHeader(calls[0]);
});

Deno.test("private reply com botões: template button no formato da referência", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  await sendPrivateReply({
    token: TOKEN,
    commentId: "179001",
    text: "Quer o link?",
    buttons: [
      { type: "postback", title: "Quero", payload: "b1" },
      { type: "web_url", title: "Abrir site", url: "https://exemplo.com" },
    ],
    signal: signal(),
  }, deps);

  assertEquals(bodyOf(calls[0]).message, {
    attachment: {
      type: "template",
      payload: {
        template_type: "button",
        text: "Quer o link?",
        buttons: [
          { type: "postback", title: "Quero", payload: "b1" },
          { type: "web_url", title: "Abrir site", url: "https://exemplo.com" },
        ],
      },
    },
    metadata: "SENT_BY_AUTOMACOES",
  });
});

Deno.test("mensagem: texto, imagem, botões e quick replies com recipient.id e metadata", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  const base = { token: TOKEN, recipientId: "igsid-1", signal: signal() };
  await sendMessage({ ...base, text: "Olá" }, deps);
  await sendMessage({ ...base, imageUrl: "https://exemplo.com/a.jpg" }, deps);
  await sendMessage({ ...base, text: "Escolha", buttons: [{ type: "postback", title: "Sim", payload: "s" }] }, deps);
  await sendMessage({ ...base, text: "Escolha", quickReplies: [{ title: "Sim", payload: "q1" }] }, deps);

  const bodies = calls.map(bodyOf);
  for (const b of bodies) assertEquals(b.recipient, { id: "igsid-1" });
  assertEquals(bodies[0].message, { text: "Olá", metadata: "SENT_BY_AUTOMACOES" });
  assertEquals(bodies[1].message, {
    attachment: { type: "image", payload: { url: "https://exemplo.com/a.jpg" } },
    metadata: "SENT_BY_AUTOMACOES",
  });
  assertEquals(bodies[2].message.attachment.payload.buttons, [{ type: "postback", title: "Sim", payload: "s" }]);
  assertEquals(bodies[2].message.metadata, "SENT_BY_AUTOMACOES");
  assertEquals(bodies[3].message, {
    text: "Escolha",
    quick_replies: [{ content_type: "text", title: "Sim", payload: "q1" }],
    metadata: "SENT_BY_AUTOMACOES",
  });
  calls.forEach(assertTokenOnlyInHeader);
});

Deno.test("resposta pública: POST /<comment_id>/replies só com message", async () => {
  const { deps, calls } = fakeFetch(() => Response.json({ id: "reply-1" }));
  const res = await sendPublicReply({ token: TOKEN, commentId: "179001", text: "Te chamei no direct!", signal: signal() }, deps);

  assertEquals(res.ok && res.commentReplyId, "reply-1");
  assertEquals(calls[0].url, `https://graph.instagram.com/${VERSION}/179001/replies`);
  assertEquals(bodyOf(calls[0]), { message: "Te chamei no direct!" });
  assertTokenOnlyInHeader(calls[0]);
});

Deno.test("entrada inválida não chama fetch", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  const base = { token: TOKEN, recipientId: "igsid-1", signal: signal() };
  const results = [
    await sendMessage({ ...base }, deps),
    await sendMessage({ ...base, text: "a", imageUrl: "https://x/a.jpg" }, deps),
    await sendMessage({ ...base, imageUrl: "https://x/a.jpg", buttons: [{ type: "postback", title: "a", payload: "a" }] }, deps),
    await sendMessage({ ...base, recipientId: "", text: "a" }, deps),
    await sendMessage({ ...base, token: "", text: "a" }, deps),
    await sendPrivateReply({ token: TOKEN, commentId: "", text: "a", signal: signal() }, deps),
    await sendPublicReply({ token: TOKEN, commentId: "1", text: "", signal: signal() }, deps),
  ];
  assertEquals(calls.length, 0);
  for (const r of results) assertEquals(!r.ok && r.error.category, "invalid_param");
});

Deno.test("limites do B2.2: invalid_param sem chamar fetch", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  const base = { token: TOKEN, recipientId: "igsid-1", signal: signal() };
  const button = (i: number) => ({ type: "postback" as const, title: `Opção ${i}`, payload: `b${i}` });
  const reply = (i: number) => ({ title: `Opção ${i}`, payload: `q${i}` });
  const cases: [string, Promise<Awaited<ReturnType<typeof sendMessage>>>][] = [
    ["botões e quick replies juntos", sendMessage({ ...base, text: "a", buttons: [button(1)], quickReplies: [reply(1)] }, deps)],
    ["título vazio", sendMessage({ ...base, text: "a", buttons: [{ type: "postback", title: "", payload: "b1" }] }, deps)],
    ["título só com espaço", sendMessage({ ...base, text: "a", quickReplies: [{ title: "   ", payload: "q1" }] }, deps)],
    ["título com 21", sendMessage({ ...base, text: "a", buttons: [{ ...button(1), title: "x".repeat(21) }] }, deps)],
    ["4 botões", sendMessage({ ...base, text: "a", buttons: [1, 2, 3, 4].map(button) }, deps)],
    ["14 quick replies", sendMessage({ ...base, text: "a", quickReplies: Array.from({ length: 14 }, (_, i) => reply(i)) }, deps)],
    ["texto com 1001", sendMessage({ ...base, text: "x".repeat(1001) }, deps)],
    ["payload fora do formato de id", sendMessage({ ...base, text: "a", buttons: [{ ...button(1), payload: "com espaço" }] }, deps)],
    ["imagem sem https", sendMessage({ ...base, imageUrl: "http://exemplo.com/a.jpg" }, deps)],
    ["private reply com 1001", sendPrivateReply({ token: TOKEN, commentId: "179001", text: "x".repeat(1001), signal: signal() }, deps)],
    ["private reply com 4 botões", sendPrivateReply({ token: TOKEN, commentId: "179001", text: "a", buttons: [1, 2, 3, 4].map(button), signal: signal() }, deps)],
    ["resposta pública com 1001", sendPublicReply({ token: TOKEN, commentId: "179001", text: "x".repeat(1001), signal: signal() }, deps)],
    ["comentário fora do formato de id", sendPublicReply({ token: TOKEN, commentId: "../me", text: "a", signal: signal() }, deps)],
  ];
  for (const [label, pending] of cases) {
    const r = await pending;
    assertEquals(!r.ok && r.error.category, "invalid_param", label);
  }
  assertEquals(calls.length, 0);

  // no limite passa: 3 botões, 13 quick replies, 1000 caracteres, título com 20
  await sendMessage({ ...base, text: "x".repeat(1000), buttons: [1, 2, 3].map(button) }, deps);
  await sendMessage({ ...base, text: "a", quickReplies: Array.from({ length: 13 }, (_, i) => ({ ...reply(i), title: "x".repeat(20) })) }, deps);
  assertEquals(calls.length, 2);
});

Deno.test("id repetido entre botões ou entre quick replies: invalid_param sem fetch", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  const base = { token: TOKEN, recipientId: "igsid-1", text: "Escolha", signal: signal() };
  const botoes = [
    { type: "postback" as const, title: "Sim", payload: "b1" },
    { type: "postback" as const, title: "Também sim", payload: "b1" },
  ];
  const replies = [{ title: "Sim", payload: "q1" }, { title: "Também sim", payload: "q1" }];
  const results = [
    await sendMessage({ ...base, buttons: botoes }, deps),
    await sendMessage({ ...base, quickReplies: replies }, deps),
    await sendPrivateReply({ token: TOKEN, commentId: "179001", text: "a", buttons: botoes, signal: signal() }, deps),
  ];
  for (const r of results) assertEquals(!r.ok && r.error.category, "invalid_param");
  assertEquals(calls.length, 0);

  // ids diferentes passam; web_url não tem id e não conta
  const ok = await sendMessage({
    ...base,
    buttons: [
      { type: "postback", title: "Sim", payload: "b1" },
      { type: "postback", title: "Não", payload: "b2" },
      { type: "web_url", title: "Site", url: "https://exemplo.com" },
    ],
  }, deps);
  assertEquals(ok.ok, true);
});

Deno.test("URL do botão web_url: https válida com até 2000 caracteres", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  const base = { token: TOKEN, recipientId: "igsid-1", text: "Abra o link", signal: signal() };
  const url = (u: string) => [{ type: "web_url" as const, title: "Abrir", url: u }];
  const longa = "https://exemplo.com/" + "a".repeat(2001 - "https://exemplo.com/".length);
  for (const u of ["http://exemplo.com", "não é url", "https://", "javascript:alert(1)", longa]) {
    const r = await sendMessage({ ...base, buttons: url(u) }, deps);
    assertEquals(!r.ok && r.error.category, "invalid_param", u.slice(0, 40));
  }
  const r2 = await sendPrivateReply({ token: TOKEN, commentId: "179001", text: "a", buttons: url("http://x.com"), signal: signal() }, deps);
  assertEquals(!r2.ok && r2.error.category, "invalid_param");
  assertEquals(calls.length, 0);

  const ok = await sendMessage({ ...base, buttons: url("https://exemplo.com/produto?id=1") }, deps);
  assertEquals(ok.ok, true);
  const noLimite = await sendMessage({ ...base, buttons: url(longa.slice(0, 2000)) }, deps);
  assertEquals(noLimite.ok, true);
  assertEquals(calls.length, 2);
});

Deno.test("2xx sem id nos três envios: ok false, unknown, sem retry", async () => {
  for (const body of [{}, { message_id: "" }, { message_id: "   " }, { message_id: "\t\n" }, { recipient_id: "1" }]) {
    const { deps } = fakeFetch(() => Response.json(body));
    const results = [
      await sendPrivateReply({ token: TOKEN, commentId: "179001", text: "a", signal: signal() }, deps),
      await sendMessage({ token: TOKEN, recipientId: "igsid-1", text: "a", signal: signal() }, deps),
    ];
    for (const r of results) {
      assert(!r.ok, JSON.stringify(body));
      assertEquals([r.error.category, r.error.retry], ["unknown", false]);
      assertEquals(r.error.userMessage, "A Meta aceitou o envio sem confirmar o id. Confira a conversa antes de reenviar.");
    }
  }
  for (const body of [{}, { id: "" }, { id: "  " }]) {
    const { deps, calls } = fakeFetch(() => Response.json(body));
    const r = await sendPublicReply({ token: TOKEN, commentId: "179001", text: "a", signal: signal() }, deps);
    assert(!r.ok);
    assertEquals([r.error.category, r.error.retry], ["unknown", false]);
    assertEquals(calls.length, 1);
  }
});

Deno.test("headers de uso da Meta vêm parseados", async () => {
  const { deps } = fakeFetch(() =>
    Response.json({ message_id: "mid.1" }, {
      headers: {
        "x-app-usage": JSON.stringify({ call_count: 12, total_cputime: 3, total_time: 5 }),
        "x-business-use-case-usage": JSON.stringify({ "1784": [{ type: "instagram", call_count: 40 }] }),
      },
    })
  );
  const res = await sendMessage({ token: TOKEN, recipientId: "igsid-1", text: "a", signal: signal() }, deps);
  assertEquals(res.usage, {
    appUsage: { call_count: 12, total_cputime: 3, total_time: 5 },
    businessUseCaseUsage: { "1784": [{ type: "instagram", call_count: 40 }] },
  });

  const bad = fakeFetch(() => Response.json({}, { headers: { "x-app-usage": "{quebrado" } }));
  const res2 = await sendMessage({ token: TOKEN, recipientId: "igsid-1", text: "a", signal: signal() }, bad.deps);
  assertEquals(res2.usage, { appUsage: null, businessUseCaseUsage: null });
});

// sem retry -------------------------------------------------------------------

Deno.test("erro da Meta, 5xx e rede: uma chamada só, nenhum retry", async () => {
  const responders: (() => Response | Promise<Response>)[] = [
    metaError(400, 4),
    metaError(500, 2),
    () => new Response("<html>bad gateway</html>", { status: 502 }),
    () => Promise.reject(new TypeError("network down")),
  ];
  for (const respond of responders) {
    const { deps, calls } = fakeFetch(respond);
    const res = await sendMessage({ token: TOKEN, recipientId: "igsid-1", text: "a", signal: signal() }, deps);
    assertEquals(res.ok, false);
    assertEquals(calls.length, 1);
  }
});

Deno.test("timeout pelo signal vira transient com retry", async () => {
  const calls: Call[] = [];
  const hang = (input: string | URL | Request, init?: RequestInit) => {
    calls.push({ url: String(input), init: init ?? {} });
    return new Promise<Response>((_, reject) => {
      init?.signal?.addEventListener("abort", () => reject(init.signal?.reason));
    });
  };
  const res = await sendPrivateReply(
    { token: TOKEN, commentId: "179001", text: "Oi", signal: AbortSignal.timeout(10) },
    { fetch: hang as typeof fetch, graphVersion: VERSION },
  );
  assertEquals(calls.length, 1);
  assert(!res.ok);
  assertEquals(res.error.category, "transient");
  assertEquals(res.error.retry, true);
  assertEquals(res.error.rawMessage.includes(TOKEN), false);
});

Deno.test("rede fora do ar vira transient com retry", async () => {
  const { deps } = fakeFetch(() => Promise.reject(new TypeError("error sending request")));
  const res = await sendMessage({ token: TOKEN, recipientId: "igsid-1", text: "a", signal: signal() }, deps);
  assert(!res.ok);
  assertEquals([res.error.category, res.error.retry], ["transient", true]);
});

// tabela de erros -------------------------------------------------------------

type Row = [label: string, status: number, code: number | undefined, subcode: number | undefined, MetaErrorCategory, boolean];
const TABELA: Row[] = [
  ["190", 400, 190, undefined, "auth", false],
  ["190 com subcódigo 463", 400, 190, 463, "auth", false],
  ["4", 400, 4, undefined, "rate_limit", true],
  ["17", 400, 17, undefined, "rate_limit", true],
  ["613", 400, 613, undefined, "rate_limit", true],
  ["2018028", 400, 10, 2018028, "window_closed", false],
  ["2018001", 400, 100, 2018001, "invalid_recipient", false],
  ["1545041", 400, 200, 1545041, "blocked", false],
  ["551", 400, 551, undefined, "blocked", false],
  ["10", 403, 10, undefined, "permission", false],
  ["200", 403, 200, undefined, "permission", false],
  ["250", 403, 250, undefined, "permission", false],
  ["299", 403, 299, undefined, "permission", false],
  ["3", 400, 3, undefined, "permission", false],
  ["368", 400, 368, undefined, "policy_block", true],
  ["230", 400, 230, undefined, "expected", false],
  ["100 com subcódigo 33", 400, 100, 33, "expected", false],
  ["100", 400, 100, undefined, "invalid_param", false],
  ["1", 400, 1, undefined, "transient", true],
  ["5xx com código 2", 503, 2, undefined, "transient", true],
  ["5xx sem código", 500, undefined, undefined, "transient", true],
  ["5xx com código 9 (fora da tabela)", 500, 9, undefined, "unknown", false],
  ["400 com código fora da tabela", 400, 24, undefined, "unknown", false],
  ["5xx com código da tabela (190)", 500, 190, undefined, "auth", false],
  ["400 sem corpo", 400, undefined, undefined, "unknown", false],
];

Deno.test("classifyMetaError: cada linha da tabela do doc", () => {
  for (const [label, status, code, subcode, category, retry] of TABELA) {
    const body = code === undefined && subcode === undefined
      ? null
      : { error: { message: "Mensagem crua", code, error_subcode: subcode } };
    const e = classifyMetaError(status, body);
    assertEquals(e.category, category, label);
    assertEquals(e.retry, retry, label);
    assertEquals(e.code, code, label);
    assertEquals(e.subcode, subcode, label);
    assert(e.userMessage.length > 0 && !e.userMessage.includes("—"), label);
  }
});

Deno.test("classifyMetaError: 190 pede reconexão, 368 pausa a conta por 1 h, sem o texto da Meta (B3.28c)", () => {
  assertEquals(classifyMetaError(400, { error: { code: 190 } }).reconnect, true);
  const block = classifyMetaError(400, { error: { code: 368, message: "Temporarily blocked" } });
  assertEquals(block.pauseAccountMs, 3_600_000);
  assertEquals(block.rawMessage, "meta:policy_block:368:-:http_400");
  assertEquals(classifyMetaError(400, { error: { code: 4 } }).pauseAccountMs, undefined);
  assertEquals(classifyMetaError(502, "<html>").rawMessage, "meta:transient:-:-:http_502");
});

Deno.test("envio real com erro devolve a classificação da Meta", async () => {
  const { deps } = fakeFetch(metaError(400, 10, 2018028));
  const res = await sendMessage({ token: TOKEN, recipientId: "igsid-1", text: "a", signal: signal() }, deps);
  assert(!res.ok);
  assertEquals([res.error.category, res.error.retry, res.error.subcode], ["window_closed", false, 2018028]);
});

// janelas -----------------------------------------------------------------------

Deno.test("janela de 24 h nos limites", () => {
  const now = new Date("2026-09-25T12:00:00.000Z");
  assertEquals(isWithinMessagingWindow("2026-09-24T12:00:00.001Z", now), true);
  assertEquals(isWithinMessagingWindow("2026-09-24T12:00:00.000Z", now), false);
  assertEquals(isWithinMessagingWindow("2026-09-24T11:59:59.999Z", now), false);
  assertEquals(isWithinMessagingWindow("2026-09-25T12:00:00.000+00:00", now), true);
  assertEquals(isWithinMessagingWindow(null, now), false);
  assertEquals(isWithinMessagingWindow("invalida", now), false);
});

Deno.test("janela de 7 dias do private reply nos limites", () => {
  const now = new Date("2026-09-25T12:00:00.000Z");
  assertEquals(isPrivateReplyAllowed("2026-09-18T12:00:00.001Z", now), true);
  assertEquals(isPrivateReplyAllowed("2026-09-18T12:00:00.000Z", now), false);
  assertEquals(isPrivateReplyAllowed("2026-09-10T12:00:00.000Z", now), false);
  assertEquals(isPrivateReplyAllowed(null, now), false);
  assertEquals(isPrivateReplyAllowed("invalida", now), false);
});

// mídia (B3.20d) ------------------------------------------------------------------

const SIGNED = (n: number) => `https://proj.supabase.co/storage/v1/object/sign/mw-flow-assets/ws/a${n}.bin?token=assinatura${n}`;

Deno.test("B3.20d: um anexo de cada tipo vai em message.attachment com payload.url e metadata", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  const base = { token: TOKEN, recipientId: "igsid-1", signal: signal() };
  for (const type of ["image", "video", "audio", "file"] as const) {
    const r = await sendMessage({ ...base, attachments: [{ type, url: SIGNED(1) }] }, deps);
    assertEquals(r.ok, true, type);
  }
  assertEquals(calls.map(bodyOf), ["image", "video", "audio", "file"].map((type) => ({
    recipient: { id: "igsid-1" },
    message: { attachment: { type, payload: { url: SIGNED(1) } }, metadata: "SENT_BY_AUTOMACOES" },
  })));
  calls.forEach(assertTokenOnlyInHeader);
});

Deno.test("B3.20d: de 2 a 10 imagens vão em message.attachments (lista); 11 é recusado sem fetch", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  const base = { token: TOKEN, recipientId: "igsid-1", signal: signal() };
  const images = (n: number) => Array.from({ length: n }, (_, i) => ({ type: "image" as const, url: SIGNED(i) }));
  assertEquals((await sendMessage({ ...base, attachments: images(2) }, deps)).ok, true);
  assertEquals((await sendMessage({ ...base, attachments: images(10) }, deps)).ok, true);
  assertEquals(bodyOf(calls[0]).message, {
    attachments: [0, 1].map((i) => ({ type: "image", payload: { url: SIGNED(i) } })),
    metadata: "SENT_BY_AUTOMACOES",
  });
  assertEquals(bodyOf(calls[1]).message.attachments.length, 10);
  const r = await sendMessage({ ...base, attachments: images(11) }, deps);
  assertEquals([!r.ok && r.error.category, !r.ok && r.error.rawMessage, calls.length], ["invalid_param", "mais de 10 imagens", 2]);
});

Deno.test("B3.20d: anexo fora da regra é invalid_param sem chamar fetch", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  const base = { token: TOKEN, recipientId: "igsid-1", signal: signal() };
  const img = { type: "image" as const, url: SIGNED(1) };
  const cases: [Parameters<typeof sendMessage>[0], string][] = [
    [{ ...base, attachments: [] }, "anexo sem arquivo"],
    [{ ...base, attachments: [{ type: "sticker" as "image", url: SIGNED(1) }] }, "tipo de anexo inválido"],
    [{ ...base, attachments: [img, { type: "video", url: SIGNED(2) }] }, "mais de 1 anexo só com imagens"],
    [{ ...base, attachments: [{ type: "file", url: "http://exemplo.com/a.pdf" }] }, "anexo precisa de URL https"],
    [{ ...base, attachments: [{ type: "file", url: "https://x.com/" + "a".repeat(2000) }] }, "anexo precisa de URL https"],
    [{ ...base, attachments: [img], text: "Oi" }, "anexo sem texto, imagem, botões nem quick replies"],
    [{ ...base, attachments: [img], quickReplies: [{ title: "Sim", payload: "q1" }] }, "anexo sem texto, imagem, botões nem quick replies"],
    [{ ...base, recipientId: "", attachments: [img] }, "destinatário inválido"],
  ];
  for (const [args, motivo] of cases) {
    const r = await sendMessage(args, deps);
    assertEquals([!r.ok && r.error.category, !r.ok && r.error.rawMessage], ["invalid_param", motivo], motivo);
  }
  assertEquals(calls.length, 0);
});

Deno.test("B3.20d: erro da Meta que ecoa a URL assinada sai com <url> no lugar (isca)", async () => {
  const { deps } = fakeFetch(() =>
    Response.json({ error: { message: `Failed to fetch ${SIGNED(7)} (status 403)`, code: 100 } }, { status: 400 })
  );
  const r = await sendMessage({ token: TOKEN, recipientId: "igsid-1", attachments: [{ type: "image", url: SIGNED(7) }], signal: signal() }, deps);
  assertEquals(r.ok, false);
  const text = JSON.stringify(r);
  for (const bad of ["assinatura7", "supabase.co", "mw-flow-assets", "token="]) assertEquals(text.includes(bad), false, bad);
  assertEquals(!r.ok && r.error.rawMessage, "meta:invalid_param:100:-:http_400");
});

Deno.test("B3.13b no envio: texto com link de 641 é recusado sem fetch; 640 vai; sem link 1000 vai", async () => {
  const { deps, calls } = fakeFetch(okMessage);
  const link = [{ type: "web_url" as const, title: "Abrir", url: "https://exemplo.com" }];
  const base = { token: TOKEN, recipientId: "igsid-1", signal: signal() };
  const r1 = await sendMessage({ ...base, text: "x".repeat(641), buttons: link }, deps);
  const r2 = await sendPrivateReply({ token: TOKEN, commentId: "179001", text: "é".repeat(641), buttons: link, signal: signal() }, deps);
  for (const r of [r1, r2]) {
    assertEquals([!r.ok && r.error.category, !r.ok && r.error.rawMessage, !r.ok && r.error.userMessage], [
      "invalid_param",
      "texto com link acima de 640 caracteres",
      "O Instagram recusou o conteúdo da mensagem.",
    ]);
  }
  assertEquals(calls.length, 0);
  assertEquals((await sendMessage({ ...base, text: "x".repeat(640), buttons: link }, deps)).ok, true);
  assertEquals((await sendPrivateReply({ token: TOKEN, commentId: "179001", text: "é".repeat(640), buttons: link, signal: signal() }, deps)).ok, true);
  assertEquals((await sendMessage({ ...base, text: "x".repeat(1000), buttons: [{ type: "postback", title: "Sim", payload: "s" }] }, deps)).ok, true);
  assertEquals(calls.length, 3);
});

Deno.test("B3.28c: isca: erro 4xx e 5xx da Meta com nome, telefone, token, caminho e URL (inteira e codificada) não sai no rawMessage", async () => {
  const canaries = ["Maria Souza", "5581999990000", "EAAGcanario123", "/v26.0/me/messages", "https%3A%2F%2Fcdn.exemplo%2Fx", "https://cdn.exemplo/y"];
  const message = `(#100) ${canaries.join(" ")}`;
  for (const status of [400, 403, 500, 503]) {
    const direct = classifyMetaError(status, { error: { message, code: 100, error_subcode: 33, error_user_msg: message } });
    const { deps } = fakeFetch(() => Response.json({ error: { message, code: 100, type: "OAuthException" } }, { status }));
    const sent = await sendMessage({ token: TOKEN, recipientId: "igsid-1", text: "oi", signal: signal() }, deps);
    const media = await sendMessage({ token: TOKEN, recipientId: "igsid-1", attachments: [{ type: "image", url: SIGNED(3) }], signal: signal() }, deps);
    const text = JSON.stringify([direct, sent, media]);
    for (const bad of canaries) assertEquals(text.includes(bad), false, `${status}: ${bad}`);
    assertEquals(/^meta:[a-z_]+:(\d+|-):(\d+|-):http_\d{3}$/.test(direct.rawMessage), true, direct.rawMessage);
  }
  // erro de rede: só o nome por lista fechada
  const odd = new Error("x");
  odd.name = "Maria Souza 5581999990000";
  const net = await sendMessage({ token: TOKEN, recipientId: "igsid-1", text: "oi", signal: signal() }, { fetch: () => Promise.reject(odd) });
  assertEquals(!net.ok && net.error.rawMessage, "falha de rede: Error");
});

Deno.test("classifyMetaError (B10c): 368 vem antes de qualquer subcódigo e pausa a conta", () => {
  for (const sub of [1545041, 2018001, 2018028, 33]) {
    const e = classifyMetaError(400, { error: { code: 368, error_subcode: sub, message: "bloqueado" } });
    assertEquals([e.category, e.pauseAccountMs, e.subcode, e.rawMessage], [
      "policy_block",
      60 * 60_000,
      sub,
      `meta:policy_block:368:${sub}:http_400`,
    ], String(sub));
  }
  // sem 368 o subcódigo continua decidindo
  assertEquals(classifyMetaError(400, { error: { code: 10, error_subcode: 1545041 } }).category, "blocked");
});
