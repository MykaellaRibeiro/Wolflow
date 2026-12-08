import { expect, test, type Locator, type Page, type Request, type Route } from "@playwright/test";
import { gruposComBusca } from "./grupos-busca";

// Prova da B22 (Manywolf docs/recados-front.md:274-320): "Link de resultados" na campanha concluída e a página pública
// /resultados. Tudo simulado por page.route: login real no Wolf Gestão só para abrir o editor; a campanha, o número, os
// grupos, as 3 RPCs do link e a Edge mw-results-link respondem pelo mock. Toda escrita real é bloqueada. Capturas sem
// dado pessoal (só dado simulado; o rodapé com o e-mail da sessão sai coberto).
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const CONTA = "00000000-0000-4000-8000-0000000000a1";
const CAMPANHA = "00000000-0000-4000-8000-0000000000c1";
const TOKEN = "tok_b22_simulado_9f3c1a7e5d2b4c6a8e0f1b3d5a7c9e2f";
// B39 (Manywolf docs/recados-front.md:943-946): a criação devolve o caminho e o endereço é <base>/<caminho>.
const BASE = "https://wolflowv1.lovable.app";
const CAMINHO = `r/loja-teste/lancamento-${TOKEN}`;
const NAO_ENCONTRADO = "Link não encontrado ou fora do prazo.";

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
    // O endereço do link (com o token) e o rodapé cobertos.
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

// Só leitura chega ao Supabase; o resto é bloqueado e anotado (as simulações da página respondem antes).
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

const semTransicao = (page: Page) =>
  page.evaluate(() =>
    Promise.all(
      document
        .getAnimations()
        .filter((a) => a.effect?.getTiming().iterations !== Infinity)
        .map((a) => a.finished.catch(() => null)),
    ).then(() => null),
  );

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

// App: a classe .dark do styles.css. Página pública: sempre clara (PaginaResultados.tsx:5); o emulateMedia escuro
// confere que ela não muda com o tema do sistema. `cobrir`: o que mais vai coberto (o endereço com o token).
async function claroEEscuro(
  page: Page,
  foto: (n: string) => string,
  nome: string,
  publica = false,
  cobrir: Locator[] = [],
) {
  const tema = async (escuro: boolean) => {
    if (publica) {
      await page.emulateMedia({ colorScheme: escuro ? "dark" : "light" });
      await page.waitForFunction(
        (e) => matchMedia("(prefers-color-scheme: dark)").matches === e,
        escuro,
      );
    } else {
      await page.evaluate((v) => document.documentElement.classList.toggle("dark", v), escuro);
      await temaEscuro(page, escuro);
    }
    await semTransicao(page);
    await quieta(page);
  };
  const mask = [rodape(page), ...cobrir];
  await tema(false);
  await page.screenshot({ path: foto(`${nome}-claro`), fullPage: true, mask });
  await tema(true);
  await page.screenshot({ path: foto(`${nome}-escuro`), fullPage: true, mask });
  await tema(false);
}

const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});
const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;

const conta = {
  id: CONTA,
  workspace_id: WOLF_GESTAO,
  provider: "evolution",
  phone: "5511912345678",
  profile_name: "Wolf VIP",
  status: "connected",
  status_reason: null,
  connected_at: "2026-10-20T12:00:00.000Z",
  private_send_risk_accepted_at: null,
  private_send_risk_accepted_by: null,
  private_send_risk_terms_version: null,
  created_at: "2026-10-20T12:00:00.000Z",
  updated_at: "2026-10-20T12:00:00.000Z",
};
const grupos = ["Mentoria Wolf Turma 7", "Clientes VIP Black"].map((s, i) => ({
  id: `00000000-0000-4000-8000-00000000010${i}`,
  wa_account_id: CONTA,
  subject: s,
  size: 900 - i * 100,
  synced_at: "2026-10-20T12:00:00.000Z",
  created_at: "2026-10-20T12:00:00.000Z",
}));
const relatorio = (status: string) => ({
  id: CAMPANHA,
  workspace_id: WOLF_GESTAO,
  wa_account_id: CONTA,
  name: "Lançamento de outubro",
  group_ids: grupos.map((g) => g.id),
  status,
  draft_revision: 9,
  created_by: null,
  created_at: "2026-10-20T12:00:00.000Z",
  updated_at: "2026-10-28T12:00:00.000Z",
  steps: [],
});
const linha = (id: string, status: string, extra: Record<string, unknown> = {}) => ({
  id,
  created_at: "2026-10-28T12:00:00.000Z",
  expires_at: "2026-11-27T12:00:00.000Z",
  revoked_at: null,
  status,
  ...extra,
});

// Campanha concluída e as 3 RPCs do link, simuladas. O create devolve o token (só nele) e entra na lista como ativo.
async function linkSimulado(page: Page, status = "done") {
  const s = {
    criados: [] as Record<string, unknown>[],
    leiturasLista: 0,
    desligados: [] as Record<string, unknown>[],
    lista: [
      linha("00000000-0000-4000-8000-0000000000d1", "ativo"),
      linha("00000000-0000-4000-8000-0000000000d2", "vencido", {
        expires_at: "2026-11-01T12:00:00.000Z",
      }),
      linha("00000000-0000-4000-8000-0000000000d3", "desligado", {
        revoked_at: "2026-10-30T15:00:00.000Z",
      }),
    ] as Record<string, unknown>[],
    criar: null as ((route: Route) => Promise<void>) | null,
    listar: null as ((route: Route) => Promise<void>) | null,
  };
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) => route.fulfill({ json: [conta] }));
  await page.route(/\/rest\/v1\/wa_groups\?/, (route) => route.fulfill({ json: grupos }));
  // B43: a escolha e a busca de grupos vêm da wa_groups_search (a mesma lista).
  await gruposComBusca(page, () => grupos);
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_report/, (route) =>
    route.fulfill({ json: relatorio(status) }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_results_link_create/, (route) => {
    s.criados.push(corpo(route));
    if (s.criar) return s.criar(route);
    const id = "00000000-0000-4000-8000-0000000000d9";
    s.lista = [linha(id, "ativo", { created_at: new Date().toISOString() }), ...s.lista];
    return route.fulfill({
      json: { id, token: TOKEN, expires_at: "2026-11-18T12:00:00.000Z", caminho: CAMINHO },
    });
  });
  await page.route(/\/functions\/v1\/mw-link$/, (route) =>
    route.request().method() === "OPTIONS"
      ? route.fallback()
      : route.fulfill({ json: { base: BASE } }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_results_links_list/, (route) => {
    s.leiturasLista += 1;
    if (s.listar) return s.listar(route);
    return route.fulfill({ json: s.lista });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_results_link_revoke/, (route) => {
    const c = corpo(route);
    s.desligados.push(c);
    s.lista = s.lista.map((l) =>
      l["id"] === c["p_link_id"]
        ? { ...l, status: "desligado", revoked_at: new Date().toISOString() }
        : l,
    );
    return route.fulfill({ json: true });
  });
  return s;
}

const janela = (page: Page) => page.getByRole("dialog", { name: "Link de resultados" });
const itens = (page: Page) =>
  janela(page).getByRole("list", { name: "Links desta campanha" }).getByRole("listitem");

test("link de resultados: gerar, endereço uma vez só, Copiar, lista com 3 estados e Desligar", async ({
  page,
  context,
}, testInfo) => {
  test.setTimeout(180_000);
  await context.grantPermissions(["clipboard-read", "clipboard-write"]);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await linkSimulado(page);
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  const botao = page.getByRole("button", { name: "Link de resultados" });

  await test.step("campanha concluída: botão e lista com Ativo, Vencido e Desligado", async () => {
    await expect(botao).toBeVisible({ timeout: 30_000 });
    await botao.click();
    await expect(janela(page)).toBeVisible();
    await expect(page.getByLabel("Validade em dias")).toHaveValue("30");
    await expect(itens(page)).toHaveCount(3);
    for (const [i, rotulo] of ["Ativo", "Vencido", "Desligado"].entries()) {
      await expect(itens(page).nth(i)).toContainText(rotulo);
    }
    // Desligar só no ativo.
    await expect(janela(page).getByRole("button", { name: "Desligar" })).toHaveCount(1);
    await expect(itens(page).nth(0).getByRole("button", { name: "Desligar" })).toBeVisible();
    await claroEEscuro(page, foto, "link-1-janela");
  });

  await test.step("validade fora de 1 a 90: a frase e nenhum pedido", async () => {
    await page.getByLabel("Validade em dias").fill("0");
    await janela(page).getByRole("button", { name: "Gerar" }).click();
    await expect(janela(page).getByRole("alert")).toHaveText("Escolha de 1 a 90 dias.");
    expect(s.criados).toEqual([]);
  });

  await test.step("gerar com 7 dias: endereço <base>/<caminho> e o aviso, Copiar", async () => {
    const antes = s.leiturasLista;
    await page.getByLabel("Validade em dias").fill("7");
    await janela(page).getByRole("button", { name: "Gerar" }).click();
    const endereco = janela(page).getByLabel("Endereço do link");
    // B39: <base>/<caminho> da criação, nunca a origem do app.
    await expect(endereco).toHaveValue(`${BASE}/${CAMINHO}`);
    expect(s.criados).toEqual([{ p_campaign_id: CAMPANHA, p_days: 7 }]);
    await expect(
      janela(page).getByText("Este link só aparece agora. Gerar outro desliga este."),
    ).toBeVisible();
    await janela(page).getByRole("button", { name: "Copiar" }).click();
    await expect(
      janela(page).getByRole("status").filter({ hasText: "Endereço copiado." }),
    ).toBeVisible();
    expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(`${BASE}/${CAMINHO}`);
    // A lista é relida e o link novo entra como ativo, sem o token.
    await expect.poll(() => s.leiturasLista).toBeGreaterThan(antes);
    await expect(itens(page)).toHaveCount(4);
    await expect(
      janela(page).getByRole("list", { name: "Links desta campanha" }),
    ).not.toContainText(TOKEN);
    // O token não fica guardado no navegador nem na URL do app.
    const guardado = await page.evaluate(
      () => JSON.stringify({ ...localStorage }) + JSON.stringify({ ...sessionStorage }),
    );
    expect(guardado).not.toContain(TOKEN);
    expect(page.url()).not.toContain(TOKEN);
    // O endereço fica só no estado da janela: a resposta do gerar já saiu do cache de mutations.
    await expect.poll(() => tokenNoCache(page, TOKEN)).toBe(false);
    await claroEEscuro(page, foto, "link-2-gerado", false, [endereco]);
  });

  await test.step("fechar a janela some com o endereço", async () => {
    await page.keyboard.press("Escape");
    await expect(janela(page)).toHaveCount(0);
    await botao.click();
    await expect(janela(page)).toBeVisible();
    await expect(janela(page).getByLabel("Endereço do link")).toHaveCount(0);
    expect(await page.content()).not.toContain(TOKEN);
    // Fechada: nenhuma mutation nem query do QueryClient contém o token.
    await expect.poll(() => tokenNoCache(page, TOKEN)).toBe(false);
  });

  await test.step("Desligar: confirmação, Voltar não chama, Desligar chama e a lista relê", async () => {
    const ativo = itens(page).filter({ hasText: "Ativo" }).first();
    await ativo.getByRole("button", { name: "Desligar" }).click();
    const confirma = page.getByRole("alertdialog", { name: "Desligar o link?" });
    await expect(confirma).toContainText("Quem tiver o link deixa de ver os resultados.");
    await confirma.getByRole("button", { name: "Voltar" }).click();
    expect(s.desligados).toEqual([]);
    await itens(page)
      .filter({ hasText: "Ativo" })
      .first()
      .getByRole("button", { name: "Desligar" })
      .click();
    await page
      .getByRole("alertdialog", { name: "Desligar o link?" })
      .getByRole("button", { name: "Desligar" })
      .click();
    await expect(page.getByRole("alertdialog")).toHaveCount(0);
    expect(s.desligados).toEqual([{ p_link_id: "00000000-0000-4000-8000-0000000000d9" }]);
    await expect(janela(page).getByRole("button", { name: "Desligar" })).toHaveCount(1);
    await expect(itens(page).filter({ hasText: "Desligado" })).toHaveCount(2);
  });

  await test.step("390 px", async () => {
    await em390px(page);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "link-3-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(bloqueados).toEqual([]);
});

test("link de resultados: 22023, 42501 e P0002 no gerar; lista com erro e Tentar de novo; vazio", async ({
  page,
}, testInfo) => {
  test.setTimeout(150_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await linkSimulado(page);
  s.lista = [];
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  await page.getByRole("button", { name: "Link de resultados" }).click({ timeout: 30_000 });

  await test.step("vazio: o próximo passo", async () => {
    await expect(
      janela(page).getByText("Nenhum link gerado ainda. Escolha a validade e toque em Gerar."),
    ).toBeVisible();
  });

  for (const [resposta, esperado] of [
    [
      erroPg(400, "22023", "O link de resultados sai quando a campanha termina."),
      "O link de resultados sai quando a campanha termina.",
    ],
    [
      erroPg(403, "42501", "Só admin e editor podem gerar o link de resultados."),
      "Você não tem permissão para isso.",
    ],
    [erroPg(404, "P0002", "Campanha não encontrada."), "Não encontrado."],
  ] as const) {
    await test.step(`gerar: ${esperado}`, async () => {
      s.criar = (route) => route.fulfill(resposta);
      await janela(page).getByRole("button", { name: "Gerar" }).click();
      await expect(janela(page).getByRole("alert")).toHaveText(esperado);
      await expect(janela(page).getByLabel("Endereço do link")).toHaveCount(0);
    });
  }
  await claroEEscuro(page, foto, "link-4-erro-gerar");

  await test.step("lista com erro: a janela fica de pé e Tentar de novo relê", async () => {
    await page.keyboard.press("Escape");
    s.listar = (route) => route.fulfill(erroPg(500, "XX000", "falhou"));
    await page.getByRole("button", { name: "Link de resultados" }).click();
    await expect(janela(page).getByRole("button", { name: "Tentar de novo" })).toBeVisible();
    await expect(janela(page).getByRole("button", { name: "Gerar" })).toBeVisible();
    s.listar = null;
    s.lista = [linha("00000000-0000-4000-8000-0000000000d1", "ativo")];
    await janela(page).getByRole("button", { name: "Tentar de novo" }).click();
    await expect(itens(page)).toHaveCount(1);
  });
  expect(bloqueados).toEqual([]);
});

test("link de resultados: viewer vê a lista sem gerar nem desligar; campanha que não terminou não tem link", async ({
  page,
}) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);

  await test.step("admin, campanha rodando: sem o botão", async () => {
    const s = await linkSimulado(page, "running");
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(page.getByText("Rodando", { exact: true }).first()).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByRole("button", { name: "Link de resultados" })).toHaveCount(0);
    expect(s.leiturasLista).toBe(0);
  });

  await test.step("viewer, campanha concluída: a lista sem o botão e sem Desligar", async () => {
    await page.unrouteAll({ behavior: "ignoreErrors" });
    await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
      const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
      await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
    });
    const s = await linkSimulado(page, "done");
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(page.getByRole("heading", { name: "Lançamento de outubro" })).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByRole("button", { name: "Link de resultados" })).toHaveCount(0);
    const lista = page.getByRole("list", { name: "Links desta campanha" });
    await expect(page.getByRole("heading", { name: "Links de resultados" })).toBeVisible();
    await expect(lista.getByRole("listitem")).toHaveCount(3, { timeout: 30_000 });
    await expect(lista.getByText("Ativo", { exact: true })).toBeVisible();
    await expect(page.getByRole("button", { name: "Desligar" })).toHaveCount(0);
    expect(s.leiturasLista).toBeGreaterThan(0);
  });
  expect(bloqueados).toEqual([]);
});

// Página pública (B22d e B22e; Manywolf docs/lovable-prompts/whatsapp-6.md): o link da campanha responde o painel,
// resultado.tipo "relatorio" só com a campanha (grupos [] e total null). A resposta traz também o que a página NÃO pode
// mostrar (mensagens, vendas, pessoa e uma chave nova): a leitura por lista branca deixa tudo isso de fora. As fotos:
// uma https que carrega, uma https quebrada (404) e uma http (recusada sem pedido).
const PNG_1PX = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==",
  "base64",
);
const FOTO_OK = "https://fotos.exemplo.com.br/gp-ok.png?token=assinado";
const FOTO_QUEBRADA = "https://fotos.exemplo.com.br/gp-quebrada.png?token=assinado";
const FOTO_HTTP = "http://fotos.exemplo.com.br/gp-http.png";
const ENTRADAS = [40, 52, 61, 88, 35, 30, 20, 16];
const SAIDAS = [1, 2, 3, 4, 2, 3, 2, 1];
const BLOCO = {
  entradas: 342,
  saidas: 18,
  por_dia: ENTRADAS.map((e, i) => ({ dia: `2026-10-${21 + i}`, entradas: e, saidas: SAIDAS[i] })),
  tempo_medio_segundos: 3900,
  no_grupo_hoje: 410,
  enquetes: [
    {
      pergunta: "Qual horário é melhor para a aula?",
      votantes: 12,
      opcoes: [
        { opcao: "19h", votos: 4 },
        { opcao: "20h", votos: 9 },
        { opcao: "21h", votos: 2 },
      ],
    },
  ],
  cliques: {
    total: 165,
    links: [
      { link: "wolfgestao.com.br/mentoria", cliques: 37 },
      { link: "loja.com.br/oferta", cliques: 128 },
    ],
    nota: null,
  },
};
const comNome = (nome: string) => ({
  tipo: "relatorio",
  fuso: "America/Sao_Paulo",
  periodo: { de: "2026-10-21", ate: "2026-10-28" },
  vence_em: "2026-11-27T09:00",
  grupos: [],
  total: null,
  campanhas: [
    {
      nome,
      grupos: [
        { nome: "Mentoria Wolf Turma 7", foto: FOTO_OK },
        { nome: "Clientes VIP Black", foto: FOTO_QUEBRADA },
        { nome: "Turma [oculto]", foto: FOTO_HTTP },
      ],
      ...BLOCO,
      // Fora da lista branca: não aparecem.
      etapas: [
        {
          quando: "2026-10-21T09:00",
          tipo: "texto",
          texto: "Bom dia! A aula ao vivo começa às 20h.",
        },
      ],
      vendas: { por_moeda: [{ moeda: "BRL", compras: 3, receita: 1497 }] },
    },
  ],
  vendas: { por_moeda: [{ moeda: "BRL", compras: 3, receita: 1497 }] },
  participantes: [{ nome: "Maria Souza", telefone: "5511987654321" }],
  chave_nova: "Texto de uma chave que a página não conhece",
});
const RESULTADO = comNome("Lançamento de outubro");
const PROIBIDOS = [
  "Bom dia! A aula ao vivo começa às 20h.",
  "Maria Souza",
  "5511987654321",
  "1497",
  "BRL",
  "Vendas",
  "Texto de uma chave que a página não conhece",
];
const ERRO = "Não foi possível carregar os resultados. Tente de novo.";

// Cabeçalho do painel (pedido da dona, 14/11): o título "Resultados", a campanha como subtítulo e cada foto de grupo
// com o nome ao lado. A foto tem 56 px a partir de sm e 48 px no celular.
const cabecalho = (page: Page) =>
  page.getByRole("heading", { level: 1, name: "Resultados" }).locator("xpath=../..");
const larguraFoto = (item: Locator) =>
  item
    .locator("[aria-hidden]")
    .first()
    .evaluate((el) => el.getBoundingClientRect().width);

// Sessão vencida guardada no navegador: a página pública não pode ler nem renovar (nenhum pedido ao Auth).
async function sessaoVencida(page: Page) {
  await page.goto("/resultados");
  await page.evaluate(() =>
    localStorage.setItem(
      "sb-SEU_PROJECT_REF-auth-token",
      JSON.stringify({
        access_token: "vencido",
        refresh_token: "vencido",
        expires_at: 1,
        token_type: "bearer",
        user: { id: "00000000-0000-4000-8000-000000000001" },
      }),
    ),
  );
}

// Contagem pelos GETs que completaram (requestfinished). No dev, o StrictMode do React monta o efeito da página duas
// vezes (PaginaResultados.tsx:74-82): a desmontagem aborta o primeiro GET (net::ERR_ABORTED) e o segundo completa; no
// build de produção sai um só. A resposta pode ser uma função do pedido, para marcar cada uma.
type RespostaSimulada = { status: number; json: unknown };
const eGetResultados = (r: Request) => r.method() === "GET" && r.url().includes("/mw-results-link");

async function edgeSimulada(page: Page) {
  const s = {
    pedidos: [] as { url: string; metodo: string; auth: string | null }[],
    completos: [] as { req: Request; url: string; auth: string | null }[],
    cancelados: [] as Request[],
    resposta: { status: 200, json: { resultado: RESULTADO } } as
      RespostaSimulada | ((q: Request) => RespostaSimulada),
  };
  page.on("requestfinished", (r) => {
    if (eGetResultados(r)) {
      s.completos.push({ req: r, url: r.url(), auth: r.headers()["authorization"] ?? null });
    }
  });
  page.on("requestfailed", (r) => {
    if (eGetResultados(r)) s.cancelados.push(r);
  });
  await page.route(/\/functions\/v1\/mw-results-link/, async (route) => {
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fulfill({ status: 204 });
    s.pedidos.push({
      url: req.url(),
      metodo: req.method(),
      auth: await req.headerValue("authorization"),
    });
    return route.fulfill(typeof s.resposta === "function" ? s.resposta(req) : s.resposta);
  });
  return s;
}

test("página pública: resultado completo, sem vendas nem dado pessoal, token só no cabeçalho; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const todos: string[] = [];
  page.on("request", (r) => todos.push(r.url()));
  const outros: string[] = [];
  await page.context().route(/supabase\.co\//, (route) => {
    const u = new URL(route.request().url());
    if (u.pathname.startsWith("/functions/v1/mw-results-link")) return route.fallback();
    outros.push(`${route.request().method()} ${u.pathname}`);
    return route.abort("blockedbyclient");
  });
  const fotos: string[] = [];
  await page.route(/fotos\.exemplo\.com\.br/, (route) => {
    fotos.push(route.request().url());
    return route.request().url().includes("gp-ok")
      ? route.fulfill({ contentType: "image/png", body: PNG_1PX })
      : route.fulfill({ status: 404, body: "" });
  });
  const s = await edgeSimulada(page);
  await sessaoVencida(page);
  await expect(page.getByText(NAO_ENCONTRADO)).toBeVisible({ timeout: 30_000 });
  const antes = s.completos.length;
  await page.goto(`/resultados#${TOKEN}`);

  await test.step("o painel: título, fotos dos grupos, 4 cartões, gráfico, enquete, cliques e rodapé", async () => {
    await expect(page.getByRole("heading", { level: 1, name: "Resultados" })).toBeVisible({
      timeout: 30_000,
    });
    // O nome da campanha é o subtítulo, acima do período.
    const campanha = cabecalho(page).getByText("Lançamento de outubro", { exact: true });
    await expect(campanha).toBeVisible();
    const periodo = cabecalho(page).getByText("De 21/10/2026 a 28/10/2026");
    await expect(periodo).toBeVisible();
    expect((await campanha.boundingBox())!.y).toBeLessThan((await periodo.boundingBox())!.y);
    expect(await campanha.evaluate((el) => getComputedStyle(el).fontSize)).toBe("20px");
    const main = page.getByRole("main");
    await expect(main).toContainText("Entraram342");
    await expect(main).toContainText("Saíram18");
    await expect(main).toContainText("No grupo hoje410");
    await expect(main).toContainText("Tempo médio1 h 5 min");
    await expect(
      page.getByRole("img", {
        name: "Entradas e saídas por dia, de 21/10 a 28/10: 342 entradas e 18 saídas. Pico de entradas em 24/10, com 88 entradas.",
      }),
    ).toBeVisible();
    const votos = page.getByRole("list", { name: "Votos: Qual horário é melhor para a aula?" });
    await expect(votos.getByRole("listitem")).toHaveText([
      /19h\s*4 votos\s*33%/,
      /20h\s*9 votos\s*75%/,
      /21h\s*2 votos\s*17%/,
    ]);
    await expect(page.getByText("12 pessoas votaram")).toBeVisible();
    const cliques = page.getByRole("region", { name: "Cliques nos links" });
    await expect(cliques).toContainText("165 cliques");
    // Do mais clicado para o menos.
    await expect(
      cliques.getByRole("list", { name: "Cliques por link" }).getByRole("listitem"),
    ).toHaveText([/loja\.com\.br\/oferta\s*128/, /wolfgestao\.com\.br\/mentoria\s*37/]);
    await expect(page.getByText("Relatório gerado pelo WolFlow")).toBeVisible();
    await expect(page.getByText("Vale até 27/11/2026 09:00")).toBeVisible();
    await expect(page.getByRole("img", { name: "WolFlow" }).first()).toBeVisible();
    // Sem lista de mensagens.
    await expect(page.getByRole("list", { name: "Mensagens da campanha" })).toHaveCount(0);
  });

  await test.step("fotos: https carrega sem referrer; quebrada e http viram a inicial; nome como veio", async () => {
    const grupos = page.getByRole("list", { name: "Grupos" });
    const grupo = (nome: string) => grupos.getByRole("listitem").filter({ hasText: nome });
    // O nome de cada grupo visível ao lado da foto, numa linha, com o nome completo no title.
    for (const nome of ["Mentoria Wolf Turma 7", "Clientes VIP Black", "Turma [oculto]"]) {
      await expect(grupo(nome).getByText(nome, { exact: true })).toBeVisible();
      await expect(grupo(nome)).toHaveAttribute("title", nome);
      expect(await larguraFoto(grupo(nome))).toBe(56);
    }
    await cabecalho(page).screenshot({ path: foto("cabecalho-campanha-desktop") });
    const ok = grupo("Mentoria Wolf Turma 7").locator("img");
    await expect(ok).toHaveCount(1);
    await expect(ok).toHaveAttribute("referrerpolicy", "no-referrer");
    await expect
      .poll(() => ok.evaluate((i: HTMLImageElement) => i.complete && i.naturalWidth > 0))
      .toBe(true);
    await expect(grupo("Clientes VIP Black").locator("img")).toHaveCount(0);
    await expect(grupo("Clientes VIP Black").locator("[aria-hidden]").first()).toHaveText("C");
    await expect(grupo("Turma [oculto]").locator("img")).toHaveCount(0);
    await expect(grupo("Turma [oculto]").locator("[aria-hidden]").first()).toHaveText("T");
    expect(fotos.some((u) => u.includes("gp-quebrada"))).toBe(true);
    expect(fotos.some((u) => u.includes("gp-http"))).toBe(false);
  });

  await test.step("sem mensagens, vendas, pessoa nem chave fora da lista", async () => {
    const texto = await page.locator("body").innerText();
    for (const p of PROIBIDOS) expect(texto, `não mostra "${p}"`).not.toContain(p);
  });

  await test.step("o token só no cabeçalho do GET; nada no Auth nem em outra chamada; noindex", async () => {
    // Só os GETs que completaram: o cancelado na montagem do dev não conta (e não pinta a tela; ver o caso abaixo).
    const meus = s.completos.slice(antes);
    expect(meus).toHaveLength(1);
    expect(meus[0]!.req.method()).toBe("GET");
    expect(meus[0]!.auth).toBe(`Bearer ${TOKEN}`);
    expect(meus[0]!.url).not.toContain(TOKEN);
    expect(todos.filter((u) => u.includes(TOKEN))).toEqual([]);
    expect(outros).toEqual([]);
    await expect(page.locator('meta[name="robots"]')).toHaveAttribute("content", /noindex/);
    await expect(page.locator('meta[name="referrer"]')).toHaveAttribute("content", "no-referrer");
    const guardado = await page.evaluate(() => JSON.stringify({ ...localStorage }));
    expect(guardado).not.toContain(TOKEN);
  });

  await claroEEscuro(page, foto, "publica-1-resultado", true);

  await test.step("sempre clara, mesmo com o sistema escuro", async () => {
    const fundo = () =>
      page.evaluate(
        () => getComputedStyle(document.querySelector("main")!.parentElement!).backgroundColor,
      );
    await page.emulateMedia({ colorScheme: "light" });
    const claro = await fundo();
    await page.emulateMedia({ colorScheme: "dark" });
    await page.waitForFunction(() => matchMedia("(prefers-color-scheme: dark)").matches);
    expect(await fundo()).toBe(claro);
    await page.emulateMedia({ colorScheme: "light" });
  });

  await test.step("390 px", async () => {
    await em390px(page);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    const item = page
      .getByRole("list", { name: "Grupos" })
      .getByRole("listitem")
      .filter({ hasText: "Mentoria Wolf Turma 7" });
    expect(await larguraFoto(item)).toBe(48);
    expect(
      await cabecalho(page)
        .getByText("Lançamento de outubro", { exact: true })
        .evaluate((el) => getComputedStyle(el).fontSize),
    ).toBe("18px");
    await cabecalho(page).screenshot({ path: foto("cabecalho-campanha-390") });
    await claroEEscuro(page, foto, "publica-2-390", true);
  });
});

test("página pública: sem token, 404, 429, 503 com Tentar de novo e vazio", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const s = await edgeSimulada(page);

  await test.step("sem token: a frase e nenhum pedido", async () => {
    await page.goto("/resultados");
    await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    // Sem token a página mostra a frase no mesmo passo em que pediria a leitura (PaginaResultados, carregar): com a
    // frase na tela, nenhum pedido sai depois.
    expect(s.pedidos).toEqual([]);
    await expect(page.getByRole("button", { name: "Tentar de novo" })).toHaveCount(0);
  });

  await test.step("404: a mesma frase", async () => {
    s.resposta = { status: 404, json: { erro: "Não encontrado." } };
    await page.goto(`/resultados#${TOKEN}`);
    await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    await claroEEscuro(page, foto, "publica-3-404", true);
  });

  await test.step("429", async () => {
    s.resposta = { status: 429, json: { erro: "limite" } };
    await page.reload();
    await expect(page.getByRole("alert")).toHaveText(
      "Muitos acessos agora. Tente de novo em 1 minuto.",
      { timeout: 30_000 },
    );
  });

  await test.step("503 e Tentar de novo", async () => {
    s.resposta = {
      status: 503,
      json: { erro: "Não foi possível carregar os resultados. Tente de novo." },
    };
    await page.reload();
    await expect(page.getByRole("alert")).toHaveText(
      "Não foi possível carregar os resultados. Tente de novo.",
      { timeout: 30_000 },
    );
    s.resposta = { status: 200, json: { resultado: RESULTADO } };
    await page.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(page.getByText("Lançamento de outubro", { exact: true })).toBeVisible();
  });

  await test.step("vazio: sem campanha nem grupo", async () => {
    s.resposta = { status: 200, json: { resultado: { ...RESULTADO, campanhas: [] } } };
    await page.reload();
    await expect(page.getByText("Nada para mostrar neste link ainda.")).toBeVisible({
      timeout: 30_000,
    });
    await claroEEscuro(page, foto, "publica-4-vazio", true);
  });

  await test.step("chave obrigatória ausente (por_dia): o erro, nunca o vazio", async () => {
    const { por_dia: _semPorDia, ...semSerie } = RESULTADO.campanhas[0]!;
    s.resposta = {
      status: 200,
      json: { resultado: { ...RESULTADO, campanhas: [semSerie] } },
    };
    await page.reload();
    await expect(page.getByRole("alert")).toHaveText(ERRO, { timeout: 30_000 });
    await expect(page.getByText("Nada para mostrar neste link ainda.")).toHaveCount(0);
    await expect(page.getByText("Lançamento de outubro")).toHaveCount(0);
  });

  await test.step("formato antigo da B22 (sem tipo): o erro", async () => {
    s.resposta = {
      status: 200,
      json: {
        resultado: {
          campanha: { nome: "Campanha antiga" },
          etapas: [],
          cliques: [],
          grupos_movimento: null,
        },
      },
    };
    await page.reload();
    await expect(page.getByRole("alert")).toHaveText(ERRO, { timeout: 30_000 });
    await expect(page.getByText("Campanha antiga")).toHaveCount(0);
  });
});

// Corrida entre tokens: o link A demora, outro link (B) é colado na mesma aba e responde rápido. A leitura de A é
// cancelada e, mesmo que a resposta dela chegue depois, a tela mostra B.
test("página pública: token A lento, troca para B rápido, a tela fica com B", async ({ page }) => {
  test.setTimeout(90_000);
  const A = "tok_b22_lento_a1b2c3";
  const B = "tok_b22_rapido_d4e5f6";
  const pedidos: string[] = [];
  let aTerminou = false;
  await page.route(/\/functions\/v1\/mw-results-link/, async (route) => {
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fulfill({ status: 204 });
    const auth = (await req.headerValue("authorization")) ?? "";
    pedidos.push(auth);
    const nome = auth === `Bearer ${A}` ? "Campanha do link A" : "Campanha do link B";
    if (auth === `Bearer ${A}`) await new Promise((r) => setTimeout(r, 4_000));
    aTerminou ||= auth === `Bearer ${A}`;
    // A leitura cancelada no navegador faz o fulfill falhar: não importa para o teste.
    await route
      .fulfill({
        json: {
          resultado: comNome(nome),
        },
      })
      .catch(() => null);
  });
  // Os pedidos de A no navegador: quantos saíram e quantos terminaram (com resposta ou cancelados).
  const deA = { saiu: 0, acabou: 0 };
  const ehA = (r: Request) =>
    r.url().includes("/functions/v1/mw-results-link") &&
    r.method() === "GET" &&
    r.headers()["authorization"] === `Bearer ${A}`;
  page.on("request", (r) => {
    if (ehA(r)) deA.saiu += 1;
  });
  for (const ev of ["requestfinished", "requestfailed"] as const) {
    page.on(ev, (r) => {
      if (ehA(r)) deA.acabou += 1;
    });
  }
  await page.goto(`/resultados#${A}`);
  await expect(page.getByRole("status", { name: "Carregando os resultados" })).toBeVisible({
    timeout: 30_000,
  });
  // O pedido de A já chegou ao servidor (simulado) e está esperando: só então o link muda.
  // (Em desenvolvimento o StrictMode monta a página duas vezes: pode sair mais de um pedido de A.)
  await expect
    .poll(() => pedidos.filter((p) => p === `Bearer ${A}`).length, { timeout: 15_000 })
    .toBeGreaterThan(0);
  await page.evaluate((b) => {
    window.location.hash = b;
  }, B);
  await expect(page.getByText("Campanha do link B", { exact: true })).toBeVisible({
    timeout: 30_000,
  });
  // A resposta de A chega depois (ou é cancelada): a tela continua com B.
  await expect.poll(() => aTerminou, { timeout: 15_000 }).toBe(true);
  // Todo pedido de A terminou no navegador e um quadro foi pintado depois: se a resposta de A fosse pintar, já teria.
  await expect.poll(() => deA.saiu > 0 && deA.acabou === deA.saiu, { timeout: 15_000 }).toBe(true);
  await quieta(page);
  await expect(page.getByText("Campanha do link B", { exact: true })).toBeVisible();
  await expect(page.getByText("Campanha do link A")).toHaveCount(0);
  expect(pedidos.at(-1)).toBe(`Bearer ${B}`);
  expect(pedidos.every((p) => p === `Bearer ${A}` || p === `Bearer ${B}`)).toBe(true);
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
  const s = await edgeSimulada(page);
  s.resposta = (req: Request) => ({
    status: 200,
    json: {
      resultado: comNome(nome(numero.get(req))),
    },
  });
  await page.goto(`/resultados#${TOKEN}`);
  await expect.poll(() => s.completos.length, { timeout: 30_000 }).toBe(1);
  const vivo = numero.get(s.completos[0]!.req);
  await expect(page.getByText(nome(vivo), { exact: true })).toBeVisible();
  for (const r of s.cancelados) {
    await expect(page.getByText(nome(numero.get(r)))).toHaveCount(0);
  }
  expect(numero.size).toBe(s.completos.length + s.cancelados.length);
  console.log(
    `${numero.size} GET(s): 1 completo (o ${vivo}º), ${s.cancelados.length} cancelado(s)`,
  );
});

// B32 (Manywolf docs/lovable-prompts/email-9.md, PASSO 4): o link da campanha de e-mail responde resultado.tipo
// "email". A resposta traz também o que a página NÃO pode mostrar (assunto, HTML, contato e uma chave nova): a leitura
// por lista branca deixa tudo isso de fora. Os formatos de grupo continuam (os casos acima). Simulado; sem espera fixa.
const RESULTADO_EMAIL = {
  tipo: "email",
  fuso: "America/Sao_Paulo",
  campanha: {
    nome: "Black de novembro [oculto]",
    enviada_em: "2026-11-10T09:30",
    assunto: "Só hoje: 40% na mentoria",
  },
  enviados: 1240,
  entregues: 1198,
  taxa_entrega: 96.6,
  abertos: 640,
  taxa_abertura: 53.4,
  cliques: 212,
  taxa_clique: 17.7,
  descadastros: 4,
  devolucoes: 9,
  spam: 2,
  links: [
    { link: "wolfgestao.com.br/mentoria", cliques: 37 },
    {
      link: "loja.exemplo.com.br/oferta/black-de-novembro/turma-de-dezembro-com-bonus",
      cliques: 128,
    },
  ],
  vence_em: "2026-12-10T09:30",
  // Fora da lista branca: não aparecem.
  assunto: "Só hoje: 40% na mentoria",
  html: "<p>Oi, Maria</p>",
  contatos: [{ nome: "Maria Souza", email: "maria.souza@exemplo.com.br" }],
  chave_nova: "Texto de uma chave que a página não conhece",
};
const PROIBIDOS_EMAIL = [
  "Só hoje: 40% na mentoria",
  "Oi, Maria",
  "Maria Souza",
  "maria.souza@exemplo.com.br",
  "Texto de uma chave que a página não conhece",
];
const ROTULOS_EMAIL = [
  "Enviados",
  "Entregues",
  "Abertos",
  "Cliques",
  "Descadastros",
  "Devoluções",
  "Marcados como spam",
];
const colunas = (page: Page) =>
  page
    .getByLabel("Números da campanha")
    .evaluate((el) => getComputedStyle(el).gridTemplateColumns.split(" ").length);

test("página pública B32: campanha de e-mail, 7 cartões com as taxas, cliques por link, lista branca, sempre clara e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const outros: string[] = [];
  await page.context().route(/supabase\.co\//, (route) => {
    const u = new URL(route.request().url());
    if (u.pathname.startsWith("/functions/v1/mw-results-link")) return route.fallback();
    outros.push(`${route.request().method()} ${u.pathname}`);
    return route.abort("blockedbyclient");
  });
  const s = await edgeSimulada(page);
  s.resposta = { status: 200, json: { resultado: RESULTADO_EMAIL } };
  await sessaoVencida(page);
  await expect(page.getByText(NAO_ENCONTRADO)).toBeVisible({ timeout: 30_000 });
  const antes = s.completos.length;
  await page.goto(`/resultados#${TOKEN}`);
  const numeros = page.getByLabel("Números da campanha");

  await test.step("título, campanha como veio, Enviada em, 7 cartões com as taxas, cliques e rodapé", async () => {
    await expect(page.getByRole("heading", { level: 1, name: "Resultados" })).toBeVisible({
      timeout: 30_000,
    });
    const nome = cabecalho(page).getByText("Black de novembro [oculto]", { exact: true });
    await expect(nome).toBeVisible();
    expect(await nome.evaluate((el) => getComputedStyle(el).fontSize)).toBe("20px");
    await expect(cabecalho(page)).toContainText("Enviada em 10/11/2026 09:30");
    await expect(numeros.locator("dt")).toHaveText(ROTULOS_EMAIL);
    for (const t of [
      "Enviados1.240",
      "Entregues1.198taxa de entrega 96,6%",
      "Abertos640taxa de abertura 53,4%",
      "Cliques212taxa de clique 17,7%",
      "Descadastros4",
      "Devoluções9",
      "Marcados como spam2",
    ]) {
      await expect(numeros).toContainText(t);
    }
    expect(await colunas(page)).toBe(4);
    const cliques = page.getByRole("region", { name: "Cliques por link" });
    await expect(cliques.getByRole("listitem")).toHaveText([
      /loja\.exemplo\.com\.br\/oferta\/black-de-novembro\/turma-de-dezembro-com-bonus\s*128/,
      /wolfgestao\.com\.br\/mentoria\s*37/,
    ]);
    await expect(page.getByText("Relatório gerado pelo WolFlow")).toBeVisible();
    await expect(page.getByText("Link válido até 10/12/2026 09:30")).toBeVisible();
  });

  await test.step("o i da taxa: a definição no toque e no foco", async () => {
    await page.getByRole("button", { name: "O que é a taxa de clique" }).click();
    await expect(page.getByRole("tooltip")).toHaveText(
      "Contatos que clicaram divididos pelos entregues.",
    );
    await page.keyboard.press("Escape");
    await expect(page.getByRole("tooltip")).toHaveCount(0);
    await page.getByRole("button", { name: "O que é a taxa de entrega" }).focus();
    await expect(page.getByRole("tooltip")).toHaveText("Entregues divididos pelos enviados.");
    await page.keyboard.press("Escape");
  });

  await test.step("lista branca: sem assunto, HTML, contato nem chave nova", async () => {
    const texto = await page.locator("body").innerText();
    for (const p of PROIBIDOS_EMAIL) expect(texto, `não mostra "${p}"`).not.toContain(p);
  });

  await test.step("o token só no cabeçalho do GET; nada no Auth nem em outra chamada", async () => {
    const meus = s.completos.slice(antes);
    expect(meus).toHaveLength(1);
    expect(meus[0]!.auth).toBe(`Bearer ${TOKEN}`);
    expect(meus[0]!.url).not.toContain(TOKEN);
    expect(outros).toEqual([]);
  });

  await claroEEscuro(page, foto, "publica-b32-email", true);

  await test.step("sempre clara, mesmo com o sistema escuro", async () => {
    const fundo = () =>
      page.evaluate(
        () => getComputedStyle(document.querySelector("main")!.parentElement!).backgroundColor,
      );
    await page.emulateMedia({ colorScheme: "light" });
    const claro = await fundo();
    await page.emulateMedia({ colorScheme: "dark" });
    await page.waitForFunction(() => matchMedia("(prefers-color-scheme: dark)").matches);
    expect(await fundo()).toBe(claro);
    await page.emulateMedia({ colorScheme: "light" });
  });

  await test.step("390 px: 2 cartões por linha, sem rolagem lateral", async () => {
    await em390px(page);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    expect(await colunas(page)).toBe(2);
    expect(
      await cabecalho(page)
        .getByText("Black de novembro [oculto]", { exact: true })
        .evaluate((el) => getComputedStyle(el).fontSize),
    ).toBe("18px");
    await claroEEscuro(page, foto, "publica-b32-390", true);
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("número ausente vira 0, taxa ausente vira sem dados; sem cliques", async () => {
    s.resposta = {
      status: 200,
      json: {
        resultado: {
          tipo: "email",
          campanha: { nome: "Campanha nova" },
          links: [],
          vence_em: "2026-12-10T09:30",
        },
      },
    };
    await page.reload();
    await expect(cabecalho(page).getByText("Campanha nova", { exact: true })).toBeVisible({
      timeout: 30_000,
    });
    for (const t of [
      "Enviados0",
      "taxa de entrega sem dados",
      "taxa de abertura sem dados",
      "taxa de clique sem dados",
    ]) {
      await expect(numeros).toContainText(t);
    }
    await expect(page.getByText("Nenhum clique ainda.")).toBeVisible();
    await expect(page.getByText(/^Enviada em/)).toHaveCount(0);
  });

  await test.step("estrutura que falta (links): o erro, nunca o painel", async () => {
    const { links: _semLinks, ...semLinks } = RESULTADO_EMAIL;
    s.resposta = { status: 200, json: { resultado: semLinks } };
    await page.reload();
    await expect(page.getByRole("alert")).toHaveText(ERRO, { timeout: 30_000 });
    await expect(numeros).toHaveCount(0);
  });

  await test.step("404, 429 e 503: os textos de hoje", async () => {
    for (const [status, texto] of [
      [404, NAO_ENCONTRADO],
      [429, "Muitos acessos agora. Tente de novo em 1 minuto."],
      [503, ERRO],
    ] as const) {
      s.resposta = { status, json: { erro: "x" } };
      await page.reload();
      await expect(page.getByRole("alert")).toHaveText(texto, { timeout: 30_000 });
    }
  });
});

// B39 (Manywolf docs/recados-front.md:929-933): /r/<loja>/<nome>-<código> abre a mesma página, com
// "Authorization: Bearer <loja>/<nome>-<código>" no lugar do token do fragmento; as respostas, os textos e a lista branca
// são os mesmos. A /resultados#<token> continua. Simulado; loja, nome e código fictícios.
const CAMINHO_R = "lojadeteste/lancamento-de-outubro-Ab3dE5gH7k9Z";

test("B39 /r/<loja>/<nome>-<código>: o painel com a credencial do caminho no cabeçalho, lista branca, erros, nada guardado, claro com o sistema escuro e 390 px; /resultados# intacta", async ({
  page,
}, testInfo) => {
  test.setTimeout(150_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.emulateMedia({ colorScheme: "dark" });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const console_: string[] = [];
  page.on("console", (m) => console_.push(m.text()));
  const outros: string[] = [];
  await page.context().route(/supabase\.co\//, (route) => {
    const u = new URL(route.request().url());
    if (u.pathname.startsWith("/functions/v1/mw-results-link")) return route.fallback();
    outros.push(`${route.request().method()} ${u.pathname}`);
    return route.abort("blockedbyclient");
  });
  await page.route(/fotos\.exemplo\.com\.br/, (route) =>
    route.fulfill({ contentType: "image/png", body: PNG_1PX }),
  );
  const s = await edgeSimulada(page);

  await test.step("o painel: a credencial do caminho só no cabeçalho, nada fora da lista branca", async () => {
    await page.goto(`/r/${CAMINHO_R}`);
    await expect(page.getByRole("heading", { level: 1, name: "Resultados" })).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByText("Lançamento de outubro").first()).toBeVisible();
    expect(s.completos.length).toBeGreaterThanOrEqual(1);
    for (const c of s.completos) {
      expect(c.auth).toBe(`Bearer ${CAMINHO_R}`);
      expect(new URL(c.url).search).toBe("");
      expect(c.url).not.toContain("Ab3dE5gH7k9Z");
    }
    const texto = await page.locator("body").innerText();
    for (const proibido of PROIBIDOS) expect(texto).not.toContain(proibido);
    expect(texto).not.toContain("lojadeteste");
    expect(texto).not.toContain("Ab3dE5gH7k9Z");
    expect(outros).toEqual([]);
  });

  await test.step("sempre clara com o sistema escuro; 390 px sem rolagem lateral", async () => {
    const main = page.getByRole("main");
    expect(await main.evaluate((el) => getComputedStyle(el.parentElement!).colorScheme)).toBe(
      "light",
    );
    expect(await main.evaluate((el) => getComputedStyle(el.parentElement!).backgroundColor)).toBe(
      "rgb(246, 242, 254)",
    );
    await page.screenshot({ path: foto("r-painel"), fullPage: true });
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await page.screenshot({ path: foto("r-painel-390"), fullPage: true });
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("404, 429 e 503 com os textos da /resultados", async () => {
    s.resposta = { status: 404, json: {} };
    await page.goto(`/r/${CAMINHO_R}`);
    await expect(page.getByRole("alert")).toHaveText(NAO_ENCONTRADO, { timeout: 30_000 });
    s.resposta = { status: 429, json: {} };
    await page.goto(`/r/${CAMINHO_R}`);
    await expect(page.getByRole("alert")).toHaveText(
      "Muitos acessos agora. Tente de novo em 1 minuto.",
      { timeout: 30_000 },
    );
    s.resposta = { status: 503, json: {} };
    await page.goto(`/r/${CAMINHO_R}`);
    await expect(page.getByRole("alert")).toHaveText(ERRO, { timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Tentar de novo" })).toBeVisible();
    await page.screenshot({ path: foto("r-503") });
  });

  await test.step("nada do endereço no armazenamento nem no console", async () => {
    const guardado = await page.evaluate(() =>
      JSON.stringify({ ...localStorage, ...sessionStorage }),
    );
    for (const t of ["lojadeteste", "Ab3dE5gH7k9Z", "lancamento-de-outubro"]) {
      expect(guardado).not.toContain(t);
      expect(console_.filter((c) => c.includes(t))).toEqual([]);
    }
  });

  await test.step("a /resultados#<token> continua com o token do fragmento", async () => {
    s.resposta = { status: 200, json: { resultado: RESULTADO } };
    const antes = s.completos.length;
    await page.goto(`/resultados#${TOKEN}`);
    await expect(page.getByRole("heading", { level: 1, name: "Resultados" })).toBeVisible({
      timeout: 30_000,
    });
    await expect.poll(() => s.completos.length).toBeGreaterThan(antes);
    expect(s.completos.at(-1)!.auth).toBe(`Bearer ${TOKEN}`);
  });
});

// B42 (Manywolf docs/recados-front.md:1041-1061): /r/<loja>/<nome>#<código>. O código vem do #, sai da barra de endereço
// e vai só no corpo do POST na mw-results-link (com apikey, sem Authorization); as respostas e os textos são os do GET.
// O formato antigo /r/<loja>/<nome>-<código> continua no GET. Simulado; loja, nome e código fictícios.
const LOJA_R = "lojadeteste";
const NOME_R = "lancamento-de-outubro";
const CODIGO_R = "Qw7eR9tY1uI3";

test("B42 /r/<loja>/<nome>#<código>: POST com o código no corpo, o # some da barra, nada guardado, erros, Tentar de novo, sem código, clara com o sistema escuro e 390 px; o formato com - segue no GET", async ({
  page,
}, testInfo) => {
  test.setTimeout(150_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  // O sistema escuro: a página continua clara (como a /resultados).
  await page.emulateMedia({ colorScheme: "dark" });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const console_: string[] = [];
  page.on("console", (m) => console_.push(m.text()));
  // Toda URL pedida (nenhuma pode levar o código, nem na query).
  const urls: string[] = [];
  page.on("request", (r) => urls.push(r.url()));
  const outros: string[] = [];
  await page.context().route(/supabase\.co\//, (route) => {
    const u = new URL(route.request().url());
    if (u.pathname.startsWith("/functions/v1/mw-results-link")) return route.fallback();
    outros.push(`${route.request().method()} ${u.pathname}`);
    return route.abort("blockedbyclient");
  });
  await page.route(/fotos\.exemplo\.com\.br/, (route) =>
    route.fulfill({ contentType: "image/png", body: PNG_1PX }),
  );
  const s = await edgeSimulada(page);
  const posts: { url: string; corpo: unknown; apikey: string | null; auth: string | null }[] = [];
  let resposta: RespostaSimulada = { status: 200, json: { resultado: RESULTADO } };
  await page.route(/\/functions\/v1\/mw-results-link/, async (route) => {
    const req = route.request();
    if (req.method() !== "POST") return route.fallback();
    posts.push({
      url: req.url(),
      corpo: req.postDataJSON(),
      apikey: await req.headerValue("apikey"),
      auth: await req.headerValue("authorization"),
    });
    return route.fulfill(resposta);
  });
  const abrir = () => page.goto(`/r/${LOJA_R}/${NOME_R}#${CODIGO_R}`);

  await test.step("o painel: POST com loja, nome e código no corpo; o # sai da barra", async () => {
    await abrir();
    await expect(page.getByRole("heading", { level: 1, name: "Resultados" })).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByText("Lançamento de outubro").first()).toBeVisible();
    expect(posts.length).toBeGreaterThanOrEqual(1);
    for (const p of posts) {
      expect(p.corpo).toEqual({ loja: LOJA_R, nome: NOME_R, codigo: CODIGO_R });
      expect(p.apikey).toBeTruthy();
      expect(p.auth).toBeNull();
      expect(p.url).not.toContain(CODIGO_R);
    }
    // Nenhum GET: o formato novo não usa o cabeçalho.
    expect(s.pedidos.filter((q) => q.metodo === "GET")).toEqual([]);
    await expect.poll(() => page.evaluate(() => window.location.hash)).toBe("");
    expect(page.url()).toBe(new URL(`/r/${LOJA_R}/${NOME_R}`, page.url()).href);
    const texto = await page.locator("body").innerText();
    for (const proibido of PROIBIDOS) expect(texto).not.toContain(proibido);
    expect(texto).not.toContain(CODIGO_R);
    expect(outros).toEqual([]);
    const main = page.getByRole("main");
    expect(await main.evaluate((el) => getComputedStyle(el.parentElement!).colorScheme)).toBe(
      "light",
    );
    await page.screenshot({ path: foto("r-b42-painel"), fullPage: true });
  });

  await test.step("404, 429 e 503 com os textos da /resultados; Tentar de novo usa o código guardado na página", async () => {
    for (const [status, texto] of [
      [404, NAO_ENCONTRADO],
      [429, "Muitos acessos agora. Tente de novo em 1 minuto."],
      [503, ERRO],
    ] as const) {
      resposta = { status, json: {} };
      await abrir();
      await expect(page.getByRole("alert")).toHaveText(texto, { timeout: 30_000 });
    }
    // O # já saiu da barra; o Tentar de novo manda o mesmo código, da memória da página.
    resposta = { status: 200, json: { resultado: RESULTADO } };
    const antes = posts.length;
    await page.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(page.getByRole("heading", { level: 1, name: "Resultados" })).toBeVisible({
      timeout: 30_000,
    });
    expect(posts.length).toBe(antes + 1);
    expect(posts.at(-1)!.corpo).toEqual({ loja: LOJA_R, nome: NOME_R, codigo: CODIGO_R });
  });

  await test.step("nada do código no armazenamento, no console, no histórico nem em URL pedida", async () => {
    const guardado = await page.evaluate(() =>
      JSON.stringify({ ...localStorage, ...sessionStorage, h: history.state }),
    );
    expect(guardado).not.toContain(CODIGO_R);
    expect(console_.filter((c) => c.includes(CODIGO_R))).toEqual([]);
    // A única URL com o código é a da navegação (o #, que não vai ao servidor); nenhum pedido o leva na query.
    expect(urls.filter((u) => u.includes(CODIGO_R) && !u.includes(`#${CODIGO_R}`))).toEqual([]);
  });

  await test.step("sem código (nem # nem -<código de 12>): Link incompleto, sem chamar o servidor", async () => {
    const antes = { posts: posts.length, pedidos: s.pedidos.length };
    for (const caminho of [`/r/${LOJA_R}/${NOME_R}`, `/r/${LOJA_R}/${NOME_R}-curto`]) {
      await page.goto(caminho);
      await expect(page.getByRole("alert")).toHaveText(
        "Link incompleto. Peça um link novo para quem te enviou.",
        { timeout: 30_000 },
      );
      await expect(page.getByRole("button", { name: "Tentar de novo" })).toHaveCount(0);
    }
    expect(posts.length).toBe(antes.posts);
    expect(s.pedidos.length).toBe(antes.pedidos);
    await page.screenshot({ path: foto("r-b42-incompleto") });
  });

  await test.step("390 px sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await page.screenshot({ path: foto("r-b42-painel-390"), fullPage: true });
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("o formato antigo /r/<loja>/<nome>-<código> segue no GET, sem POST", async () => {
    const antes = posts.length;
    s.resposta = { status: 200, json: { resultado: RESULTADO } };
    await page.goto(`/r/${CAMINHO_R}`);
    await expect(page.getByRole("heading", { level: 1, name: "Resultados" })).toBeVisible({
      timeout: 30_000,
    });
    await expect.poll(() => s.completos.length).toBeGreaterThan(0);
    expect(s.completos.at(-1)!.auth).toBe(`Bearer ${CAMINHO_R}`);
    expect(posts.length).toBe(antes);
  });
});
