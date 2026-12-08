// deno test --allow-env=MW_ALLOWED_ORIGINS --v8-flags=--expose-gc supabase/functions/_shared/http.test.ts
// (sem --expose-gc, o teste de memória da drenagem fica marcado como ignorado)
import { assert, assertEquals } from "jsr:@std/assert@1";
import { corsHeaders, errorCode, errorInfo, readJson } from "./http.ts";

const FIXED = [
  "http://localhost:8080",
  "http://localhost:5173",
  "https://id-preview--SEU_PROJECT_ID.lovable.app",
];
const REFUSED = { Vary: "Origin" };

function allowed(origin: string): Record<string, string> {
  return {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    Vary: "Origin",
  };
}

function withSecret(value: string | null, fn: () => void): void {
  if (value === null) Deno.env.delete("MW_ALLOWED_ORIGINS");
  else Deno.env.set("MW_ALLOWED_ORIGINS", value);
  try {
    fn();
  } finally {
    Deno.env.delete("MW_ALLOWED_ORIGINS");
  }
}

Deno.test("secret malformado libera só a origin canônica", () => {
  withSecret(" https://ok.example, ,*,null,https://x.com/path,https://a:b@c.com", () => {
    assertEquals(corsHeaders("https://ok.example"), allowed("https://ok.example"));
    for (const origin of ["*", "null", "", "https://x.com", "https://x.com/path", "https://c.com", "https://a:b@c.com"]) {
      assertEquals(corsHeaders(origin), REFUSED, origin);
    }
  });
});

Deno.test("secret com barra final, query, fragmento, outro esquema ou porta padrão não libera", () => {
  withSecret("https://a.example/,https://b.example?x=1,https://c.example#x,ftp://d.example,https://e.example:443", () => {
    for (const origin of ["https://a.example", "https://b.example", "https://c.example", "ftp://d.example", "https://e.example"]) {
      assertEquals(corsHeaders(origin), REFUSED, origin);
    }
  });
});

Deno.test("secret com porta e http libera a origin exata", () => {
  withSecret("http://ok.example:3000", () => {
    assertEquals(corsHeaders("http://ok.example:3000"), allowed("http://ok.example:3000"));
    assertEquals(corsHeaders("http://ok.example"), REFUSED);
  });
});

Deno.test("origem recusada ou ausente: só Vary, sem Allow-*", () => {
  withSecret(null, () => {
    assertEquals(corsHeaders("https://origem-qualquer.example.com"), REFUSED);
    assertEquals(corsHeaders(null), REFUSED);
  });
});

Deno.test("origens fixas continuam, com e sem secret, nunca com Allow-Credentials", () => {
  for (const secret of [null, " https://ok.example, ,*,null"]) {
    withSecret(secret, () => {
      for (const origin of FIXED) {
        const headers = corsHeaders(origin);
        assertEquals(headers, allowed(origin));
        assertEquals("Access-Control-Allow-Credentials" in headers, false);
      }
    });
  }
});

// corpo que registra quanto foi lido, se chegou ao fim e se foi cancelado. No ar, responder 413 antes de ler o corpo
// inteiro travava o gateway até ~160 s e virava 504, mesmo cancelando (também acima de 10 MB); o readJson drena até o fim
function trackedBody(chunks: Uint8Array[]) {
  let cancelled = false;
  let ended = false;
  let read = 0;
  let i = 0;
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (i < chunks.length) {
        read += chunks[i].byteLength;
        controller.enqueue(chunks[i++]);
      } else {
        ended = true;
        controller.close();
      }
    },
    cancel() {
      cancelled = true;
    },
  });
  return { body, state: () => ({ cancelled, ended, read }) };
}

function oneMbPlusOne(): Uint8Array[] {
  return [new Uint8Array(600_000).fill(32), new Uint8Array(448_577).fill(32)];
}

Deno.test("readJson: Content-Length acima de 1 MB dá 413 depois de ler o corpo até o fim, sem cancelar", async () => {
  const { body, state } = trackedBody(oneMbPlusOne());
  const req = new Request("http://local/x", { method: "POST", headers: { "content-length": "1048577" }, body });
  assertEquals(await readJson(req), { status: 413 });
  assertEquals(state(), { cancelled: false, ended: true, read: 1_048_577 });
});

Deno.test("readJson: 1 MB + 1 sem Content-Length dá 413 depois de ler até o fim, sem cancelar", async () => {
  const { body, state } = trackedBody(oneMbPlusOne());
  const req = new Request("http://local/x", { method: "POST", body });
  assertEquals(await readJson(req), { status: 413 });
  assertEquals(state(), { cancelled: false, ended: true, read: 1_048_577 });
});

Deno.test("readJson: 20 MB drenados até o fim (com e sem Content-Length), sem cancelar, e 413", async () => {
  const mb = 1_048_576;
  for (const headers of [{ "content-length": String(20 * mb) }, {} as Record<string, string>]) {
    const { body, state } = trackedBody(Array.from({ length: 20 }, () => new Uint8Array(mb)));
    const req = new Request("http://local/x", { method: "POST", headers, body });
    assertEquals(await readJson(req), { status: 413 });
    assertEquals(state(), { cancelled: false, ended: true, read: 20 * mb }, JSON.stringify(headers));
  }
});

Deno.test("readJson: acima de 1 MB e sem terminar: 408 no prazo absoluto (tempo injetado) e cancelado", async () => {
  for (const headers of [{ "content-length": "2097152" }, {} as Record<string, string>]) {
    let cancelled = false;
    let sent = 0;
    // manda 2 pedaços de 1 MB e depois para de mandar sem fechar
    const body = new ReadableStream<Uint8Array>({
      pull(controller) {
        if (sent < 2) {
          sent++;
          controller.enqueue(new Uint8Array(1_048_576));
          return;
        }
        return new Promise<void>(() => {});
      },
      cancel() {
        cancelled = true;
      },
    });
    const req = new Request("http://local/x", { method: "POST", headers, body });
    const start = Date.now();
    assertEquals(await readJson(req, 50), { status: 408 });
    const elapsed = Date.now() - start;
    assertEquals(cancelled, true, JSON.stringify(headers));
    assertEquals(elapsed >= 40 && elapsed < 2_000, true, String(elapsed));
  }
});

// manda os pedaços dados e depois para sem fechar; o cancel registra e, se hang, nunca resolve
function stalledBody(chunks: Uint8Array[], hangOnCancel = false) {
  let cancelled = false;
  let i = 0;
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (i < chunks.length) {
        controller.enqueue(chunks[i++]);
        return;
      }
      return new Promise<void>(() => {});
    },
    cancel() {
      cancelled = true;
      return hangOnCancel ? new Promise<void>(() => {}) : undefined;
    },
  });
  return { body, cancelled: () => cancelled };
}

Deno.test("readJson: 1 byte e depois nada (com Content-Length subdeclarado e sem): 408 no prazo e cancelado", async () => {
  for (const headers of [{ "content-length": "5" }, {} as Record<string, string>]) {
    const { body, cancelled } = stalledBody([new Uint8Array([0x7b])]);
    const req = new Request("http://local/x", { method: "POST", headers, body });
    const start = Date.now();
    assertEquals(await readJson(req, 50), { status: 408 });
    const elapsed = Date.now() - start;
    assertEquals([cancelled(), elapsed >= 40 && elapsed < 1_000], [true, true], `${JSON.stringify(headers)} ${elapsed}`);
  }
});

Deno.test("readJson: stream infinito por pedaço lento, abaixo e acima de 1 MB: 408 no prazo", async () => {
  const small = stalledBody(Array.from({ length: 5 }, () => new Uint8Array(1000)));
  assertEquals(await readJson(new Request("http://local/x", { method: "POST", body: small.body }), 50), { status: 408 });
  const big = stalledBody(Array.from({ length: 3 }, () => new Uint8Array(600_000)));
  assertEquals(await readJson(new Request("http://local/x", { method: "POST", body: big.body }), 50), { status: 408 });
});

// Codex da B3.20b1d: 1.048.577 B num pedaço, stream que nunca fecha, prazo de 20 ms deu 413 em 26 ms
Deno.test("readJson: 1.048.577 B e o stream nunca fecha, prazo de 20 ms: 408 (nunca 413 sem o fim do corpo)", async () => {
  for (const headers of [{ "content-length": "1048577" }, {} as Record<string, string>]) {
    const { body, cancelled } = stalledBody([new Uint8Array(1_048_577)]);
    const start = Date.now();
    const res = await readJson(new Request("http://local/x", { method: "POST", headers, body }), 20);
    const elapsed = Date.now() - start;
    assertEquals([res, cancelled(), elapsed >= 15 && elapsed < 1_000], [{ status: 408 }, true, true],
      `${JSON.stringify(headers)} ${elapsed}`);
  }
});

// corpo que quebra no meio não foi lido até o fim: 400, mesmo já acima de 1 MB
Deno.test("readJson: corpo que quebra no meio, abaixo e acima de 1 MB: 400", async () => {
  for (const chunks of [[new Uint8Array([0x7b])], [new Uint8Array(1_048_577)]]) {
    let i = 0;
    const body = new ReadableStream<Uint8Array>({
      pull(controller) {
        if (i < chunks.length) controller.enqueue(chunks[i++]);
        else controller.error(new TypeError("conexão caiu"));
      },
    });
    assertEquals(await readJson(new Request("http://local/x", { method: "POST", body })), { status: 400 });
  }
});

Deno.test("readJson: cancel que nunca resolve não prende a resposta", async () => {
  for (const [chunks, status] of [[[new Uint8Array([0x7b])], 408], [[new Uint8Array(1_048_577)], 408]] as const) {
    const { body, cancelled } = stalledBody([...chunks], true);
    const start = Date.now();
    const res = await readJson(new Request("http://local/x", { method: "POST", body }), 50);
    assertEquals([res, cancelled(), Date.now() - start < 1_000], [{ status }, true, true]);
  }
});

// envia 1 byte a cada intervalo até parar (e então fecha); o cancel limpa o timer pendente
function pingingBody(everyMs: number, stopAfterMs: number) {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const start = Date.now();
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      return new Promise<void>((resolve) => {
        timer = setTimeout(() => {
          if (Date.now() - start >= stopAfterMs) controller.close();
          else controller.enqueue(new Uint8Array([0x20]));
          resolve();
        }, everyMs);
      });
    },
    cancel() {
      clearTimeout(timer);
    },
  });
  return body;
}

Deno.test("readJson: prazo absoluto desde a entrada, não por leitura (1 byte a cada 20 ms, prazo de 100 ms): 408", async () => {
  const start = Date.now();
  const res = await readJson(new Request("http://local/x", { method: "POST", body: pingingBody(20, 1_000) }), 100);
  const elapsed = Date.now() - start;
  // com o timer renovado a cada leitura, o envio só acaba em 1 s e vira 400 (JSON inválido)
  assertEquals([res, elapsed >= 90 && elapsed < 300], [{ status: 408 }, true], String(elapsed));
});

const gc = (globalThis as { gc?: () => void }).gc;
function memory(): number {
  const m = Deno.memoryUsage();
  return m.heapUsed + m.external;
}

Deno.test({
  name: "readJson: drenar 100 MB em pedaços de 64 KB cresce menos de 20 MB de memória (gc exposto)",
  ignore: typeof gc !== "function",
  fn: async () => {
    const total = 100 * 1_048_576;
    const chunk = 65_536;
    gc!();
    const base = memory();
    let peak = base;
    let sent = 0;
    const body = new ReadableStream<Uint8Array>({
      pull(controller) {
        if (sent >= total) return controller.close();
        // mede a cada 4 MB, depois de recolher o lixo: só sobra o que o readJson ainda segura
        if (sent % (64 * chunk) === 0) {
          gc!();
          peak = Math.max(peak, memory());
        }
        controller.enqueue(new Uint8Array(chunk));
        sent += chunk;
      },
    });
    assertEquals(await readJson(new Request("http://local/x", { method: "POST", body })), { status: 413 });
    const growth = peak - base;
    assert(growth < 20 * 1_048_576, `cresceu ${Math.round(growth / 1_048_576)} MB`);
  },
});

Deno.test("readJson: até 1 MB continua igual (JSON válido 200, inválido 400)", async () => {
  const ok = new Request("http://local/x", { method: "POST", body: JSON.stringify({ a: 1 }) });
  assertEquals(await readJson(ok), { status: 200, value: { a: 1 } });
  const bad = new Request("http://local/x", { method: "POST", body: "{" });
  assertEquals(await readJson(bad), { status: 400 });
  const empty = new Request("http://local/x", { method: "POST" });
  assertEquals(await readJson(empty), { status: 400 });
});

Deno.test("errorInfo: lista permitida; nunca reflete mensagem, URL, token, path, GET, e-mail ou texto do erro", () => {
  const leak = "GET /ws/abc.png?token=segredo falhou para pessoa@example.com";
  class StorageApiError extends Error {}
  class SegredoToken extends Error {}
  const cases: [unknown, string][] = [
    [new Error(leak), "Error"],
    [new StorageApiError(leak), "Error"],
    [new SegredoToken(leak), "Error"],
    [new TypeError(leak), "TypeError"],
    [new DOMException(leak, "TimeoutError"), "TimeoutError"],
    [new DOMException(leak, "SegredoToken"), "DOMException"],
    [Object.assign(new Error(leak), { status: 404 }), "http_404"],
    [{ message: leak, statusCode: "400" }, "http_400"],
    [{ message: leak, code: "42501", details: leak, hint: leak }, "42501"],
    [{ message: leak, code: "XX000" }, "XX000"],
    [{ message: leak, code: "22P02" }, "22P02"],
    // B3.20b1e: cota de anexos na confirmação (flow_asset_mark_uploaded)
    [{ message: leak, code: "53400" }, "53400"],
    // SQLSTATE de classe conhecida mas fora da lista
    [{ code: "53401" }, "desconhecido"],
    [{ code: "22TOK" }, "desconhecido"],
    [{ code: "P0ABC" }, "desconhecido"],
    [{ code: "42883" }, "desconhecido"],
    [{ message: leak, code: "PGRST116" }, "PGRST116"],
    [{ message: leak, code: leak }, "desconhecido"],
    // Codex: telefone no status, status fora de 100 a 599, code de 5 letras, classe de SQLSTATE inventada,
    // constructor.name do próprio objeto
    [{ status: 81999998888 }, "desconhecido"],
    [{ status: 99 }, "desconhecido"],
    [{ status: 600 }, "desconhecido"],
    [{ status: 404.5 }, "desconhecido"],
    [{ statusCode: "999" }, "desconhecido"],
    [{ code: "ALICE" }, "desconhecido"],
    [{ code: "99123" }, "desconhecido"],
    [{ constructor: { name: "SegredoToken" } }, "desconhecido"],
    [{}, "desconhecido"],
    [leak, "desconhecido"],
    [null, "desconhecido"],
  ];
  for (const [err, code] of cases) {
    const info = errorInfo(err);
    assertEquals(info, { codigo: code }, String(code));
    const text = JSON.stringify(info);
    for (const bad of ["token", "Token", "segredo", "Segredo", "/ws/", "abc.png", "GET", "@example.com", "ALICE", "8199"]) {
      assertEquals(text.includes(bad), false, `${code}: "${bad}"`);
    }
  }
});

// valor que muda a cada leitura: na 1ª devolve "primeiro", depois "depois"
function flip(primeiro: unknown, depois: unknown): { get: () => unknown; reads: () => number } {
  let n = 0;
  return { get: () => (n++ === 0 ? primeiro : depois), reads: () => n };
}

Deno.test("errorCode: getter e Proxy lidos uma vez; getter que lança e Proxy revogado dão desconhecido sem lançar", () => {
  const isca = "segredo token 81999998888";
  // 1ª leitura inválida e a 2ª válida: lido uma vez, nunca chega à 2ª
  for (const field of ["status", "statusCode", "code"]) {
    const f = flip(isca, field === "status" ? 404 : field === "statusCode" ? "404" : "P0001");
    const err = Object.defineProperty({}, field, { get: f.get });
    assertEquals([errorCode(err), f.reads()], ["desconhecido", 1], field);
  }
  // 1ª leitura válida e a 2ª com texto: devolve o valor validado, lido uma vez
  const st = flip(404, isca);
  assertEquals([errorCode(Object.defineProperty({}, "status", { get: st.get })), st.reads()], ["http_404", 1]);
  const cd = flip("P0002", isca);
  assertEquals([errorCode(Object.defineProperty({}, "code", { get: cd.get })), cd.reads()], ["P0002", 1]);
  // Proxy que devolve texto em todo campo
  assertEquals(errorCode(new Proxy({}, { get: () => isca })), "desconhecido");
  // getter que lança, Proxy cujo get lança e Proxy revogado
  assertEquals(errorCode(Object.defineProperty({}, "status", { get: () => { throw new Error(isca); } })), "desconhecido");
  assertEquals(errorCode(new Proxy({}, { get: () => { throw new Error(isca); } })), "desconhecido");
  const revocable = Proxy.revocable({}, {});
  revocable.revoke();
  assertEquals(errorCode(revocable.proxy), "desconhecido");
  assertEquals(errorInfo(revocable.proxy), { codigo: "desconhecido" });
});

// B5.4c: readBody, o mesmo leitor do readJson devolvendo os bytes (corpo de formulário do descadastro de um clique)
import { readBody } from "./http.ts";

Deno.test("readBody: formulário, JSON vazio e sem corpo dão 200 com os bytes", async () => {
  const form = new Request("http://local/x", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: "List-Unsubscribe=One-Click",
  });
  const res = await readBody(form);
  assertEquals(res.status, 200);
  assertEquals(res.status === 200 && new TextDecoder().decode(res.bytes), "List-Unsubscribe=One-Click");
  const empty = await readBody(new Request("http://local/x", { method: "POST", body: "{}" }));
  assertEquals(empty.status === 200 && new TextDecoder().decode(empty.bytes), "{}");
  assertEquals(await readBody(new Request("http://local/x", { method: "POST" })), { status: 200, bytes: new Uint8Array(0) });
  // exatamente 1 MB passa
  const mb = await readBody(new Request("http://local/x", { method: "POST", body: new Uint8Array(1_048_576) }));
  assertEquals(mb.status === 200 && mb.bytes.byteLength, 1_048_576);
});

Deno.test("readBody: 1 MB + 1 (com e sem Content-Length) e 20 MB dão 413 depois de ler até o fim, sem cancelar", async () => {
  for (const headers of [{ "content-length": "1048577" }, {} as Record<string, string>]) {
    const { body, state } = trackedBody(oneMbPlusOne());
    assertEquals(await readBody(new Request("http://local/x", { method: "POST", headers, body })), { status: 413 });
    assertEquals(state(), { cancelled: false, ended: true, read: 1_048_577 }, JSON.stringify(headers));
  }
  const mb = 1_048_576;
  const { body, state } = trackedBody(Array.from({ length: 20 }, () => new Uint8Array(mb)));
  assertEquals(await readBody(new Request("http://local/x", { method: "POST", body })), { status: 413 });
  assertEquals(state(), { cancelled: false, ended: true, read: 20 * mb });
  // Content-Length acima de 1 MB sem corpo: 413, como no readJson
  const noBody = new Request("http://local/x", { method: "POST", headers: { "content-length": "1048577" } });
  assertEquals(await readBody(noBody), { status: 413 });
});

Deno.test("readBody: corpo parado (1 byte e depois nada; acima de 1 MB e nunca fecha): 408 no prazo e cancelado", async () => {
  for (const chunks of [[new Uint8Array([0x4c])], [new Uint8Array(1_048_577)]]) {
    for (const headers of [{ "content-length": "5" }, {} as Record<string, string>]) {
      const { body, cancelled } = stalledBody([...chunks]);
      const start = Date.now();
      const res = await readBody(new Request("http://local/x", { method: "POST", headers, body }), 50);
      const elapsed = Date.now() - start;
      assertEquals([res, cancelled(), elapsed >= 40 && elapsed < 1_000], [{ status: 408 }, true, true],
        `${chunks[0].byteLength} ${JSON.stringify(headers)} ${elapsed}`);
    }
  }
});

Deno.test("readBody: prazo absoluto desde a entrada, não por leitura (1 byte a cada 20 ms, prazo de 100 ms): 408", async () => {
  const start = Date.now();
  const res = await readBody(new Request("http://local/x", { method: "POST", body: pingingBody(20, 1_000) }), 100);
  const elapsed = Date.now() - start;
  // com o timer renovado a cada leitura, o envio só acabaria em 1 s e daria 200
  assertEquals([res, elapsed >= 90 && elapsed < 300], [{ status: 408 }, true], String(elapsed));
});

Deno.test("readBody: corpo que quebra no meio, abaixo e acima de 1 MB: 400; cancel que nunca resolve não prende", async () => {
  for (const chunks of [[new Uint8Array([0x4c])], [new Uint8Array(1_048_577)]]) {
    let i = 0;
    const body = new ReadableStream<Uint8Array>({
      pull(controller) {
        if (i < chunks.length) controller.enqueue(chunks[i++]);
        else controller.error(new TypeError("conexão caiu"));
      },
    });
    assertEquals(await readBody(new Request("http://local/x", { method: "POST", body })), { status: 400 });
  }
  const { body, cancelled } = stalledBody([new Uint8Array([0x4c])], true);
  const start = Date.now();
  const res = await readBody(new Request("http://local/x", { method: "POST", body }), 50);
  assertEquals([res, cancelled(), Date.now() - start < 1_000], [{ status: 408 }, true, true]);
});

Deno.test({
  name: "readBody: drenar 100 MB em pedaços de 64 KB cresce menos de 20 MB de memória (gc exposto)",
  ignore: typeof gc !== "function",
  fn: async () => {
    const total = 100 * 1_048_576;
    const chunk = 65_536;
    gc!();
    const base = memory();
    let peak = base;
    let sent = 0;
    const body = new ReadableStream<Uint8Array>({
      pull(controller) {
        if (sent >= total) return controller.close();
        if (sent % (64 * chunk) === 0) {
          gc!();
          peak = Math.max(peak, memory());
        }
        controller.enqueue(new Uint8Array(chunk));
        sent += chunk;
      },
    });
    assertEquals(await readBody(new Request("http://local/x", { method: "POST", body })), { status: 413 });
    const growth = peak - base;
    assert(growth < 20 * 1_048_576, `cresceu ${Math.round(growth / 1_048_576)} MB`);
  },
});
