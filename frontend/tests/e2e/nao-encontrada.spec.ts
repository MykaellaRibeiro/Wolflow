import { expect, test, type Page } from "@playwright/test";

// Página de não encontrada (__root.tsx, NotFoundComponent): um endereço que não existe mostra "Página não encontrada."
// com o próximo passo e o link para o Painel. Sem login e sem chamada ao banco. Claro, escuro e 390 px.

// Claro e escuro sem espera fixa: a captura termina as transições do tema (animations: "disabled").
async function temas(page: Page, foto: (n: string) => string, nome: string) {
  for (const escuro of [false, true]) {
    await page.evaluate((e) => document.documentElement.classList.toggle("dark", e), escuro);
    await page.screenshot({
      path: foto(`${nome}-${escuro ? "escuro" : "claro"}`),
      animations: "disabled",
    });
  }
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
}

test("rota inexistente: Página não encontrada. com o link para o Painel; 390 px", async ({
  page,
}, testInfo) => {
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.goto("/endereco-que-nao-existe");

  await test.step("o texto em português e o link para /dashboard", async () => {
    await expect(
      page.getByRole("heading", { level: 1, name: "Página não encontrada." }),
    ).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByText("Volte para o Painel.")).toBeVisible();
    await expect(page.getByRole("link", { name: "Painel" })).toHaveAttribute("href", "/dashboard");
    await expect(page.getByText(/page not found|go home/i)).toHaveCount(0);
    await temas(page, foto, "nao-encontrada-desktop");
  });

  await test.step("390 px: cabe sem rolar na horizontal", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect(page.getByRole("link", { name: "Painel" })).toBeVisible();
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await temas(page, foto, "nao-encontrada-390");
  });
});
