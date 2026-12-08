// deno test supabase/functions/mw-wa-worker/send.test.ts (sem rede: Evolution, banco e Storage simulados)
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1";
import { classifySend, MEDIA_BUCKET, sendGroup, type SendIO, type SendOutcome, SIGNED_URL_SECONDS } from "./send.ts";

const WS = "11111111-1111-4111-8111-111111111111";
const ACC = "22222222-2222-4222-8222-222222222222";
const BC = "33333333-3333-4333-8333-333333333333";
const GID = "44444444-4444-4444-8444-444444444444";
const TOKEN = "55555555-5555-4555-8555-555555555555";
const INSTANCE = `mw-${ACC}`;
const JID = "120363111111111111@g.us";
const PHONE = "5500912345678";
const SIGNED = "https://x.supabase.co/storage/v1/object/sign/mw-flow-assets/w/a.png?token=SEGREDO-URL";
const KEY_ID = "3EB0AAAABBBBCCCCDDDD";
const TEXT = `Oi @todos, liguem ${PHONE}`;
const FILE = "contrato-maria-silva.pdf";
const EVO_KEY = "CHAVE-EVO-de-teste";
// nada disto pode aparecer em log, last_error, error_detail ou motivo de devolução
const SECRETS = [PHONE, JID, "120363111111111111", SIGNED, "SEGREDO-URL", KEY_ID, TEXT, FILE, "Grupo Secreto", EVO_KEY,
  INSTANCE, "@s.whatsapp.net", "@lid"];

type Reply = { status: number; body?: unknown; raw?: string } | "rede" | "prazo";
type Opts = {
  claim?: Record<string, unknown> | null;
  // B1: uma claim por execução, na ordem (a 2ª execução do mesmo envio)
  claims?: Record<string, unknown>[];
  evo?: Partial<Record<"connectionState" | "findGroupInfos" | "sendText" | "sendMedia" | "sendWhatsAppAudio" | "sendPoll",
    Reply[]>>;
  // RPC que lança (banco), pelo nome; outcomeThrows: a apply_wa_group_send_outcome lança
  throws?: string[];
  signed?: string | null | "throw";
  attempts?: number;
  maxAttempts?: number;
  account?: { id: string; evolution_instance: string | null };
  // B4.2a2d: o que sobra da invocação (fixo; os testes do relógio acumulado ficam em budget.test.ts)
  left?: number;
  // B11: resposta da register_wa_links_named (B39) pelos links pedidos (padrão: 1 código e 1 caminho por link)
  links?: (urls: string[]) => unknown;
};
type Media = { type: string; mime: string; file_name: string | null; bucket: string; path: string };

const claimed = (extra: Record<string, unknown> = {}) => ({
  result: "claimed", broadcast_id: BC, group_id: GID, group_jid: JID, text: TEXT, mention_all: true, media: null,
  attempt_token: TOKEN, parts: [{ send_id: 10, part: "text" }], next_at: "2026-10-16T12:00:00Z", gate: "test",
  mention_mode: "mentionsEveryOne", audio_mode: "sendWhatsAppAudio", ...extra,
});
const media = (type: string, mime: string, name: string | null = FILE): Media => ({
  type, mime, file_name: name, bucket: MEDIA_BUCKET, path: `${WS}/66666666-6666-4666-8666-666666666666.bin`,
});
const sentBody = { key: { remoteJid: JID, fromMe: true, id: KEY_ID, participant: `${PHONE}@s.whatsapp.net` },
  status: "PENDING", message: { conversation: TEXT } };
const openBody = { instance: { instanceName: INSTANCE, state: "open" } };
const infoBody = (subject = "MW teste 1", id = JID) => ({ id, subject, participants: [{ id: `${PHONE}@s.whatsapp.net` }] });

function setup(o: Opts = {}) {
  const rpcs: { fn: string; args: Record<string, unknown> }[] = [];
  const evoCalls: { route: string; body: Record<string, unknown> | null }[] = [];
  const logs: string[] = [];
  const signedCalls: unknown[][] = [];
  const evo = { connectionState: [{ status: 200, body: openBody }], findGroupInfos: [{ status: 200, body: infoBody() }],
    sendText: [{ status: 201, body: sentBody }], sendMedia: [{ status: 201, body: sentBody }],
    sendWhatsAppAudio: [{ status: 201, body: sentBody }], sendPoll: [{ status: 201, body: sentBody }],
    ...o.evo } as Record<string, Reply[]>;
  const io: SendIO = {
    requestId: "req-1",
    rpc(fn, args) {
      rpcs.push({ fn, args });
      if (o.throws?.includes(fn)) return Promise.reject(new Error(`banco caiu ${PHONE} ${JID}`));
      if (fn === "claim_wa_group_send") {
        if (o.claims) return Promise.resolve(o.claims.shift() ?? { result: "empty" });
        return Promise.resolve(o.claim === undefined ? claimed() : o.claim);
      }
      if (fn === "release_wa_group_send") return Promise.resolve("released");
      if (fn === "apply_wa_group_send_outcome") return Promise.resolve(args.p_outcome);
      if (fn === "mark_wa_group_out_of_filter") return Promise.resolve(true);
      if (fn === "register_wa_links_named") {
        const asked = args.p_urls as string[];
        return Promise.resolve(o.links ? o.links(asked)
          : asked.map((_, i) => ({ code: `Code00000${i + 1}`, caminho: `loja/link-${i + 1}` })));
      }
      return Promise.reject(new Error(`rpc ${fn} inesperada`));
    },
    evolution: {
      url: "https://evo.exemplo.com",
      apiKey: EVO_KEY,
      timeoutMs: 50,
      fetch: (input, init) => {
        const url = String(input);
        const route = ["connectionState", "findGroupInfos", "sendText", "sendMedia", "sendWhatsAppAudio", "sendPoll"]
          .find((r) => url.includes(`/${r}/`)) ?? "?";
        assertEquals((init?.headers as Record<string, string>).apikey, EVO_KEY);
        evoCalls.push({ route, body: init?.body ? JSON.parse(String(init.body)) : null });
        const reply = evo[route]?.shift() ?? { status: 500 };
        if (reply === "rede") return Promise.reject(new TypeError(`rede ${JID}`));
        if (reply === "prazo") {
          const signal = init?.signal as AbortSignal;
          return new Promise((_r, reject) => signal.addEventListener("abort", () => reject(signal.reason)));
        }
        return Promise.resolve(new Response(reply.raw ?? JSON.stringify(reply.body ?? {}), { status: reply.status }));
      },
    },
    signedUrl(bucket, path, seconds) {
      signedCalls.push([bucket, path, seconds]);
      if (o.signed === "throw") return Promise.reject(new Error(`storage caiu ${SIGNED}`));
      return Promise.resolve(o.signed === undefined ? SIGNED : o.signed);
    },
    log: (level, entry) => logs.push(`${level} ${JSON.stringify(entry)}`),
    left: () => o.left ?? 140_000,
    now: () => 0,
  };
  const job = { id: 7, workspace_id: WS, claim_token: "tok", attempts: o.attempts ?? 1, max_attempts: o.maxAttempts ?? 5 };
  const account = o.account ?? { id: ACC, evolution_instance: INSTANCE };
  const run = () => sendGroup(io, job, account);
  const fns = () => rpcs.map((r) => r.fn);
  const outcomes = () => rpcs.filter((r) => r.fn === "apply_wa_group_send_outcome").map((r) => r.args);
  const releases = () => rpcs.filter((r) => r.fn === "release_wa_group_send").map((r) => r.args);
  const sends = () => evoCalls.filter((c) => c.route.startsWith("send"));
  return { run, rpcs, fns, outcomes, releases, sends, evoCalls, logs, signedCalls };
}

// [ok, retry] de um resultado (reagendado não tem ok)
const okRetry = (o: SendOutcome) => "ok" in o ? [o.ok, "retry" in o ? o.retry : undefined] : ["reagendado"];

function noSecrets(t: ReturnType<typeof setup>, out?: SendOutcome) {
  const texts = [...t.logs, JSON.stringify(out ?? {}),
    ...t.outcomes().map((a) => String(a.p_error_detail ?? "")), ...t.releases().map((a) => JSON.stringify(a))];
  for (const s of SECRETS) for (const x of texts) assert(!x.includes(s), `vazou ${s}: ${x.slice(0, 160)}`);
}

Deno.test("texto com marcar todos no gate test: estado, nome atual, sendText com mentionsAll e \" @all\" e sent com o key.id", async () => {
  const t = setup();
  const out = await t.run();
  assertEquals(out, { ok: true, note: "enviado 1 de 1" });
  assertEquals(t.evoCalls.map((c) => c.route), ["connectionState", "findGroupInfos", "sendText"]);
  assertEquals(t.sends()[0].body, { number: JID, text: `${TEXT} @all`, mentionsAll: true });
  assertEquals(t.outcomes(), [{ p_send_id: 10, p_attempt_token: TOKEN, p_outcome: "sent", p_provider_message_id: KEY_ID,
    p_error_code: null, p_error_detail: null }]);
  assertEquals(t.releases(), []);
  noSecrets(t, out);
});

Deno.test("modos: o mention_mode não muda a menção (B1: sempre mentionsAll); sem menção sem campo; sem modos (banco antigo) os padrões; gate open sem nome", async () => {
  const a = setup({ claim: claimed({ mention_mode: "everyOne" }) });
  await a.run();
  assertEquals(a.sends()[0].body, { number: JID, text: `${TEXT} @all`, mentionsAll: true });
  const b = setup({ claim: claimed({ mention_all: false }) });
  await b.run();
  assertEquals(b.sends()[0].body, { number: JID, text: TEXT });
  const old = claimed();
  delete (old as Record<string, unknown>).mention_mode;
  delete (old as Record<string, unknown>).audio_mode;
  delete (old as Record<string, unknown>).gate;
  const c = setup({ claim: old });
  await c.run();
  // sem o gate no claim confere o nome atual, como no test
  assertEquals(c.evoCalls.map((x) => x.route), ["connectionState", "findGroupInfos", "sendText"]);
  assertEquals(c.sends()[0].body, { number: JID, text: `${TEXT} @all`, mentionsAll: true });
  const d = setup({ claim: claimed({ gate: "open" }) });
  await d.run();
  assertEquals(d.evoCalls.map((x) => x.route), ["connectionState", "sendText"]);
});

Deno.test("mídia: URL assinada de 10 min do mw-flow-assets; imagem, vídeo e PDF com legenda e menção; áudio pelas duas rotas", async () => {
  for (const [type, mime] of [["image", "image/png"], ["video", "video/mp4"], ["document", "application/pdf"]]) {
    const t = setup({ claim: claimed({ media: media(type, mime), parts: [{ send_id: 11, part: "media" }] }) });
    assertEquals(await t.run(), { ok: true, note: "enviado 1 de 1" });
    assertEquals(t.signedCalls, [[MEDIA_BUCKET, `${WS}/66666666-6666-4666-8666-666666666666.bin`, SIGNED_URL_SECONDS]]);
    assertEquals(SIGNED_URL_SECONDS, 600);
    assertEquals(t.sends(), [{ route: "sendMedia", body: { number: JID, mediatype: type, mimetype: mime, media: SIGNED,
      fileName: FILE, caption: `${TEXT} @all`, mentionsAll: true } }]);
    noSecrets(t);
  }
  // áudio com texto: media e depois text; rota pelo audio_mode
  const a = setup({ claim: claimed({ media: media("audio", "audio/mp4", null),
    parts: [{ send_id: 12, part: "text" }, { send_id: 11, part: "media" }] }) });
  assertEquals(await a.run(), { ok: true, note: "enviado 2 de 2" });
  assertEquals(a.sends(), [
    { route: "sendWhatsAppAudio", body: { number: JID, audio: SIGNED } },
    { route: "sendText", body: { number: JID, text: `${TEXT} @all`, mentionsAll: true } },
  ]);
  assertEquals(a.outcomes().map((x) => [x.p_send_id, x.p_outcome]), [[11, "sent"], [12, "sent"]]);
  const b = setup({ claim: claimed({ media: media("audio", "audio/aac", null), mention_all: false, text: null,
    audio_mode: "sendMedia", parts: [{ send_id: 11, part: "media" }] }) });
  await b.run();
  assertEquals(b.sends(), [{ route: "sendMedia", body: { number: JID, mediatype: "audio", mimetype: "audio/aac",
    media: SIGNED, fileName: "arquivo" } }]);
});

Deno.test("tabela do envio: 2xx sem key.id, corpo inválido, rede, prazo e 5xx viram unknown not_confirmed, sem devolver", async () => {
  const casos: [Reply, string][] = [
    [{ status: 201, body: { status: "PENDING" } }, "2xx sem key.id"],
    [{ status: 200, body: { key: { id: "x" } } }, "2xx sem key.id"],
    [{ status: 201, raw: "<html>ok</html>" }, "2xx sem key.id"],
    ["rede", "rede"],
    ["prazo", "prazo"],
    [{ status: 500 }, "5xx"],
    [{ status: 502, body: { message: `falhou ${PHONE}` } }, "5xx"],
    [{ status: 504 }, "5xx"],
  ];
  for (const [reply, why] of casos) {
    const t = setup({ evo: { sendText: [reply] } });
    const out = await t.run();
    assertEquals(out, { ok: true, note: "unknown (not_confirmed) na parte text" }, why);
    const [o] = t.outcomes();
    assertEquals([o.p_outcome, o.p_error_code, o.p_provider_message_id], ["unknown", "not_confirmed", null], why);
    assert(String(o.p_error_detail).endsWith(`(${why})`), String(o.p_error_detail));
    // nunca reenviado: uma chamada de envio e nenhuma devolução
    assertEquals([t.sends().length, t.releases().length], [1, 0], why);
    noSecrets(t, out);
  }
});

Deno.test("tabela do envio: 429 devolve rate_limited, 401 e 403 provider_error (pausa), 404 account_disconnected", async () => {
  const casos: [number, string, SendOutcome][] = [
    [429, "rate_limited", { ok: true, note: "Evolution sendText: HTTP 429; de novo em pelo menos 5 min" }],
    [401, "provider_error", { ok: false, retry: false, error: "Evolution sendText: HTTP 401; disparo pausado" }],
    [403, "provider_error", { ok: false, retry: false, error: "Evolution sendText: HTTP 403; disparo pausado" }],
    [404, "account_disconnected", { ok: true, note: "Evolution sendText: HTTP 404; disparos da conta pausados" }],
  ];
  for (const [status, reason, expected] of casos) {
    const t = setup({ evo: { sendText: [{ status }] } });
    assertEquals(await t.run(), expected);
    assertEquals(t.releases(), [{ p_send_id: 10, p_attempt_token: TOKEN, p_reason: reason }]);
    assertEquals(t.outcomes(), []);
  }
});

Deno.test("tabela do envio: 4xx pelo trecho da mensagem (not_admin, not_member, media_invalid só na mídia) ou provider_error", async () => {
  const casos: [string, "text" | "media", number, unknown, string][] = [
    ["not-authorized", "text", 400, { status: 400, error: "Bad Request", response: { message: ["not-authorized"] } }, "not_admin"],
    ["forbidden", "text", 400, { response: { message: "forbidden" } }, "not_member"],
    ["not a participant", "text", 400, { message: "You are not a participant" }, "not_member"],
    ["item-not-found", "text", 400, { response: { message: [["item-not-found"]] } }, "not_member"],
    ["mídia", "media", 400, { response: { message: ["Owned media must be a url or base64"] } }, "media_invalid"],
    ["mimetype na parte text", "text", 400, { response: { message: ["invalid mimetype"] } }, "provider_error"],
    ["400 qualquer", "text", 400, { response: { message: [`erro com ${PHONE} e ${JID}`] } }, "provider_error"],
    ["422", "text", 422, {}, "provider_error"],
  ];
  for (const [nome, part, status, body, code] of casos) {
    const claim = part === "media"
      ? claimed({ media: media("image", "image/png"), parts: [{ send_id: 11, part: "media" }] })
      : claimed();
    const route = part === "media" ? "sendMedia" : "sendText";
    const t = setup({ claim, evo: { [route]: [{ status, body }] } });
    const out = await t.run();
    assertEquals(out, { ok: true, note: `failed (${code}) na parte ${part}` }, nome);
    const [o] = t.outcomes();
    assertEquals([o.p_outcome, o.p_error_code], ["failed", code], nome);
    assertEquals(o.p_error_detail, `Evolution ${route}: HTTP ${status} (${code})`, nome);
    noSecrets(t, out);
  }
});

Deno.test("classifySend: 5xx nunca é failed nem devolução", () => {
  for (const status of [500, 501, 502, 503, 504, 599]) {
    assertEquals(classifySend({ status, body: { response: { message: ["forbidden"] } }, ms: 1 }, "text").kind, "unknown");
  }
  assertEquals(classifySend(null, "media"), { kind: "unknown", why: "exceção na chamada" });
});

Deno.test("antes do envio: estado, nome atual e URL; nada é enviado e as partes voltam com o motivo", async () => {
  const casos: [Opts, string, SendOutcome][] = [
    [{ evo: { connectionState: [{ status: 404 }] } }, "account_disconnected",
      { ok: true, note: "Evolution connectionState: HTTP 404; disparos da conta pausados" }],
    [{ evo: { connectionState: [{ status: 200, body: { instance: { instanceName: INSTANCE, state: "close" } } }] } },
      "account_disconnected", { ok: true, note: "Evolution connectionState: close; disparos da conta pausados" }],
    [{ evo: { connectionState: [{ status: 200, body: { instance: { instanceName: "mw-outra", state: "open" } } }] } },
      "provider_error", { ok: false, retry: false,
        error: "Evolution connectionState: outra instância ou fora do formato; disparo pausado" }],
    [{ evo: { connectionState: [{ status: 429 }] } }, "rate_limited",
      { ok: true, note: "Evolution connectionState: HTTP 429; de novo em pelo menos 5 min" }],
    [{ evo: { connectionState: [{ status: 401 }] } }, "provider_error",
      { ok: false, retry: false, error: "Evolution connectionState: HTTP 401; disparo pausado" }],
    [{ evo: { connectionState: [{ status: 500 }] } }, "retry",
      { ok: false, retry: true, error: "Evolution connectionState: HTTP 500" }],
    [{ evo: { connectionState: ["rede"] } }, "retry", { ok: false, retry: true, error: "" }],
    [{ evo: { connectionState: ["prazo"] } }, "retry", { ok: false, retry: true, error: "" }],
    [{ evo: { findGroupInfos: [{ status: 200, body: infoBody("MW teste 1", "999@g.us") }] } }, "provider_error",
      { ok: false, retry: false, error: "Evolution findGroupInfos: outro grupo ou fora do formato; disparo pausado" }],
    [{ evo: { findGroupInfos: [{ status: 502 }] } }, "retry",
      { ok: false, retry: true, error: "Evolution findGroupInfos: HTTP 502" }],
    [{ account: { id: ACC, evolution_instance: "outra-instancia" } }, "provider_error",
      { ok: false, retry: false, error: "instância fora do prefixo mw-; disparo pausado" }],
  ];
  for (const [opts, reason, expected] of casos) {
    const t = setup(opts);
    const out = await t.run();
    if ("error" in expected && expected.error === "") {
      assertEquals(okRetry(out), [false, true]);
    } else assertEquals(out, expected, reason);
    assertEquals(t.sends(), [], reason);
    assertEquals(t.releases(), [{ p_send_id: 10, p_attempt_token: TOKEN, p_reason: reason }], reason);
    assertEquals(t.outcomes(), []);
    noSecrets(t, out);
  }
});

Deno.test("nome atual fora de MW teste (gate test): zera o nome em cache, devolve e não envia", async () => {
  const t = setup({ evo: { findGroupInfos: [{ status: 200, body: infoBody("Grupo Secreto") }] } });
  const out = await t.run();
  assertEquals(out, { ok: true, note: "grupo fora de MW teste pelo nome atual; nada enviado" });
  assertEquals(t.fns(), ["claim_wa_group_send", "mark_wa_group_out_of_filter", "release_wa_group_send"]);
  assertEquals(t.rpcs[1].args, { p_group_id: GID, p_workspace_id: WS });
  assertEquals(t.releases()[0].p_reason, "retry");
  assertEquals(t.sends(), []);
  noSecrets(t, out);
});

Deno.test("URL assinada: nula, sem https ou com exceção devolve (retry) sem enviar; bucket de fora pausa", async () => {
  const mediaClaim = claimed({ media: media("image", "image/png"), parts: [{ send_id: 11, part: "media" }] });
  for (const signed of [null, "http://x/sem-tls", "throw"] as const) {
    const t = setup({ claim: mediaClaim, signed });
    const out = await t.run();
    assertEquals(okRetry(out), [false, true], String(signed));
    assertEquals(t.releases(), [{ p_send_id: 11, p_attempt_token: TOKEN, p_reason: "retry" }]);
    assertEquals(t.sends(), []);
    noSecrets(t, out);
  }
  const t = setup({ claim: claimed({ media: { ...media("image", "image/png"), bucket: "outro" },
    parts: [{ send_id: 11, part: "media" }] }) });
  await t.run();
  assertEquals([t.releases()[0].p_reason, t.signedCalls.length, t.sends().length], ["provider_error", 0, 0]);
});

Deno.test("última tentativa do job: a falha passageira pausa o disparo (provider_error) e o job não repete", async () => {
  const t = setup({ attempts: 5, maxAttempts: 5, evo: { connectionState: [{ status: 503 }] } });
  assertEquals(await t.run(), { ok: false, retry: false,
    error: "Evolution connectionState: HTTP 503; tentativas acabaram, disparo pausado" });
  assertEquals(t.releases()[0].p_reason, "provider_error");
});

Deno.test("claim sem envio: not_owner, gate_closed, empty, no_account e account_disconnected terminam ok; wait reagenda", async () => {
  for (const result of ["not_owner", "gate_closed", "empty", "no_account", "account_disconnected"]) {
    const t = setup({ claim: { result } });
    assertEquals(await t.run(), { ok: true, note: `claim ${result}` });
    assertEquals([t.evoCalls.length, t.fns().length], [0, 1]);
  }
  for (const result of ["wait", "daily_limit"]) {
    const t = setup({ claim: { result, next_at: "2026-10-16T12:00:00Z" } });
    assertEquals(await t.run(), { rescheduleAt: new Date("2026-10-16T12:00:00Z"), note: `claim ${result}` });
  }
});

Deno.test("claim fora do formato: sem token ou partes não há o que devolver; conteúdo ou modo inválido devolve e pausa", async () => {
  for (const claim of [null, { result: "outro" }, claimed({ attempt_token: "x" }), claimed({ parts: [] }),
    claimed({ parts: [{ send_id: 10, part: "text" }, { send_id: 11, part: "text" }] }),
    claimed({ parts: [{ send_id: "10", part: "text" }] })]) {
    const t = setup({ claim });
    assertEquals(await t.run(), { ok: false, retry: true, error: "claim_wa_group_send: resposta fora do formato" });
    assertEquals([t.evoCalls.length, t.releases().length], [0, 0]);
  }
  for (const claim of [claimed({ group_jid: `${PHONE}@s.whatsapp.net` }), claimed({ text: null }),
    claimed({ media: media("image", "image/png"), parts: [{ send_id: 10, part: "text" }, { send_id: 11, part: "media" }] }),
    claimed({ mention_mode: "todos" }), claimed({ audio_mode: "ptt" }), claimed({ gate: "closed" }),
    claimed({ broadcast_id: "x" })]) {
    const t = setup({ claim });
    const out = await t.run();
    assertEquals(okRetry(out), [false, false]);
    assertEquals(t.releases().map((r) => r.p_reason), ["provider_error"]);
    assertEquals(t.evoCalls, []);
    noSecrets(t, out);
  }
});

Deno.test("duas partes: mídia unknown ou failed não leva o texto; o texto volta para pending (retry), nunca a mídia", async () => {
  const audio = claimed({ media: media("audio", "audio/mp4"), parts: [{ send_id: 11, part: "media" }, { send_id: 12, part: "text" }] });
  const u = setup({ claim: audio, evo: { sendWhatsAppAudio: ["prazo"] } });
  assertEquals(await u.run(), { ok: true, note: "unknown (not_confirmed) na parte media" });
  assertEquals(u.sends().map((s) => s.route), ["sendWhatsAppAudio"]);
  assertEquals(u.outcomes().map((o) => [o.p_send_id, o.p_outcome]), [[11, "unknown"]]);
  assertEquals(u.releases(), [{ p_send_id: 12, p_attempt_token: TOKEN, p_reason: "retry" }]);
  const f = setup({ claim: audio, evo: { sendWhatsAppAudio: [{ status: 400, body: { response: { message: ["Owned media must be a url"] } } }] } });
  assertEquals(await f.run(), { ok: true, note: "failed (media_invalid) na parte media" });
  assertEquals(f.releases().map((r) => r.p_send_id), [12]);
});

Deno.test("exceção em cada dependência: banco antes do envio sobe sem enviar; Storage e Evolution antes devolvem; depois do envio, nunca devolve", async () => {
  // banco: claim lança → sobe para o worker (job com retry), nada chamado na Evolution
  const a = setup({ throws: ["claim_wa_group_send"] });
  await assertRejects(() => a.run());
  assertEquals(a.evoCalls, []);
  // banco: a devolução lança (estado 500) → sobe, nada enviado
  const b = setup({ throws: ["release_wa_group_send"], evo: { connectionState: [{ status: 500 }] } });
  await assertRejects(() => b.run());
  assertEquals(b.sends(), []);
  // Evolution: rede no estado → devolve (retry) sem enviar
  const c = setup({ evo: { connectionState: ["rede"] } });
  await c.run();
  assertEquals([c.sends().length, c.releases()[0].p_reason], [0, "retry"]);
  // Evolution: rede no envio → unknown (pode ter saído), sem devolver
  const d = setup({ evo: { sendText: ["rede"] } });
  await d.run();
  assertEquals([d.outcomes()[0].p_outcome, d.releases().length], ["unknown", 0]);
  // banco depois do envio (201): o resultado não grava → sobe, sem devolver e sem segundo envio; as partes ficam sending
  // e viram unknown em 2 min (enqueue_wa_group_sends)
  const e = setup({ throws: ["apply_wa_group_send_outcome"] });
  await assertRejects(() => e.run());
  assertEquals([e.sends().length, e.releases().length], [1, 0]);
  // Storage: exceção na URL → devolve (retry) sem enviar
  const f = setup({ signed: "throw", claim: claimed({ media: media("image", "image/png"), parts: [{ send_id: 11, part: "media" }] }) });
  await f.run();
  assertEquals([f.sends().length, f.releases()[0].p_reason], [0, "retry"]);
  for (const t of [c, d, f]) noSecrets(t);
});

Deno.test("isca: log, last_error, error_detail e devolução sem telefone, JID, URL assinada, key.id, texto, nome de arquivo ou chave", async () => {
  const rounds: Opts[] = [
    { claim: claimed({ media: media("document", "application/pdf"), parts: [{ send_id: 11, part: "media" }] }) },
    { claim: claimed({ media: media("audio", "audio/mp4"), parts: [{ send_id: 11, part: "media" }, { send_id: 12, part: "text" }] }) },
    { evo: { sendText: [{ status: 400, body: { response: { message: [`${PHONE} ${JID} ${SIGNED}`] } } }] } },
    { evo: { sendText: [{ status: 500, body: { message: KEY_ID } }] } },
    { evo: { connectionState: [{ status: 200, body: { instance: { instanceName: JID, state: "open" } } }] } },
  ];
  for (const o of rounds) {
    const t = setup(o);
    const out = await t.run();
    assert(t.logs.length > 0);
    noSecrets(t, out);
  }
});

Deno.test("B4.2a2d: resposta do envio acima do teto vira unknown (pode ter saído), sem devolver e sem nada do corpo", async () => {
  const t = setup({ evo: { sendText: [{ status: 201, raw: "x".repeat(8_000_001) }] } });
  const out = await t.run();
  assertEquals(out, { ok: true, note: "unknown (not_confirmed) na parte text" });
  const [o] = t.outcomes();
  assertEquals([o.p_outcome, o.p_error_code, t.releases().length], ["unknown", "not_confirmed", 0]);
  assert(String(o.p_error_detail).includes("resposta acima do teto"), String(o.p_error_detail));
  noSecrets(t, out);
});

Deno.test("B4.2g2: áudio sent e texto 429; a retomada só do texto envia o texto uma vez, sem reenviar o áudio nem gerar URL", async () => {
  const audio = media("audio", "audio/mp4");
  // 1ª tentativa: áudio sai, texto 429 (volta para pending, rate_limited)
  const a = setup({ claim: claimed({ media: audio, parts: [{ send_id: 11, part: "media" }, { send_id: 12, part: "text" }] }),
    evo: { sendText: [{ status: 429 }] } });
  assertEquals(await a.run(), { ok: true, note: "Evolution sendText: HTTP 429; de novo em pelo menos 5 min" });
  assertEquals(a.sends().map((s) => s.route), ["sendWhatsAppAudio", "sendText"]);
  assertEquals(a.outcomes().map((o) => [o.p_send_id, o.p_outcome]), [[11, "sent"]]);
  assertEquals(a.releases(), [{ p_send_id: 12, p_attempt_token: TOKEN, p_reason: "rate_limited" }]);
  // 2ª: a claim devolve só a parte text, com a mídia do disparo no retorno (como o SQL real)
  const b = setup({ claim: claimed({ media: audio, parts: [{ send_id: 12, part: "text" }] }) });
  assertEquals(await b.run(), { ok: true, note: "enviado 1 de 1" });
  assertEquals(b.sends(), [{ route: "sendText", body: { number: JID, text: `${TEXT} @all`, mentionsAll: true } }]);
  assertEquals([b.signedCalls.length, b.releases().length], [0, 0]);
  assertEquals(b.outcomes().map((o) => [o.p_send_id, o.p_outcome]), [[12, "sent"]]);
  // cada parte saiu uma vez só: o áudio na 1ª, o texto na 2ª
  const sent = [...a.outcomes(), ...b.outcomes()].filter((o) => o.p_outcome === "sent").map((o) => o.p_send_id);
  assertEquals(sent, [11, 12]);
  // imagem com parte text continua inválida (a legenda vai na mídia)
  const c = setup({ claim: claimed({ media: media("image", "image/png"), parts: [{ send_id: 12, part: "text" }] }) });
  await c.run();
  assertEquals([c.releases()[0]?.p_reason, c.sends().length], ["provider_error", 0]);
});

// ---------- B1: "Marcar todos" é o @all nativo (Evolution com o patch infra/evolution, opção mentionsAll) ----------

const noOtherMention = (t: ReturnType<typeof setup>) =>
  t.sends().every((s) => !("mentionsEveryOne" in (s.body ?? {})) && !("mentioned" in (s.body ?? {})) &&
    !("everyOne" in (s.body ?? {})));

Deno.test("B1: marcar todos manda mentionsAll e o \" @all\" no fim uma vez só; já com \"@all\" não duplica; sem ele, nada muda", async () => {
  const a = setup();
  await a.run();
  assertEquals(a.sends()[0].body, { number: JID, text: `${TEXT} @all`, mentionsAll: true });
  const b = setup({ claim: claimed({ text: "Aviso @all agora" }) });
  await b.run();
  assertEquals(b.sends()[0].body, { number: JID, text: "Aviso @all agora", mentionsAll: true });
  const c = setup({ claim: claimed({ text: "Termina com @all" }) });
  await c.run();
  assertEquals(c.sends()[0].body, { number: JID, text: "Termina com @all", mentionsAll: true });
  const d = setup({ claim: claimed({ mention_all: false }) });
  await d.run();
  assertEquals(d.sends()[0].body, { number: JID, text: TEXT });
  // o mention_mode do gate fica sem uso: everyOne também vira mentionsAll
  const e = setup({ claim: claimed({ mention_mode: "everyOne" }) });
  await e.run();
  assertEquals(e.sends()[0].body, { number: JID, text: `${TEXT} @all`, mentionsAll: true });
  for (const t of [a, b, c, d, e]) assert(noOtherMention(t));
});

Deno.test("B1: imagem com e sem legenda, áudio com e sem texto; sem texto, a legenda ou a parte text saem só \"@all\"", async () => {
  const img = setup({ claim: claimed({ media: media("image", "image/png"), parts: [{ send_id: 11, part: "media" }] }) });
  await img.run();
  assertEquals(img.sends(), [{ route: "sendMedia", body: { number: JID, mediatype: "image", mimetype: "image/png", media: SIGNED,
    fileName: FILE, caption: `${TEXT} @all`, mentionsAll: true } }]);
  const bare = setup({ claim: claimed({ text: null, media: media("image", "image/png"), parts: [{ send_id: 11, part: "media" }] }) });
  assertEquals(await bare.run(), { ok: true, note: "enviado 1 de 1" });
  assertEquals(bare.sends(), [{ route: "sendMedia", body: { number: JID, mediatype: "image", mimetype: "image/png", media: SIGNED,
    fileName: FILE, caption: "@all", mentionsAll: true } }]);
  const plain = setup({ claim: claimed({ text: null, mention_all: false, media: media("image", "image/png"),
    parts: [{ send_id: 11, part: "media" }] }) });
  await plain.run();
  assertEquals(plain.sends(), [{ route: "sendMedia", body: { number: JID, mediatype: "image", mimetype: "image/png", media: SIGNED,
    fileName: FILE } }]);
  const withText = setup({ claim: claimed({ media: media("audio", "audio/mp4", null),
    parts: [{ send_id: 12, part: "text" }, { send_id: 11, part: "media" }] }) });
  assertEquals(await withText.run(), { ok: true, note: "enviado 2 de 2" });
  assertEquals(withText.sends(), [
    { route: "sendWhatsAppAudio", body: { number: JID, audio: SIGNED } },
    { route: "sendText", body: { number: JID, text: `${TEXT} @all`, mentionsAll: true } },
  ]);
  const noText = setup({ claim: claimed({ text: null, media: media("audio", "audio/mp4", null),
    parts: [{ send_id: 12, part: "text" }, { send_id: 11, part: "media" }] }) });
  assertEquals(await noText.run(), { ok: true, note: "enviado 2 de 2" });
  assertEquals(noText.sends(), [
    { route: "sendWhatsAppAudio", body: { number: JID, audio: SIGNED } },
    { route: "sendText", body: { number: JID, text: "@all", mentionsAll: true } },
  ]);
  // sem marcar todos, a parte text sem texto continua sem conteúdo: devolve e não envia
  const empty = setup({ claim: claimed({ text: null, mention_all: false, media: media("audio", "audio/mp4", null),
    parts: [{ send_id: 12, part: "text" }, { send_id: 11, part: "media" }] }) });
  await empty.run();
  assertEquals(empty.sends(), []);
  for (const t of [img, bare, plain, withText, noText]) assert(noOtherMention(t));
  noSecrets(noText);
});

// B9: enquete pelo sendPoll da Evolution 2.3.7 (message.schema.ts:307-322: values de 2 a 10, sem repetir;
// selectableCount de 0 a 10): única = 1; múltipla = quantidade de opções
const OPTIONS = ["Segunda", "Terça", "Quarta"];
const poll = (multi = false, options = OPTIONS) => ({ question: "Qual dia?", options, multi });

Deno.test("B9: enquete única e múltipla pelo sendPoll (name, selectableCount, values), sem menção e sem texto", async () => {
  const one = setup({ claim: claimed({ text: null, mention_all: false, poll: poll(),
    parts: [{ send_id: 13, part: "poll" }] }) });
  assertEquals(await one.run(), { ok: true, note: "enviado 1 de 1" });
  assertEquals(one.sends(), [{ route: "sendPoll", body: { number: JID, name: "Qual dia?", selectableCount: 1,
    values: OPTIONS } }]);
  assertEquals(one.outcomes().map((a) => [a.p_send_id, a.p_outcome]), [[13, "sent"]]);
  const many = setup({ claim: claimed({ text: null, mention_all: false, poll: poll(true),
    parts: [{ send_id: 13, part: "poll" }] }) });
  await many.run();
  assertEquals(many.sends()[0].body, { number: JID, name: "Qual dia?", selectableCount: 3, values: OPTIONS });
  noSecrets(one);
});

Deno.test("B9: enquete com marcar todos: a enquete e logo depois a parte text \"@all\" com mentionsAll", async () => {
  const t = setup({ claim: claimed({ text: null, mention_all: true, poll: poll(),
    parts: [{ send_id: 14, part: "text" }, { send_id: 13, part: "poll" }] }) });
  assertEquals(await t.run(), { ok: true, note: "enviado 2 de 2" });
  assertEquals(t.sends(), [
    { route: "sendPoll", body: { number: JID, name: "Qual dia?", selectableCount: 1, values: OPTIONS } },
    { route: "sendText", body: { number: JID, text: "@all", mentionsAll: true } },
  ]);
  assertEquals(t.outcomes().map((a) => a.p_send_id), [13, 14]);
});

Deno.test("B9: enquete que falha não leva o \"@all\"; 400 da enquete é failed provider_error (media_invalid só na mídia)", async () => {
  const t = setup({ claim: claimed({ text: null, mention_all: true, poll: poll(),
    parts: [{ send_id: 13, part: "poll" }, { send_id: 14, part: "text" }] }),
    evo: { sendPoll: [{ status: 400, body: { response: { message: ["media must be valid"] } } }] } });
  await t.run();
  assertEquals(t.sends().map((s) => s.route), ["sendPoll"]);
  assertEquals(t.outcomes().map((a) => [a.p_send_id, a.p_outcome, a.p_error_code]), [[13, "failed", "provider_error"]]);
  assertEquals(t.releases().map((a) => [a.p_send_id, a.p_reason]), [[14, "retry"]]);
  assertEquals(classifySend({ status: 400, body: { message: "media must be" }, ms: 1 } as never, "poll").kind, "failed");
});

Deno.test("B9: claim antigo (sem o campo poll) e claim novo com poll null enviam o texto igual; parte poll sem enquete ou fora do limite devolve e não envia", async () => {
  const old = setup({ claim: claimed() });
  const fresh = setup({ claim: claimed({ poll: null }) });
  assertEquals(await old.run(), { ok: true, note: "enviado 1 de 1" });
  assertEquals(await fresh.run(), { ok: true, note: "enviado 1 de 1" });
  assertEquals(old.sends(), fresh.sends());
  for (const bad of [null, poll(false, ["Só uma"]), poll(false, ["A", "A"]),
    poll(false, ["1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11"]), { question: "", options: OPTIONS, multi: false },
    { question: "Qual?", options: OPTIONS, multi: "sim" }]) {
    const t = setup({ claim: claimed({ text: null, mention_all: false, poll: bad, parts: [{ send_id: 13, part: "poll" }] }) });
    await t.run();
    assertEquals(t.sends(), [], JSON.stringify(bad));
    assertEquals(t.releases().map((a) => a.p_reason), ["provider_error"], JSON.stringify(bad));
  }
  // 10 opções passam
  const ten = setup({ claim: claimed({ text: null, mention_all: false,
    poll: poll(true, ["1", "2", "3", "4", "5", "6", "7", "8", "9", "10"]), parts: [{ send_id: 13, part: "poll" }] }) });
  await ten.run();
  assertEquals(ten.sends()[0].body?.selectableCount, 10);
});

Deno.test("B1: rodar o envio 2 vezes não manda 2: a 2ª claim não devolve a parte já enviada", async () => {
  const t = setup({ claims: [claimed(), { result: "empty" }] });
  assertEquals(await t.run(), { ok: true, note: "enviado 1 de 1" });
  assertEquals(await t.run(), { ok: true, note: "claim empty" });
  assertEquals(t.sends().length, 1);
  assertEquals(t.outcomes().length, 1);
});

// ---------- B11: links rastreados no envio ----------

// B11h: a base é a rota /l/ do front (MW_LINK_BASE_URL); aqui uma base de teste e, sem o secret, o padrão
const LBASE = "https://links.exemplo.com.br/l/";
const DEFAULT_LBASE = "https://wolflowv1.lovable.app/l/";
const L1 = "https://exemplo.com.br/oferta-secreta?x=1";
const L2 = "http://exemplo.com.br/b";
async function withBase<T>(fn: () => Promise<T>): Promise<T> {
  Deno.env.set("MW_LINK_BASE_URL", LBASE);
  try {
    return await fn();
  } finally {
    Deno.env.delete("MW_LINK_BASE_URL");
  }
}
const registers = (t: ReturnType<typeof setup>) => t.rpcs.filter((r) => r.fn === "register_wa_links_named").map((r) => r.args);

Deno.test("B11: links do texto trocados pelos rastreados antes do envio; register com o envio, o token e os links", async () => {
  await withBase(async () => {
    const t = setup({ claim: claimed({ text: `Veja ${L1} e ${L2}.`, mention_all: false }) });
    assertEquals(await t.run(), { ok: true, note: "enviado 1 de 1" });
    assertEquals(t.sends()[0].body?.text, `Veja ${LBASE}loja/link-1 e ${LBASE}loja/link-2.`);
    assertEquals(registers(t), [{ p_send_id: 10, p_attempt_token: TOKEN, p_urls: [L1, L2] }]);
    assertEquals(t.fns(), ["claim_wa_group_send", "register_wa_links_named", "apply_wa_group_send_outcome"]);
    assertEquals(t.logs.join("\n").includes("oferta-secreta"), false);
  });
});

Deno.test("B11: register que falha: a mensagem sai com o texto original; o log só com o código", async () => {
  await withBase(async () => {
    const text = `Veja ${L1}`;
    for (const o of [{ throws: ["register_wa_links_named"] }, { links: () => ["curto"] }] as Opts[]) {
      const t = setup({ ...o, claim: claimed({ text, mention_all: false }) });
      assertEquals(await t.run(), { ok: true, note: "enviado 1 de 1" }, JSON.stringify(o));
      assertEquals(t.sends()[0].body?.text, text);
      assertEquals(t.outcomes()[0].p_outcome, "sent");
      const logs = t.logs.join("\n");
      assert(logs.includes("links não rastreados") && logs.includes('"codigo"'), logs);
      assertEquals(logs.includes("oferta-secreta"), false, logs);
      noSecrets(t);
    }
  });
});

Deno.test("B11: mais de 5 links: só os 5 primeiros trocados; os outros saem como estão", async () => {
  await withBase(async () => {
    const links = [1, 2, 3, 4, 5, 6].map((i) => `https://exemplo.com.br/${i}`);
    const t = setup({ claim: claimed({ text: links.join(" "), mention_all: false }) });
    await t.run();
    assertEquals((registers(t)[0].p_urls as string[]).length, 5);
    assertEquals(t.sends()[0].body?.text,
      [1, 2, 3, 4, 5].map((i) => `${LBASE}loja/link-${i}`).join(" ") + " https://exemplo.com.br/6");
  });
});

Deno.test("B11: a enquete não muda; o texto que vai junto é rastreado pelo envio da parte text", async () => {
  await withBase(async () => {
    const question = `Qual? ${L2}`;
    const t = setup({ claim: claimed({ text: `Vote ${L1}`, mention_all: false,
      poll: { question, options: ["Sim https://exemplo.com.br/s", "Não"], multi: false },
      parts: [{ send_id: 11, part: "text" }, { send_id: 13, part: "poll" }] }) });
    await t.run();
    const poll = t.sends().find((s) => s.route === "sendPoll");
    assertEquals([poll?.body?.name, poll?.body?.values], [question, ["Sim https://exemplo.com.br/s", "Não"]]);
    assertEquals(registers(t), [{ p_send_id: 11, p_attempt_token: TOKEN, p_urls: [L1] }]);
    assertEquals(t.sends().find((s) => s.route === "sendText")?.body?.text, `Vote ${LBASE}loja/link-1`);
  });
});

Deno.test("B11: legenda de imagem com link é rastreada pelo envio da mídia; áudio leva o texto na parte text", async () => {
  await withBase(async () => {
    const t = setup({ claim: claimed({ text: `Foto ${L1}`, mention_all: false, media: media("image", "image/png"),
      parts: [{ send_id: 12, part: "media" }] }) });
    await t.run();
    assertEquals(t.sends()[0].body?.caption, `Foto ${LBASE}loja/link-1`);
    assertEquals(registers(t)[0].p_send_id, 12);
    const a = setup({ claim: claimed({ text: `Ouça ${L1}`, mention_all: false, media: media("audio", "audio/ogg"),
      parts: [{ send_id: 12, part: "media" }, { send_id: 14, part: "text" }] }) });
    await a.run();
    assertEquals(registers(a)[0].p_send_id, 14);
    assertEquals(a.sends().find((s) => s.route === "sendText")?.body?.text, `Ouça ${LBASE}loja/link-1`);
  });
});

Deno.test("B11h: sem MW_LINK_BASE_URL o link sai pela rota /l/ do WolFlow, nunca pelo endereço do Supabase", async () => {
  const t = setup({ claim: claimed({ text: `Veja ${L1}`, mention_all: false }) });
  await t.run();
  assertEquals(t.sends()[0].body?.text, `Veja ${DEFAULT_LBASE}loja/link-1`);
  assertEquals(registers(t), [{ p_send_id: 10, p_attempt_token: TOKEN, p_urls: [L1] }]);
  assertEquals(JSON.stringify(t.sends()).includes("/functions/v1/"), false);
});

Deno.test("B11h: MW_LINK_BASE_URL inválida: o texto sai como está, sem chamar a register; log só com o código", async () => {
  for (const bad of ["http://links.exemplo.com.br/l/", "https://links.exemplo.com.br/l"]) {
    Deno.env.set("MW_LINK_BASE_URL", bad);
    try {
      const t = setup({ claim: claimed({ text: `Veja ${L1}`, mention_all: false }) });
      await t.run();
      assertEquals([t.sends()[0].body?.text, registers(t).length], [`Veja ${L1}`, 0], bad);
      assert(t.logs.join("\n").includes('"codigo":"sem_base"'), bad);
    } finally {
      Deno.env.delete("MW_LINK_BASE_URL");
    }
  }
});

Deno.test("B11h: a base é lida a cada envio: a mensagem agendada antes da troca sai com a base de agora", async () => {
  const claim = () => claimed({ text: `Veja ${L1}`, mention_all: false });
  const before = setup({ claim: claim() });
  await before.run();
  const after = await withBase(async () => {
    const t = setup({ claim: claim() });
    await t.run();
    return t;
  });
  assertEquals(before.sends()[0].body?.text, `Veja ${DEFAULT_LBASE}loja/link-1`);
  assertEquals(after.sends()[0].body?.text, `Veja ${LBASE}loja/link-1`);
});

Deno.test("B11b: texto de 4096 e legenda de 1024 com https://a.co, com e sem marcar todos: o corpo nunca passa do teto", async () => {
  await withBase(async () => {
    const link = "https://a.co";
    // o texto como o banco aceita: até o teto, menos 5 com marcar todos (o " @all" vai no fim)
    const textOf = (len: number) => `${link} ${"x".repeat(len - link.length - 1)}`;
    // B39: o caminho que o banco devolve (loja/link-1) no lugar do link
    const grow = LBASE.length + "loja/link-1".length - link.length;
    const cases = [
      { max: 4096, field: "text", media: null, parts: [{ send_id: 10, part: "text" }] },
      { max: 1024, field: "caption", media: media("image", "image/png"), parts: [{ send_id: 12, part: "media" }] },
    ];
    for (const c of cases) {
      for (const mention of [false, true]) {
        const room = c.max - (mention ? 5 : 0);
        const label = `${c.field} ${mention ? "com" : "sem"} marcar todos`;
        // no limite do banco: a troca não cabe; sai o original, sem register, e o corpo cabe
        const full = setup({ claim: claimed({ text: textOf(room), mention_all: mention, media: c.media, parts: c.parts }) });
        assertEquals(await full.run(), { ok: true, note: "enviado 1 de 1" }, label);
        const sent = String(full.sends()[0].body?.[c.field]);
        assertEquals(sent, mention ? `${textOf(room)} @all` : textOf(room), label);
        assert([...sent].length <= c.max, `${label}: ${[...sent].length}`);
        assertEquals(registers(full).length, 0, label);
        assert(full.logs.join("\n").includes('"codigo":"teto"'), label);
        // cabendo exatamente: troca e o corpo fica no teto
        const fit = setup({ claim: claimed({ text: textOf(room - grow), mention_all: mention, media: c.media, parts: c.parts }) });
        await fit.run();
        const tracked = String(fit.sends()[0].body?.[c.field]);
        assert(tracked.includes(`${LBASE}loja/link-1`), label);
        assertEquals([...tracked].length, c.max, label);
        // 1 caractere a mais: não troca (B39: o caminho só se conhece depois do registro; o teto é conferido de novo)
        const over = setup({ claim: claimed({ text: textOf(room - grow + 1), mention_all: mention, media: c.media, parts: c.parts }) });
        await over.run();
        assertEquals(String(over.sends()[0].body?.[c.field]).includes(LBASE), false, label);
        assert([...String(over.sends()[0].body?.[c.field])].length <= c.max, label);
        assert(over.logs.join("\n").includes('"codigo":"teto"'), label);
      }
    }
  });
});

// auditoria 14/11: "@all" só conta como palavra solta, como no banco (create e update do disparo e save da campanha)
import { withAll } from "./send.ts";
Deno.test("auditoria 14/11 withAll: e-mail, @allison e @all colado ganham o @all no fim; o @all solto fica", () => {
  for (const t of ["fale com email@all.com", "oi @allison", "oi@all", "@alls"]) assertEquals(withAll(t), `${t} @all`, t);
  for (const t of ["@all", "oi @all", "@all oi", "oi\n@all\ntchau"]) assertEquals(withAll(t), t, t);
  assertEquals([withAll(null), withAll("")], ["@all", "@all"]);
});
