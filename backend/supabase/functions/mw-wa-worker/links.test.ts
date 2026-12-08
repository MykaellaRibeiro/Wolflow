// deno test --allow-env supabase/functions/mw-wa-worker/links.test.ts: links rastreados dos envios de grupo (B11), sem
// rede: achar os links do texto, trocar pelos códigos, a base do endereço e a chamada da register_wa_links.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { DEFAULT_LINK_BASE, envLinkBase, findLinks, linkBase, MAX_LINKS, publicBase, replaceLinks, trackedText } from "./links.ts";

const BASE = DEFAULT_LINK_BASE;
const TOKEN = "55555555-5555-4555-8555-555555555555";
const urls = (text: string) => findLinks(text).map((f) => f.url);

Deno.test("findLinks: http e https na ordem; pontuação do fim fora; parêntese do próprio link fica", () => {
  assertEquals(urls("Veja https://a.com.br/x?y=1&z=2, e (http://b.com/c). Fim"), ["https://a.com.br/x?y=1&z=2", "http://b.com/c"]);
  assertEquals(urls("https://pt.wikipedia.org/wiki/A_(b) e HTTPS://C.COM/D!"), ["https://pt.wikipedia.org/wiki/A_(b)", "HTTPS://C.COM/D"]);
  assertEquals(urls("sem link, javascript:alert(1), ftp://a.com/x, www.a.com e http:// solto"), []);
  assertEquals(urls(`https://a.com/${"x".repeat(2040)} https://b.com`), ["https://b.com"]);
});

Deno.test(`findLinks: no máximo ${MAX_LINKS} links; os seguintes ficam como estão`, () => {
  const text = [1, 2, 3, 4, 5, 6, 7].map((i) => `https://a.com/${i}`).join(" ");
  assertEquals(urls(text), [1, 2, 3, 4, 5].map((i) => `https://a.com/${i}`));
});

Deno.test("replaceLinks: troca só os trechos achados, cada um pelo seu caminho", () => {
  const text = "A https://a.com/x B https://a.com/x C https://z.com";
  const found = findLinks(text).slice(0, 2);
  assertEquals(replaceLinks(text, found, ["loja/x", "loja/x-2"], BASE),
    `A ${BASE}loja/x B ${BASE}loja/x-2 C https://z.com`);
});

Deno.test("B11h linkBase: sem valor, o padrão da rota /l/ do front; só https canônico terminando em /; o resto não rastreia", () => {
  assertEquals(BASE, "https://wolflowv1.lovable.app/l/");
  for (const empty of [undefined, "", "  "]) assertEquals(linkBase(empty), BASE, String(empty));
  assertEquals(linkBase("https://links.exemplo.com.br/l/"), "https://links.exemplo.com.br/l/");
  assertEquals(linkBase(" https://links.exemplo.com.br/ "), "https://links.exemplo.com.br/");
  for (const bad of [
    "http://wolflowv1.lovable.app/l/", "não é url", "https://wolflowv1.lovable.app/l", "https://wolflowv1.lovable.app/l/?a=1",
    "https://wolflowv1.lovable.app/l/#x", "https://u:p@wolflowv1.lovable.app/l/", "https://WOLFLOWV1.lovable.app/l/",
    "javascript:alert(1)//",
  ]) {
    assertEquals(linkBase(bad), null, bad);
  }
});

function io(reply: () => Promise<unknown>) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const logs: string[] = [];
  return {
    calls,
    logs,
    io: {
      rpc: (fn: string, args: Record<string, unknown>) => (calls.push({ fn, args }), reply()),
      log: (level: string, entry: Record<string, unknown>) => logs.push(`${level} ${JSON.stringify(entry)}`),
    },
  };
}

// B39: a resposta da register_wa_links_named: código e caminho (<slug da empresa>/<nome do link>)
const named = (...paths: string[]) => paths.map((caminho, i) => ({ code: `AAAAAAAAA${i + 1}`, caminho }));

Deno.test("trackedText: register_wa_links_named com o envio, o token e os links; o texto sai com os caminhos", async () => {
  const t = io(() => Promise.resolve(named("rei-da-cutelaria/colecao-verao", "rei-da-cutelaria/lancamento-nov")));
  const out = await trackedText(t.io, "Oi https://a.com/colecao-verao e http://b.com", 10, TOKEN, BASE, {});
  assertEquals(out, `Oi ${BASE}rei-da-cutelaria/colecao-verao e ${BASE}rei-da-cutelaria/lancamento-nov`);
  assertEquals(t.calls, [{ fn: "register_wa_links_named", args: { p_send_id: 10, p_attempt_token: TOKEN,
    p_urls: ["https://a.com/colecao-verao", "http://b.com"] } }]);
});

Deno.test("trackedText: sem link, sem texto, sem envio ou sem base: o texto original e nenhuma chamada", async () => {
  const t = io(() => Promise.resolve(named("loja/a")));
  assertEquals(await trackedText(t.io, "sem link", 10, TOKEN, BASE, {}), "sem link");
  assertEquals(await trackedText(t.io, null, 10, TOKEN, BASE, {}), null);
  assertEquals(await trackedText(t.io, "https://a.com", null, TOKEN, BASE, {}), "https://a.com");
  assertEquals(await trackedText(t.io, "https://a.com", 10, TOKEN, null, {}), "https://a.com");
  assertEquals(t.calls.length, 0);
  assert(t.logs.some((l) => l.includes("sem_base")), JSON.stringify(t.logs));
  assertEquals(t.logs.join("").includes("a.com"), false);
});

Deno.test("trackedText: falha da RPC (42883, erro ou resposta fora do formato) manda o texto original; log só com o código", async () => {
  const text = "Oi https://a.com/segredo-do-link";
  const cases: [() => Promise<unknown>, string][] = [
    [() => Promise.reject(Object.assign(new Error(`erro de banco em register_wa_links_named (42883) ${text}`), { codigo: "42883" })), "42883"],
    [() => Promise.reject(new Error(`rede ${text}`)), "desconhecido"],
    [() => Promise.resolve(["AAAAAAAAA1"]), "resposta"],
    [() => Promise.resolve(named("loja/a", "loja/b")), "resposta"],
    [() => Promise.resolve(named("Loja/A")), "resposta"],
    [() => Promise.resolve(named("loja/a?utm_source=x")), "resposta"],
    [() => Promise.resolve(named(`loja/${"a".repeat(41)}`)), "resposta"],
    [() => Promise.resolve([{ code: "curto", caminho: "loja/a" }]), "resposta"],
    [() => Promise.resolve(null), "resposta"],
  ];
  for (const [reply, code] of cases) {
    const t = io(reply);
    assertEquals(await trackedText(t.io, text, 10, TOKEN, BASE, { job_id: 7 }), text, code);
    const logs = t.logs.join("\n");
    assert(logs.includes(`"codigo":"${code}"`) && logs.includes('"job_id":7'), logs);
    assertEquals(logs.includes("segredo-do-link") || logs.includes("a.com"), false, logs);
  }
});

Deno.test("B11b e B39: nem com o caminho mais curto cabe: o original, sem register; cabe só com o caminho real: troca; não cabe depois: o original", async () => {
  const text = "Oi https://a.co fim";
  const asked: string[] = [];
  const t = io(() => Promise.resolve(named("loja/link")));
  // antes do registro, o texto com o caminho mais curto possível ("a/a")
  const out = await trackedText(t.io, text, 10, TOKEN, BASE, { job_id: 7 }, (s) => (asked.push(s), false));
  assertEquals([out, t.calls.length], [text, 0]);
  assertEquals(asked, [`Oi ${BASE}a/a fim`]);
  const logs = t.logs.join("\n");
  assert(logs.includes('"codigo":"teto"') && logs.includes('"job_id":7'), logs);
  assertEquals(logs.includes("a.co"), false, logs);
  const ok = io(() => Promise.resolve(named("loja/link")));
  assertEquals(await trackedText(ok.io, text, 10, TOKEN, BASE, {}, () => true), `Oi ${BASE}loja/link fim`);
  // cabe com "a/a", não com o caminho de verdade: registra e sai o original
  const late = io(() => Promise.resolve(named("loja/link")));
  const limit = `Oi ${BASE}a/a fim`.length;
  assertEquals(await trackedText(late.io, text, 10, TOKEN, BASE, {}, (s) => s.length <= limit), text);
  assertEquals(late.calls.length, 1);
  assert(late.logs.join("").includes('"codigo":"teto"'));
});

// B39: a base pública
Deno.test("B39 publicBase: https canônico, sem / no fim (tirada), sem usuário, query nem #; o resto não vale", () => {
  assertEquals(publicBase("https://wolflowv1.lovable.app"), "https://wolflowv1.lovable.app");
  assertEquals(publicBase(" https://links.loja.com.br/ "), "https://links.loja.com.br");
  assertEquals(publicBase("https://links.loja.com.br/app"), "https://links.loja.com.br/app");
  for (const bad of ["http://wolflowv1.lovable.app", "https://u:p@x.com", "https://x.com/?a=1", "https://x.com/#a", "nada",
    "https://X.com"]) {
    assertEquals(publicBase(bad), null, bad);
  }
});

Deno.test("B39 envLinkBase: MW_PUBLIC_BASE_URL + /l/, lida a cada chamada (trocar o secret muda sem deploy); sem ela, a da B11h ou o padrão", () => {
  const keep = { pub: Deno.env.get("MW_PUBLIC_BASE_URL"), link: Deno.env.get("MW_LINK_BASE_URL") };
  try {
    Deno.env.delete("MW_PUBLIC_BASE_URL");
    Deno.env.delete("MW_LINK_BASE_URL");
    assertEquals(envLinkBase(), DEFAULT_LINK_BASE);
    Deno.env.set("MW_LINK_BASE_URL", "https://links.loja.com.br/l/");
    assertEquals(envLinkBase(), "https://links.loja.com.br/l/");
    Deno.env.set("MW_PUBLIC_BASE_URL", "https://wolflow.loja.com.br");
    assertEquals(envLinkBase(), "https://wolflow.loja.com.br/l/");
    Deno.env.set("MW_PUBLIC_BASE_URL", "https://outra.com.br/");
    assertEquals(envLinkBase(), "https://outra.com.br/l/");
    Deno.env.set("MW_PUBLIC_BASE_URL", "http://outra.com.br");
    assertEquals(envLinkBase(), null);
  } finally {
    for (const [k, v] of [["MW_PUBLIC_BASE_URL", keep.pub], ["MW_LINK_BASE_URL", keep.link]] as const) {
      if (v === undefined) Deno.env.delete(k);
      else Deno.env.set(k, v);
    }
  }
});

Deno.test("B39 trackedText: o link visível não tem UTM nem o destino; o register leva os links como foram escritos", async () => {
  const urls = ["https://loja.com.br/colecao-verao?utm_source=insta", "https://loja.com.br"];
  const t = io(() => Promise.resolve(named("rei-da-cutelaria/colecao-verao", "rei-da-cutelaria/lancamento-nov")));
  const out = await trackedText(t.io, `A ${urls[0]} B ${urls[1]}`, 10, TOKEN, BASE, {});
  assertEquals(out, "A https://wolflowv1.lovable.app/l/rei-da-cutelaria/colecao-verao B " +
    "https://wolflowv1.lovable.app/l/rei-da-cutelaria/lancamento-nov");
  assertEquals(/utm|loja\.com\.br/.test(out ?? ""), false);
  assertEquals(t.calls[0].args.p_urls, urls);
});
