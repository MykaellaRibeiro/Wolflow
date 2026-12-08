import { assert, assertEquals, assertMatch } from "jsr:@std/assert@1";
import { createWebhookHandler, MAX_BODY_BYTES, pollVoteCodes, type WebhookDeps } from "./handler.ts";

const SECRET = "segredo-teste";
const INSTANCE = "mw-11111111-1111-4111-8111-111111111111";
const PREFIX = "MW teste";
// B9v: chave do HMAC do votante nos testes
const VOTE_KEY = "chave-de-teste-dos-votos";
const TEST_GROUP = "120363111111111111@g.us";
const REAL_GROUP = "120363222222222222@g.us";
const UNKNOWN_GROUP = "120363333333333333@g.us";
// nada disto pode aparecer no log
const PRIVATE = ["5581999990000", "Maria", "oi", "Grupo Real", "token-da-instancia"];

function post(body: string, secret: string | null = SECRET): Request {
  return new Request("http://localhost/mw-wa-webhook", {
    method: "POST",
    headers: secret === null ? {} : { "x-mw-wa-secret": secret },
    body,
  });
}

const message = (id: string, remoteJid = "5581999990000@s.whatsapp.net", event = "messages.upsert") =>
  JSON.stringify({
    event,
    instance: INSTANCE,
    apikey: "token-da-instancia",
    data: { key: { id, remoteJid, fromMe: false }, pushName: "Maria", message: { conversation: "oi" } },
  });

const connection = JSON.stringify({
  event: "connection.update",
  instance: INSTANCE,
  apikey: "token-da-instancia",
  data: { instance: INSTANCE, state: "open", wuid: "5581999990000@s.whatsapp.net" },
});

const groupsUpsert = (...items: { id: string; subject: string }[]) =>
  JSON.stringify({
    event: "groups.upsert",
    instance: INSTANCE,
    data: items.map((g) => ({ ...g, participants: [{ id: "5581999990000@s.whatsapp.net", admin: null }] })),
  });

const participants = (groupJid: string, instance = INSTANCE) =>
  JSON.stringify({
    event: "group-participants.update",
    instance,
    data: { id: groupJid, action: "add", participants: [{ id: "5581999990000@s.whatsapp.net" }] },
  });

// banco falso com o unique (provider, event_id): evento repetido devolve null, como o store_wa_webhook_event. O
// enqueue_wa_group_members_by_event falso: grupo de teste ativo enfileira uma vez e deduplica depois; os outros estão
// fora do filtro
// B9v: voteHashKey null = sem o MW_WA_VOTE_HASH_KEY no ambiente
// B17: groupMessages = o interruptor (ausente = sem a dependência; "erro" = a leitura falha)
function world(opts: {
  dbError?: unknown;
  prefix?: string;
  bodyDeadlineMs?: number;
  voteHashKey?: string | null;
  groupMessages?: boolean | "erro";
  // L.38: a liberação da conta (ausente = sem a dependência; "erro" = a leitura falha); função = muda no meio
  released?: boolean | "erro" | (() => boolean);
} = {}) {
  const stored: { eventId: string; payload: Record<string, unknown> }[] = [];
  const pending: Promise<unknown>[] = [];
  const enqueued: [string, string, string][] = [];
  let attempts = 0;
  let wakes = 0;
  const deps: WebhookDeps = {
    secret: SECRET,
    syncOnlyPrefix: opts.prefix ?? PREFIX,
    ...(opts.released === undefined ? {} : {
      syncReleased: () =>
        opts.released === "erro"
          ? Promise.reject(new Error("rede"))
          : Promise.resolve(typeof opts.released === "function" ? opts.released() : opts.released === true),
    }),
    voteHashKey: opts.voteHashKey === null ? "" : opts.voteHashKey ?? VOTE_KEY,
    ...(opts.groupMessages === undefined ? {} : {
      groupMessagesEnabled: () =>
        opts.groupMessages === "erro" ? Promise.reject(new Error("rede")) : Promise.resolve(opts.groupMessages === true),
    }),
    enqueueMembers: (instance, groupJid, prefix) => {
      enqueued.push([instance, groupJid, prefix]);
      if (groupJid !== TEST_GROUP) return Promise.resolve({ data: "out_of_filter", error: null });
      const first = enqueued.filter((e) => e[1] === TEST_GROUP).length === 1;
      return Promise.resolve({ data: first ? "queued" : "deduped", error: null });
    },
    storeEvent: (eventId, payload) => {
      attempts++;
      if (opts.dbError) return Promise.resolve({ data: null, error: opts.dbError });
      if (stored.some((s) => s.eventId === eventId)) return Promise.resolve({ data: null, error: null });
      stored.push({ eventId, payload });
      return Promise.resolve({ data: stored.length, error: null });
    },
    wake: () => {
      wakes++;
      return Promise.resolve(new Response("ok"));
    },
    waitUntil: (p) => pending.push(p),
    bodyDeadlineMs: opts.bodyDeadlineMs,
  };
  return {
    handler: createWebhookHandler(deps),
    stored,
    pending,
    enqueued,
    attempts: () => attempts,
    wakes: () => wakes,
  };
}

// junta o que o handler loga (console) enquanto fn roda
async function captureLogs(fn: () => Promise<void>): Promise<string[]> {
  const lines: string[] = [];
  const original = { log: console.log, warn: console.warn, error: console.error };
  console.log = console.warn = console.error = (...args: unknown[]) => lines.push(args.map(String).join(" "));
  try {
    await fn();
  } finally {
    Object.assign(console, original);
  }
  return lines;
}

// deps mínimas para os testes de erro de uma dependência
function depsWith(over: Partial<WebhookDeps>): WebhookDeps {
  return {
    secret: SECRET,
    syncOnlyPrefix: PREFIX,
    enqueueMembers: () => Promise.resolve({ data: "queued", error: null }),
    storeEvent: () => Promise.resolve({ data: 1, error: null }),
    wake: () => Promise.resolve(new Response("ok")),
    waitUntil: () => {},
    ...over,
  };
}

Deno.test("segredo errado ou ausente: 401 e nada gravado nem acordado", async () => {
  const w = world();
  // tamanho diferente, mesmo tamanho com o último caractere errado, prefixo do certo e ausente
  const sameLength = SECRET.slice(0, -1) + "x";
  assertEquals(sameLength.length, SECRET.length);
  for (const secret of ["outro", sameLength, SECRET.slice(0, -1), null]) {
    const res = await w.handler(post(message("M1"), secret));
    assertEquals(res.status, 401);
  }
  assertEquals(w.stored.length, 0);
  assertEquals(w.pending.length, 0);
});

Deno.test("evento novo: grava pela chave do corpo, sem o apikey, e acorda o worker uma vez", async () => {
  const w = world();

  const res = await w.handler(post(connection));
  await Promise.all(w.pending);

  assertEquals(res.status, 200);
  assertEquals(w.stored.length, 1);
  assertMatch(w.stored[0].eventId, new RegExp(`^connection\\.update:${INSTANCE}:[0-9a-f]{64}$`));
  assertEquals("apikey" in w.stored[0].payload, false);
  assertEquals(w.stored[0].payload.instance, INSTANCE);
  assertEquals(w.wakes(), 1);
});

Deno.test("reenvio do mesmo corpo: 200, nenhum evento novo e worker não acordado", async () => {
  const w = world();
  const upsert = groupsUpsert({ id: TEST_GROUP, subject: "MW teste 1" });
  await w.handler(post(connection));
  await w.handler(post(upsert));
  await Promise.all(w.pending);

  for (const body of [connection, upsert]) {
    const res = await w.handler(post(body));
    assertEquals(res.status, 200);
  }
  await Promise.all(w.pending);

  assertEquals(w.stored.length, 2);
  assertMatch(w.stored[1].eventId, new RegExp(`^groups\\.upsert:${INSTANCE}:[0-9a-f]{64}$`));
  assertEquals(w.wakes(), 2);
});

Deno.test("erro de banco: 500 para a Evolution reenviar e worker não acordado", async () => {
  const w = world({ dbError: { code: "23505", message: "duplicate key value violates unique constraint" } });

  const res = await w.handler(post(connection));
  await Promise.all(w.pending);

  assertEquals(res.status, 500);
  assertEquals(w.attempts(), 1);
  assertEquals(w.wakes(), 0);
});

Deno.test("instância sem conta (P0002 do banco): 200 para a Evolution não reenviar e worker não acordado", async () => {
  const w = world({ dbError: { code: "P0002", message: "store_wa_webhook_event: instância desconhecida" } });

  const res = await w.handler(post(connection));
  await Promise.all(w.pending);

  assertEquals(res.status, 200);
  // o evento chegou ao banco: o P0002 é a resposta dele
  assertEquals(w.attempts(), 1);
  assertEquals(w.stored.length, 0);
  assertEquals(w.wakes(), 0);
});

Deno.test("fora da lista: grupo, status, evento não assinado e JSON inválido respondem 200 sem gravar", async () => {
  const w = world();
  const bodies = [
    message("G1", "120363000000000000@g.us"),
    message("S1", "status@broadcast"),
    JSON.stringify({ event: "qrcode.updated", instance: INSTANCE, data: {} }),
    JSON.stringify({ event: "messages.upsert", data: { key: { id: "X", remoteJid: "5581@s.whatsapp.net" } } }),
    "{",
  ];
  for (const body of bodies) {
    const res = await w.handler(post(body));
    assertEquals(res.status, 200, body);
  }
  assertEquals(w.stored.length, 0);
  assertEquals(w.pending.length, 0);
});

Deno.test("groups.upsert misto: grava só os itens do prefixo, com a chave do corpo cru", async () => {
  const w = world();
  const body = groupsUpsert({ id: TEST_GROUP, subject: "MW teste 1" }, { id: REAL_GROUP, subject: "Grupo Real" });

  const res = await w.handler(post(body));

  assertEquals(res.status, 200);
  assertEquals(w.stored.length, 1);
  assertEquals((w.stored[0].payload.data as { id: string }[]).map((g) => g.id), [TEST_GROUP]);
  assert(!JSON.stringify(w.stored[0].payload).includes("Grupo Real"));
  // mesma chave do corpo inteiro: o reenvio da Evolution cai no mesmo evento
  const again = world();
  await again.handler(post(body));
  assertEquals(again.stored[0].eventId, w.stored[0].eventId);
});

Deno.test("descarte: mensagem privada, envio e status de entrega respondem 200 sem chegar ao banco", async () => {
  const w = world();
  const ack = JSON.stringify({
    event: "messages.update",
    instance: INSTANCE,
    data: { keyId: "M2", remoteJid: "5581999990000@s.whatsapp.net", fromMe: true, status: "READ" },
  });
  const logs = await captureLogs(async () => {
    for (const body of [message("M1"), message("M2", undefined, "send.message"), ack]) {
      const res = await w.handler(post(body));
      assertEquals(res.status, 200, body);
    }
  });
  assertEquals(w.attempts(), 0);
  assertEquals(w.pending.length, 0);
  for (const event of ["messages.upsert", "send.message", "messages.update"]) {
    assert(logs.some((l) => l.includes("descartado") && l.includes(event) && l.includes(INSTANCE)), event);
  }
  for (const p of PRIVATE) assert(!logs.some((l) => l.includes(p)), `log contém ${p}`);
});

// reprodução do Codex (B4.2c3, handler.ts:276): o grupo de teste foi renomeado para fora do prefixo, mas o cache ainda
// tem o nome antigo; antes o participante era gravado. Agora nada de participante vai ao banco por aqui
Deno.test("participantes: nunca gravados; só o job de membros pelo banco (queued, deduped, fora do filtro)", async () => {
  const w = world();
  let logs: string[] = [];
  logs = await captureLogs(async () => {
    for (const jid of [TEST_GROUP, TEST_GROUP, REAL_GROUP, UNKNOWN_GROUP]) {
      const res = await w.handler(post(participants(jid)));
      assertEquals(res.status, 200);
    }
  });
  await Promise.all(w.pending);
  assertEquals(w.attempts(), 0);
  assertEquals(w.stored.length, 0);
  assertEquals(w.wakes(), 0);
  assertEquals(w.enqueued, [
    [INSTANCE, TEST_GROUP, PREFIX],
    [INSTANCE, TEST_GROUP, PREFIX],
    [INSTANCE, REAL_GROUP, PREFIX],
    [INSTANCE, UNKNOWN_GROUP, PREFIX],
  ]);
  for (const r of ["queued", "deduped", "out_of_filter"]) {
    assert(logs.some((l) => l.includes("job de membros") && l.includes(`"membros":"${r}"`)), r);
  }
  for (const p of PRIVATE) assert(!logs.some((l) => l.includes(p)), `log contém ${p}`);
  for (const jid of [TEST_GROUP, REAL_GROUP]) assert(!logs.some((l) => l.includes(jid)), `log contém ${jid}`);
});

Deno.test("participantes com campos de fora e jid que não é de grupo: só (instância, jid, prefixo) ou nada", async () => {
  const w = world();
  await w.handler(post(JSON.stringify({
    event: "group-participants.update",
    instance: INSTANCE,
    sender: "5581999990000@s.whatsapp.net",
    data: {
      id: TEST_GROUP,
      action: "add",
      author: "3@s.whatsapp.net",
      participants: [{ id: "4@lid", name: "Maria" }],
      participantsData: [{ jid: { id: "4@lid", phoneNumber: "5581999990000@s.whatsapp.net" } }],
      extra: "Grupo Real",
    },
  })));
  for (const data of [{ id: "5581999990000@s.whatsapp.net", action: "add" }, { action: "add" }, "x", null]) {
    const res = await w.handler(post(JSON.stringify({ event: "group-participants.update", instance: INSTANCE, data })));
    assertEquals(res.status, 200);
  }
  assertEquals(w.enqueued, [[INSTANCE, TEST_GROUP, PREFIX]]);
  assertEquals(w.attempts(), 0);
});

Deno.test("groups.upsert sem nenhum item no prefixo e tipo fora da lista permitida: descartados", async () => {
  const w = world();
  const logs = await captureLogs(async () => {
    assertEquals((await w.handler(post(groupsUpsert({ id: REAL_GROUP, subject: "Grupo Real" })))).status, 200);
    assertEquals(
      (await w.handler(post(JSON.stringify({ event: "presence.update", instance: INSTANCE, data: {} })))).status,
      200,
    );
  });
  assertEquals(w.attempts(), 0);
  assert(logs.some((l) => l.includes("descartado") && l.includes("groups.upsert")));
  for (const p of PRIVATE) assert(!logs.some((l) => l.includes(p)), `log contém ${p}`);
});

Deno.test("sem MW_WA_SYNC_ONLY_PREFIX: só connection.update passa", async () => {
  const w = world({ prefix: "" });
  for (const body of [
    connection,
    groupsUpsert({ id: TEST_GROUP, subject: "MW teste 1" }),
    participants(TEST_GROUP),
    message("M1"),
  ]) {
    assertEquals((await w.handler(post(body))).status, 200);
  }
  assertEquals(w.stored.map((s) => s.payload.event), ["connection.update"]);
  // sem prefixo nem chama o banco para participante
  assertEquals(w.enqueued.length, 0);
});

// reprodução do Codex (B4.2c3, handler.ts:230): a instance do corpo ia crua para o log do descarte
Deno.test("instance fora de mw-<uuid>: 200 sem banco, log só com invalida (URL e token de isca)", async () => {
  const w = world();
  const bad = [
    "https://interno.exemplo.com/caminho?token=segredo",
    "mw-11111111-1111-4111-8111-111111111111?token=segredo",
    "MW-11111111-1111-4111-8111-111111111111",
    "mw-../token=segredo",
    "",
  ];
  const logs = await captureLogs(async () => {
    for (const instance of bad) {
      for (const body of [participants(TEST_GROUP, instance), message("M1").replace(INSTANCE, instance), connection.replaceAll(INSTANCE, instance)]) {
        assertEquals((await w.handler(post(body))).status, 200, instance);
      }
    }
    assertEquals((await w.handler(post(JSON.stringify({ event: "connection.update", instance: 7, data: {} })))).status, 200);
  });
  assertEquals([w.attempts(), w.enqueued.length], [0, 0]);
  assert(logs.some((l) => l.includes("descartado") && l.includes('"instancia":"invalida"')));
  for (const b of ["token=segredo", "interno.exemplo.com", "MW-11111111", "mw-.."]) {
    assert(!logs.some((l) => l.includes(b)), `log contém ${b}`);
  }
});

// isca: mensagem de erro de dependência com segredo, telefone e URL; nada disso pode chegar ao log
const BAIT = ["token=segredo", "5581977776666", "https://interno.exemplo.com/caminho"];
const baitMessage = `falhou com ${BAIT.join(" e ")}`;

Deno.test("erro do enqueue de membros: 500, log só com etapa, categoria e código (isca)", async () => {
  const cases: [Partial<WebhookDeps>, string][] = [
    [{ enqueueMembers: () => Promise.reject(Object.assign(new Error(baitMessage), { code: "57014" })) }, "57014"],
    [{ enqueueMembers: () => Promise.resolve({ data: null, error: { code: "XX000", message: baitMessage } }) }, "XX000"],
    [{ enqueueMembers: () => Promise.resolve({ data: null, error: { code: baitMessage, message: baitMessage } }) }, "desconhecido"],
    [{ enqueueMembers: () => Promise.resolve({ data: baitMessage, error: null }) }, "SEM_RESPOSTA"],
  ];
  for (const [over, code] of cases) {
    let status = 0;
    const logs = await captureLogs(async () => {
      status = (await createWebhookHandler(depsWith(over))(post(participants(TEST_GROUP)))).status;
    });
    assertEquals(status, 500, code);
    assert(logs.some((l) => l.includes('"etapa":"enqueue_wa_group_members_by_event"') &&
      l.includes('"categoria":"banco"') && l.includes(`"codigo":"${code}"`)), code);
    for (const b of BAIT) assert(!logs.some((l) => l.includes(b)), `log contém ${b}`);
  }
});

Deno.test("erro do store_wa_webhook_event: 500, log sem a mensagem (isca)", async () => {
  const w = world({ dbError: { code: "XX000", message: baitMessage, details: baitMessage, hint: baitMessage } });
  let status = 0;
  const logs = await captureLogs(async () => {
    status = (await w.handler(post(connection))).status;
  });
  assertEquals(status, 500);
  assert(logs.some((l) => l.includes('"etapa":"store_wa_webhook_event"') && l.includes('"codigo":"XX000"')));
  for (const b of BAIT) assert(!logs.some((l) => l.includes(b)), `log contém ${b}`);

  const thrower = depsWith({ storeEvent: () => Promise.reject(new TypeError(baitMessage)) });
  const logs2 = await captureLogs(async () => {
    status = (await createWebhookHandler(thrower)(post(connection))).status;
  });
  assertEquals(status, 500);
  assert(logs2.some((l) => l.includes('"codigo":"TypeError"')));
  for (const b of BAIT) assert(!logs2.some((l) => l.includes(b)), `log contém ${b}`);
});

// regra do _shared (af40407) na cópia local: código por lista permitida
Deno.test("código de erro por lista permitida: texto, classe de SQLSTATE fora da lista e status fora da faixa viram desconhecido", async () => {
  const cases: [unknown, string][] = [
    [{ code: "token=segredo", message: baitMessage }, "desconhecido"],
    [{ code: "ZZ999" }, "desconhecido"],
    [{ status: 1000 }, "desconhecido"],
    [{ status: 503 }, "http_503"],
    [{ code: "PGRST116" }, "PGRST116"],
    [{ name: BAIT[2] }, "desconhecido"],
  ];
  for (const [error, code] of cases) {
    const logs = await captureLogs(async () => {
      await createWebhookHandler(depsWith({ storeEvent: () => Promise.resolve({ data: null, error }) }))(post(connection));
    });
    assert(logs.some((l) => l.includes(`"codigo":"${code}"`)), JSON.stringify(error));
    for (const b of BAIT) assert(!logs.some((l) => l.includes(b)), `log contém ${b}`);
  }
});

Deno.test("acordar o worker falhou: log só com etapa, categoria fetch e código (isca)", async () => {
  const pending: Promise<unknown>[] = [];
  const deps = depsWith({
    wake: () => Promise.reject(new TypeError(baitMessage)),
    waitUntil: (p) => pending.push(p),
  });
  const logs = await captureLogs(async () => {
    await createWebhookHandler(deps)(post(connection));
    await Promise.all(pending);
  });
  assert(logs.some((l) => l.includes("acordar worker falhou") && l.includes('"categoria":"fetch"') &&
    l.includes('"codigo":"TypeError"')));
  for (const b of BAIT) assert(!logs.some((l) => l.includes(b)), `log contém ${b}`);
});

Deno.test("envelope: groups.upsert gravado só com os campos que a ingest lê (topo e item, sem participants)", async () => {
  const w = world();
  const body = JSON.stringify({
    event: "groups.upsert",
    instance: INSTANCE,
    apikey: "token-da-instancia",
    sender: "5581999990000@s.whatsapp.net",
    date_time: "2026-10-09T10:00:00.000Z",
    server_url: "https://evo.exemplo.com",
    destination: "https://x.supabase.co/functions/v1/mw-wa-webhook",
    extra: { nome: "Maria" },
    data: [{
      id: TEST_GROUP,
      subject: "MW teste 1",
      owner: "5581999990000@s.whatsapp.net",
      desc: "Grupo Real",
      creation: 1700000000,
      participants: [
        { id: "1@lid", phoneNumber: "5581999990000@s.whatsapp.net", admin: "admin", name: "Maria", imgUrl: "x" },
        "2@s.whatsapp.net",
        { semId: true },
      ],
    }],
  });

  await w.handler(post(body));

  assertEquals(w.stored[0].payload, {
    event: "groups.upsert",
    instance: INSTANCE,
    data: [{ id: TEST_GROUP, subject: "MW teste 1" }],
  });
});

// B4.2c5 (Codex da B4.2c4): groups.upsert atrasado, ainda com o nome antigo no prefixo e com participants (objeto e
// texto, item único e lista), não leva membro ao banco nem chama o enqueue: membros só pelo job que a ingest enfileira
// e o mw-wa-worker roda conferindo o nome atual
Deno.test("groups.upsert com participants: o storeEvent não recebe participants e o enqueue não é chamado", async () => {
  const w = world();
  const members = [{ id: "5581999990000@s.whatsapp.net", admin: "superadmin" }, "4@lid"];
  const bodies = [
    JSON.stringify({ event: "groups.upsert", instance: INSTANCE, data: { id: TEST_GROUP, subject: "MW teste velho", participants: members } }),
    JSON.stringify({
      event: "groups.upsert",
      instance: INSTANCE,
      data: [{ id: TEST_GROUP, subject: "MW teste velho", participants: members }, { id: UNKNOWN_GROUP, subject: "MW teste 2", participants: [] }],
    }),
  ];
  for (const body of bodies) {
    const res = await w.handler(post(body));
    assertEquals(res.status, 200);
  }
  await Promise.all(w.pending);

  assertEquals(w.stored.length, 2);
  for (const s of w.stored) {
    assert(!JSON.stringify(s.payload).includes("participants"), JSON.stringify(s.payload));
    assert(!JSON.stringify(s.payload).includes("5581999990000"));
    assert(!JSON.stringify(s.payload).includes("4@lid"));
  }
  assertEquals(w.stored[0].payload.data, { id: TEST_GROUP, subject: "MW teste velho" });
  assertEquals(w.stored[1].payload.data, [
    { id: TEST_GROUP, subject: "MW teste velho" },
    { id: UNKNOWN_GROUP, subject: "MW teste 2" },
  ]);
  assertEquals(w.enqueued.length, 0);
});

Deno.test("envelope: connection.update sem campos de fora da lista", async () => {
  const w = world();
  await w.handler(post(JSON.stringify({
    event: "connection.update",
    instance: INSTANCE,
    sender: "5581999990000@s.whatsapp.net",
    data: { instance: INSTANCE, state: "open", wuid: "5581999990000@s.whatsapp.net", statusReason: 200, x: { a: 1 } },
  })));

  assertEquals(w.stored.map((s) => s.payload), [
    {
      event: "connection.update",
      instance: INSTANCE,
      data: { state: "open", wuid: "5581999990000@s.whatsapp.net", statusReason: 200 },
    },
  ]);
});

// corpo em pedaços de 64 KiB, contando o que foi lido e se houve cancel; endless: depois de total bytes, o corpo
// para de chegar e nunca termina; stuckCancel: o cancel nunca resolve
function streamed(total: number, contentLength?: number, secret = SECRET, endless = false, stuckCancel = false) {
  let sent = 0;
  let canceled = false;
  const stream = new ReadableStream<Uint8Array>({
    pull(c) {
      if (sent >= total) return endless ? new Promise<void>(() => {}) : c.close();
      const n = Math.min(65_536, total - sent);
      sent += n;
      c.enqueue(new Uint8Array(n).fill(0x20));
    },
    cancel() {
      canceled = true;
      if (stuckCancel) return new Promise<void>(() => {});
    },
  });
  const headers: Record<string, string> = { "x-mw-wa-secret": secret };
  if (contentLength !== undefined) headers["content-length"] = String(contentLength);
  const req = new Request("http://localhost/mw-wa-webhook", { method: "POST", headers, body: stream });
  return { req, sent: () => sent, canceled: () => canceled };
}

Deno.test("teto do corpo: 1 MiB + 1 é drenado até o fim e responde 200 sem gravar, log só com o tamanho", async () => {
  const w = world();
  const s = streamed(MAX_BODY_BYTES + 1);
  let status = 0;
  const logs = await captureLogs(async () => {
    status = (await w.handler(s.req)).status;
  });
  assertEquals(status, 200);
  assertEquals([s.sent(), s.canceled()], [MAX_BODY_BYTES + 1, false]);
  assertEquals(w.attempts(), 0);
  assert(logs.some((l) => l.includes("corpo acima do teto") && l.includes(`"tamanho":${MAX_BODY_BYTES + 1}`)));
});

Deno.test("teto do corpo: Content-Length acima de 1 MiB também drena até o fim", async () => {
  const w = world();
  const s = streamed(2 * MAX_BODY_BYTES, 2 * MAX_BODY_BYTES);
  assertEquals((await w.handler(s.req)).status, 200);
  assertEquals([s.sent(), s.canceled()], [2 * MAX_BODY_BYTES, false]);
  assertEquals(w.attempts(), 0);
});

Deno.test("drenagem sem teto de bytes: 20 MiB lidos até o fim e 200", async () => {
  const w = world();
  const s = streamed(20 * MAX_BODY_BYTES);
  assertEquals((await w.handler(s.req)).status, 200);
  assertEquals([s.sent(), s.canceled()], [20 * MAX_BODY_BYTES, false]);
  assertEquals(w.attempts(), 0);
});

Deno.test("prazo acima do teto: corpo que não termina é cancelado no prazo e responde 200", async () => {
  const w = world({ bodyDeadlineMs: 50 });
  const s = streamed(MAX_BODY_BYTES + 65_536, undefined, SECRET, true);
  const started = Date.now();
  assertEquals((await w.handler(s.req)).status, 200);
  assert(s.canceled());
  assert(Date.now() - started < 5_000);
  assertEquals(w.attempts(), 0);
});

Deno.test("prazo abaixo do teto: corpo parado responde 408 sem gravar, mesmo com o cancel que nunca resolve", async () => {
  for (const stuckCancel of [false, true]) {
    const w = world({ bodyDeadlineMs: 50 });
    const s = streamed(200_000, undefined, SECRET, true, stuckCancel);
    const started = Date.now();
    let status = 0;
    const logs = await captureLogs(async () => {
      status = (await w.handler(s.req)).status;
    });
    assertEquals(status, 408);
    assert(s.canceled());
    assert(Date.now() - started < 5_000);
    assertEquals([w.attempts(), w.enqueued.length, w.pending.length], [0, 0, 0]);
    assert(logs.some((l) => l.includes("não terminou no prazo") && l.includes('"lido":200000')));
  }
});

// o prazo é desde a entrada, não por pedaço: um corpo que manda 1 byte a cada 10 ms nunca deixa uma leitura parada
// 100 ms, e ainda assim responde no prazo
Deno.test("prazo absoluto desde a entrada: corpo que pinga sem terminar responde 408 no prazo", async () => {
  const w = world({ bodyDeadlineMs: 100 });
  let canceled = false;
  const stream = new ReadableStream<Uint8Array>({
    async pull(c) {
      await new Promise((resolve) => setTimeout(resolve, 10));
      c.enqueue(new Uint8Array([0x20]));
    },
    cancel() {
      canceled = true;
    },
  });
  const req = new Request("http://localhost/mw-wa-webhook", {
    method: "POST",
    headers: { "x-mw-wa-secret": SECRET },
    body: stream,
  });
  const started = Date.now();
  assertEquals((await w.handler(req)).status, 408);
  const took = Date.now() - started;
  assert(took >= 90 && took < 2_000, `levou ${took} ms`);
  assert(canceled);
});

Deno.test("segredo errado: 20 MiB drenados até o fim antes do 401; o que não termina é cancelado no prazo", async () => {
  const w = world();
  const big = streamed(20 * MAX_BODY_BYTES, undefined, "segredo-errado");
  assertEquals((await w.handler(big.req)).status, 401);
  assertEquals([big.sent(), big.canceled()], [20 * MAX_BODY_BYTES, false]);

  const short = world({ bodyDeadlineMs: 50 });
  const stuck = streamed(300_000, undefined, "segredo-errado", true, true);
  const started = Date.now();
  assertEquals((await short.handler(stuck.req)).status, 401);
  assert(stuck.canceled());
  assert(Date.now() - started < 5_000);
  assertEquals([w.attempts(), w.pending.length, short.attempts()], [0, 0, 0]);
});

Deno.test("corpo quebrado no meio abaixo do teto: 400 sem gravar", async () => {
  const w = world();
  let sent = false;
  const stream = new ReadableStream<Uint8Array>({
    pull(c) {
      if (!sent) {
        sent = true;
        c.enqueue(new Uint8Array(10).fill(0x20));
        return;
      }
      c.error(new TypeError(baitMessage));
    },
  });
  const req = new Request("http://localhost/mw-wa-webhook", {
    method: "POST",
    headers: { "x-mw-wa-secret": SECRET },
    body: stream,
  });
  let status = 0;
  const logs = await captureLogs(async () => {
    status = (await w.handler(req)).status;
  });
  assertEquals([status, w.attempts()], [400, 0]);
  for (const b of BAIT) assert(!logs.some((l) => l.includes(b)), `log contém ${b}`);
});

Deno.test("corpo abaixo do teto em pedaços: lido inteiro e gravado", async () => {
  const w = world();
  const pad = " ".repeat(200_000);
  const res = await w.handler(post(connection.slice(0, -1) + `,"pad":"${pad}"}`));
  assertEquals(res.status, 200);
  assertEquals(w.stored.length, 1);
  assertEquals("pad" in w.stored[0].payload, false);
});

Deno.test("método diferente de POST: 405", async () => {
  const w = world();
  const res = await w.handler(new Request("http://localhost/mw-wa-webhook"));
  assertEquals(res.status, 405);
});

// revisão da pasta do Instagram: Promise.race com a mesma promise de prazo em todas as leituras segurava cada pedaço
// lido na memória até o fim (200 MB drenados = 206 MB; aqui, 100 MB = +107 MB). 100 MB em pedaços de 64 KB, acima do
// teto e no 401: a memória viva (rss com gc() a cada 16 pedaços, medida dentro do próprio corpo) cresce menos de
// 20 MB. Sem o gc() forçado, o pico mede o atraso normal do coletor (~55 MB), não pedaço guardado: rodar com
// --v8-flags=--expose-gc
Deno.test("drenagem sem guardar pedaços: 100 MB em pedaços de 64 KB crescem a memória menos de 20 MB", async () => {
  const gc = (globalThis as { gc?: () => void }).gc;
  assert(gc, "rode com --v8-flags=--expose-gc (a medida precisa do gc() forçado)");
  const TOTAL = 100 * 1024 * 1024;
  for (const secret of [SECRET, "segredo-errado"]) {
    const w = world();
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
    const req = new Request("http://localhost/mw-wa-webhook", {
      method: "POST",
      headers: { "x-mw-wa-secret": secret },
      body: stream,
    });
    const status = (await w.handler(req)).status;
    gc();
    peak = Math.max(peak, Deno.memoryUsage().rss);
    const growthMb = (peak - before) / 1024 / 1024;
    assertEquals([status, sent], [secret === SECRET ? 200 : 401, TOTAL]);
    assert(growthMb < 20, `${secret === SECRET ? "teto" : "401"}: memória cresceu ${growthMb.toFixed(1)} MB`);
  }
});

// o storeEvent lê error.code (P0002) antes do codeOf: o getter que troca de valor chega ao codeOf já com a isca e vira
// desconhecido; o getter que lança derruba o storeEvent e o log leva só a classe do erro lançado
Deno.test("código de erro: SQLSTATE fora da lista exata e getters hostis não levam a isca ao log", async () => {
  let reads = 0;
  const flipping = {
    get code() {
      reads++;
      return reads === 1 ? "23505" : baitMessage;
    },
  };
  const throwing = {
    get code(): string {
      throw new Error(baitMessage);
    },
  };
  const cases: [unknown, string][] = [[{ code: "22000" }, "desconhecido"], [flipping, "desconhecido"], [throwing, "Error"]];
  for (const [error, code] of cases) {
    const logs = await captureLogs(async () => {
      await createWebhookHandler(depsWith({ storeEvent: () => Promise.resolve({ data: null, error }) }))(post(connection));
    });
    assert(logs.some((l) => l.includes(`"codigo":"${code}"`)), code);
    for (const b of BAIT) assert(!logs.some((l) => l.includes(b)), `log contém ${b}`);
  }
});

// ---------- B9v: voto de enquete (fase 1: linha de códigos no log; fase 2: envelope poll.vote só com o voter_hash) ----------

const POLL_ID = "3EB0ABCDEF1234567890";
const VOTER_LID = "123456789012345@lid";
const VOTER_PN = "5581999990000@s.whatsapp.net";
const OPTION = "Opção Secreta";
const QUESTION = "Pergunta Secreta";
const VOTE_AT = 1_761_000_000_000;
// nada disto pode aparecer no log nem na resposta (o grupo e as opções vão no envelope gravado; o votante, nunca)
const VOTE_BAIT = [VOTER_LID, "123456789012345", VOTER_PN, "5581999990000", "Maria", OPTION, QUESTION, TEST_GROUP,
  "120363111111111111", INSTANCE, "token-da-instancia", POLL_ID, VOTE_KEY];
// nada disto pode ir para o envelope gravado. B17: o número e o nome do votante passam a ir (decisão da dona, 30/10);
// o LID, quando há número, a pergunta, a chave e o token, nunca
const VOTER_BAIT = [VOTER_LID, "123456789012345", QUESTION, VOTE_KEY, "token-da-instancia"];

const pollVote = (vote: Record<string, unknown>, remoteJid = TEST_GROUP, messageType = "pollUpdateMessage",
  participant: string | null = VOTER_LID) =>
  JSON.stringify({
    event: "messages.upsert",
    instance: INSTANCE,
    apikey: "token-da-instancia",
    data: {
      key: { id: "VOTO1", remoteJid, fromMe: false, ...(participant === null ? {} : { participant }),
        participantAlt: VOTER_PN },
      pushName: "Maria",
      messageType,
      messageTimestamp: Math.floor(VOTE_AT / 1000),
      message: {
        pollUpdateMessage: {
          pollCreationMessageKey: { id: POLL_ID, remoteJid, fromMe: true },
          vote,
          senderTimestampMs: VOTE_AT,
          metadata: { question: QUESTION },
        },
      },
      pollUpdates: [{ name: OPTION, voters: [VOTER_LID] }],
    },
  });

// as linhas poll_vote do log, como objetos
const voteLines = (logs: string[]) =>
  logs.filter((l) => l.includes('"codigo":"poll_vote"')).map((l) => JSON.parse(l) as Record<string, unknown>);

async function hmacHex(key: string, text: string): Promise<string> {
  const k = await crypto.subtle.importKey("raw", new TextEncoder().encode(key), { name: "HMAC", hash: "SHA-256" }, false,
    ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(text)));
  return Array.from(sig, (b) => b.toString(16).padStart(2, "0")).join("");
}

Deno.test("B9v: voto decifrado: 1 linha poll_vote sim e o envelope poll.vote com o HMAC do votante, o grupo, as opções e o horário", async () => {
  const w = world();
  let res: Response | null = null;
  const logs = await captureLogs(async () => {
    res = await w.handler(post(pollVote({ encPayload: "x", encIv: "y", selectedOptions: [OPTION] })));
    await Promise.all(w.pending);
  });
  assertEquals(res!.status, 200);
  const lines = voteLines(logs);
  assertEquals(lines.length, 1);
  const { requestId, ...rest } = lines[0];
  assertMatch(String(requestId), /^[0-9a-f-]{36}$/);
  assertEquals(rest, { codigo: "poll_vote", decifrado: "sim", opcoes: 1, poll: "3EB0AB" });
  assertEquals(w.stored, [{
    eventId: `vote:${INSTANCE}:VOTO1`,
    payload: { event: "poll.vote", instance: INSTANCE, data: { poll_id: POLL_ID, group_jid: TEST_GROUP,
      voter_hash: await hmacHex(VOTE_KEY, VOTER_PN), options: [OPTION], at: VOTE_AT,
      // B17: quem votou (o número do hash, os dígitos e o pushName)
      voter_jid: VOTER_PN, voter_phone: "5581999990000", voter_name: "Maria" } },
  }]);
  assertEquals(w.wakes(), 1);
});

Deno.test("B9v: \"vazio\" grava o voto retirado (opções vazias); \"nao\" não grava nada; o mesmo votante tem o mesmo hash", async () => {
  const empty = world();
  await captureLogs(async () => {
    await empty.handler(post(pollVote({ encPayload: "x", selectedOptions: [] })));
  });
  assertEquals(empty.stored.map((s) => (s.payload.data as Record<string, unknown>).options), [[]]);
  assertEquals((empty.stored[0].payload.data as Record<string, unknown>).voter_hash, await hmacHex(VOTE_KEY, VOTER_PN));
  const none = world();
  const noneLogs = await captureLogs(async () => {
    await none.handler(post(pollVote({ encPayload: "x", encIv: "y" })));
  });
  assertEquals(voteLines(noneLogs).map((l) => l.decifrado), ["nao"]);
  assertEquals(none.stored.length, 0);
  assertEquals(none.wakes(), 0);
  assert(noneLogs.some((l) => l.includes('"motivo":"nao_decifrado"')));
});

Deno.test("B9v: sem o MW_WA_VOTE_HASH_KEY o voto é ignorado com 200 e o motivo vote_hash_key_missing; sem participant também não grava", async () => {
  const w = world({ voteHashKey: null });
  let status = 0;
  const logs = await captureLogs(async () => {
    status = (await w.handler(post(pollVote({ selectedOptions: [OPTION] })))).status;
  });
  assertEquals(status, 200);
  assertEquals(w.stored.length, 0);
  assert(logs.some((l) => l.includes('"motivo":"vote_hash_key_missing"')));
  const anon = world();
  const anonLogs = await captureLogs(async () => {
    await anon.handler(post(pollVote({ selectedOptions: [OPTION] }, TEST_GROUP, "pollUpdateMessage", null)));
  });
  assertEquals(anon.stored.length, 0);
  assert(anonLogs.some((l) => l.includes('"motivo":"sem_votante"')));
});

Deno.test("B9v: texto de grupo segue descartado como antes; outro tipo com o campo da enquete e voto em conversa privada não viram voto", async () => {
  const text = world();
  const textLogs = await captureLogs(async () => {
    await text.handler(post(message("G1", TEST_GROUP)));
  });
  assertEquals(voteLines(textLogs), []);
  assertEquals(text.stored.length, 0);
  assert(textLogs.some((l) => l.includes('"fora":"grupo"')));
  const other = world();
  const otherLogs = await captureLogs(async () => {
    await other.handler(post(pollVote({ selectedOptions: [OPTION] }, TEST_GROUP, "conversation")));
  });
  assertEquals(voteLines(otherLogs), []);
  assertEquals(other.stored.length, 0);
  const priv = world();
  const privLogs = await captureLogs(async () => {
    await priv.handler(post(pollVote({ selectedOptions: [OPTION] }, VOTER_PN)));
  });
  assertEquals(voteLines(privLogs), []);
  assert(!priv.stored.some((s) => s.payload.event === "poll.vote"));
});

Deno.test("B9v e B17: isca: o LID (com número) e a pergunta fora do envelope; nada do voto no log nem na resposta", async () => {
  for (const prefix of [PREFIX, ""]) {
    const w = world({ prefix });
    let body = "";
    const logs = await captureLogs(async () => {
      const res = await w.handler(post(pollVote({ selectedOptions: [OPTION, "Outra"] })));
      body = await res.text();
    });
    assertEquals(voteLines(logs).length, 1, `prefixo "${prefix}"`);
    assertEquals(w.stored.length, 1);
    const saved = JSON.stringify(w.stored);
    for (const b of VOTER_BAIT) assert(!saved.includes(b), `envelope contém ${b}`);
    for (const b of VOTE_BAIT) {
      assert(!logs.some((l) => l.includes(b)), `log contém ${b}`);
      assert(!body.includes(b), `resposta contém ${b}`);
    }
  }
});

Deno.test("B9v: pollVoteCodes: sim, vazio e nao; poll com os 6 primeiros caracteres", () => {
  const codes = (vote: Record<string, unknown>) => pollVoteCodes(JSON.parse(pollVote(vote)));
  assertEquals(codes({ selectedOptions: [OPTION, "Outra"] }), { decifrado: "sim", opcoes: 2, poll: "3EB0AB" });
  assertEquals(codes({ selectedOptions: [] }), { decifrado: "vazio", opcoes: 0, poll: "3EB0AB" });
  assertEquals(codes({ encPayload: "x" }), { decifrado: "nao", opcoes: 0, poll: "3EB0AB" });
});

// ---------- B9v2: o horário do voto em milissegundos, também quando a Evolution manda o Long do protobuf ----------

// o Long do protobuf como a Evolution 2.3.7 o serializa no JSON (só o messageTimestamp é convertido para número)
const longOf = (ms: number) => {
  const high = Math.floor(ms / 2 ** 32);
  const low = ms - high * 2 ** 32;
  return { low: low | 0, high, unsigned: false };
};
const voteAt = (vote: Record<string, unknown>, sender: unknown, keyId: string) => {
  const body = JSON.parse(pollVote(vote));
  body.data.key.id = keyId;
  body.data.message.pollUpdateMessage.senderTimestampMs = sender;
  return JSON.stringify(body);
};

Deno.test("B9v2: senderTimestampMs como Long ({low, high, unsigned}) vira o at em milissegundos; A e B no mesmo segundo ficam em ordem", async () => {
  const w = world();
  await captureLogs(async () => {
    await w.handler(post(voteAt({ selectedOptions: [OPTION] }, longOf(VOTE_AT + 200), "VOTOA")));
    await w.handler(post(voteAt({ selectedOptions: ["Outra"] }, longOf(VOTE_AT + 700), "VOTOB")));
  });
  assertEquals(w.stored.map((s) => (s.payload.data as Record<string, unknown>).at), [VOTE_AT + 200, VOTE_AT + 700]);
});

Deno.test("B9v2: B mais novo por milissegundos chegando antes do A mais velho: os 2 at preservam a ordem real", async () => {
  const w = world();
  await captureLogs(async () => {
    await w.handler(post(voteAt({ selectedOptions: ["Outra"] }, longOf(VOTE_AT + 700), "VOTOB")));
    await w.handler(post(voteAt({ selectedOptions: [OPTION] }, longOf(VOTE_AT + 200), "VOTOA")));
  });
  const [b, a] = w.stored.map((s) => Number((s.payload.data as Record<string, unknown>).at));
  assert(b > a, `${b} > ${a}`);
  assertEquals(b - a, 500);
});

Deno.test("B9v2: senderTimestampMs em número, em texto de dígitos ou como Long dá o mesmo at; ausente ou inválido cai no segundo do messageTimestamp", async () => {
  for (const sender of [VOTE_AT + 123, String(VOTE_AT + 123), longOf(VOTE_AT + 123),
    { ...longOf(VOTE_AT + 123), unsigned: true }]) {
    const w = world();
    await captureLogs(async () => {
      await w.handler(post(voteAt({ selectedOptions: [OPTION] }, sender, "V1")));
    });
    assertEquals((w.stored[0].payload.data as Record<string, unknown>).at, VOTE_AT + 123, JSON.stringify(sender));
  }
  for (const sender of [undefined, null, "abc", { low: "x" }, -5, 0]) {
    const w = world();
    await captureLogs(async () => {
      await w.handler(post(voteAt({ selectedOptions: [OPTION] }, sender, "V2")));
    });
    assertEquals((w.stored[0].payload.data as Record<string, unknown>).at, Math.floor(VOTE_AT / 1000) * 1000,
      JSON.stringify(sender));
  }
});

// ---------- B9v3: o votante pelo número, venha em participant ou em participantAlt; o horário em texto só se plausível ----------

// o voto com o participant e o participantAlt dados (null tira o campo)
const voteFrom = (participant: string | null, participantAlt: string | null, keyId: string) => {
  const body = JSON.parse(pollVote({ selectedOptions: [OPTION] }));
  body.data.key.id = keyId;
  delete body.data.key.participant;
  delete body.data.key.participantAlt;
  if (participant !== null) body.data.key.participant = participant;
  if (participantAlt !== null) body.data.key.participantAlt = participantAlt;
  return JSON.stringify(body);
};

Deno.test("B9v3: a mesma pessoa com LID em participant e número em participantAlt, e depois invertidos, tem o mesmo hash (o do número)", async () => {
  const w = world();
  await captureLogs(async () => {
    await w.handler(post(voteFrom(VOTER_LID, VOTER_PN, "VOTO1")));
    await w.handler(post(voteFrom(VOTER_PN, VOTER_LID, "VOTO2")));
    await w.handler(post(voteFrom("5581999990000:12@s.whatsapp.net", "123456789012345:3@lid", "VOTO3")));
  });
  const hashes = w.stored.map((s) => (s.payload.data as Record<string, unknown>).voter_hash);
  assertEquals(hashes.length, 3);
  assertEquals(new Set(hashes).size, 1);
  assertEquals(hashes[0], await hmacHex(VOTE_KEY, VOTER_PN));
  for (const b of VOTER_BAIT) assert(!JSON.stringify(w.stored).includes(b), `envelope contém ${b}`);
});

Deno.test("B9v3: sem número em nenhum dos 2 campos, vale o participant (LID) sem o sufixo de aparelho; sem participant não grava", async () => {
  const w = world();
  await captureLogs(async () => {
    await w.handler(post(voteFrom("123456789012345:3@lid", null, "VOTO1")));
  });
  assertEquals((w.stored[0].payload.data as Record<string, unknown>).voter_hash, await hmacHex(VOTE_KEY, VOTER_LID));
  const anon = world();
  const logs = await captureLogs(async () => {
    await anon.handler(post(voteFrom(null, VOTER_PN, "VOTO2")));
  });
  assertEquals(anon.stored.length, 0);
  assert(logs.some((l) => l.includes('"motivo":"sem_votante"')));
});

Deno.test("B9v3: senderTimestampMs em texto só vira o at se for inteiro seguro e num horário plausível; senão cai no segundo do messageTimestamp", async () => {
  const w = world();
  await captureLogs(async () => {
    await w.handler(post(voteAt({ selectedOptions: [OPTION] }, String(VOTE_AT + 123), "V1")));
  });
  assertEquals((w.stored[0].payload.data as Record<string, unknown>).at, VOTE_AT + 123);
  for (const sender of ["9007199254740992", "9999999999999999", "12345678901234567", "1", "0000000000005"]) {
    const x = world();
    await captureLogs(async () => {
      await x.handler(post(voteAt({ selectedOptions: [OPTION] }, sender, "V2")));
    });
    assertEquals((x.stored[0].payload.data as Record<string, unknown>).at, Math.floor(VOTE_AT / 1000) * 1000, sender);
  }
});

// ---------- B17: mensagem de grupo (envelope group.message só com quem mandou; nasce desligada) ----------

const GMSG_TEXT = "Texto Secreto do Grupo";
const groupMsg = (id: string, o: { participant?: string | null; alt?: string; fromMe?: boolean; messageType?: string;
  remoteJid?: string } = {}) =>
  JSON.stringify({
    event: "messages.upsert",
    instance: INSTANCE,
    apikey: "token-da-instancia",
    data: {
      key: { id, remoteJid: o.remoteJid ?? TEST_GROUP, fromMe: o.fromMe ?? false,
        ...(o.participant === null ? {} : { participant: o.participant ?? VOTER_LID }),
        ...(o.alt ? { participantAlt: o.alt } : {}) },
      pushName: "Maria",
      messageType: o.messageType ?? "conversation",
      message: { conversation: GMSG_TEXT, imageMessage: { caption: GMSG_TEXT, mimetype: "image/jpeg" } },
    },
  });

Deno.test("B17: mensagem de grupo com a gravação desligada, sem a dependência, com erro na leitura ou sem o prefixo: descartada como antes", async () => {
  for (const [opts, label] of [[{ groupMessages: false }, "desligada"], [{}, "sem a dependência"],
    [{ groupMessages: "erro" as const }, "erro"], [{ groupMessages: true, prefix: "" }, "sem prefixo"]] as const) {
    const w = world(opts);
    const logs = await captureLogs(async () => {
      assertEquals((await w.handler(post(groupMsg("3EB0MSG0001", { alt: VOTER_PN })))).status, 200);
    });
    assertEquals(w.stored.length, 0, label);
    assert(logs.some((l) => l.includes('"fora":"grupo"')), label);
  }
});

Deno.test("B17: ligada, o envelope group.message só com o grupo, o key.id e quem mandou (o número preferido ao LID); sem texto nem mídia", async () => {
  const w = world({ groupMessages: true });
  let body = "";
  const logs = await captureLogs(async () => {
    const res = await w.handler(post(groupMsg("3EB0MSG0001", { alt: VOTER_PN })));
    body = await res.text();
    await Promise.all(w.pending);
  });
  assertEquals(w.stored, [{
    eventId: `gmsg:${INSTANCE}:3EB0MSG0001`,
    payload: { event: "group.message", instance: INSTANCE, data: { group_jid: TEST_GROUP, message_id: "3EB0MSG0001",
      sender_jid: VOTER_PN, sender_phone: "5581999990000", sender_name: "Maria" } },
  }]);
  assertEquals(w.wakes(), 1);
  const saved = JSON.stringify(w.stored);
  for (const b of [GMSG_TEXT, "image/jpeg", "conversation", VOTER_LID, "token-da-instancia"]) {
    assert(!saved.includes(b), `envelope contém ${b}`);
  }
  for (const b of [GMSG_TEXT, "5581999990000", "Maria", VOTER_LID, TEST_GROUP, "token-da-instancia"]) {
    assert(!logs.some((l) => l.includes(b)), `log contém ${b}`);
    assert(!body.includes(b), `resposta contém ${b}`);
  }
});

Deno.test("B17: o mesmo key.id 2 vezes é 1 evento; só LID vai sem telefone; sem remetente, da conta, de sistema ou fora do formato não grava", async () => {
  const w = world({ groupMessages: true });
  await captureLogs(async () => {
    await w.handler(post(groupMsg("3EB0MSG0002", { alt: VOTER_PN })));
    await w.handler(post(groupMsg("3EB0MSG0002", { alt: VOTER_PN })));
    await w.handler(post(groupMsg("3EB0MSG0003", { participant: "123456789012345:7@lid" })));
  });
  assertEquals(w.stored.length, 2);
  assertEquals(w.wakes(), 2);
  assertEquals(w.stored[1].payload.data, { group_jid: TEST_GROUP, message_id: "3EB0MSG0003", sender_jid: VOTER_LID,
    sender_name: "Maria" });
  const skips: [string, string][] = [];
  for (const [msg, why] of [
    [groupMsg("3EB0MSG0004", { participant: null }), "sem_remetente"],
    [groupMsg("3EB0MSG0005", { fromMe: true, alt: VOTER_PN }), "grupo"],
    [groupMsg("3EB0MSG0006", { messageType: "protocolMessage", alt: VOTER_PN }), "grupo"],
    [groupMsg("curto", { alt: VOTER_PN }), "grupo"],
  ] as const) {
    const x = world({ groupMessages: true });
    const logs = await captureLogs(async () => {
      await x.handler(post(msg));
    });
    assertEquals(x.stored.length, 0, why);
    skips.push([why, logs.some((l) => l.includes(`"fora":"${why}"`)) ? "ok" : "sem log"]);
  }
  assertEquals(skips.map((s) => s[1]), ["ok", "ok", "ok", "ok"]);
  // mensagem privada segue o caminho de sempre (o envelope antigo pela lista permitida)
  const priv = world({ groupMessages: true });
  await captureLogs(async () => {
    await priv.handler(post(message("PRIV1")));
  });
  assert(!priv.stored.some((s) => s.payload.event === "group.message"));
});

// L.38: conta liberada pela Wolf. Testes de mensagem privada, status de entrega e P0002 vindo de mensagem restaurados
// (a B4.2c2 os trocou por connection.update e groups.upsert), agora com a conta liberada e o envelope mínimo
Deno.test("L.38: liberada, mensagem nova grava pela chave (msg:instância:id), sem apikey nem texto, e acorda o worker 1 vez", async () => {
  for (const prefix of [PREFIX, ""]) {
    const w = world({ prefix, released: true });
    const res = await w.handler(post(message("M1")));
    await Promise.all(w.pending);
    assertEquals(res.status, 200);
    assertEquals(w.stored.length, 1, prefix);
    assertEquals(w.stored[0].eventId, `msg:${INSTANCE}:M1`);
    assertEquals(w.stored[0].payload, { event: "messages.upsert", instance: INSTANCE,
      data: { key: { id: "M1", remoteJid: "5581999990000@s.whatsapp.net", fromMe: false }, pushName: "Maria" } });
    assertEquals(w.wakes(), 1);
  }
});

Deno.test("L.38: liberada, envio e status de entrega gravados com a chave deles; reenvio não duplica", async () => {
  const w = world({ released: true });
  const ack = JSON.stringify({
    event: "messages.update",
    instance: INSTANCE,
    data: { keyId: "M2", remoteJid: "5581999990000@s.whatsapp.net", fromMe: true, status: "READ", extra: "isca" },
  });
  for (const body of [message("M2", undefined, "send.message"), ack, ack]) {
    assertEquals((await w.handler(post(body))).status, 200);
  }
  assertEquals(w.stored.map((s) => s.eventId), [`msg:${INSTANCE}:M2`, `ack:${INSTANCE}:M2:READ`]);
  assertEquals(w.stored[1].payload.data, { keyId: "M2", status: "READ", remoteJid: "5581999990000@s.whatsapp.net" });
});

Deno.test("L.38: liberada, mensagem de instância sem conta (P0002 do banco) responde 200 sem acordar o worker", async () => {
  const w = world({ released: true, dbError: { code: "P0002", message: "store_wa_webhook_event: instância desconhecida" } });
  const res = await w.handler(post(message("M1")));
  await Promise.all(w.pending);
  assertEquals([res.status, w.attempts(), w.stored.length, w.wakes()], [200, 1, 0, 0]);
});

Deno.test("L.38: liberada, groups.upsert com todos os grupos (id e subject) e participante gravado com o envelope", async () => {
  for (const prefix of ["", PREFIX]) {
    const w = world({ prefix, released: true });
    await w.handler(post(groupsUpsert({ id: TEST_GROUP, subject: "MW teste 1" }, { id: REAL_GROUP, subject: "Grupo Real" })));
    const part = JSON.stringify({
      event: "group-participants.update",
      instance: INSTANCE,
      data: { id: REAL_GROUP, action: "add", author: "5581988887777@s.whatsapp.net", extra: "isca",
        participants: [{ id: "123@lid", phoneNumber: "5581999990000@s.whatsapp.net", admin: null, imgUrl: "isca" },
          "5581977776666@s.whatsapp.net"],
        participantsData: [{ jid: { id: "123@lid", phoneNumber: "5581999990000@s.whatsapp.net", name: "Maria" } }, "x"] },
    });
    await w.handler(post(part));
    assertEquals(w.enqueued.length, 0);
    assertEquals(w.stored.length, 2);
    assertEquals(w.stored[0].payload.data, [{ id: TEST_GROUP, subject: "MW teste 1" }, { id: REAL_GROUP, subject: "Grupo Real" }]);
    assertEquals(w.stored[1].payload.data, { id: REAL_GROUP, action: "add", author: "5581988887777@s.whatsapp.net",
      participants: [{ id: "123@lid", phoneNumber: "5581999990000@s.whatsapp.net", admin: null },
        "5581977776666@s.whatsapp.net"],
      participantsData: [{ jid: { id: "123@lid", phoneNumber: "5581999990000@s.whatsapp.net" } }] });
    assert(!JSON.stringify(w.stored).includes("isca") && !JSON.stringify(w.stored).includes("Maria"));
  }
});

Deno.test("L.38: desligada, sem a dependência ou com erro na leitura: o filtro de prova de antes (com e sem o prefixo)", async () => {
  for (const released of [false, "erro", undefined] as const) {
    const w = world({ released });
    await w.handler(post(message("M1")));
    await w.handler(post(groupsUpsert({ id: TEST_GROUP, subject: "MW teste 1" }, { id: REAL_GROUP, subject: "Grupo Real" })));
    await w.handler(post(participants(REAL_GROUP)));
    assertEquals(w.stored.length, 1, String(released));
    assertEquals((w.stored[0].payload.data as { id: string }[]).map((g) => g.id), [TEST_GROUP]);
    assertEquals(w.enqueued.map((e) => e[1]), [REAL_GROUP]);
    const off = world({ prefix: "", released });
    await off.handler(post(message("M1")));
    await off.handler(post(groupsUpsert({ id: TEST_GROUP, subject: "MW teste 1" })));
    await off.handler(post(connection));
    assertEquals(off.stored.map((s) => s.payload.event), ["connection.update"], String(released));
  }
});

Deno.test("L.38: liberação desligada no meio volta a filtrar no evento seguinte", async () => {
  let on = true;
  const w = world({ prefix: "", released: () => on });
  await w.handler(post(message("M1")));
  on = false;
  await w.handler(post(message("M2")));
  await w.handler(post(groupsUpsert({ id: REAL_GROUP, subject: "Grupo Real" })));
  assertEquals(w.stored.map((s) => s.eventId), [`msg:${INSTANCE}:M1`]);
});

Deno.test("L.38: liberada, a mensagem de grupo segue desligada pela B17a; connection.update não lê a liberação", async () => {
  let reads = 0;
  const w = world({ prefix: "", released: () => (reads++, true) });
  const groupText = JSON.stringify({ event: "messages.upsert", instance: INSTANCE, data: { key: { id: "ABCDEF1",
    remoteJid: TEST_GROUP, participant: "5581999990000@s.whatsapp.net", fromMe: false }, message: { conversation: "oi" } } });
  await w.handler(post(groupText));
  await w.handler(post(connection));
  assertEquals(w.stored.map((s) => s.payload.event), ["connection.update"]);
  assertEquals(reads, 0);
});
