import { expect, test, type Page, type Route } from "@playwright/test";

// Rota pública /l/:code (B11h, Manywolf docs/lovable-prompts/link-1.md; 03-FLUXO 15). Simulado por page.route: a mw-link
// (POST com { code }) e o destino (respondido aqui, sem abrir site de fora). Real, só com PROVA_PUBLICADA=1 e contra o
// front publicado (a mw-link só aceita a origem publicada e o preview do Lovable; de localhost responde 403): o código
// toZrOBmu8p sai para reidacutelaria.com.br com utm_ (o destino é parado no primeiro pedido, sem carregar a loja) e um
// código inexistente mostra "Link não encontrado.". Sem login.
const CODIGO = "Ab3dE5gH7k";
const DESTINO =
  "https://loja.exemplo.com.br/oferta?utm_source=whatsapp&utm_medium=grupo&utm_campaign=lancamento&utm_id=w-1a2b3c4d";
const NAO_ENCONTRADO = "Link não encontrado.";

type Pedido = { metodo: string; url: string; corpo: unknown; cabecalhos: Record<string, string> };

const CORS = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "content-type",
  "access-control-allow-methods": "POST, OPTIONS",
};

// A mw-link simulada: guarda cada POST e responde o que o teste pedir.
async function mwLink(page: Page) {
  const s = {
    pedidos: [] as Pedido[],
    resposta: { status: 200, json: { url: DESTINO } as unknown },
  };
  await page.route(/\/functions\/v1\/mw-link/, async (route) => {
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fulfill({ status: 204, headers: CORS });
    s.pedidos.push({
      metodo: req.method(),
      url: req.url(),
      corpo: req.postDataJSON(),
      cabecalhos: await req.allHeaders(),
    });
    return route.fulfill({ status: s.resposta.status, headers: CORS, json: s.resposta.json });
  });
  return s;
}

// O destino não é aberto de verdade: o primeiro pedido para ele é guardado e respondido com uma página vazia.
async function destinoParado(page: Page, host: RegExp) {
  const abertos: string[] = [];
  await page.route(host, (route: Route) => {
    abertos.push(route.request().url());
    return route.fulfill({ status: 200, contentType: "text/html", body: "<p>destino</p>" });
  });
  return abertos;
}

test("link curto simulado: destino válido abre com o endereço exato, 404, javascript:, curto, sem login", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const console_: string[] = [];
  page.on("console", (m) => console_.push(m.text()));
  const s = await mwLink(page);
  const abertos = await destinoParado(page, /loja\.exemplo\.com\.br/);

  await test.step("destino válido: um POST com o código no corpo e a página troca para o destino exato", async () => {
    await page.goto(`/l/${CODIGO}`);
    await page.waitForURL(DESTINO, { timeout: 30_000 });
    expect(abertos).toEqual([DESTINO]);
    expect(s.pedidos).toHaveLength(1);
    const p = s.pedidos[0]!;
    expect(p.metodo).toBe("POST");
    expect(new URL(p.url).pathname).toBe("/functions/v1/mw-link");
    expect(p.url).not.toContain(CODIGO);
    expect(p.corpo).toEqual({ code: CODIGO });
    expect(p.cabecalhos["content-type"]).toBe("application/json");
    expect(p.cabecalhos["authorization"]).toBeUndefined();
    expect(p.cabecalhos["apikey"]).toBeUndefined();
    expect(p.cabecalhos["referer"]).toBeUndefined();
  });

  await test.step("404: Link não encontrado., sem botão e sem ir para o login", async () => {
    s.resposta = { status: 404, json: { erro: "Link não encontrado." } };
    await page.goto(`/l/${CODIGO}`);
    await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    await expect(page.getByRole("button")).toHaveCount(0);
    await expect(page.getByRole("link")).toHaveCount(0);
    await expect(page.getByRole("navigation", { name: "Principal" })).toHaveCount(0);
    expect(new URL(page.url()).pathname).toBe(`/l/${CODIGO}`);
    await page.screenshot({ path: foto("link-404"), animations: "disabled" });
  });

  for (const ruim of ["javascript:alert(1)", "data:text/html,oi", "/dashboard", "ftp://x.com/a"]) {
    await test.step(`destino recusado: ${ruim}`, async () => {
      s.resposta = { status: 200, json: { url: ruim } };
      await page.goto(`/l/${CODIGO}`);
      await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
      expect(new URL(page.url()).pathname).toBe(`/l/${CODIGO}`);
    });
  }

  await test.step("código fora do formato: Link não encontrado. sem chamar o servidor", async () => {
    const antes = s.pedidos.length;
    await page.goto("/l/abc");
    await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    expect(s.pedidos).toHaveLength(antes);
  });

  await test.step("o código não fica no armazenamento nem no console", async () => {
    const guardado = await page.evaluate(() =>
      JSON.stringify({ ...localStorage, ...sessionStorage }),
    );
    expect(guardado).not.toContain(CODIGO);
    expect(console_.filter((t) => t.includes(CODIGO) || t.includes("loja.exemplo"))).toEqual([]);
  });
});

test("link curto simulado: carregando, tema claro com o sistema escuro e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(90_000);
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  await page.emulateMedia({ colorScheme: "dark" });
  await page.setViewportSize({ width: 390, height: 844 });
  // A mw-link só responde quando o teste solta: dá para ver o carregando.
  let soltar: () => void = () => {};
  const solta = new Promise<void>((r) => (soltar = r));
  await page.route(/\/functions\/v1\/mw-link/, async (route) => {
    if (route.request().method() === "OPTIONS")
      return route.fulfill({ status: 204, headers: CORS });
    await solta;
    return route.fulfill({ status: 404, headers: CORS, json: { erro: "Link não encontrado." } });
  });

  await page.goto(`/l/${CODIGO}`);
  await expect(page.getByRole("status")).toHaveText("Abrindo o link…", { timeout: 30_000 });
  const main = page.getByRole("main");
  expect(await main.evaluate((el) => getComputedStyle(el).colorScheme)).toBe("light");
  // O fundo é o --background do tema claro (#F6F2FE), mesmo com o sistema escuro.
  expect(await main.evaluate((el) => getComputedStyle(el).backgroundColor)).toBe(
    "rgb(246, 242, 254)",
  );
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(
    true,
  );
  await page.screenshot({ path: foto("link-390-abrindo"), animations: "disabled" });

  soltar();
  await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO);
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(
    true,
  );
  await page.screenshot({ path: foto("link-390-nao-encontrado"), animations: "disabled" });
});

// Link com o nome da loja (B11i, link-2) no mesmo endereço do link por nome da B39 (recados-front.md:925-928):
// /l/<loja>/<código> manda { tipo: "l", loja, nome: <código> } e o servidor acha pelo código; a loja não aparece na tela.
const LOJA = "lojadeteste";

test("link com o nome da loja simulado (B11i): destino exato, 404, fora do formato e o POST com loja e nome", async ({
  page,
}) => {
  test.setTimeout(90_000);
  const s = await mwLink(page);
  const abertos = await destinoParado(page, /loja\.exemplo\.com\.br/);

  await test.step("destino válido: um POST com a loja e o código como nome; a página troca para o destino exato", async () => {
    await page.goto(`/l/${LOJA}/${CODIGO}`);
    await page.waitForURL(DESTINO, { timeout: 30_000 });
    expect(abertos).toEqual([DESTINO]);
    expect(s.pedidos).toHaveLength(1);
    const p = s.pedidos[0]!;
    expect(p.metodo).toBe("POST");
    expect(new URL(p.url).pathname).toBe("/functions/v1/mw-link");
    expect(p.corpo).toEqual({ tipo: "l", loja: LOJA, nome: CODIGO });
    expect(p.url).not.toContain(LOJA);
  });

  await test.step("404: Link não encontrado., sem o nome da loja na tela", async () => {
    s.resposta = { status: 404, json: { erro: "Link não encontrado." } };
    await page.goto(`/l/${LOJA}/${CODIGO}`);
    await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    await expect(page.getByText(LOJA)).toHaveCount(0);
    await expect(page.getByRole("button")).toHaveCount(0);
  });

  await test.step("loja ou nome fora do formato: Link não encontrado. sem chamar o servidor", async () => {
    const antes = s.pedidos.length;
    for (const caminho of [`/l/${LOJA}/Abc`, `/l/Loja/${CODIGO}`, `/l/${LOJA}/a--b`]) {
      await page.goto(caminho);
      await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    }
    expect(s.pedidos).toHaveLength(antes);
  });

  await test.step("o nome da loja não fica no armazenamento", async () => {
    const guardado = await page.evaluate(() =>
      JSON.stringify({ ...localStorage, ...sessionStorage }),
    );
    expect(guardado).not.toContain(LOJA);
  });
});

// B39 (Manywolf docs/recados-front.md:919-928): os links públicos com nome legível. /l/<loja>/<nome> e /g/<loja>/<nome>
// mandam { tipo, loja, nome } à mw-link e trocam a página pelo destino; o convite do grupo, o destino e a UTM nunca
// aparecem na tela. Simulado: a mw-link e o destino (parado no primeiro pedido). Loja, nomes e convite fictícios.
const NOME_LINK = "oferta-de-natal";
const NOME_GRUPO = "vip-lancamento";
const CONVITE = "https://chat.whatsapp.com/AbCdEfGhIjKlMnOpQr12";
const REDE = "Não foi possível abrir o link agora. Tente de novo em instantes.";
const CHEIO = "Este grupo está cheio. Tente de novo em alguns minutos.";
const INDISPONIVEL = "Link indisponível agora. Tente de novo em instantes.";

test("B39 /l/<loja>/<nome>: destino exato, 404, 503 e rede com o texto de rede, javascript: recusado, nada guardado", async ({
  page,
}) => {
  test.setTimeout(120_000);
  const console_: string[] = [];
  page.on("console", (m) => console_.push(m.text()));
  const s = await mwLink(page);
  const abertos = await destinoParado(page, /loja\.exemplo\.com\.br/);

  await test.step("destino válido: POST { tipo: l, loja, nome } e a página troca para o destino exato", async () => {
    await page.goto(`/l/${LOJA}/${NOME_LINK}`);
    await page.waitForURL(DESTINO, { timeout: 30_000 });
    expect(abertos).toEqual([DESTINO]);
    expect(s.pedidos).toHaveLength(1);
    const p = s.pedidos[0]!;
    expect(p.corpo).toEqual({ tipo: "l", loja: LOJA, nome: NOME_LINK });
    expect(new URL(p.url).pathname).toBe("/functions/v1/mw-link");
    expect(p.url).not.toContain(NOME_LINK);
    expect(p.cabecalhos["authorization"]).toBeUndefined();
    expect(p.cabecalhos["apikey"]).toBeUndefined();
    expect(p.cabecalhos["referer"]).toBeUndefined();
  });

  await test.step("404: Link não encontrado., sem a loja nem o nome na tela", async () => {
    s.resposta = { status: 404, json: {} };
    await page.goto(`/l/${LOJA}/${NOME_LINK}`);
    await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    await expect(page.getByText(LOJA)).toHaveCount(0);
    await expect(page.getByText(NOME_LINK)).toHaveCount(0);
    await expect(page.getByRole("button")).toHaveCount(0);
  });

  await test.step("503 (mesmo com erro no corpo) e rede: o texto de rede", async () => {
    s.resposta = { status: 503, json: { erro: INDISPONIVEL } };
    await page.goto(`/l/${LOJA}/${NOME_LINK}`);
    await expect(page.getByRole("alert")).toHaveText(REDE, { timeout: 30_000 });
    await page.route(/\/functions\/v1\/mw-link/, (route) =>
      route.request().method() === "OPTIONS" ? route.fallback() : route.abort("failed"),
    );
    await page.goto(`/l/${LOJA}/${NOME_LINK}`);
    await expect(page.getByRole("alert")).toHaveText(REDE, { timeout: 30_000 });
    await page.unroute(/\/functions\/v1\/mw-link/);
  });

  await test.step("destino javascript: (e outros fora de http/https) recusado", async () => {
    const s2 = await mwLink(page);
    for (const ruim of ["javascript:alert(1)", "data:text/html,oi", "/dashboard"]) {
      s2.resposta = { status: 200, json: { url: ruim } };
      await page.goto(`/l/${LOJA}/${NOME_LINK}`);
      await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
      expect(new URL(page.url()).pathname).toBe(`/l/${LOJA}/${NOME_LINK}`);
    }
  });

  await test.step("nada do endereço nem do destino no armazenamento ou no console", async () => {
    const guardado = await page.evaluate(() =>
      JSON.stringify({ ...localStorage, ...sessionStorage }),
    );
    for (const t of [LOJA, NOME_LINK, "loja.exemplo", "utm_"]) {
      expect(guardado).not.toContain(t);
      expect(console_.filter((c) => c.includes(t))).toEqual([]);
    }
  });
});

test("B39 /g/<loja>/<nome>: o convite exato sem aparecer, cheio e indisponível como vieram, 404, rede, javascript: e fora do formato", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const console_: string[] = [];
  page.on("console", (m) => console_.push(m.text()));
  const s = await mwLink(page);
  s.resposta = { status: 200, json: { url: CONVITE } };
  const abertos = await destinoParado(page, /chat\.whatsapp\.com/);

  await test.step("convite: POST { tipo: g, loja, nome } e a página troca para o convite exato", async () => {
    await page.goto(`/g/${LOJA}/${NOME_GRUPO}`);
    await page.waitForURL(CONVITE, { timeout: 30_000 });
    expect(abertos).toEqual([CONVITE]);
    expect(s.pedidos.map((p) => p.corpo)).toEqual([{ tipo: "g", loja: LOJA, nome: NOME_GRUPO }]);
  });

  await test.step("503 cheio e indisponível: o texto do servidor como veio", async () => {
    for (const erro of [CHEIO, INDISPONIVEL]) {
      s.resposta = { status: 503, json: { erro } };
      await page.goto(`/g/${LOJA}/${NOME_GRUPO}`);
      await expect(page.getByRole("alert")).toHaveText(erro, { timeout: 30_000 });
      await expect(page.getByText(/chat\.whatsapp|AbCdEf/)).toHaveCount(0);
    }
    await page.screenshot({ path: foto("g-cheio"), animations: "disabled" });
  });

  await test.step("404: Link não encontrado.; 503 sem texto e outro status: o texto de rede", async () => {
    s.resposta = { status: 404, json: {} };
    await page.goto(`/g/${LOJA}/${NOME_GRUPO}`);
    await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    for (const status of [503, 500, 403]) {
      s.resposta = { status, json: {} };
      await page.goto(`/g/${LOJA}/${NOME_GRUPO}`);
      await expect(page.getByRole("alert")).toHaveText(REDE, { timeout: 30_000 });
    }
  });

  await test.step("destino javascript: recusado", async () => {
    s.resposta = { status: 200, json: { url: "javascript:alert(1)" } };
    await page.goto(`/g/${LOJA}/${NOME_GRUPO}`);
    await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    expect(new URL(page.url()).pathname).toBe(`/g/${LOJA}/${NOME_GRUPO}`);
  });

  await test.step("fora do formato (o código de 10 não vale no /g): Link não encontrado. sem chamar", async () => {
    const antes = s.pedidos.length;
    for (const caminho of [`/g/${LOJA}/${CODIGO}`, `/g/Loja/${NOME_GRUPO}`, `/g/${LOJA}/x_y`]) {
      await page.goto(caminho);
      await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    }
    expect(s.pedidos).toHaveLength(antes);
  });

  await test.step("nada do endereço nem do convite no armazenamento ou no console", async () => {
    const guardado = await page.evaluate(() =>
      JSON.stringify({ ...localStorage, ...sessionStorage }),
    );
    for (const t of [LOJA, NOME_GRUPO, "chat.whatsapp"]) {
      expect(guardado).not.toContain(t);
      expect(console_.filter((c) => c.includes(t))).toEqual([]);
    }
  });
});

test("B39 /g e /l: carregando, tema claro com o sistema escuro e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(90_000);
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  await page.emulateMedia({ colorScheme: "dark" });
  await page.setViewportSize({ width: 390, height: 844 });
  let soltar: () => void = () => {};
  let solta = new Promise<void>((r) => (soltar = r));
  await page.route(/\/functions\/v1\/mw-link/, async (route) => {
    if (route.request().method() === "OPTIONS")
      return route.fulfill({ status: 204, headers: CORS });
    await solta;
    return route.fulfill({ status: 503, headers: CORS, json: { erro: CHEIO } });
  });

  for (const caminho of [`/g/${LOJA}/${NOME_GRUPO}`, `/l/${LOJA}/${NOME_LINK}`]) {
    solta = new Promise<void>((r) => (soltar = r));
    await page.goto(caminho);
    await expect(page.getByRole("status")).toHaveText("Abrindo o link…", { timeout: 30_000 });
    const main = page.getByRole("main");
    expect(await main.evaluate((el) => getComputedStyle(el).colorScheme)).toBe("light");
    expect(await main.evaluate((el) => getComputedStyle(el).backgroundColor)).toBe(
      "rgb(246, 242, 254)",
    );
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    const nome = caminho.startsWith("/g") ? "g" : "l";
    await page.screenshot({ path: foto(`${nome}-390-abrindo`), animations: "disabled" });
    soltar();
    await expect(page.getByRole("alert")).toHaveText(nome === "g" ? CHEIO : REDE);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await page.screenshot({ path: foto(`${nome}-390-erro`), animations: "disabled" });
  }
});

// Real, uma vez só (conta um clique de verdade no link de teste), contra o front publicado. O destino é parado no
// primeiro pedido: a navegação sai para reidacutelaria.com.br com as utm_ e nenhum pedido chega à loja.
const PUBLICADO = "https://wolflowv1.lovable.app";

test("link curto real: toZrOBmu8p sai para reidacutelaria.com.br com utm_; código inexistente", async ({
  page,
}) => {
  test.skip(process.env["PROVA_PUBLICADA"] !== "1", "a mw-link só aceita a origem publicada");
  test.setTimeout(90_000);
  const abertos = await destinoParado(page, /reidacutelaria\.com\.br/);

  await test.step("toZrOBmu8p: a navegação sai para a loja com utm_", async () => {
    await page.goto(`${PUBLICADO}/l/toZrOBmu8p`);
    await expect.poll(() => abertos.length, { timeout: 30_000 }).toBe(1);
    const destino = new URL(abertos[0]!);
    expect(destino.protocol).toBe("https:");
    expect(destino.hostname).toMatch(/(^|\.)reidacutelaria\.com\.br$/);
    expect([...destino.searchParams.keys()].some((k) => k.startsWith("utm_"))).toBe(true);
    console.log(
      `destino real: ${destino.origin}${destino.pathname} com ${[...destino.searchParams.keys()].join(", ")}`,
    );
  });

  // B11i (link-2): o mesmo código com o nome da loja na frente abre o mesmo destino.
  await test.step("/l/reidacutelaria/toZrOBmu8p: o mesmo destino", async () => {
    await page.goto(`${PUBLICADO}/l/reidacutelaria/toZrOBmu8p`);
    await expect.poll(() => abertos.length, { timeout: 30_000 }).toBe(2);
    expect(abertos[1]).toBe(abertos[0]);
  });

  await test.step("código inexistente: Link não encontrado.", async () => {
    await page.goto(`${PUBLICADO}/l/ZzZzZzZzZ0`);
    await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
  });
});

// B39, real (PROVA_PUBLICADA=1), contra o front publicado depois do Publish: os links de exemplo vêm do ambiente
// (B39_LINK_G, B39_LINK_L: o caminho, como "/g/<loja>/<nome>"); sem eles, só os inexistentes. O destino é parado no
// primeiro pedido (conta um clique real em cada link de exemplo).
test("B39 real: /g e /l de exemplo saem para o destino; inexistentes mostram Link não encontrado.", async ({
  page,
}) => {
  test.skip(process.env["PROVA_PUBLICADA"] !== "1", "a mw-link só aceita a origem publicada");
  test.setTimeout(120_000);
  // Só a navegação que sai do front publicado é parada (o Supabase e as fontes passam).
  const abertos: string[] = [];
  await page.route("**/*", (route) => {
    const req = route.request();
    const host = new URL(req.url()).hostname;
    if (!req.isNavigationRequest() || host === "wolflowv1.lovable.app") return route.fallback();
    abertos.push(req.url());
    return route.fulfill({ status: 200, contentType: "text/html", body: "<p>destino</p>" });
  });
  const exemplos = [process.env["B39_LINK_G"], process.env["B39_LINK_L"]].filter((c): c is string =>
    Boolean(c?.trim()),
  );
  for (const caminho of exemplos) {
    await test.step(`${caminho.split("/")[1]}: sai para o destino`, async () => {
      const antes = abertos.length;
      await page.goto(`${PUBLICADO}${caminho.trim()}`);
      await expect.poll(() => abertos.length, { timeout: 30_000 }).toBe(antes + 1);
      const destino = new URL(abertos.at(-1)!);
      expect(["http:", "https:"]).toContain(destino.protocol);
      console.log(`${caminho.split("/")[1]}: saiu para ${destino.hostname}`);
    });
  }
  for (const caminho of ["/g/naoexiste-b39/naoexiste", "/l/naoexiste-b39/naoexiste"]) {
    await test.step(`${caminho}: Link não encontrado.`, async () => {
      await page.goto(`${PUBLICADO}${caminho}`);
      await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    });
  }
});
