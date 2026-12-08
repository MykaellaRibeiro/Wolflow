import { expect, test, type Locator, type Page } from "@playwright/test";

// Prova da B4.2i (Manywolf docs/recados-front.md:537-550) e do QR do WhatsApp simulado (R6, #312) em Configurações ›
// Canais. Número desconectado com status_reason instance_missing mostra "Leia o QR Code de novo para reconectar." e o
// Reconectar de sempre; o clique abre o QR (mw-wa-connect simulada, sem chamada real) e a janela acompanha até o número
// conectado. Login real no Wolf Gestão, só leitura: os números e a Edge são simulados por page.route. Claro, escuro e
// 390 px. Caso real: o estado de hoje dos números do Wolf Gestão (só status e motivo, sem telefone).
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const SUMIU = "00000000-0000-4000-8000-00000000b001";
const CONECTADO = "00000000-0000-4000-8000-00000000b002";
const TEXTO = "Leia o QR Code de novo para reconectar.";
// PNG de 1 x 1 px: o QR simulado.
const QR =
  "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=";

async function preencher(campo: Locator, valor: string) {
  await campo.evaluate((el, v) => {
    const input = el as HTMLInputElement;
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(input, v);
    input.dispatchEvent(new Event("input", { bubbles: true }));
  }, valor);
}
const rodape = (page: Page) => page.locator("aside div.mt-auto.border-t");
// O Instagram não é simulado aqui: os cartões das contas reais (@, nome e foto) saem cobertos (#329).
const contasInstagram = (page: Page) => page.locator("main li").filter({ hasText: "@" });
// Cartões dos números de WhatsApp (no caso real, telefone e nome do perfil).
const numerosWhatsApp = (page: Page) =>
  page.getByRole("region", { name: "WhatsApp" }).getByRole("listitem");

test.afterEach(async ({ page }, testInfo) => {
  if (testInfo.status === testInfo.expectedStatus) return;
  try {
    for (const id of ["#email", "#senha"]) {
      const campo = page.locator(id);
      if (await campo.count()) await preencher(campo, "");
    }
    const caminho = testInfo.outputPath("falha-sanitizada.png");
    // Falha também no caso real: cartões de número e de conta cobertos (#329).
    await page.screenshot({
      path: caminho,
      fullPage: true,
      mask: [rodape(page), contasInstagram(page), numerosWhatsApp(page)],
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
    // email_send_status (B23) só lê, por POST: a seção E-mail de Canais passa (como em campanhas-email.spec.ts).
    if (new URL(req.url()).pathname.endsWith("/rpc/email_send_status")) return route.fallback();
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

async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string, alvo?: Locator) {
  const tirar = (caminho: string) =>
    alvo
      ? alvo.screenshot({ path: caminho })
      : page.screenshot({ path: caminho, mask: [rodape(page), contasInstagram(page)] });
  await tirar(foto(`${nome}-claro`));
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await semTransicao(page);
  await tirar(foto(`${nome}-escuro`));
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await semTransicao(page);
}

const numero = (id: string, status: string, status_reason: string | null, extra = {}) => ({
  id,
  workspace_id: WOLF_GESTAO,
  provider: "evolution",
  phone: id === SUMIU ? "5511912345678" : "5511987654321",
  profile_name: id === SUMIU ? "Mentoria Wolf" : "Lançamentos Wolf",
  status,
  status_reason,
  connected_at: status === "connected" ? "2026-11-02T13:00:00.000Z" : null,
  private_send_risk_accepted_at: null,
  private_send_risk_accepted_by: null,
  private_send_risk_terms_version: null,
  created_at: "2026-10-20T12:00:00.000Z",
  updated_at: "2026-11-09T09:00:00.000Z",
  ...extra,
});

const cartao = (page: Page, nome: string) =>
  page.getByRole("region", { name: "WhatsApp" }).getByRole("listitem").filter({ hasText: nome });

test("B4.2i: número fora do servidor mostra o texto, Reconectar abre o QR e acompanha até conectar", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);

  let sumiu = numero(SUMIU, "disconnected", "instance_missing");
  const conectado = numero(CONECTADO, "connected", null);
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) => {
    const id = new URL(route.request().url()).searchParams.get("id");
    const todos = [sumiu, conectado];
    return route.fulfill({
      json: id?.startsWith("eq.") ? todos.filter((n) => n.id === id.slice(3)) : todos,
    });
  });
  const pedidos: unknown[] = [];
  await page.route(/\/functions\/v1\/mw-wa-connect/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    pedidos.push(route.request().postDataJSON());
    sumiu = numero(SUMIU, "pending_qr", null);
    return route.fulfill({ json: { wa_account_id: SUMIU, status: "pending_qr", qr: QR } });
  });

  await test.step("número com instance_missing: Desconectado, o texto e o Reconectar", async () => {
    await page.goto("/settings/channels");
    const c = cartao(page, "Mentoria Wolf");
    await expect(c.getByText(TEXTO, { exact: true })).toBeVisible({ timeout: 30_000 });
    await expect(c.getByText("Situação: Desconectado", { exact: true })).toBeVisible();
    await expect(c.getByRole("button", { name: "Reconectar Mentoria Wolf" })).toBeEnabled();
    await claroEEscuro(page, foto, "wa-1-instance-missing");
    await claroEEscuro(page, foto, "wa-1-instance-missing-cartao", c);
  });

  await test.step("número conectado não mostra o texto", async () => {
    const c = cartao(page, "Lançamentos Wolf");
    await expect(c.getByText("Situação: Conectado", { exact: true })).toBeVisible();
    await expect(c.getByText(TEXTO)).toHaveCount(0);
    await expect(c.getByRole("button", { name: /^Reconectar/ })).toHaveCount(0);
  });

  await test.step("390 px", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.waitForTimeout(300);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await cartao(page, "Mentoria Wolf").scrollIntoViewIfNeeded();
    await expect(cartao(page, "Mentoria Wolf").getByText(TEXTO, { exact: true })).toBeVisible();
    await claroEEscuro(page, foto, "wa-2-instance-missing-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("Reconectar abre o QR pela mw-wa-connect simulada", async () => {
    await cartao(page, "Mentoria Wolf")
      .getByRole("button", { name: "Reconectar Mentoria Wolf" })
      .click();
    const janela = page.getByRole("alertdialog", { name: "Conectar número de WhatsApp" });
    await expect(janela).toBeVisible({ timeout: 30_000 });
    await expect(
      janela.getByRole("img", { name: "QR Code para conectar o WhatsApp" }),
    ).toBeVisible();
    expect(pedidos).toEqual([
      { action: "connect", workspace_id: WOLF_GESTAO, wa_account_id: SUMIU },
    ]);
    await claroEEscuro(page, foto, "wa-3-qr");
  });

  await test.step("a janela acompanha até o número conectado", async () => {
    sumiu = numero(SUMIU, "connected", null);
    await expect(page.getByRole("alertdialog")).toHaveCount(0, { timeout: 30_000 });
    await expect(page.getByRole("status").filter({ hasText: "Número conectado." })).toBeVisible();
    await expect(
      cartao(page, "Mentoria Wolf").getByText("Situação: Conectado", { exact: true }),
    ).toBeVisible();
    await expect(cartao(page, "Mentoria Wolf").getByText(TEXTO)).toHaveCount(0);
    expect(pedidos).toHaveLength(1);
  });
  expect(bloqueados).toEqual([]);
});

test("B4.2i: motivo desconhecido cai no texto genérico do desconectado", async ({ page }) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) =>
    route.fulfill({ json: [numero(SUMIU, "disconnected", "motivo_que_ainda_nao_existe")] }),
  );
  await page.goto("/settings/channels");
  const c = cartao(page, "Mentoria Wolf");
  await expect(
    c.getByText("Desconectado. Leia o QR Code de novo para reconectar.", { exact: true }),
  ).toBeVisible({ timeout: 30_000 });
  await expect(c.getByText("motivo_que_ainda_nao_existe")).toHaveCount(0);
  await expect(c.getByRole("button", { name: "Reconectar Mentoria Wolf" })).toBeEnabled();
  expect(bloqueados).toEqual([]);
});

// Sem captura: a tela mostra o nome e o telefone reais do número (CartaoNumero.tsx:84-89); a prova é a contagem e o
// texto por role, e o log leva só status e motivo.
test("real: estado de hoje dos números do Wolf Gestão (só leitura)", async ({ page }) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const resposta = page.waitForResponse(
    (r) => r.url().includes("/rest/v1/wa_accounts?") && r.request().method() === "GET",
  );
  await page.goto("/settings/channels");
  const r = await resposta;
  expect(r.status()).toBe(200);
  const reais = (await r.json()) as { status: string; status_reason: string | null }[];
  console.log(
    `números reais do Wolf Gestão: ${JSON.stringify(reais.map((n) => ({ status: n.status, motivo: n.status_reason })))}`,
  );
  const secao = page.getByRole("region", { name: "WhatsApp" });
  await expect(secao.getByRole("listitem")).toHaveCount(reais.length, { timeout: 30_000 });
  const sumidos = reais.filter(
    (n) => n.status === "disconnected" && n.status_reason === "instance_missing",
  );
  if (sumidos.length) {
    await expect(secao.getByText(TEXTO, { exact: true })).toHaveCount(sumidos.length);
  }
  expect(bloqueados).toEqual([]);
});

// B42 (Manywolf docs/recados-front.md:1029-1030): a mw-wa-connect recusa a empresa arquivada com 403 { error, codigo:
// "workspace_archived" }; o texto aparece como veio (não o texto padrão).
test("B42 empresa arquivada: Reconectar com o 403 da mw-wa-connect mostra o texto como veio", async ({
  page,
}) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const sumiu = numero(SUMIU, "disconnected", "instance_missing");
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) => route.fulfill({ json: [sumiu] }));
  // A seção E-mail de Canais lê a email_send_status por POST: aqui, simulada (o guarda só deixa GET).
  await page.route(/\/rest\/v1\/rpc\/email_send_status/, (route) =>
    route.fulfill({ json: { liberado: true, teto_hoje: 100, usado_hoje: 0, motivo: null } }),
  );
  await page.route(/\/functions\/v1\/mw-wa-connect/, (route) =>
    route.request().method() === "OPTIONS"
      ? route.fallback()
      : route.fulfill({
          status: 403,
          json: { error: "Esta empresa está arquivada.", codigo: "workspace_archived" },
        }),
  );
  await page.goto("/settings/channels");
  const c = cartao(page, "Mentoria Wolf");
  await c.getByRole("button", { name: "Reconectar Mentoria Wolf" }).click({ timeout: 30_000 });
  await expect(page.getByText("Esta empresa está arquivada.", { exact: true })).toBeVisible({
    timeout: 20_000,
  });
  await expect(
    page.getByText("Não deu para concluir agora. Tente de novo em instantes."),
  ).toHaveCount(0);
  expect(bloqueados).toEqual([]);
});
