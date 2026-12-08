// deno test --allow-env=MW_ALLOWED_ORIGINS supabase/functions/mw-staff-verify/
import { assert, assertEquals } from "jsr:@std/assert@1";
import { createHandler, type Deps, type Mail, MSG, type RpcResult, SUBJECT, wrongText } from "./handler.ts";

const USER = "aaaaaaaa-0000-4000-8000-000000000001";
const BASE = "http://local/functions/v1/mw-staff-verify";
const CODE = "48291357";
const EMAIL = "isca.pessoa@wolfgestao.com";
const EXP = "2026-11-19T15:10:00+00:00";

function world(opts: { issue?: () => RpcResult; confirm?: () => RpcResult; mail?: boolean; key?: boolean } = {}) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const mails: Mail[] = [];
  const logs: Record<string, unknown>[] = [];
  const deps: Deps = {
    userId: (jwt) => Promise.resolve(jwt === "jwt-ok" ? USER : jwt === "jwt-torto" ? "nao-e-uuid" : null),
    rpc(fn, args) {
      calls.push({ fn, args });
      if (fn === "wolf_staff_code_issue") {
        return Promise.resolve(
          opts.issue?.() ?? { data: { status: "sent", code: CODE, email: EMAIL, expires_at: EXP }, error: null },
        );
      }
      return Promise.resolve(opts.confirm?.() ?? { data: { status: "verified" }, error: null });
    },
    sendMail(mail) {
      mails.push(mail);
      return Promise.resolve(opts.mail === false ? { ok: false, code: "http_500" } : { ok: true, code: "http_200" });
    },
    hasResendKey: opts.key !== false,
    log: (e) => logs.push(e),
  };
  return { deps, calls, mails, logs, handler: createHandler(deps) };
}

function post(body: unknown, jwt = "jwt-ok"): Request {
  return new Request(BASE, {
    method: "POST",
    headers: { "content-type": "application/json", ...(jwt ? { authorization: `Bearer ${jwt}` } : {}) },
    body: JSON.stringify(body),
  });
}

async function call(w: ReturnType<typeof world>, req: Request) {
  const res = await w.handler(req);
  return { status: res.status, body: await res.json() };
}

// nem o código nem o e-mail vão para o log
function cleanLogs(logs: Record<string, unknown>[]) {
  const text = JSON.stringify(logs);
  assert(!text.includes(CODE) && !text.includes(EMAIL) && !text.includes("jwt-ok"), text);
}

Deno.test("send: o código sai por e-mail para o endereço do banco; resposta sem o código", async () => {
  const w = world();
  const r = await call(w, post({ action: "send" }));
  assertEquals(r, { status: 200, body: { verificado: false, enviado: true, vence_em: EXP } });
  assertEquals(w.calls, [{ fn: "wolf_staff_code_issue", args: { p_user_id: USER } }]);
  assertEquals(w.mails.length, 1);
  assertEquals(w.mails[0].to, EMAIL);
  assertEquals(w.mails[0].subject, SUBJECT);
  assert(w.mails[0].text.includes(CODE) && w.mails[0].html.includes(CODE));
  // sem travessão
  assert(!w.mails[0].text.includes("—") && !w.mails[0].html.includes("—"));
  cleanLogs(w.logs);
});

Deno.test("send: já verificado não manda e-mail", async () => {
  const w = world({ issue: () => ({ data: { status: "verified" }, error: null }) });
  assertEquals(await call(w, post({ action: "send" })), { status: 200, body: { verificado: true, enviado: false } });
  assertEquals(w.mails.length, 0);
});

Deno.test("send: erros do banco viram os textos da tela", async () => {
  for (
    const [code, status, text] of [["42501", 403, MSG.staff], ["53400", 429, MSG.limit]] as const
  ) {
    const w = world({ issue: () => ({ data: null, error: { code, message: "x" } }) });
    assertEquals(await call(w, post({ action: "send" })), { status, body: { error: text } });
    assertEquals(w.mails.length, 0);
  }
  const w = world({ issue: () => ({ data: null, error: { code: "XX000", message: "x" } }) });
  assertEquals(await call(w, post({ action: "send" })), { status: 500, body: { error: MSG.internal } });
});

Deno.test("send: falha do Resend dá 502 e o log sem código nem e-mail", async () => {
  const w = world({ mail: false });
  assertEquals(await call(w, post({ action: "send" })), { status: 502, body: { error: MSG.provider } });
  assertEquals(w.logs.at(-1)?.codigo, "http_500");
  // B42b: o código que não chegou é anulado na hora
  assertEquals(w.calls.map((c) => c.fn), ["wolf_staff_code_issue", "wolf_staff_code_void"]);
  assertEquals(w.calls[1].args, { p_user_id: USER });
  cleanLogs(w.logs);
});

Deno.test("B42b: a anulação que falha fica só no log; a resposta é o mesmo 502", async () => {
  const w = world({ mail: false, confirm: () => ({ data: null, error: { code: "PGRST202", message: "isca" } }) });
  assertEquals(await call(w, post({ action: "send" })), { status: 502, body: { error: MSG.provider } });
  assertEquals(w.logs.at(-1)?.msg, "mw-staff-verify: anular");
  cleanLogs(w.logs);
});

Deno.test("B42b: código de 6 e de 8 vão ao banco; o 3º travado (blocked) é 403", async () => {
  for (const code of ["123456", "12345678"]) {
    const w = world();
    assertEquals(await call(w, post({ action: "confirm", code })), { status: 200, body: { verificado: true } });
    assertEquals(w.calls, [{ fn: "wolf_staff_code_confirm", args: { p_user_id: USER, p_code: code } }]);
  }
  const w6 = world({ issue: () => ({ data: { status: "sent", code: "482913", email: EMAIL, expires_at: EXP }, error: null }) });
  assertEquals((await call(w6, post({ action: "send" }))).status, 200);
  const b = world({ confirm: () => ({ data: { status: "blocked", restantes: 0 }, error: null }) });
  assertEquals(await call(b, post({ action: "confirm", code: CODE })), {
    status: 403,
    body: { error: MSG.blocked, motivo: "blocked" },
  });
});

Deno.test("send: resposta do banco fora do formato (código ou e-mail de fora) não manda nada", async () => {
  for (
    const data of [
      { status: "sent", code: "1234567", email: EMAIL, expires_at: EXP },
      { status: "sent", code: CODE, email: "isca@outro.com", expires_at: EXP },
      { status: "sent", code: CODE, email: EMAIL },
      { status: "?" },
    ]
  ) {
    const w = world({ issue: () => ({ data, error: null }) });
    assertEquals(await call(w, post({ action: "send" })), { status: 500, body: { error: MSG.internal } });
    assertEquals(w.mails.length, 0);
    cleanLogs(w.logs);
  }
});

Deno.test("send: sem a chave do Resend, nenhum código é gerado", async () => {
  const w = world({ key: false });
  assertEquals(await call(w, post({ action: "send" })), { status: 500, body: { error: MSG.internal } });
  assertEquals(w.calls.length, 0);
});

Deno.test("confirm: cada resultado do banco vira o texto da tela", async () => {
  const cases: [Record<string, unknown>, number, Record<string, unknown>][] = [
    [{ status: "verified" }, 200, { verificado: true }],
    [{ status: "wrong", restantes: 3 }, 400, { error: "Código errado. Restam 3 tentativas.", motivo: "wrong", restantes: 3 }],
    [{ status: "wrong", restantes: 1 }, 400, { error: "Código errado. Resta 1 tentativa.", motivo: "wrong", restantes: 1 }],
    [{ status: "locked", restantes: 0 }, 400, { error: MSG.locked, motivo: "locked" }],
    [{ status: "expired" }, 400, { error: MSG.expired, motivo: "expired" }],
    [{ status: "no_code" }, 400, { error: MSG.noCode, motivo: "no_code" }],
    [{ status: "wrong", restantes: 7 }, 500, { error: MSG.internal }],
  ];
  for (const [data, status, body] of cases) {
    const w = world({ confirm: () => ({ data, error: null }) });
    assertEquals(await call(w, post({ action: "confirm", code: ` ${CODE} ` })), { status, body });
    assertEquals(w.calls, [{ fn: "wolf_staff_code_confirm", args: { p_user_id: USER, p_code: CODE } }]);
    cleanLogs(w.logs);
  }
  assertEquals(wrongText(4), "Código errado. Restam 4 tentativas.");
});

Deno.test("confirm: código fora do formato não chega ao banco; 42501 do banco é 403", async () => {
  for (const code of ["12345", "1234567", "123456789", "12a45678", ""]) {
    const w = world();
    assertEquals(await call(w, post({ action: "confirm", code })), { status: 400, body: { error: MSG.code } });
    assertEquals(w.calls.length, 0);
  }
  const w = world({ confirm: () => ({ data: null, error: { code: "42501", message: "x" } }) });
  assertEquals(await call(w, post({ action: "confirm", code: CODE })), { status: 403, body: { error: MSG.staff } });
});

Deno.test("login, método e corpo", async () => {
  const w = world();
  assertEquals(await call(w, post({ action: "send" }, "")), { status: 401, body: { error: MSG.login } });
  assertEquals(await call(w, post({ action: "send" }, "jwt-velho")), { status: 401, body: { error: MSG.login } });
  assertEquals(await call(w, post({ action: "send" }, "jwt-torto")), { status: 401, body: { error: MSG.login } });
  for (const body of [{}, { action: "outra" }, { action: "confirm" }, { action: "confirm", code: 123456 }, []]) {
    assertEquals(await call(w, post(body)), { status: 400, body: { error: MSG.invalid } });
  }
  const get = await w.handler(new Request(BASE, { method: "GET" }));
  assertEquals(get.status, 405);
  await get.body?.cancel();
  const opt = await w.handler(new Request(BASE, { method: "OPTIONS" }));
  assertEquals(opt.status, 204);
  assertEquals(w.calls.length, 0);
});

Deno.test("B42: teto do projeto (global_limit): 429, nada sai e o alerta no log só com o domínio e o hash", async () => {
  const w = world({
    issue: () => ({ data: { status: "global_limit", email_domain: "wolfgestao.com", email_hash: "0123456789abcdef" }, error: null }),
  });
  assertEquals(await call(w, post({ action: "send" })), {
    status: 429,
    body: { error: MSG.globalLimit, motivo: "global_limit" },
  });
  assertEquals(w.mails.length, 0);
  const alerta = w.logs.find((l) => l.alerta === "limite_global");
  assertEquals([alerta?.dominio, alerta?.hash], ["wolfgestao.com", "0123456789abcdef"]);
  cleanLogs(w.logs);
});

Deno.test("B42: 3 códigos travados (cooldown): 429 com o texto das 24 h, nada sai", async () => {
  const w = world({ issue: () => ({ data: { status: "cooldown", until: EXP }, error: null }) });
  assertEquals(await call(w, post({ action: "send" })), { status: 429, body: { error: MSG.cooldown, motivo: "cooldown" } });
  assertEquals(w.mails.length, 0);
});
