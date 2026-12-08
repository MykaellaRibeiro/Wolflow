import { assertEquals } from "jsr:@std/assert@1";
import { sendMessage, sendPrivateReply, sendPublicReply } from "../_shared/ig-send.ts";
import { isValidPictureUrl, refreshAccountPicture } from "./account-profile.ts";
import { createHandlers, type Job } from "./handlers.ts";
import type { Rpc } from "./worker.ts";

const ACCOUNT = "0f0f0f0f-0000-4000-8000-000000000001";
const TOKEN = "token-da-conta-secreto";
const ISSUED = "2026-09-01T12:00:00.123456+00:00";
const PICTURE = "https://scontent-gru2-1.cdninstagram.com/v/t51.2885-19/foto.jpg?_nc_ht=x&oe=6712C4D5";

type Request = { url: URL; auth: string | null; signal: AbortSignal | null | undefined };

function world(respond: () => Response, opts: { claim?: unknown; rpcError?: string } = {}) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const requests: Request[] = [];
  const logs: { level: string; entry: Record<string, unknown> }[] = [];
  const rpc: Rpc = (fn, args) => {
    calls.push({ fn, args });
    if (opts.rpcError && fn === "claim_ig_account_profile_refresh") {
      return Promise.resolve({ data: null, error: { message: opts.rpcError } });
    }
    const data = fn === "claim_ig_account_profile_refresh"
      ? ("claim" in opts ? opts.claim : true)
      : fn === "save_ig_account_picture"
      ? true
      : fn === "get_ig_token_for_sync"
      ? { token: TOKEN, token_issued_at: ISSUED }
      : fn === "upsert_ig_media"
      ? 0
      : "needs_reconnect";
    return Promise.resolve({ data, error: null });
  };
  const fakeFetch: typeof fetch = (input, init) => {
    const req = { url: new URL(String(input)), auth: new Headers(init?.headers).get("Authorization"), signal: init?.signal };
    requests.push(req);
    try {
      return Promise.resolve(respond());
    } catch (err) {
      return Promise.reject(err);
    }
  };
  const log = (level: string, entry: Record<string, unknown>) => logs.push({ level, entry });
  const run = (signal = new AbortController().signal) =>
    refreshAccountPicture(ACCOUNT, "w1", TOKEN, ISSUED, "v26.0", signal, { rpc, fetch: fakeFetch }, log);
  return { run, rpc, fakeFetch, log, calls, requests, logs };
}

// nem o link nem o token em log
function assertNoSecret(w: { logs: unknown }) {
  const text = JSON.stringify(w.logs);
  assertEquals([text.includes(TOKEN), text.includes("cdninstagram"), text.includes("fbcdn")], [false, false, false]);
}

Deno.test("foto da conta: reserva passa, GET /me com o token no header e grava o link", async () => {
  const w = world(() => Response.json({ profile_picture_url: PICTURE, id: "1" }));
  const signal = new AbortController().signal;

  await w.run(signal);

  assertEquals(w.requests.length, 1);
  const req = w.requests[0];
  assertEquals([req.url.origin, req.url.pathname, req.url.searchParams.get("fields")], [
    "https://graph.instagram.com",
    "/v26.0/me",
    "profile_picture_url",
  ]);
  assertEquals([req.auth, req.signal === signal, req.url.href.includes(TOKEN)], [`Bearer ${TOKEN}`, true, false]);
  assertEquals(w.calls.map((c) => c.fn), ["claim_ig_account_profile_refresh", "save_ig_account_picture"]);
  assertEquals(w.calls[0].args, { p_ig_account_id: ACCOUNT, p_workspace_id: "w1", p_expected_issued_at: ISSUED });
  assertEquals(w.calls[1].args, {
    p_ig_account_id: ACCOUNT,
    p_workspace_id: "w1",
    p_url: PICTURE,
    p_expected_issued_at: ISSUED,
  });
  assertEquals(w.logs.map((l) => l.entry.foto_renovada), [true]);
  assertNoSecret(w);
});

Deno.test("foto da conta: reserva negada não chama a Meta nem grava", async () => {
  for (const claim of [false, null, "true"]) {
    const w = world(() => Response.json({ profile_picture_url: PICTURE }), { claim });

    await w.run();

    assertEquals([w.requests.length, w.calls.map((c) => c.fn), w.logs.length], [0, ["claim_ig_account_profile_refresh"], 0]);
  }
});

Deno.test("foto da conta: erro de rede ou da Meta mantém o link antigo (sem gravar) e loga só o motivo", async () => {
  const cases: { respond: () => Response; motivo: string }[] = [
    {
      respond: () => {
        throw new TypeError(`error sending request for url (https://graph.instagram.com/v26.0/me) ${PICTURE}`);
      },
      motivo: "falha de rede: TypeError",
    },
    {
      respond: () => Response.json({ error: { code: 2, message: "Service temporarily unavailable" } }, { status: 503 }),
      motivo: "a Meta recusou a leitura do perfil (HTTP 503, código 2)",
    },
    {
      respond: () => Response.json({ error: { code: 4, message: "Application request limit reached" } }, { status: 400 }),
      motivo: "a Meta recusou a leitura do perfil (HTTP 400, código 4)",
    },
    { respond: () => Response.json({ id: "1" }), motivo: "sem_foto" },
    { respond: () => new Response("não é json", { status: 200 }), motivo: "sem_foto" },
  ];
  for (const c of cases) {
    const w = world(c.respond);

    await w.run();

    assertEquals(w.calls.map((call) => call.fn), ["claim_ig_account_profile_refresh"]);
    assertEquals(w.logs.map((l) => [l.level, l.entry.motivo]), [["warn", c.motivo]]);
    assertNoSecret(w);
  }
});

Deno.test("foto da conta: link fora da regra do SQL não grava e loga url_invalida sem o link", async () => {
  const refused = [
    "https://evil.example.com/foto.jpg",
    "https://cdninstagram.com.evil.example/foto.jpg",
    "https://cdninstagram.com/foto.jpg",
    "https://evil@scontent.cdninstagram.com/foto.jpg",
    "https://scontent.cdninstagram.com:8443/foto.jpg",
    "https://scontent.cdninstagram.com:443/foto.jpg",
    "https://scontent.cdninstagram.com#foto",
    "https://scon_tent.cdninstagram.com/foto.jpg",
    "https://scontent.cdninstagram.com./foto.jpg",
    "https://scontént.cdninstagram.com/foto.jpg",
    "http://scontent.cdninstagram.com/foto.jpg",
    "https://scontent.cdninstagram.com/".padEnd(2049, "a"),
    "não é link",
    // B3.17b: # depois do caminho, rótulo com hífen na ponta, rótulo vazio e rótulo acima de 63 caracteres
    "https://scontent.cdninstagram.com/foto.jpg#x",
    "https://scontent.cdninstagram.com/foto.jpg?oe=1#x",
    "https://-scontent.cdninstagram.com/foto.jpg",
    "https://scontent-.cdninstagram.com/foto.jpg",
    "https://scontent.-xx.fbcdn.net/foto.jpg",
    `https://${"a".repeat(64)}.cdninstagram.com/foto.jpg`,
    "https://scontent..cdninstagram.com/foto.jpg",
  ];
  for (const url of refused) {
    const w = world(() => Response.json({ profile_picture_url: url }));

    await w.run();

    assertEquals(w.calls.map((c) => c.fn), ["claim_ig_account_profile_refresh"]);
    assertEquals(w.logs.map((l) => l.entry.motivo), ["url_invalida"]);
    assertEquals(JSON.stringify(w.logs).includes(url), false);
  }
  // o que o SQL aceita o código também aceita, e um deles vai até o save
  const accepted = [
    PICTURE,
    "https://scontent.xx.fbcdn.net/v/foto.jpg",
    "HTTPS://SCONTENT.CDNINSTAGRAM.COM/FOTO.JPG",
    "https://scontent.cdninstagram.com",
    "https://scontent.cdninstagram.com?oe=6712C4D5",
    "https://scontent.cdninstagram.com/".padEnd(2048, "a"),
    // B3.17b: rótulo de 63 caracteres e hífen no meio continuam valendo, nas formas de link que a Meta usa
    `https://${"a".repeat(63)}.cdninstagram.com/foto.jpg`,
    "https://scontent-gru2-1.cdninstagram.com/v/t51.2885-19/foto.jpg?stp=dst-jpg_s150x150&_nc_ht=x",
    "https://instagram.fgru5-1.fna.fbcdn.net/v/foto.jpg",
  ];
  assertEquals(accepted.map(isValidPictureUrl), accepted.map(() => true));
  const w = world(() => Response.json({ profile_picture_url: accepted[2] }));
  await w.run();
  assertEquals(w.calls.map((c) => [c.fn, c.args.p_url]), [
    ["claim_ig_account_profile_refresh", undefined],
    ["save_ig_account_picture", accepted[2]],
  ]);
});

Deno.test("foto da conta: 190 vai para fail_ig_token_refresh com a emissão lida e não grava", async () => {
  const w = world(() =>
    Response.json({ error: { code: 190, message: `Invalid OAuth access token ${TOKEN}` } }, { status: 400 })
  );

  await w.run();

  assertEquals(w.calls.map((c) => c.fn), ["claim_ig_account_profile_refresh", "fail_ig_token_refresh"]);
  assertEquals(w.calls[1].args, {
    p_ig_account_id: ACCOUNT,
    p_workspace_id: "w1",
    p_invalid_token: true,
    p_expected_issued_at: ISSUED,
  });
  assertEquals(w.logs.map((l) => l.entry.motivo), ["token inválido (190), conta needs_reconnect"]);
  assertNoSecret(w);
});

Deno.test("foto da conta: erro do banco é logado e não lança", async () => {
  const w = world(() => Response.json({ profile_picture_url: PICTURE }), { rpcError: "deadlock detected" });

  await w.run();

  assertEquals([w.requests.length, w.logs.map((l) => [l.level, l.entry.erro])], [0, [["error", "falha: desconhecido"]]]);
});

Deno.test("ig_media_sync: posts gravados e reserva da foto passando renovam a foto sem mudar o resultado do job", async () => {
  const w = world(() => Response.json({ data: [], profile_picture_url: PICTURE }));
  const job: Job = {
    id: 12,
    workspace_id: "w1",
    kind: "ig_media_sync",
    payload: { ig_account_id: ACCOUNT },
    attempts: 1,
    max_attempts: 5,
    claim_token: "claim-12",
  };
  const handler = createHandlers({
    rpc: w.rpc,
    log: (level, entry) => w.log(level, entry),
    send: { sendPrivateReply, sendMessage, sendPublicReply },
    fetch: w.fakeFetch,
    now: () => new Date(),
    enqueueJob: () => Promise.resolve({ error: null }),
    listTriggers: () => Promise.resolve({ data: [], error: null }),
    mediaPostedAt: () => Promise.resolve({ data: null, error: null }),
    eventReceivedAt: () => Promise.resolve({ data: null, error: null }),
    evolutionLogout: () => Promise.reject(new Error("sem Evolution no teste")),
  }).ig_media_sync;

  const result = await handler(job, new AbortController().signal, "req-1");

  assertEquals(result, { ok: true });
  assertEquals(w.requests.map((r) => r.url.pathname), ["/v26.0/me/media", "/v26.0/me"]);
  assertEquals(w.calls.map((c) => c.fn), [
    "get_ig_token_for_sync",
    "upsert_ig_media",
    "claim_ig_account_profile_refresh",
    "save_ig_account_picture",
  ]);
  assertNoSecret(w);
});

// ---- B10e: o workspace recebido vai em toda RPC por conta ----
Deno.test("B10e: claim, gravação e 190 da foto levam o workspace recebido", async () => {
  const ok = world(() => Response.json({ profile_picture_url: PICTURE }));
  await ok.run();
  const invalid = world(() => Response.json({ error: { code: 190, message: "x" } }, { status: 400 }));
  await invalid.run();
  const calls = [...ok.calls, ...invalid.calls];
  assertEquals([...new Set(calls.map((c) => c.fn))].sort(), [
    "claim_ig_account_profile_refresh",
    "fail_ig_token_refresh",
    "save_ig_account_picture",
  ]);
  assertEquals(calls.filter((c) => c.args.p_workspace_id !== "w1").map((c) => c.fn), []);
});
