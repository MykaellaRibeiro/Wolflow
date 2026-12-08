import { expect, test, type Locator, type Page, type Route } from "@playwright/test";
import { gruposComBusca } from "./grupos-busca";

// Prova da B17a (Resultados dos grupos, /groups/results). Simulado por page.route: os grupos do filtro e as 3 RPCs
// (wa_group_results_summary, wa_group_movements, wa_group_interactions), com nomes e números fictícios; nenhuma escrita
// chega ao banco. Real, só leitura: o resumo do Wolf Gestão, capturado só no cartão do resumo (sem nomes nem números
// de pessoas, #329). Claro, escuro e 390 px.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const GRUPO_A = "00000000-0000-4000-8000-0000000000e1";
const GRUPO_B = "00000000-0000-4000-8000-0000000000e2";

async function preencher(campo: Locator, valor: string) {
  await campo.evaluate((el, v) => {
    const input = el as HTMLInputElement;
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(input, v);
    input.dispatchEvent(new Event("input", { bubbles: true }));
  }, valor);
}
const rodape = (page: Page) => page.locator("aside div.mt-auto.border-t");

test.afterEach(async ({ page }, testInfo) => {
  if (testInfo.status === testInfo.expectedStatus) return;
  try {
    for (const id of ["#email", "#senha"]) {
      const campo = page.locator(id);
      if (await campo.count()) await preencher(campo, "");
    }
    const caminho = testInfo.outputPath("falha-sanitizada.png");
    await page.screenshot({ path: caminho, fullPage: true, mask: [rodape(page)] });
    await testInfo.attach("falha-sanitizada", { path: caminho, contentType: "image/png" });
  } finally {
    await page.goto("about:blank").catch(() => {});
  }
});

// Só leitura chega ao Supabase; `leituras`: RPCs que só leem e podem passar (o caso real).
async function soLeitura(page: Page, leituras: string[] = []) {
  const bloqueados: string[] = [];
  await page.context().route(/supabase\.co\/(rest|functions|storage)\/v1\//, (route) => {
    const req = route.request();
    const rpc = new URL(req.url()).pathname.match(/\/rest\/v1\/rpc\/([^/]+)$/)?.[1];
    if (["GET", "HEAD", "OPTIONS"].includes(req.method()) || (rpc && leituras.includes(rpc))) {
      return route.fallback();
    }
    bloqueados.push(`${req.method()} ${new URL(req.url()).pathname}`);
    return route.abort("blockedbyclient");
  });
  return bloqueados;
}

async function entrar(page: Page) {
  const email = process.env["WOLFLOW_EMAIL"];
  const senha = process.env["WOLFLOW_SENHA"];
  if (!email || !senha) throw new Error("Defina WOLFLOW_EMAIL e WOLFLOW_SENHA.");
  await page.goto("/login");
  const botao = page.getByRole("button", { name: "Entrar", exact: true });
  await expect(botao).toBeEnabled({ timeout: 60_000 });
  await preencher(page.locator("#email"), email);
  await preencher(page.locator("#senha"), senha);
  await botao.click();
  await expect(page).not.toHaveURL(/\/login/, { timeout: 30_000 });
  await page.evaluate((ws) => localStorage.setItem("wolflow:workspace-ativo", ws), WOLF_GESTAO);
}

async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string, alvo?: Locator) {
  const tirar = (caminho: string) =>
    alvo
      ? alvo.screenshot({ path: caminho })
      : page.screenshot({ path: caminho, fullPage: true, mask: [rodape(page)] });
  await tirar(foto(`${nome}-claro`));
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await page.waitForTimeout(400);
  await tirar(foto(`${nome}-escuro`));
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await page.waitForTimeout(400);
}

const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});
const RESUMO = {
  entradas: 12,
  saidas: 3,
  estadias_fechadas: 3,
  tempo_medio_segundos: 8100,
  ainda_no_grupo: 214,
  ja_estavam: 205,
  pessoas_que_interagiram: 41,
  mensagens: 1532,
  votos: 87,
};
const movimento = (i: number, action: "add" | "remove") => ({
  occurred_at: `2026-11-0${i}T14:0${i}:00.000Z`,
  action,
  name: i === 2 ? null : `Pessoa de teste ${i}`,
  phone: i === 3 ? null : `551190000000${i}`,
  so_lid: i === 3,
  stay_seconds: action === "remove" ? 3600 * i : null,
});

type Rpcs = {
  resumo: unknown[];
  movimentos: unknown[];
  interacoes: unknown[];
  resposta: {
    resumo: (c: Record<string, unknown>) => { status?: number; json: unknown };
    movimentos: (c: Record<string, unknown>) => { status?: number; json: unknown };
    interacoes: (c: Record<string, unknown>) => { status?: number; json: unknown };
  };
};

async function simular(page: Page) {
  const s: Rpcs = {
    resumo: [],
    movimentos: [],
    interacoes: [],
    resposta: {
      resumo: () => ({ json: RESUMO }),
      movimentos: (c) =>
        c["p_cursor"] === "c2"
          ? { json: { items: [movimento(3, "add")], next_cursor: null } }
          : { json: { items: [movimento(1, "add"), movimento(2, "remove")], next_cursor: "c2" } },
      interacoes: () => ({
        json: {
          items: [
            {
              name: "Pessoa de teste 1",
              phone: "5511900000001",
              so_lid: false,
              messages: 14,
              votes: 2,
              last_at: "2026-11-08T20:10:00.000Z",
            },
            { name: null, phone: null, so_lid: true, messages: 1, votes: 0, last_at: null },
          ],
          next_cursor: null,
        },
      }),
    },
  };
  const gruposFiltro = [
    { id: GRUPO_A, subject: "Lista VIP de teste" },
    { id: GRUPO_B, subject: "Turma de teste" },
  ];
  await page.route(/\/rest\/v1\/wa_groups\?/, (route) => route.fulfill({ json: gruposFiltro }));
  // B43: o filtro de grupo lê pela wa_groups_search (p_order "nome").
  await gruposComBusca(page, () => gruposFiltro);
  for (const [rpc, chave] of [
    ["wa_group_results_summary", "resumo"],
    ["wa_group_movements", "movimentos"],
    ["wa_group_interactions", "interacoes"],
  ] as const) {
    await page.route(new RegExp(`/rest/v1/rpc/${rpc}$`), (route) => {
      const c = corpo(route);
      s[chave].push(c);
      const r = s.resposta[chave](c);
      return route.fulfill({ status: r.status ?? 200, json: r.json });
    });
  }
  return s;
}

const resumo = (page: Page) => page.getByRole("region", { name: "Resumo do período" });
const numeroDe = (page: Page, rotulo: string) =>
  resumo(page)
    .locator("dt", { hasText: new RegExp(`^${rotulo}$`) })
    .locator("xpath=following-sibling::dd[1]");

async function abrir(page: Page) {
  await page.goto("/groups/results");
  await expect(page.getByRole("heading", { name: /Resultados dos/ })).toBeVisible({
    timeout: 30_000,
  });
}

test("B17a: cartões, filtros, listas com Carregar mais e 390 px", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);

  await test.step("menu e cartões com o período padrão", async () => {
    await page.goto("/settings/tags");
    await page.getByRole("link", { name: "Resultados", exact: true }).click();
    await expect(page).toHaveURL(/\/groups\/results$/);
    await expect(numeroDe(page, "Entradas")).toHaveText("12", { timeout: 30_000 });
    for (const [rotulo, valor] of [
      ["Saídas", "3"],
      ["Tempo médio no grupo", "2 h 15 min"],
      ["Ainda no grupo", "214"],
      ["Já estavam", "205"],
      ["Pessoas que interagiram", "41"],
      ["Mensagens", "1.532"],
      ["Votos", "87"],
    ] as const) {
      await expect(numeroDe(page, rotulo)).toHaveText(valor);
    }
    const fonte = await numeroDe(page, "Mensagens").evaluate((e) => getComputedStyle(e).fontFamily);
    expect(fonte).toMatch(/JetBrains Mono/);
    const de = await page.getByLabel("De", { exact: true }).inputValue();
    const ate = await page.getByLabel("Até", { exact: true }).inputValue();
    expect((Date.parse(ate) - Date.parse(de)) / 86_400_000).toBe(29);
    expect(s.resumo.at(-1)).toEqual({ p_workspace_id: WOLF_GESTAO, p_from: de, p_to: ate });
    await expect(
      page.getByText("Escolha um grupo no filtro para ver quem entrou, saiu e interagiu."),
    ).toBeVisible();
    expect(s.movimentos).toHaveLength(0);
    await claroEEscuro(page, foto, "resultados-1-todos");
  });

  await test.step("grupo escolhido: resumo, as 2 listas e Carregar mais", async () => {
    await page.getByLabel("Grupo", { exact: true }).selectOption(GRUPO_A);
    await expect.poll(() => s.movimentos.length).toBeGreaterThan(0);
    const de = await page.getByLabel("De", { exact: true }).inputValue();
    const ate = await page.getByLabel("Até", { exact: true }).inputValue();
    expect(s.resumo.at(-1)).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_from: de,
      p_to: ate,
      p_group_id: GRUPO_A,
    });
    expect(s.movimentos.at(-1)).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_group_id: GRUPO_A,
      p_from: de,
      p_to: ate,
      p_limit: 50,
    });
    const movs = page.getByRole("table", { name: "Entradas e saídas" });
    await expect(movs.getByRole("row")).toHaveCount(3);
    await expect(movs).toContainText("Entrou");
    await expect(movs).toContainText("Saiu");
    await expect(movs).toContainText("Sem nome");
    await expect(movs).toContainText("2 h");
    const secaoMov = page.getByRole("region", { name: "Entradas e saídas" });
    await secaoMov.getByRole("button", { name: "Carregar mais" }).click();
    await expect(movs.getByRole("row")).toHaveCount(4);
    expect(s.movimentos.at(-1)).toMatchObject({ p_cursor: "c2" });
    await expect(movs).toContainText("Número não disponível");
    await expect(secaoMov.getByRole("button", { name: "Carregar mais" })).toHaveCount(0);
    const inter = page.getByRole("table", { name: "Quem interagiu" });
    await expect(inter.getByRole("row")).toHaveCount(3);
    await expect(inter).toContainText("+55 11 90000-0001");
    await expect(inter).toContainText("Número não disponível");
    await claroEEscuro(page, foto, "resultados-2-grupo");
  });

  await test.step("filtro Entradas e troca de período", async () => {
    await page
      .getByRole("region", { name: "Entradas e saídas" })
      .getByRole("button", { name: "Entradas", exact: true })
      .click();
    await expect.poll(() => s.movimentos.at(-1)).toMatchObject({ p_action: "add" });
    const ate = await page.getByLabel("Até", { exact: true }).inputValue();
    const novoDe = new Date(Date.parse(ate) - 6 * 86_400_000).toISOString().slice(0, 10);
    await page.getByLabel("De", { exact: true }).fill(novoDe);
    await expect
      .poll(() => s.resumo.at(-1))
      .toMatchObject({ p_from: novoDe, p_to: ate, p_group_id: GRUPO_A });
    await expect.poll(() => s.interacoes.at(-1)).toMatchObject({ p_from: novoDe, p_to: ate });
  });

  await test.step("390 px: as listas viram cartões", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.waitForTimeout(300);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await expect(page.getByRole("table", { name: "Entradas e saídas" })).toBeHidden();
    await expect(page.getByRole("list", { name: "Entradas e saídas" })).toBeVisible();
    await expect(page.getByRole("list", { name: "Quem interagiu" })).toBeVisible();
    await claroEEscuro(page, foto, "resultados-3-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(bloqueados).toEqual([]);
});

test("B17a: período acima de 92 dias não sai e tempo médio arredondado em minutos", async ({
  page,
}, testInfo) => {
  test.setTimeout(150_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  await abrir(page);
  await expect(numeroDe(page, "Entradas")).toHaveText("12", { timeout: 30_000 });
  await page.getByLabel("Grupo", { exact: true }).selectOption(GRUPO_A);
  await expect(page.getByRole("table", { name: "Entradas e saídas" })).toBeVisible({
    timeout: 30_000,
  });
  const ate = await page.getByLabel("Até", { exact: true }).inputValue();
  const menos = (n: number) =>
    new Date(Date.parse(`${ate}T00:00:00Z`) - n * 86_400_000).toISOString().slice(0, 10);
  const de = page.getByLabel("De", { exact: true });

  await test.step("93 dias: a frase do recado e nenhum pedido", async () => {
    await expect(de).toHaveAttribute("min", menos(91));
    const pedidos = () => [...s.resumo, ...s.movimentos, ...s.interacoes].length;
    const antes = pedidos();
    await de.fill(menos(92));
    await expect(
      page.getByRole("alert").filter({ hasText: "Escolha um período de 1 a 92 dias." }),
    ).toBeVisible();
    await expect(de).toHaveAttribute("aria-invalid", "true");
    await expect(resumo(page)).toHaveCount(0);
    await expect(page.getByRole("table", { name: "Entradas e saídas" })).toHaveCount(0);
    await page.waitForTimeout(1_500);
    expect(pedidos()).toBe(antes);
    for (const c of [...s.resumo, ...s.movimentos, ...s.interacoes]) {
      expect((c as Record<string, unknown>)["p_from"]).not.toBe(menos(92));
    }
    await page.screenshot({
      path: testInfo.outputPath("resultados-periodo-invalido.png"),
      mask: [rodape(page)],
    });
  });

  await test.step("92 dias: volta a pedir", async () => {
    await de.fill(menos(91));
    await expect.poll(() => s.resumo.at(-1)).toMatchObject({ p_from: menos(91), p_to: ate });
    await expect(numeroDe(page, "Entradas")).toHaveText("12");
  });

  await test.step("tempo médio: arredonda os minutos antes das horas", async () => {
    for (const [segundos, texto, dias] of [
      [3599, "1 h", 10],
      [7199, "2 h", 11],
      [5400, "1 h 30 min", 12],
    ] as const) {
      s.resposta.resumo = () => ({ json: { ...RESUMO, tempo_medio_segundos: segundos } });
      await de.fill(menos(dias));
      await expect(numeroDe(page, "Tempo médio no grupo")).toHaveText(texto, { timeout: 30_000 });
    }
  });
  expect(bloqueados).toEqual([]);
});

test("B17a: viewer vê os cartões e não as listas", async ({ page }) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });
  const s = await simular(page);
  await abrir(page);
  await expect(numeroDe(page, "Entradas")).toHaveText("12", { timeout: 30_000 });
  await page.getByLabel("Grupo", { exact: true }).selectOption(GRUPO_B);
  await expect(
    page.getByText("Só admin e editor veem nomes e números.", { exact: true }),
  ).toBeVisible();
  await expect.poll(() => s.resumo.at(-1)).toMatchObject({ p_group_id: GRUPO_B });
  await expect(page.getByRole("table")).toHaveCount(0);
  expect(s.movimentos).toHaveLength(0);
  expect(s.interacoes).toHaveLength(0);
  expect(bloqueados).toEqual([]);
});

test("B17a: carregando e erros por parte sem derrubar as outras", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);

  await test.step("carregando o resumo", async () => {
    let solta: () => void = () => {};
    const espera = new Promise<void>((r) => (solta = r));
    await page.unroute(/\/rest\/v1\/rpc\/wa_group_results_summary$/);
    await page.route(/\/rest\/v1\/rpc\/wa_group_results_summary$/, async (route) => {
      s.resumo.push(corpo(route));
      await espera;
      return route.fulfill({ json: RESUMO });
    });
    await abrir(page);
    await expect(page.getByRole("status", { name: "Carregando o resumo" })).toBeVisible({
      timeout: 30_000,
    });
    await claroEEscuro(page, foto, "resultados-4-carregando");
    solta();
    await expect(numeroDe(page, "Entradas")).toHaveText("12");
  });

  await test.step("22023 no resumo com o texto do banco; as listas seguem", async () => {
    s.resposta.resumo = () => erroPg(400, "22023", "Escolha um período de 1 a 92 dias.");
    await page.unroute(/\/rest\/v1\/rpc\/wa_group_results_summary$/);
    await page.route(/\/rest\/v1\/rpc\/wa_group_results_summary$/, (route) => {
      s.resumo.push(corpo(route));
      const r = s.resposta.resumo(corpo(route));
      return route.fulfill({ status: r.status ?? 200, json: r.json });
    });
    await abrir(page);
    await expect(resumo(page).getByRole("alert")).toContainText(
      "Escolha um período de 1 a 92 dias.",
      {
        timeout: 30_000,
      },
    );
    await page.getByLabel("Grupo", { exact: true }).selectOption(GRUPO_A);
    await expect(
      page.getByRole("table", { name: "Entradas e saídas" }).getByRole("row"),
    ).toHaveCount(3);
    await expect(
      page.getByRole("region", { name: "Aviso de privacidade para o grupo" }),
    ).toHaveCount(0);
  });

  await test.step("erro só em Quem interagiu, com Tentar de novo", async () => {
    s.resposta.interacoes = () => erroPg(500, "XX000", "falhou");
    await page.getByLabel("Grupo", { exact: true }).selectOption(GRUPO_B);
    const secao = page.getByRole("region", { name: "Quem interagiu" });
    await expect(secao.getByRole("alert")).toContainText(
      "Não foi possível carregar os resultados.",
      {
        timeout: 30_000,
      },
    );
    await expect(secao.getByRole("button", { name: "Tentar de novo" })).toBeVisible();
    await expect(page.getByRole("table", { name: "Entradas e saídas" })).toBeVisible();
    await claroEEscuro(page, foto, "resultados-5-erros");
  });

  await test.step("P0002 nas Entradas e saídas e 42501 no resumo", async () => {
    s.resposta.movimentos = () => erroPg(404, "P0002", "Grupo não encontrado.");
    s.resposta.resumo = () => erroPg(403, "42501", "permission denied");
    await page.getByLabel("Grupo", { exact: true }).selectOption(GRUPO_A);
    await page
      .getByLabel("De", { exact: true })
      .fill(await page.getByLabel("Até", { exact: true }).inputValue());
    await expect(
      page.getByRole("region", { name: "Entradas e saídas" }).getByRole("alert"),
    ).toContainText("Não encontrado.", { timeout: 30_000 });
    await expect(resumo(page).getByText("Você não tem permissão para isso.")).toBeVisible();
  });
  expect(bloqueados).toEqual([]);
});

test("real: resumo do Wolf Gestão (só leitura, só o cartão)", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page, ["wa_group_results_summary"]);
  await entrar(page);
  const resposta = page.waitForResponse((r) =>
    r.url().includes("/rest/v1/rpc/wa_group_results_summary"),
  );
  await abrir(page);
  const r = await resposta;
  expect(r.status()).toBe(200);
  const real = (await r.json()) as Record<string, unknown>;
  console.log(`resumo real do Wolf Gestão (30 dias, todos os grupos): ${JSON.stringify(real)}`);
  await expect(numeroDe(page, "Entradas")).toHaveText(
    Number(real["entradas"] ?? 0).toLocaleString("pt-BR"),
    {
      timeout: 30_000,
    },
  );
  // Só o cartão do resumo: números agregados, sem nome nem número de pessoa.
  await claroEEscuro(page, foto, "resultados-real-resumo", resumo(page));
  expect(bloqueados).toEqual([]);
});
