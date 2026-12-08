import { expect, test, type Locator, type Page, type Route } from "@playwright/test";

// Prova da F7 (Gerar com IA). Login real no Wolf Gestão; a conta do Instagram, os posts, o pedido
// (request_ai_flow_draft), a Edge mw-flow-ai, o draft (ai_flow_drafts), o publicar e o aceito
// (set_ai_flow_draft_status) são simulados por page.route. O builder abre um fluxo real (só leitura). Toda outra
// escrita sai bloqueada. Proteções do login.spec.ts.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const DRAFT = "00000000-0000-4000-8000-00000000d001";
const CONTA = "00000000-0000-4000-8000-0000000000a1";
const CONTA_2 = "00000000-0000-4000-8000-0000000000a2";
const SELECT = "id,status,error_message,flow_id,finished_at";
const AVISO = "Rascunho gerado por IA. Revise antes de publicar.";
const DEMORANDO =
  "A geração está demorando. Você pode sair; o rascunho aparece em Fluxos quando terminar.";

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
    bloqueados.push(`${req.method()} ${new URL(req.url()).pathname}`);
    return route.abort("blockedbyclient");
  });
  return bloqueados;
}

async function entrar(page: Page) {
  const email = process.env["WOLFLOW_EMAIL"];
  const senha = process.env["WOLFLOW_SENHA"];
  if (!email || !senha) throw new Error("Defina WOLFLOW_EMAIL e WOLFLOW_SENHA.");
  await page.goto("/login");
  const botao = page.getByRole("button", { name: "Entrar", exact: true });
  await expect(botao).toBeEnabled({ timeout: 60_000 });
  await preencher(page.locator("#email"), email);
  await preencher(page.locator("#senha"), senha);
  await botao.click();
  await expect(page).not.toHaveURL(/\/login/, { timeout: 30_000 });
  await page.evaluate((ws) => localStorage.setItem("wolflow:workspace-ativo", ws), WOLF_GESTAO);
}

// Captura em claro e em escuro (a classe .dark do styles.css). Espera a entrada da janela e a transição de cor
// do tema terminarem: sem isso, a captura sai no meio do caminho.
async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string) {
  await page.waitForTimeout(400);
  await page.screenshot({ path: foto(`${nome}-claro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await page.waitForTimeout(400);
  await page.screenshot({ path: foto(`${nome}-escuro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
}

const erroRpc = (code: string, status: number, message = "texto do banco que não aparece") => ({
  status,
  json: { code, message, details: null, hint: null },
});
const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;

const conta = (id: string, username: string) => ({
  id,
  username,
  name: null,
  profile_picture_url: null,
  account_type: "BUSINESS",
  status: "connected",
  webhook_subscribed: true,
  token_expires_at: null,
  connected_at: "2026-10-01T12:00:00Z",
});
const posts = Array.from({ length: 6 }, (_, i) => ({
  id: `00000000-0000-4000-8000-00000000e00${i}`,
  media_id: `1790000000000000${i}`,
  media_type: "IMAGE",
  media_url: null,
  thumbnail_url: null,
  caption: `Aula ${i + 1}: comente QUERO para receber o material`,
  permalink: null,
  posted_at: `2026-10-${String(20 - i).padStart(2, "0")}T12:00:00Z`,
}));
const draft = (status: string, extra: Record<string, unknown> = {}) => ({
  id: DRAFT,
  status,
  error_message: null,
  flow_id: null,
  finished_at: null,
  ...extra,
});

// Conta(s) do Instagram, posts, pedido, Edge, draft, publicar e aceito. `respostas` é a sequência das leituras do
// draft (a última se repete); `doFluxo` é a leitura do builder (draft done por flow_id).
async function simular(page: Page) {
  const s = {
    contas: [conta(CONTA, "conta_teste")] as Record<string, unknown>[],
    midias: [] as unknown[],
    pedidos: [] as Record<string, unknown>[],
    pedir: null as ((route: Route) => Promise<void>) | null,
    edge: [] as Record<string, unknown>[],
    edgeStatus: 202,
    leituras: [] as URLSearchParams[],
    respostas: [draft("pending")] as Record<string, unknown>[],
    leiturasFluxo: [] as URLSearchParams[],
    doFluxo: [] as Record<string, unknown>[],
    aceites: [] as Record<string, unknown>[],
    aceitar: null as ((route: Route) => Promise<void>) | null,
    publicados: 0,
    // Com true, a primeira página de posts tem próxima (o "Carregar mais" aparece).
    maisPosts: false,
  };
  await page.route(/\/rest\/v1\/ig_accounts\?/, (route) => route.fulfill({ json: s.contas }));
  await page.route(/\/rest\/v1\/rpc\/ig_list_media/, (route) => {
    const c = corpo(route);
    s.midias.push(c["p_ig_account_id"]);
    if (c["p_cursor"]) {
      const mais = posts.map((p) => ({ ...p, id: `${p.id}9`, media_id: `${p.media_id}9` }));
      return route.fulfill({ json: { items: mais, next_cursor: null } });
    }
    return route.fulfill({
      json: { items: posts, next_cursor: s.maisPosts ? "pagina-2" : null },
    });
  });
  await page.route(/\/rest\/v1\/rpc\/request_ai_flow_draft/, async (route) => {
    s.pedidos.push(corpo(route));
    // Um pouco de espera: o clique duplo cai com o pedido no ar.
    await new Promise((r) => setTimeout(r, 300));
    if (s.pedir) return s.pedir(route);
    return route.fulfill({ json: DRAFT });
  });
  await page.route(/\/functions\/v1\/mw-flow-ai/, (route) => {
    s.edge.push(corpo(route));
    return route.fulfill({
      status: s.edgeStatus,
      json:
        s.edgeStatus === 202
          ? { draft_id: DRAFT, processado: false }
          : s.edgeStatus === 200
            ? { draft_id: DRAFT, processado: true, resultado: "done" }
            : { error: "texto da Edge que não aparece" },
    });
  });
  await page.route(/\/rest\/v1\/ai_flow_drafts\?/, (route) => {
    const q = new URL(route.request().url()).searchParams;
    if (q.get("flow_id")) {
      s.leiturasFluxo.push(q);
      return route.fulfill({ json: s.doFluxo });
    }
    s.leituras.push(q);
    const r = s.respostas.length > 1 ? s.respostas.shift()! : s.respostas[0];
    return route.fulfill({ json: r ? [r] : [] });
  });
  await page.route(/\/functions\/v1\/mw-flow-publish/, (route) => {
    s.publicados += 1;
    return route.fulfill({
      json: { version: 7, version_id: "00000000-0000-4000-8000-00000000f007", warnings: [] },
    });
  });
  await page.route(/\/rest\/v1\/rpc\/set_ai_flow_draft_status/, (route) => {
    s.aceites.push(corpo(route));
    if (s.aceitar) return s.aceitar(route);
    return route.fulfill({ json: true });
  });
  return s;
}

// Um fluxo real do Wolf Gestão (só leitura): é o flow_id que o draft devolve.
async function fluxoReal(page: Page) {
  const fluxo = await page.evaluate(async (ws) => {
    const api = await import("/src/lib/api.ts");
    const { items } = await api.listFlows(ws, { status: "todos", search: "", page: 0 });
    return items[0]?.id ?? null;
  }, WOLF_GESTAO);
  expect(fluxo, "um fluxo não arquivado no Wolf Gestão").not.toBeNull();
  return fluxo!;
}

async function abrirModal(page: Page) {
  await page.goto("/flows");
  await page.getByRole("button", { name: "Gerar com IA" }).click({ timeout: 30_000 });
  const dialogo = page.getByRole("dialog", { name: "Gerar com IA" });
  await expect(dialogo).toBeVisible();
  return dialogo;
}

test("roteiro: contador, clique duplo, Edge 202, builder com o aviso e publicar marca aceito", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const fluxo = await fluxoReal(page);
  const s = await simular(page);
  s.respostas = [draft("pending"), draft("done", { flow_id: fluxo })];
  s.doFluxo = [draft("done", { flow_id: fluxo })];

  const dialogo = await abrirModal(page);
  await claroEEscuro(page, foto, "ia-1-modal-post");
  await dialogo.getByRole("radio", { name: "Colar roteiro" }).click();
  const roteiro = dialogo.getByLabel("Roteiro");
  const gerar = dialogo.getByRole("button", { name: "Gerar", exact: true });
  await expect(gerar).toBeDisabled();

  await test.step("contador de 8.000", async () => {
    await roteiro.fill("a".repeat(8_001));
    await expect(dialogo.getByText("8001/8000")).toBeVisible();
    await expect(dialogo.getByText("O roteiro precisa ter de 1 a 8.000 caracteres.")).toBeVisible();
    await expect(gerar).toBeDisabled();
    await roteiro.fill("a".repeat(8_000));
    await expect(dialogo.getByText("8000/8000")).toBeVisible();
    await expect(gerar).toBeEnabled();
  });

  await test.step("clique duplo gera uma chamada; roteiro com p_media_id null", async () => {
    const texto = "Quem comentar QUERO recebe o link da aula no direct.";
    await roteiro.fill(texto);
    await claroEEscuro(page, foto, "ia-2-modal-roteiro");
    await gerar.evaluate((b) => {
      (b as HTMLButtonElement).click();
      (b as HTMLButtonElement).click();
    });
    await expect(page).toHaveURL(new RegExp(`/flows/${fluxo}$`), { timeout: 30_000 });
    expect(s.pedidos).toEqual([
      {
        p_workspace_id: WOLF_GESTAO,
        p_source_type: "roteiro",
        p_media_id: null,
        p_source_text: texto,
      },
    ]);
    expect(s.edge).toEqual([{ draft_id: DRAFT }]);
    // Leitura do draft pelo id, colunas explícitas e filtro de workspace.
    const q = s.leituras[0]!;
    expect(q.get("select")).toBe(SELECT);
    expect(q.get("id")).toBe(`eq.${DRAFT}`);
    expect(q.get("workspace_id")).toBe(`eq.${WOLF_GESTAO}`);
  });

  await test.step("builder com o aviso; publicar marca aceito e esconde o aviso", async () => {
    const aviso = page.getByRole("status").filter({ hasText: AVISO });
    await expect(aviso).toBeVisible({ timeout: 30_000 });
    const q = s.leiturasFluxo[0]!;
    expect(q.get("select")).toBe(SELECT);
    expect(q.get("flow_id")).toBe(`eq.${fluxo}`);
    expect(q.get("status")).toBe("eq.done");
    expect(q.get("workspace_id")).toBe(`eq.${WOLF_GESTAO}`);
    await claroEEscuro(page, foto, "ia-3-builder-aviso");
    await page
      .getByRole("button", { name: /Publicar/ })
      .first()
      .click();
    await expect(page.getByText("Publicado · versão 7")).toBeVisible({ timeout: 30_000 });
    await expect(aviso).toHaveCount(0);
    expect(s.publicados).toBe(1);
    expect(s.aceites).toEqual([{ p_draft_id: DRAFT, p_status: "accepted" }]);
  });
  expect(bloqueados).toEqual([]);
});

test("post: grade de uma conta, Edge 200, 403 e 500 seguem lendo; falha do aceito não desfaz a publicação", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  const erros: string[] = [];
  page.on("console", (m) => {
    if (m.type() === "error") erros.push(m.text());
  });
  await entrar(page);
  const fluxo = await fluxoReal(page);
  const s = await simular(page);

  for (const status of [200, 403, 500]) {
    await test.step(`Edge ${status}: a tela segue lendo o draft e abre o builder`, async () => {
      s.edgeStatus = status;
      s.pedidos = [];
      s.respostas = [draft("pending"), draft("running"), draft("done", { flow_id: fluxo })];
      s.doFluxo = [draft("done", { flow_id: fluxo })];
      const dialogo = await abrirModal(page);
      // Uma conta: a grade vem direto, sem a escolha da conta.
      await expect(dialogo.getByRole("radiogroup", { name: "Conta do Instagram" })).toHaveCount(0);
      const grade = dialogo.getByRole("radiogroup", { name: "Posts da conta" });
      await expect(grade.getByRole("radio")).toHaveCount(6, { timeout: 30_000 });
      await grade.getByRole("radio").nth(1).click();
      if (status === 200) await claroEEscuro(page, foto, "ia-4-modal-post-escolhido");
      await dialogo.getByRole("button", { name: "Gerar", exact: true }).click();
      await expect(
        dialogo.getByRole("status").filter({ hasText: "Gerando o rascunho" }),
      ).toBeVisible();
      if (status === 200) await claroEEscuro(page, foto, "ia-5-progresso");
      await expect(page).toHaveURL(new RegExp(`/flows/${fluxo}$`), { timeout: 30_000 });
      expect(s.pedidos).toEqual([
        {
          p_workspace_id: WOLF_GESTAO,
          p_source_type: "post",
          p_media_id: posts[1]!.media_id,
          p_source_text: null,
        },
      ]);
      await expect(page.getByRole("status").filter({ hasText: AVISO })).toBeVisible({
        timeout: 30_000,
      });
    });
  }
  expect(s.midias.every((c) => c === CONTA)).toBe(true);

  await test.step("falha do aceito: publicação vale, aviso some e o erro vai ao console", async () => {
    s.aceites = [];
    s.aceitar = (route) =>
      route.fulfill(erroRpc("22023", 400, "Este rascunho não pode mudar para esse estado."));
    await page
      .getByRole("button", { name: /Publicar/ })
      .first()
      .click();
    await expect(page.getByText("Publicado · versão 7")).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("status").filter({ hasText: AVISO })).toHaveCount(0);
    expect(s.aceites).toEqual([{ p_draft_id: DRAFT, p_status: "accepted" }]);
    await expect
      .poll(() =>
        erros.some((e) => e.includes("Não foi possível marcar o rascunho da IA como aceito.")),
      )
      .toBe(true);
    await expect(page.getByRole("alert")).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});

test("erros: failed com e sem error_message, 22023, 42501, P0002 e empresa arquivada (B42)", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);

  async function gerarRoteiro() {
    const dialogo = await abrirModal(page);
    await dialogo.getByRole("radio", { name: "Colar roteiro" }).click();
    await dialogo.getByLabel("Roteiro").fill("Roteiro de teste.");
    await dialogo.getByRole("button", { name: "Gerar", exact: true }).click();
    return dialogo;
  }

  await test.step("failed com error_message", async () => {
    s.respostas = [
      draft("pending"),
      draft("failed", { error_message: "A IA não respondeu a tempo. Tente de novo." }),
    ];
    const dialogo = await gerarRoteiro();
    await expect(
      dialogo.getByRole("alert").filter({ hasText: "A IA não respondeu a tempo. Tente de novo." }),
    ).toBeVisible({ timeout: 30_000 });
    // O formulário volta com o roteiro: dá para tentar de novo.
    await expect(dialogo.getByLabel("Roteiro")).toHaveValue("Roteiro de teste.");
    await expect(dialogo.getByRole("button", { name: "Gerar", exact: true })).toBeEnabled();
    await claroEEscuro(page, foto, "ia-6-failed");
  });

  await test.step("failed com error_message vazio", async () => {
    s.respostas = [draft("failed", { error_message: "" })];
    const dialogo = await gerarRoteiro();
    await expect(
      dialogo
        .getByRole("alert")
        .filter({ hasText: "Não foi possível gerar. Tente de novo ou monte manualmente." }),
    ).toBeVisible({ timeout: 30_000 });
  });

  await test.step("22023 com o texto do banco", async () => {
    s.pedir = (route) =>
      route.fulfill(erroRpc("22023", 400, "O roteiro precisa ter de 1 a 8.000 caracteres."));
    const dialogo = await gerarRoteiro();
    await expect(
      dialogo
        .getByRole("alert")
        .filter({ hasText: "O roteiro precisa ter de 1 a 8.000 caracteres." }),
    ).toBeVisible({ timeout: 30_000 });
  });

  await test.step("P0002: Não encontrado.", async () => {
    s.pedir = (route) => route.fulfill(erroRpc("P0002", 404));
    const dialogo = await gerarRoteiro();
    await expect(dialogo.getByRole("alert").filter({ hasText: "Não encontrado." })).toBeVisible({
      timeout: 30_000,
    });
    await expect(dialogo.getByText("texto do banco que não aparece")).toHaveCount(0);
  });

  await test.step("42501: sem permissão", async () => {
    s.pedir = (route) => route.fulfill(erroRpc("42501", 403));
    const dialogo = await gerarRoteiro();
    await expect(dialogo.getByText("Você não tem permissão para isso.")).toBeVisible({
      timeout: 30_000,
    });
    await expect(dialogo.getByText("texto do banco que não aparece")).toHaveCount(0);
    await claroEEscuro(page, foto, "ia-7-sem-permissao");
  });

  // B42 (Manywolf docs/recados-front.md:1026-1028): a mesma 42501, com o hint workspace_archived, mostra o texto do banco.
  await test.step("42501 com hint workspace_archived: o texto do banco", async () => {
    s.pedir = (route) =>
      route.fulfill({
        status: 403,
        json: {
          code: "42501",
          message: "Esta empresa está arquivada.",
          details: null,
          hint: "workspace_archived",
        },
      });
    const dialogo = await gerarRoteiro();
    await expect(
      dialogo.getByRole("alert").filter({ hasText: "Esta empresa está arquivada." }),
    ).toBeVisible({ timeout: 30_000 });
    await expect(dialogo.getByText("Você não tem permissão para isso.")).toHaveCount(0);
  });
  // Nenhum erro do pedido chama a Edge.
  expect(s.edge).toHaveLength(2);
  expect(bloqueados).toEqual([]);
});

test("60 s: texto e Fechar; nenhuma leitura depois de fechar", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.clock.install();
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  s.respostas = [draft("running")];

  async function gerarRoteiro() {
    const dialogo = await abrirModal(page);
    await dialogo.getByRole("radio", { name: "Colar roteiro" }).click();
    await dialogo.getByLabel("Roteiro").fill("Roteiro de teste.");
    await dialogo.getByRole("button", { name: "Gerar", exact: true }).click();
    await expect(dialogo.getByRole("status").filter({ hasText: "Gerando o rascunho" })).toBeVisible(
      {
        timeout: 30_000,
      },
    );
    return dialogo;
  }

  await test.step("passou de 60 s: o texto e o Fechar", async () => {
    const dialogo = await gerarRoteiro();
    // Uma leitura a cada 2 s.
    const texto = dialogo.locator("p", { hasText: DEMORANDO });
    for (let i = 0; i < 40; i += 1) {
      await page.clock.runFor(2_100);
      if (await texto.count()) break;
    }
    await expect(texto).toBeVisible();
    // A região anunciada leva o mesmo texto; o foco vai para o Fechar.
    await expect(dialogo.getByRole("status")).toHaveText(DEMORANDO);
    await expect(dialogo.getByRole("button", { name: "Fechar" }).first()).toBeFocused();
    // Até 60 s: no máximo 30 leituras.
    expect(s.leituras.length).toBeGreaterThan(1);
    expect(s.leituras.length).toBeLessThanOrEqual(30);
    await claroEEscuro(page, foto, "ia-8-demorando");
    const antes = s.leituras.length;
    // O primeiro "Fechar" é o do texto; o segundo é o X da janela.
    await dialogo.getByRole("button", { name: "Fechar" }).first().click();
    await expect(dialogo).toHaveCount(0);
    await page.clock.runFor(10_000);
    await page.waitForTimeout(500);
    expect(s.leituras.length).toBe(antes);
  });

  await test.step("fechar no meio da leitura para de ler", async () => {
    s.leituras = [];
    const dialogo = await gerarRoteiro();
    await page.clock.runFor(2_100);
    await expect.poll(() => s.leituras.length).toBeGreaterThan(0);
    await page.keyboard.press("Escape");
    await expect(dialogo).toHaveCount(0);
    await page.waitForTimeout(300);
    const antes = s.leituras.length;
    await page.clock.runFor(10_000);
    await page.waitForTimeout(500);
    expect(s.leituras.length).toBe(antes);
  });
  expect(bloqueados).toEqual([]);
});

test("viewer sem o botão, mais de uma conta, vazio e 390 px", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);

  await test.step("mais de uma conta: escolher a conta antes da grade", async () => {
    s.contas = [conta(CONTA, "conta_teste"), conta(CONTA_2, "conta_dois")];
    const dialogo = await abrirModal(page);
    const contas = dialogo.getByRole("radiogroup", { name: "Conta do Instagram" });
    await expect(contas.getByRole("radio")).toHaveCount(2, { timeout: 30_000 });
    await expect(dialogo.getByRole("radiogroup", { name: "Posts da conta" })).toHaveCount(0);
    await claroEEscuro(page, foto, "ia-9-duas-contas");
    await contas.getByRole("radio", { name: "@conta_dois" }).click();
    await expect(
      dialogo.getByRole("radiogroup", { name: "Posts da conta" }).getByRole("radio"),
    ).toHaveCount(6, { timeout: 30_000 });
    expect(s.midias).toEqual([CONTA_2]);
    await page.keyboard.press("Escape");
    s.contas = [conta(CONTA, "conta_teste")];
  });

  await test.step("Carregar mais com um post escolhido não gera", async () => {
    s.maisPosts = true;
    const dialogo = await abrirModal(page);
    const grade = dialogo.getByRole("radiogroup", { name: "Posts da conta" });
    await expect(grade.getByRole("radio")).toHaveCount(6, { timeout: 30_000 });
    await grade.getByRole("radio").first().click();
    await dialogo.getByRole("button", { name: "Carregar mais" }).click();
    await expect(grade.getByRole("radio")).toHaveCount(12, { timeout: 30_000 });
    await page.waitForTimeout(500);
    await expect(dialogo).toBeVisible();
    expect(s.pedidos).toEqual([]);
    await page.keyboard.press("Escape");
    s.maisPosts = false;
  });

  await test.step("390 px: modal sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    const dialogo = await abrirModal(page);
    await expect(
      dialogo.getByRole("radiogroup", { name: "Posts da conta" }).getByRole("radio"),
    ).toHaveCount(6, { timeout: 30_000 });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    const caixa = await dialogo.boundingBox();
    expect(caixa!.x).toBeGreaterThanOrEqual(0);
    expect(caixa!.x + caixa!.width).toBeLessThanOrEqual(390);
    await claroEEscuro(page, foto, "ia-10-390-post");
    await dialogo.getByRole("radio", { name: "Colar roteiro" }).click();
    await claroEEscuro(page, foto, "ia-11-390-roteiro");
    await page.keyboard.press("Escape");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("vazio: o texto do 03-FLUXO com os dois botões", async () => {
    await page.route(/\/rest\/v1\/flows_overview\?/, (route) => route.fulfill({ json: [] }));
    await page.goto("/flows");
    await expect(
      page.getByText("Nenhum fluxo. Crie um ou gere com IA a partir de um post."),
    ).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Gerar com IA" })).toHaveCount(1);
    await expect(page.getByRole("button", { name: "Novo fluxo" })).toHaveCount(1);
    await claroEEscuro(page, foto, "ia-12-vazio");
    await page.unroute(/\/rest\/v1\/flows_overview\?/);
  });

  await test.step("viewer: sem Gerar com IA", async () => {
    await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
      const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
      await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
    });
    await page.goto("/flows");
    await expect(page.getByRole("button", { name: "Novo fluxo" })).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Gerar com IA" })).toHaveCount(0);
    await page.unroute(/\/rest\/v1\/memberships\?/);
  });
  expect(s.pedidos).toEqual([]);
  expect(bloqueados).toEqual([]);
});
