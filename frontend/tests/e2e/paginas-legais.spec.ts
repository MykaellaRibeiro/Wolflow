import { expect, test, type Page } from "@playwright/test";

// Páginas legais públicas (/privacidade, /termos, /exclusao-de-dados): abrem sem login, fora do layout do app, com o
// título da aba, os links entre elas no rodapé e sem rolagem lateral em 390 px. Sem sessão e sem chamada ao Supabase
// (qualquer pedido ao Supabase é anotado e barrado).
const PAGINAS = [
  {
    caminho: "/privacidade",
    titulo: "Política de Privacidade do WolFlow",
    aba: "Política de Privacidade · WolFlow",
    link: "Privacidade",
  },
  {
    caminho: "/termos",
    titulo: "Termos de Uso do WolFlow",
    aba: "Termos de Uso · WolFlow",
    link: "Termos de uso",
  },
  {
    caminho: "/exclusao-de-dados",
    titulo: "Exclusão de dados",
    aba: "Exclusão de dados · WolFlow",
    link: "Exclusão de dados",
  },
] as const;

async function semSupabase(page: Page) {
  const pedidos: string[] = [];
  await page.context().route(/supabase\.co\//, (route) => {
    pedidos.push(`${route.request().method()} ${new URL(route.request().url()).pathname}`);
    return route.abort("blockedbyclient");
  });
  return pedidos;
}

const rodape = (page: Page) => page.getByRole("navigation", { name: "Páginas legais" });

test("páginas legais: abrem sem login, título, aba e links entre elas", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const pedidos = await semSupabase(page);

  for (const p of PAGINAS) {
    await test.step(p.caminho, async () => {
      await page.goto(p.caminho);
      await expect(page.getByRole("heading", { level: 1, name: p.titulo })).toBeVisible({
        timeout: 30_000,
      });
      await expect(page).toHaveURL(new RegExp(`${p.caminho}$`));
      await expect(page).toHaveTitle(p.aba);
      // Fora do layout do app: sem o menu lateral nem o campo de login.
      await expect(page.getByRole("navigation", { name: "Principal" })).toHaveCount(0);
      await expect(page.locator("#senha")).toHaveCount(0);
      await expect(page.getByText("English summary:")).toBeVisible();
      await expect(rodape(page).getByRole("link")).toHaveText(PAGINAS.map((x) => x.link));
      await page.screenshot({
        path: testInfo.outputPath(`legal${p.caminho.replace(/\//g, "-")}.png`),
        fullPage: true,
      });
    });
  }

  await test.step("os links do rodapé levam às outras páginas", async () => {
    await page.goto("/privacidade");
    await rodape(page).getByRole("link", { name: "Termos de uso" }).click();
    await expect(
      page.getByRole("heading", { level: 1, name: "Termos de Uso do WolFlow" }),
    ).toBeVisible();
    await rodape(page).getByRole("link", { name: "Exclusão de dados" }).click();
    await expect(page.getByRole("heading", { level: 1, name: "Exclusão de dados" })).toBeVisible();
    await rodape(page).getByRole("link", { name: "Privacidade" }).click();
    await expect(
      page.getByRole("heading", { level: 1, name: "Política de Privacidade do WolFlow" }),
    ).toBeVisible();
    // A política também leva à exclusão de dados pelo texto, e todas têm o e-mail de contato.
    await page.locator("main").getByRole("link", { name: "exclusão de dados" }).click();
    await expect(page).toHaveURL(/\/exclusao-de-dados$/);
    await expect(
      page.locator("main").getByRole("link", { name: "contato@wolfgestao.com" }).first(),
    ).toHaveAttribute("href", "mailto:contato@wolfgestao.com");
  });

  expect(pedidos).toEqual([]);
});

test("páginas legais: 390 px sem rolagem lateral e sempre no tema claro", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 390, height: 844 });
  await page.emulateMedia({ colorScheme: "dark" });
  const pedidos = await semSupabase(page);

  for (const p of PAGINAS) {
    await page.goto(p.caminho);
    await expect(page.getByRole("heading", { level: 1, name: p.titulo })).toBeVisible({
      timeout: 30_000,
    });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    // Com o sistema escuro, o fundo continua o do tema claro.
    expect(
      await page.evaluate(
        () => getComputedStyle(document.querySelector("main")!.parentElement!).colorScheme,
      ),
    ).toBe("light");
    await page.screenshot({
      path: testInfo.outputPath(`legal-390${p.caminho.replace(/\//g, "-")}.png`),
      fullPage: true,
    });
  }
  expect(pedidos).toEqual([]);
});
