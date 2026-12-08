import { expect, test, type Locator, type Page } from "@playwright/test";

// Login com e-mail e senha do ambiente; só lê. As credenciais não vão para log, relatório nem screenshot:
// o fill do Playwright grava o valor no título do passo ('Fill "{value}"'), então o campo é preenchido por evaluate
// (passo "Evaluate", sem argumentos) com o setter nativo e o evento input que o React escuta.
async function preencher(campo: Locator, valor: string) {
  await campo.evaluate((el, v) => {
    const input = el as HTMLInputElement;
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(input, v);
    input.dispatchEvent(new Event("input", { bubbles: true }));
  }, valor);
}

// O rodapé do menu mostra o e-mail da sessão.
const rodape = (page: Page) => page.locator("aside div.mt-auto.border-t");

async function limparLogin(page: Page) {
  for (const id of ["#email", "#senha"]) {
    const campo = page.locator(id);
    if (await campo.count()) await preencher(campo, "");
  }
}

// Falha: o screenshot automático está desligado na config. Aqui os campos do login são limpos, a captura sai com o
// rodapé coberto e só ela é anexada; depois a página vai para about:blank, para que nada da tela chegue aos anexos
// que o Playwright gera ao fechar o contexto.
test.afterEach(async ({ page }, testInfo) => {
  if (testInfo.status === testInfo.expectedStatus) return;
  try {
    await limparLogin(page);
    const caminho = testInfo.outputPath("falha-sanitizada.png");
    await page.screenshot({ path: caminho, fullPage: true, mask: [rodape(page)] });
    await testInfo.attach("falha-sanitizada", { path: caminho, contentType: "image/png" });
  } finally {
    await page.goto("about:blank").catch(() => {});
  }
});

test("login entra e mostra o workspace", async ({ page }, testInfo) => {
  const email = process.env["WOLFLOW_EMAIL"];
  const senha = process.env["WOLFLOW_SENHA"];
  if (!email || !senha) throw new Error("Defina WOLFLOW_EMAIL e WOLFLOW_SENHA.");

  await page.goto("/login");
  const entrar = page.getByRole("button", { name: "Entrar", exact: true });
  await expect(entrar).toBeEnabled({ timeout: 60_000 });
  await preencher(page.locator("#email"), email);
  await preencher(page.locator("#senha"), senha);
  await entrar.click();

  await expect(page).not.toHaveURL(/\/login/, { timeout: 30_000 });
  // B38 (fix 19/11): login @wolfgestao.com ainda não verificado como equipe entra no app com a faixa "Confirme seu
  // e-mail..." no topo, sem bloquear. O teste segue o estado real da conta (is_wolf_staff, só leitura); o e-mail não sai
  // no log.
  const wolf = /@wolfgestao\.com$/i.test(email.trim());
  const equipe =
    wolf &&
    (await page.evaluate(async () => {
      const api = await import("/src/lib/api.ts");
      return api.isWolfStaff();
    }));
  const faixa = page
    .getByRole("status")
    .filter({ hasText: "Confirme seu e-mail para usar as funções da equipe Wolf." });
  await expect(page.getByRole("navigation", { name: "Principal" })).toBeVisible({
    timeout: 30_000,
  });
  if (wolf && !equipe) {
    await expect(faixa).toBeVisible();
    await expect(page.getByRole("button", { name: "Confirmar agora" })).toBeVisible();
    console.log("conta de teste da equipe Wolf ainda não verificada: entrou no app com a faixa");
  } else {
    await expect(faixa).toHaveCount(0);
  }
  // Seletor de workspace no menu lateral, pelo nome acessível (como no isolamento.spec.ts): sigla, nome do workspace e
  // papel. Com o nome vazio sobraria só o papel, que não casa (a regex pede algo antes dele). O nome não vai para o
  // console: o erro mostra só a regex.
  const seletor = page
    .locator("aside")
    .getByRole("button", { name: /^\s*\S.*(Admin|Editor|Atendente|Leitor|DONO|EQUIPE WOLF)\s*$/ })
    .first();
  await expect(seletor).toBeVisible({ timeout: 30_000 });

  await page.screenshot({
    path: testInfo.outputPath("depois-do-login.png"),
    fullPage: true,
    mask: [rodape(page)],
  });
});
