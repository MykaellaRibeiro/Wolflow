import { expect, test, type Locator, type Page } from "@playwright/test";

// Prova do Reconectar do Instagram em Configurações › Canais (aceite T1): admin vê o botão em toda conta, os outros
// papéis não; o clique chama a mw-ig-oauth-start e vai para a URL devolvida; o retorno com ?ig= mostra o aviso.
// Login real no Wolf Gestão, só leitura: as contas, o papel e a Edge são simulados por page.route, e a "Meta" é uma
// página local do próprio teste. Cada estado sai em claro e escuro. Proteções do login.spec.ts.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const META_SIMULADA = "http://localhost:8080/meta-simulada?state=teste";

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

// A seção E-mail lê o domínio, o remetente e a email_send_status (POST): por padrão, sem domínio. Os testes do cartão
// trocam isto pelas suas simulações (a rota registrada depois responde antes).
const email = {
  dominio: null as Record<string, unknown> | null,
  remetente: null as Record<string, unknown> | null,
  envio: null as Record<string, unknown> | null,
  erro: false,
};
test.beforeEach(async ({ page }) => {
  Object.assign(email, { dominio: null, remetente: null, envio: null, erro: false });
  const erroPg = {
    status: 500,
    json: { code: "XX000", message: "falhou", details: null, hint: null },
  };
  await page.route(/\/rest\/v1\/email_domains\?/, (route) =>
    email.erro
      ? route.fulfill(erroPg)
      : route.fulfill({ json: email.dominio ? [email.dominio] : [] }),
  );
  await page.route(/\/rest\/v1\/email_sender_settings\?/, (route) =>
    route.fulfill({ json: email.remetente ? [email.remetente] : [] }),
  );
  await page.route(/\/rest\/v1\/rpc\/email_send_status/, (route) =>
    email.envio ? route.fulfill({ json: email.envio }) : route.fulfill(erroPg),
  );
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

// O WhatsApp não é simulado aqui: a seção com o número real sai coberta (#329).
const mascara = (page: Page) => [rodape(page), page.getByRole("region", { name: "WhatsApp" })];

async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string) {
  await page.screenshot({ path: foto(`${nome}-claro`), mask: mascara(page) });
  // Espera as transições de cor terminarem antes da captura no escuro (e na volta ao claro).
  const semTransicao = () =>
    page.evaluate(() =>
      Promise.all(
        document
          .getAnimations()
          // As infinitas (brilho do botão, esqueleto) nunca terminam: só as transições de cor.
          .filter((a) => a.effect?.getTiming().iterations !== Infinity)
          .map((a) => a.finished),
      ),
    );
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await semTransicao();
  await page.screenshot({ path: foto(`${nome}-escuro`), mask: mascara(page) });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await semTransicao();
}

const conta = (id: string, username: string, status: string) => ({
  id,
  username,
  name: "Conta de teste",
  profile_picture_url: null,
  account_type: "BUSINESS",
  status,
  webhook_subscribed: true,
  token_expires_at: "2027-03-01T12:00:00.000Z",
  connected_at: "2026-09-01T12:00:00.000Z",
});
const SAUDAVEL = conta("00000000-0000-4000-8000-000000000001", "conta_saudavel", "connected");
const RECONECTAR = conta(
  "00000000-0000-4000-8000-000000000002",
  "conta_reconectar",
  "needs_reconnect",
);

async function simularContas(page: Page, contas: ReturnType<typeof conta>[]) {
  await page.route(/\/rest\/v1\/ig_accounts\?/, (route) => route.fulfill({ json: contas }));
}

// O papel vem da linha real de memberships com o role trocado.
async function simularPapel(page: Page, role: string) {
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role })) });
  });
}

async function abrirCanais(page: Page, busca = "") {
  await page.goto(`/settings/channels${busca}`);
  await expect(page.getByRole("heading", { name: "Canais" })).toBeVisible({ timeout: 30_000 });
}

const reconectar = (page: Page, username: string) =>
  page.getByRole("button", { name: `Reconectar @${username}`, exact: true });

test("admin: Reconectar na conta saudável chama a mw-ig-oauth-start e abre a URL devolvida", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularPapel(page, "admin");
  await simularContas(page, [SAUDAVEL]);
  const pedidos: unknown[] = [];
  await page.route(/\/functions\/v1\/mw-ig-oauth-start/, (route) => {
    if (route.request().method() !== "POST") return route.fallback();
    pedidos.push(route.request().postDataJSON());
    return route.fulfill({ json: { url: META_SIMULADA } });
  });
  await page.route(/\/meta-simulada/, (route) =>
    route.fulfill({
      contentType: "text/html",
      body: "<!doctype html><title>Meta simulada</title><p>Meta simulada</p>",
    }),
  );

  await abrirCanais(page);
  await expect(page.getByText("@conta_saudavel")).toBeVisible();
  await expect(reconectar(page, "conta_saudavel")).toBeVisible();
  await claroEEscuro(page, foto, "canais-1-admin-saudavel");

  await reconectar(page, "conta_saudavel").click();
  await expect(page).toHaveURL(META_SIMULADA, { timeout: 20_000 });
  expect(pedidos).toEqual([{ workspace_id: WOLF_GESTAO }]);
  expect(bloqueados).toEqual([]);
});

test("admin: Reconectar na conta que precisa reconectar", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularPapel(page, "admin");
  await simularContas(page, [SAUDAVEL, RECONECTAR]);

  await abrirCanais(page);
  await expect(reconectar(page, "conta_saudavel")).toBeVisible();
  await expect(reconectar(page, "conta_reconectar")).toBeVisible();
  await claroEEscuro(page, foto, "canais-2-admin-precisa-reconectar");
  expect(bloqueados).toEqual([]);
});

test("editor, agent e viewer: sem Reconectar nem Desconectar", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularContas(page, [SAUDAVEL, RECONECTAR]);

  for (const role of ["editor", "agent", "viewer"]) {
    await test.step(role, async () => {
      await simularPapel(page, role);
      await abrirCanais(page);
      await expect(page.getByText("@conta_saudavel")).toBeVisible();
      await expect(page.getByText("@conta_reconectar")).toBeVisible();
      await expect(page.getByRole("button", { name: /^Reconectar/ })).toHaveCount(0);
      await expect(page.getByRole("button", { name: /^Desconectar @/ })).toHaveCount(0);
      await claroEEscuro(page, foto, `canais-3-${role}`);
      await page.unroute(/\/rest\/v1\/memberships\?/);
    });
  }
  expect(bloqueados).toEqual([]);
});

test("retorno da Meta: ig=reconnected e ig=denied", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularPapel(page, "admin");
  await simularContas(page, [SAUDAVEL]);

  await test.step("reconnected", async () => {
    await abrirCanais(page, "?ig=reconnected");
    await expect(
      page.getByRole("status").filter({ hasText: "Conta do Instagram conectada." }),
    ).toBeVisible();
    await expect(page).toHaveURL(/\/settings\/channels$/);
    await expect(page.getByText("@conta_saudavel")).toBeVisible();
    await claroEEscuro(page, foto, "canais-4-reconnected");
  });

  await test.step("denied", async () => {
    await abrirCanais(page, "?ig=denied");
    await expect(
      page.getByRole("alert").filter({ hasText: "A conexão foi cancelada no Instagram." }),
    ).toBeVisible();
    await expect(page).toHaveURL(/\/settings\/channels$/);
    await claroEEscuro(page, foto, "canais-5-denied");
  });
  expect(bloqueados).toEqual([]);
});

// B27: Desconectar a conta do Instagram (Manywolf docs/recados-front.md:676-701). A RPC é simulada; a lista também.
// Nas capturas a conta sai coberta (@, nome e foto), além do rodapé e do WhatsApp.
const mascaraConta = (page: Page) => [
  ...mascara(page),
  page.getByText(/^@conta_/),
  page.getByText(/Conta de teste/),
  page.getByText("Conta do Instagram apagada"),
  page.locator("main li img"),
];
async function claroEEscuroConta(page: Page, foto: (n: string) => string, nome: string) {
  const semTransicao = () =>
    page.evaluate(() =>
      Promise.all(
        document
          .getAnimations()
          .filter((a) => a.effect?.getTiming().iterations !== Infinity)
          .map((a) => a.finished),
      ),
    );
  await page.screenshot({ path: foto(`${nome}-claro`), mask: mascaraConta(page) });
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await semTransicao();
  await page.screenshot({ path: foto(`${nome}-escuro`), mask: mascaraConta(page) });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await semTransicao();
}

async function simularDesconexao(page: Page) {
  const s = {
    contas: [SAUDAVEL, RECONECTAR] as Record<string, unknown>[],
    pedidos: [] as Record<string, unknown>[],
    resposta: null as null | { status: number; json: unknown },
  };
  await page.route(/\/rest\/v1\/ig_accounts\?/, (route) => route.fulfill({ json: s.contas }));
  await page.route(/\/rest\/v1\/rpc\/disconnect_ig_account/, async (route) => {
    const c = (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
    s.pedidos.push(c);
    await new Promise((r) => setTimeout(r, 300));
    if (s.resposta) return route.fulfill(s.resposta);
    s.contas = s.contas.map((x) =>
      x["id"] === c["p_ig_account_id"] ? { ...x, status: "disconnected" } : x,
    );
    return route.fulfill({
      json: {
        disconnected: true,
        disconnected_at: "2026-11-13T15:00:00.000Z",
        purge_after: "2026-12-13T15:00:00.000Z",
      },
    });
  });
  return s;
}

const desconectar = (page: Page, username: string) =>
  page.getByRole("button", { name: `Desconectar @${username}`, exact: true });

test("B27 admin: Desconectar com confirmação, Cancelar não chama, clique duplo manda um pedido só", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularPapel(page, "admin");
  const s = await simularDesconexao(page);
  await abrirCanais(page);
  const janela = page.getByRole("alertdialog", { name: "Desconectar @conta_saudavel?" });

  await test.step("a confirmação com o texto do recado; Cancelar não chama a RPC", async () => {
    await desconectar(page, "conta_saudavel").click();
    await expect(janela).toContainText(
      "O WolFlow para de enviar e receber por esta conta agora. As conversas, mensagens, comentários e contatos só desta conta são apagados em 30 dias. Se reconectar antes disso, nada é apagado.",
    );
    await claroEEscuroConta(page, foto, "canais-b27-1-confirmacao");
    await janela.getByRole("button", { name: "Cancelar" }).click();
    await expect(janela).toHaveCount(0);
    expect(s.pedidos).toHaveLength(0);
  });

  await test.step("Desconectar: um pedido só e o cartão muda sem recarregar", async () => {
    await desconectar(page, "conta_saudavel").click();
    await janela.getByRole("button", { name: "Desconectar", exact: true }).evaluate((b) => {
      (b as HTMLButtonElement).click();
      (b as HTMLButtonElement).click();
    });
    await expect(janela).toHaveCount(0, { timeout: 20_000 });
    expect(s.pedidos).toEqual([{ p_ig_account_id: SAUDAVEL.id }]);
    const cartao = page.getByRole("listitem").filter({ hasText: "@conta_saudavel" });
    await expect(cartao.getByText("Desconectada", { exact: true })).toBeVisible();
    await expect(cartao.getByRole("status")).toHaveText(
      "Os dados desta conta serão apagados em 13/12/2026.",
    );
    await expect(reconectar(page, "conta_saudavel")).toBeVisible();
    await expect(desconectar(page, "conta_saudavel")).toHaveCount(0);
    // A outra conta continua com o Desconectar.
    await expect(desconectar(page, "conta_reconectar")).toBeVisible();
    await claroEEscuroConta(page, foto, "canais-b27-2-desconectada");
  });
  expect(bloqueados).toEqual([]);
});

test("B27 admin: erros da RPC e a conta apagada depois dos 30 dias", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularPapel(page, "admin");
  const s = await simularDesconexao(page);
  await abrirCanais(page);
  const janela = page.getByRole("alertdialog", { name: "Desconectar @conta_saudavel?" });

  await test.step("22023 e 42501 com a frase do banco; 42501 vazio e P0002 com o padrão", async () => {
    await desconectar(page, "conta_saudavel").click();
    for (const [codigo, status, mensagem, texto] of [
      ["22023", 400, "Conta já removida.", "Conta já removida."],
      [
        "42501",
        403,
        "Sem permissão para desconectar esta conta.",
        "Sem permissão para desconectar esta conta.",
      ],
      ["42501", 403, "", "Você não tem permissão para isso."],
      ["P0002", 404, "Conta do Instagram não encontrada.", "Não encontrado."],
    ] as const) {
      s.resposta = { status, json: { code: codigo, message: mensagem, details: null, hint: null } };
      await janela.getByRole("button", { name: "Desconectar", exact: true }).click();
      await expect(janela.getByRole("alert")).toHaveText(texto, { timeout: 20_000 });
    }
    await page.screenshot({ path: foto("canais-b27-3-erro"), mask: mascaraConta(page) });
    await janela.getByRole("button", { name: "Cancelar" }).click();
    await expect(page.getByText("@conta_saudavel", { exact: true })).toBeVisible();
    await expect(page.getByText("Desconectada", { exact: true })).toHaveCount(0);
  });

  await test.step("B27b: sem @, nome nem foto, a conta aparece como apagada", async () => {
    s.contas = [
      {
        ...SAUDAVEL,
        username: null,
        name: null,
        profile_picture_url: null,
        status: "disconnected",
      },
    ];
    await abrirCanais(page);
    await expect(page.getByText("Conta do Instagram apagada")).toBeVisible();
    await expect(page.getByText("Desconectada", { exact: true })).toBeVisible();
    await expect(page.getByRole("button", { name: /^Desconectar @/ })).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});

test("B27 390 px: o botão e a confirmação cabem sem rolar na horizontal", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 390, height: 844 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularPapel(page, "admin");
  await simularDesconexao(page);
  await abrirCanais(page);
  await expect(desconectar(page, "conta_saudavel")).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(
    true,
  );
  await desconectar(page, "conta_saudavel").scrollIntoViewIfNeeded();
  await claroEEscuroConta(page, foto, "canais-b27-4-390");
  await desconectar(page, "conta_saudavel").click();
  const janela = page.getByRole("alertdialog", { name: "Desconectar @conta_saudavel?" });
  await expect(janela).toBeVisible();
  expect((await janela.boundingBox())!.width).toBeLessThanOrEqual(390);
  await claroEEscuroConta(page, foto, "canais-b27-5-390-confirmacao");
  expect(bloqueados).toEqual([]);
});

// Cartão do E-mail (saiu o "Em breve"): o estado lido como em Configurações › E-mail, tudo simulado pelo beforeEach.
// Nas capturas, as contas do Instagram e o WhatsApp saem cobertos.
const DOMINIO = "news.lojasimulada.com.br";
const dominio = (status: string) => ({
  id: "00000000-0000-4000-8000-0000000000e1",
  workspace_id: WOLF_GESTAO,
  name: DOMINIO,
  status,
  records: [],
  region: "sa-east-1",
  verify_requested_at: null,
  check_until: null,
  last_checked_at: null,
  verified_at: status === "verified" ? "2026-11-10T12:00:00.000Z" : null,
  last_error: null,
  created_at: "2026-11-10T12:00:00.000Z",
  updated_at: "2026-11-10T12:00:00.000Z",
  dmarc_status: "present",
  dmarc_checked_at: null,
});
const REMETENTE = {
  workspace_id: WOLF_GESTAO,
  from_name: "Loja Simulada",
  company_address: "Rua das Flores, 100, São Paulo, SP",
  footer_reason: null,
  updated_at: "2026-11-10T12:00:00.000Z",
};
const ENVIO = {
  em_liberacao: { liberado: false, teto_hoje: null, usado_hoje: null, motivo: "em_liberacao" },
  liberado: { liberado: true, teto_hoje: 2000, usado_hoje: 340, motivo: null },
};
const secaoEmail = (page: Page) => page.getByRole("region", { name: "E-mail" });
// A seção fica abaixo da dobra no desktop: rola até ela antes da captura.
async function fotoEmail(page: Page, foto: (n: string) => string, nome: string) {
  await secaoEmail(page).scrollIntoViewIfNeeded();
  await claroEEscuroConta(page, foto, nome);
}
const botaoEmail = (page: Page, nome: string) =>
  secaoEmail(page).getByRole("link", { name: nome, exact: true });

test("E-mail: sem domínio, pendente, verificado e erro; o botão leva a /settings/email", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularPapel(page, "admin");
  await simularContas(page, [SAUDAVEL]);
  const secao = secaoEmail(page);

  await test.step("sem domínio: a frase e Configurar e-mail; nada de Em breve", async () => {
    await abrirCanais(page);
    await expect(secao.getByText("Nenhum domínio cadastrado.", { exact: true })).toBeVisible();
    await expect(botaoEmail(page, "Configurar e-mail")).toHaveAttribute("href", "/settings/email");
    await expect(page.getByText(/Em breve/)).toHaveCount(0);
    await fotoEmail(page, foto, "canais-email-1-sem-dominio");
  });

  await test.step("pendente: o domínio, Verificação pendente e Ver registros", async () => {
    email.dominio = dominio("not_started");
    await abrirCanais(page);
    await expect(secao.getByText(DOMINIO, { exact: true })).toBeVisible();
    await expect(secao.getByText("Verificação pendente")).toBeVisible();
    await expect(botaoEmail(page, "Ver registros")).toHaveAttribute("href", "/settings/email");
    await expect(secao.getByText(/^Envio liberado|E-mail em liberação/)).toHaveCount(0);
    await fotoEmail(page, foto, "canais-email-2-pendente");
  });

  await test.step("verificado: Verificado, o remetente e a linha do envio (B23)", async () => {
    email.dominio = dominio("verified");
    email.remetente = REMETENTE;
    email.envio = ENVIO.em_liberacao;
    await abrirCanais(page);
    await expect(secao.getByText("Situação: Verificado", { exact: true })).toBeVisible();
    await expect(secao.getByText("Loja Simulada", { exact: true })).toBeVisible();
    await expect(
      secao.getByText("E-mail em liberação: a equipe da Wolf confere o domínio e libera o envio."),
    ).toBeVisible();
    await expect(botaoEmail(page, "Configurar e-mail")).toBeVisible();
    await fotoEmail(page, foto, "canais-email-3-verificado-em-liberacao");

    email.envio = ENVIO.liberado;
    await abrirCanais(page);
    await expect(secao.getByText("Envio liberado · hoje 340 de 2.000")).toBeVisible();
    await fotoEmail(page, foto, "canais-email-4-verificado-liberado");
  });

  await test.step("erro de leitura: a frase e Tentar de novo; Instagram e WhatsApp de pé", async () => {
    email.erro = true;
    await abrirCanais(page);
    await expect(secao.getByRole("alert")).toContainText("Não foi possível ler o e-mail agora.");
    await expect(page.getByText("@conta_saudavel")).toBeVisible();
    await expect(page.getByRole("region", { name: "WhatsApp" })).toBeVisible();
    await fotoEmail(page, foto, "canais-email-5-erro");
    email.erro = false;
    email.dominio = null;
    await secao.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(secao.getByText("Nenhum domínio cadastrado.", { exact: true })).toBeVisible();
  });

  await test.step("o botão abre Configurações › E-mail", async () => {
    await botaoEmail(page, "Configurar e-mail").click();
    await expect(page).toHaveURL(/\/settings\/email$/);
  });
  expect(bloqueados).toEqual([]);
});

test("E-mail: todo papel vê o estado; Configurar e-mail só para o admin", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularContas(page, [SAUDAVEL]);

  for (const role of ["admin", "editor", "agent", "viewer"]) {
    await test.step(role, async () => {
      await simularPapel(page, role);
      email.dominio = dominio("verified");
      email.remetente = REMETENTE;
      email.envio = ENVIO.liberado;
      await abrirCanais(page);
      const secao = secaoEmail(page);
      await expect(secao.getByText("Situação: Verificado", { exact: true })).toBeVisible();
      await expect(secao.getByText("Envio liberado · hoje 340 de 2.000")).toBeVisible();
      const [sim, nao] =
        role === "admin"
          ? ["Configurar e-mail", "Ver configuração"]
          : ["Ver configuração", "Configurar e-mail"];
      await expect(botaoEmail(page, sim)).toHaveAttribute("href", "/settings/email");
      await expect(botaoEmail(page, nao)).toHaveCount(0);
      await fotoEmail(page, foto, `canais-email-6-${role}`);

      // Sem domínio também: o mesmo botão por papel.
      email.dominio = null;
      await abrirCanais(page);
      await expect(secao.getByText("Nenhum domínio cadastrado.", { exact: true })).toBeVisible();
      await expect(botaoEmail(page, sim)).toBeVisible();
      await expect(botaoEmail(page, nao)).toHaveCount(0);
      await page.unroute(/\/rest\/v1\/memberships\?/);
    });
  }
  expect(bloqueados).toEqual([]);
});

test("E-mail 390 px: o cartão cabe sem rolar na horizontal", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 390, height: 844 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularPapel(page, "admin");
  await simularContas(page, [SAUDAVEL]);
  email.dominio = {
    ...dominio("verified"),
    name: "campanhas.lojasimulada-de-nome-comprido.com.br",
  };
  email.remetente = REMETENTE;
  email.envio = ENVIO.em_liberacao;
  await abrirCanais(page);
  const secao = secaoEmail(page);
  await expect(secao.getByText("Situação: Verificado", { exact: true })).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(
    true,
  );
  // Nada da seção passa da borda direita da tela (o domínio comprido quebra a linha).
  expect(
    await secao.evaluate((el) =>
      [el, ...el.querySelectorAll("*")].every(
        (x) => x.getBoundingClientRect().right <= window.innerWidth + 0.5,
      ),
    ),
  ).toBe(true);
  await fotoEmail(page, foto, "canais-email-7-390");
  expect(bloqueados).toEqual([]);
});

// B42 (Manywolf docs/recados-front.md:1026-1033): empresa arquivada em Canais. O Reconectar do Instagram com o 403
// { error: "workspace_archived" } da mw-ig-oauth-start, o retorno ?ig=workspace_archived do callback e o cartão do
// E-mail com a email_send_status recusada pelo hint workspace_archived: "Esta empresa está arquivada." nos três.
test("B42 empresa arquivada: Reconectar do Instagram, retorno ?ig= e o cartão do E-mail", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simularPapel(page, "admin");
  await simularContas(page, [SAUDAVEL]);
  const ARQUIVADA = "Esta empresa está arquivada.";
  await page.route(/\/functions\/v1\/mw-ig-oauth-start/, (route) =>
    route.request().method() !== "POST"
      ? route.fallback()
      : route.fulfill({ status: 403, json: { error: "workspace_archived" } }),
  );

  await test.step("Reconectar: o texto da empresa arquivada, não o de permissão", async () => {
    await abrirCanais(page);
    await reconectar(page, "conta_saudavel").click();
    await expect(page.getByRole("alert").filter({ hasText: ARQUIVADA })).toBeVisible({
      timeout: 20_000,
    });
    await expect(
      page.getByText("Só administradores podem conectar contas do Instagram."),
    ).toHaveCount(0);
    await expect(page).toHaveURL(/\/settings\/channels$/);
  });

  await test.step("retorno do callback com ?ig=workspace_archived", async () => {
    await abrirCanais(page, "?ig=workspace_archived");
    await expect(page.getByRole("alert").filter({ hasText: ARQUIVADA })).toBeVisible();
    await expect(page).toHaveURL(/\/settings\/channels$/);
    await claroEEscuro(page, foto, "canais-b42-ig-arquivada");
  });

  await test.step("cartão do E-mail: a email_send_status recusada com o hint", async () => {
    email.dominio = dominio("verified");
    email.remetente = REMETENTE;
    await page.route(/\/rest\/v1\/rpc\/email_send_status/, (route) =>
      route.fulfill({
        status: 403,
        json: { code: "42501", message: ARQUIVADA, details: null, hint: "workspace_archived" },
      }),
    );
    await abrirCanais(page);
    const secao = secaoEmail(page);
    await expect(secao.getByRole("alert").filter({ hasText: ARQUIVADA })).toBeVisible({
      timeout: 20_000,
    });
    await expect(secao.getByText("Situação: Verificado", { exact: true })).toBeVisible();
  });
  expect(bloqueados).toEqual([]);
});
