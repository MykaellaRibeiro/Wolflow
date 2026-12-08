import { createHash } from "node:crypto";

import { expect, test } from "@playwright/test";

import {
  WOLF_GESTAO,
  capturaDeFalhaSemDado,
  claroEEscuro,
  em390,
  entrar,
  soLeitura,
} from "./v1-apoio";

// #314 (R15): importar CSV de contatos. Mapear colunas, prévia de 10 linhas, consentimento obrigatório (origem e
// confirmação do termo), importar (gravação pelo /commit com a versão e o sha256 do termo) e o resumo com importados,
// ignorados e a planilha das linhas ignoradas. Tudo simulado: a Edge mw-contact-import (preview, commit e errors), o
// termo de consentimento e a lista de contatos (vazia). Os contatos do arquivo são fictícios.
capturaDeFalhaSemDado();

const IMPORTACAO = "00000000-0000-4000-8000-0000000000c1";
const TERMO = {
  version: "v3",
  body: "Confirmo que estes contatos autorizaram receber e-mails da empresa e que posso comprovar a autorização.",
};
const linhas = Array.from({ length: 12 }, (_, i) => [
  `pessoa${i + 1}@exemplo.com.br`,
  `Pessoa ${i + 1}`,
]);
const RELATORIO = {
  status: "done",
  total_rows: 12,
  processed_rows: 12,
  created: 9,
  updated: 1,
  new_tags: ["lancamento-outubro"],
  ignored: { email_invalid: 1, duplicate_in_file: 1 },
  warnings: { phone_invalid: 1 },
};

test("importar CSV: colunas, prévia de 10, consentimento obrigatório, importar e resumo", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page, ["contacts_list"]);
  await entrar(page);
  const s = {
    commits: [] as Record<string, unknown>[],
    erros: [] as Record<string, unknown>[],
    workspaces: [] as (string | null)[],
  };
  await page.route(/\/rest\/v1\/rpc\/contacts_list/, (route) =>
    route.fulfill({ json: { items: [], next_cursor: null } }),
  );
  await page.route(/\/rest\/v1\/consent_terms\?/, (route) => route.fulfill({ json: [TERMO] }));
  await page.route(/\/functions\/v1\/mw-contact-import\//, (route) => {
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fallback();
    const url = new URL(req.url());
    s.workspaces.push(url.searchParams.get("workspace_id"));
    const acao = url.pathname.split("/").pop();
    if (acao === "preview") {
      const corpo = req.postDataBuffer()?.toString("utf8") ?? "";
      if (!corpo.includes('name="mapping"')) {
        return route.fulfill({
          json: { headers: ["email", "nome"], total_rows: 12, sample: linhas.slice(0, 5) },
        });
      }
      return route.fulfill({
        json: {
          import_id: IMPORTACAO,
          headers: ["email", "nome"],
          total_rows: 12,
          valid: 10,
          invalid: { email_invalid: 1, duplicate_in_file: 1 },
          warnings: { phone_invalid: 1 },
          sample: linhas
            .slice(0, 10)
            .map(([email, name], i) => ({ line: i + 2, ignored: null, email, name })),
        },
      });
    }
    if (acao === "commit") {
      s.commits.push(req.postDataJSON() as Record<string, unknown>);
      return route.fulfill({ json: RELATORIO });
    }
    s.erros.push(req.postDataJSON() as Record<string, unknown>);
    return route.fulfill({
      contentType: "text/csv",
      body: "linha,motivo\n7,E-mail inválido\n9,E-mail repetido no arquivo\n",
    });
  });

  await test.step("arquivo e colunas: a prévia das 10 primeiras linhas", async () => {
    await page.goto("/contacts");
    await page.getByRole("button", { name: "Importar CSV" }).first().click({ timeout: 30_000 });
    await page.locator('input[type="file"]').setInputFiles({
      name: "contatos.csv",
      mimeType: "text/csv",
      buffer: Buffer.from(["email,nome", ...linhas.map((l) => l.join(","))].join("\n")),
    });
    await page.getByRole("button", { name: /^E-mail:/ }).click();
    await page.getByRole("menuitemradio", { name: "email" }).click();
    await expect(page.getByText("Como as 10 primeiras linhas entram")).toBeVisible({
      timeout: 20_000,
    });
    await expect(page.getByRole("row").filter({ hasText: "@exemplo.com.br" })).toHaveCount(10);
    await claroEEscuro(page, foto, "csv-1-previa");
    await page.getByRole("button", { name: "Continuar" }).click();
  });

  await test.step("consentimento obrigatório: sem origem e sem confirmar, Importar indisponível", async () => {
    const consentimento = page.getByRole("region", { name: "Consentimento" });
    await expect(consentimento.getByText("Confirme a autorização")).toBeVisible();
    const importar = consentimento.getByRole("button", { name: "Importar", exact: true });
    await expect(importar).toBeDisabled();
    await consentimento
      .getByLabel("De onde vieram estes contatos?")
      .fill("Cadastro do site em outubro");
    await expect(importar).toBeDisabled();
    await consentimento.getByRole("checkbox").click();
    await expect(importar).toBeEnabled();
    expect(s.commits).toEqual([]);
    await claroEEscuro(page, foto, "csv-2-consentimento");
    await importar.click();
  });

  await test.step("importar: o /commit com a origem, a versão e o sha256 do termo", async () => {
    await expect(page.getByRole("heading", { name: "Importação concluída" })).toBeVisible({
      timeout: 30_000,
    });
    expect(s.commits).toEqual([
      {
        import_id: IMPORTACAO,
        consent_source: "Cadastro do site em outubro",
        consent_confirmed: true,
        consent_terms_version: "v3",
        consent_terms_sha256: createHash("sha256").update(TERMO.body).digest("hex"),
      },
    ]);
    expect(s.workspaces.every((w) => w === WOLF_GESTAO)).toBe(true);
  });

  await test.step("resumo: importados, ignorados e a planilha das linhas ignoradas", async () => {
    await expect(page.getByText("12 linhas lidas.")).toBeVisible();
    // Cada número junto do rótulo (dt e dd lidos em sequência).
    for (const par of ["contatos novos9", "já existiam1", "ignoradas2", "tags novas1"]) {
      await expect(page.locator("body")).toContainText(par);
    }
    await expect(page.getByText("Ignoradas, por motivo")).toBeVisible();
    await expect(page.getByText("E-mail inválido")).toBeVisible();
    await expect(page.getByText("E-mail repetido no arquivo")).toBeVisible();
    await expect(page.getByText("Entraram com aviso")).toBeVisible();
    const baixa = page.waitForEvent("download");
    await page.getByRole("button", { name: "Baixar linhas ignoradas" }).click();
    const arquivo = await baixa;
    expect(arquivo.suggestedFilename()).toBe("linhas-ignoradas.csv");
    expect(s.erros).toEqual([{ import_id: IMPORTACAO }]);
    await claroEEscuro(page, foto, "csv-3-resumo");
  });

  await test.step("390 px", async () => {
    await em390(page, foto, "csv-4-390");
  });
  expect(bloqueados).toEqual([]);
});

// email-8 Parte 1 (B30): e-mails de teste (domínio reservado) entram, mas não recebem campanhas. O aviso fica entre as
// contagens e a amostra, com até 10 linhas e "e mais X", e não bloqueia o Continuar. Edge antiga (sem o campo): nada.
test("importar CSV: aviso de e-mails de teste na prévia, sem bloquear, singular e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page, ["contacts_list"]);
  await entrar(page);
  const teste = Array.from({ length: 12 }, (_, i) => [
    `teste${i + 1}@example.com`,
    `Teste ${i + 1}`,
  ]);
  const arquivo = [["real@exemplo.com.br", "Pessoa real"], ...teste];
  let reservados: unknown = {
    total: 12,
    sample: teste.slice(0, 10).map(([email], i) => ({ line: i + 3, email })),
  };
  await page.route(/\/rest\/v1\/rpc\/contacts_list/, (route) =>
    route.fulfill({ json: { items: [], next_cursor: null } }),
  );
  await page.route(/\/rest\/v1\/consent_terms\?/, (route) => route.fulfill({ json: [TERMO] }));
  await page.route(/\/functions\/v1\/mw-contact-import\//, (route) => {
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fallback();
    const corpo = req.postDataBuffer()?.toString("utf8") ?? "";
    if (!corpo.includes('name="mapping"')) {
      return route.fulfill({
        json: { headers: ["email", "nome"], total_rows: 13, sample: arquivo.slice(0, 5) },
      });
    }
    return route.fulfill({
      json: {
        import_id: IMPORTACAO,
        headers: ["email", "nome"],
        total_rows: 13,
        valid: 13,
        invalid: {},
        warnings: {},
        sample: arquivo
          .slice(0, 10)
          .map(([email, name], i) => ({ line: i + 2, ignored: null, email, name })),
        ...(reservados === undefined ? {} : { reserved_emails: reservados }),
      },
    });
  });
  const aviso = page.getByText(/e-mails? de teste entra/).locator("..");
  const linhasAviso = page.getByRole("list", { name: "E-mails de teste" }).getByRole("listitem");

  await page.goto("/contacts");
  await page.getByRole("button", { name: "Importar CSV" }).first().click({ timeout: 30_000 });
  await page.locator('input[type="file"]').setInputFiles({
    name: "contatos.csv",
    mimeType: "text/csv",
    buffer: Buffer.from(["email,nome", ...arquivo.map((l) => l.join(","))].join("\n")),
  });
  await page.getByRole("button", { name: /^E-mail:/ }).click();
  await page.getByRole("menuitemradio", { name: "email" }).click();
  await expect(page.getByText("Como as 10 primeiras linhas entram")).toBeVisible({
    timeout: 20_000,
  });
  await expect(
    page.getByText("12 e-mails de teste entram, mas não recebem campanhas"),
  ).toBeVisible();
  await expect(
    page.getByText(
      "Endereços de domínio reservado (como example.com) ficam nos contatos e são pulados no envio de e-mail.",
    ),
  ).toBeVisible();
  await expect(linhasAviso).toHaveCount(10);
  await expect(linhasAviso.first()).toHaveText("Linha 3 · teste1@example.com");
  await expect(aviso).toContainText("e mais 2");
  await expect(page.getByRole("button", { name: "Continuar" })).toBeEnabled();
  await claroEEscuro(page, foto, "csv-5-aviso-teste");
  await em390(page, foto, "csv-6-aviso-teste-390");

  // Um só: o singular, sem "e mais". Trocar a coluna do nome pede a prévia de novo.
  reservados = { total: 1, sample: [{ line: 3, email: "teste1@example.com" }] };
  await page.getByRole("button", { name: /^Nome:/ }).click();
  await page.getByRole("menuitemradio", { name: "nome" }).click();
  await expect(page.getByText("1 e-mail de teste entra, mas não recebe campanhas")).toBeVisible({
    timeout: 20_000,
  });
  await expect(linhasAviso).toHaveCount(1);
  await expect(page.getByText(/^e mais/)).toHaveCount(0);

  // Edge antiga, sem o campo: sem aviso.
  reservados = undefined;
  await page.getByRole("button", { name: /^Nome:/ }).click();
  await page.getByRole("menuitemradio", { name: "Não importar" }).click();
  await expect(page.getByText("Como as 10 primeiras linhas entram")).toBeVisible({
    timeout: 20_000,
  });
  await expect(page.getByText(/de teste entra/)).toHaveCount(0, { timeout: 20_000 });
  await page.getByRole("button", { name: "Continuar" }).click();
  await expect(page.getByRole("region", { name: "Consentimento" })).toBeVisible();
  expect(bloqueados).toEqual([]);
});
