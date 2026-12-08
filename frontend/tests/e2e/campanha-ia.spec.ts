import { expect, test, type Locator, type Page, type Route } from "@playwright/test";
import { gruposComBusca } from "./grupos-busca";

// Prova da B18 + B18b ("Sequência de mensagens" no "Criar com IA" da campanha de grupo) e da whatsapp-5 (o botão "Criar
// com IA" com as 2 escolhas e a prévia com as quebras de linha). Tudo simulado por page.route: o número, os grupos, a
// lista, request_ai_wa_campaign, a mw-flow-ai, a leitura de ai_flow_drafts e o relatório do editor. Nomes e números
// fictícios; nenhuma escrita chega ao banco. Claro, escuro e 390 px.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const CONTA = "00000000-0000-4000-8000-0000000000a1";
const CAMPANHA = "00000000-0000-4000-8000-0000000000c1";
const DRAFT = "00000000-0000-4000-8000-0000000000d1";
const FALHA = "A IA não conseguiu montar a campanha. Ajuste o briefing e tente de novo.";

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

async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string) {
  await page.screenshot({ path: foto(`${nome}-claro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await page.waitForTimeout(400);
  await page.screenshot({ path: foto(`${nome}-escuro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await page.waitForTimeout(400);
}

const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});
const conta = {
  id: CONTA,
  workspace_id: WOLF_GESTAO,
  provider: "evolution",
  phone: "5511912345678",
  profile_name: "Número de teste",
  status: "connected",
  status_reason: null,
  connected_at: "2026-10-20T12:00:00.000Z",
  private_send_risk_accepted_at: null,
  private_send_risk_accepted_by: null,
  private_send_risk_terms_version: null,
  created_at: "2026-10-20T12:00:00.000Z",
  updated_at: "2026-10-20T12:00:00.000Z",
};
const grupos = ["Turma de teste 1", "Turma de teste 2", "Turma de teste 3"].map((s, i) => ({
  id: `00000000-0000-4000-8000-00000000010${i}`,
  wa_account_id: CONTA,
  subject: s,
  size: 300 - i * 50,
  synced_at: "2026-10-20T12:00:00.000Z",
  created_at: new Date(Date.parse("2026-10-20T12:00:00.000Z") - i * 60_000).toISOString(),
}));

type Estado = {
  pedidos: Record<string, unknown>[];
  chutes: Record<string, unknown>[];
  leituras: number;
  pedido: (c: Record<string, unknown>) => { status?: number; json: unknown };
  // O draft que a leitura devolve, pela vez da leitura (1, 2, ...).
  draft: (vez: number) => Record<string, unknown>;
  // Status do draft da campanha (a faixa do editor) e as marcas da set_ai_flow_draft_status.
  statusDaCampanha: string;
  marcas: Record<string, unknown>[];
  marcar: (c: Record<string, unknown>) => { status?: number; json: unknown };
};

async function simular(page: Page) {
  const s: Estado = {
    pedidos: [],
    chutes: [],
    leituras: 0,
    statusDaCampanha: "done",
    marcas: [],
    marcar: () => ({ json: true }),
    pedido: () => ({ json: DRAFT }),
    draft: (vez) =>
      vez < 2
        ? {
            id: DRAFT,
            status: "running",
            error_message: null,
            page_status: null,
            wa_campaign_id: null,
          }
        : {
            id: DRAFT,
            status: "done",
            error_message: null,
            page_status: "nao_lida",
            wa_campaign_id: CAMPANHA,
          },
  };
  // B19c: o rascunho tem o seletor de grupo automático, que lê a wa_rotation_list (lista vazia aqui).
  await page.route(/\/rest\/v1\/rpc\/wa_rotation_list/, (route) =>
    route.fulfill({ json: { items: [] } }),
  );
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) => route.fulfill({ json: [conta] }));
  await page.route(/\/rest\/v1\/wa_groups\?/, (route) => route.fulfill({ json: grupos }));
  // B43: a escolha e a busca de grupos vêm da wa_groups_search (a mesma lista).
  await gruposComBusca(page, () => grupos);
  await page.route(/\/rest\/v1\/wa_group_campaigns\?/, (route) => route.fulfill({ json: [] }));
  await page.route(/\/rest\/v1\/wa_group_campaign_steps\?/, (route) => route.fulfill({ json: [] }));
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_report/, (route) =>
    route.fulfill({
      json: {
        id: CAMPANHA,
        workspace_id: WOLF_GESTAO,
        wa_account_id: CONTA,
        name: "Campanha de teste da IA",
        group_ids: grupos.slice(0, 2).map((g) => g.id),
        status: "draft",
        draft_revision: 1,
        created_by: null,
        created_at: "2026-11-10T12:00:00.000Z",
        updated_at: "2026-11-10T12:00:00.000Z",
        steps: [],
      },
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/request_ai_wa_campaign/, async (route) => {
    const c = corpo(route);
    s.pedidos.push(c);
    await new Promise((r) => setTimeout(r, 300));
    const r = s.pedido(c);
    return route.fulfill({ status: r.status ?? 200, json: r.json });
  });
  await page.route(/\/functions\/v1\/mw-flow-ai/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    s.chutes.push(corpo(route));
    return route.fulfill({ status: 202, json: { processado: false } });
  });
  await page.route(/\/rest\/v1\/ai_flow_drafts\?/, (route) => {
    const q = new URL(route.request().url()).searchParams;
    // A faixa do editor procura o draft done da campanha.
    if (q.get("wa_campaign_id")) {
      // A tela pede só o draft done: accepted e discarded não voltam.
      if (s.statusDaCampanha !== "done") return route.fulfill({ json: [] });
      return route.fulfill({
        json: [
          {
            id: DRAFT,
            status: "done",
            error_message: null,
            page_status: "nao_lida",
            wa_campaign_id: CAMPANHA,
          },
        ],
      });
    }
    s.leituras += 1;
    return route.fulfill({ json: [s.draft(s.leituras)] });
  });
  await page.route(/\/rest\/v1\/rpc\/set_ai_flow_draft_status/, (route) => {
    const c = corpo(route);
    s.marcas.push(c);
    const r = s.marcar(c);
    if ((r.status ?? 200) === 200) s.statusDaCampanha = String(c["p_status"]);
    return route.fulfill({ status: r.status ?? 200, json: r.json });
  });
  return s;
}

const janela = (page: Page) => page.getByRole("dialog", { name: "Gerar campanha com IA" });

async function abrirJanela(page: Page) {
  await page.goto("/groups/campaigns");
  await page.getByRole("button", { name: "Criar com IA" }).click();
  await page.getByRole("button", { name: "Sequência de mensagens" }).click();
  await expect(janela(page)).toBeVisible({ timeout: 30_000 });
  await expect(janela(page).getByLabel("Turma de teste 1")).toBeVisible({ timeout: 30_000 });
}

async function preencherValido(page: Page, inicio: string) {
  const j = janela(page);
  await j.getByLabel("Turma de teste 1").check();
  await j.getByLabel("Turma de teste 2").check();
  await j
    .getByLabel("Briefing")
    .fill("Live de lançamento do curso de teste, oferta para quem está no grupo.");
  await j.getByLabel("Link da página (opcional)").fill("https://loja.exemplo.com.br/oferta");
  await j.getByLabel("Mensagens", { exact: true }).fill("3");
  await j.getByLabel("Início", { exact: true }).fill(inicio);
  await j.getByLabel("Período em dias").fill("5");
  await j.getByRole("radio", { name: "Animado" }).click();
}

// "AAAA-MM-DD" do dia no fuso do workspace (o mesmo que a tela usa), com `dias` a mais.
async function diaNoFuso(page: Page, dias: number) {
  return page.evaluate((d) => {
    const fuso = "America/Recife";
    const hoje = new Intl.DateTimeFormat("en-CA", { timeZone: fuso }).format(new Date());
    const x = new Date(`${hoje}T00:00:00Z`);
    x.setUTCDate(x.getUTCDate() + d);
    return x.toISOString().slice(0, 10);
  }, dias);
}

test("B18: validação, clique duplo, progresso e pronto abre o editor com a faixa", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);

  await test.step("validação de cada campo antes de enviar", async () => {
    await abrirJanela(page);
    const j = janela(page);
    await j.getByRole("button", { name: "Gerar", exact: true }).click();
    await expect(j.getByText("Escolha de 1 a 50 grupos.")).toBeVisible();
    await expect(j.getByText("Escreva o briefing (até 8.000 caracteres).")).toBeVisible();
    expect(s.pedidos).toHaveLength(0);
    await j.getByLabel("Link da página (opcional)").fill("http://loja.exemplo.com.br");
    await expect(
      j.getByText("O link precisa começar com https://", { exact: false }),
    ).toBeVisible();
    await j.getByLabel("Mensagens", { exact: true }).fill("31");
    await expect(j.getByText("Escolha de 1 a 30 mensagens.")).toBeVisible();
    await j.getByLabel("Início", { exact: true }).fill(await diaNoFuso(page, -1));
    await expect(j.getByText("Escolha um início entre hoje e daqui a 30 dias.")).toBeVisible();
    await j.getByLabel("Período em dias").fill("0");
    await expect(j.getByText("Escolha de 1 a 30 dias.")).toBeVisible();
    await j.getByLabel("Briefing").fill("x".repeat(8001));
    await expect(j.getByText("8001/8000")).toBeVisible();
    await j.getByRole("button", { name: "Gerar", exact: true }).click();
    expect(s.pedidos).toHaveLength(0);
    await claroEEscuro(page, foto, "ia-1-validacao");
  });

  await test.step("clique duplo: um pedido só, com os campos certos, e a mw-flow-ai com o draft", async () => {
    const inicio = await diaNoFuso(page, 2);
    await preencherValido(page, inicio);
    await janela(page)
      .getByRole("button", { name: "Gerar", exact: true })
      .evaluate((b) => {
        (b as HTMLButtonElement).click();
        (b as HTMLButtonElement).click();
      });
    await expect(page.getByRole("progressbar", { name: "Gerando a campanha" })).toBeVisible({
      timeout: 20_000,
    });
    await expect(
      janela(page).locator("p", { hasText: "Gerando a campanha. Costuma levar uns 25 segundos." }),
    ).toBeVisible();
    expect(s.pedidos).toHaveLength(1);
    expect(s.pedidos[0]).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_wa_account_id: CONTA,
      p_group_ids: grupos.slice(0, 2).map((g) => g.id),
      p_briefing: "Live de lançamento do curso de teste, oferta para quem está no grupo.",
      p_page_url: "https://loja.exemplo.com.br/oferta",
      p_steps: 3,
      p_start_date: inicio,
      p_days: 5,
      p_tone: "animado",
    });
    await expect.poll(() => s.chutes).toEqual([{ draft_id: DRAFT }]);
    await claroEEscuro(page, foto, "ia-2-gerando");
  });

  await test.step("pronto: abre o editor com a faixa", async () => {
    await expect(page).toHaveURL(new RegExp(`/groups/campaigns/${CAMPANHA}$`), { timeout: 30_000 });
    const faixa = page.getByRole("status").filter({ hasText: "Campanha gerada por IA." });
    await expect(faixa).toContainText("Campanha gerada por IA. Revise antes de agendar.", {
      timeout: 30_000,
    });
    await expect(faixa).toContainText(
      "Não conseguimos ler a página do link. As mensagens foram feitas só com o briefing.",
    );
    await claroEEscuro(page, foto, "ia-3-editor-faixa");
  });
  expect(bloqueados).toEqual([]);
});

test("B18: falha com Tentar de novo (formulário preenchido) e Montar manualmente", async ({
  page,
}) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  s.draft = () => ({
    id: DRAFT,
    status: "failed",
    error_message: FALHA,
    page_status: null,
    wa_campaign_id: null,
  });
  await abrirJanela(page);
  await preencherValido(page, await diaNoFuso(page, 1));
  await janela(page).getByRole("button", { name: "Gerar", exact: true }).click();
  await expect(janela(page).getByRole("alert")).toHaveText(FALHA, { timeout: 20_000 });
  await janela(page).getByRole("button", { name: "Tentar de novo" }).click();
  await expect(janela(page).getByLabel("Briefing")).toHaveValue(
    "Live de lançamento do curso de teste, oferta para quem está no grupo.",
  );
  await expect(janela(page).getByLabel("Turma de teste 2")).toBeChecked();
  await janela(page).getByRole("button", { name: "Gerar", exact: true }).click();
  await expect(janela(page).getByRole("alert")).toHaveText(FALHA, { timeout: 20_000 });
  expect(s.pedidos).toHaveLength(2);
  await janela(page).getByRole("button", { name: "Montar manualmente" }).click();
  await expect(janela(page)).toHaveCount(0);
  await expect(page.getByRole("heading", { name: "Nova campanha" })).toBeVisible();
  await expect(page).toHaveURL(/\/groups\/campaigns$/);
  expect(bloqueados).toEqual([]);
});

test("B18: fechar para a leitura e 120 s sem pronto", async ({ page }) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  s.draft = () => ({
    id: DRAFT,
    status: "running",
    error_message: null,
    page_status: null,
    wa_campaign_id: null,
  });

  await test.step("fechar a janela para a leitura", async () => {
    await abrirJanela(page);
    await preencherValido(page, await diaNoFuso(page, 1));
    await janela(page).getByRole("button", { name: "Gerar", exact: true }).click();
    await expect.poll(() => s.leituras, { timeout: 20_000 }).toBeGreaterThan(0);
    await page.keyboard.press("Escape");
    await expect(janela(page)).toHaveCount(0);
    const depois = s.leituras;
    await page.waitForTimeout(5_000);
    expect(s.leituras).toBeLessThanOrEqual(depois + 1);
  });

  await test.step("120 s: a leitura para e a janela diz que pode fechar", async () => {
    await page.clock.install();
    await abrirJanela(page);
    await preencherValido(page, await diaNoFuso(page, 1));
    await janela(page).getByRole("button", { name: "Gerar", exact: true }).click();
    await expect(page.getByRole("progressbar", { name: "Gerando a campanha" })).toBeVisible({
      timeout: 20_000,
    });
    await page.clock.runFor(125_000);
    await expect(
      janela(page).locator("p", {
        hasText:
          "A geração está demorando. Você pode fechar; a campanha aparece em rascunho quando ficar pronta.",
      }),
    ).toBeVisible({ timeout: 20_000 });
    const parou = s.leituras;
    await page.clock.runFor(10_000);
    expect(s.leituras).toBe(parou);
    await expect(page).toHaveURL(/\/groups\/campaigns$/);
  });
  expect(bloqueados).toEqual([]);
});

test("B18: erros do pedido 22023, P0002 e 42501", async ({ page }) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  await abrirJanela(page);
  await preencherValido(page, await diaNoFuso(page, 1));
  for (const [r, texto] of [
    [
      erroPg(400, "22023", "Limite de rascunhos por IA atingido. Tente de novo mais tarde."),
      "Limite de rascunhos por IA atingido. Tente de novo mais tarde.",
    ],
    [erroPg(404, "P0002", "Grupo não encontrado."), "Não encontrado."],
  ] as const) {
    s.pedido = () => r;
    await janela(page).getByRole("button", { name: "Gerar", exact: true }).click();
    await expect(janela(page).getByRole("alert")).toHaveText(texto, { timeout: 20_000 });
  }
  s.pedido = () =>
    erroPg(403, "42501", "Seu papel neste workspace não permite gerar rascunho por IA.");
  await janela(page).getByRole("button", { name: "Gerar", exact: true }).click();
  await expect(janela(page).getByText("Você não tem permissão para isso.")).toBeVisible({
    timeout: 20_000,
  });
  expect(s.chutes).toHaveLength(0);
  expect(bloqueados).toEqual([]);
});

test("B18: viewer sem o botão; 390 px", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simular(page);

  await test.step("390 px: a janela cabe sem rolar na horizontal", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await abrirJanela(page);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    const caixa = await janela(page).boundingBox();
    expect(caixa!.width).toBeLessThanOrEqual(390);
    await claroEEscuro(page, foto, "ia-4-390");
    await page.keyboard.press("Escape");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("viewer: sem Criar com IA", async () => {
    await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
      const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
      await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
    });
    await page.goto("/groups/campaigns");
    await expect(
      page.getByText("Nenhuma campanha. Monte a sequência de mensagens do seu lançamento."),
    ).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByRole("button", { name: "Criar com IA" })).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Nova campanha" })).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});

test("B18: Manter, Descartar com confirmação, a faixa não volta e erro da RPC sem derrubar o editor", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  const faixa = page.getByRole("status").filter({ hasText: "Campanha gerada por IA." });
  const editor = page.getByLabel("Nome da campanha");
  const abrirEditor = async () => {
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(editor).toBeVisible({ timeout: 30_000 });
  };

  await test.step("erro da RPC fica na faixa e o editor continua", async () => {
    s.marcar = () => erroPg(500, "XX000", "falhou");
    await abrirEditor();
    await expect(faixa).toBeVisible({ timeout: 30_000 });
    await page.getByRole("button", { name: "Manter", exact: true }).click();
    await expect(faixa.getByRole("alert")).toHaveText(
      "Não foi possível concluir. Tente de novo em instantes.",
    );
    await expect(editor).toBeVisible();
    await expect(page.getByRole("button", { name: "Descartar", exact: true })).toBeEnabled();
    await claroEEscuro(page, foto, "ia-5-faixa-erro");
  });

  await test.step("Manter: accepted, a faixa some e não volta ao reabrir", async () => {
    s.marcar = () => ({ json: true });
    await page.getByRole("button", { name: "Manter", exact: true }).click();
    await expect(faixa).toHaveCount(0);
    expect(s.marcas.at(-1)).toEqual({ p_draft_id: DRAFT, p_status: "accepted" });
    await abrirEditor();
    await page.waitForTimeout(1_000);
    await expect(faixa).toHaveCount(0);
  });

  await test.step("Descartar: confirmação, discarded, volta à lista e a faixa não volta", async () => {
    s.statusDaCampanha = "done";
    await abrirEditor();
    await expect(faixa).toBeVisible({ timeout: 30_000 });
    await claroEEscuro(page, foto, "ia-6-faixa-botoes");
    await page.getByRole("button", { name: "Descartar", exact: true }).click();
    const confirmacao = page.getByRole("alertdialog", { name: "Descartar a campanha gerada?" });
    await expect(confirmacao).toContainText(
      "A campanha em rascunho é arquivada e sai da lista. Se já estiver agendada, ela fica como está.",
    );
    await confirmacao.getByRole("button", { name: "Voltar" }).click();
    await expect(confirmacao).toHaveCount(0);
    expect(s.marcas.filter((m) => m["p_status"] === "discarded")).toHaveLength(0);
    await page.getByRole("button", { name: "Descartar", exact: true }).click();
    await confirmacao.getByRole("button", { name: "Descartar", exact: true }).click();
    await expect(page).toHaveURL(/\/groups\/campaigns$/, { timeout: 30_000 });
    expect(s.marcas.at(-1)).toEqual({ p_draft_id: DRAFT, p_status: "discarded" });
    await abrirEditor();
    await page.waitForTimeout(1_000);
    await expect(faixa).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});

test("B18: agendar a campanha gerada por IA marca o rascunho como aceito e a faixa sai", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  const dia = await diaNoFuso(page, 2);
  const etapa = {
    id: "00000000-0000-4000-8000-0000000000e1",
    send_at: new Date(`${dia}T10:00:00-03:00`).toISOString(),
    kind: "text",
    body: "Mensagem de teste da IA.",
    media_asset_id: null,
    poll_question: null,
    poll_options: null,
    poll_multi: false,
    mention_all: false,
    status: "pending",
    broadcast_id: null,
    broadcast: null,
    groups: [],
    votos: null,
    votantes: null,
    leitura: null,
  };
  const c = { status: "draft", rev: 1, agendados: [] as Record<string, unknown>[] };
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_report/, (route) =>
    route.fulfill({
      json: {
        id: CAMPANHA,
        workspace_id: WOLF_GESTAO,
        wa_account_id: CONTA,
        name: "Campanha de teste da IA",
        group_ids: grupos.slice(0, 2).map((g) => g.id),
        status: c.status,
        draft_revision: c.rev,
        created_by: null,
        created_at: "2026-11-10T12:00:00.000Z",
        updated_at: "2026-11-10T12:00:00.000Z",
        steps: [etapa],
      },
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_save/, (route) =>
    route.fulfill({ json: { campaign_id: CAMPANHA, draft_revision: c.rev } }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_schedule/, (route) => {
    c.agendados.push(corpo(route));
    c.status = "scheduled";
    c.rev += 1;
    return route.fulfill({ json: { status: "scheduled", draft_revision: c.rev } });
  });
  const faixa = page.getByRole("status").filter({ hasText: "Campanha gerada por IA." });

  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  await expect(faixa).toBeVisible({ timeout: 30_000 });
  await page.getByRole("button", { name: "Agendar" }).click();
  const revisao = page.getByRole("dialog", { name: "Revisão" });
  await revisao.getByRole("button", { name: "Confirmar" }).click();
  await expect(page.getByText("Agendada", { exact: true })).toBeVisible({ timeout: 30_000 });
  expect(c.agendados).toEqual([{ p_campaign_id: CAMPANHA }]);
  await expect.poll(() => s.marcas).toEqual([{ p_draft_id: DRAFT, p_status: "accepted" }]);
  await expect(faixa).toHaveCount(0, { timeout: 30_000 });
  await page.screenshot({ path: foto("ia-7-agendada-sem-faixa"), mask: [rodape(page)] });
  expect(bloqueados).toEqual([]);
});

// Claro e escuro sem espera fixa: a captura termina as transições do tema (animations: "disabled").
async function temas(page: Page, foto: (n: string) => string, nome: string) {
  for (const escuro of [false, true]) {
    await page.evaluate((e) => document.documentElement.classList.toggle("dark", e), escuro);
    await page.screenshot({
      path: foto(`${nome}-${escuro ? "escuro" : "claro"}`),
      mask: [rodape(page)],
      animations: "disabled",
    });
  }
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
}

const LANCAMENTO_LIVE =
  "Para um lançamento com live: a IA escreve o aquecimento, os dias antes da live, o dia da live e a oferta.";
const SEQUENCIA =
  "Para ofertas da semana, avisos ou reposição, sem live: a IA escreve de 1 a 30 mensagens.";

test("whatsapp-5: Criar com IA com as 2 escolhas, Voltar e cada uma abre o seu formulário", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  const escolha = page.getByRole("dialog", { name: "Criar com IA" });
  const lancamento = page.getByRole("dialog", { name: "Lançamento com IA" });
  const voltar = (d: Locator) => d.getByRole("button", { name: "Voltar" });

  await test.step("um botão só ao lado de Nova campanha; as 2 escolhas com as frases", async () => {
    await page.goto("/groups/campaigns");
    const criar = page.getByRole("button", { name: "Criar com IA" });
    await expect(criar).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Nova campanha" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Gerar com IA" })).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Lançamento com IA" })).toHaveCount(0);
    await criar.click();
    await expect(
      escolha.getByRole("button", { name: "Lançamento com live" }),
    ).toHaveAccessibleDescription(LANCAMENTO_LIVE);
    await expect(
      escolha.getByRole("button", { name: "Sequência de mensagens" }),
    ).toHaveAccessibleDescription(SEQUENCIA);
    await expect(voltar(escolha)).toHaveCount(0);
    await temas(page, foto, "criar-1-escolha");
  });

  await test.step("Enter no Lançamento com live abre o formulário; Voltar volta à escolha", async () => {
    await escolha.getByRole("button", { name: "Lançamento com live" }).focus();
    await page.keyboard.press("Enter");
    await expect(lancamento.getByLabel("Turma de teste 1")).toBeVisible({ timeout: 30_000 });
    await expect(lancamento.getByLabel("Link da live")).toBeVisible();
    await temas(page, foto, "criar-2-lancamento");
    await voltar(lancamento).click();
    await expect(escolha.getByRole("button", { name: "Sequência de mensagens" })).toBeVisible();
  });

  await test.step("espaço na Sequência de mensagens abre o Gerar; na espera, sem Voltar", async () => {
    await escolha.getByRole("button", { name: "Sequência de mensagens" }).focus();
    await page.keyboard.press("Space");
    await expect(janela(page).getByLabel("Turma de teste 1")).toBeVisible({ timeout: 30_000 });
    await expect(voltar(janela(page))).toBeVisible();
    s.draft = () => ({
      id: DRAFT,
      status: "running",
      error_message: null,
      page_status: null,
      wa_campaign_id: null,
    });
    await preencherValido(page, await diaNoFuso(page, 2));
    await janela(page).getByRole("button", { name: "Gerar", exact: true }).click();
    await expect(page.getByRole("progressbar", { name: "Gerando a campanha" })).toBeVisible({
      timeout: 20_000,
    });
    await expect(voltar(janela(page))).toHaveCount(0);
  });

  await test.step("fechar e abrir de novo começa da escolha", async () => {
    await page.keyboard.press("Escape");
    await expect(janela(page)).toHaveCount(0);
    await page.getByRole("button", { name: "Criar com IA" }).click();
    await expect(escolha.getByRole("button", { name: "Lançamento com live" })).toBeVisible();
    await expect(escolha.getByRole("button", { name: "Sequência de mensagens" })).toBeVisible();
  });
  expect(bloqueados).toEqual([]);
});

test("whatsapp-5: a prévia do cartão mostra a primeira linha, a linha em branco e os blocos; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simular(page);
  const dia = await diaNoFuso(page, 2);
  // O formato do manual da Wolf: primeira linha curta com emoji, linha em branco, blocos e lista com "• ".
  const TEXTO = [
    "🚀 A live começa hoje às 20h",
    "",
    "Preparamos um passo a passo para quem está começando agora.",
    "",
    "• Aula ao vivo com perguntas",
    "• Material de apoio para baixar",
    "",
    "Guarde o link: https://live.exemplo.com.br/aula-de-lancamento-com-um-endereco-bem-comprido-para-testar-a-largura",
  ].join("\n");
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_report/, (route) =>
    route.fulfill({
      json: {
        id: CAMPANHA,
        workspace_id: WOLF_GESTAO,
        wa_account_id: CONTA,
        name: "Campanha de teste da IA",
        group_ids: grupos.slice(0, 2).map((g) => g.id),
        status: "draft",
        draft_revision: 1,
        created_by: null,
        created_at: "2026-11-10T12:00:00.000Z",
        updated_at: "2026-11-10T12:00:00.000Z",
        steps: [
          {
            id: "00000000-0000-4000-8000-0000000000e2",
            send_at: new Date(`${dia}T10:00:00-03:00`).toISOString(),
            kind: "text",
            body: TEXTO,
            media_asset_id: null,
            poll_question: null,
            poll_options: null,
            poll_multi: false,
            mention_all: false,
            status: "pending",
            broadcast_id: null,
            broadcast: null,
            groups: [],
            votos: null,
            votantes: null,
            leitura: null,
          },
        ],
      },
    }),
  );
  const previa = page.getByText("A live começa hoje às 20h");
  // Linhas que a prévia ocupa na tela (a altura dividida pela altura da linha).
  const linhas = () =>
    previa.evaluate((el) =>
      Math.round(el.clientHeight / parseFloat(getComputedStyle(el).lineHeight)),
    );

  await test.step("desktop: o texto como veio, uma linha da mensagem por linha da prévia", async () => {
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(previa).toBeVisible({ timeout: 30_000 });
    expect(await previa.innerText()).toBe(TEXTO);
    expect(await linhas()).toBeGreaterThanOrEqual(8);
    await temas(page, foto, "previa-1-desktop");
  });

  await test.step("390 px: o link longo quebra dentro do cartão, sem rolar na horizontal", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect(previa).toBeVisible();
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    expect(await previa.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    expect(await linhas()).toBeLessThanOrEqual(12);
    await previa.scrollIntoViewIfNeeded();
    await temas(page, foto, "previa-2-390");
  });
  expect(bloqueados).toEqual([]);
});
