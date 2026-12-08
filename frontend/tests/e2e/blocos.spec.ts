import { expect, test, type Page } from "@playwright/test";

import { capturaDeFalhaSemDado, claroEEscuro, em390, entrar, soLeitura } from "./v1-apoio";
import { CONTA, FLUXO, fluxoSimulado, type Grafo } from "./v1-fluxo";

// #310 (R4): os blocos de respostas rápidas (na mensagem), Preencher campo e Avisar a equipe, montados pela tela e
// conferidos no grafo que vai ao mw-flow-save (simulado, v1-fluxo.ts). Gatilho de DM: a mensagem não é a primeira
// depois de um comentário, então as respostas rápidas valem.
capturaDeFalhaSemDado();

const grafo: Grafo = {
  schema_version: 1,
  nodes: [
    {
      id: "gatilho-1",
      type: "trigger",
      position: { x: 0, y: 0 },
      data: {
        kind: "ig_dm_keyword",
        ig_account_id: CONTA,
        keywords: ["material"],
        match_mode: "contains",
      },
    },
    {
      id: "msg-1",
      type: "send_message",
      position: { x: 330, y: 0 },
      data: { text: "Quer receber o material da aula?" },
    },
  ],
  edges: [{ id: "ligacao-1", source: "gatilho-1", target: "msg-1", sourceHandle: null }],
};

const bloco = (page: Page, titulo: RegExp) => page.getByRole("group", { name: titulo });
const acao = (page: Page) =>
  page.getByRole("group", { name: "Blocos do fluxo" }).getByRole("button", { name: /^Ação/ });

test("blocos: respostas rápidas, Preencher campo e Avisar a equipe no grafo salvo", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const f = await fluxoSimulado(page, grafo);
  await page.goto(`/flows/${FLUXO}`);
  await expect(bloco(page, /^Mensagem: /)).toBeVisible({ timeout: 30_000 });
  const salvou = async (antes: number) =>
    expect.poll(() => f.s.salvos.length, { timeout: 20_000 }).toBeGreaterThan(antes);

  await test.step("respostas rápidas na mensagem", async () => {
    await bloco(page, /^Mensagem: /).click();
    const antes = f.s.salvos.length;
    await page
      .getByRole("complementary")
      .getByRole("button", { name: "Resposta rápida", exact: true })
      .click();
    await page.getByLabel("Texto da resposta rápida 1").fill("Quero");
    await page
      .getByRole("complementary")
      .getByRole("button", { name: "Resposta rápida", exact: true })
      .click();
    await page.getByLabel("Texto da resposta rápida 2").fill("Mais tarde");
    await salvou(antes);
    await expect
      .poll(() =>
        (f.no("msg-1")?.data["quick_replies"] as { title: string }[] | undefined)?.map(
          (q) => q.title,
        ),
      )
      .toEqual(["Quero", "Mais tarde"]);
    expect(f.no("msg-1")?.data).not.toHaveProperty("buttons");
    await claroEEscuro(page, foto, "blocos-1-respostas-rapidas");
  });

  await test.step("Preencher campo: o campo e o valor", async () => {
    const antes = f.s.salvos.length;
    await acao(page).click();
    await bloco(page, /^Adicionar tag: /).click();
    const oQue = page.getByRole("radiogroup", { name: "O que fazer" });
    await oQue.getByRole("radio", { name: "Preencher campo" }).click();
    await page
      .getByRole("radiogroup", { name: "Campo" })
      .getByRole("radio", { name: /Cidade/ })
      .click();
    await page.getByLabel("Valor de Cidade").fill("São Paulo");
    await salvou(antes);
    await expect
      .poll(() => f.ultimo()?.nodes.find((n) => n.data["kind"] === "set_field")?.data)
      .toEqual({ kind: "set_field", field_key: "cidade", value: "São Paulo" });
    await expect(bloco(page, /^Preencher campo: /)).toBeVisible();
    await claroEEscuro(page, foto, "blocos-2-preencher-campo");
  });

  await test.step("Avisar a equipe: o aviso", async () => {
    const antes = f.s.salvos.length;
    await acao(page).click();
    await bloco(page, /^Adicionar tag: /).click();
    await page
      .getByRole("radiogroup", { name: "O que fazer" })
      .getByRole("radio", { name: "Avisar a equipe" })
      .click();
    await page.getByLabel("Aviso para a equipe").fill("Lead pediu o material da aula.");
    await salvou(antes);
    await expect
      .poll(() => f.ultimo()?.nodes.find((n) => n.data["kind"] === "notify")?.data)
      .toEqual({ kind: "notify", message: "Lead pediu o material da aula." });
    await expect(bloco(page, /^Avisar a equipe: /)).toBeVisible();
    // Os 3 blocos estão juntos no mesmo grafo salvo.
    const g = f.ultimo()!;
    expect(g.nodes.map((n) => n.type).sort()).toEqual(
      ["action", "action", "send_message", "trigger"].sort(),
    );
    await claroEEscuro(page, foto, "blocos-3-avisar-equipe");
  });

  await test.step("390 px", async () => {
    await em390(page, foto, "blocos-4-390");
  });
  expect(bloqueados).toEqual([]);
});
