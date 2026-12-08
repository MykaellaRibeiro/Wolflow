import { expect, test, type Locator, type Page, type Route } from "@playwright/test";

// Prova do contrato novo de Falhas (list_failed_jobs com can_retry, retry_job com { job_id, requeued }) e do P0002 do
// ig_list_media na grade de posts. Login real no Wolf Gestão, só leitura: toda escrita sai bloqueada e as RPCs e o
// rascunho do fluxo são simulados por page.route. Cada estado sai em claro e escuro. Proteções do login.spec.ts.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";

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

// As contas do Instagram não são simuladas na grade de posts: o seletor de contas sai coberto (#329).
const mascara = (page: Page) => [
  rodape(page),
  page.getByRole("radiogroup", { name: "Conta do Instagram" }),
];

async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string) {
  await page.screenshot({ path: foto(`${nome}-claro`), mask: mascara(page) });
  // Espera as transições de cor terminarem antes da captura no escuro (e na volta ao claro).
  const semTransicao = () =>
    page.evaluate(() =>
      Promise.all(
        document
          .getAnimations()
          // As infinitas (brilho do botão, esqueleto) nunca terminam: só as transições de cor.
          .filter((a) => a.effect?.getTiming().iterations !== Infinity)
          .map((a) => a.finished),
      ),
    );
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await semTransicao();
  await page.screenshot({ path: foto(`${nome}-escuro`), mask: mascara(page) });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await semTransicao();
}

const erroRpc = (codigo: string, status: number, mensagem = "texto do banco que não aparece") => ({
  status,
  json: { code: codigo, message: mensagem, details: null, hint: null },
});

const MOTIVO_SEM_RETRY =
  "Esta tarefa envia mensagem ao contato e não é reprocessada: a mensagem pode ter chegado.";
const falhas = [
  {
    id: 101,
    kind: "run_flow",
    status: "dead",
    attempts: 3,
    reason: "O fluxo parou no bloco de mensagem.",
    failed_at: "2026-10-23T13:10:00.000Z",
    can_retry: true,
  },
  {
    id: 102,
    kind: "send_manual_message",
    status: "dead",
    attempts: 1,
    reason: MOTIVO_SEM_RETRY,
    failed_at: "2026-10-23T12:40:00.000Z",
    can_retry: false,
  },
];

test("falhas: can_retry, retry com requeued e erros por código", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);

  let leituras = 0;
  let lista: typeof falhas = falhas;
  await page.route(/\/rest\/v1\/rpc\/list_failed_jobs/, (route) => {
    leituras += 1;
    return route.fulfill({ json: lista });
  });
  // Resposta do retry_job trocada a cada passo.
  let resposta: (route: Route) => Promise<void> = (route) => route.fulfill({ json: {} });
  await page.route(/\/rest\/v1\/rpc\/retry_job/, (route) => resposta(route));

  const linha = (id: number) =>
    page
      .getByRole("listitem")
      .filter({ hasText: id === 101 ? "Executar fluxo" : "Enviar mensagem" });
  const botao = () => linha(101).getByRole("button", { name: /^Tentar de novo/ });

  await test.step("lista: can_retry true com botão, false sem botão e com o motivo", async () => {
    await page.goto("/settings/failures");
    await expect(linha(101)).toBeVisible({ timeout: 30_000 });
    await expect(botao()).toBeVisible();
    await expect(linha(102).getByRole("button")).toHaveCount(0);
    await expect(linha(102).getByText(MOTIVO_SEM_RETRY)).toBeVisible();
    await claroEEscuro(page, foto, "falhas-1-lista");
  });

  for (const [nome, json] of [
    ["requeued-true", { job_id: 101, requeued: true }],
    ["requeued-false", { job_id: 101, requeued: false }],
    ["sem-campos", {}],
  ] as const) {
    await test.step(`retry ${nome}: só relê a lista, sem texto novo`, async () => {
      await page.goto("/settings/failures");
      await expect(botao()).toBeVisible({ timeout: 30_000 });
      resposta = (route) => route.fulfill({ json });
      const antes = leituras;
      await botao().click();
      await expect.poll(() => leituras).toBeGreaterThan(antes);
      await expect(page.getByText(/voltou para a fila/)).toHaveCount(0);
      await expect(linha(101).getByRole("alert")).toHaveCount(0);
      await claroEEscuro(page, foto, `falhas-2-retry-${nome}`);
    });
  }

  await test.step("retry certo com a linha saindo: o foco vai para o Tentar de novo seguinte", async () => {
    const outra = {
      ...falhas[0]!,
      id: 103,
      kind: "ig_media_sync",
      reason: "A Meta não respondeu.",
    };
    lista = [falhas[0]!, outra, falhas[1]!];
    await page.goto("/settings/failures");
    await expect(botao()).toBeVisible({ timeout: 30_000 });
    resposta = (route) => {
      lista = [outra, falhas[1]!];
      return route.fulfill({ json: { job_id: 101, requeued: true } });
    };
    await botao().click();
    await expect(linha(101)).toHaveCount(0);
    await expect(page.locator("#tentar-103")).toBeFocused();
    lista = falhas;
  });

  await test.step("retry P0002: Não encontrado. e relê a lista", async () => {
    await page.goto("/settings/failures");
    await expect(botao()).toBeVisible({ timeout: 30_000 });
    resposta = (route) => route.fulfill(erroRpc("P0002", 404));
    const antes = leituras;
    await botao().click();
    await expect(page.getByText("Não encontrado.", { exact: true })).toBeVisible();
    await expect.poll(() => leituras).toBeGreaterThan(antes);
    await claroEEscuro(page, foto, "falhas-3-p0002");
  });

  await test.step("retry 42501: Você não tem permissão para isso.", async () => {
    await page.goto("/settings/failures");
    await expect(botao()).toBeVisible({ timeout: 30_000 });
    resposta = (route) => route.fulfill(erroRpc("42501", 403));
    await botao().click();
    await expect(linha(101).getByText("Você não tem permissão para isso.")).toBeVisible();
    await expect(page.getByText("texto do banco que não aparece")).toHaveCount(0);
    await claroEEscuro(page, foto, "falhas-4-42501");
  });

  await test.step("retry 22023: o texto do banco como veio", async () => {
    await page.goto("/settings/failures");
    await expect(botao()).toBeVisible({ timeout: 30_000 });
    const texto = "Texto qualquer do banco para esta tarefa.";
    resposta = (route) => route.fulfill(erroRpc("22023", 400, texto));
    await botao().click();
    await expect(linha(101).getByText(texto)).toBeVisible();
    await claroEEscuro(page, foto, "falhas-5-22023");
  });

  expect(bloqueados).toEqual([]);
});

test("grade de posts: ig_list_media com P0002 mostra Não encontrado.", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);

  const conta = await page.evaluate(async (ws) => {
    const api = await import("/src/lib/api.ts");
    const contas = await api.listIgAccounts(ws);
    return contas[0]?.id ?? null;
  }, WOLF_GESTAO);
  expect(conta, "uma conta do Instagram no Wolf Gestão").not.toBeNull();

  // Rascunho simulado: gatilho de comentário em "Post específico" na conta real, sem post escolhido.
  const fluxo = "00000000-0000-4000-8000-0000000000f1";
  await page.route(/\/rest\/v1\/flows\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: fluxo,
          name: "Teste da grade de posts",
          status: "draft",
          active_version_id: null,
          draft_revision: 1,
          updated_at: "2026-10-23T12:00:00.000Z",
          draft_graph: {
            schema_version: 1,
            nodes: [
              {
                id: "gatilho-1",
                type: "trigger",
                position: { x: 0, y: 0 },
                data: {
                  kind: "ig_comment",
                  ig_account_id: conta,
                  post_mode: "specific",
                  keywords: ["quero"],
                },
              },
            ],
            edges: [],
          },
        },
      ],
    }),
  );
  await page.route(/\/functions\/v1\/mw-flow-save/, (route) =>
    route.fulfill({
      json: { updated_at: "2026-10-23T12:00:01.000Z", draft_revision: 2, validation_errors: [] },
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/ig_list_media/, (route) =>
    route.fulfill(erroRpc("P0002", 404)),
  );

  await page.goto(`/flows/${fluxo}`);
  await page.locator('.react-flow__node[data-id="gatilho-1"]').click({ timeout: 30_000 });
  const erro = page.getByText("Não encontrado.", { exact: true });
  await expect(erro).toBeVisible({ timeout: 20_000 });
  await expect(page.getByRole("button", { name: "Tentar de novo" })).toBeVisible();
  await expect(page.getByText("Essa conta ainda não tem posts.")).toHaveCount(0);
  await claroEEscuro(page, foto, "posts-1-p0002");
  expect(bloqueados).toEqual([]);
});

// Teste geral de 23/11: o nome de cada tipo que o banco grava em manywolf.jobs (figma_import, os do WhatsApp, IA, e-mail,
// Meta e os de antes) e "Outra tarefa" para o desconhecido. O motivo é o reason da list_failed_jobs como veio: a frase
// de limite do Figma só aparece se o servidor mandar (o last_error "falha: rate_limit" não chega ao front).
test("falhas: nome de cada tipo do banco, figma_import, motivo como veio e tipo desconhecido; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const LIMITE_FIGMA = "Limite do Figma. Tente de novo mais tarde.";
  const tipos: [string, string, string][] = [
    ["figma_import", "Importação do Figma", LIMITE_FIGMA],
    ["ai_flow_draft", "Gerar rascunho com IA", "A tarefa falhou."],
    [
      "email_domain_check",
      "Conferir o domínio de e-mail",
      "A conferência automática do domínio de envio falhou. Abra a tela do domínio e clique em Verificar.",
    ],
    ["meta_capi", "Enviar venda para a Meta", "A tarefa falhou."],
    ["wa_process_event", "Processar evento do WhatsApp", "A tarefa falhou."],
    ["wa_group_sync", "Atualizar os grupos do WhatsApp", "A tarefa falhou."],
    ["wa_group_members", "Atualizar os membros do grupo", "A tarefa falhou."],
    ["wa_group_create", "Criar grupo do WhatsApp", "A tarefa falhou."],
    ["wa_group_send", "Enviar mensagem nos grupos", "A tarefa falhou."],
    ["wa_group_picture", "Guardar a foto do grupo", "A tarefa falhou."],
    ["wa_profile_fetch", "Buscar o perfil do número", "A tarefa falhou."],
    ["wa_instance_cleanup", "Limpar a conexão antiga do WhatsApp", "A tarefa falhou."],
    ["tarefa_que_nao_existe", "Outra tarefa", "A tarefa falhou."],
  ];
  await page.route(/\/rest\/v1\/rpc\/list_failed_jobs/, (route) =>
    route.fulfill({
      json: tipos.map(([kind, , reason], i) => ({
        id: 300 + i,
        kind,
        status: "dead",
        attempts: 5,
        reason,
        failed_at: "2026-11-23T12:00:00.000Z",
        can_retry: false,
      })),
    }),
  );
  await page.goto("/settings/failures");
  const itens = page.getByRole("listitem").filter({ hasText: "tentativas" });
  await expect(itens).toHaveCount(tipos.length, { timeout: 30_000 });
  for (const [i, [, nome, motivo]] of tipos.entries()) {
    await expect(itens.nth(i).getByText(nome, { exact: true })).toBeVisible();
    await expect(itens.nth(i).getByText(motivo, { exact: true })).toBeVisible();
  }
  await expect(page.getByText("Outra tarefa", { exact: true })).toHaveCount(1);
  await claroEEscuro(page, foto, "falhas-tipos");
  await page.setViewportSize({ width: 390, height: 844 });
  await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(
    true,
  );
  await claroEEscuro(page, foto, "falhas-tipos-390");
  expect(bloqueados).toEqual([]);
});
