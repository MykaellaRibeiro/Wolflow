// deno test --allow-env supabase/functions/mw-email-webhook/ (sem rede: Svix de verdade com segredo de teste, banco
// simulado com a mesma idempotência do email_event_ingest)
import { assert, assertEquals } from "jsr:@std/assert@1";
import { Webhook } from "npm:svix@1.45.1";
import { cleanLink, createHandler, type Deps, type Ingest, parseEvent, svixVerifier } from "./handler.ts";

const SECRET = "whsec_" + btoa("segredo-de-teste-0123456789abcdef");
const WRONG = "whsec_" + btoa("outro-segredo-0123456789abcdefgh");
const EMAIL_ID = "4ef9a417-02e9-4d39-ad75-9611e0fcc33c";
// iscas: nada disto pode ir para o log nem para a resposta
const BAIT_EMAIL = "isca.pessoa@cliente.com.br";
const BAIT_LINK = "https://isca.exemplo/oferta?token=re_canario123&email=isca.pessoa@cliente.com.br#frag";
const BAITS = [BAIT_EMAIL, "isca.exemplo/oferta?", "re_canario123", "+5581999990000", SECRET, "Assunto isca"];

type World = { handler: (r: Request) => Promise<Response>; calls: Ingest[]; rows: Set<string>; logs: string[] };

// banco simulado: 1 linha por svix-id (duplicate na 2ª), destinatário só para o EMAIL_ID conhecido
function world(opts: { error?: { code: string; message: string }; secret?: string } = {}): World {
  const calls: Ingest[] = [];
  const rows = new Set<string>();
  const logs: string[] = [];
  // B3e: a verificação de verdade, sobre os bytes recebidos
  const verify = svixVerifier(SECRET)!;
  const deps: Deps = {
    secret: opts.secret ?? SECRET,
    verify,
    ingest(args) {
      calls.push(args);
      if (opts.error) return Promise.resolve({ data: null, error: opts.error });
      if (args.p_resend_email_id !== EMAIL_ID) return Promise.resolve({ data: "ignored", error: null });
      if (rows.has(args.p_svix_id)) return Promise.resolve({ data: "duplicate", error: null });
      rows.add(args.p_svix_id);
      return Promise.resolve({ data: "applied", error: null });
    },
    log: (entry) => logs.push(JSON.stringify(entry)),
  };
  return { handler: createHandler(deps), calls, rows, logs };
}

function event(type: string, data: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    type,
    created_at: "2026-10-16T12:00:00.000Z",
    data: {
      email_id: EMAIL_ID,
      from: `Loja <${BAIT_EMAIL}>`,
      to: [BAIT_EMAIL],
      subject: "Assunto isca +5581999990000",
      ...data,
    },
  };
}

function signed(payload: unknown, opts: { id?: string; secret?: string; at?: Date; method?: string } = {}): Request {
  const body = JSON.stringify(payload);
  const id = opts.id ?? `msg_${crypto.randomUUID().replaceAll("-", "")}`;
  const at = opts.at ?? new Date();
  const sig = new Webhook(opts.secret ?? SECRET).sign(id, at, body);
  return new Request("https://x.supabase.co/functions/v1/mw-email-webhook", {
    method: opts.method ?? "POST",
    headers: {
      "content-type": "application/json",
      "svix-id": id,
      "svix-timestamp": String(Math.floor(at.getTime() / 1000)),
      "svix-signature": sig,
    },
    body: opts.method === "GET" ? undefined : body,
  });
}

async function call(w: World, req: Request) {
  const res = await w.handler(req);
  const text = await res.text();
  return { status: res.status, text, body: JSON.parse(text) };
}

function noBait(w: World, ...texts: string[]) {
  const all = w.logs.join("\n") + texts.join("\n");
  for (const b of BAITS) assertEquals(all.includes(b), false, b);
}

Deno.test("assinatura válida: delivered gravado com o svix-id, o email_id e a data do evento; 200 applied", async () => {
  const w = world();
  const r = await call(w, signed(event("email.delivered"), { id: "msg_abc123" }));
  assertEquals([r.status, r.body], [200, { resultado: "applied" }]);
  assertEquals(w.calls, [{
    p_svix_id: "msg_abc123",
    p_type: "delivered",
    p_resend_email_id: EMAIL_ID,
    p_occurred_at: "2026-10-16T12:00:00.000Z",
    p_bounce_type: null,
    p_link_url: null,
  }]);
  noBait(w, r.text);
});

Deno.test("assinatura inválida, de outro segredo, vencida (10 min) ou sem cabeçalho: 401 e nada gravado", async () => {
  for (const req of [
    signed(event("email.delivered"), { secret: WRONG }),
    signed(event("email.delivered"), { at: new Date(Date.now() - 10 * 60_000) }),
    new Request("https://x/f", { method: "POST", body: JSON.stringify(event("email.delivered")) }),
  ]) {
    const w = world();
    const r = await call(w, req);
    assertEquals([r.status, r.body], [401, { resultado: "assinatura" }]);
    assertEquals(w.calls.length, 0);
  }
  // corpo trocado depois de assinado
  const w = world();
  const ok = signed(event("email.delivered"));
  const tampered = new Request(ok.url, { method: "POST", headers: ok.headers, body: JSON.stringify(event("email.bounced")) });
  assertEquals((await call(w, tampered)).status, 401);
  assertEquals(w.calls.length, 0);
});

Deno.test("evento duplicado (mesmo svix-id 2 vezes): 200 nas duas, 1 linha, a 2ª duplicate", async () => {
  const w = world();
  const a = await call(w, signed(event("email.opened"), { id: "msg_dup1" }));
  const b = await call(w, signed(event("email.opened"), { id: "msg_dup1" }));
  assertEquals([a.status, a.body.resultado, b.status, b.body.resultado], [200, "applied", 200, "duplicate"]);
  assertEquals(w.rows.size, 1);
});

Deno.test("id do Resend desconhecido: 200 ignored (o banco não acha o destinatário)", async () => {
  const w = world();
  const r = await call(w, signed(event("email.delivered", { email_id: "0f0f0f0f-0000-4000-8000-000000000000" })));
  assertEquals([r.status, r.body], [200, { resultado: "ignored" }]);
});

Deno.test("os 6 tipos: mapeados, com o tipo do bounce e o link do clique sem query; outro tipo ignorado sem gravar", async () => {
  const w = world();
  const cases: [string, Record<string, unknown>, Partial<Ingest>][] = [
    ["email.delivered", {}, { p_type: "delivered" }],
    ["email.opened", {}, { p_type: "opened" }],
    ["email.clicked", { click: { link: BAIT_LINK, ipAddress: "10.0.0.1", userAgent: "isca" } },
      { p_type: "clicked", p_link_url: "https://isca.exemplo/oferta" }],
    ["email.bounced", { bounce: { type: "Permanent", subType: "General", message: BAIT_EMAIL } },
      { p_type: "bounced", p_bounce_type: "Permanent" }],
    ["email.complained", {}, { p_type: "complained" }],
    ["email.suppressed", {}, { p_type: "suppressed" }],
  ];
  for (const [type, data, expected] of cases) {
    const r = await call(w, signed(event(type, data)));
    assertEquals(r.status, 200, type);
    const got = w.calls.at(-1)!;
    for (const [k, v] of Object.entries(expected)) assertEquals(got[k as keyof Ingest], v, `${type} ${k}`);
  }
  assertEquals(w.calls.length, 6);
  const sent = await call(w, signed(event("email.sent")));
  assertEquals([sent.status, sent.body.resultado, w.calls.length], [200, "ignorado", 6]);
  // o link entra sem a query nem o fragmento, mas a isca do caminho não pode ir para o log
  assertEquals(w.logs.join("\n").includes("isca.exemplo"), false);
});

Deno.test("iscas no payload (endereço, assunto, link com token, telefone) fora do log e da resposta", async () => {
  const w = world();
  const r = await call(w, signed(event("email.clicked", { click: { link: BAIT_LINK } })));
  noBait(w, r.text);
  const bad = await call(w, signed(event("email.bounced"), { secret: WRONG }));
  noBait(w, bad.text);
});

Deno.test("banco: 22023 vira 200 ignorado; fora do ar vira 503 (o Svix repete); log só com o código", async () => {
  const w1 = world({ error: { code: "22023", message: `entrada inválida ${BAIT_EMAIL}` } });
  const r1 = await call(w1, signed(event("email.delivered")));
  assertEquals([r1.status, r1.body.resultado], [200, "ignorado"]);
  const w2 = world({ error: { code: "57014", message: `timeout ${BAIT_EMAIL}` } });
  const r2 = await call(w2, signed(event("email.delivered")));
  assertEquals([r2.status, r2.body.resultado], [503, "indisponivel"]);
  assert(w2.logs.join("\n").includes("57014"));
  noBait(w1, r1.text);
  noBait(w2, r2.text);
});

Deno.test("sem segredo 503 sem gravar; GET 405; corpo acima de 1 MB 413", async () => {
  const s = world({ secret: "" });
  assertEquals((await call(s, signed(event("email.delivered")))).status, 503);
  assertEquals(s.calls.length, 0);
  const g = world();
  assertEquals((await call(g, signed(event("email.delivered"), { method: "GET" }))).status, 405);
  const big = new Request("https://x/f", { method: "POST", body: "a".repeat(1_048_577) });
  assertEquals((await call(g, big)).status, 413);
  assertEquals(g.calls.length, 0);
});

Deno.test("parseEvent e cleanLink: forma estranha não passa", () => {
  assertEquals(parseEvent("msg x", event("email.delivered")), null);
  assertEquals(parseEvent("msg_1", { type: "email.delivered", data: { email_id: "<script>" } }), null);
  assertEquals(parseEvent("msg_1", { type: "email.delivered" }), null);
  assertEquals(parseEvent("msg_1", null), null);
  assertEquals(cleanLink("javascript:alert(1)"), null);
  assertEquals(cleanLink("https://user:pass@a.com/x?y=1#z"), "https://a.com/x");
  assertEquals(cleanLink(42), null);
});

// ---------- B3e: assinatura sobre os bytes recebidos e prazo da RPC ----------

const enc = new TextEncoder();
const keyBytes = (secret: string) => Uint8Array.from(atob(secret.slice("whsec_".length)), (c) => c.charCodeAt(0));
async function hmacB64(secret: string, id: string, ts: number, bytes: Uint8Array): Promise<string> {
  const key = await crypto.subtle.importKey("raw", keyBytes(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const prefix = enc.encode(`${id}.${ts}.`);
  const all = new Uint8Array(prefix.length + bytes.length);
  all.set(prefix);
  all.set(bytes, prefix.length);
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", key, all));
  return btoa(String.fromCharCode(...sig));
}
function rawRequest(bytes: Uint8Array, id: string, ts: number, sig: string): Request {
  return new Request("https://x.supabase.co/functions/v1/mw-email-webhook", {
    method: "POST",
    headers: { "content-type": "application/json", "svix-id": id, "svix-timestamp": String(ts), "svix-signature": `v1,${sig}` },
    body: new Blob([new Uint8Array(bytes)]),
  });
}

Deno.test("B3e: assinatura sobre os bytes com BOM e UTF-8 inválido vale; a do texto normalizado é recusada", async () => {
  // BOM + JSON com um byte inválido (0xC3 0x28) dentro de um texto que o evento não usa
  const head = enc.encode(JSON.stringify(event("email.delivered")).replace('"subject":"', '"subject":"X'));
  const at = head.indexOf("X".charCodeAt(0));
  const bytes = new Uint8Array([0xEF, 0xBB, 0xBF, ...head.slice(0, at), 0xC3, 0x28, ...head.slice(at + 1)]);
  const ts = Math.floor(Date.now() / 1000);
  const id = `msg_${crypto.randomUUID().replaceAll("-", "")}`;
  const ok = world();
  const r = await call(ok, rawRequest(bytes, id, ts, await hmacB64(SECRET, id, ts, bytes)));
  assertEquals([r.status, r.body.resultado, ok.calls.length], [200, "applied", 1]);
  // a mesma mensagem assinada sobre o texto decodificado (sem o BOM, com U+FFFD) não confere com os bytes recebidos
  const normalized = enc.encode(new TextDecoder().decode(bytes));
  const bad = world();
  const r2 = await call(bad, rawRequest(bytes, id, ts, await hmacB64(SECRET, id, ts, normalized)));
  assertEquals([r2.status, bad.calls.length], [401, 0]);
});

Deno.test("B3e: RPC parada responde 503 dentro do orçamento, aborta a chamada e não deixa rejeição solta", async () => {
  let seen: AbortSignal | undefined;
  const logs: string[] = [];
  const handler = createHandler({
    secret: SECRET,
    verify: svixVerifier(SECRET)!,
    ingest: (_args, signal) => {
      seen = signal;
      // só termina quando o prazo aborta, e aí rejeita (como o fetch abortado)
      return new Promise((_resolve, reject) => signal.addEventListener("abort", () => reject(new DOMException("prazo", "AbortError"))));
    },
    log: (entry) => logs.push(JSON.stringify(entry)),
    dbCallMs: 50,
  });
  const started = Date.now();
  const res = await handler(signed(event("email.delivered")));
  assertEquals([res.status, (await res.json()).resultado], [503, "indisponivel"]);
  assert(Date.now() - started < 2_000, "passou do orçamento");
  assertEquals(seen?.aborted, true);
  assert(logs.join("\n").includes("prazo"), logs.join("\n"));
  // deixa a rejeição do ingest acontecer: um "Uncaught (in promise)" derrubaria o teste
  await new Promise((r) => setTimeout(r, 20));
});
