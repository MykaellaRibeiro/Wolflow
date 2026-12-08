import { expect, test, type Locator, type Page, type Route } from "@playwright/test";

// Prova da B16 + B16b (Manywolf docs/recados-front.md:324-372; docs/lovable-prompts/utm-1.md): Configurações › UTM
// automática e o cartão "UTM" no editor da campanha do WhatsApp. Tudo simulado por page.route: login real no Wolf
// Gestão só para abrir as telas; utm_settings_get, utm_settings_set, utm_preview, campaign_utm_set, a coluna utm e a
// campanha respondem pelo mock. Toda escrita real é bloqueada. Capturas só com dado simulado (o rodapé com o e-mail da
// sessão sai coberto).
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const CONTA = "00000000-0000-4000-8000-0000000000a1";
const CAMPANHA = "00000000-0000-4000-8000-0000000000c3";
const ERRO_VALOR =
  "Use só letras minúsculas, números, ponto, hífen e sublinhado, até 100 caracteres.";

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

async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string) {
  await page.screenshot({ path: foto(`${nome}-claro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await semTransicao(page);
  await page.screenshot({ path: foto(`${nome}-escuro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await semTransicao(page);
}

// A troca de tema anima as cores: espera as animações acabarem (sem tempo fixo).
const semTransicao = (page: Page) =>
  page.evaluate(() =>
    Promise.all(
      document
        .getAnimations()
        .filter((a) => a.effect?.getTiming().iterations !== Infinity)
        .map((a) => a.finished.catch(() => null)),
    ).then(() => null),
  );

const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});
const viraViewer = (page: Page) =>
  page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });

type Padrao = {
  enabled: boolean;
  whatsapp: { source: string; medium: string };
  email: { source: string; medium: string };
  instagram: { source: string; medium: string };
};

// A prévia monta o link com o padrão salvo, como o servidor; com id, entra o utm_id da campanha.
function previa(p: Padrao, troca: Record<string, unknown> | null, q: Record<string, unknown>) {
  const kind = String(q["p_kind"]);
  const canal = kind === "wa_campaign" ? "whatsapp" : (kind as "whatsapp" | "email" | "instagram");
  const base = String(q["p_url"]);
  const t = troca ?? {};
  const campanha = q["p_id"] ? "lancamento-de-teste" : "nome-da-campanha";
  const partes = [
    `utm_source=${t["source"] ?? p[canal].source}`,
    `utm_medium=${t["medium"] ?? p[canal].medium}`,
    `utm_campaign=${t["campaign"] ?? campanha}`,
    `utm_content=${t["content"] ?? "link-1"}`,
    ...(q["p_id"] ? ["utm_id=w-1a2b3c4d"] : []),
  ];
  return `${base}?${partes.join("&")}`;
}

async function simular(page: Page) {
  const s = {
    padrao: {
      enabled: true,
      whatsapp: { source: "whatsapp", medium: "grupo-vip" },
      email: { source: "wolflow", medium: "email" },
      instagram: { source: "instagram", medium: "dm" },
    } as Padrao,
    troca: null as Record<string, unknown> | null,
    salvos: [] as Record<string, unknown>[],
    trocas: [] as Record<string, unknown>[],
    previas: [] as Record<string, unknown>[],
    get: null as (() => { status?: number; json: unknown }) | null,
    set: null as ((c: Record<string, unknown>) => { status?: number; json: unknown }) | null,
    utmSet: null as ((c: Record<string, unknown>) => { status?: number; json: unknown }) | null,
  };
  await page.route(/\/rest\/v1\/rpc\/utm_settings_get/, (route) => {
    const r = s.get?.() ?? { json: s.padrao };
    return route.fulfill({ status: r.status ?? 200, json: r.json });
  });
  await page.route(/\/rest\/v1\/rpc\/utm_settings_set/, async (route) => {
    const c = corpo(route);
    s.salvos.push(c);
    await new Promise((r) => setTimeout(r, 300));
    if (s.set) {
      const r = s.set(c);
      return route.fulfill({ status: r.status ?? 200, json: r.json });
    }
    s.padrao = { ...s.padrao, ...(c["p_settings"] as Partial<Padrao>) };
    return route.fulfill({ json: s.padrao });
  });
  await page.route(/\/rest\/v1\/rpc\/utm_preview/, (route) => {
    const req = route.request();
    const q =
      req.method() === "GET" ? Object.fromEntries(new URL(req.url()).searchParams) : corpo(route);
    s.previas.push({ ...q, metodo: req.method() });
    return route.fulfill({ json: previa(s.padrao, q["p_id"] ? s.troca : null, q) });
  });
  return s;
}

async function campanhaSimulada(page: Page, s: Awaited<ReturnType<typeof simular>>) {
  // B19c: o rascunho tem o seletor de grupo automático, que lê a wa_rotation_list (lista vazia aqui).
  await page.route(/\/rest\/v1\/rpc\/wa_rotation_list/, (route) =>
    route.fulfill({ json: { items: [] } }),
  );
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: CONTA,
          workspace_id: WOLF_GESTAO,
          provider: "evolution",
          phone: "5511912345678",
          profile_name: "Número de teste",
          status: "connected",
          status_reason: null,
          connected_at: "2026-10-20T12:00:00.000Z",
          private_send_risk_accepted_at: null,
          private_send_risk_accepted_by: null,
          private_send_risk_terms_version: null,
          created_at: "2026-10-20T12:00:00.000Z",
          updated_at: "2026-10-20T12:00:00.000Z",
        },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/wa_groups\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: "00000000-0000-4000-8000-000000000101",
          wa_account_id: CONTA,
          subject: "Turma de teste 1",
          size: 120,
          synced_at: "2026-10-20T12:00:00.000Z",
          created_at: "2026-10-20T12:00:00.000Z",
        },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/ai_flow_drafts\?/, (route) => route.fulfill({ json: [] }));
  await page.route(/\/rest\/v1\/wa_group_campaigns\?/, (route) =>
    route.fulfill({ json: { id: CAMPANHA, utm: s.troca } }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_report/, (route) =>
    route.fulfill({
      json: {
        id: CAMPANHA,
        workspace_id: WOLF_GESTAO,
        wa_account_id: CONTA,
        name: "Lançamento de teste",
        group_ids: ["00000000-0000-4000-8000-000000000101"],
        status: "draft",
        draft_revision: 1,
        created_by: null,
        created_at: "2026-11-10T12:00:00.000Z",
        updated_at: "2026-11-10T12:00:00.000Z",
        steps: [
          {
            id: "00000000-0000-4000-8000-0000000000e1",
            send_at: "2026-12-10T13:00:00.000Z",
            kind: "text",
            body: "A aula começa às 20h. Inscreva-se em https://loja.exemplo.com.br/aula",
            media_asset_id: null,
            poll_question: null,
            poll_options: null,
            poll_multi: false,
            mention_all: false,
            status: "pending",
            broadcast_id: null,
            broadcast: null,
            groups: [],
            votos: null,
            votantes: null,
            leitura: null,
          },
        ],
      },
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/campaign_utm_set/, async (route) => {
    const c = corpo(route);
    s.trocas.push(c);
    await new Promise((r) => setTimeout(r, 300));
    if (s.utmSet) {
      const r = s.utmSet(c);
      return route.fulfill({ status: r.status ?? 200, json: r.json });
    }
    s.troca = (c["p_utm"] as Record<string, unknown> | null) ?? null;
    return route.fulfill({ json: { override: s.troca, utm: null } });
  });
}

const cartaoCanal = (page: Page, nome: string) =>
  page.getByRole("region", { name: nome, exact: true });

test("UTM automática: admin vê o padrão com as prévias, valida, salva só o que mudou e vê os erros", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);

  await test.step("menu e tela com os 3 canais, as prévias e as regras", async () => {
    await page.goto("/settings/tags");
    await page
      .getByRole("navigation", { name: "Principal" })
      .getByRole("link", { name: "UTM automática" })
      .click();
    await expect(page).toHaveURL(/\/settings\/utm$/);
    const wa = cartaoCanal(page, "WhatsApp");
    await expect(wa.getByLabel("utm_medium")).toHaveValue("grupo-vip", { timeout: 30_000 });
    await expect(wa).toContainText("utm_medium=grupo-vip");
    await expect(wa).toContainText("utm_campaign=nome-da-campanha");
    await expect(wa).not.toContainText("utm_id");
    await expect(cartaoCanal(page, "E-mail").getByLabel("utm_source")).toHaveValue("wolflow");
    await expect(cartaoCanal(page, "Instagram")).toContainText(
      "No Instagram, o padrão já pode ser salvo, mas só passa a valer quando os links do Instagram ganharem UTM.",
    );
    await expect(
      page.getByText("Nossos links, wa.me, chat.whatsapp.com e encurtadores não recebem UTM."),
    ).toBeVisible();
    await expect(page.getByLabel("UTM automática nos links")).toBeChecked();
    // A prévia do padrão (p_id nulo) vai por POST; as 3 saíram.
    expect(s.previas.filter((p) => p["metodo"] === "POST")).toHaveLength(3);
    await claroEEscuro(page, foto, "utm-1-padrao");
  });

  await test.step("valor com maiúscula é recusado na tela, sem chamar o servidor", async () => {
    const medium = cartaoCanal(page, "WhatsApp").getByLabel("utm_medium");
    await medium.fill("Grupo");
    await expect(cartaoCanal(page, "WhatsApp").getByText(ERRO_VALOR)).toBeVisible();
    await expect(medium).toHaveAttribute("aria-invalid", "true");
    await page.getByRole("button", { name: "Salvar" }).click();
    expect(s.salvos).toHaveLength(0);
    await claroEEscuro(page, foto, "utm-2-erro-campo");
  });

  await test.step("42501 e 22023 com a frase do banco; 42501 vazio com o padrão", async () => {
    const medium = cartaoCanal(page, "WhatsApp").getByLabel("utm_medium");
    await medium.fill("grupo-teste");
    for (const [r, texto] of [
      [
        erroPg(403, "42501", "Só o admin do workspace pode mudar a UTM automática."),
        "Só o admin do workspace pode mudar a UTM automática.",
      ],
      [erroPg(403, "42501", ""), "Você não tem permissão para isso."],
      [erroPg(400, "22023", "Configuração de UTM inválida."), "Configuração de UTM inválida."],
      [erroPg(404, "P0002", "Workspace não encontrado."), "Não encontrado."],
    ] as const) {
      s.set = () => r;
      await page.getByRole("button", { name: "Salvar" }).click();
      await expect(page.getByRole("alert").filter({ hasText: texto })).toBeVisible({
        timeout: 20_000,
      });
    }
  });

  await test.step("salvar manda só o que mudou e a prévia relê", async () => {
    s.set = null;
    s.salvos = [];
    await page.getByRole("button", { name: "Salvar" }).click();
    await expect(page.getByText("UTM automática salva.", { exact: false })).toBeVisible({
      timeout: 20_000,
    });
    expect(s.salvos).toEqual([
      {
        p_workspace_id: WOLF_GESTAO,
        p_settings: { whatsapp: { source: "whatsapp", medium: "grupo-teste" } },
      },
    ]);
    await expect(cartaoCanal(page, "WhatsApp")).toContainText("utm_medium=grupo-teste", {
      timeout: 20_000,
    });
    await expect(page.getByRole("button", { name: "Salvar" })).toBeDisabled();
  });
  expect(bloqueados).toEqual([]);
});

test("UTM automática: viewer só lê; carregando, erro e 390 px", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);

  await test.step("erro da leitura com Tentar de novo", async () => {
    s.get = () => erroPg(500, "XX000", "falhou");
    await page.goto("/settings/utm");
    await expect(
      page.getByText("Não foi possível carregar. Tente de novo em instantes."),
    ).toBeVisible({ timeout: 30_000 });
    s.get = null;
    await page.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(cartaoCanal(page, "WhatsApp").getByLabel("utm_medium")).toHaveValue("grupo-vip");
  });

  await test.step("390 px sem rolar na horizontal", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => {
        const main = document.querySelector("main")!;
        return (
          document.documentElement.scrollWidth <= window.innerWidth &&
          main.scrollWidth <= main.clientWidth
        );
      }),
    ).toBe(true);
    await claroEEscuro(page, foto, "utm-3-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("viewer: campos só leitura e sem Salvar", async () => {
    await viraViewer(page);
    await page.goto("/settings/utm");
    const medium = cartaoCanal(page, "WhatsApp").getByLabel("utm_medium");
    await expect(medium).toHaveValue("grupo-vip", { timeout: 30_000 });
    await expect(medium).toHaveAttribute("readonly", "");
    await expect(page.getByLabel("UTM automática nos links")).toBeDisabled();
    await expect(page.getByRole("button", { name: "Salvar" })).toHaveCount(0);
    await expect(page.getByText("Só o admin do workspace muda a UTM automática.")).toBeVisible();
  });
  expect(s.salvos).toHaveLength(0);
  expect(bloqueados).toEqual([]);
});

test("cartão UTM na campanha do WhatsApp: prévia com utm_id, salvar a troca, voltar ao padrão e viewer", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  await campanhaSimulada(page, s);
  const cartao = page.getByRole("region", { name: "UTM", exact: true });

  await test.step("a prévia sai com o primeiro link da mensagem e o utm_id, por GET", async () => {
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(cartao).toContainText("utm_id=w-1a2b3c4d", { timeout: 30_000 });
    await expect(cartao).toContainText("https://loja.exemplo.com.br/aula");
    await expect(cartao.getByText("Vale para os links que ainda vão sair.")).toBeVisible();
    await expect(
      cartao.getByText(
        "O utm_id identifica esta campanha nos relatórios de venda e não pode ser trocado.",
      ),
    ).toBeVisible();
    // Vazio mostra o padrão: source e medium do canal WhatsApp; campaign e content, a regra do servidor.
    await expect(cartao.getByLabel("utm_source")).toHaveAttribute(
      "placeholder",
      "Padrão: whatsapp",
    );
    await expect(cartao.getByLabel("utm_medium")).toHaveAttribute(
      "placeholder",
      "Padrão: grupo-vip",
    );
    await expect(cartao.getByLabel("utm_campaign")).toHaveAttribute(
      "placeholder",
      "Padrão: nome da campanha",
    );
    await expect(cartao.getByRole("button", { name: "Voltar ao padrão do workspace" })).toHaveCount(
      0,
    );
    const comId = s.previas.filter((p) => p["p_id"] === CAMPANHA);
    expect(comId.length).toBeGreaterThan(0);
    expect(comId.every((p) => p["metodo"] === "GET")).toBe(true);
    await cartao.scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "utm-4-cartao-campanha");
  });

  await test.step("igual ao padrão não é troca: sem aviso e sem Salvar", async () => {
    await cartao.getByLabel("utm_source").fill("whatsapp");
    await cartao.getByLabel("utm_medium").fill("grupo-vip");
    await expect(cartao.getByText("UTM não salva")).toHaveCount(0);
    await expect(cartao.getByRole("button", { name: "Salvar UTM" })).toBeDisabled();
    expect(s.trocas).toHaveLength(0);
  });

  await test.step("validação, erro do banco e salvar só o que mudou", async () => {
    await cartao.getByLabel("utm_campaign").fill("Lancamento");
    await expect(cartao.getByText(ERRO_VALOR)).toBeVisible();
    await cartao.getByRole("button", { name: "Salvar UTM" }).click();
    expect(s.trocas).toHaveLength(0);
    await cartao.getByLabel("utm_campaign").fill("lancamento-teste");
    s.utmSet = () => erroPg(403, "42501", "Só admin e editor podem mudar a UTM da campanha.");
    await cartao.getByRole("button", { name: "Salvar UTM" }).click();
    await expect(cartao.getByRole("alert")).toHaveText(
      "Só admin e editor podem mudar a UTM da campanha.",
      { timeout: 20_000 },
    );
    s.utmSet = null;
    await cartao.getByRole("button", { name: "Salvar UTM" }).click();
    await expect(cartao).toContainText("utm_campaign=lancamento-teste", { timeout: 20_000 });
    expect(s.trocas.at(-1)).toEqual({
      p_kind: "wa_campaign",
      p_id: CAMPANHA,
      p_utm: { campaign: "lancamento-teste" },
    });
  });

  await test.step("Voltar ao padrão do workspace manda p_utm nulo", async () => {
    await cartao.getByRole("button", { name: "Voltar ao padrão do workspace" }).click();
    await expect(cartao).toContainText("utm_campaign=lancamento-de-teste", { timeout: 20_000 });
    expect(s.trocas.at(-1)).toEqual({ p_kind: "wa_campaign", p_id: CAMPANHA, p_utm: null });
    await expect(cartao.getByLabel("utm_campaign")).toHaveValue("");
  });

  await test.step("390 px: o cartão cabe sem rolar na horizontal", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await cartao.scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "utm-5-cartao-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("viewer: só leitura, sem salvar", async () => {
    await viraViewer(page);
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(cartao).toContainText("utm_id=w-1a2b3c4d", { timeout: 30_000 });
    await expect(cartao.getByLabel("utm_source")).toHaveAttribute("readonly", "");
    await expect(cartao.getByRole("button", { name: "Salvar UTM" })).toHaveCount(0);
    await expect(cartao.getByText("Só admin e editor mudam a UTM da campanha.")).toBeVisible();
  });
  expect(bloqueados).toEqual([]);
});
