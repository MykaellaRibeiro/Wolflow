import { expect, test, type Locator, type Page, type Request, type Route } from "@playwright/test";

import { buscaDoPedido, gruposComBusca } from "./grupos-busca";

// Prova da B22b (Manywolf docs/recados-front.md:621-645; docs/lovable-prompts/whatsapp-4.md): "Link para o cliente" em
// Grupos VIP → Resultados, a lista dos links e o formato "relatorio" da página pública /resultados. Tudo simulado por
// page.route: login real no Wolf Gestão só para abrir a tela; grupos, campanhas, o resumo, as RPCs do link e a Edge
// mw-results-link respondem pelo mock. Toda escrita real é bloqueada. Capturas só com dado simulado (o rodapé com o
// e-mail da sessão sai coberto). A página pública é sempre clara: só captura clara.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const TOKEN = "tok_b22b_simulado_4e1a9c7b2d5f8a3c6e0b9d2f5a8c1e4b";
// B39 (Manywolf docs/recados-front.md:943-946): a criação devolve o caminho "r/<loja>/<nome>-<código>" e o endereço é
// <base>/<caminho>, com a base da mw-link ({ acao: "base" }). Base, loja e nome fictícios.
const BASE = "https://wolflowv1.lovable.app";
const CAMINHO = `r/loja-teste/relatorio-${TOKEN}`;
const GRUPOS = ["Turma de teste 1", "Turma de teste 2", "Turma de teste 3"].map((nome, i) => ({
  id: `00000000-0000-4000-8000-00000000020${i}`,
  subject: nome,
}));
// A linha como o PostgREST devolve o select da listCampanhasParaRelatorio: group_ids e o envio embutido (etapa →
// disparo → no máximo 1 parte "sent"). Sem envio: a etapa vem com a lista de partes vazia.
const campanha = (
  id: string,
  name: string,
  status: "done" | "canceled",
  groupIds: string[],
  enviada = true,
) => ({
  id,
  name,
  status,
  group_ids: groupIds,
  wa_group_campaign_steps: [
    { wa_group_broadcasts: { wa_group_broadcast_sends: enviada ? [{ id: 1 }] : [] } },
  ],
});
const CAMPANHAS = [
  campanha("00000000-0000-4000-8000-000000000301", "Campanha de teste A", "done", [GRUPOS[0]!.id]),
  campanha("00000000-0000-4000-8000-000000000302", "Campanha de teste B", "canceled", [
    GRUPOS[1]!.id,
  ]),
];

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
    // O endereço do link (com o token) e o rodapé cobertos, como na captura normal.
    await page.screenshot({
      path: caminho,
      fullPage: true,
      mask: [rodape(page), page.getByLabel("Endereço do link")],
    });
    await testInfo.attach("falha-sanitizada", { path: caminho, contentType: "image/png" });
  } finally {
    await page.goto("about:blank").catch(() => {});
  }
});

async function soLeitura(page: Page) {
  const bloqueados: string[] = [];
  await page.context().route(/supabase\.co\/(rest|functions|storage)\/v1\//, (route) => {
    const req = route.request();
    if (["GET", "HEAD", "OPTIONS"].includes(req.method())) return route.fallback();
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

// Espera a tela parar: fontes, animações finitas terminadas (cancelada conta como terminada) e um quadro pintado.
const quieta = (page: Page) =>
  page.evaluate(async () => {
    await document.fonts.ready;
    await Promise.all(
      document
        .getAnimations()
        .filter((a) => a.effect?.getTiming().iterations !== Infinity)
        .map((a) => a.finished.catch(() => null)),
    );
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    return null;
  });
const temaEscuro = (page: Page, escuro: boolean) =>
  escuro
    ? expect(page.locator("html")).toHaveClass(/(^|\s)dark(\s|$)/)
    : expect(page.locator("html")).not.toHaveClass(/(^|\s)dark(\s|$)/);
async function em390px(page: Page) {
  await page.setViewportSize({ width: 390, height: 844 });
  await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
  await quieta(page);
}
// O token não pode sobrar no QueryClient: o client é achado pela árvore do React (o QueryClientProvider guarda o
// client nas props) a partir do <main>; olha o estado de cada mutation e os dados de cada query.
async function tokenNoCache(page: Page, token: string) {
  return page.evaluate((t) => {
    const no = document.querySelector("main") ?? document.body;
    const chave = Object.keys(no).find((k) => k.startsWith("__reactFiber$"));
    type Fibra = { memoizedProps?: Record<string, unknown> | null; return: Fibra | null };
    let f = chave ? ((no as unknown as Record<string, Fibra>)[chave] ?? null) : null;
    while (
      f &&
      !(f.memoizedProps?.["client"] as { getMutationCache?: unknown } | undefined)?.getMutationCache
    ) {
      f = f.return;
    }
    if (!f) throw new Error("QueryClient não encontrado");
    const client = f.memoizedProps!["client"] as {
      getMutationCache: () => { getAll: () => { state: unknown }[] };
      getQueryCache: () => { getAll: () => { state: { data: unknown } }[] };
    };
    const textos = [
      ...client
        .getMutationCache()
        .getAll()
        .map((m) => JSON.stringify(m.state)),
      ...client
        .getQueryCache()
        .getAll()
        .map((q) => JSON.stringify(q.state.data ?? null)),
    ];
    return textos.some((x) => x.includes(t));
  }, token);
}

async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string) {
  await page.screenshot({ path: foto(`${nome}-claro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await temaEscuro(page, true);
  await quieta(page);
  await page.screenshot({ path: foto(`${nome}-escuro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await temaEscuro(page, false);
  await quieta(page);
}

const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});
const linha = (id: string, status: string, extra: Record<string, unknown> = {}) => ({
  id,
  created_at: "2026-11-10T12:00:00.000Z",
  expires_at: "2026-12-10T12:00:00.000Z",
  revoked_at: null,
  status,
  de: "2026-10-12",
  ate: "2026-11-10",
  grupos: ["Turma de teste 1"],
  campanhas: [],
  ...extra,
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

type Estado = {
  criados: Record<string, unknown>[];
  desligados: Record<string, unknown>[];
  leiturasLista: number;
  lista: Record<string, unknown>[];
  criar: (c: Record<string, unknown>) => { status?: number; json: unknown };
  listar: () => { status?: number; json: unknown };
};

async function simular(page: Page) {
  const s: Estado = {
    criados: [],
    desligados: [],
    leiturasLista: 0,
    lista: [
      linha("00000000-0000-4000-8000-0000000004a1", "ativo", {
        grupos: GRUPOS.map((g) => g.subject).concat(["Turma de teste 4", "Turma de teste 5"]),
        campanhas: ["Campanha de teste A"],
      }),
      linha("00000000-0000-4000-8000-0000000004a2", "vencido", {
        expires_at: "2026-11-01T12:00:00.000Z",
        grupos: [],
        campanhas: ["Campanha de teste B"],
      }),
      linha("00000000-0000-4000-8000-0000000004a3", "desligado", {
        revoked_at: "2026-11-05T15:00:00.000Z",
      }),
    ],
    criar: () => ({
      json: {
        id: "00000000-0000-4000-8000-0000000004a9",
        token: TOKEN,
        expires_at: "2026-11-13T15:00:00.000Z",
        caminho: CAMINHO,
      },
    }),
    listar: () => ({ json: s.lista }),
  };
  await gruposComBusca(page, () => GRUPOS);
  await page.route(/\/functions\/v1\/mw-link$/, (route) =>
    route.request().method() === "OPTIONS"
      ? route.fallback()
      : route.fulfill({ json: { base: BASE } }),
  );
  await page.route(/\/rest\/v1\/wa_group_campaigns\?/, (route) =>
    route.fulfill({ json: CAMPANHAS }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_group_results_summary$/, (route) =>
    route.fulfill({ json: RESUMO }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_client_report_create$/, async (route) => {
    const c = corpo(route);
    s.criados.push(c);
    await new Promise((r) => setTimeout(r, 300));
    const r = s.criar(c);
    return route.fulfill({ status: r.status ?? 200, json: r.json });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_client_reports_list(\?|$)/, (route) => {
    s.leiturasLista += 1;
    const r = s.listar();
    return route.fulfill({ status: r.status ?? 200, json: r.json });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_results_link_revoke$/, (route) => {
    const c = corpo(route);
    s.desligados.push(c);
    s.lista = s.lista.map((l) =>
      l["id"] === c["p_link_id"]
        ? { ...l, status: "desligado", revoked_at: "2026-11-12T15:00:00.000Z" }
        : l,
    );
    return route.fulfill({ json: true });
  });
  return s;
}

const janela = (page: Page) => page.getByRole("dialog", { name: "Link para o cliente" });
const secaoLinks = (page: Page) => page.getByRole("region", { name: "Links para o cliente" });

async function abrir(page: Page) {
  await page.goto("/groups/results");
  await expect(page.getByRole("heading", { name: /Resultados dos/ })).toBeVisible({
    timeout: 30_000,
  });
}

test("link para o cliente: janela, validação, erros, endereço uma vez só, Copiar e lista com Desligar", async ({
  page,
  context,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  await context.grantPermissions(["clipboard-read", "clipboard-write"]).catch(() => {});
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  await abrir(page);
  const j = janela(page);

  await test.step("lista para todo papel, com os 3 estados e até 3 nomes", async () => {
    const itens = secaoLinks(page).getByRole("listitem");
    await expect(itens).toHaveCount(3, { timeout: 30_000 });
    await expect(itens.nth(0)).toContainText("Ativo");
    await expect(itens.nth(0)).toContainText(
      "Grupos: Turma de teste 1, Turma de teste 2, Turma de teste 3 e mais 2",
    );
    await expect(itens.nth(0)).toContainText("Campanhas: Campanha de teste A");
    await expect(itens.nth(0)).toContainText("12/10/2026 a 10/11/2026");
    await expect(itens.nth(1)).toContainText("Vencido");
    await expect(itens.nth(2)).toContainText("Desligado");
    await expect(secaoLinks(page).getByRole("button", { name: "Desligar" })).toHaveCount(1);
    await claroEEscuro(page, foto, "cliente-1-lista");
  });

  await test.step("janela: nada marcado, contadores, período e validade", async () => {
    await page.getByRole("button", { name: "Link para o cliente" }).click();
    await expect(j).toBeVisible();
    await expect(j.getByLabel("Turma de teste 1")).toBeVisible({ timeout: 30_000 });
    const gerar = j.getByRole("button", { name: "Gerar link", exact: true });
    await expect(gerar).toBeDisabled();
    await expect(j.getByText("Escolha pelo menos um grupo ou uma campanha.")).toBeVisible();
    await expect(j.getByText("0/50")).toBeVisible();
    await expect(j.getByText("0/20")).toBeVisible();
    // Sem grupo marcado, as campanhas só aparecem por "Mostrar todas as campanhas".
    await expect(j.getByText("Marque um grupo para ver as campanhas dele.")).toBeVisible();
    await j.getByRole("button", { name: "Mostrar todas as campanhas" }).click();
    await expect(j.getByRole("list", { name: "Campanhas" })).toContainText("Concluída");
    await expect(j.getByRole("list", { name: "Campanhas" })).toContainText("Cancelada");
    await j.getByRole("button", { name: "Mostrar só as dos grupos marcados" }).click();
    await expect(j.getByRole("list", { name: "Campanhas" })).toHaveCount(0);

    await j.getByRole("searchbox", { name: "Buscar grupo" }).fill("2");
    await expect(j.getByRole("list", { name: "Grupos" }).getByRole("listitem")).toHaveCount(1);
    await j.getByRole("searchbox", { name: "Buscar grupo" }).fill("");
    await j.getByLabel("Turma de teste 1").check();
    await j.getByLabel("Campanha de teste A").check();
    await expect(j.getByText("1/50")).toBeVisible();
    await expect(j.getByText("1/20")).toBeVisible();
    await expect(gerar).toBeEnabled();

    const ate = await j.getByLabel("Até", { exact: true }).inputValue();
    const menos = (n: number) =>
      new Date(Date.parse(`${ate}T00:00:00Z`) - n * 86_400_000).toISOString().slice(0, 10);
    await j.getByLabel("De", { exact: true }).fill(menos(92));
    await expect(j.getByText("Escolha um período de 1 a 92 dias.")).toBeVisible();
    await expect(gerar).toBeDisabled();
    await j.getByLabel("De", { exact: true }).fill(menos(6));
    await expect(j.getByText("Escolha um período de 1 a 92 dias.")).toHaveCount(0);

    await expect(j.getByLabel("Validade em dias")).toHaveValue("30");
    await j.getByLabel("Validade em dias").fill("91");
    await expect(j.getByText("Escolha de 1 a 90 dias.")).toBeVisible();
    await expect(gerar).toBeDisabled();
    await j.getByLabel("Validade em dias").fill("1");
    expect(s.criados).toHaveLength(0);
    await claroEEscuro(page, foto, "cliente-2-janela");
  });

  await test.step("erros do criar: 22023 e 42501 com a frase do banco, 42501 vazio e P0002 padrão", async () => {
    for (const [r, texto] of [
      [erroPg(400, "22023", "Escolha até 20 campanhas."), "Escolha até 20 campanhas."],
      [
        erroPg(403, "42501", "Só admin e editor podem gerar o link para o cliente."),
        "Só admin e editor podem gerar o link para o cliente.",
      ],
      [erroPg(403, "42501", ""), "Você não tem permissão para isso."],
      [erroPg(404, "P0002", "Grupo não encontrado."), "Não encontrado."],
    ] as const) {
      s.criar = () => r;
      await j.getByRole("button", { name: "Gerar link", exact: true }).click();
      await expect(j.getByRole("alert")).toHaveText(texto, { timeout: 20_000 });
    }
  });

  await test.step("gerar: o pedido certo, o endereço uma vez, Copiar e Vale até", async () => {
    s.criar = () => ({
      json: {
        id: "00000000-0000-4000-8000-0000000004a9",
        token: TOKEN,
        expires_at: "2026-11-13T15:00:00.000Z",
        caminho: CAMINHO,
      },
    });
    const ate = await j.getByLabel("Até", { exact: true }).inputValue();
    const de = await j.getByLabel("De", { exact: true }).inputValue();
    await j.getByRole("button", { name: "Gerar link", exact: true }).dblclick();
    const endereco = j.getByLabel("Endereço do link");
    // B39: <base>/<caminho> da criação, nunca a origem do app.
    await expect(endereco).toHaveValue(`${BASE}/${CAMINHO}`, {
      timeout: 20_000,
    });
    expect(s.criados.at(-1)).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_group_ids: [GRUPOS[0]!.id],
      p_campaign_ids: [CAMPANHAS[0]!.id],
      p_from: de,
      p_to: ate,
      p_days: 1,
    });
    // 4 erros + 1 pedido certo: o clique duplo não manda 2.
    expect(s.criados).toHaveLength(5);
    await expect(j.getByText("Este link só aparece agora. Copie antes de fechar.")).toBeVisible();
    await expect(j.getByText(/^Vale até 13\/11\/2026,? 12:00$/)).toBeVisible();
    await j.getByRole("button", { name: "Copiar" }).click();
    await expect(j.getByRole("status")).toHaveText(
      /Endereço copiado\.|Selecione o endereço e copie\./,
    );
    await page.screenshot({
      path: foto("cliente-3-endereco-claro"),
      mask: [rodape(page), endereco],
    });
    const guardado = await page.evaluate(() =>
      JSON.stringify({ ...localStorage, ...sessionStorage }),
    );
    expect(guardado).not.toContain(TOKEN);
    expect(page.url()).not.toContain(TOKEN);
    // O endereço fica só no estado da janela: a resposta do criar já saiu do cache de mutations.
    await expect.poll(() => tokenNoCache(page, TOKEN)).toBe(false);
  });

  await test.step("fechar: o endereço some e a lista relê", async () => {
    const antes = s.leiturasLista;
    // O X da janela também se chama "Fechar": o botão de baixo é o último.
    await j.getByRole("button", { name: "Fechar", exact: true }).last().click();
    await expect(j).toHaveCount(0);
    await expect.poll(() => s.leiturasLista).toBeGreaterThan(antes);
    expect(await page.locator("body").innerHTML()).not.toContain(TOKEN);
    // Fechada: nenhuma mutation nem query do QueryClient contém o token.
    await expect.poll(() => tokenNoCache(page, TOKEN)).toBe(false);
    await page.getByRole("button", { name: "Link para o cliente" }).click();
    await expect(j.getByLabel("Endereço do link")).toHaveCount(0);
    await page.keyboard.press("Escape");
  });

  await test.step("Desligar: confirmação, Voltar não chama e Desligar relê", async () => {
    await secaoLinks(page).getByRole("button", { name: "Desligar" }).click();
    const confirmacao = page.getByRole("alertdialog", { name: "Desligar o link?" });
    await expect(confirmacao).toContainText("Quem tiver o link deixa de ver os resultados.");
    await confirmacao.getByRole("button", { name: "Voltar" }).click();
    expect(s.desligados).toHaveLength(0);
    await secaoLinks(page).getByRole("button", { name: "Desligar" }).click();
    await confirmacao.getByRole("button", { name: "Desligar" }).click();
    await expect(confirmacao).toHaveCount(0);
    expect(s.desligados).toEqual([{ p_link_id: "00000000-0000-4000-8000-0000000004a1" }]);
    await expect(secaoLinks(page).getByRole("listitem").nth(0)).toContainText("Desligado");
    await expect(secaoLinks(page).getByRole("button", { name: "Desligar" })).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});

test("link para o cliente: viewer vê a lista sem botão nem Desligar; vazio, erro e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);

  await test.step("390 px: a janela e a lista cabem sem rolar na horizontal", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await abrir(page);
    await expect(secaoLinks(page).getByRole("listitem")).toHaveCount(3, { timeout: 30_000 });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await secaoLinks(page).scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "cliente-4-390-lista");
    await page.getByRole("button", { name: "Link para o cliente" }).click();
    await expect(janela(page).getByLabel("Turma de teste 1")).toBeVisible({ timeout: 30_000 });
    expect((await janela(page).boundingBox())!.width).toBeLessThanOrEqual(390);
    expect(await janela(page).evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    await claroEEscuro(page, foto, "cliente-5-390-janela");
    await page.keyboard.press("Escape");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("vazio e erro com Tentar de novo", async () => {
    s.listar = () => erroPg(500, "XX000", "falhou");
    await abrir(page);
    await expect(
      secaoLinks(page).getByText("Não foi possível carregar. Tente de novo em instantes."),
    ).toBeVisible({ timeout: 30_000 });
    s.listar = () => ({ json: [] });
    await secaoLinks(page).getByRole("button", { name: "Tentar de novo" }).click();
    await expect(secaoLinks(page).getByText("Nenhum link para o cliente ainda.")).toBeVisible();
    await page.screenshot({ path: foto("cliente-6-vazio"), mask: [rodape(page)] });
  });

  await test.step("viewer: a lista, sem o botão e sem Desligar", async () => {
    s.listar = () => ({ json: s.lista });
    await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
      const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
      await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
    });
    await abrir(page);
    await expect(secaoLinks(page).getByRole("listitem")).toHaveCount(3, { timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Link para o cliente" })).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Desligar" })).toHaveCount(0);
  });
  expect(s.criados).toHaveLength(0);
  expect(bloqueados).toEqual([]);
});

// Busca dos grupos no "Link para o cliente" (03-FLUXO 7b): o "Buscar grupo" de Grupos, com ilike no banco simulado por
// gruposComBusca (54 grupos do workspace). Os marcados ficam e contam no N/50 fora do resultado; o limite vale.
test("link para o cliente: busca de grupos no banco, marcados ficam, contador, limite de 50, vazio e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  const muitos = [
    ...Array.from({ length: 52 }, (_, i) => `Grupo VIP ${String(i + 1).padStart(2, "0")}`),
    "Lista Amanhã",
    "Promoção Verão",
  ].map((subject, i) => ({
    id: `00000000-0000-4000-8000-0000000005${String(i).padStart(2, "0")}`,
    subject,
  }));
  const idDe = (nome: string) => muitos.find((g) => g.subject === nome)!.id;
  const pedidos = await gruposComBusca(page, () => muitos);
  const ultimo = () => pedidos.at(-1)!;
  await abrir(page);
  const j = janela(page);
  const busca = j.getByRole("searchbox", { name: "Buscar grupo" });
  const caixa = (nome: string) => j.getByRole("checkbox", { name: nome, exact: true });
  const itens = j.getByRole("list", { name: "Grupos" }).getByRole("listitem");

  await test.step("sem acento e sem maiúscula: promocao, PROMOÇÃO e ção acham Promoção Verão; os marcados continuam marcados", async () => {
    await page.getByRole("button", { name: "Link para o cliente" }).click();
    await expect(caixa("Grupo VIP 01")).toBeVisible({ timeout: 30_000 });
    await expect(itens).toHaveCount(54);
    for (const termo of ["promocao", "ção", "PROMOÇÃO"]) {
      await busca.fill(termo);
      // B43: o texto vai como digitado; quem tira acento e maiúscula é o banco (wa_groups_search).
      await expect.poll(() => buscaDoPedido(ultimo())).toBe(termo);
      await expect(itens).toHaveCount(1);
      await expect(caixa("Promoção Verão")).toBeVisible();
    }
    expect(ultimo().searchParams.get("p_order")).toBe("nome");
    expect(ultimo().searchParams.get("p_limit")).toBe("500");
    await caixa("Promoção Verão").check();
    await expect(j.getByText("1/50")).toBeVisible();
    await busca.fill("lista amanhã");
    await expect.poll(() => buscaDoPedido(ultimo())).toBe("lista amanhã");
    await caixa("Lista Amanhã").check();
    await expect(j.getByText("2/50")).toBeVisible();
    await busca.fill("promoção");
    await expect(caixa("Promoção Verão")).toBeChecked();
    await claroEEscuro(page, foto, "cliente-busca-1-resultado");
  });

  await test.step("limite de 50 contando os marcados fora do resultado", async () => {
    await busca.fill("grupo vip");
    await expect(itens).toHaveCount(52);
    await expect(caixa("Promoção Verão")).toHaveCount(0);
    await expect(j.getByText("2/50")).toBeVisible();
    for (let i = 1; i <= 48; i++) await caixa(`Grupo VIP ${String(i).padStart(2, "0")}`).check();
    await expect(j.getByText("50/50")).toBeVisible();
    await expect(caixa("Grupo VIP 49")).toBeDisabled();
    await busca.fill("Promoção");
    await expect(caixa("Promoção Verão")).toBeChecked();
    await expect(caixa("Promoção Verão")).toBeEnabled();
    await expect(j.getByText("50/50")).toBeVisible();
  });

  await test.step("vazio da busca com Limpar busca; 390 px", async () => {
    await busca.fill("zzz");
    await expect(j.getByText("Nenhum grupo com esse nome.", { exact: true })).toBeVisible();
    await claroEEscuro(page, foto, "cliente-busca-2-vazio");
    await em390px(page);
    expect(await j.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "cliente-busca-3-vazio-390");
    await page.setViewportSize({ width: 1440, height: 900 });
    await j.getByRole("button", { name: "Limpar busca" }).click();
    await expect(busca).toHaveValue("");
    await expect(busca).toBeFocused();
    await expect(itens).toHaveCount(54);
    expect(buscaDoPedido(ultimo())).toBeNull();
  });

  await test.step("Gerar leva os 50 marcados", async () => {
    await j.getByRole("button", { name: "Gerar link", exact: true }).click();
    await expect.poll(() => s.criados.length).toBe(1);
    const ids = s.criados[0]!["p_group_ids"] as string[];
    expect(ids).toHaveLength(50);
    expect(ids).toEqual(expect.arrayContaining([idDe("Promoção Verão"), idDe("Lista Amanhã")]));
  });
  expect(bloqueados).toEqual([]);
});

// Seleção na janela: campanhas pelos grupos marcados, "Selecionar todos/todas" sobre o visível, limite de 20 com a
// frase, campanha sem envio desabilitada, e a janela que cabe na tela com o rodapé fixo (1280x720 e 390 px).
test("link para o cliente: campanhas dos grupos marcados, selecionar todas, limite de 20, sem envio e rodapé fixo", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1280, height: 720 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  const LONGA =
    "Campanha de lançamento do curso completo de confeitaria artesanal para iniciantes da turma de novembro";
  const nr = (i: number) => `Campanha Turma 1 nº ${String(i).padStart(2, "0")}`;
  const idC = (i: number) => `00000000-0000-4000-8000-0000000006${String(i).padStart(2, "0")}`;
  const SEM_ENVIO = "00000000-0000-4000-8000-000000000690";
  const t1 = [GRUPOS[0]!.id];
  // Mais novas primeiro, como o banco ordena: a longa, nº 01, a sem envio, nº 02 a nº 23 e 2 só da Turma 2.
  const lista = [
    campanha(idC(0), LONGA, "done", t1),
    campanha(idC(1), nr(1), "done", t1),
    campanha(SEM_ENVIO, "Campanha sem envio da Turma 1", "canceled", t1, false),
    ...Array.from({ length: 22 }, (_, k) => campanha(idC(k + 2), nr(k + 2), "done", t1)),
    campanha("00000000-0000-4000-8000-000000000697", "Campanha só da Turma 2 A", "done", [
      GRUPOS[1]!.id,
    ]),
    campanha("00000000-0000-4000-8000-000000000698", "Campanha só da Turma 2 B", "canceled", [
      GRUPOS[1]!.id,
    ]),
  ];
  const leituras: string[] = [];
  await page.route(/\/rest\/v1\/wa_group_campaigns\?/, (route) => {
    leituras.push(decodeURIComponent(route.request().url()));
    return route.fulfill({ json: lista });
  });
  await abrir(page);
  const j = janela(page);
  const caixa = (nome: string) => j.getByRole("checkbox", { name: nome, exact: true });
  const campanhas = j.getByRole("list", { name: "Campanhas" });
  const todas = caixa("Selecionar todas");
  const miolo = j.locator("form > div").first();
  const buscaCampanha = j.getByRole("searchbox", { name: "Buscar campanhas" });

  await test.step("a leitura pede group_ids e no máximo 1 parte enviada por etapa", async () => {
    await page.getByRole("button", { name: "Link para o cliente" }).click();
    await expect(caixa("Turma de teste 1")).toBeVisible({ timeout: 30_000 });
    await expect.poll(() => leituras.length).toBeGreaterThan(0);
    const url = leituras.at(-1)!;
    expect(url).toContain("group_ids");
    expect(url).toContain(
      "wa_group_campaign_steps.wa_group_broadcasts.wa_group_broadcast_sends.status=eq.sent",
    );
    expect(url).toContain(
      "wa_group_campaign_steps.wa_group_broadcasts.wa_group_broadcast_sends.limit=1",
    );
  });

  await test.step("sem grupo marcado: vazio, e Mostrar todas / Mostrar só", async () => {
    await expect(j.getByText("Marque um grupo para ver as campanhas dele.")).toBeVisible();
    await expect(campanhas).toHaveCount(0);
    await j.getByRole("button", { name: "Mostrar todas as campanhas" }).click();
    await expect(campanhas.getByRole("listitem")).toHaveCount(27);
    await j.getByRole("button", { name: "Mostrar só as dos grupos marcados" }).click();
    await expect(j.getByText("Marque um grupo para ver as campanhas dele.")).toBeVisible();
    await expect(j.getByText("0/20")).toBeVisible();
  });

  await test.step("grupo marcado: só as campanhas dele; sem envio desabilitada; nome longo com reticências", async () => {
    await caixa("Turma de teste 1").check();
    await expect(campanhas.getByRole("listitem")).toHaveCount(25);
    await expect(campanhas).not.toContainText("Campanha só da Turma 2");
    const semEnvio = campanhas.getByRole("listitem").filter({ hasText: "Campanha sem envio" });
    await expect(semEnvio).toContainText("Ainda não enviada");
    await expect(caixa("Campanha sem envio da Turma 1")).toBeDisabled();
    const rotulo = campanhas.locator("label", { hasText: "Campanha de lançamento" });
    await expect(rotulo).toHaveAttribute("title", LONGA);
    expect(await rotulo.evaluate((el) => el.scrollWidth > el.clientWidth)).toBe(true);
  });

  await test.step("Selecionar todas só sobre o que a busca mostra; desmarcar tudo", async () => {
    await buscaCampanha.fill("nº 0");
    await expect(campanhas.getByRole("listitem")).toHaveCount(9);
    await todas.check();
    await expect(j.getByText("9/20")).toBeVisible();
    await buscaCampanha.fill("");
    await expect(caixa(nr(9))).toBeChecked();
    await expect(caixa(nr(10))).not.toBeChecked();
    await expect(caixa(LONGA)).not.toBeChecked();
    await buscaCampanha.fill("nº 0");
    await expect(todas).toBeChecked();
    await todas.uncheck();
    await expect(j.getByText("0/20")).toBeVisible();
    await buscaCampanha.fill("");
  });

  await test.step("mais de 20: as 20 mais novas e a frase; a sem envio fica de fora", async () => {
    await expect(j.getByText("Cada link leva no máximo 20 campanhas.")).toHaveCount(0);
    await todas.check();
    await expect(j.getByText("20/20")).toBeVisible();
    await expect(j.getByText("Cada link leva no máximo 20 campanhas.")).toBeVisible();
    await expect(caixa(LONGA)).toBeChecked();
    await expect(caixa(nr(19))).toBeChecked();
    await expect(caixa(nr(20))).not.toBeChecked();
    await expect(caixa(nr(20))).toBeDisabled();
    await expect(caixa("Campanha sem envio da Turma 1")).not.toBeChecked();
    await expect(todas).toBeChecked();
  });

  await test.step("desmarcar o grupo não desmarca as campanhas", async () => {
    await caixa("Turma de teste 1").uncheck();
    await expect(j.getByText("Marque um grupo para ver as campanhas dele.")).toBeVisible();
    await expect(j.getByText("20/20")).toBeVisible();
    await caixa("Turma de teste 1").check();
    await expect(caixa(LONGA)).toBeChecked();
  });

  await test.step("Selecionar todos dos grupos só sobre o resultado da busca", async () => {
    const busca = j.getByRole("searchbox", { name: "Buscar grupo" });
    await busca.fill("3");
    await expect(j.getByRole("list", { name: "Grupos" }).getByRole("listitem")).toHaveCount(1);
    await caixa("Selecionar todos").check();
    await expect(j.getByText("2/50")).toBeVisible();
    await caixa("Selecionar todos").uncheck();
    await expect(j.getByText("1/50")).toBeVisible();
    await busca.fill("");
    await expect(caixa("Turma de teste 1")).toBeChecked();
    await expect(caixa("Turma de teste 3")).not.toBeChecked();
  });

  // O miolo rola (topo e fim) e o rodapé com Cancelar e Gerar link continua inteiro na tela; nada rola na horizontal.
  async function rodapeFixo() {
    const rola = await miolo.evaluate((el) => el.scrollHeight > el.clientHeight);
    expect(rola).toBe(true);
    for (const fim of [true, false]) {
      await miolo.evaluate((el, f) => el.scrollTo({ top: f ? el.scrollHeight : 0 }), fim);
      await expect(j.getByRole("button", { name: "Gerar link", exact: true })).toBeInViewport({
        ratio: 1,
      });
      await expect(j.getByRole("button", { name: "Cancelar" })).toBeInViewport({ ratio: 1 });
    }
    const vp = page.viewportSize()!;
    const caixaJanela = (await j.boundingBox())!;
    expect(caixaJanela.height).toBeLessThanOrEqual(vp.height * 0.9 + 1);
    expect(caixaJanela.x).toBeGreaterThanOrEqual(0);
    expect(caixaJanela.x + caixaJanela.width).toBeLessThanOrEqual(vp.width);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    expect(await j.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    expect(await miolo.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
  }

  await test.step("1280x720: rodapé fixo, sem rolagem horizontal e captura", async () => {
    await rodapeFixo();
    await quieta(page);
    await page.screenshot({ path: foto("cliente-selecao-1280x720"), mask: [rodape(page)] });
  });

  await test.step("390 px: rodapé fixo, sem rolagem horizontal e captura", async () => {
    await em390px(page);
    await rodapeFixo();
    await quieta(page);
    await page.screenshot({ path: foto("cliente-selecao-390"), mask: [rodape(page)] });
    await page.setViewportSize({ width: 1280, height: 720 });
  });

  await test.step("Gerar link leva o grupo e as 20 campanhas, sem a não enviada", async () => {
    await j.getByRole("button", { name: "Gerar link", exact: true }).click();
    await expect.poll(() => s.criados.length).toBe(1);
    expect(s.criados[0]!["p_group_ids"]).toEqual(t1);
    const ids = s.criados[0]!["p_campaign_ids"] as string[];
    expect(ids).toHaveLength(20);
    expect(ids).not.toContain(SEM_ENVIO);
    expect(ids).toEqual([0, ...Array.from({ length: 19 }, (_, k) => k + 1)].map(idC));
  });
  expect(bloqueados).toEqual([]);
});

// Página pública do "Link para o cliente" (B22d; Manywolf docs/lovable-prompts/whatsapp-6.md): o painel com 2 grupos
// (total e uma seção por grupo) e 1 campanha. 30 dias no período (o gráfico rola dentro do cartão no celular). A
// resposta traz também o que a página NÃO pode mostrar (mensagens, vendas e pessoa): a lista branca deixa de fora.
const PNG_1PX = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==",
  "base64",
);
const FOTO_OK = "https://fotos.exemplo.com.br/gp-turma-1.png?token=assinado";
const DIAS = Array.from({ length: 30 }, (_, i) =>
  new Date(Date.UTC(2026, 9, 12 + i)).toISOString().slice(0, 10),
);
const serie = (entrada: (i: number) => number, saida: (i: number) => number) =>
  DIAS.map((dia, i) => ({ dia, entradas: entrada(i), saidas: saida(i) }));
const SEM_CLIQUES = { total: 0, links: [], nota: null };
const GRUPO_1 = {
  nome: "Turma de teste 1",
  foto: FOTO_OK,
  entradas: 120,
  saidas: 8,
  por_dia: serie(
    () => 4,
    (i) => (i < 8 ? 1 : 0),
  ),
  tempo_medio_segundos: 5400,
  no_grupo_hoje: 300,
  enquetes: [],
  cliques: SEM_CLIQUES,
};
const GRUPO_2 = {
  nome: "Turma de teste 2",
  foto: null,
  entradas: 30,
  saidas: 1,
  por_dia: serie(
    () => 1,
    (i) => (i === 0 ? 1 : 0),
  ),
  tempo_medio_segundos: null,
  no_grupo_hoje: 90,
  enquetes: [
    {
      pergunta: "Qual horário é melhor?",
      votantes: 0,
      opcoes: [
        { opcao: "19h", votos: 0 },
        { opcao: "20h", votos: 0 },
      ],
    },
  ],
  cliques: SEM_CLIQUES,
};
const TOTAL = {
  entradas: 150,
  saidas: 9,
  por_dia: serie(
    () => 5,
    (i) => (i < 8 ? 1 : 0) + (i === 0 ? 1 : 0),
  ),
  tempo_medio_segundos: 5000,
  no_grupo_hoje: 390,
  enquetes: [],
  cliques: SEM_CLIQUES,
};
const CAMPANHA_PUBLICA = {
  nome: "Campanha de teste A",
  grupos: [
    { nome: "Turma de teste 1", foto: FOTO_OK },
    { nome: "Turma de teste 2", foto: null },
  ],
  ...TOTAL,
  enquetes: [
    {
      pergunta: "Qual horário é melhor para a aula?",
      votantes: 12,
      opcoes: [
        { opcao: "19h", votos: 4 },
        { opcao: "20h", votos: 9 },
      ],
    },
  ],
  cliques: { total: 0, links: [], nota: "links diretos, sem contagem" },
  // Fora da lista branca: não aparecem.
  etapas: [
    { quando: "2026-10-22T19:00", tipo: "texto", texto: "Mensagem da campanha que não aparece" },
  ],
  vendas: { por_moeda: [{ moeda: "BRL", compras: 3, receita: 1497 }] },
};
const RELATORIO = {
  tipo: "relatorio",
  fuso: "America/Recife",
  periodo: { de: "2026-10-12", ate: "2026-11-10" },
  vence_em: "2026-12-10T09:00",
  grupos: [GRUPO_1, GRUPO_2],
  total: TOTAL,
  campanhas: [CAMPANHA_PUBLICA],
  participantes: [{ nome: "Maria Souza", telefone: "5511987654321" }],
  vendas: { receita: 1497 },
};
const PROIBIDOS = [
  "Maria Souza",
  "5511987654321",
  "1497",
  "BRL",
  "Vendas",
  "Mensagem da campanha que não aparece",
];

// Só contam os GETs que completaram. No dev, o StrictMode do React monta o efeito da página duas vezes
// (PaginaResultados.tsx:74-82): a desmontagem aborta o primeiro GET (net::ERR_ABORTED) e o segundo completa. No build de
// produção sai um GET só. O resultado pode ser uma função do pedido, para marcar cada resposta.
const eGetResultados = (r: Request) => r.method() === "GET" && r.url().includes("/mw-results-link");

async function edgeSimulada(page: Page, resultado: unknown) {
  const s = {
    completos: [] as { req: Request; auth: string | null; url: string }[],
    cancelados: [] as Request[],
    resultado,
  };
  page.on("requestfinished", (r) => {
    if (eGetResultados(r))
      s.completos.push({ req: r, auth: r.headers()["authorization"] ?? null, url: r.url() });
  });
  page.on("requestfailed", (r) => {
    if (eGetResultados(r)) s.cancelados.push(r);
  });
  await page.context().route(/supabase\.co\//, (route) => {
    const u = new URL(route.request().url());
    if (u.pathname.startsWith("/functions/v1/mw-results-link")) return route.fallback();
    return route.abort("blockedbyclient");
  });
  await page.route(/\/functions\/v1\/mw-results-link/, async (route) => {
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fulfill({ status: 204 });
    const r =
      typeof s.resultado === "function"
        ? (s.resultado as (q: Request) => unknown)(req)
        : s.resultado;
    return route.fulfill({ json: { resultado: r } });
  });
  return s;
}

// Cabeçalho do painel (pedido da dona, 14/11): o título "Resultados" e cada foto de grupo com o nome ao lado (56 px a
// partir de sm, 48 px no celular).
const cabecalho = (page: Page) =>
  page.getByRole("heading", { level: 1, name: "Resultados" }).locator("xpath=../..");
const larguraFoto = (item: Locator) =>
  item
    .locator("[aria-hidden]")
    .first()
    .evaluate((el) => el.getBoundingClientRect().width);

test("página pública: painel com grupos e campanha, sempre clara, sem vendas nem pessoa; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  await page.route(/fotos\.exemplo\.com\.br/, (route) =>
    route.fulfill({ contentType: "image/png", body: PNG_1PX }),
  );
  const s = await edgeSimulada(page, RELATORIO);
  await page.goto(`/resultados#${TOKEN}`);

  await test.step("título, a campanha, o total e uma seção por grupo, e o rodapé", async () => {
    await expect(page.getByRole("heading", { level: 1, name: "Resultados" })).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByText("De 12/10/2026 a 10/11/2026")).toBeVisible();

    const campanha = page.getByRole("region", { name: "Campanha de teste A" });
    // O nome da campanha como subtítulo (Newsreader, 20 px a partir de sm).
    expect(
      await campanha
        .getByRole("heading", { level: 2, name: "Campanha de teste A" })
        .evaluate((el) => getComputedStyle(el).fontSize),
    ).toBe("20px");
    const itens = campanha.getByRole("list", { name: "Grupos" }).getByRole("listitem");
    await expect(itens).toHaveText([/Turma de teste 1$/, /Turma de teste 2$/]);
    for (const nome of ["Turma de teste 1", "Turma de teste 2"]) {
      const item = itens.filter({ hasText: nome });
      await expect(item.getByText(nome, { exact: true })).toBeVisible();
      await expect(item).toHaveAttribute("title", nome);
      expect(await larguraFoto(item)).toBe(56);
    }
    await cabecalho(page).screenshot({ path: foto("cabecalho-cliente-desktop") });
    await campanha
      .getByRole("heading", { level: 2, name: "Campanha de teste A" })
      .locator("xpath=../..")
      .screenshot({ path: foto("cabecalho-cliente-campanha-desktop") });
    await expect(campanha).toContainText("Entraram150");
    const votos = campanha.getByRole("list", { name: "Votos: Qual horário é melhor para a aula?" });
    await expect(votos.getByRole("listitem")).toHaveText([
      /19h\s*4 votos\s*33%/,
      /20h\s*9 votos\s*75%/,
    ]);
    // Só link direto: 0 cliques e a nota do servidor.
    const cliques = campanha.getByRole("region", { name: "Cliques nos links" });
    await expect(cliques).toContainText("0 cliques");
    await expect(cliques).toContainText("links diretos, sem contagem");

    const todos = page.getByRole("region", { name: "Todos os grupos" });
    await expect(todos).toContainText("Entraram150");
    await expect(todos).toContainText("Saíram9");
    await expect(todos).toContainText("No grupo hoje390");
    await expect(todos).toContainText("Tempo médio1 h 23 min");
    await expect(
      todos.getByRole("img", {
        name: /^Entradas e saídas por dia, de 12\/10 a 10\/11: 150 entradas e 9 saídas\./,
      }),
    ).toBeVisible();
    await expect(todos.getByText("Nenhum clique no período.")).toBeVisible();

    const g1 = page.getByRole("region", { name: "Turma de teste 1" });
    await expect(g1).toContainText("Tempo médio1 h 30 min");
    await expect
      .poll(() =>
        g1
          .locator("img")
          .first()
          .evaluate((i: HTMLImageElement) => i.complete && i.naturalWidth > 0),
      )
      .toBe(true);
    const g2 = page.getByRole("region", { name: "Turma de teste 2" });
    await expect(g2).toContainText("Tempo médiosem saídas no período");
    // Sem foto: a inicial do nome.
    await expect(g2.locator("img")).toHaveCount(0);
    await expect(g2.locator("h2").locator("..").locator("[aria-hidden]").first()).toHaveText("T");
    // Enquete com 0 votantes: 0%.
    await expect(
      g2.getByRole("list", { name: "Votos: Qual horário é melhor?" }).getByRole("listitem"),
    ).toHaveText([/19h\s*0 votos\s*0%/, /20h\s*0 votos\s*0%/]);

    await expect(page.getByText("Relatório gerado pelo WolFlow")).toBeVisible();
    await expect(page.getByText("Vale até 10/12/2026 09:00")).toBeVisible();
    expect(s.completos).toHaveLength(1);
    expect(s.completos[0]!.auth).toBe(`Bearer ${TOKEN}`);
    expect(s.completos[0]!.url).not.toContain(TOKEN);
  });

  await test.step("sem mensagens, vendas nem nome ou telefone de pessoa", async () => {
    const texto = await page.locator("body").innerText();
    for (const p of PROIBIDOS) expect(texto, `não mostra "${p}"`).not.toContain(p);
  });

  await test.step("sempre clara, mesmo com o sistema escuro", async () => {
    const fundo = () =>
      page.evaluate(
        () => getComputedStyle(document.querySelector("main")!.parentElement!).backgroundColor,
      );
    await page.emulateMedia({ colorScheme: "light" });
    const claro = await fundo();
    await page.emulateMedia({ colorScheme: "dark" });
    await page.waitForFunction(() => matchMedia("(prefers-color-scheme: dark)").matches);
    await quieta(page);
    expect(await fundo()).toBe(claro);
    await page.screenshot({ path: foto("cliente-publica-1"), fullPage: true });
    await page.emulateMedia({ colorScheme: "light" });
  });

  await test.step("390 px: a página não rola para o lado; o gráfico de 30 dias rola dentro dele", async () => {
    await em390px(page);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    const itens390 = page
      .getByRole("region", { name: "Campanha de teste A" })
      .getByRole("list", { name: "Grupos" })
      .getByRole("listitem");
    expect(await larguraFoto(itens390.first())).toBe(48);
    await page
      .getByRole("region", { name: "Campanha de teste A" })
      .getByRole("heading", { level: 2, name: "Campanha de teste A" })
      .locator("xpath=../..")
      .screenshot({ path: foto("cabecalho-cliente-campanha-390") });
    const grafico = page
      .getByRole("region", { name: "Todos os grupos" })
      .getByRole("img", { name: /^Entradas e saídas por dia/ });
    expect(await grafico.evaluate((el) => el.scrollWidth > el.clientWidth)).toBe(true);
    await page.screenshot({ path: foto("cliente-publica-2-390"), fullPage: true });
  });

  await test.step("sem grupos e sem campanhas: o texto do vazio", async () => {
    await page.setViewportSize({ width: 1440, height: 900 });
    s.resultado = { ...RELATORIO, grupos: [], total: null, campanhas: [] };
    await page.goto("about:blank");
    await page.goto(`/resultados#${TOKEN}-2`);
    await expect(page.getByText("Nada para mostrar neste link ainda.")).toBeVisible({
      timeout: 30_000,
    });
    await page.screenshot({ path: foto("cliente-publica-3-vazio") });
  });
});

// Um grupo só, sem campanha: o título "Resultados" e, abaixo, a foto (aqui sem foto: a inicial) com o nome do grupo.
test("página pública: um grupo só leva a inicial e o nome do grupo no cabeçalho", async ({
  page,
}, testInfo) => {
  test.setTimeout(60_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  await edgeSimulada(page, { ...RELATORIO, grupos: [GRUPO_2], total: null, campanhas: [] });
  await page.goto(`/resultados#${TOKEN}`);
  await expect(page.getByRole("heading", { level: 1, name: "Resultados" })).toBeVisible({
    timeout: 30_000,
  });
  const item = cabecalho(page).getByRole("list", { name: "Grupos" }).getByRole("listitem");
  await expect(item).toHaveCount(1);
  await expect(item.getByText("Turma de teste 2", { exact: true })).toBeVisible();
  await expect(item.locator("[aria-hidden]").first()).toHaveText("T");
  await cabecalho(page).screenshot({ path: testInfo.outputPath("cabecalho-um-grupo-desktop.png") });
  await expect(page.getByRole("main")).toContainText("Entraram30");
  await expect(page.getByRole("main").locator("img")).toHaveCount(0);
  await expect(page.getByRole("region", { name: "Todos os grupos" })).toHaveCount(0);
  await page.screenshot({
    path: testInfo.outputPath("cliente-publica-4-um-grupo.png"),
    fullPage: true,
  });
});

// O GET que o StrictMode do dev cancela não pinta a tela: cada GET recebe uma campanha com o número dele (pela ordem em
// que saiu) e só a do pedido que completou aparece. Um completo por token.
test("página pública: o GET cancelado na montagem não pinta a tela; um completo por token", async ({
  page,
}) => {
  test.setTimeout(60_000);
  const numero = new Map<Request, number>();
  page.on("request", (r) => {
    if (eGetResultados(r)) numero.set(r, numero.size + 1);
  });
  const nome = (n: number | undefined) => `Campanha do pedido ${n ?? 0}`;
  const s = await edgeSimulada(page, (req: Request) => ({
    ...RELATORIO,
    campanhas: [{ ...CAMPANHA_PUBLICA, nome: nome(numero.get(req)) }],
  }));
  await page.goto(`/resultados#${TOKEN}`);
  await expect(page.getByRole("heading", { level: 1, name: "Resultados" })).toBeVisible({
    timeout: 30_000,
  });
  await expect.poll(() => s.completos.length).toBe(1);
  const vivo = numero.get(s.completos[0]!.req);
  await expect(page.getByRole("region", { name: nome(vivo) })).toBeVisible();
  for (const r of s.cancelados) {
    await expect(page.getByText(nome(numero.get(r)))).toHaveCount(0);
  }
  expect(numero.size).toBe(s.completos.length + s.cancelados.length);
  console.log(
    `${numero.size} GET(s): 1 completo (o ${vivo}º), ${s.cancelados.length} cancelado(s)`,
  );
});
