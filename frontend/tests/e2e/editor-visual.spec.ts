import { expect, test, type Locator, type Page } from "@playwright/test";

// Prova real da I1 (visual do editor) no Wolf Gestão: cria o fluxo "Teste visual WolFlow" com um bloco de cada tipo,
// pelas mesmas funções do app (src/lib/api.ts), tira os screenshots dos blocos em claro e escuro a 1440 px, da
// condição ligada nas duas saídas e do Esperar com 30 segundos e 1 hora, e arquiva o fluxo no fim. Nunca publica:
// o gatilho fica só no rascunho. Mesmas proteções de credencial do login.spec.ts.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const NOME = "Teste visual WolFlow";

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

test("editor visual: blocos, condição e esperar", async ({ page }, testInfo) => {
  // Cria e arquiva um fluxo no Wolf Gestão: escrita real (#330).
  test.skip(process.env["PROVA_REAL"] !== "1", "escrita real, roda só com PROVA_REAL=1");
  test.setTimeout(180_000);
  const email = process.env["WOLFLOW_EMAIL"];
  const senha = process.env["WOLFLOW_SENHA"];
  if (!email || !senha) throw new Error("Defina WOLFLOW_EMAIL e WOLFLOW_SENHA.");
  await page.setViewportSize({ width: 1440, height: 900 });

  await page.goto("/login");
  const entrar = page.getByRole("button", { name: "Entrar", exact: true });
  await expect(entrar).toBeEnabled({ timeout: 60_000 });
  await preencher(page.locator("#email"), email);
  await preencher(page.locator("#senha"), senha);
  await entrar.click();
  await expect(page).not.toHaveURL(/\/login/, { timeout: 30_000 });

  // Cria o fluxo (o id fica guardado logo depois, para o finally arquivar mesmo se o save falhar) e grava o
  // rascunho com um bloco de cada tipo (as funções do api.ts que o app usa).
  const flowId = await page.evaluate(
    async ({ ws, nome }) => {
      const api = await import("/src/lib/api.ts");
      localStorage.setItem("wolflow:workspace-ativo", ws);
      return api.createFlow(ws, nome);
    },
    { ws: WOLF_GESTAO, nome: NOME },
  );

  try {
    await page.evaluate(
      async ({ ws, id }) => {
        const api = await import("/src/lib/api.ts");
        const contas = await api.listIgAccounts(ws);
        const tags = await api.listTags(ws);
        const tag = tags[0]?.id ?? "";
        const rascunho = await api.getFlowDraft(ws, id);
        const no = (
          nid: string,
          type: string,
          x: number,
          y: number,
          data: Record<string, unknown>,
        ) => ({
          id: nid,
          type,
          position: { x, y },
          data,
        });
        const lig = (s: string, t: string, h: string | null = null) => ({
          id: `ligacao-${s}-${h ?? "p"}-${t}`,
          source: s,
          target: t,
          sourceHandle: h,
        });
        const graph = {
          schema_version: 1,
          nodes: [
            no("gatilho-1", "trigger", 0, 0, {
              kind: "ig_comment",
              ig_account_id: contas[0]?.id ?? "",
              keywords: ["teste-visual-nunca-publica"],
              match_mode: "contains",
            }),
            no("resp-1", "public_reply", 330, 0, { variants: ["Te mandei no direct!"] }),
            no("msg-1", "send_message", 660, 0, {
              text: "Oi, {{first_name}}! Quer o link?",
              buttons: [{ id: "btn-sim", title: "Quero" }],
            }),
            no("msg-2", "send_message", 990, 0, { text: "Aqui está o que você pediu." }),
            no("aguarda-1", "wait_reply", 0, 320, { timeout_minutes: 60 }),
            no("esp-30", "delay", 330, 320, { seconds: 30 }),
            no("esp-1h", "delay", 660, 320, { seconds: 3600 }),
            no("cond-1", "condition", 990, 320, {
              rules: [{ field: "tag", op: "has", value: tag }],
            }),
            no("acao-1", "action", 1330, 220, { kind: "add_tag", tag_id: tag }),
            no("equipe-1", "handoff", 1330, 470, {}),
          ],
          edges: [
            lig("gatilho-1", "resp-1"),
            lig("resp-1", "msg-1"),
            lig("msg-1", "msg-2", "btn-sim"),
            lig("msg-2", "aguarda-1"),
            lig("aguarda-1", "esp-30", "reply"),
            lig("aguarda-1", "esp-1h", "timeout"),
            lig("esp-30", "cond-1"),
            lig("cond-1", "acao-1", "true"),
            lig("cond-1", "equipe-1", "false"),
          ],
        };
        await api.saveFlowDraft(
          id,
          graph as Parameters<typeof api.saveFlowDraft>[1],
          rascunho?.draft_revision ?? null,
        );
      },
      { ws: WOLF_GESTAO, id: flowId },
    );

    await page.goto(`/flows/${flowId}`);
    const no = (id: string) => page.locator(`.react-flow__node[data-id="${id}"]`);
    await expect(no("cond-1")).toBeVisible({ timeout: 30_000 });
    await page.waitForTimeout(800);
    const escuro = async (v: boolean) => {
      await page.evaluate((v) => document.documentElement.classList.toggle("dark", v), v);
      await page.waitForTimeout(400);
    };
    const foto = (nome: string) => testInfo.outputPath(`${nome}.png`);

    // 1. Os 8 tipos, claro e escuro
    const tipos: [string, string][] = [
      ["gatilho-1", "gatilho"],
      ["msg-1", "mensagem"],
      ["resp-1", "resposta-publica"],
      ["aguarda-1", "aguardar-resposta"],
      ["esp-30", "esperar"],
      ["cond-1", "condicao"],
      ["acao-1", "acao"],
      ["equipe-1", "equipe"],
    ];
    for (const tema of ["claro", "escuro"]) {
      await escuro(tema === "escuro");
      await page.screenshot({ path: foto(`1-canvas-${tema}`), mask: [rodape(page)] });
      for (const [id, nome] of tipos) {
        await no(id).screenshot({ path: foto(`1-${nome}-${tema}`) });
      }
    }
    await expect(no("msg-2")).toContainText("Próximo passo");

    // 2. Condição ligada nas duas saídas
    for (const tema of ["claro", "escuro"]) {
      await escuro(tema === "escuro");
      const caixa = await page.evaluate(() => {
        const r = ["cond-1", "acao-1", "equipe-1"].map((i) =>
          document.querySelector(`.react-flow__node[data-id="${i}"]`)!.getBoundingClientRect(),
        );
        const x = Math.min(...r.map((b) => b.x)) - 20;
        const y = Math.min(...r.map((b) => b.y)) - 20;
        return {
          x,
          y,
          width: Math.max(...r.map((b) => b.right)) - x + 20,
          height: Math.max(...r.map((b) => b.bottom)) - y + 20,
        };
      });
      await page.screenshot({ path: foto(`2-condicao-${tema}`), clip: caixa });
    }
    await escuro(false);

    // 3. Esperar uma vez só, com 30 segundos e com 1 hora
    for (const [id, valor] of [
      ["esp-30", "30 segundos"],
      ["esp-1h", "1 hora"],
    ] as const) {
      const texto = await no(id).innerText();
      expect(texto.match(/Esperar/g)?.length).toBe(1);
      expect(texto.replace(/\s+/g, " ")).toContain(valor);
      await no(id).screenshot({ path: foto(`3-esperar-${valor.replace(" ", "-")}`) });
    }
  } finally {
    // Arquiva sempre, sem publicar.
    await page.evaluate(async (id) => {
      const api = await import("/src/lib/api.ts");
      await api.setFlowStatus(id, "archived");
    }, flowId);
  }
});

// fix-ig (Manywolf docs/recados-front.md:588-608): avisos do salvar e do publicar no editor. Tudo simulado por
// page.route: o rascunho, a conta do Instagram, a mw-flow-save e a mw-flow-publish; nenhuma escrita chega ao banco.
const FLUXO = "00000000-0000-4000-8000-0000000000aa";
const CONTA = "00000000-0000-4000-8000-0000000000ab";
const TEXTO_RESPONDER =
  "As próximas mensagens só saem quando a pessoa responder. Para ir mais rápido, coloque um botão na mensagem anterior.";
const TEXTO_CONTEUDO =
  "Arquivo, imagem ou resposta rápida não sai como resposta ao comentário. Comece com uma mensagem de texto (pode ter botão) e mande o arquivo depois que a pessoa responder.";
const TEXTO_DESCONHECIDO = "Este bloco tem um aviso. Confira antes de publicar.";
const DO_BANCO = "texto do banco que não aparece";

type Aviso = { code: string; node_id?: string; message: string };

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

async function entrarNoWolf(page: Page) {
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

async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string, alvo?: Locator) {
  const tirar = (caminho: string) =>
    alvo
      ? alvo.screenshot({ path: caminho })
      : page.screenshot({ path: caminho, mask: [rodape(page)] });
  await tirar(foto(`${nome}-claro`));
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await page.waitForTimeout(400);
  await tirar(foto(`${nome}-escuro`));
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await page.waitForTimeout(400);
}

// Contraste da marca (o triângulo do aviso) sobre o fundo do bloco. A marca é achada pelo texto oculto "Aviso: …", não
// por classe: o ícone é o svg ao lado desse texto, e o fundo é o do primeiro ancestral com cor de fundo não transparente.
async function contrasteDaMarca(no: Locator) {
  return no.getByText(/^Aviso: /).evaluate((texto) => {
    const marca = texto.parentElement!;
    const svg = marca.querySelector("svg")!;
    const rgba = (c: string) => (c.match(/[\d.]+/g) ?? []).map(Number);
    let fundo: Element | null = marca;
    while (fundo && (rgba(getComputedStyle(fundo).backgroundColor)[3] ?? 1) === 0) {
      fundo = fundo.parentElement;
    }
    const lum = (c: number[]) => {
      const [r, g, b] = c.slice(0, 3).map((v) => {
        const s = v / 255;
        return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
      });
      return 0.2126 * r! + 0.7152 * g! + 0.0722 * b!;
    };
    const a = lum(rgba(getComputedStyle(svg).color));
    const b = lum(rgba(getComputedStyle(fundo ?? document.body).backgroundColor));
    return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
  });
}

test("fix-ig: avisos do salvar e do publicar no nó e na faixa, 422 igual e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrarNoWolf(page);

  const grafo = {
    schema_version: 1,
    nodes: [
      {
        id: "gatilho-1",
        type: "trigger",
        position: { x: 0, y: 0 },
        data: {
          kind: "ig_comment",
          ig_account_id: CONTA,
          keywords: ["quero"],
          match_mode: "contains",
        },
      },
      {
        id: "msg-1",
        type: "send_message",
        position: { x: 330, y: 0 },
        data: { text: "Oi! Quer o material?", buttons: [{ id: "btn-sim", title: "Quero" }] },
      },
      {
        id: "msg-2",
        type: "send_message",
        position: { x: 660, y: 0 },
        data: { text: "Aqui está o material." },
      },
    ],
    edges: [
      { id: "ligacao-1", source: "gatilho-1", target: "msg-1", sourceHandle: null },
      { id: "ligacao-2", source: "msg-1", target: "msg-2", sourceHandle: "btn-sim" },
    ],
  };
  await page.route(/\/rest\/v1\/flows\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: FLUXO,
          name: "Fluxo de avisos (simulado)",
          status: "draft",
          active_version_id: null,
          draft_graph: grafo,
          draft_revision: 3,
          updated_at: "2026-11-10T12:00:00.000Z",
        },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/ig_accounts\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: CONTA,
          username: "conta_teste",
          name: "Conta de teste",
          profile_picture_url: null,
          account_type: "BUSINESS",
          status: "connected",
          webhook_subscribed: true,
          token_expires_at: "2027-03-01T12:00:00.000Z",
          connected_at: "2026-09-01T12:00:00.000Z",
        },
      ],
    }),
  );
  let avisosSave: Aviso[] = [];
  let errosSave: { code: string; node_id?: string }[] = [];
  let revisao = 3;
  const salvos: unknown[] = [];
  await page.route(/\/functions\/v1\/mw-flow-save/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    salvos.push(route.request().postDataJSON());
    revisao += 1;
    return route.fulfill({
      json: {
        updated_at: new Date().toISOString(),
        draft_revision: revisao,
        validation_errors: errosSave,
        warnings: avisosSave,
      },
    });
  });
  let publicar: { status: number; json: unknown } = { status: 200, json: {} };
  await page.route(/\/functions\/v1\/mw-flow-publish/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    return route.fulfill(publicar);
  });

  // Blocos pelo nome acessível (tipo e resumo, depois "Erro: …" e "Aviso: …"); a marca do bloco pelo texto do leitor de
  // tela ("Aviso: …" e "Erro: …", ao lado do ícone).
  const RESUMO = { "msg-1": "Oi! Quer o material?", "msg-2": "Aqui está o material." } as const;
  const escapar = (t: string) => t.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const no = (id: keyof typeof RESUMO) =>
    page.getByRole("group", { name: new RegExp(`^Mensagem: ${escapar(RESUMO[id])}`) });
  const blocosComAviso = page.getByRole("group", { name: /Aviso: / });
  const marcaAviso = (bloco: Locator) => bloco.getByText(/^Aviso: /);
  const faixa = page.getByRole("status").filter({ hasText: "neste fluxo" });
  // Muda o grafo (um bloco novo pela paleta) e espera o save sair.
  const salvar = async () => {
    const antes = salvos.length;
    await page
      .getByRole("group", { name: "Blocos do fluxo" })
      .getByRole("button", { name: /^Mensagem/ })
      .click();
    await expect.poll(() => salvos.length, { timeout: 20_000 }).toBeGreaterThan(antes);
  };

  await test.step("abre sem faixa", async () => {
    await page.goto(`/flows/${FLUXO}`);
    await expect(no("msg-2")).toBeVisible({ timeout: 30_000 });
    await expect(faixa).toHaveCount(0);
  });

  await test.step("save com 1 aviso de cada código: marca o nó certo e mostra a faixa", async () => {
    avisosSave = [
      { code: "reply_needed", node_id: "msg-2", message: DO_BANCO },
      { code: "private_reply_content", node_id: "msg-1", message: "" },
    ];
    await salvar();
    await expect(faixa).toContainText("2 avisos neste fluxo", { timeout: 20_000 });
    await expect(
      faixa.getByRole("button", { name: new RegExp(TEXTO_RESPONDER.slice(0, 30)) }),
    ).toBeVisible();
    await expect(
      faixa.getByRole("button", { name: new RegExp(TEXTO_CONTEUDO.slice(0, 30)) }),
    ).toBeVisible();
    await expect(page.getByText(DO_BANCO)).toHaveCount(0);
    for (const [id, texto] of [
      ["msg-2", TEXTO_RESPONDER],
      ["msg-1", TEXTO_CONTEUDO],
    ] as const) {
      await expect(no(id)).toHaveAccessibleName(
        new RegExp(`Aviso: ${escapar(texto.slice(0, 40))}`),
      );
      await expect(no(id).getByText(`Aviso: ${texto}`, { exact: true })).toHaveCount(1);
      await expect(no(id).getByText(texto, { exact: true })).toBeVisible();
    }
    // Só os 2 blocos dos avisos: o gatilho fica sem.
    await expect(blocosComAviso).toHaveCount(2);
    for (const tema of ["claro", "escuro"]) {
      await page.evaluate(
        (v) => document.documentElement.classList.toggle("dark", v),
        tema === "escuro",
      );
      await page.waitForTimeout(400);
      const c = await contrasteDaMarca(no("msg-2"));
      console.log(`contraste da marca (${tema}): ${c.toFixed(2)}:1`);
      expect(c).toBeGreaterThanOrEqual(3);
    }
    await page.evaluate(() => document.documentElement.classList.remove("dark"));
    await claroEEscuro(page, foto, "avisos-1-faixa");
    // O bloco novo move o canvas: o botão da faixa leva ao bloco do aviso (seleciona e centraliza) antes do recorte.
    await faixa.getByRole("button", { name: new RegExp(TEXTO_RESPONDER.slice(0, 30)) }).click();
    // Selecionado: o painel do bloco abre com a mensagem dele.
    await expect(page.getByRole("complementary").getByLabel("Mensagem")).toHaveValue(
      RESUMO["msg-2"],
    );
    await page.waitForTimeout(500);
    await claroEEscuro(page, foto, "avisos-1-no-marcado", no("msg-2"));
  });

  await test.step("erro e aviso no mesmo nó: a cor é a do erro e os dois textos aparecem", async () => {
    avisosSave = [{ code: "reply_needed", node_id: "msg-2", message: "" }];
    errosSave = [{ code: "text_length", node_id: "msg-2" }];
    await salvar();
    await expect(
      no("msg-2").getByText("Escreva a mensagem (até 1000 caracteres).", { exact: true }),
    ).toBeVisible({
      timeout: 20_000,
    });
    await expect(no("msg-2").getByText(TEXTO_RESPONDER, { exact: true })).toBeVisible();
    // A marca é a do erro: "Erro: …" ao lado do ícone, sem a marca do aviso.
    await expect(no("msg-2").getByText(/^Erro: /)).toHaveCount(1);
    await expect(marcaAviso(no("msg-2"))).toHaveCount(0);
    errosSave = [];
  });

  await test.step("node_id fora do grafo só na faixa; código desconhecido com o texto padrão", async () => {
    avisosSave = [
      { code: "reply_needed", node_id: "nao-existe", message: "" },
      { code: "codigo_novo", node_id: "msg-1", message: DO_BANCO },
    ];
    await salvar();
    await expect(faixa).toContainText("2 avisos neste fluxo", { timeout: 20_000 });
    await expect(faixa.getByText(TEXTO_RESPONDER, { exact: true })).toBeVisible();
    await expect(
      faixa.getByRole("button", { name: new RegExp(TEXTO_RESPONDER.slice(0, 30)) }),
    ).toHaveCount(0);
    await expect(
      page.getByRole("group", { name: /Saídas:|Sem saída/ }).getByText(TEXTO_RESPONDER),
    ).toHaveCount(0);
    await expect(no("msg-1").getByText(TEXTO_DESCONHECIDO, { exact: true })).toBeVisible();
    await expect(page.getByText(DO_BANCO)).toHaveCount(0);
  });

  await test.step("save seguinte sem avisos limpa a faixa e as marcas", async () => {
    avisosSave = [];
    await salvar();
    await expect(faixa).toHaveCount(0, { timeout: 20_000 });
    await expect(blocosComAviso).toHaveCount(0);
  });

  await test.step("publicar com 2 avisos: Publicado com 2 avisos", async () => {
    publicar = {
      status: 200,
      json: {
        version: 4,
        version_id: "00000000-0000-4000-8000-0000000000ac",
        warnings: [
          { code: "reply_needed", node_id: "msg-2", message: DO_BANCO },
          { code: "private_reply_content", node_id: "msg-1", message: DO_BANCO },
        ],
      },
    };
    await page
      .getByRole("button", { name: /Publicar/ })
      .first()
      .click();
    await expect(page.getByText("Publicado com 2 avisos").first()).toBeVisible({ timeout: 20_000 });
    await expect(page.getByText(/Publicado · versão/)).toHaveCount(0);
    await expect(faixa).toContainText("2 avisos neste fluxo");
    await expect(marcaAviso(no("msg-2"))).toHaveCount(1);
    await expect(marcaAviso(no("msg-1"))).toHaveCount(1);
    await expect(page.getByText(DO_BANCO)).toHaveCount(0);
    await claroEEscuro(page, foto, "avisos-2-publicado");
  });

  // E.2: o publicar faz o flush do que está na tela; o save desse flush (sem avisos) não apaga os avisos do publicar.
  await test.step("editar e publicar em seguida mantém os avisos do publicar", async () => {
    avisosSave = [];
    const antes = salvos.length;
    await page
      .getByRole("group", { name: "Blocos do fluxo" })
      .getByRole("button", { name: /^Mensagem/ })
      .click();
    await page
      .getByRole("button", { name: /Publicar/ })
      .first()
      .click();
    await expect(page.getByText("Publicado com 2 avisos").first()).toBeVisible({ timeout: 20_000 });
    expect(salvos.length, "o publicar salvou antes").toBeGreaterThan(antes);
    await page.waitForTimeout(2_000);
    await expect(faixa).toContainText("2 avisos neste fluxo");
    await expect(marcaAviso(no("msg-2"))).toHaveCount(1);
    await expect(marcaAviso(no("msg-1"))).toHaveCount(1);
    await claroEEscuro(page, foto, "avisos-2b-editar-e-publicar");
  });

  await test.step("422 do publicar igual a antes", async () => {
    publicar = {
      status: 422,
      json: { validation_errors: [{ code: "text_length", node_id: "msg-2" }] },
    };
    await page
      .getByRole("button", { name: /Publicar/ })
      .first()
      .click();
    const lista = page.getByLabel("Corrija antes de publicar");
    await expect(lista).toContainText("Escreva a mensagem (até 1000 caracteres).", {
      timeout: 20_000,
    });
    await page.keyboard.press("Escape");
  });

  await test.step("390 px", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.waitForTimeout(400);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await expect(faixa).toBeVisible();
    await claroEEscuro(page, foto, "avisos-3-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(bloqueados).toEqual([]);
});
