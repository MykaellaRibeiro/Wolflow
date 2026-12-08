import { expect, test, type Page } from "@playwright/test";

import {
  WOLF_GESTAO,
  capturaDeFalhaSemDado,
  claroEEscuro,
  corpo,
  em390,
  entrar,
  soLeitura,
} from "./v1-apoio";

// #308 (R1): conectar conta do Instagram, limite de 3 contas e reconectar, em Configurações > Canais. Tudo simulado:
// as contas (ig_accounts), os números do WhatsApp (vazios) e a Edge mw-ig-oauth-start, que devolve a URL de
// autorização; a página do Instagram também é simulada, nenhuma chamada sai para a Meta.
capturaDeFalhaSemDado();

const AUTORIZAR = "https://www.instagram.com/oauth/authorize?client_id=simulado&state=teste";

const conta = (i: number, extra: Record<string, unknown> = {}) => ({
  id: `00000000-0000-4000-8000-00000000a${String(i).padStart(3, "0")}`,
  username: `loja_simulada_${i}`,
  name: `Loja simulada ${i}`,
  profile_picture_url: null,
  account_type: "BUSINESS",
  status: "connected",
  webhook_subscribed: true,
  token_expires_at: "2027-01-10T12:00:00.000Z",
  connected_at: `2026-10-0${i}T12:00:00.000Z`,
  ...extra,
});

async function canaisSimulados(page: Page) {
  const s = {
    contas: [] as Record<string, unknown>[],
    pedidos: [] as Record<string, unknown>[],
    oauth: null as { status: number; json: unknown } | null,
    instagram: [] as string[],
  };
  await page.route(/\/rest\/v1\/ig_accounts\?/, (route) => route.fulfill({ json: s.contas }));
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) => route.fulfill({ json: [] }));
  await page.route(/\/functions\/v1\/mw-ig-oauth-start/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    s.pedidos.push(corpo(route));
    return route.fulfill(s.oauth ?? { json: { url: AUTORIZAR } });
  });
  // A autorização no Instagram, simulada: o teste só confere que o navegador foi para lá.
  await page.route(/^https:\/\/www\.instagram\.com\//, (route) => {
    s.instagram.push(route.request().url());
    return route.fulfill({
      status: 200,
      contentType: "text/html; charset=utf-8",
      body: "<!doctype html><html><head><title>Instagram simulado</title></head><body><p>Autorização simulada</p></body></html>",
    });
  });
  return s;
}

test("Instagram: conectar, voltar conectada, limite de 3 contas e reconectar", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await canaisSimulados(page);
  const conectar = page.getByRole("button", { name: "Conectar Instagram" });

  await test.step("sem conta: vazio com o próximo passo e Conectar abre a autorização", async () => {
    await page.goto("/settings/channels");
    await expect(page.getByText("Conecte o Instagram para criar seu primeiro fluxo.")).toBeVisible({
      timeout: 30_000,
    });
    await claroEEscuro(page, foto, "ig-1-vazio");
    await conectar.click();
    await page.waitForURL(/^https:\/\/www\.instagram\.com\/oauth\/authorize/, { timeout: 30_000 });
    // A página do Instagram é a simulada: o pedido foi atendido aqui, nada saiu para a Meta.
    await expect.poll(() => s.instagram.length).toBe(1);
    expect(s.instagram[0]).toBe(AUTORIZAR);
    await expect(page).toHaveTitle("Instagram simulado");
    expect(s.pedidos).toEqual([{ workspace_id: WOLF_GESTAO }]);
  });

  await test.step("volta do Instagram: conectada, o próximo passo e o parâmetro sai da URL", async () => {
    s.contas = [conta(1)];
    await page.goto("/settings/channels?ig=connected");
    await expect(
      page.getByRole("status").filter({ hasText: "Conta do Instagram conectada." }),
    ).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("link", { name: "Criar meu primeiro fluxo" })).toHaveAttribute(
      "href",
      "/flows",
    );
    await expect(page).toHaveURL(/\/settings\/channels$/);
    await expect(page.getByText("1 de 3 · Limite de 3 contas conectadas.")).toBeVisible();
    await expect(conectar).toBeEnabled();
    await claroEEscuro(page, foto, "ig-2-conectada");
  });

  await test.step("3 contas: Conectar indisponível; desconectada não conta no limite", async () => {
    s.contas = [conta(1), conta(2), conta(3)];
    await page.goto("/settings/channels");
    await expect(page.getByText("3 de 3 · Limite de 3 contas conectadas.")).toBeVisible({
      timeout: 30_000,
    });
    await expect(conectar).toBeDisabled();
    await claroEEscuro(page, foto, "ig-3-limite");
    s.contas = [conta(1), conta(2), conta(3, { status: "disconnected" })];
    await page.goto("/settings/channels");
    await expect(page.getByText("2 de 3 · Limite de 3 contas conectadas.")).toBeVisible({
      timeout: 30_000,
    });
    await expect(conectar).toBeEnabled();
  });

  await test.step("4ª conta recusada pelo servidor: a mensagem do limite", async () => {
    s.contas = [conta(1), conta(2), conta(3)];
    await page.goto("/settings/channels?ig=limit_reached");
    await expect(page.getByRole("alert")).toHaveText(
      "Este workspace já tem 3 contas do Instagram conectadas.",
      { timeout: 30_000 },
    );
    await expect(page).toHaveURL(/\/settings\/channels$/);
  });

  await test.step("reconectar: a mesma Edge e o navegador vai para a autorização", async () => {
    s.contas = [conta(1, { status: "needs_reconnect", webhook_subscribed: false })];
    await page.goto("/settings/channels");
    await expect(page.getByText("Precisa reconectar")).toBeVisible({ timeout: 30_000 });
    await expect(
      page.getByText(
        "Esta conta não está recebendo eventos do Instagram. Reconecte para voltar a receber.",
      ),
    ).toBeVisible();
    const antes = s.pedidos.length;
    await page.getByRole("button", { name: "Reconectar @loja_simulada_1" }).click();
    await page.waitForURL(/^https:\/\/www\.instagram\.com\/oauth\/authorize/, { timeout: 30_000 });
    await expect(page).toHaveTitle("Instagram simulado");
    expect(s.pedidos.slice(antes)).toEqual([{ workspace_id: WOLF_GESTAO }]);
  });

  await test.step("Edge recusa (403): a mensagem junto do botão e o botão volta", async () => {
    s.contas = [conta(1)];
    s.oauth = { status: 403, json: { error: "forbidden" } };
    await page.goto("/settings/channels");
    await conectar.click({ timeout: 30_000 });
    await expect(page.getByRole("alert")).toHaveText(
      "Só administradores podem conectar contas do Instagram.",
    );
    await expect(conectar).toBeEnabled();
    await expect(page).toHaveURL(/\/settings\/channels$/);
    await claroEEscuro(page, foto, "ig-4-recusado");
    s.oauth = null;
  });

  await test.step("390 px", async () => {
    s.contas = [conta(1), conta(2)];
    await page.goto("/settings/channels");
    await expect(page.getByText("2 de 3 · Limite de 3 contas conectadas.")).toBeVisible({
      timeout: 30_000,
    });
    await em390(page, foto, "ig-5-390");
  });
  expect(bloqueados).toEqual([]);
});
