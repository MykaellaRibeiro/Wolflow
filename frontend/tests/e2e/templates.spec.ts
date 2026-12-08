import {
  expect,
  test,
  type ConsoleMessage,
  type Locator,
  type Page,
  type Route,
} from "@playwright/test";

// Prova dos templates de e-mail (F4 e B15, HTML pronto). Real, só leitura: a lista do Wolf Gestão abre com as
// miniaturas. Simulado por page.route: lista vazia, colar e enviar .html, prévia com debounce, salvar com os avisos,
// releitura do HTML salvo, 413, 409 com Recarregar, 404, modelo antigo (MJML) só leitura, Enviar teste (sucesso,
// mudança não salva, 400, 403, 404, 429), viewer só leitura e miniatura com <script> que não roda. Toda escrita real é
// bloqueada; as Edges mw-email-template (save e preview) e mw-email-send-test respondem pelo mock. Claro, escuro e
// 390 px. Os casos do editor visual (MJML) e do Figma saíram com a tela (pendência #332).
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const TEMPLATE = "00000000-0000-4000-8000-0000000000f1";
const NOVO = "00000000-0000-4000-8000-0000000000f2";
const VAZIO =
  "Nenhum modelo. Cole o HTML do seu e-mail, envie o arquivo .html ou importe do Figma.";
const MJML =
  '<mjml><mj-body><mj-section><mj-column><mj-text font-size="20px">Olá {{first_name|"cliente"}}, a aula de hoje começa às 20h.</mj-text></mj-column></mj-section></mj-body></mjml>';

async function preencher(campo: Locator, valor: string) {
  await campo.evaluate((el, v) => {
    const input = el as HTMLInputElement;
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(input, v);
    input.dispatchEvent(new Event("input", { bubbles: true }));
  }, valor);
}
const rodape = (page: Page) => page.locator("aside div.mt-auto.border-t");

test.afterEach(async ({ page }, testInfo) => {
  if (testInfo.status === testInfo.expectedStatus) return;
  try {
    for (const id of ["#email", "#senha"]) {
      const campo = page.locator(id);
      if (await campo.count()) await preencher(campo, "");
    }
    const caminho = testInfo.outputPath("falha-sanitizada.png");
    await page.screenshot({ path: caminho, fullPage: true, mask: [rodape(page)] });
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
    // email_send_status (B23) só lê: a faixa do envio passa.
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
  // B38: a conta de teste é @wolfgestao.com; a confirmação da equipe (código no e-mail) não é o assunto daqui.
  await page.route(/\/rest\/v1\/rpc\/is_wolf_staff/, (route) => route.fulfill({ json: true }));
  await page.goto("/login");
  const botao = page.getByRole("button", { name: "Entrar", exact: true });
  await expect(botao).toBeEnabled({ timeout: 60_000 });
  await preencher(page.locator("#email"), email);
  await preencher(page.locator("#senha"), senha);
  await botao.click();
  await expect(page).not.toHaveURL(/\/login/, { timeout: 30_000 });
  await page.evaluate((ws) => localStorage.setItem("wolflow:workspace-ativo", ws), WOLF_GESTAO);
}

// E-mail da sessão simulado (sem o da conta de teste na tela): a sessão guardada no navegador ganha este e-mail, ou
// nenhum, e a página relê na próxima abertura. Nas capturas o e-mail fica coberto, como o rodapé (#329).
const EMAIL_SIMULADO = "teste.simulado@exemplo.com.br";
const emailNaTela = (page: Page) => page.getByText(EMAIL_SIMULADO, { exact: true });
async function emailDaSessao(page: Page, email: string | null) {
  await page.evaluate((e) => {
    const chave = Object.keys(localStorage).find((k) => /^sb-.+-auth-token$/.test(k));
    if (!chave) throw new Error("sem sessão guardada");
    const sessao = JSON.parse(localStorage.getItem(chave) ?? "{}") as { user?: { email?: string } };
    if (!sessao.user) throw new Error("sessão sem usuário");
    if (e === null) delete sessao.user.email;
    else sessao.user.email = e;
    localStorage.setItem(chave, JSON.stringify(sessao));
  }, email);
}
const FRASE_ENVIADO = `Teste enviado para: ${EMAIL_SIMULADO}.`;

async function claroEEscuro(
  page: Page,
  foto: (n: string) => string,
  nome: string,
  mascaras: Locator[] = [],
) {
  const semTransicao = () =>
    page.evaluate(() =>
      Promise.all(
        document
          .getAnimations()
          .filter((a) => a.effect?.getTiming().iterations !== Infinity)
          .map((a) => a.finished),
      ),
    );
  const mask = [rodape(page), ...mascaras];
  await page.screenshot({ path: foto(`${nome}-claro`), fullPage: true, mask });
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await semTransicao();
  await page.screenshot({ path: foto(`${nome}-escuro`), fullPage: true, mask });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await semTransicao();
}

const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
const agora = "2026-10-26T14:00:00.000Z";
const htmlDe = (titulo: string, extra = "") =>
  `<!doctype html><html><body style="margin:0;font-family:Arial"><div style="padding:24px;background:#5C02C2;color:#fff;font-size:28px">${titulo}</div><p style="padding:24px;font-size:18px">A aula de hoje começa às 20h.</p>${extra}</body></html>`;
const template = (id: string, nome: string, extra = "", kind: "html" | "blocks" = "html") => ({
  id,
  name: nome,
  kind,
  source: kind === "html" ? htmlDe(nome, extra) : MJML,
  html: htmlDe(nome, extra),
  revision: 2,
  updated_at: agora,
});

// Lista e leitura de um template pelo id, simuladas.
async function templatesSimulados(page: Page, lista: () => Record<string, unknown>[]) {
  await page.route(/\/functions\/v1\/mw-email-template\/editaveis/, (route) =>
    route.fulfill({ json: { revision: 2, items: [], warnings: [] } }),
  );
  await page.route(/\/rest\/v1\/email_templates\?/, (route) => {
    const id = new URL(route.request().url()).searchParams.get("id");
    const todos = lista();
    return route.fulfill({
      json: id?.startsWith("eq.") ? todos.filter((t) => t["id"] === id.slice(3)) : todos,
    });
  });
}

// Prévia do HTML pronto (mw-email-template/preview), simulada: devolve o HTML com uma marca e anota cada pedido.
async function previaSimulada(page: Page) {
  const pedidos: { workspace: string | null; corpo: Record<string, unknown> }[] = [];
  await page.route(/\/functions\/v1\/mw-email-template\/preview/, (route) => {
    const c = corpo(route);
    pedidos.push({
      workspace: new URL(route.request().url()).searchParams.get("workspace_id"),
      corpo: c,
    });
    return route.fulfill({
      json: { html: `<p>Prévia ${pedidos.length}</p>${String(c["source"])}`, warnings: [] },
    });
  });
  return pedidos;
}

test("real: lista de templates do Wolf Gestão", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await page.goto("/email/templates");
  const lista = page.getByRole("list", { name: "Modelos" });
  const vazio = page.getByText(VAZIO);
  await expect(lista.or(vazio)).toBeVisible({ timeout: 30_000 });
  const n = (await lista.count()) ? await lista.getByRole("listitem").count() : 0;
  console.log(`templates reais no Wolf Gestão: ${n}`);
  if (n > 0) {
    await expect(lista.locator('iframe[sandbox=""]').first()).toBeAttached();
  }
  await claroEEscuro(page, foto, "real-lista");
  expect(bloqueados).toEqual([]);
});

test("lista simulada: vazio, miniaturas, <script> que não roda e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  let todos: Record<string, unknown>[] = [];
  await templatesSimulados(page, () => todos);

  await test.step("vazio", async () => {
    await page.goto("/email/templates");
    await expect(page.getByText(VAZIO)).toBeVisible({ timeout: 30_000 });
    await claroEEscuro(page, foto, "lista-1-vazio");
  });

  await test.step("miniaturas: o <script> do HTML salvo não roda", async () => {
    await page.evaluate(() => {
      (window as unknown as { __mensagens: unknown[] }).__mensagens = [];
      window.addEventListener("message", (e) =>
        (window as unknown as { __mensagens: unknown[] }).__mensagens.push(e.data),
      );
    });
    todos = [
      template(TEMPLATE, "Boas-vindas da mentoria"),
      template(
        NOVO,
        "Lembrete da aula",
        "<script>parent.postMessage('rodou', '*'); document.title = 'rodou';</script>",
      ),
    ];
    await page.goto("/email/templates");
    await page.evaluate(() => {
      (window as unknown as { __mensagens: unknown[] }).__mensagens = [];
      window.addEventListener("message", (e) =>
        (window as unknown as { __mensagens: unknown[] }).__mensagens.push(e.data),
      );
    });
    const lista = page.getByRole("list", { name: "Modelos" });
    await expect(lista.getByRole("listitem")).toHaveCount(2, { timeout: 30_000 });
    await expect(lista.locator('iframe[sandbox=""]')).toHaveCount(2);
    // As miniaturas terminaram de carregar: o que um script delas mandasse já teria chegado.
    for (const f of page.frames()) if (f !== page.mainFrame()) await f.waitForLoadState("load");
    const mensagens = await page.evaluate(
      () => (window as unknown as { __mensagens: unknown[] }).__mensagens,
    );
    expect(mensagens, "o <script> da miniatura não executa").toEqual([]);
    await claroEEscuro(page, foto, "lista-2-miniaturas");
  });

  await test.step("390 px", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto("/email/templates");
    await expect(page.getByRole("list", { name: "Modelos" })).toBeVisible({ timeout: 30_000 });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "lista-3-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  expect(bloqueados).toEqual([]);
});

// B36 (Manywolf docs/recados-front.md:818-843): o "Enviar teste" abre a janela com "Enviar para" (até 5 e-mails), já
// preenchido com o e-mail da sessão; a tela normaliza e manda { template_id, emails }; a resposta traz os enviados e os
// pulados com o motivo; erro com o texto da Edge como veio. E-mails nas capturas sempre cobertos.
test("Enviar teste (B36): Enviar para preenchido, normaliza, até 5, pulados, mudança não salva, erros e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await emailDaSessao(page, EMAIL_SIMULADO);
  await templatesSimulados(page, () => [template(TEMPLATE, "Boas-vindas da mentoria")]);
  await previaSimulada(page);
  const envios: Record<string, unknown>[] = [];
  let resposta: (route: Route) => Promise<void> = (route) =>
    route.fulfill({ json: { enviados: 1, pulados: [] } });
  await page.route(/\/functions\/v1\/mw-email-send-test/, (route) => {
    envios.push(corpo(route));
    return resposta(route);
  });
  const janela = page.getByRole("dialog", { name: "Enviar teste" });
  const campo = janela.getByLabel("Enviar para");
  const enviar = janela.getByRole("button", { name: /^(Enviar teste|Enviando…)$/ });
  const mascaras = () => [campo, janela.locator("[data-email]"), emailNaTela(page)];
  const abrirTela = async () => {
    await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
    await expect(page.getByLabel("HTML do e-mail")).toBeVisible({ timeout: 30_000 });
  };
  const abrirJanela = async () => {
    await page.getByRole("button", { name: "Enviar teste" }).click();
    await expect(janela).toBeVisible();
  };
  const ANA = "ana.teste@exemplo.com.br";
  const BIA = "bia.teste@exemplo.com.br";
  const DESCADASTROU = "Descadastrou e não recebe envios deste workspace.";

  await test.step("o campo vem com o e-mail da sessão, com rótulo e ajuda", async () => {
    await abrirTela();
    await abrirJanela();
    await expect(campo).toHaveValue(EMAIL_SIMULADO);
    await expect(campo).toHaveAccessibleDescription(
      "Um por linha ou separados por vírgula. Até 5.",
    );
    await expect(enviar).toBeEnabled();
    await claroEEscuro(page, foto, "b36-1-janela", mascaras());
  });

  await test.step("troca e acréscimo, vírgula e quebra de linha, repetido fora; clique duplo manda um", async () => {
    resposta = async (route) => {
      await new Promise((r) => setTimeout(r, 600));
      return route.fulfill({
        json: { enviados: 2, pulados: [{ email: BIA, motivo: DESCADASTROU }] },
      });
    };
    await campo.fill(
      `  ${EMAIL_SIMULADO.toUpperCase()}\nAna.Teste@Exemplo.com.br, ${BIA}\n ${ANA} ,\n`,
    );
    await enviar.dblclick();
    await expect(janela.getByRole("button", { name: "Enviando…" })).toBeVisible();
    const status = janela.getByRole("status");
    await expect(status).toContainText(`Teste enviado para: ${EMAIL_SIMULADO}, ${ANA}.`);
    await expect(status).toContainText(`Não enviado para ${BIA}: ${DESCADASTROU}`);
    await expect(page.getByText(/Confira a caixa de entrada/)).toHaveCount(0);
    expect(envios).toEqual([{ template_id: TEMPLATE, emails: [EMAIL_SIMULADO, ANA, BIA] }]);
    await claroEEscuro(page, foto, "b36-2-enviado", mascaras());
  });

  await test.step("todos pulados: só as linhas de não enviado", async () => {
    resposta = (route) =>
      route.fulfill({ json: { enviados: 0, pulados: [{ email: BIA, motivo: DESCADASTROU }] } });
    await campo.fill(BIA);
    await enviar.click();
    await expect(janela.getByRole("status")).toHaveText(`Não enviado para ${BIA}: ${DESCADASTROU}`);
  });

  await test.step("6 e-mails desligam com o aviso; 5 ligam; vazio desliga", async () => {
    const seis = Array.from({ length: 6 }, (_, i) => `pessoa${i + 1}@exemplo.com.br`);
    await campo.fill(seis.join("\n"));
    await expect(janela.getByText("Até 5 e-mails por teste.")).toBeVisible();
    await expect(enviar).toBeDisabled();
    await expect(campo).toHaveAttribute("aria-invalid", "true");
    // Repetido não conta: 6 linhas com 1 repetida são 5.
    await campo.fill([...seis.slice(0, 5), seis[0]!.toUpperCase()].join(", "));
    await expect(janela.getByText("Até 5 e-mails por teste.")).toHaveCount(0);
    await expect(enviar).toBeEnabled();
    await campo.fill("");
    await expect(enviar).toBeDisabled();
    await campo.fill(" ,\n , ");
    await expect(enviar).toBeDisabled();
  });

  await test.step("sessão sem e-mail: o campo vem vazio e o botão desligado", async () => {
    await emailDaSessao(page, null);
    await abrirTela();
    await abrirJanela();
    await expect(campo).toHaveValue("");
    await expect(enviar).toBeDisabled();
    await emailDaSessao(page, EMAIL_SIMULADO);
  });

  await test.step("mudança não salva: a janela pede para salvar e não chama a Edge", async () => {
    await abrirTela();
    const antes = envios.length;
    await page.getByLabel("Nome do modelo").fill("Nome mudado");
    await abrirJanela();
    await expect(janela.getByRole("alert")).toHaveText("Salve o modelo antes de enviar o teste.");
    await expect(campo).toHaveCount(0);
    expect(envios.length).toBe(antes);
    await claroEEscuro(page, foto, "b36-3-nao-salvo");
  });

  for (const [status, json, esperado] of [
    [400, { error: "E-mail inválido: ana@." }, "E-mail inválido: ana@."],
    [
      429,
      { error: "Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde." },
      "Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde.",
    ],
    [
      403,
      { error: "Só admin e editor podem editar modelos de e-mail." },
      "Só admin e editor podem editar modelos de e-mail.",
    ],
    [404, { error: "Modelo não encontrado." }, "Modelo não encontrado."],
    [502, {}, "Não foi possível concluir agora. Tente de novo em instantes."],
  ] as const) {
    await test.step(`erro ${status}: o texto como veio`, async () => {
      resposta = (route) => route.fulfill({ status, json });
      await abrirTela();
      await abrirJanela();
      await enviar.click();
      await expect(janela.getByRole("alert")).toHaveText(esperado);
      await expect(janela.getByRole("status")).toHaveCount(0);
      if (status === 429) await claroEEscuro(page, foto, "b36-4-erro-teto", mascaras());
    });
  }

  await test.step("390 px: a janela e a resposta cabem sem rolagem lateral", async () => {
    resposta = (route) =>
      route.fulfill({
        json: { enviados: 1, pulados: [{ email: BIA, motivo: DESCADASTROU }] },
      });
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    await abrirTela();
    await abrirJanela();
    await campo.fill(`${EMAIL_SIMULADO}\n${BIA}`);
    await enviar.click();
    await expect(janela.getByRole("status")).toContainText(`Não enviado para ${BIA}`);
    expect((await janela.boundingBox())!.width).toBeLessThanOrEqual(390);
    expect(await janela.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "b36-5-390", mascaras());
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  expect(bloqueados).toEqual([]);
});

// Revisão do Codex da F4: um caso por item, todos simulados por page.route.
async function abrirRevisao(page: Page) {
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  let revisao = 2;
  await templatesSimulados(page, () => [
    { ...template(TEMPLATE, "Boas-vindas da mentoria"), revision: revisao },
  ]);
  const salvos: { workspace: string | null; corpo: Record<string, unknown> }[] = [];
  let atraso = 0;
  await page.route(/\/functions\/v1\/mw-email-template\/save/, async (route) => {
    const c = corpo(route);
    salvos.push({
      workspace: new URL(route.request().url()).searchParams.get("workspace_id"),
      corpo: c,
    });
    if (atraso) await new Promise((r) => setTimeout(r, atraso));
    if (c["id"] && c["revision"] !== revisao) {
      return route.fulfill({
        status: 409,
        json: {
          error: "O modelo foi alterado por outra pessoa. Recarregue para ver a versão atual.",
          revision: revisao,
        },
      });
    }
    revisao += 1;
    const id = (c["id"] as string | undefined) ?? NOVO;
    return route.fulfill({
      status: c["id"] ? 200 : 201,
      json: {
        template: { id, revision: revisao, html: "", text: "", variables: [] },
        warnings: [],
      },
    });
  });
  const envios: Record<string, unknown>[] = [];
  await page.route(/\/functions\/v1\/mw-email-send-test/, (route) => {
    envios.push(corpo(route));
    return route.fulfill({ json: { enviados: 1 } });
  });
  await previaSimulada(page);
  return {
    bloqueados,
    salvos,
    envios,
    atrasar: (ms: number) => (atraso = ms),
  };
}

// Abre o seletor de workspace e escolhe o outro (o que não é o atual).
async function trocarWorkspace(page: Page) {
  await page
    .locator("aside")
    .getByRole("button", { name: /Wolf Gestão/ })
    .click();
  await page.locator('[role="option"]:not([aria-current="true"])').first().click();
}

test("revisão 1: rascunho novo não vai para outro workspace", async ({ page }) => {
  test.setTimeout(120_000);
  const r = await abrirRevisao(page);
  await page.goto("/email/templates/novo");
  await page.getByLabel("Nome do modelo").fill("Rascunho do Wolf Gestão", { timeout: 30_000 });
  await trocarWorkspace(page);
  const dialogo = page.getByRole("alertdialog", { name: "Trocar de workspace" });
  await expect(dialogo).toBeVisible();
  await expect(dialogo).toContainText(
    "Suas últimas alterações não foram salvas. Trocar de workspace mesmo assim?",
  );
  await dialogo.getByRole("button", { name: "Trocar mesmo assim" }).click();
  await expect(page.locator("aside").getByRole("button", { name: /Wolf Gestão/ })).toHaveCount(0);
  await expect(page.getByLabel("Nome do modelo")).toHaveValue("");
  expect(r.salvos.filter((s) => s.workspace !== WOLF_GESTAO)).toEqual([]);
  expect(r.bloqueados).toEqual([]);
});

test("revisão 2: template alterado pede confirmação ao trocar de workspace", async ({ page }) => {
  test.setTimeout(120_000);
  const r = await abrirRevisao(page);
  await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
  await page.getByLabel("Nome do modelo").fill("Boas-vindas, mudado", { timeout: 30_000 });
  await trocarWorkspace(page);
  const dialogo = page.getByRole("alertdialog", { name: "Trocar de workspace" });
  await expect(dialogo).toBeVisible();
  await dialogo.getByRole("button", { name: "Continuar aqui" }).click();
  await expect(page.locator("aside").getByRole("button", { name: /Wolf Gestão/ })).toBeVisible();
  await expect(page.getByLabel("Nome do modelo")).toHaveValue("Boas-vindas, mudado");
  expect(r.bloqueados).toEqual([]);
});

test("revisão 3: editar durante o Salvar continua Não salvo", async ({ page }) => {
  test.setTimeout(120_000);
  const r = await abrirRevisao(page);
  await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
  await expect(page.getByLabel("HTML do e-mail")).toBeVisible({ timeout: 30_000 });
  r.atrasar(1_000);
  await page.getByLabel("Nome do modelo").fill("Primeira mudança");
  await page.getByRole("button", { name: "Salvar" }).click();
  await expect(page.getByRole("status").filter({ hasText: "Salvando" })).toBeVisible();
  await page.getByLabel("Nome do modelo").fill("Segunda mudança");
  await expect.poll(() => r.salvos.length).toBe(1);
  await expect(page.getByRole("status").filter({ hasText: "Salvando" })).toHaveCount(0);
  await expect(page.getByRole("status").filter({ hasText: "Não salvo" })).toBeVisible();
  await page.getByRole("button", { name: "Enviar teste" }).click();
  await expect(page.getByRole("alert")).toContainText("Salve o modelo antes de enviar o teste.");
  expect(r.envios).toEqual([]);
  expect(r.bloqueados).toEqual([]);
});

test("revisão 4: salvar, sair, reabrir e salvar de novo sem conflito", async ({ page }) => {
  test.setTimeout(120_000);
  const r = await abrirRevisao(page);
  await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
  await expect(page.getByLabel("HTML do e-mail")).toBeVisible({ timeout: 30_000 });
  await page.getByLabel("Nome do modelo").fill("Primeira versão");
  await page.getByRole("button", { name: "Salvar" }).click();
  await expect(page.getByRole("status").filter({ hasText: /^Salvo às/ })).toBeVisible();
  await page.locator("main").getByRole("link", { name: "Modelos" }).click();
  await page.getByRole("list", { name: "Modelos" }).getByRole("link").first().click();
  await expect(page).toHaveURL(new RegExp(`/email/templates/${TEMPLATE}$`));
  await expect(page.getByRole("tab", { name: "Editar sem código" })).toHaveAttribute(
    "aria-selected",
    "true",
    { timeout: 30_000 },
  );
  await page.getByRole("tab", { name: "Código", exact: true }).click();
  await expect(page.getByLabel("HTML do e-mail")).toBeVisible({ timeout: 30_000 });
  await page.getByLabel("Nome do modelo").fill("Segunda versão");
  await page.getByRole("button", { name: "Salvar" }).click();
  await expect.poll(() => r.salvos.length).toBe(2);
  await expect(page.getByRole("status").filter({ hasText: /^Salvo às/ })).toBeVisible();
  await expect(page.getByRole("alert")).toHaveCount(0);
  expect(r.salvos.map((s) => s.corpo["revision"])).toEqual([2, 3]);
  expect(r.bloqueados).toEqual([]);
});

test("viewer: editor só leitura, sem Salvar nem Enviar teste", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await templatesSimulados(page, () => [template(TEMPLATE, "Boas-vindas da mentoria")]);
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });

  const previas = await previaSimulada(page);

  await page.goto("/email/templates");
  await expect(page.getByRole("list", { name: "Modelos" })).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("button", { name: "Novo modelo" })).toHaveCount(0);
  await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
  await expect(page.getByTitle("Prévia do modelo")).toBeVisible({ timeout: 30_000 });
  await expect(page.getByTitle("Prévia do modelo")).toHaveAttribute("sandbox", "");
  await expect(page.getByTitle("Prévia do modelo")).toHaveAttribute(
    "srcdoc",
    /Boas-vindas da mentoria/,
  );
  await expect(
    page.getByRole("button", { name: /Salvar|Enviar teste|Enviar arquivo \.html/ }),
  ).toHaveCount(0);
  await expect(page.getByLabel("Nome do modelo")).toHaveAttribute("readonly", "");
  await expect(page.getByLabel("HTML do e-mail")).toHaveAttribute("readonly", "");
  await expect(page.getByRole("tab")).toHaveText(["Editar sem código", "Código"]);
  expect(previas).toEqual([]);
  await claroEEscuro(page, foto, "viewer-1-so-leitura");
  expect(bloqueados).toEqual([]);
});

// B15 · HTML pronto (Manywolf docs/recados-front.md:371-417), simulado: a lista e a leitura do modelo, a Edge
// mw-email-template (save e preview) e o envio de teste respondem pelo mock. O save troca o HTML colado pelo "limpo"
// (sem o script, com a imagem no nosso endereço), como a Edge faz, para provar a releitura.
const HTML_COLADO =
  '<!doctype html><html><body><h1>Aula ao vivo hoje às 20h</h1><img src="https://cdn.exemplo.com.br/campanha/banner.png?v=3"><img src="https://exemplo.net/fotos/grande.jpg?token=abc"><script>alert(1)</script></body></html>';
const HTML_SALVO =
  '<!doctype html><html><body><h1>Aula ao vivo hoje às 20h</h1><img src="https://arquivos.exemplo-wolflow.com.br/ws/banner.png"></body></html>';
const AVISOS = [
  {
    type: "image_skipped",
    src: "https://exemplo.net/fotos/grande.jpg?token=abc",
    motivo: "A imagem passa de 1 MB.",
  },
  {
    type: "image_skipped",
    src: "data:image/webp;base64,AAAA",
    motivo: "Tipo de imagem não aceito (use PNG, JPG ou GIF).",
  },
  { type: "removed", item: "script", count: 1, motivo: "Script não roda em e-mail." },
  { type: "removed", item: "atributo onclick", count: 3, motivo: "Evento de clique não é aceito." },
  // Os outros tipos de aviso não aparecem nesta tela.
  { type: "image_external", url: "https://cdn.exemplo.com.br/campanha/banner.png?v=3" },
];

async function htmlPronto(page: Page, inicial: Record<string, unknown>[]) {
  const bloqueados = await soLeitura(page);
  await entrar(page);
  let todos = inicial;
  await templatesSimulados(page, () => todos);
  const previas = await previaSimulada(page);
  const s = {
    bloqueados,
    previas,
    salvos: [] as { workspace: string | null; corpo: Record<string, unknown> }[],
    atraso: 0,
    avisos: [] as Record<string, unknown>[],
    resposta: null as ((route: Route) => Promise<void>) | null,
    trocar: (novos: Record<string, unknown>[]) => (todos = novos),
  };
  await page.route(/\/functions\/v1\/mw-email-template\/save/, async (route) => {
    const c = corpo(route);
    s.salvos.push({
      workspace: new URL(route.request().url()).searchParams.get("workspace_id"),
      corpo: c,
    });
    if (s.atraso) await new Promise((r) => setTimeout(r, s.atraso));
    if (s.resposta) return s.resposta(route);
    const id = (c["id"] as string | undefined) ?? NOVO;
    const revision = Number(todos.find((t) => t["id"] === id)?.["revision"] ?? 0) + 1;
    const source = c["source"] === HTML_COLADO ? HTML_SALVO : String(c["source"]);
    todos = [
      ...todos.filter((t) => t["id"] !== id),
      { ...template(id, String(c["name"])), source, html: source, revision },
    ];
    return route.fulfill({
      status: c["id"] ? 200 : 201,
      json: {
        template: {
          id,
          revision,
          html: source,
          text: "",
          html_bytes: source.length,
          variables: [],
        },
        warnings: s.avisos,
      },
    });
  });
  return s;
}

const campoHtml = (page: Page) => page.getByLabel("HTML do e-mail");
const previaDoTemplate = (page: Page) => page.getByTitle("Prévia do modelo");

test("HTML pronto: colar, prévia com debounce, salvar com os avisos e releitura do HTML salvo", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const s = await htmlPronto(page, []);

  await test.step("Novo modelo: o editor do HTML pronto, sem Do zero nem Colar código", async () => {
    await page.goto("/email/templates");
    await expect(page.getByText(VAZIO)).toBeVisible({ timeout: 30_000 });
    for (const sumiu of ["Do zero", "Colar código"]) {
      await expect(page.getByText(sumiu)).toHaveCount(0);
    }
    await page.getByRole("button", { name: "Novo modelo" }).click();
    await expect(page).toHaveURL(/\/email\/templates\/novo$/);
    await expect(
      page.getByText("Cole o HTML ou envie o arquivo .html para ver a prévia aqui."),
    ).toBeVisible();
    await expect(page.getByRole("tab")).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Salvar" })).toBeDisabled();
    await expect(page.getByRole("button", { name: "Copiar {{first_name}}" })).toBeVisible();
    expect(s.previas).toEqual([]);
    await claroEEscuro(page, foto, "html-1-novo-vazio");
  });

  await test.step("prévia: um pedido só depois de digitar rápido", async () => {
    await campoHtml(page).pressSequentially("<p>Olá {{first_name}}</p>", { delay: 15 });
    await expect(
      page.getByRole("status").filter({ hasText: "Atualizando a prévia…" }),
    ).toBeVisible();
    await expect.poll(() => s.previas.length).toBe(1);
    // A prévia terminou (o status saiu): nenhuma outra leitura ficou pendente do debounce.
    await expect(page.getByRole("status").filter({ hasText: "Atualizando a prévia…" })).toHaveCount(
      0,
      { timeout: 20_000 },
    );
    expect(s.previas).toEqual([
      { workspace: WOLF_GESTAO, corpo: { kind: "html", source: "<p>Olá {{first_name}}</p>" } },
    ]);
    await expect(previaDoTemplate(page)).toHaveAttribute("sandbox", "");
    await expect(previaDoTemplate(page)).toHaveAttribute("srcdoc", /Prévia 1/);
  });

  await test.step("colar o HTML com imagens de fora e um script", async () => {
    await campoHtml(page).fill(HTML_COLADO);
    await expect.poll(() => s.previas.length).toBe(2);
    await expect(previaDoTemplate(page)).toHaveAttribute("srcdoc", /Prévia 2/);
    await page.getByLabel("Nome do modelo").fill("Aula ao vivo de novembro");
  });

  await test.step("salvar: Trazendo as imagens…, tela editável, avisos e o HTML salvo no campo", async () => {
    s.atraso = 5_000;
    s.avisos = AVISOS;
    await page.getByRole("button", { name: "Salvar" }).click();
    await expect(page.getByRole("button", { name: "Trazendo as imagens…" })).toBeVisible();
    await expect(campoHtml(page)).toBeEditable();
    await expect(page.getByLabel("Nome do modelo")).toBeEditable();
    await page.screenshot({ path: foto("html-2-trazendo-claro"), mask: [rodape(page)] });
    await expect(page).toHaveURL(new RegExp(`/email/templates/${NOVO}\\?aba=codigo$`), {
      timeout: 30_000,
    });
    expect(s.salvos).toEqual([
      {
        workspace: WOLF_GESTAO,
        corpo: { name: "Aula ao vivo de novembro", kind: "html", source: HTML_COLADO },
      },
    ]);
    // O campo recebe o HTML relido do banco, não o colado.
    await expect(campoHtml(page)).toHaveValue(HTML_SALVO);
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible();
    // Bloco 26: as imagens de fora vão para a faixa amarela acima do editor (o motivo e o endereço curto).
    const fora = page.getByRole("list", { name: "Avisos do último salvar" });
    await expect(fora.getByRole("listitem")).toHaveText([
      /^A imagem passa de 1 MB\.\s*exemplo\.net\/…\/grande\.jpg$/,
      /^Tipo de imagem não aceito \(use PNG, JPG ou GIF\)\.\s*imagem embutida$/,
    ]);
    await expect(fora).not.toContainText("token");
    await expect(fora.getByTitle("exemplo.net/…/grande.jpg", { exact: true })).toBeVisible();
    for (const t of await fora
      .locator("[title]")
      .evaluateAll((els) => els.map((e) => e.getAttribute("title")))) {
      expect(t).not.toMatch(/[?#]/);
    }
    await expect(
      page.getByRole("list", { name: "O que saiu do e-mail" }).getByRole("listitem"),
    ).toHaveText([
      "script (1x): Script não roda em e-mail.",
      "atributo onclick (3x): Evento de clique não é aceito.",
    ]);
    await expect(page.getByText("cdn.exemplo.com.br")).toHaveCount(0);
    await claroEEscuro(page, foto, "html-3-editor");
    // O conteúdo rola dentro do main: a captura dos avisos desce até eles.
    await page.getByRole("heading", { name: "O que saiu do e-mail" }).scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "html-3b-avisos");
  });

  await test.step("salvar de novo leva id e revision; sem avisos, a área some", async () => {
    s.atraso = 0;
    s.avisos = [];
    await page.getByLabel("Nome do modelo").fill("Aula ao vivo de novembro (2)");
    await page.getByRole("button", { name: "Salvar" }).click();
    await expect.poll(() => s.salvos.length).toBe(2);
    expect(s.salvos[1]!.corpo).toMatchObject({ id: NOVO, revision: 1, kind: "html" });
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible();
    await expect(page.getByRole("list", { name: "Avisos do último salvar" })).toHaveCount(0);
    await expect(page.getByRole("heading", { name: "O que saiu do e-mail" })).toHaveCount(0);
  });

  await test.step("390 px: a prévia abaixo do campo, com os avisos", async () => {
    s.avisos = AVISOS;
    await page.getByLabel("Nome do modelo").fill("Aula ao vivo de novembro (3)");
    await page.getByRole("button", { name: "Salvar" }).click();
    await expect(page.getByRole("list", { name: "O que saiu do e-mail" })).toBeVisible({
      timeout: 30_000,
    });
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    const campoY = (await campoHtml(page).boundingBox())!.y;
    const previaY = (await previaDoTemplate(page).boundingBox())!.y;
    expect(previaY).toBeGreaterThan(campoY);
    await claroEEscuro(page, foto, "html-4-390");
    await page.getByRole("heading", { name: "O que saiu do e-mail" }).scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "html-4b-390-avisos");
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(s.bloqueados).toEqual([]);
});

// email-1 (Manywolf docs/lovable-prompts/email-1.md:50-56): a prévia em "Computador 600" e "Celular 375" e os avisos
// que só a prévia traz (imagens que serão trazidas ao salvar) e o corte do Gmail; depois do Salvar, o do Gmail vem do
// save quando a prévia do HTML salvo não tem.
test("HTML pronto: prévia em 600 e 375 px, imagens que serão trazidas e o aviso do Gmail", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const s = await htmlPronto(page, []);
  // Prévia simulada com avisos: o HTML colado tem 2 imagens de fora (uma embutida) e passa de 102 KB; o salvo, não.
  const previasComAvisos: string[] = [];
  await page.route(/\/functions\/v1\/mw-email-template\/preview/, (route) => {
    const fonte = String(corpo(route)["source"]);
    previasComAvisos.push(fonte);
    const avisos =
      fonte === HTML_COLADO
        ? [
            { type: "image_external", url: "https://cdn.exemplo.com.br/campanha/banner.png?v=3" },
            { type: "image_external", url: "data:image/png;base64,AAAA" },
            { type: "gmail_clip", bytes: 130_000 },
          ]
        : [];
    return route.fulfill({ json: { html: `<p>Prévia</p>${fonte}`, warnings: avisos } });
  });
  const largura = page.getByRole("group", { name: "Largura da prévia" });
  const computador = largura.getByRole("button", { name: "Computador 600" });
  const celular = largura.getByRole("button", { name: "Celular 375" });
  // Largura em que o e-mail é desenhado (clientWidth, sem a escala) e a que aparece na tela (com a escala).
  const larguraDaPrevia = () => previaDoTemplate(page).evaluate((el) => el.clientWidth);
  const cabeNaColuna = () =>
    previaDoTemplate(page).evaluate(
      (el) => el.getBoundingClientRect().width <= el.parentElement!.clientWidth + 0.5,
    );
  const trazidas = page.getByRole("list", { name: "Imagens que serão trazidas ao salvar" });
  const GMAIL_PREVIA =
    "O e-mail tem 127 KB: o Gmail corta mensagens acima de 102 KB e mostra só o começo.";
  const GMAIL_SALVO =
    "O e-mail tem 107 KB: o Gmail corta mensagens acima de 102 KB e mostra só o começo.";

  await test.step("Computador 600 de partida; Celular 375 troca a largura", async () => {
    await page.goto("/email/templates/novo");
    await expect(computador).toHaveAttribute("aria-pressed", "true", { timeout: 30_000 });
    await expect(celular).toHaveAttribute("aria-pressed", "false");
    await campoHtml(page).fill(HTML_COLADO);
    await expect(previaDoTemplate(page)).toHaveAttribute("srcdoc", /Prévia/, { timeout: 30_000 });
    await expect.poll(larguraDaPrevia).toBe(600);
    await expect.poll(cabeNaColuna).toBe(true);
    await celular.click();
    await expect(celular).toHaveAttribute("aria-pressed", "true");
    await expect(computador).toHaveAttribute("aria-pressed", "false");
    await expect.poll(larguraDaPrevia).toBe(375);
    await claroEEscuro(page, foto, "email1-1-celular-375");
    await computador.click();
    await expect.poll(larguraDaPrevia).toBe(600);
  });

  await test.step("avisos da prévia: imagens que serão trazidas e o Gmail", async () => {
    await expect(trazidas.getByRole("listitem")).toHaveText([
      "cdn.exemplo.com.br/…/banner.png",
      "imagem embutida",
    ]);
    await expect(trazidas).not.toContainText("?v=3");
    await expect(trazidas.getByRole("listitem").first()).toHaveAttribute(
      "title",
      "cdn.exemplo.com.br/…/banner.png",
    );
    for (const t of await trazidas
      .locator("[title]")
      .evaluateAll((els) => els.map((e) => e.getAttribute("title")))) {
      expect(t).not.toMatch(/[?#]/);
    }
    await expect(page.getByRole("status").filter({ hasText: "O e-mail tem" })).toHaveText(
      GMAIL_PREVIA,
    );
    await page
      .getByRole("heading", { name: "Imagens que serão trazidas ao salvar" })
      .scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "email1-2-avisos-da-previa");
  });

  await test.step("depois do Salvar: sem imagens a trazer; o Gmail vem do save", async () => {
    s.avisos = [{ type: "gmail_clip", bytes: 110_000 }];
    await page.getByLabel("Nome do modelo").fill("Aula ao vivo de novembro");
    await page.getByRole("button", { name: "Salvar" }).click();
    await expect(page).toHaveURL(new RegExp(`/email/templates/${NOVO}\\?aba=codigo$`), {
      timeout: 30_000,
    });
    await expect(campoHtml(page)).toHaveValue(HTML_SALVO);
    await expect.poll(() => previasComAvisos.at(-1)).toBe(HTML_SALVO);
    await expect(trazidas).toHaveCount(0);
    await expect(page.getByRole("status").filter({ hasText: "O e-mail tem" })).toHaveText(
      GMAIL_SALVO,
    );
  });

  await test.step("390 px: Celular 375 sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    await celular.click();
    await expect(celular).toHaveAttribute("aria-pressed", "true");
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    expect(await larguraDaPrevia()).toBe(375);
    await expect.poll(cabeNaColuna).toBe(true);
    await claroEEscuro(page, foto, "email1-3-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(s.salvos).toHaveLength(1);
  expect(s.bloqueados).toEqual([]);
});

test("HTML pronto: enviar .html, outro tipo e acima de 256 KB", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const s = await htmlPronto(page, []);
  await page.goto("/email/templates/novo");
  await expect(page.getByRole("button", { name: "Enviar arquivo .html" })).toBeVisible({
    timeout: 30_000,
  });
  const arquivo = page.locator('input[type="file"]');
  const doArquivo = htmlDe("Boas-vindas do arquivo");

  await test.step(".html: o campo recebe o arquivo e não salva sozinho", async () => {
    await arquivo.setInputFiles({
      name: "boas-vindas.html",
      mimeType: "text/html",
      buffer: Buffer.from(doArquivo),
    });
    await expect(campoHtml(page)).toHaveValue(doArquivo);
    await expect.poll(() => s.previas.length).toBe(1);
    await expect(previaDoTemplate(page)).toHaveAttribute("srcdoc", /Boas-vindas do arquivo/);
    expect(s.salvos).toEqual([]);
    await claroEEscuro(page, foto, "html-5-arquivo");
  });

  await test.step("outro tipo: Envie um arquivo .html.", async () => {
    await arquivo.setInputFiles({
      name: "notas.txt",
      mimeType: "text/plain",
      buffer: Buffer.from("só texto"),
    });
    await expect(page.getByRole("alert")).toHaveText("Envie um arquivo .html.");
    await expect(campoHtml(page)).toHaveValue(doArquivo);
  });

  await test.step("acima de 256 KB: recusa sem chamar o servidor", async () => {
    await arquivo.setInputFiles({
      name: "grande.html",
      mimeType: "text/html",
      buffer: Buffer.alloc(256 * 1024 + 1, "a"),
    });
    await expect(page.getByRole("alert")).toHaveText("O modelo pode ter até 256 KB.");
    await expect(campoHtml(page)).toHaveValue(doArquivo);
    expect(s.salvos).toEqual([]);
  });
  expect(s.bloqueados).toEqual([]);
});

test("HTML pronto: 413, 409 com Recarregar e 404", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const s = await htmlPronto(page, [template(TEMPLATE, "Boas-vindas da mentoria")]);
  await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
  await expect(campoHtml(page)).toHaveValue(htmlDe("Boas-vindas da mentoria"), {
    timeout: 30_000,
  });
  // Ao abrir, a prévia sai na hora.
  await expect.poll(() => s.previas.length).toBe(1);
  const salvar = page.getByRole("button", { name: "Salvar" });
  const recarregar = page.getByRole("button", { name: "Recarregar" });

  await test.step("413: O modelo pode ter até 256 KB.", async () => {
    s.resposta = (route) => route.fulfill({ status: 413, json: { error: "Payload Too Large" } });
    await campoHtml(page).fill(htmlDe("Boas-vindas, versão longa"));
    await salvar.click();
    await expect(page.getByRole("alert")).toHaveText("O modelo pode ter até 256 KB.");
    await expect(recarregar).toHaveCount(0);
    await claroEEscuro(page, foto, "html-6-413");
  });

  await test.step("409: texto da Edge e Recarregar relê nome, HTML e revisão", async () => {
    s.resposta = (route) =>
      route.fulfill({
        status: 409,
        json: {
          error: "O modelo foi alterado por outra pessoa. Recarregue para ver a versão atual.",
          revision: 5,
        },
      });
    s.trocar([{ ...template(TEMPLATE, "Boas-vindas (outra aba)"), revision: 5 }]);
    await salvar.click();
    await expect(page.getByRole("alert")).toHaveText(
      "O modelo foi alterado por outra pessoa. Recarregue para ver a versão atual.",
    );
    await expect(recarregar).toBeVisible();
    await claroEEscuro(page, foto, "html-7-409");
    await recarregar.click();
    await expect(page.getByLabel("Nome do modelo")).toHaveValue("Boas-vindas (outra aba)");
    await expect(campoHtml(page)).toHaveValue(htmlDe("Boas-vindas (outra aba)"));
    await expect(page.getByRole("alert")).toHaveCount(0);
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible();
    s.resposta = null;
    await page.getByLabel("Nome do modelo").fill("Boas-vindas, versão 6");
    await salvar.click();
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible({ timeout: 30_000 });
    expect(s.salvos.at(-1)!.corpo).toMatchObject({ id: TEMPLATE, revision: 5, kind: "html" });
  });

  await test.step("404: Não encontrado.", async () => {
    s.resposta = (route) =>
      route.fulfill({ status: 404, json: { error: "Modelo não encontrado." } });
    await page.getByLabel("Nome do modelo").fill("Boas-vindas, versão 7");
    await salvar.click();
    await expect(page.getByRole("alert")).toHaveText("Não encontrado.");
    await expect(recarregar).toHaveCount(0);
    await claroEEscuro(page, foto, "html-8-404");
  });
  expect(s.bloqueados).toEqual([]);
});

// Save que deu certo e releitura que falhou: a tela não tem a versão final, então avisa, oferece Recarregar e continua
// "Não salvo". Recarregar relê e põe o HTML salvo no campo (o modelo novo vai para o endereço do id).
const RELEITURA_FALHOU = "Salvo, mas não deu para trazer a versão final. Recarregue a página.";
test("HTML pronto: save ok com releitura que falha mostra o aviso e o Recarregar", async ({
  page,
}, testInfo) => {
  test.setTimeout(150_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const s = await htmlPronto(page, [template(TEMPLATE, "Boas-vindas da mentoria")]);
  let falhar = false;
  // Registrada depois, responde antes da leitura simulada.
  await page.route(/\/rest\/v1\/email_templates\?/, (route) =>
    falhar
      ? route.fulfill({
          status: 500,
          json: { code: "XX000", message: "falhou", details: null, hint: null },
        })
      : route.fallback(),
  );
  const salvar = page.getByRole("button", { name: "Salvar" });
  const recarregar = page.getByRole("button", { name: "Recarregar" });
  const naoSalvo = page.getByRole("status").filter({ hasText: "Não salvo" });

  await test.step("modelo existente: aviso, Recarregar e Não salvo", async () => {
    await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
    await expect(campoHtml(page)).toHaveValue(htmlDe("Boas-vindas da mentoria"), {
      timeout: 30_000,
    });
    falhar = true;
    await campoHtml(page).fill(HTML_COLADO);
    await salvar.click();
    await expect(page.getByRole("alert")).toHaveText(RELEITURA_FALHOU, { timeout: 30_000 });
    await expect(recarregar).toBeVisible();
    await expect(naoSalvo).toBeVisible();
    // O campo fica com o que estava na tela, não com o HTML salvo.
    await expect(campoHtml(page)).toHaveValue(HTML_COLADO);
    expect(s.salvos).toHaveLength(1);
    await claroEEscuro(page, foto, "html-9-releitura-falhou");
    falhar = false;
    await recarregar.click();
    await expect(campoHtml(page)).toHaveValue(HTML_SALVO);
    await expect(page.getByRole("alert")).toHaveCount(0);
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible();
  });

  await test.step("modelo novo: continua em /novo até o Recarregar, que leva ao id salvo", async () => {
    await page.goto("/email/templates/novo");
    await campoHtml(page).fill(HTML_COLADO, { timeout: 30_000 });
    await page.getByLabel("Nome do modelo").fill("Aula ao vivo de novembro");
    falhar = true;
    await salvar.click();
    await expect(page.getByRole("alert")).toHaveText(RELEITURA_FALHOU, { timeout: 30_000 });
    await expect(page).toHaveURL(/\/email\/templates\/novo$/);
    await expect(naoSalvo).toBeVisible();
    falhar = false;
    await recarregar.click();
    await expect(page).toHaveURL(new RegExp(`/email/templates/${NOVO}\\?aba=codigo$`), {
      timeout: 30_000,
    });
    await expect(campoHtml(page)).toHaveValue(HTML_SALVO);
    // O save seguinte ao Recarregar teria ido para o mesmo id: um só modelo novo foi criado.
    expect(s.salvos.filter((x) => !("id" in x.corpo))).toHaveLength(1);
  });
  expect(s.bloqueados).toEqual([]);
});

// B26a (Manywolf docs/lovable-prompts/email-2.md): edição sem código, simulada. A mw-email-template responde editaveis
// (itens e avisos da revisão), edit (troca pelos ids com a revisão; 409 se ela mudou) e a prévia com marcar (a classe
// mw-e-<id> em cada editável). A imagem é um SVG embutido: nada sai para fora.
type ItemSimulado = {
  id: string;
  tipo: "texto" | "botao" | "imagem";
  texto?: string;
  link?: string | null;
  src?: string;
};
const SVG =
  "data:image/svg+xml;utf8,%3Csvg xmlns='http://www.w3.org/2000/svg' width='200' height='80'%3E%3Crect width='200' height='80' fill='%235C02C2'/%3E%3C/svg%3E";
const IMAGEM_FORA =
  "Imagem fora do WolFlow: pode não carregar. Salve o modelo de novo para trazer a imagem.";
const ERRO_LINK = "O link precisa começar com https:// e ter até 2.048 caracteres.";
const CONFLITO = "O modelo foi alterado por outra pessoa. Recarregue para ver a versão atual.";
// B26e (email-5.md): a nota do painel da imagem, só nele.
const NOTA_IMAGEM =
  "Se esta imagem tem texto, ele faz parte dela e não muda por aqui. Para mudar o texto, troque a imagem no modelo (aba Código) ou no programa em que ela foi feita.";

async function edicaoSimulada(page: Page) {
  const s = {
    revisao: 2,
    itens: [
      { id: "t1", tipo: "texto", texto: "Olá, a aula de hoje começa às 20h." },
      { id: "b1", tipo: "botao", texto: "Garantir minha vaga", link: null },
      { id: "i1", tipo: "imagem", src: SVG, link: "https://exemplo.com.br/capa" },
    ] as ItemSimulado[],
    leituras: 0,
    edicoes: [] as Record<string, unknown>[],
    resposta: null as null | ((route: Route) => Promise<void>),
    // HTML a mais no fim do e-mail marcado (um <script>, um bloco alto para rolar).
    extra: "",
  };
  const avisos = () => [
    ...s.itens
      .filter((i) => i.tipo === "botao" && !i.link)
      .map((i) => ({ type: "button_no_link", id: i.id, rotulo: i.texto ?? "" })),
    ...s.itens
      .filter((i) => i.tipo === "imagem")
      .map((i) => ({ type: "image_not_ours", id: i.id, src: i.src })),
  ];
  const editaveis = () => ({ items: s.itens, warnings: avisos() });
  const html = () =>
    `<!doctype html><html><body style="margin:0;font-family:Arial">${s.itens
      .map((i) =>
        i.tipo === "texto"
          ? `<p class="mw-e-${i.id}" style="padding:16px;font-size:18px">${i.texto}</p>`
          : i.tipo === "botao"
            ? `<a class="mw-e-${i.id}" href="${i.link ?? "https://exemplo.com.br/"}" style="display:inline-block;margin:16px;padding:12px 20px;background:#5C02C2;color:#fff">${i.texto}</a>`
            : `<a href="${i.link ?? "#"}"><img class="mw-e-${i.id}" src="${SVG}" width="200" height="80" alt=""></a>`,
      )
      .join("")}${s.extra}</body></html>`;
  await page.route(/\/functions\/v1\/mw-email-template\/editaveis/, (route) => {
    s.leituras += 1;
    return route.fulfill({ json: { revision: s.revisao, ...editaveis() } });
  });
  await page.route(/\/functions\/v1\/mw-email-template\/preview/, (route) =>
    corpo(route)["marcar"] === true
      ? route.fulfill({ json: { html: html(), warnings: [] } })
      : route.fallback(),
  );
  await page.route(/\/functions\/v1\/mw-email-template\/edit\?/, (route) => {
    const c = corpo(route);
    s.edicoes.push(c);
    if (s.resposta) return s.resposta(route);
    if (c["revision"] !== s.revisao) {
      return route.fulfill({ status: 409, json: { error: CONFLITO, revision: s.revisao } });
    }
    for (const e of c["edits"] as { id: string; texto?: string; link?: string }[]) {
      const item = s.itens.find((i) => i.id === e.id)!;
      if (e.texto !== undefined) item.texto = e.texto;
      if (e.link !== undefined) item.link = e.link;
    }
    s.revisao += 1;
    return route.fulfill({
      json: {
        template: { id: TEMPLATE, revision: s.revisao, html: html(), text: "", variables: [] },
        editaveis: editaveis(),
        warnings: [],
      },
    });
  });
  return s;
}

const previaEditavel = (page: Page) =>
  page.frameLocator('iframe[title="Prévia do modelo sem código"]');
const painel = (page: Page, nome: string) => page.getByRole("dialog", { name: nome });
const itensDoModelo = (page: Page) =>
  page.getByRole("list", { name: "Itens do modelo" }).getByRole("listitem");
// Um <script> no HTML marcado: com sandbox="allow-same-origin" e sem allow-scripts, nada dele roda (nem o título, nem a
// marca no body, nem a mensagem para a página).
const SCRIPT_NA_PREVIA =
  "<script>document.title = 'rodou'; document.body.dataset.rodou = '1'; parent.postMessage('rodou', '*');</script>";
async function esperarScriptQueNaoRoda(page: Page) {
  await page.evaluate(() => {
    const w = window as unknown as { __mensagens: unknown[] };
    w.__mensagens = [];
    window.addEventListener("message", (e) => w.__mensagens.push(e.data));
  });
  const iframe = page.locator('iframe[title="Prévia do modelo sem código"]');
  await expect(iframe).toHaveAttribute("sandbox", "allow-same-origin", { timeout: 30_000 });
  await expect(previaEditavel(page).locator("script")).toHaveCount(1, { timeout: 30_000 });
  const doEmail = previaEditavel(page).locator("body");
  expect(await doEmail.evaluate(() => document.title)).not.toBe("rodou");
  expect(await doEmail.evaluate((b) => b.dataset["rodou"] ?? null)).toBeNull();
  expect(
    await page.evaluate(() => (window as unknown as { __mensagens: unknown[] }).__mensagens),
    "o <script> da prévia editável não executa",
  ).toEqual([]);
}
// O clique na prévia cai na camada por cima do iframe (o e-mail não roda script): o mouse vai ao ponto do editável.
async function clicarNaPrevia(page: Page, classe: string, nome: string) {
  await previaEditavel(page).locator(`.${classe}`).click({ force: true });
  await expect(painel(page, nome)).toBeVisible();
}

test("editar sem código: lista, avisos, clique na prévia e na lista, texto e link, 409, 413 e 422; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await templatesSimulados(page, () => [template(TEMPLATE, "Boas-vindas da mentoria")]);
  await previaSimulada(page);
  const s = await edicaoSimulada(page);
  s.extra = SCRIPT_NA_PREVIA;
  const avisos = page.getByRole("list", { name: "Avisos do modelo" }).getByRole("listitem");

  await test.step("abre em Editar sem código: a lista, os avisos e a prévia marcada", async () => {
    await page.goto(`/email/templates/${TEMPLATE}`);
    await esperarScriptQueNaoRoda(page);
    await expect(page.getByRole("tab", { name: "Editar sem código" })).toHaveAttribute(
      "aria-selected",
      "true",
      { timeout: 30_000 },
    );
    await expect(itensDoModelo(page)).toHaveCount(3);
    await expect(itensDoModelo(page).nth(1)).toContainText("Garantir minha vaga");
    await expect(itensDoModelo(page).nth(1)).toContainText("Sem link");
    await expect(avisos).toHaveText(["Botão sem link: Garantir minha vaga", IMAGEM_FORA]);
    // Quem edita vê a mão e o contorno nos editáveis da prévia.
    await expect
      .poll(() =>
        previaEditavel(page)
          .locator(".mw-e-t1")
          .evaluate((el) => getComputedStyle(el).cursor),
      )
      .toBe("pointer");
    // Sem "editor antigo" e sem "Recriar em HTML pronto".
    await expect(page.getByText(/editor antigo/)).toHaveCount(0);
    await expect(page.getByRole("link", { name: "Recriar em HTML pronto" })).toHaveCount(0);
    await claroEEscuro(page, foto, "b26a-1-sem-codigo");
  });

  await test.step("texto pela prévia: o painel, salvar com a revisão e a prévia nova", async () => {
    await clicarNaPrevia(page, "mw-e-t1", "Texto");
    const texto = painel(page, "Texto").getByLabel(/^Texto/);
    await expect(texto).toHaveValue("Olá, a aula de hoje começa às 20h.");
    await expect(
      painel(page, "Texto").getByText(
        "O texto fica com o estilo do bloco; negrito ou cor de um trecho se perdem ao salvar.",
      ),
    ).toBeVisible();
    await expect(painel(page, "Texto").getByText(NOTA_IMAGEM)).toHaveCount(0);
    await texto.fill("Olá, a aula de hoje começa às 21h.");
    await claroEEscuro(page, foto, "b26a-2-painel-texto");
    await painel(page, "Texto").getByRole("button", { name: "Salvar" }).click();
    await expect(painel(page, "Texto")).toHaveCount(0);
    expect(s.edicoes.at(-1)).toEqual({
      template_id: TEMPLATE,
      revision: 2,
      edits: [{ id: "t1", texto: "Olá, a aula de hoje começa às 21h." }],
    });
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible();
    await expect(previaEditavel(page).locator(".mw-e-t1")).toHaveText(
      "Olá, a aula de hoje começa às 21h.",
    );
  });

  await test.step("link pela lista: https:// conferido antes, só o link vai e o aviso sai", async () => {
    await itensDoModelo(page).nth(1).getByRole("button").click();
    const link = painel(page, "Botão").getByLabel("Link", { exact: true });
    await expect(painel(page, "Botão").getByLabel("Texto do botão")).toHaveValue(
      "Garantir minha vaga",
    );
    const antes = s.edicoes.length;
    await link.fill("javascript:alert(1)");
    await painel(page, "Botão").getByRole("button", { name: "Salvar" }).click();
    await expect(painel(page, "Botão").getByText(ERRO_LINK)).toBeVisible();
    expect(s.edicoes).toHaveLength(antes);
    await link.fill("https://exemplo.com.br/vaga");
    await painel(page, "Botão").getByRole("button", { name: "Salvar" }).click();
    await expect(painel(page, "Botão")).toHaveCount(0);
    expect(s.edicoes.at(-1)).toEqual({
      template_id: TEMPLATE,
      revision: 3,
      edits: [{ id: "b1", link: "https://exemplo.com.br/vaga" }],
    });
    await expect(avisos).toHaveText([IMAGEM_FORA]);
    await expect(itensDoModelo(page).nth(1)).toContainText("https://exemplo.com.br/vaga");
  });

  await test.step("link com espaço no fim não conta como troca", async () => {
    await itensDoModelo(page).nth(1).getByRole("button").click();
    const antes = s.edicoes.length;
    await painel(page, "Botão")
      .getByLabel("Link", { exact: true })
      .fill("https://exemplo.com.br/vaga   ");
    await painel(page, "Botão").getByRole("button", { name: "Salvar" }).click();
    await expect(painel(page, "Botão").getByRole("alert")).toHaveText("Nenhuma troca para salvar.");
    expect(s.edicoes).toHaveLength(antes);
    await page.keyboard.press("Escape");
    await expect(painel(page, "Botão")).toHaveCount(0);
  });

  await test.step("clique num link da prévia abre o painel e não navega", async () => {
    await clicarNaPrevia(page, "mw-e-b1", "Botão");
    await expect(painel(page, "Botão").getByText(NOTA_IMAGEM)).toHaveCount(0);
    // A prévia continua no e-mail: o link foi cancelado e o iframe não saiu do lugar.
    await expect(previaEditavel(page).locator(".mw-e-t1")).toHaveCount(1);
    expect(
      await previaEditavel(page)
        .locator("body")
        .evaluate(() => location.href),
    ).toBe("about:srcdoc");
    await page.keyboard.press("Escape");
    await expect(painel(page, "Botão")).toHaveCount(0);
  });

  await test.step("aviso clicável: a imagem abre com o link dela", async () => {
    await avisos.filter({ hasText: IMAGEM_FORA }).getByRole("button").click();
    await expect(painel(page, "Imagem").getByLabel("Link da imagem")).toHaveValue(
      "https://exemplo.com.br/capa",
    );
    // B26e: a nota logo abaixo da miniatura e antes de "Link da imagem".
    const nota = painel(page, "Imagem").getByText(NOTA_IMAGEM);
    await expect(nota).toBeVisible();
    const y = async (l: Locator) => (await l.boundingBox())!.y;
    expect(await y(nota)).toBeGreaterThan(
      await y(painel(page, "Imagem").getByRole("img", { name: "Imagem do modelo" })),
    );
    expect(await y(nota)).toBeLessThan(await y(painel(page, "Imagem").getByText("Link da imagem")));
    await page.screenshot({ path: foto("b26e-painel-imagem"), animations: "disabled" });
    await page.keyboard.press("Escape");
  });

  await test.step("413 e 422 com o texto da tela e da Edge, no painel", async () => {
    s.resposta = (route) =>
      route.fulfill({ status: 413, json: { error: "O modelo pode ter até 256 KB." } });
    await itensDoModelo(page).nth(0).getByRole("button").click();
    const texto = painel(page, "Texto").getByLabel(/^Texto/);
    await texto.fill("Outro texto.");
    await painel(page, "Texto").getByRole("button", { name: "Salvar" }).click();
    await expect(painel(page, "Texto").getByRole("alert")).toHaveText(
      "O modelo pode ter até 256 KB.",
    );
    s.resposta = (route) =>
      route.fulfill({ status: 422, json: { error: "Duas trocas no mesmo trecho do modelo." } });
    await painel(page, "Texto").getByRole("button", { name: "Salvar" }).click();
    await expect(painel(page, "Texto").getByRole("alert")).toHaveText(
      "Duas trocas no mesmo trecho do modelo.",
    );
    s.resposta = null;
    await page.keyboard.press("Escape");
  });

  await test.step("409: a mensagem e Recarregar relê a lista", async () => {
    s.revisao += 1;
    await itensDoModelo(page).nth(0).getByRole("button").click();
    await painel(page, "Texto")
      .getByLabel(/^Texto/)
      .fill("Texto de outra aba.");
    await painel(page, "Texto").getByRole("button", { name: "Salvar" }).click();
    await expect(painel(page, "Texto").getByRole("alert")).toHaveText(CONFLITO);
    await claroEEscuro(page, foto, "b26a-3-conflito");
    const leituras = s.leituras;
    await painel(page, "Texto").getByRole("button", { name: "Recarregar" }).click();
    await expect(painel(page, "Texto")).toHaveCount(0);
    await expect.poll(() => s.leituras).toBeGreaterThan(leituras);
  });

  await test.step("390 px: a lista acima da prévia, sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "b26a-4-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("viewer: a prévia e a lista, sem painel nem contorno", async () => {
    await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
      const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
      await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
    });
    await page.goto(`/email/templates/${TEMPLATE}`);
    await expect(itensDoModelo(page)).toHaveCount(3, { timeout: 30_000 });
    await expect(
      page.getByRole("list", { name: "Itens do modelo" }).getByRole("button"),
    ).toHaveCount(0);
    await expect
      .poll(() =>
        previaEditavel(page)
          .locator(".mw-e-t1")
          .evaluate((el) => getComputedStyle(el).cursor),
      )
      .not.toBe("pointer");
    await previaEditavel(page).locator(".mw-e-t1").click({ force: true });
    await expect(page.getByRole("dialog")).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});

// No toque não há camada por cima do iframe: arrastar sobre a prévia rola o e-mail, tocar num link não navega e a
// edição é pela lista "Textos e links".
test.describe("toque a 390 px", () => {
  test.use({ hasTouch: true, viewport: { width: 390, height: 844 } });

  test("editar sem código no toque: a prévia rola, o link não navega e a lista abre o item", async ({
    page,
  }, testInfo) => {
    test.setTimeout(180_000);
    const foto = (n: string) => testInfo.outputPath(`${n}.png`);
    const bloqueados = await soLeitura(page);
    await entrar(page);
    await templatesSimulados(page, () => [template(TEMPLATE, "Boas-vindas da mentoria")]);
    await previaSimulada(page);
    const s = await edicaoSimulada(page);
    s.extra = `<div style="height:2400px;background:linear-gradient(#fff,#eee)"></div>${SCRIPT_NA_PREVIA}`;
    const iframe = page.locator('iframe[title="Prévia do modelo sem código"]');
    const rolagem = () =>
      previaEditavel(page)
        .locator("body")
        .evaluate(() => window.scrollY);

    await test.step("sem camada sobre a prévia; o <script> não roda", async () => {
      await page.goto(`/email/templates/${TEMPLATE}`);
      await expect(itensDoModelo(page)).toHaveCount(3, { timeout: 30_000 });
      expect(await page.evaluate(() => matchMedia("(pointer: fine)").matches)).toBe(false);
      await esperarScriptQueNaoRoda(page);
      await expect(iframe.locator("xpath=following-sibling::*")).toHaveCount(0);
      await expect
        .poll(() =>
          previaEditavel(page)
            .locator(".mw-e-t1")
            .evaluate((el) => getComputedStyle(el).cursor),
        )
        .not.toBe("pointer");
    });

    await test.step("arrastar sobre a prévia rola o e-mail", async () => {
      await iframe.scrollIntoViewIfNeeded();
      const caixa = (await iframe.boundingBox())!;
      const x = Math.round(caixa.x + caixa.width / 2);
      const y0 = Math.round(Math.min(caixa.y + caixa.height - 40, 800));
      expect(await rolagem()).toBe(0);
      const cdp = await page.context().newCDPSession(page);
      await cdp.send("Input.dispatchTouchEvent", {
        type: "touchStart",
        touchPoints: [{ x, y: y0 }],
      });
      for (let i = 1; i <= 10; i++) {
        await cdp.send("Input.dispatchTouchEvent", {
          type: "touchMove",
          touchPoints: [{ x, y: y0 - i * 30 }],
        });
      }
      await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
      await expect.poll(rolagem).toBeGreaterThan(0);
      console.log(`rolagem do e-mail depois do arraste: ${await rolagem()}`);
      expect(
        await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
      ).toBe(true);
      await claroEEscuro(page, foto, "b26a-7-toque-rolou");
    });

    await test.step("tocar no botão da prévia não abre painel nem navega", async () => {
      await previaEditavel(page).locator(".mw-e-b1").scrollIntoViewIfNeeded();
      const b = (await previaEditavel(page).locator(".mw-e-b1").boundingBox())!;
      await page.touchscreen.tap(b.x + b.width / 2, b.y + b.height / 2);
      await expect(page.getByRole("dialog")).toHaveCount(0);
      expect(
        await previaEditavel(page)
          .locator("body")
          .evaluate(() => location.href),
      ).toBe("about:srcdoc");
      await expect(previaEditavel(page).locator(".mw-e-t1")).toHaveCount(1);
    });

    await test.step("a lista Textos e links abre o item", async () => {
      await itensDoModelo(page).nth(1).getByRole("button").tap();
      await expect(painel(page, "Botão")).toBeVisible();
      await expect(painel(page, "Botão").getByLabel("Texto do botão")).toHaveValue(
        "Garantir minha vaga",
      );
      await claroEEscuro(page, foto, "b26a-8-toque-lista");
    });
    expect(bloqueados).toEqual([]);
  });
});

// B26f (Manywolf docs/lovable-prompts/email-7.md): todo texto aceita link. A lista mostra o link do texto só quando ele
// existe (sem "Sem link"); o painel do texto tem "Link (opcional)", a ajuda e, com link, "Tirar link". Só o que mudou vai:
// texto, link aparado, link: null (tirar) ou os dois. Simulado; capturas sem espera fixa.
test("B26f link no texto: pôr, trocar só o texto, tirar, campo vazio, inválido sem pedido e 409; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await templatesSimulados(page, () => [template(TEMPLATE, "Boas-vindas da mentoria")]);
  await previaSimulada(page);
  const s = await edicaoSimulada(page);
  s.itens = [
    { id: "t1", tipo: "texto", texto: "Faca do chef 8 polegadas" },
    { id: "t2", tipo: "texto", texto: "Ver a coleção", link: "https://exemplo.com.br/colecao" },
    { id: "b1", tipo: "botao", texto: "Comprar", link: "https://exemplo.com.br/comprar" },
  ];
  const AJUDA = "Com link, o texto inteiro fica clicável, com a mesma cor.";
  const linkDoTexto = () => painel(page, "Texto").getByLabel("Link (opcional)");
  const salvar = () => painel(page, "Texto").getByRole("button", { name: "Salvar" }).click();
  const ultima = () => s.edicoes.at(-1)!["edits"];

  await test.step("a lista: o texto sem link fica sem a linha do link; o com link mostra o link", async () => {
    await page.goto(`/email/templates/${TEMPLATE}`);
    await expect(itensDoModelo(page)).toHaveCount(3, { timeout: 30_000 });
    await expect(itensDoModelo(page).nth(0)).toHaveText(/Faca do chef 8 polegadas$/);
    await expect(itensDoModelo(page).nth(0)).not.toContainText("Sem link");
    await expect(itensDoModelo(page).nth(1)).toContainText("https://exemplo.com.br/colecao");
    await expect(itensDoModelo(page).nth(2)).toContainText("https://exemplo.com.br/comprar");
  });

  await test.step("texto sem link: o campo vazio, a ajuda e sem Tirar link; inválido não manda nada", async () => {
    await itensDoModelo(page).nth(0).getByRole("button").click();
    await expect(linkDoTexto()).toHaveValue("");
    await expect(painel(page, "Texto").getByText(AJUDA)).toBeVisible();
    await expect(painel(page, "Texto").getByRole("button", { name: "Tirar link" })).toHaveCount(0);
    const antes = s.edicoes.length;
    for (const ruim of [
      "javascript:alert(1)",
      "http://exemplo.com.br/produto",
      "https://exemplo .com",
    ]) {
      await linkDoTexto().fill(ruim);
      await salvar();
      await expect(painel(page, "Texto").getByText(ERRO_LINK)).toBeVisible();
    }
    expect(s.edicoes).toHaveLength(antes);
  });

  await test.step("pôr o link: vai só o link, aparado; a lista mostra o link", async () => {
    await linkDoTexto().fill("  https://exemplo.com.br/produto  ");
    await page.screenshot({ path: foto("b26f-1-painel-texto-link"), animations: "disabled" });
    await salvar();
    await expect(painel(page, "Texto")).toHaveCount(0);
    expect(ultima()).toEqual([{ id: "t1", link: "https://exemplo.com.br/produto" }]);
    await expect(itensDoModelo(page).nth(0)).toContainText("https://exemplo.com.br/produto");
  });

  await test.step("texto com link: o campo preenchido e Tirar link; trocar só o texto manda só o texto", async () => {
    await itensDoModelo(page).nth(0).getByRole("button").click();
    await expect(linkDoTexto()).toHaveValue("https://exemplo.com.br/produto");
    await expect(painel(page, "Texto").getByRole("button", { name: "Tirar link" })).toBeVisible();
    await page.screenshot({ path: foto("b26f-2-painel-com-link"), animations: "disabled" });
    await painel(page, "Texto")
      .getByLabel(/^Texto/)
      .fill("Faca do chef 10 polegadas");
    await salvar();
    await expect(painel(page, "Texto")).toHaveCount(0);
    expect(ultima()).toEqual([{ id: "t1", texto: "Faca do chef 10 polegadas" }]);
  });

  await test.step("Tirar link: manda link null e a lista fica sem a linha do link", async () => {
    await itensDoModelo(page).nth(0).getByRole("button").click();
    await painel(page, "Texto").getByRole("button", { name: "Tirar link" }).click();
    await expect(painel(page, "Texto")).toHaveCount(0);
    expect(ultima()).toEqual([{ id: "t1", link: null }]);
    await expect(itensDoModelo(page).nth(0)).toHaveText(/Faca do chef 10 polegadas$/);
  });

  await test.step("texto com link e o campo vazio: tirar o link junto com o texto novo", async () => {
    await itensDoModelo(page).nth(1).getByRole("button").click();
    await painel(page, "Texto")
      .getByLabel(/^Texto/)
      .fill("Ver a coleção inteira");
    await linkDoTexto().fill("");
    await salvar();
    await expect(painel(page, "Texto")).toHaveCount(0);
    expect(ultima()).toEqual([{ id: "t2", texto: "Ver a coleção inteira", link: null }]);
    await expect(itensDoModelo(page).nth(1)).not.toContainText("https://exemplo.com.br/colecao");
  });

  await test.step("texto sem link com o campo vazio: o link não vai", async () => {
    await itensDoModelo(page).nth(1).getByRole("button").click();
    await painel(page, "Texto")
      .getByLabel(/^Texto/)
      .fill("Coleção");
    await salvar();
    await expect(painel(page, "Texto")).toHaveCount(0);
    expect(ultima()).toEqual([{ id: "t2", texto: "Coleção" }]);
  });

  await test.step("422 com o texto do servidor e 409 com Recarregar", async () => {
    s.resposta = (route) =>
      route.fulfill({ status: 422, json: { error: "Este item não tem link." } });
    await itensDoModelo(page).nth(0).getByRole("button").click();
    await linkDoTexto().fill("https://exemplo.com.br/outro");
    await salvar();
    await expect(painel(page, "Texto").getByRole("alert")).toHaveText("Este item não tem link.");
    s.resposta = null;
    s.revisao += 1;
    await salvar();
    await expect(painel(page, "Texto").getByRole("alert")).toHaveText(CONFLITO);
    const leituras = s.leituras;
    await painel(page, "Texto").getByRole("button", { name: "Recarregar" }).click();
    await expect(painel(page, "Texto")).toHaveCount(0);
    await expect.poll(() => s.leituras).toBeGreaterThan(leituras);
  });

  await test.step("390 px: o painel do texto com link, sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    await itensDoModelo(page).nth(0).getByRole("button").click();
    await linkDoTexto().fill("https://exemplo.com.br/produto");
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await page.screenshot({ path: foto("b26f-3-painel-390"), animations: "disabled" });
    await page.keyboard.press("Escape");
  });
  expect(bloqueados).toEqual([]);
});

// B29 (Manywolf docs/lovable-prompts/email-6.md): apagar modelo. A RPC email_template_archive simulada ({ p_id } → true;
// 22023 e 42501 com a frase do banco; P0002). A lista é a tabela simulada: o modelo apagado sai dela. Sem espera fixa.
const MODELO_2 = "00000000-0000-4000-8000-0000000000f2";
const EM_USO =
  "Este modelo está na campanha 'Black de novembro', que ainda vai ser enviada. Troque o modelo dela antes de apagar.";

async function apagarSimulado(page: Page) {
  const s = {
    modelos: [
      template(TEMPLATE, "Boas-vindas da mentoria"),
      template(MODELO_2, "Oferta de novembro"),
    ] as Record<string, unknown>[],
    pedidos: [] as Record<string, unknown>[],
    resposta: null as null | { status: number; json: unknown },
  };
  await templatesSimulados(page, () => s.modelos);
  await page.route(/\/rest\/v1\/rpc\/email_template_archive/, async (route) => {
    const c = corpo(route);
    s.pedidos.push(c);
    // Demora um pouco: dá tempo de um segundo clique chegar (e ser barrado).
    await new Promise((r) => setTimeout(r, 300));
    if (s.resposta) return route.fulfill(s.resposta);
    s.modelos = s.modelos.filter((m) => m["id"] !== c["p_id"]);
    return route.fulfill({ json: true });
  });
  return s;
}
const erroBanco = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});
const confirmacao = (page: Page, nome: string) =>
  page.getByRole("alertdialog", { name: `Apagar o modelo '${nome}'?` });
async function abrirApagar(page: Page, nome: string) {
  await page.getByRole("button", { name: `Mais ações do modelo ${nome}` }).click();
  await page.getByRole("menuitem", { name: "Apagar" }).click();
  await expect(confirmacao(page, nome)).toBeVisible();
}

test("B29 apagar modelo: confirmação, Cancelar, recusas, clique duplo, lista sem recarregar, editor e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await previaSimulada(page);
  const s = await apagarSimulado(page);
  const modelos = page.getByRole("list", { name: "Modelos" }).getByRole("listitem");
  const status = page.getByRole("status").filter({ hasText: "Modelo apagado." });

  await test.step("o menu do cartão não abre o modelo; a confirmação com o texto exato", async () => {
    await page.goto("/email/templates");
    await expect(modelos).toHaveCount(2, { timeout: 30_000 });
    await abrirApagar(page, "Oferta de novembro");
    await expect(page).toHaveURL(/\/email\/templates$/);
    const c = confirmacao(page, "Oferta de novembro");
    // O título e o texto exatos: "Apagar o modelo '<nome>'? Ele some da lista. Campanhas já enviadas não mudam."
    await expect(c).toHaveAccessibleName("Apagar o modelo 'Oferta de novembro'?");
    await expect(c).toHaveAccessibleDescription(
      "Ele some da lista. Campanhas já enviadas não mudam.",
    );
    await expect(c.getByRole("button", { name: "Cancelar" })).toBeVisible();
    await expect(c.getByRole("button", { name: "Apagar", exact: true })).toBeVisible();
    await claroEEscuro(page, foto, "b29-1-confirmacao");
  });

  await test.step("Cancelar fecha sem chamar o servidor", async () => {
    await confirmacao(page, "Oferta de novembro").getByRole("button", { name: "Cancelar" }).click();
    await expect(confirmacao(page, "Oferta de novembro")).toHaveCount(0);
    expect(s.pedidos).toEqual([]);
    await expect(modelos).toHaveCount(2);
  });

  await test.step("22023: a frase do banco dentro da confirmação e Apagar desligado; o modelo fica", async () => {
    s.resposta = erroBanco(400, "22023", EM_USO);
    await abrirApagar(page, "Oferta de novembro");
    const c = confirmacao(page, "Oferta de novembro");
    await c.getByRole("button", { name: "Apagar", exact: true }).click();
    await expect(c.getByRole("alert")).toHaveText(EM_USO);
    await expect(c.getByRole("button", { name: "Apagar", exact: true })).toBeDisabled();
    expect(s.pedidos).toEqual([{ p_id: MODELO_2 }]);
    await claroEEscuro(page, foto, "b29-2-em-uso");
    await c.getByRole("button", { name: "Cancelar" }).click();
    await expect(modelos).toHaveCount(2);
  });

  await test.step("42501 com a frase do banco e P0002 Não encontrado.", async () => {
    s.resposta = erroBanco(403, "42501", "Só admin e editor podem arquivar modelos de e-mail.");
    await abrirApagar(page, "Oferta de novembro");
    const c = confirmacao(page, "Oferta de novembro");
    await c.getByRole("button", { name: "Apagar", exact: true }).click();
    await expect(c.getByRole("alert")).toHaveText(
      "Só admin e editor podem arquivar modelos de e-mail.",
    );
    s.resposta = erroBanco(404, "P0002", "Modelo não encontrado.");
    await c.getByRole("button", { name: "Apagar", exact: true }).click();
    await expect(c.getByRole("alert")).toHaveText("Não encontrado.");
    await c.getByRole("button", { name: "Cancelar" }).click();
    s.resposta = null;
  });

  await test.step("apagar: clique duplo, um pedido só; sai da lista sem recarregar a página", async () => {
    await page.evaluate(() => {
      (window as unknown as { __mesmaPagina: boolean }).__mesmaPagina = true;
    });
    const antes = s.pedidos.length;
    await abrirApagar(page, "Oferta de novembro");
    await confirmacao(page, "Oferta de novembro")
      .getByRole("button", { name: "Apagar", exact: true })
      .evaluate((b) => {
        (b as HTMLButtonElement).click();
        (b as HTMLButtonElement).click();
      });
    await expect(confirmacao(page, "Oferta de novembro")).toHaveCount(0);
    expect(s.pedidos.slice(antes)).toEqual([{ p_id: MODELO_2 }]);
    await expect(modelos).toHaveCount(1);
    await expect(page.getByText("Oferta de novembro")).toHaveCount(0);
    await expect(status).toBeVisible();
    expect(
      await page.evaluate(
        () => (window as unknown as { __mesmaPagina?: boolean }).__mesmaPagina ?? false,
      ),
    ).toBe(true);
  });

  await test.step("390 px: a confirmação cabe, sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    await abrirApagar(page, "Boas-vindas da mentoria");
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    const caixa = await confirmacao(page, "Boas-vindas da mentoria").boundingBox();
    expect(caixa!.width).toBeLessThanOrEqual(390);
    await page.screenshot({ path: foto("b29-3-390"), animations: "disabled" });
    await confirmacao(page, "Boas-vindas da mentoria")
      .getByRole("button", { name: "Cancelar" })
      .click();
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("editor: Apagar no código ao lado de Salvar e no Editar sem código; volta à lista", async () => {
    await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
    await expect(page.getByRole("button", { name: "Salvar" })).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Apagar", exact: true })).toBeVisible();
    await page.goto(`/email/templates/${TEMPLATE}`);
    await expect(page.getByRole("tab", { name: "Editar sem código" })).toHaveAttribute(
      "aria-selected",
      "true",
      { timeout: 30_000 },
    );
    await page.getByRole("button", { name: "Apagar", exact: true }).click();
    await confirmacao(page, "Boas-vindas da mentoria")
      .getByRole("button", { name: "Apagar", exact: true })
      .click();
    await expect(page).toHaveURL(/\/email\/templates$/, { timeout: 30_000 });
    await expect(status).toBeVisible();
    await expect(
      page.getByText(
        "Nenhum modelo. Cole o HTML do seu e-mail, envie o arquivo .html ou importe do Figma.",
      ),
    ).toBeVisible();
    expect(s.pedidos.at(-1)).toEqual({ p_id: TEMPLATE });
  });
  expect(bloqueados).toEqual([]);
});

test("B29 viewer: sem o menu do cartão e sem Apagar no editor", async ({ page }) => {
  test.setTimeout(90_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await previaSimulada(page);
  const s = await apagarSimulado(page);
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });
  await page.goto("/email/templates");
  await expect(page.getByRole("list", { name: "Modelos" }).getByRole("listitem")).toHaveCount(2, {
    timeout: 30_000,
  });
  await expect(page.getByRole("button", { name: /^Mais ações do modelo/ })).toHaveCount(0);
  await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
  await expect(page.getByRole("textbox", { name: "Nome do modelo" })).toBeVisible({
    timeout: 30_000,
  });
  await expect(page.getByRole("button", { name: "Apagar", exact: true })).toHaveCount(0);
  await page.goto(`/email/templates/${TEMPLATE}`);
  await expect(page.getByRole("button", { name: "Apagar", exact: true })).toHaveCount(0);
  expect(s.pedidos).toEqual([]);
  expect(bloqueados).toEqual([]);
});

test("modelo em blocos (MJML): abre em Editar sem código, sem o aviso do editor antigo nem Recriar; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await emailDaSessao(page, EMAIL_SIMULADO);
  await templatesSimulados(page, () => [template(TEMPLATE, "Newsletter de outubro", "", "blocks")]);
  const previas = await previaSimulada(page);
  const s = await edicaoSimulada(page);
  const envios: Record<string, unknown>[] = [];
  await page.route(/\/functions\/v1\/mw-email-send-test/, (route) => {
    envios.push(corpo(route));
    return route.fulfill({ json: { enviados: 1 } });
  });

  await test.step("editável: a lista e a prévia, sem abas, sem o aviso antigo nem Recriar", async () => {
    await page.goto(`/email/templates/${TEMPLATE}`);
    await expect(itensDoModelo(page)).toHaveCount(3, { timeout: 30_000 });
    await expect(page.getByRole("tab")).toHaveCount(0);
    await expect(page.getByText(/editor antigo/)).toHaveCount(0);
    await expect(page.getByRole("link", { name: "Recriar em HTML pronto" })).toHaveCount(0);
    await expect(page.getByLabel("HTML do e-mail")).toHaveCount(0);
    await expect(page.getByLabel("Nome do modelo")).toHaveAttribute("readonly", "");
    await claroEEscuro(page, foto, "b26a-5-blocos");
  });

  await test.step("edita o texto do modelo em blocos", async () => {
    await clicarNaPrevia(page, "mw-e-t1", "Texto");
    await painel(page, "Texto")
      .getByLabel(/^Texto/)
      .fill("Newsletter de novembro.");
    await painel(page, "Texto").getByRole("button", { name: "Salvar" }).click();
    await expect(painel(page, "Texto")).toHaveCount(0);
    expect(s.edicoes.at(-1)).toMatchObject({
      revision: 2,
      edits: [{ id: "t1", texto: "Newsletter de novembro." }],
    });
  });

  await test.step("Enviar teste continua (B36: a janela com o e-mail da sessão)", async () => {
    await page.getByRole("button", { name: "Enviar teste" }).click();
    const janela = page.getByRole("dialog", { name: "Enviar teste" });
    await janela.getByRole("button", { name: "Enviar teste" }).click();
    await expect(janela.getByText(FRASE_ENVIADO)).toBeVisible();
    expect(envios).toEqual([{ template_id: TEMPLATE, emails: [EMAIL_SIMULADO] }]);
    await page.keyboard.press("Escape");
    await expect(janela).toHaveCount(0);
    // Só a prévia marcada: nenhuma prévia do código.
    expect(previas).toEqual([]);
  });

  await test.step("390 px", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "b26a-6-blocos-390", [emailNaTela(page)]);
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(bloqueados).toEqual([]);
});

// B26b (Manywolf docs/lovable-prompts/email-3.md) · Importar do Figma de volta, simulado: a RPC request_figma_import, a
// Edge mw-email-figma e a leitura de email_template_imports respondem pelo mock. Casos trazidos de 17f9550 (#332).
const IMPORTACAO = "00000000-0000-4000-8000-0000000000e1";
const LINK = "https://www.figma.com/design/AbCdEfGhIj1234/Wolf?node-id=12-34";
const CAMADAS = [
  { id: "1261:1230", nome: "Logo", motivo: "camada fora da convenção" },
  { id: "1261:1244", nome: "Group 33", motivo: "camada fora da convenção" },
  { id: "1261:1302", nome: "Group 1", motivo: "camada fora da convenção" },
];
// A dica antiga embaixo do campo saiu: repetia o passo a passo com outras palavras.
const DICA_ANTIGA =
  "Selecione o e-mail no Figma (o frame inteiro, não a seção) e use Copiar link para a seleção.";
const AJUDA = "Dicas para quem desenha no Figma";
const COMO_COPIAR = "Como copiar o link:";
const PASSOS = [
  "No Figma, clique com o botão direito no e-mail (a camada do e-mail, não a pasta acima dela).",
  "Copiar/colar como → Copiar link para a seleção.",
  "Cole aqui.",
];
const CONVENCAO = [
  "Copie o link do frame do e-mail (não de uma seção ou grupo). Largura de 600 px (aceita de 480 a 800).",
  "Empilhe as partes com auto layout vertical; ponha lado a lado com auto layout horizontal (até 3 colunas, ou 4 se forem só textos).",
  "Texto sempre como camada de texto e FORA da imagem: texto sobre imagem vira imagem e não dá para editar.",
  "Botão: dê à camada um nome que comece com botao ou button. O link pode ir no nome (botao | https://seulink.com) ou ser posto depois no WolFlow.",
  "Imagem com link: nome imagem | https://seulink.com.",
  "Logos e ícones podem ser vetores: viram imagem.",
  "Compartilhe o arquivo com a conta do Figma da Wolf.",
];
const FRASE_IMAGEM =
  "Logos, ícones e banners com texto sobre imagem viram imagem. Para editar um texto, deixe-o fora da imagem no Figma e importe de novo.";
const DEMORANDO =
  "A importação está demorando. Você pode sair; o modelo aparece na lista quando terminar.";

// Prova de que algo NÃO aconteceu, sem espera fixa: o page.clock adianta o tempo dos timers da página (a leitura a cada
// 2 s) e um pedido marcador sai depois; o que os timers tivessem disparado sai antes dele.
async function depoisDosTimers(page: Page) {
  await page.evaluate(() =>
    fetch(`${location.origin}/?barreira=${Date.now()}`, { cache: "no-store" }).then(
      () => null,
      () => null,
    ),
  );
}

async function figmaSimulado(page: Page) {
  const bloqueados = await soLeitura(page);
  await entrar(page);
  // O modelo que o Figma gera é em blocos (MJML): abre em "Editar sem código", com a lista e a prévia clicável.
  await templatesSimulados(page, () => [
    template(TEMPLATE, "Boas-vindas da mentoria"),
    template(NOVO, "Rei da Cutelaria", "", "blocks"),
  ]);
  const edicao = await edicaoSimulada(page);
  const s = {
    bloqueados,
    edicao,
    pedidos: [] as Record<string, unknown>[],
    edge: [] as Record<string, unknown>[],
    leituras: 0,
    atrasoPedido: 0,
    erroPedido: null as { status: number; code: string; message: string } | null,
    // Cada leitura devolve a próxima linha; a última se repete.
    linhas: [{ status: "running" }] as Record<string, unknown>[],
  };
  await page.route(/\/rest\/v1\/rpc\/request_figma_import/, async (route) => {
    s.pedidos.push(corpo(route));
    if (s.atrasoPedido) await new Promise((r) => setTimeout(r, s.atrasoPedido));
    if (s.erroPedido) {
      const { status, code, message } = s.erroPedido;
      return route.fulfill({ status, json: { code, message, details: null, hint: null } });
    }
    return route.fulfill({ json: IMPORTACAO });
  });
  await page.route(/\/functions\/v1\/mw-email-figma/, (route) => {
    s.edge.push(corpo(route));
    return route.fulfill({ status: 202, json: { import_id: IMPORTACAO, processado: false } });
  });
  await page.route(/\/rest\/v1\/email_template_imports\?/, (route) => {
    const linha = s.linhas[Math.min(s.leituras, s.linhas.length - 1)];
    s.leituras += 1;
    return route.fulfill({
      json: [
        {
          status: "running",
          template_id: null,
          fallback_layers: [],
          error_message: null,
          ...linha,
        },
      ],
    });
  });
  return s;
}

const botaoFigma = (page: Page) => page.getByRole("button", { name: "Importar do Figma" });

async function abrirImportar(page: Page) {
  await page.goto("/email/templates");
  await botaoFigma(page).click({ timeout: 30_000 });
  const janela = page.getByRole("dialog", { name: "Importar do Figma" });
  await expect(janela).toBeVisible();
  await expect(janela.getByText(COMO_COPIAR, { exact: true })).toBeVisible();
  await expect(janela.getByText(DICA_ANTIGA)).toHaveCount(0);
  await expect(janela.getByText(/o frame inteiro, não a seção/)).toHaveCount(0);
  return janela;
}

test("B26b Importar do Figma: ao lado de Novo modelo, convenção, done sem camadas, com 1 e com 3 em imagem, abre em Editar sem código; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(300_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const s = await figmaSimulado(page);

  await test.step("lista: Importar do Figma ao lado de Novo modelo", async () => {
    await page.goto("/email/templates");
    await expect(page.getByRole("list", { name: "Modelos" })).toBeVisible({ timeout: 30_000 });
    await expect(botaoFigma(page)).toBeVisible();
    await expect(page.getByRole("button", { name: "Novo modelo" })).toBeVisible();
    await claroEEscuro(page, foto, "figma-1-lista");
  });

  await test.step("janela: o passo a passo visível acima do campo do link", async () => {
    const janela = await abrirImportar(page);
    const passos = janela.getByRole("list", { name: COMO_COPIAR });
    await expect(janela.getByText(COMO_COPIAR, { exact: true })).toBeVisible();
    await expect(passos.getByRole("listitem")).toHaveText(PASSOS);
    await expect(passos).toBeVisible();
    expect(await passos.evaluate((el) => el.tagName)).toBe("OL");
    const fimDosPassos = (await passos.boundingBox())!;
    const campoLink = (await janela.getByLabel("Link do frame").boundingBox())!;
    expect(fimDosPassos.y + fimDosPassos.height).toBeLessThanOrEqual(campoLink.y);
    // A descrição acessível do campo é o passo a passo (título e os 3 passos), sem a dica antiga.
    await expect(janela.getByLabel("Link do frame")).toHaveAccessibleDescription(
      `${COMO_COPIAR} ${PASSOS.join(" ")}`,
    );
    await page.keyboard.press("Escape");
    await expect(janela).toHaveCount(0);
  });

  await test.step("janela: as dicas fechadas ao abrir, abrindo por clique e por teclado", async () => {
    const janela = await abrirImportar(page);
    const dicas = janela.locator("details");
    const resumo = dicas.locator("summary");
    const itens = dicas.locator("li");
    await expect(resumo).toHaveText(AJUDA);
    await expect(dicas).toHaveJSProperty("open", false);
    await expect(itens.first()).toBeHidden();
    await resumo.click();
    await expect(dicas).toHaveJSProperty("open", true);
    await expect(itens).toHaveText(CONVENCAO);
    await claroEEscuro(page, foto, "figma-2-convencao");
    // Teclado: Enter fecha e abre; Espaço também.
    await resumo.focus();
    await page.keyboard.press("Enter");
    await expect(dicas).toHaveJSProperty("open", false);
    await expect(itens.first()).toBeHidden();
    await page.keyboard.press("Enter");
    await expect(dicas).toHaveJSProperty("open", true);
    await expect(itens).toHaveText(CONVENCAO);
    await page.keyboard.press("Space");
    await expect(dicas).toHaveJSProperty("open", false);
    await page.keyboard.press("Space");
    await expect(dicas).toHaveJSProperty("open", true);
    await page.keyboard.press("Escape");
    await expect(janela).toHaveCount(0);
    await expect(botaoFigma(page)).toBeFocused();
  });

  for (const [nome, camadas, texto] of [
    ["sem-camadas", [], null],
    ["1-camada", CAMADAS.slice(0, 1), "1 camada virou imagem."],
    ["3-camadas", CAMADAS, "3 camadas viraram imagem."],
  ] as const) {
    await test.step(nome, async () => {
      s.leituras = 0;
      s.linhas = [
        { status: "pending" },
        { status: "running" },
        { status: "done", template_id: NOVO, fallback_layers: camadas },
      ];
      const janela = await abrirImportar(page);
      await janela.getByLabel("Link do frame").fill(LINK);
      await janela.getByRole("button", { name: "Importar" }).click();
      await expect(janela.getByRole("button", { name: "Importando do Figma…" })).toBeVisible();
      if (nome === "sem-camadas") await claroEEscuro(page, foto, "figma-3-importando");
      // Sem ?aba: o modelo importado chega em "Editar sem código".
      await expect(page).toHaveURL(new RegExp(`/email/templates/${NOVO}$`), { timeout: 30_000 });
      const aviso = page.getByRole("status").filter({ hasText: "Modelo importado." });
      await expect(aviso).toBeVisible({ timeout: 30_000 });
      await expect(aviso).toBeFocused();
      if (texto) {
        await expect(aviso).toContainText(texto);
        const lista = aviso.getByRole("list", { name: "Camadas que viraram imagem" });
        await expect(lista.getByRole("listitem")).toHaveCount(camadas.length);
        for (const c of camadas) await expect(lista).toContainText(`${c.nome} · ${c.motivo}`);
        await expect(aviso).toContainText(FRASE_IMAGEM);
      } else {
        await expect(aviso).not.toContainText("imagem");
      }
      // Em cima do "Editar sem código": a lista e a prévia clicável, sem o código.
      await expect(itensDoModelo(page)).toHaveCount(3);
      await expect(page.getByLabel("HTML do e-mail")).toHaveCount(0);
      expect(s.leituras).toBeGreaterThanOrEqual(3);
      if (nome === "3-camadas") {
        await clicarNaPrevia(page, "mw-e-t1", "Texto");
        await page.keyboard.press("Escape");
        await expect(painel(page, "Texto")).toHaveCount(0);
      }
      await claroEEscuro(page, foto, `figma-4-importado-${nome}`);
      // F5: o aviso era da chegada da importação e não volta; o modelo continua aberto.
      await page.reload();
      await expect(itensDoModelo(page)).toHaveCount(3, { timeout: 30_000 });
      await expect(page).toHaveURL(new RegExp(`/email/templates/${NOVO}$`));
      await expect(page.getByText("Modelo importado.")).toHaveCount(0);
    });
  }

  await test.step("390 px: lista, janela com a convenção e o modelo importado", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    const cabe = () =>
      page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);
    s.leituras = 0;
    s.linhas = [
      { status: "running" },
      { status: "done", template_id: NOVO, fallback_layers: CAMADAS },
    ];
    const janela = await abrirImportar(page);
    await expect(janela.getByRole("list", { name: COMO_COPIAR }).getByRole("listitem")).toHaveText(
      PASSOS,
    );
    await expect(janela.locator("details")).toHaveJSProperty("open", false);
    expect(await cabe()).toBe(true);
    expect(await janela.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    await claroEEscuro(page, foto, "figma-5a-passos-390");
    await janela.getByText(AJUDA).click();
    await expect(janela.locator("details li")).toHaveCount(CONVENCAO.length);
    expect(await cabe()).toBe(true);
    expect(await janela.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    // Com a ajuda aberta, a janela rola por dentro: o Importar continua ao alcance.
    await janela.getByRole("button", { name: "Importar" }).scrollIntoViewIfNeeded();
    await expect(janela.getByRole("button", { name: "Importar" })).toBeInViewport();
    await claroEEscuro(page, foto, "figma-5-convencao-390");
    await janela.getByLabel("Link do frame").fill(LINK);
    await janela.getByRole("button", { name: "Importar" }).click();
    await expect(page.getByRole("status").filter({ hasText: "Modelo importado." })).toBeVisible({
      timeout: 30_000,
    });
    await expect(itensDoModelo(page)).toHaveCount(3);
    expect(await cabe()).toBe(true);
    await claroEEscuro(page, foto, "figma-6-importado-390");
    await page.goto("/email/templates");
    await expect(botaoFigma(page)).toBeVisible({ timeout: 30_000 });
    expect(await cabe()).toBe(true);
    await claroEEscuro(page, foto, "figma-7-lista-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  expect(s.pedidos.at(-1)).toEqual({ p_workspace_id: WOLF_GESTAO, p_figma_url: LINK });
  expect(s.edge).toEqual(Array.from({ length: 4 }, () => ({ import_id: IMPORTACAO })));
  expect(s.edicao.edicoes).toEqual([]);
  expect(s.bloqueados).toEqual([]);
});

test("B26b Importar do Figma: failed com o texto do servidor, 22023, 53400 e 42501", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const s = await figmaSimulado(page);

  await test.step("failed: o error_message como veio e Importar de novo", async () => {
    s.linhas = [
      { status: "running" },
      {
        status: "failed",
        error_message:
          "A conta da Wolf não tem acesso a este arquivo. Compartilhe o arquivo e tente de novo.",
      },
    ];
    const janela = await abrirImportar(page);
    await janela.getByLabel("Link do frame").fill(LINK);
    await janela.getByRole("button", { name: "Importar" }).click();
    await expect(janela.getByRole("alert")).toHaveText(
      "A conta da Wolf não tem acesso a este arquivo. Compartilhe o arquivo e tente de novo.",
      { timeout: 30_000 },
    );
    await expect(page).toHaveURL(/\/email\/templates$/);
    await claroEEscuro(page, foto, "figma-8-falhou");
    const antes = s.pedidos.length;
    await janela.getByRole("button", { name: "Importar" }).click();
    await expect.poll(() => s.pedidos.length).toBe(antes + 1);
    await expect.poll(() => s.edge.length).toBe(2);
  });

  for (const [status, code, message, esperado] of [
    [
      400,
      "22023",
      "Link do Figma inválido. Copie o link do frame.",
      "Link do Figma inválido. Copie o link do frame.",
    ],
    [
      400,
      "53400",
      "Muitas importações nesta hora. Tente de novo mais tarde.",
      "Muitas importações nesta hora. Tente de novo mais tarde.",
    ],
    [
      403,
      "42501",
      "Só admin e editor podem editar modelos de e-mail.",
      "Você não tem permissão para isso.",
    ],
  ] as const) {
    await test.step(`erro ${code}`, async () => {
      s.erroPedido = { status, code, message };
      const edgeAntes = s.edge.length;
      const janela = await abrirImportar(page);
      await janela.getByLabel("Link do frame").fill("https://www.figma.com/file/x");
      await janela.getByRole("button", { name: "Importar" }).click();
      await expect(janela.getByRole("alert")).toHaveText(esperado);
      expect(s.edge.length).toBe(edgeAntes);
      if (code === "22023") {
        await expect(janela.getByLabel("Link do frame")).toHaveAttribute("aria-invalid", "true");
      }
      await claroEEscuro(page, foto, `figma-9-erro-${code}`);
    });
  }
  expect(s.bloqueados).toEqual([]);
});

test("B26b Importar do Figma: clique duplo gera um pedido só; fechar a janela para a leitura", async ({
  page,
}) => {
  test.setTimeout(120_000);
  await page.clock.install();
  await page.setViewportSize({ width: 1440, height: 900 });
  const s = await figmaSimulado(page);
  s.atrasoPedido = 800;
  const janela = await abrirImportar(page);
  await janela.getByLabel("Link do frame").fill(LINK);
  // Dois cliques na mesma tarefa, antes de a tela redesenhar o botão carregando.
  await janela.getByRole("button", { name: "Importar" }).evaluate((b) => {
    (b as HTMLButtonElement).click();
    (b as HTMLButtonElement).click();
  });
  await expect.poll(() => s.leituras).toBeGreaterThanOrEqual(2);
  expect(s.pedidos).toHaveLength(1);
  expect(s.edge).toHaveLength(1);
  await page.keyboard.press("Escape");
  await expect(janela).toHaveCount(0);
  await expect(botaoFigma(page)).toBeFocused();
  const leituras = s.leituras;
  await page.clock.fastForward(10_000);
  await depoisDosTimers(page);
  expect(s.leituras).toBe(leituras);
  expect(s.bloqueados).toEqual([]);
});

test("B26b Importar do Figma: passou de 60 s, aviso, a leitura para e Fechar fecha a janela", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.clock.install();
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const s = await figmaSimulado(page);
  const janela = await abrirImportar(page);
  await janela.getByLabel("Link do frame").fill(LINK);
  await janela.getByRole("button", { name: "Importar" }).click();
  await expect.poll(() => s.leituras).toBeGreaterThanOrEqual(1);
  await page.clock.fastForward(30_000);
  await expect(janela.getByText(DEMORANDO)).toHaveCount(0);
  await page.clock.fastForward(31_000);
  await expect(janela.getByText(DEMORANDO)).toBeVisible();
  const importar = janela.getByRole("button", { name: "Importar" });
  await expect(importar).toHaveAttribute("aria-disabled", "true");
  await expect(importar).toBeFocused();
  const pedidos = s.pedidos.length;
  await importar.press("Enter");
  await depoisDosTimers(page);
  expect(s.pedidos).toHaveLength(pedidos);
  const leituras = s.leituras;
  await page.clock.fastForward(10_000);
  await depoisDosTimers(page);
  expect(s.leituras).toBe(leituras);
  await claroEEscuro(page, foto, "figma-10-demorando");
  // O botão secundário (o X do canto também se chama Fechar, mas pelo texto só para leitor de tela).
  const fechar = janela
    .getByRole("button", { name: "Fechar", exact: true })
    .filter({ hasNot: page.locator(".sr-only") });
  await fechar.click();
  await expect(janela).toHaveCount(0);
  await page.clock.fastForward(10_000);
  await depoisDosTimers(page);
  expect(s.leituras).toBe(leituras);
  await expect(botaoFigma(page)).toBeFocused();
  expect(s.bloqueados).toEqual([]);
});

test("B26b viewer: sem Importar do Figma, com lista vazia e com modelos", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  let todos: Record<string, unknown>[] = [];
  await templatesSimulados(page, () => todos);
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });
  await page.goto("/email/templates");
  await expect(page.getByText(VAZIO)).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("button", { name: "Novo modelo" })).toHaveCount(0);
  await expect(botaoFigma(page)).toHaveCount(0);
  await claroEEscuro(page, foto, "figma-11-viewer-vazio");
  todos = [template(TEMPLATE, "Boas-vindas da mentoria")];
  await page.goto("/email/templates");
  await expect(page.getByRole("list", { name: "Modelos" })).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("button", { name: "Novo modelo" })).toHaveCount(0);
  await expect(botaoFigma(page)).toHaveCount(0);
  expect(bloqueados).toEqual([]);
});

// B23 (Manywolf docs/recados-front.md:561-570): a mesma faixa do envio em Templates, simulada pela email_send_status.
test("B23 faixa em Templates: carregando, 4 estados, erro sem faixa com a tela de pé, 42501 e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await templatesSimulados(page, () => [template(TEMPLATE, "Boas-vindas da mentoria")]);
  const ESTADOS = {
    em_liberacao: {
      json: { liberado: false, teto_hoje: null, usado_hoje: null, motivo: "em_liberacao" },
      texto: "E-mail em liberação: a equipe da Wolf confere o domínio e libera o envio.",
    },
    freio: {
      json: { liberado: false, teto_hoje: null, usado_hoje: null, motivo: "freio" },
      texto: "Envios de e-mail pausados pela Wolf.",
    },
    reputacao: {
      json: { liberado: false, teto_hoje: 2000, usado_hoje: 120, motivo: "reputacao" },
      texto:
        "Envios pausados pela Wolf: devoluções ou reclamações acima do limite hoje. A Wolf confere antes de liberar de novo.",
    },
    liberado: {
      json: { liberado: true, teto_hoje: 2000, usado_hoje: 340, motivo: null },
      texto: "Envio liberado · hoje 340 de 2.000",
    },
  } as const;
  let estado: keyof typeof ESTADOS | "lento" | "erro" | "42501" = "lento";
  const pedidos: unknown[] = [];
  await page.route(/\/rest\/v1\/rpc\/email_send_status/, async (route) => {
    pedidos.push(route.request().postDataJSON());
    if (estado === "lento") {
      await new Promise((r) => setTimeout(r, 4_000));
      return route.fulfill({ json: ESTADOS.liberado.json });
    }
    if (estado === "erro") {
      return route.fulfill({
        status: 500,
        json: { code: "XX000", message: "falhou", details: null, hint: null },
      });
    }
    if (estado === "42501") {
      return route.fulfill({
        status: 403,
        json: { code: "42501", message: "permission denied", details: null, hint: null },
      });
    }
    return route.fulfill({ json: ESTADOS[estado].json });
  });
  const faixa = page.getByRole("status").filter({
    hasText: /^(E-mail em liberação|Envios de e-mail pausados|Envios pausados|Envio liberado)/,
  });
  const lista = page.getByRole("list", { name: "Modelos" });

  await test.step("carregando: esqueleto da faixa", async () => {
    await page.goto("/email/templates");
    await expect(page.getByRole("status", { name: "Carregando o estado do envio" })).toBeVisible({
      timeout: 30_000,
    });
    await expect(lista).toBeVisible({ timeout: 30_000 });
    await claroEEscuro(page, foto, "faixa-templates-0-carregando");
    expect(pedidos.at(-1)).toEqual({ p_workspace_id: WOLF_GESTAO });
  });

  for (const nome of ["em_liberacao", "freio", "reputacao", "liberado"] as const) {
    await test.step(`estado ${nome}`, async () => {
      estado = nome;
      await page.goto("/email/templates");
      await expect(faixa).toHaveText(ESTADOS[nome].texto, { timeout: 30_000 });
      await expect(lista).toBeVisible();
      await claroEEscuro(page, foto, `faixa-templates-${nome}`);
    });
  }

  await test.step("erro: sem faixa, a lista de pé e o erro no console", async () => {
    estado = "erro";
    const noConsole: string[] = [];
    const ouvir = (m: ConsoleMessage) => {
      if (m.type() === "error") noConsole.push(m.text());
    };
    page.on("console", ouvir);
    const antes = pedidos.length;
    await page.goto("/email/templates");
    await expect(lista.getByRole("listitem")).toHaveCount(1, { timeout: 30_000 });
    await expect.poll(() => pedidos.length).toBeGreaterThan(antes);
    await expect(page.getByRole("status", { name: "Carregando o estado do envio" })).toHaveCount(0);
    await expect(faixa).toHaveCount(0);
    await expect(page.getByRole("alert")).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Tentar de novo" })).toHaveCount(0);
    await expect
      .poll(() =>
        noConsole.some((t) => t.includes("Não foi possível ler o estado do envio de e-mail.")),
      )
      .toBe(true);
    page.off("console", ouvir);
    await claroEEscuro(page, foto, "faixa-templates-erro");
    estado = "freio";
    await page.reload();
    await expect(faixa).toHaveText(ESTADOS.freio.texto, { timeout: 30_000 });
  });

  await test.step("42501: sem faixa", async () => {
    estado = "42501";
    const antes = pedidos.length;
    await page.goto("/email/templates");
    await expect(lista).toBeVisible({ timeout: 30_000 });
    await expect.poll(() => pedidos.length).toBeGreaterThan(antes);
    await expect(page.getByRole("status", { name: "Carregando o estado do envio" })).toHaveCount(0);
    await expect(faixa).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Tentar de novo" })).toHaveCount(0);
  });

  await test.step("390 px: reputação", async () => {
    estado = "reputacao";
    await page.goto("/email/templates");
    await expect(faixa).toHaveText(ESTADOS.reputacao.texto, { timeout: 30_000 });
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "faixa-templates-390-reputacao");
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(bloqueados).toEqual([]);
});

// Recados bloco 26 (B34, Manywolf docs/recados-front.md:785-805): os avisos do Salvar (image_skipped, image_heavy e
// no_links) numa faixa amarela acima do editor, com o texto do servidor como veio; o Salvar seguinte sem aviso limpa;
// a faixa não some com o tempo. Os src são fictícios; a query (que pode levar token) não aparece.
const AVISOS_B34 = {
  image_skipped: {
    type: "image_skipped",
    src: "https://exemplo.net/fotos/gigante.png?token=abc",
    motivo: "A imagem passa de 5 MB.",
  },
  image_heavy: {
    type: "image_heavy",
    src: "https://cdn.exemplo.com.br/campanha/capa.jpg",
    kb: 2348,
    motivo: "Imagem pesada (2348 KB): o e-mail pode demorar a abrir no celular.",
  },
  no_links: {
    type: "no_links",
    motivo:
      "Este e-mail não tem nenhum link. Os botões não vão levar a lugar nenhum e o relatório não vai contar cliques.",
  },
};

test("bloco 26: avisos do Salvar numa faixa amarela, cada código com o texto do servidor, limpa no Salvar sem aviso, não some com o tempo, contraste e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  await page.clock.install();
  const s = await htmlPronto(page, [template(TEMPLATE, "Boas-vindas da mentoria")]);
  await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
  await expect(campoHtml(page)).toHaveValue(htmlDe("Boas-vindas da mentoria"), {
    timeout: 30_000,
  });
  const faixa = page.getByRole("status").filter({ hasText: /^Salvo com \d+ avisos?/ });
  const itens = page.getByRole("list", { name: "Avisos do último salvar" }).getByRole("listitem");
  let n = 0;
  async function salvarCom(avisos: Record<string, unknown>[], titulo: string) {
    s.avisos = avisos;
    n += 1;
    await campoHtml(page).fill(htmlDe(titulo));
    await page.getByRole("button", { name: "Salvar" }).click();
    await expect.poll(() => s.salvos.length).toBe(n);
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible({ timeout: 30_000 });
  }

  await test.step("image_skipped: o motivo e o endereço curto, sem a query", async () => {
    await salvarCom([AVISOS_B34.image_skipped], "Versão com a imagem gigante");
    await expect(faixa).toBeVisible();
    await expect(faixa).toContainText("Salvo com 1 aviso");
    await expect(itens).toHaveText([/^A imagem passa de 5 MB\.\s*exemplo\.net\/…\/gigante\.png$/]);
    await expect(faixa).not.toContainText("token");
    await claroEEscuro(page, foto, "b26-1-image-skipped");
  });

  await test.step("image_heavy: o motivo com os KB como veio e o endereço", async () => {
    await salvarCom([AVISOS_B34.image_heavy], "Versão com a capa pesada");
    await expect(itens).toHaveText([
      /^Imagem pesada \(2348 KB\): o e-mail pode demorar a abrir no celular\.\s*cdn\.exemplo\.com\.br\/…\/capa\.jpg$/,
    ]);
    await claroEEscuro(page, foto, "b26-2-image-heavy");
  });

  await test.step("no_links: só o motivo", async () => {
    await salvarCom([AVISOS_B34.no_links], "Versão sem link");
    await expect(itens).toHaveText([AVISOS_B34.no_links.motivo]);
    await claroEEscuro(page, foto, "b26-3-no-links");
  });

  await test.step("os três: acima do editor, contraste do texto e não some com o tempo", async () => {
    await salvarCom(
      [AVISOS_B34.image_skipped, AVISOS_B34.image_heavy, AVISOS_B34.no_links],
      "Versão com os três avisos",
    );
    await expect(faixa).toContainText("Salvo com 3 avisos");
    await expect(itens).toHaveCount(3);
    const faixaY = (await faixa.boundingBox())!.y;
    expect(faixaY).toBeLessThan((await campoHtml(page).boundingBox())!.y);
    // Contraste do texto no fundo da faixa, claro e escuro (WCAG: ≥ 4,5:1).
    const contraste = () =>
      faixa.evaluate((el) => {
        const rgb = (c: string) => (c.match(/[\d.]+/g) ?? []).slice(0, 3).map(Number);
        const lum = (c: string) => {
          const [r, g, b] = rgb(c).map((v) => {
            const x = v / 255;
            return x <= 0.03928 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4;
          });
          return 0.2126 * r! + 0.7152 * g! + 0.0722 * b!;
        };
        const fundo = getComputedStyle(el).backgroundColor;
        return [...el.querySelectorAll("p, li span")].map((t) => {
          const a = lum(getComputedStyle(t).color);
          const b = lum(fundo);
          return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
        });
      });
    for (const r of await contraste()) expect(r).toBeGreaterThanOrEqual(4.5);
    await page.evaluate(() => document.documentElement.classList.add("dark"));
    for (const r of await contraste()) expect(r).toBeGreaterThanOrEqual(4.5);
    await page.evaluate(() => document.documentElement.classList.remove("dark"));
    // Dez minutos depois, a faixa continua lá (não é toast).
    await page.clock.fastForward("10:00");
    await expect(faixa).toBeVisible();
    await expect(itens).toHaveCount(3);
    await claroEEscuro(page, foto, "b26-4-os-tres");
  });

  await test.step("390 px: sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await faixa.scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "b26-5-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("Salvar sem aviso: a faixa some", async () => {
    await salvarCom([], "Versão limpa");
    await expect(faixa).toHaveCount(0);
  });
  expect(s.bloqueados).toEqual([]);
});

// Recados bloco 27 (B35, Manywolf docs/recados-front.md:803-815): o save devolve outer_bg_removed ({ motivo }, sem src)
// quando a cor de fora do e-mail sai do modelo. Entra na mesma faixa amarela, uma linha com o motivo como veio, junto
// dos avisos do bloco 26; some no Salvar seguinte sem aviso. Simulado; sem espera fixa.
const OUTER_BG = {
  type: "outer_bg_removed",
  motivo: "A cor de fundo de fora do e-mail foi tirada. Quem lê vê a cor do próprio programa.",
};

test("bloco 27: outer_bg_removed na faixa amarela com o texto do servidor, junto dos avisos do bloco 26; some no Salvar sem aviso", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const s = await htmlPronto(page, [template(TEMPLATE, "Boas-vindas da mentoria")]);
  await page.goto(`/email/templates/${TEMPLATE}?aba=codigo`);
  await expect(campoHtml(page)).toHaveValue(htmlDe("Boas-vindas da mentoria"), {
    timeout: 30_000,
  });
  const faixa = page.getByRole("status").filter({ hasText: /^Salvo com \d+ avisos?/ });
  const itens = page.getByRole("list", { name: "Avisos do último salvar" }).getByRole("listitem");
  let n = 0;
  async function salvarCom(avisos: Record<string, unknown>[], titulo: string) {
    s.avisos = avisos;
    n += 1;
    await campoHtml(page).fill(htmlDe(titulo));
    await page.getByRole("button", { name: "Salvar" }).click();
    await expect.poll(() => s.salvos.length).toBe(n);
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible({ timeout: 30_000 });
  }

  await test.step("só outer_bg_removed: a faixa com o motivo como veio", async () => {
    await salvarCom([OUTER_BG], "Versão com fundo de fora");
    await expect(faixa).toContainText("Salvo com 1 aviso");
    await expect(itens).toHaveText([OUTER_BG.motivo]);
    await claroEEscuro(page, foto, "b27-1-outer-bg");
  });

  await test.step("junto dos 3 do bloco 26, na ordem do servidor", async () => {
    await salvarCom(
      [AVISOS_B34.image_skipped, OUTER_BG, AVISOS_B34.image_heavy, AVISOS_B34.no_links],
      "Versão com os quatro avisos",
    );
    await expect(faixa).toContainText("Salvo com 4 avisos");
    await expect(itens).toHaveText([
      /^A imagem passa de 5 MB\./,
      OUTER_BG.motivo,
      /^Imagem pesada \(2348 KB\)/,
      AVISOS_B34.no_links.motivo,
    ]);
    await claroEEscuro(page, foto, "b27-2-os-quatro");
  });

  await test.step("Salvar sem aviso: a faixa some", async () => {
    await salvarCom([], "Versão limpa");
    await expect(faixa).toHaveCount(0);
  });
  expect(s.bloqueados).toEqual([]);
});
