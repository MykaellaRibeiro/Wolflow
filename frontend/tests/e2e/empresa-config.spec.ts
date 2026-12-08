import { expect, test, type Page } from "@playwright/test";

import {
  WOLF_GESTAO,
  capturaDeFalhaSemDado,
  claroEEscuro,
  corpo,
  em390,
  entrar,
  erroPg,
  soLeitura,
} from "./v1-apoio";

// B38 item 3 (Manywolf docs/recados-front.md:845-901): Configurações › Empresa, só para a equipe Wolf. Renomear
// (workspace_rename) e arquivar (workspace_archive) com a confirmação. Tudo simulado: o login é real; a is_wolf_staff e
// as duas RPCs respondem pelo mock; nenhuma escrita real (soLeitura). O e-mail da sessão vira um fictício.
capturaDeFalhaSemDado();

const menu = (page: Page) => page.getByRole("navigation", { name: "Principal" });
const itemEmpresa = (page: Page) => menu(page).getByRole("link", { name: "Empresa", exact: true });
const TEXTO_ARQUIVAR =
  "Tudo para: campanhas, grupos automáticos, fluxos e e-mails. Dá para restaurar depois, mas nada volta a rodar sozinho.";

// O e-mail da sessão vira o fictício (@wolfgestao.com ou outro domínio): só o user.email da resposta do login muda.
async function entrarComo(page: Page, email: string) {
  await page.route(/\/auth\/v1\/token\?grant_type=password/, async (route) => {
    const r = await route.fetch();
    const json = (await r.json()) as { user?: Record<string, unknown> };
    if (json.user) json.user = { ...json.user, email };
    await route.fulfill({ response: r, json });
  });
  await entrar(page);
}

type Resposta = { status?: number; json: unknown };
async function simular(page: Page) {
  const s = {
    renomeados: [] as Record<string, unknown>[],
    arquivados: [] as Record<string, unknown>[],
    renomear: (c: Record<string, unknown>): Resposta => ({
      json: { id: c["p_id"], name: c["p_name"] },
    }),
    arquivar: (c: Record<string, unknown>): Resposta => ({
      json: {
        id: c["p_id"],
        archived_at: "2026-11-19T15:00:00Z",
        ja_arquivada: false,
        pausados: {
          wa_disparos: 0,
          wa_campanhas: 1,
          grupos_automaticos: 2,
          email_campanhas: 0,
          fluxos: 1,
          execucoes: 0,
          mensagens: 0,
          respostas_publicas: 0,
        },
      },
    }),
  };
  await page.route(/\/rest\/v1\/rpc\/is_wolf_staff/, (route) => route.fulfill({ json: true }));
  await page.route(/\/rest\/v1\/rpc\/workspace_rename$/, async (route) => {
    const c = corpo(route);
    s.renomeados.push(c);
    await new Promise((r) => setTimeout(r, 400));
    const r = s.renomear(c);
    return route.fulfill({ status: r.status ?? 200, json: r.json });
  });
  await page.route(/\/rest\/v1\/rpc\/workspace_archive$/, async (route) => {
    const c = corpo(route);
    s.arquivados.push(c);
    await new Promise((r) => setTimeout(r, 400));
    const r = s.arquivar(c);
    return route.fulfill({ status: r.status ?? 200, json: r.json });
  });
  return s;
}

const abrir = async (page: Page) => {
  await page.goto("/settings/company");
  await expect(page.getByRole("heading", { name: "Empresa", level: 1 })).toBeVisible({
    timeout: 30_000,
  });
};

test("fora da equipe: sem o item no menu e a página diz que é só para a equipe", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  // email_send_status é leitura (a faixa do envio), chamada por POST na tela de chegada.
  const bloqueados = await soLeitura(page, ["email_send_status"]);
  let perguntas = 0;
  await page.route(/\/rest\/v1\/rpc\/is_wolf_staff/, (route) => {
    perguntas += 1;
    return route.fulfill({ json: false });
  });
  await entrarComo(page, "cliente.ficticio@exemplo.com.br");
  await abrir(page);
  await expect(page.getByText("Acesso só para a equipe Wolf.")).toBeVisible();
  await expect(itemEmpresa(page)).toHaveCount(0);
  await expect(page.getByLabel("Nome", { exact: true })).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Arquivar empresa" })).toHaveCount(0);
  // Outro domínio nem pergunta ao banco.
  expect(perguntas).toBe(0);
  await claroEEscuro(page, foto, "empresa-1-fora-da-equipe");
  expect(bloqueados).toEqual([]);
});

test("equipe: item no menu, renomear (validação, clique duplo, erros) e arquivar (Cancelar, recusas, clique duplo, raiz); 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  // email_send_status é leitura (a faixa do envio), chamada por POST na tela de chegada.
  const bloqueados = await soLeitura(page, ["email_send_status"]);
  const s = await simular(page);
  await entrarComo(page, "equipe.ficticia@wolfgestao.com");
  const nome = page.getByLabel("Nome", { exact: true });
  const salvar = page.getByRole("button", { name: /^(Salvar nome|Salvando…)$/ });

  await test.step("o item Empresa em Configurações leva à página com o nome da empresa", async () => {
    await page.goto("/settings/channels");
    await expect(itemEmpresa(page)).toBeVisible({ timeout: 30_000 });
    await itemEmpresa(page).click();
    await expect(page).toHaveURL(/\/settings\/company$/);
    await expect(page.getByRole("heading", { name: "Empresa", level: 1 })).toBeVisible();
    await expect(nome).toHaveValue("Wolf Gestão", { timeout: 30_000 });
    await expect(salvar).toBeDisabled();
    await claroEEscuro(page, foto, "empresa-2-pagina");
  });

  await test.step("renomear: vazio desliga com a frase; até 80; clique duplo manda um", async () => {
    await nome.fill("   ");
    await expect(page.getByText("O nome da empresa deve ter de 1 a 80 caracteres.")).toBeVisible();
    await expect(salvar).toBeDisabled();
    await nome.fill("x".repeat(90));
    await expect(nome).toHaveValue("x".repeat(80));
    await expect(page.getByText("80/80")).toBeVisible();
    await nome.fill("  Wolf Gestão Matriz  ");
    await salvar.dblclick();
    await expect(page.getByRole("button", { name: "Salvando…" })).toBeVisible();
    await expect(page.getByRole("status").filter({ hasText: "Nome salvo." })).toBeVisible();
    expect(s.renomeados).toEqual([{ p_id: WOLF_GESTAO, p_name: "Wolf Gestão Matriz" }]);
    await expect(nome).toHaveValue("Wolf Gestão Matriz");
  });

  for (const [r, texto] of [
    [
      erroPg(409, "23505", "Já existe uma empresa ativa com esse nome."),
      "Já existe uma empresa ativa com esse nome.",
    ],
    [erroPg(404, "P0002", "Empresa não encontrada."), "Empresa não encontrada."],
    [erroPg(403, "42501", ""), "Não foi possível concluir agora. Tente de novo em instantes."],
  ] as const) {
    await test.step(`renomear recusado: ${texto}`, async () => {
      s.renomear = () => r;
      await nome.fill(`Outro nome ${s.renomeados.length}`);
      await salvar.click();
      await expect(page.getByRole("alert")).toHaveText(texto);
    });
  }

  const confirmacao = page.getByRole("alertdialog", { name: "Arquivar Wolf Gestão?" });
  await test.step("arquivar: a confirmação com o texto; Cancelar não chama", async () => {
    await abrir(page);
    await page.getByRole("button", { name: "Arquivar empresa" }).click();
    await expect(confirmacao).toBeVisible();
    await expect(confirmacao.getByText(TEXTO_ARQUIVAR, { exact: true })).toBeVisible();
    await claroEEscuro(page, foto, "empresa-3-confirmacao");
    await confirmacao.getByRole("button", { name: "Cancelar" }).click();
    await expect(confirmacao).toHaveCount(0);
    expect(s.arquivados).toHaveLength(0);
  });

  for (const [r, texto] of [
    [erroPg(404, "P0002", "Empresa não encontrada."), "Empresa não encontrada."],
    [erroPg(403, "42501", "Acesso só para a equipe Wolf."), "Acesso só para a equipe Wolf."],
    [erroPg(500, "XX000", ""), "Não foi possível concluir agora. Tente de novo em instantes."],
  ] as const) {
    await test.step(`arquivar recusado dentro da confirmação: ${texto}`, async () => {
      s.arquivar = () => r;
      await page.getByRole("button", { name: "Arquivar empresa" }).click();
      await confirmacao.getByRole("button", { name: "Arquivar", exact: true }).click();
      await expect(confirmacao.getByRole("alert")).toHaveText(texto);
      await expect(confirmacao).toBeVisible();
      await page.keyboard.press("Escape");
      await expect(confirmacao).toHaveCount(0);
    });
  }

  await test.step("390 px: a página e a confirmação sem rolagem lateral", async () => {
    await em390(page, foto, "empresa-4-390");
    await page.setViewportSize({ width: 390, height: 844 });
    await page.getByRole("button", { name: "Arquivar empresa" }).click();
    await expect(confirmacao).toBeVisible();
    expect((await confirmacao.boundingBox())!.width).toBeLessThanOrEqual(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "empresa-5-confirmacao-390");
    await page.keyboard.press("Escape");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("arquivar: clique duplo manda um e o app vai para a raiz", async () => {
    s.arquivar = (c) => ({ json: { id: c["p_id"], archived_at: "2026-11-19T15:00:00Z" } });
    const antes = s.arquivados.length;
    await page.getByRole("button", { name: "Arquivar empresa" }).click();
    await confirmacao.getByRole("button", { name: "Arquivar", exact: true }).dblclick();
    await expect(page).not.toHaveURL(/\/settings\/company/, { timeout: 30_000 });
    expect(s.arquivados.length - antes).toBe(1);
    expect(s.arquivados.at(-1)).toEqual({ p_id: WOLF_GESTAO });
  });

  expect(bloqueados).toEqual([]);
});
