import { expect, test, type Page } from "@playwright/test";

import { capturaDeFalhaSemDado, claroEEscuro, em390, entrar, soLeitura } from "./v1-apoio";
import { CONTA, FLUXO, POSTS, fluxoSimulado, type Grafo } from "./v1-fluxo";

// #309 (R2): montar pela tela o gatilho de comentário com palavra-chave (post escolhido e qualquer post) e o de DM,
// salvar e publicar. Tudo simulado (v1-fluxo.ts): o grafo que a tela manda ao mw-flow-save é conferido, e o
// mw-flow-publish responde com a versão.
capturaDeFalhaSemDado();

const grafo: Grafo = {
  schema_version: 1,
  nodes: [
    {
      id: "gatilho-1",
      type: "trigger",
      position: { x: 0, y: 0 },
      data: { kind: "ig_comment", keywords: [], match_mode: "contains" },
    },
    {
      id: "msg-1",
      type: "send_message",
      position: { x: 330, y: 0 },
      data: { text: "Oi! Aqui está o material da aula." },
    },
  ],
  edges: [{ id: "ligacao-1", source: "gatilho-1", target: "msg-1", sourceHandle: null }],
};

const gatilho = (page: Page) =>
  page.getByRole("group", { name: /^(Comentário no post|Palavra no direct):/ });

async function publicar(page: Page, versao: number) {
  await page
    .getByRole("button", { name: /Publicar/ })
    .first()
    .click();
  await expect(page.getByText(`Publicado · versão ${versao}`).first()).toBeVisible({
    timeout: 30_000,
  });
}

test("gatilho: comentário com post escolhido, qualquer post e DM; salvar e publicar", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const f = await fluxoSimulado(page, grafo);
  await page.goto(`/flows/${FLUXO}`);
  await gatilho(page).click({ timeout: 30_000 });
  const onde = page.getByRole("radiogroup", { name: "Onde o fluxo começa" });
  const post = page.getByRole("radiogroup", { name: "Em qual post" });

  await test.step("comentário em um post escolhido, com a palavra-chave", async () => {
    await expect(onde.getByRole("radio", { name: "Comentário" })).toHaveAttribute(
      "aria-checked",
      "true",
    );
    await post.getByRole("radio", { name: "Post específico" }).click();
    const posts = page.getByRole("radiogroup", { name: "Posts da conta" });
    await expect(posts).toBeVisible({ timeout: 30_000 });
    const escolhido = posts.getByRole("radio", { name: /Material da mentoria/ });
    await escolhido.click();
    // Escolhido: a grade dá lugar ao post e ao "Trocar post".
    await expect(page.getByRole("button", { name: "Trocar post" })).toBeVisible();
    await expect(page.getByText("Material da mentoria")).toBeVisible();
    await page.getByLabel("Nova palavra-chave").fill("quero");
    await page.getByLabel("Nova palavra-chave").press("Enter");
    await expect(page.getByRole("button", { name: "Remover quero" })).toBeVisible();
    await claroEEscuro(page, foto, "gatilho-1-comentario-post");
    await publicar(page, 1);
    expect(f.no("gatilho-1")?.data).toMatchObject({
      kind: "ig_comment",
      ig_account_id: CONTA,
      post_mode: "specific",
      media_id: POSTS[1]!.media_id,
      keywords: ["quero"],
      match_mode: "contains",
    });
    expect(f.s.salvos.at(-1)?.flow_id).toBe(FLUXO);
    expect(f.s.publicados).toEqual([{ flow_id: FLUXO }]);
  });

  await test.step("comentário em qualquer post: sem o post escolhido no grafo", async () => {
    await post.getByRole("radio", { name: "Qualquer post" }).click();
    await expect(page.getByRole("radiogroup", { name: "Posts da conta" })).toHaveCount(0);
    await publicar(page, 2);
    const d = f.no("gatilho-1")!.data;
    expect(d).toMatchObject({ kind: "ig_comment", post_mode: "any", keywords: ["quero"] });
    expect(d).not.toHaveProperty("media_id");
  });

  await test.step("palavra no direct: sem post, com a palavra-chave", async () => {
    await onde.getByRole("radio", { name: "Direct" }).click();
    await expect(page.getByRole("radiogroup", { name: "Em qual post" })).toHaveCount(0);
    await expect(gatilho(page)).toHaveAccessibleName(/^Palavra no direct:/);
    await page.getByLabel("Nova palavra-chave").fill("material");
    await page.getByLabel("Nova palavra-chave").press("Enter");
    await claroEEscuro(page, foto, "gatilho-2-direct");
    await publicar(page, 3);
    const d = f.no("gatilho-1")!.data;
    expect(d).toMatchObject({
      kind: "ig_dm_keyword",
      ig_account_id: CONTA,
      keywords: ["quero", "material"],
    });
    expect(d).not.toHaveProperty("post_mode");
    expect(d).not.toHaveProperty("media_id");
    expect(f.s.publicados).toHaveLength(3);
  });

  await test.step("390 px", async () => {
    await em390(page, foto, "gatilho-3-390");
  });
  expect(bloqueados).toEqual([]);
});
