import { expect, test, type Locator, type Page, type Route } from "@playwright/test";

// Prova da B19e ("Criar grupo"; Manywolf docs/lovable-prompts/whatsapp-3.md PASSO 7), simulada por page.route: login
// real no Wolf Gestão; toda escrita sai bloqueada e wa_group_create_now, wa_group_create_get, os números e os grupos
// respondem pelo mock. Números de mentira; a leitura da criação traz de propósito um convite e um jid, para provar que
// não aparecem. Claro, escuro e 390 px.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const CONTA = "00000000-0000-4000-8000-0000000000a1";
const APOIO = "00000000-0000-4000-8000-0000000000a2";
const CRIACAO = "00000000-0000-4000-8000-0000000000d1";
const NOME = "MW teste Aula ao vivo";
const TRAVA = "A criação de grupos pelo WolFlow está desligada pela Wolf.";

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

const semTransicao = (page: Page) =>
  page.evaluate(() =>
    Promise.all(
      document
        .getAnimations()
        .filter((a) => a.effect?.getTiming().iterations !== Infinity)
        .map((a) => a.finished.catch(() => null)),
    ),
  );
async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string) {
  await semTransicao(page);
  await page.screenshot({ path: foto(`${nome}-claro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await semTransicao(page);
  await page.screenshot({ path: foto(`${nome}-escuro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await semTransicao(page);
}

// Prova de que algo NÃO aconteceu, sem espera fixa: o page.clock adianta o tempo dos timers da página (intervalo da
// leitura ou atraso do salvar) e um pedido marcador sai depois; o que os timers tivessem disparado sai antes dele.
async function depoisDosTimers(page: Page) {
  await page.evaluate(() =>
    fetch(`${location.origin}/?barreira=${Date.now()}`, { cache: "no-store" }).then(
      () => null,
      () => null,
    ),
  );
}

const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});
const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;

const conta = (id: string, phone: string, nome: string) => ({
  id,
  workspace_id: WOLF_GESTAO,
  provider: "evolution",
  phone,
  profile_name: nome,
  status: "connected",
  status_reason: null,
  connected_at: "2026-10-20T12:00:00.000Z",
  private_send_risk_accepted_at: null,
  private_send_risk_accepted_by: null,
  private_send_risk_terms_version: null,
  created_at: "2026-10-20T12:00:00.000Z",
  updated_at: "2026-10-20T12:00:00.000Z",
});
const grupo = (i: number, subject: string) => ({
  id: `00000000-0000-4000-8000-00000000020${i}`,
  wa_account_id: CONTA,
  subject,
  size: 500 - i * 10,
  synced_at: "2026-11-11T12:00:00.000Z",
  created_at: "2026-10-20T12:00:00.000Z",
});

async function simular(page: Page) {
  const s = {
    grupos: [grupo(0, "Mentoria Wolf Turma 7")],
    leiturasGrupos: 0,
    criados: [] as Record<string, unknown>[],
    criar: null as ((route: Route) => Promise<void>) | null,
    leituras: [] as number[],
    estados: ["creating", "creating", "unknown", "ready"],
  };
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) =>
    route.fulfill({
      json: [
        conta(CONTA, "5511912345678", "Wolf VIP"),
        conta(APOIO, "5521987654321", "Wolf Apoio"),
      ],
    }),
  );
  await page.route(/\/rest\/v1\/wa_groups\?/, (route) => {
    s.leiturasGrupos += 1;
    return route.fulfill({ json: s.grupos });
  });
  // B43: a lista de Grupos vem da wa_groups_search (a mesma lista e a mesma contagem de leituras).
  await page.route(/\/rest\/v1\/rpc\/wa_groups_search/, (route) => {
    s.leiturasGrupos += 1;
    return route.fulfill({ json: s.grupos });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_group_create_now/, (route) => {
    s.criados.push(corpo(route));
    if (s.criar) return s.criar(route);
    return route.fulfill({ json: { id: CRIACAO } });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_group_create_get/, (route) => {
    s.leituras.push(Date.now());
    const estado = s.estados[Math.min(s.leituras.length, s.estados.length) - 1]!;
    if (estado === "ready" && !s.grupos.some((g) => g.subject === NOME)) {
      s.grupos = [...s.grupos, grupo(1, NOME)];
    }
    return route.fulfill({
      json: {
        estado,
        grupo_id: estado === "ready" ? grupo(1, NOME).id : null,
        convite_ok: estado === "ready",
        // Não vem do banco; aqui só para provar que a tela não mostra.
        invite_url: "https://chat.whatsapp.com/AbCdEf123",
        group_jid: "120363025555555555@g.us",
      },
    });
  });
  return s;
}

const janela = (page: Page) => page.getByRole("dialog", { name: "Criar grupo" });
// O botão "Fechar" do fim da espera (o X da janela também se chama "Fechar" e vem depois no DOM).
const fechar = (page: Page) => janela(page).getByRole("button", { name: "Fechar" }).first();
const criarBotao = (page: Page) => janela(page).getByRole("button", { name: "Criar", exact: true });

async function abrir(page: Page) {
  await page.goto("/groups");
  await page.getByRole("button", { name: "Criar grupo" }).click({ timeout: 30_000 });
  await expect(janela(page)).toBeVisible();
}
async function preencherValido(page: Page) {
  const j = janela(page);
  await j.getByLabel("Nome do grupo").fill(NOME);
  await j.getByLabel("Descrição").fill("Aula ao vivo da mentoria.");
  await j.getByLabel("Número conectado de apoio").selectOption(APOIO);
}

test("Criar grupo: validação, todas as chaves, espera a cada 3 s e pronto relê a lista; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  // Relógio controlável (o tempo corre normal até o teste adiantar).
  await page.clock.install();
  const s = await simular(page);
  const j = janela(page);
  const leiturasNaRede: string[] = [];
  page.on("request", (r) => {
    if (r.url().includes("/rpc/wa_group_create_get")) leiturasNaRede.push(r.url());
  });

  await test.step("a janela com as regras marcadas e o texto do ritmo", async () => {
    await abrir(page);
    await expect(j.getByRole("checkbox", { name: "Só admins enviam" })).toBeChecked();
    await expect(j.getByRole("checkbox", { name: "Só admins editam" })).toBeChecked();
    await expect(
      j.getByText(
        "O grupo é criado pelo número conectado. Cada número cria no máximo 5 grupos novos em 24 horas, com 60 minutos entre um e outro, somando os grupos automáticos.",
      ),
    ).toBeVisible();
    // O apoio por número conectado não oferece o número que cria o grupo.
    await expect(j.getByLabel("Número conectado de apoio").getByRole("option")).toHaveText([
      "Escolha o número",
      /21/,
    ]);
  });

  await test.step("validação no campo: nome, apoio e telefone igual ao número", async () => {
    await criarBotao(page).click();
    await expect(j.getByText("O nome tem de 1 a 90 caracteres.")).toBeVisible();
    await expect(
      j.getByText("Escolha um 2º número conectado para entrar nos grupos novos como admin."),
    ).toBeVisible();
    await claroEEscuro(page, foto, "criar-1-validacao");
    await j.getByRole("radio", { name: "Telefone de alguém da equipe" }).check();
    await j.getByLabel("Telefone de apoio").fill("+55 (11) 91234-5678");
    await expect(
      j.getByText("O telefone de apoio precisa ser diferente do número que cria o grupo."),
    ).toBeVisible();
    await j.getByRole("radio", { name: "Número conectado" }).check();
    expect(s.criados).toEqual([]);
  });

  await test.step("390 px: a janela sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "criar-2-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("Criar manda todas as chaves e espera lendo a cada 3 s", async () => {
    await preencherValido(page);
    await criarBotao(page).click();
    await expect(j.getByText("Criando o grupo…")).toBeVisible({ timeout: 15_000 });
    await expect(
      j.getByText("Pode levar alguns minutos. Você pode fechar a janela: a criação continua."),
    ).toBeVisible();
    expect(s.criados).toEqual([
      {
        p_workspace_id: WOLF_GESTAO,
        p_wa_account_id: CONTA,
        p_name: NOME,
        p_description: "Aula ao vivo da mentoria.",
        p_picture_asset_id: null,
        p_only_admins_send: true,
        p_only_admins_edit: true,
        p_support_account_id: APOIO,
        p_support_phone: null,
      },
    ]);
    await claroEEscuro(page, foto, "criar-3-criando");
  });

  await test.step("pronto: Grupo criado e a lista do número relida com o grupo novo", async () => {
    const antes = s.leiturasGrupos;
    await expect(j.getByText("Grupo criado.")).toBeVisible({ timeout: 30_000 });
    expect(s.leituras).toHaveLength(4);
    const intervalos = s.leituras.slice(1).map((t, i) => t - s.leituras[i]!);
    for (const ms of intervalos) expect(ms).toBeGreaterThanOrEqual(2_500);
    await expect.poll(() => s.leiturasGrupos).toBeGreaterThan(antes);
    const texto = await j.innerText();
    expect(texto).not.toContain("chat.whatsapp.com");
    expect(texto).not.toContain("@g.us");
    await claroEEscuro(page, foto, "criar-4-pronto");
    await fechar(page).click();
    await expect(page.getByText(NOME).first()).toBeVisible();
    // Pronto não lê mais: 10 s adiantados (3 intervalos de leitura) e nenhuma leitura nova.
    const leituras = leiturasNaRede.length;
    await page.clock.runFor(10_000);
    await depoisDosTimers(page);
    expect(leiturasNaRede).toHaveLength(leituras);
    expect(s.leituras).toHaveLength(4);
  });
  expect(bloqueados).toEqual([]);
});

test("Criar grupo: trava da Wolf e 42501 como vêm, falha da criação e fechar para a leitura", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  const j = janela(page);

  await test.step("trava fechada: a mensagem do banco como veio", async () => {
    s.criar = (route) => route.fulfill(erroPg(400, "22023", TRAVA));
    await abrir(page);
    await preencherValido(page);
    await criarBotao(page).click();
    await expect(j.getByRole("alert")).toHaveText(TRAVA);
    await claroEEscuro(page, foto, "criar-5-trava");
  });

  await test.step("42501: a frase do banco", async () => {
    s.criar = (route) => route.fulfill(erroPg(403, "42501", "Só admin e editor criam grupos."));
    await criarBotao(page).click();
    await expect(j.getByRole("alert")).toHaveText("Só admin e editor criam grupos.");
  });

  await test.step("falha da criação", async () => {
    s.criar = null;
    s.leituras.length = 0;
    s.estados = ["creating", "failed"];
    await criarBotao(page).click();
    await expect(
      j.getByText("Não foi possível criar o grupo. Tente de novo depois de 60 minutos."),
    ).toBeVisible({ timeout: 30_000 });
    await claroEEscuro(page, foto, "criar-6-falhou");
  });

  await test.step("fechar a janela para a leitura", async () => {
    s.leituras.length = 0;
    s.estados = ["creating"];
    await fechar(page).click();
    await page.clock.install();
    const leiturasNaRede: string[] = [];
    page.on("request", (r) => {
      if (r.url().includes("/rpc/wa_group_create_get")) leiturasNaRede.push(r.url());
    });
    await abrir(page);
    await preencherValido(page);
    await criarBotao(page).click();
    await expect(j.getByText("Criando o grupo…")).toBeVisible({ timeout: 15_000 });
    await expect.poll(() => leiturasNaRede.length).toBeGreaterThanOrEqual(1);
    // Controle: com a janela aberta, 3 s adiantados trazem uma leitura nova.
    const abertas = leiturasNaRede.length;
    await page.clock.runFor(3_000);
    await expect.poll(() => leiturasNaRede.length).toBeGreaterThan(abertas);
    await fechar(page).click();
    await expect(j).toHaveCount(0);
    // Fechada: 10 s adiantados e nenhuma leitura.
    const leituras = leiturasNaRede.length;
    await page.clock.runFor(10_000);
    await depoisDosTimers(page);
    expect(leiturasNaRede).toHaveLength(leituras);
  });
  expect(bloqueados).toEqual([]);
});

test("Criar grupo: viewer não vê o botão", async ({ page }) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simular(page);
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });
  await page.goto("/groups");
  await expect(page.getByText("Mentoria Wolf Turma 7").first()).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("button", { name: "Criar grupo" })).toHaveCount(0);
  expect(bloqueados).toEqual([]);
});
