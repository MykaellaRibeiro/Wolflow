import { expect, type Page } from "@playwright/test";

// #307: depois de um goto, a tela só vale com o workspace ativo carregado. Na barra lateral, o esqueleto dá lugar ao
// seletor com o nome do workspace (src/components/layout/AppShell.tsx:263 e WorkspaceSwitcher.tsx:107); abaixo de md a
// barra fica escondida e o nome aparece no título da trilha do topo (AppShell.tsx:227). A espera explícita fica só
// aqui: o timeout global e o das asserções seguintes não mudam.
export async function esperarWorkspace(page: Page, nome = "Wolf Gestão") {
  const escapado = nome.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  await expect(page.locator("header").getByTitle(new RegExp(`^${escapado}( / |$)`))).toBeVisible({
    timeout: 30_000,
  });
  if ((page.viewportSize()?.width ?? 1440) >= 768) {
    await expect(page.getByRole("complementary").getByText(nome, { exact: true })).toBeVisible({
      timeout: 30_000,
    });
  }
}
