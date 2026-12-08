import { expect, test, type Locator, type Page, type Route } from "@playwright/test";
import { gruposComBusca } from "./grupos-busca";

// Prova da B19 (grupos automáticos; Manywolf docs/lovable-prompts/whatsapp-3.md, PASSOS 1 a 5), simulada por
// page.route: login real no Wolf Gestão; toda escrita sai bloqueada e as RPCs wa_rotation_list, wa_rotation_get,
// wa_rotation_save e wa_rotation_pause, os números, os grupos e o sino respondem pelo mock. Números e telefones são
// de mentira; a resposta do detalhe traz de propósito um convite, um jid e o telefone inteiro do apoio, para provar
// que nenhum aparece. Claro, escuro e 390 px.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const CONTA = "00000000-0000-4000-8000-0000000000a1";
const APOIO = "00000000-0000-4000-8000-0000000000a2";
const ROTACAO = "00000000-0000-4000-8000-0000000000e1";
const NOVA = "00000000-0000-4000-8000-0000000000e2";
// B39 (Manywolf docs/recados-front.md:904-938): o link é <base>/<caminho>, com a base da mw-link ({ acao: "base" }) e o
// caminho da public_link_paths('g', <id>). Base e loja fictícias.
const BASE = "https://wolflowv1.lovable.app";
const CAMINHO = "g/loja-teste/mw-teste-mentoria";
const LINK = `${BASE}/${CAMINHO}`;
const CONVITE = "https://chat.whatsapp.com/AbCdEfGhIjK123";
const JID = "120363025555555555@g.us";
const TELEFONE_APOIO = "+5511988887777";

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

// Só leitura chega ao Supabase; todo o resto é bloqueado e anotado (as simulações da página respondem antes).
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

const semTransicao = (page: Page) =>
  page.evaluate(() =>
    Promise.all(
      document
        .getAnimations()
        .filter((a) => a.effect?.getTiming().iterations !== Infinity)
        .map((a) => a.finished.catch(() => null)),
    ),
  );
async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string) {
  await page.screenshot({ path: foto(`${nome}-claro`), fullPage: true, mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await semTransicao(page);
  await page.screenshot({ path: foto(`${nome}-escuro`), fullPage: true, mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await semTransicao(page);
}
async function em390(page: Page, foto: (n: string) => string, nome: string) {
  await page.setViewportSize({ width: 390, height: 844 });
  await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
  await semTransicao(page);
  expect(
    await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    "sem rolagem lateral a 390 px",
  ).toBe(true);
  await claroEEscuro(page, foto, nome);
  await page.setViewportSize({ width: 1440, height: 900 });
}

const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});
const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;

const conta = (id: string, phone: string, nome: string) => ({
  id,
  workspace_id: WOLF_GESTAO,
  provider: "evolution",
  phone,
  profile_name: nome,
  status: "connected",
  status_reason: null,
  connected_at: "2026-10-20T12:00:00.000Z",
  private_send_risk_accepted_at: null,
  private_send_risk_accepted_by: null,
  private_send_risk_terms_version: null,
  created_at: "2026-10-20T12:00:00.000Z",
  updated_at: "2026-10-20T12:00:00.000Z",
});
const CONTAS = [
  conta(CONTA, "5511912345678", "Wolf VIP"),
  conta(APOIO, "5521987654321", "Wolf Apoio"),
];
const GRUPOS = ["Mentoria Wolf Turma 7", "Clientes VIP Black"].map((s, i) => ({
  id: `00000000-0000-4000-8000-00000000010${i}`,
  wa_account_id: CONTA,
  subject: s,
  size: 900 - i * 100,
  synced_at: "2026-11-10T12:00:00.000Z",
  created_at: "2026-10-20T12:00:00.000Z",
}));
const ITENS = [
  {
    id: ROTACAO,
    name_base: "MW teste Mentoria",
    status: "active",
    entry_code: "mwvip7k2",
    current_position: 3,
    grupos: 3,
    pessoas: 2140,
    created_at: "2026-11-05T12:00:00.000Z",
  },
  {
    id: NOVA,
    name_base: "MW teste Black",
    status: "paused_account",
    entry_code: "mwblk9x1",
    current_position: 1,
    grupos: 1,
    pessoas: 1,
    created_at: "2026-11-04T12:00:00.000Z",
  },
];
const ESTADOS = ["full", "full", "current", "ready", "creating", "unknown", "failed", "broken"];
const ROTULOS_ESTADO = [
  "Cheio",
  "Cheio",
  "Grupo da vez",
  "Pronto",
  "Criando",
  "Conferindo",
  "Falhou",
  "Com problema",
];
function detalhe(extra: Record<string, unknown> = {}) {
  return {
    id: ROTACAO,
    name_base: "MW teste Mentoria",
    description: "Aulas ao vivo da mentoria.",
    picture_asset_id: null,
    only_admins_send: true,
    only_admins_edit: true,
    member_limit: 1000,
    precreate_pct: 80,
    daily_max: 3,
    wa_account_id: CONTA,
    support_account_id: null,
    apoio_tipo: "telefone",
    apoio_final: "7777",
    status: "active",
    entry_code: "mwvip7k2",
    current_position: 3,
    criacao: "teste",
    criados_24h: 2,
    proxima_criacao_depois_de: new Date(Date.now() + 30 * 60_000).toISOString(),
    grupos: ESTADOS.map((estado, i) => ({
      posicao: i + 1,
      nome: `MW teste Mentoria${i ? ` ${i + 1}` : ""}`,
      estado,
      membros: estado === "creating" ? null : 1000 - i * 90,
      contado_em: "2026-11-11T18:30:00.000Z",
      convite_ok: estado !== "failed",
      pronto_em: "2026-11-05T12:00:00.000Z",
      // Campos que a tela nunca mostra (não vêm do banco; aqui só para provar que ficam de fora).
      invite_url: CONVITE,
      group_jid: JID,
    })),
    cliques_pessoa_7d: 1234,
    cliques_robo_7d: 56,
    support_phone: TELEFONE_APOIO,
    ...extra,
  };
}

async function simular(page: Page) {
  const s = {
    lista: [] as Record<string, unknown>[],
    listaAtraso: 0,
    listaErro: null as { status: number; json: Record<string, unknown> } | null,
    detalhe: detalhe() as Record<string, unknown>,
    detalheErro: null as { status: number; json: Record<string, unknown> } | null,
    salvos: [] as Record<string, unknown>[],
    salvar: null as ((route: Route) => Promise<void>) | null,
    pausas: [] as Record<string, unknown>[],
    pausar: null as ((route: Route) => Promise<void>) | null,
    // B39: os pedidos da base e dos caminhos, e as respostas trocáveis.
    bases: 0,
    base: { status: 200, json: { base: BASE } } as {
      status: number;
      json: Record<string, unknown>;
    },
    caminhos: [] as Record<string, unknown>[],
    caminho: null as { status: number; json: unknown } | null,
    caminhoAtraso: 0,
  };
  await page.route(/\/functions\/v1\/mw-link$/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    s.bases += 1;
    return route.fulfill(s.base);
  });
  await page.route(/\/rest\/v1\/rpc\/public_link_paths/, async (route) => {
    const c = corpo(route);
    s.caminhos.push(c);
    if (s.caminhoAtraso) await new Promise((r) => setTimeout(r, s.caminhoAtraso));
    if (s.caminho) return route.fulfill(s.caminho);
    return route.fulfill({
      json: [{ id: c["p_id"], nome: "mw-teste-mentoria", caminho: CAMINHO }],
    });
  });
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) => route.fulfill({ json: CONTAS }));
  await page.route(/\/rest\/v1\/wa_groups\?/, (route) => route.fulfill({ json: GRUPOS }));
  // B43: a escolha e a busca de grupos vêm da wa_groups_search (a mesma lista).
  await gruposComBusca(page, () => GRUPOS);
  await page.route(/\/rest\/v1\/rpc\/wa_rotation_list/, async (route) => {
    if (s.listaAtraso) await new Promise((r) => setTimeout(r, s.listaAtraso));
    if (s.listaErro) return route.fulfill(s.listaErro);
    return route.fulfill({ json: { items: s.lista } });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_rotation_get/, (route) =>
    s.detalheErro ? route.fulfill(s.detalheErro) : route.fulfill({ json: s.detalhe }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_rotation_save/, (route) => {
    s.salvos.push(corpo(route));
    if (s.salvar) return s.salvar(route);
    return route.fulfill({ json: { id: corpo(route)["p_id"] ?? NOVA, entry_code: "mwnovo01" } });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_rotation_pause/, (route) => {
    const c = corpo(route);
    s.pausas.push(c);
    if (s.pausar) return s.pausar(route);
    const status = c["p_paused"] === true ? "paused" : "active";
    s.detalhe = { ...s.detalhe, status };
    return route.fulfill({ json: { status } });
  });
  return s;
}

async function comoViewer(page: Page) {
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });
}

const naoMostraSegredos = async (page: Page) => {
  const texto = await page.locator("body").innerText();
  expect(texto).not.toContain("chat.whatsapp.com");
  expect(texto).not.toContain("@g.us");
  expect(texto).not.toContain("88887777");
  expect(await page.content()).not.toContain("chat.whatsapp.com");
};

test("lista: menu, carregando, vazio, erro, itens com Copiar link e 390 px; viewer sem Novo", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
  const s = await simular(page);
  const novo = page.getByRole("button", { name: "Novo grupo automático" });

  await test.step("menu: Grupos automáticos depois de Grupos", async () => {
    await page.goto("/groups/rotations");
    const menu = page.getByRole("navigation", { name: "Principal" });
    await expect(menu.getByRole("link", { name: "Grupos automáticos" })).toHaveAttribute(
      "aria-current",
      "page",
      { timeout: 30_000 },
    );
    const nomes = (await menu.getByRole("link").allTextContents()).map((t) => t.trim());
    expect(nomes[nomes.indexOf("Grupos") + 1]).toBe("Grupos automáticos");
  });

  await test.step("carregando: esqueleto", async () => {
    s.listaAtraso = 4_000;
    await page.goto("/groups/rotations");
    await expect(page.getByRole("status", { name: "Carregando grupos automáticos" })).toBeVisible({
      timeout: 30_000,
    });
    await claroEEscuro(page, foto, "rot-lista-0-carregando");
    s.listaAtraso = 0;
  });

  await test.step("vazio: o próximo passo e Novo grupo automático", async () => {
    await page.goto("/groups/rotations");
    await expect(page.getByText(/^Nenhum grupo automático\. Crie um link de entrada/)).toBeVisible({
      timeout: 30_000,
    });
    await expect(novo).toBeVisible();
    await claroEEscuro(page, foto, "rot-lista-1-vazio");
  });

  await test.step("erro: legível, com Tentar de novo", async () => {
    s.listaErro = erroPg(500, "XX000", "falhou");
    await page.goto("/groups/rotations");
    await expect(page.getByRole("alert")).toContainText(
      "Não foi possível carregar. Tente de novo em instantes.",
      { timeout: 30_000 },
    );
    await claroEEscuro(page, foto, "rot-lista-2-erro");
    s.listaErro = null;
    s.lista = ITENS;
    await page.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(page.getByRole("list", { name: "Grupos automáticos" })).toBeVisible();
  });

  await test.step("itens: status, grupos, pessoas, grupo da vez e Copiar link", async () => {
    const itens = page.getByRole("list", { name: "Grupos automáticos" }).getByRole("listitem");
    await expect(itens).toHaveCount(2);
    await expect(itens.nth(0)).toContainText("MW teste Mentoria");
    await expect(itens.nth(0)).toContainText("Ativo");
    await expect(itens.nth(0)).toContainText("3 grupos");
    await expect(itens.nth(0)).toContainText("2.140 pessoas");
    await expect(itens.nth(0)).toContainText("Grupo da vez: 3");
    await expect(itens.nth(1)).toContainText("Número desconectado");
    await expect(itens.nth(1)).toContainText("1 pessoa");
    // B39: na lista, a public_link_paths só é chamada no clique; o link copiado é <base>/<caminho>.
    expect(s.caminhos).toHaveLength(0);
    await page.getByRole("button", { name: "Copiar link de MW teste Mentoria" }).click();
    await expect(itens.nth(0).getByRole("status")).toHaveText("Link copiado.");
    expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(LINK);
    expect(s.caminhos).toEqual([{ p_kind: "g", p_id: ROTACAO }]);
    await naoMostraSegredos(page);
    await claroEEscuro(page, foto, "rot-lista-3-itens");
    await em390(page, foto, "rot-lista-4-390");
  });

  await test.step("a linha abre o detalhe", async () => {
    await page.getByRole("link", { name: /MW teste Mentoria/ }).click();
    await expect(page).toHaveURL(new RegExp(`/groups/rotations/${ROTACAO}$`));
  });

  await test.step("viewer: lista sem Novo grupo automático", async () => {
    await comoViewer(page);
    await page.goto("/groups/rotations");
    await expect(page.getByRole("list", { name: "Grupos automáticos" })).toBeVisible({
      timeout: 30_000,
    });
    await expect(novo).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});

test("formulário: validação no campo, apoio por telefone, todas as chaves no salvar e 22023 como veio", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  s.lista = ITENS;
  const salvar = page.getByRole("button", { name: "Salvar" });

  await test.step("abre o formulário com os padrões", async () => {
    await page.goto("/groups/rotations");
    await page.getByRole("button", { name: "Novo grupo automático" }).click();
    await expect(page.getByRole("heading", { name: "Novo grupo automático" })).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByLabel("Limite de pessoas por grupo")).toHaveValue("1000");
    await expect(page.getByLabel("Criar o próximo aos (%)")).toHaveValue("80");
    await expect(page.getByLabel("Grupos novos por dia")).toHaveValue("3");
    await expect(page.getByRole("checkbox", { name: "Só admins enviam" })).toBeChecked();
    await expect(page.getByRole("checkbox", { name: "Só admins editam" })).toBeChecked();
    await expect(page.getByText("Os próximos grupos saem como nome 2, nome 3...")).toBeVisible();
    await expect(
      page.getByText(
        "O próximo grupo é criado pelo número conectado, no máximo 3 por dia e com 60 min entre um e outro, para reduzir o risco de bloqueio.",
      ),
    ).toBeVisible();
    // O apoio por número conectado não oferece o número principal.
    const apoio = page.getByLabel("Número conectado de apoio");
    await expect(apoio.getByRole("option")).toHaveText(["Escolha o número", /21/]);
  });

  await test.step("validação no campo: nome, limites e apoio", async () => {
    await page.getByLabel("Limite de pessoas por grupo").fill("30");
    await page.getByLabel("Criar o próximo aos (%)").fill("99");
    await page.getByLabel("Grupos novos por dia").fill("9");
    await salvar.click();
    await expect(page.getByText("O nome tem de 1 a 90 caracteres.")).toBeVisible();
    await expect(page.getByText("O limite vai de 50 a 1.024 pessoas.")).toBeVisible();
    await expect(
      page.getByText("O próximo grupo é criado entre 50% e 95% do limite."),
    ).toBeVisible();
    await expect(page.getByText("Escolha de 1 a 5 grupos novos por dia.")).toBeVisible();
    await expect(
      page.getByText("Escolha um 2º número conectado para entrar nos grupos novos como admin."),
    ).toBeVisible();
    await expect(page.getByLabel("Nome", { exact: true })).toHaveAttribute("aria-invalid", "true");
    expect(s.salvos).toEqual([]);
    await claroEEscuro(page, foto, "rot-form-1-validacao");
  });

  await test.step("telefone de apoio: formato e igual ao número", async () => {
    await page.getByLabel("Nome", { exact: true }).fill("MW teste Mentoria");
    await page.getByLabel("Limite de pessoas por grupo").fill("1000");
    await page.getByLabel("Criar o próximo aos (%)").fill("80");
    await page.getByLabel("Grupos novos por dia").fill("3");
    await page.getByRole("radio", { name: "Telefone de alguém da equipe" }).check();
    await expect(
      page.getByText("A pessoa precisa ter WhatsApp e entra em cada grupo novo como admin."),
    ).toBeVisible();
    await page.getByLabel("Telefone de apoio").fill("1234");
    await salvar.click();
    await expect(
      page.getByText(
        "Digite o telefone de apoio com +55, DDD e número, por exemplo +55 11 91234-5678.",
      ),
    ).toBeVisible();
    await page.getByLabel("Telefone de apoio").fill("+55 (11) 91234-5678");
    await expect(
      page.getByText("O telefone de apoio precisa ser diferente do número do grupo automático."),
    ).toBeVisible();
    expect(s.salvos).toEqual([]);
  });

  await test.step("22023 do banco aparece como veio", async () => {
    await page.getByLabel("Telefone de apoio").fill("+55 11 98888-7777");
    s.salvar = (route) =>
      route.fulfill(erroPg(400, "22023", "Este grupo já faz parte de outro grupo automático."));
    await salvar.click();
    await expect(page.getByRole("alert")).toHaveText(
      "Este grupo já faz parte de outro grupo automático.",
    );
    await claroEEscuro(page, foto, "rot-form-2-erro-22023");
    await em390(page, foto, "rot-form-3-390");
  });

  await test.step("salvar manda todas as chaves e abre o detalhe", async () => {
    s.salvar = null;
    s.salvos.length = 0;
    s.detalhe = detalhe({ id: NOVA, criacao: "desligada", grupos: [] });
    await salvar.click();
    await expect(page).toHaveURL(new RegExp(`/groups/rotations/${NOVA}$`), { timeout: 30_000 });
    expect(s.salvos).toEqual([
      {
        p_workspace_id: WOLF_GESTAO,
        p_id: null,
        p_wa_account_id: CONTA,
        p_support_account_id: null,
        p_name_base: "MW teste Mentoria",
        p_description: null,
        p_picture_asset_id: null,
        p_only_admins_send: true,
        p_only_admins_edit: true,
        p_member_limit: 1000,
        p_precreate_pct: 80,
        p_daily_max: 3,
        p_first_group_id: null,
        p_support_phone: TELEFONE_APOIO,
      },
    ]);
    await expect(
      page.getByText(
        "Nenhum grupo ainda. Os grupos aparecem aqui quando o número criar o primeiro.",
      ),
    ).toBeVisible();
  });
  expect(bloqueados).toEqual([]);
});

test("detalhe: criação, apoio final, cliques, fila com estados, Pausar e Voltar, editar e 5 estados; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(300_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
  const s = await simular(page);
  s.lista = ITENS;
  const abrir = async () => {
    await page.goto(`/groups/rotations/${ROTACAO}`);
    await expect(page.getByRole("heading", { level: 1, name: "MW teste Mentoria" })).toBeVisible({
      timeout: 30_000,
    });
  };

  await test.step("sucesso: criação, apoio, cliques e a fila", async () => {
    await abrir();
    await expect(page.getByText("Criação: teste")).toBeVisible();
    await expect(page.getByText("Criados nas últimas 24 h: 2")).toBeVisible();
    await expect(page.getByText(/^Próxima criação depois de \d{2}:\d{2}$/)).toBeVisible();
    await expect(page.getByText("Número de apoio: telefone final 7777")).toBeVisible();
    await expect(page.getByText("Pessoas: 1.234")).toBeVisible();
    await expect(page.getByText("Robôs: 56")).toBeVisible();
    const fila = page
      .getByRole("list", { name: "Grupos do grupo automático" })
      .getByRole("listitem");
    await expect(fila).toHaveCount(ESTADOS.length);
    for (const [i, rotulo] of ROTULOS_ESTADO.entries()) {
      await expect(fila.nth(i)).toContainText(rotulo);
    }
    await expect(fila.nth(4)).toContainText("Sem contagem");
    await expect(fila.nth(6)).toContainText("Convite ok: não");
    await expect(fila.nth(0)).toContainText("Convite ok: sim");
    // B39: o link em texto ao lado do Copiar link, inteiro no title.
    const link = page
      .getByRole("region", { name: "Link de entrada" })
      .getByText(LINK, { exact: true });
    await expect(link).toBeVisible();
    await expect(link).toHaveAttribute("title", LINK);
    await page.getByRole("button", { name: "Copiar link de MW teste Mentoria" }).click();
    expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(LINK);
    await naoMostraSegredos(page);
    await claroEEscuro(page, foto, "rot-detalhe-1-sucesso");
    await em390(page, foto, "rot-detalhe-2-390");
  });

  await test.step("Pausar e Voltar: wa_rotation_pause e a releitura", async () => {
    await page.getByRole("button", { name: "Pausar" }).click();
    await expect(
      page.getByText("Pausado: o link continua no grupo da vez e nenhum grupo novo é criado."),
    ).toBeVisible();
    await expect(page.getByRole("button", { name: "Voltar" })).toBeVisible();
    await claroEEscuro(page, foto, "rot-detalhe-3-pausado");
    await page.getByRole("button", { name: "Voltar" }).click();
    await expect(
      page.getByText("Pausado: o link continua no grupo da vez e nenhum grupo novo é criado."),
    ).toHaveCount(0);
    expect(s.pausas).toEqual([
      { p_workspace_id: WOLF_GESTAO, p_id: ROTACAO, p_paused: true },
      { p_workspace_id: WOLF_GESTAO, p_id: ROTACAO, p_paused: false },
    ]);
  });

  await test.step("42501 ao pausar: a frase do banco", async () => {
    s.pausar = (route) =>
      route.fulfill(erroPg(403, "42501", "Só admin e editor configuram grupos automáticos."));
    await page.getByRole("button", { name: "Pausar" }).click();
    await expect(page.getByRole("alert")).toHaveText(
      "Só admin e editor configuram grupos automáticos.",
    );
    s.pausar = null;
  });

  await test.step("status do número desconectado e do cheio", async () => {
    s.detalhe = detalhe({ status: "paused_account" });
    await abrir();
    await expect(
      page.getByText("O número está desconectado: nenhum grupo novo é criado até reconectar."),
    ).toBeVisible();
    s.detalhe = detalhe({ status: "full" });
    await abrir();
    await expect(
      page.getByText(
        "Cheio: quem abre o link vê que o grupo está cheio até o próximo ficar pronto.",
      ),
    ).toBeVisible();
  });

  await test.step("sem apoio: o aviso da B19b com Editar", async () => {
    s.detalhe = detalhe({ apoio_tipo: null, apoio_final: null, support_phone: null });
    await abrir();
    await expect(
      page.getByText(
        "Um grupo automático não cria grupos novos: falta um 2º número conectado (número de apoio). Escolha um número de apoio conectado.",
      ),
    ).toBeVisible();
    await expect(page.getByRole("button", { name: "Editar" })).toHaveCount(2);
    s.detalhe = detalhe({ apoio_tipo: "conta", apoio_final: "4321", support_account_id: APOIO });
    await abrir();
    await expect(page.getByText("Número de apoio: número conectado final 4321")).toBeVisible();
  });

  await test.step("editar: número só leitura, telefone vazio mantém o salvo", async () => {
    s.detalhe = detalhe();
    await abrir();
    await page.getByRole("button", { name: "Editar" }).click();
    await expect(page.getByRole("heading", { name: "Editar grupo automático" })).toBeVisible();
    await expect(page.getByLabel("Número", { exact: true })).toHaveAttribute("readonly", "");
    await expect(page.getByLabel("Nome", { exact: true })).toHaveValue("MW teste Mentoria");
    await expect(page.getByLabel("Telefone de apoio")).toHaveValue("");
    await expect(page.getByText(/^Deixe vazio para manter o telefone final 7777\./)).toBeVisible();
    await expect(page.getByLabel("1º grupo (opcional)")).toHaveCount(0);
    await claroEEscuro(page, foto, "rot-detalhe-4-editar");
    s.salvos.length = 0;
    await page.getByRole("button", { name: "Salvar" }).click();
    await expect(page.getByRole("heading", { name: "Editar grupo automático" })).toHaveCount(0);
    expect(s.salvos).toHaveLength(1);
    expect(s.salvos[0]).toMatchObject({
      p_id: ROTACAO,
      p_wa_account_id: CONTA,
      p_support_account_id: null,
      p_support_phone: null,
      p_first_group_id: null,
      p_description: "Aulas ao vivo da mentoria.",
    });
  });

  await test.step("carregando, P0002 e erro", async () => {
    s.detalheErro = erroPg(404, "P0002", "Grupo automático não encontrado.");
    await page.goto(`/groups/rotations/${ROTACAO}`);
    await expect(page.getByRole("alert")).toHaveText("Não encontrado.", { timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Tentar de novo" })).toHaveCount(0);
    await claroEEscuro(page, foto, "rot-detalhe-5-p0002");
    s.detalheErro = erroPg(500, "XX000", "falhou");
    await page.goto(`/groups/rotations/${ROTACAO}`);
    await expect(page.getByRole("alert")).toContainText(
      "Não foi possível carregar. Tente de novo em instantes.",
      { timeout: 30_000 },
    );
    await expect(page.getByRole("button", { name: "Tentar de novo" })).toBeVisible();
    s.detalheErro = null;
  });

  await test.step("viewer: só leitura, sem Editar nem Pausar", async () => {
    await comoViewer(page);
    s.detalhe = detalhe();
    await abrir();
    await expect(page.getByRole("button", { name: "Editar" })).toHaveCount(0);
    await expect(page.getByRole("button", { name: /^(Pausar|Voltar)$/ })).toHaveCount(0);
    await expect(
      page.getByRole("button", { name: "Copiar link de MW teste Mentoria" }),
    ).toBeVisible();
    await claroEEscuro(page, foto, "rot-detalhe-6-viewer");
  });
  expect(bloqueados).toEqual([]);
});

test("sino: avisos do grupo automático levam aos grupos automáticos", async ({ page }) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  s.lista = ITENS;
  const TEXTO =
    "Um grupo automático não cria grupos novos: falta um 2º número conectado (número de apoio). Escolha um número de apoio conectado.";
  let notificacoes: Record<string, unknown>[] = [
    {
      id: "00000000-0000-4000-8000-00000000b001",
      kind: "wa_rotation_support",
      body: TEXTO,
      created_at: "2026-11-11T14:20:00Z",
    },
  ];
  await page.route(/\/rest\/v1\/notifications\?/, (route) => route.fulfill({ json: notificacoes }));
  await page.route(/\/rest\/v1\/rpc\/mark_notifications_read/, (route) => {
    const c = route.request().postDataJSON() as { p_ids: string[] };
    notificacoes = notificacoes.filter((n) => !c.p_ids.includes(String(n["id"])));
    return route.fulfill({ json: c.p_ids.length });
  });
  await page.goto("/groups");
  const sino = page.getByRole("button", { name: /^Notificações/ });
  await expect(sino).toHaveAccessibleName("Notificações, 1 não lidas", { timeout: 30_000 });
  await sino.click();
  await page
    .getByRole("list", { name: "Notificações não lidas" })
    .getByRole("button", { name: TEXTO })
    .click();
  await expect(page).toHaveURL(/\/groups\/rotations$/);
  await expect(page.getByRole("list", { name: "Grupos automáticos" })).toBeVisible();
  expect(bloqueados).toEqual([]);
});

// Busca de grupos (Front: busca de grupos): wa_rotation_list vem inteira, o filtro é no navegador.
test("lista: Buscar grupo com maiúscula e acento, vazio com Limpar e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(150_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  s.lista = [
    ...ITENS,
    { ...ITENS[0], id: "00000000-0000-4000-8000-0000000000e3", name_base: "Lançamento Imersão" },
    { ...ITENS[1], id: "00000000-0000-4000-8000-0000000000e4", name_base: "Pré-lançamento VIP" },
  ];
  let leituras = 0;
  page.on("request", (r) => {
    if (/\/rest\/v1\/rpc\/wa_rotation_list/.test(r.url())) leituras += 1;
  });

  await page.goto("/groups/rotations");
  const itens = page.getByRole("list", { name: "Grupos automáticos" }).getByRole("listitem");
  const campo = page.getByRole("searchbox", { name: "Buscar grupo" });
  const vazio = page.getByText("Nenhum grupo com esse nome.", { exact: true });
  await expect(itens).toHaveCount(4, { timeout: 30_000 });
  const lidas = leituras;

  await test.step("maiúscula e acento; sem acento também acha (filtro no navegador)", async () => {
    await campo.fill("LANÇAMENTO");
    await expect(itens).toHaveCount(2);
    await expect(itens.nth(0)).toContainText("Lançamento Imersão");
    await expect(itens.nth(1)).toContainText("Pré-lançamento VIP");
    await campo.fill("pre-lancamento");
    await expect(itens).toHaveCount(1);
    await expect(itens.nth(0)).toContainText("Pré-lançamento VIP");
    expect(leituras, "a busca não relê a lista").toBe(lidas);
    await claroEEscuro(page, foto, "rot-busca-1-resultado");
  });

  await test.step("vazio com Limpar busca devolve a lista e o foco", async () => {
    await campo.fill("nada parecido");
    await expect(vazio).toBeVisible();
    await expect(page.getByRole("list", { name: "Grupos automáticos" })).toHaveCount(0);
    await claroEEscuro(page, foto, "rot-busca-2-vazio");
    await page.getByRole("button", { name: "Limpar busca" }).click();
    await expect(campo).toHaveValue("");
    await expect(campo).toBeFocused();
    await expect(itens).toHaveCount(4);
  });

  await test.step("390 px sem rolagem lateral, com resultado e com o vazio", async () => {
    await campo.fill("mentoria");
    await expect(itens).toHaveCount(1);
    await em390(page, foto, "rot-busca-3-390");
    await campo.fill("nada parecido");
    await expect(vazio).toBeVisible();
    await em390(page, foto, "rot-busca-4-390-vazio");
  });

  expect(bloqueados).toEqual([]);
});

// B39 (Manywolf docs/recados-front.md:904-938, 954-955): o link de entrada pela public_link_paths e a base da mw-link.
// Detalhe: "Gerando o link…", o erro do servidor como veio (com Tentar de novo) e a base sem resposta (texto padrão).
// Lista: o erro ao lado do Copiar link, sem copiar nada. 390 px sem rolagem lateral.
test("B39 link de entrada: Gerando o link…, erros como vieram, base sem resposta e erro na lista; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  s.lista = ITENS;
  const regiao = page.getByRole("region", { name: "Link de entrada" });
  const abrirDetalhe = async () => {
    await page.goto(`/groups/rotations/${ROTACAO}`);
    await expect(page.getByRole("heading", { level: 1, name: "MW teste Mentoria" })).toBeVisible({
      timeout: 30_000,
    });
  };
  const erro = (status: number, code: string, message: string) => ({
    status,
    json: { code, message, details: null, hint: null },
  });

  await test.step("detalhe: Gerando o link… e depois o link", async () => {
    s.caminhoAtraso = 800;
    await abrirDetalhe();
    await expect(regiao.getByRole("status")).toHaveText("Gerando o link…");
    await expect(regiao.getByText(LINK, { exact: true })).toBeVisible();
    s.caminhoAtraso = 0;
  });

  await test.step("detalhe: P0002 com o texto do banco e Tentar de novo", async () => {
    s.caminho = erro(404, "P0002", "Grupo automático não encontrado.");
    await abrirDetalhe();
    await expect(regiao.getByRole("alert")).toHaveText("Grupo automático não encontrado.");
    s.caminho = null;
    await regiao.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(regiao.getByText(LINK, { exact: true })).toBeVisible();
  });

  await test.step("detalhe: a base sem resposta mostra o texto padrão", async () => {
    s.base = { status: 503, json: {} };
    await abrirDetalhe();
    await expect(regiao.getByRole("alert")).toHaveText(
      "Não foi possível concluir agora. Tente de novo em instantes.",
    );
    s.base = { status: 200, json: { base: BASE } };
  });

  await test.step("lista: erro como veio ao lado do Copiar link, sem copiar", async () => {
    await page.evaluate(() => navigator.clipboard.writeText("nada"));
    s.caminho = erro(400, "22023", "Tipo de link inválido.");
    await page.goto("/groups/rotations");
    const item = page
      .getByRole("list", { name: "Grupos automáticos" })
      .getByRole("listitem")
      .first();
    await item.getByRole("button", { name: "Copiar link de MW teste Mentoria" }).click();
    await expect(item.getByRole("alert")).toHaveText("Tipo de link inválido.");
    expect(await page.evaluate(() => navigator.clipboard.readText())).toBe("nada");
    s.caminho = null;
  });

  await test.step("390 px: o link cortado com reticências, sem rolagem lateral", async () => {
    await abrirDetalhe();
    const link = regiao.getByText(LINK, { exact: true });
    await expect(link).toBeVisible();
    await em390(page, foto, "rot-b39-link-390");
    await page.setViewportSize({ width: 390, height: 844 });
    // Cortado com reticências: o texto é maior que a caixa.
    expect(await link.evaluate((el) => el.scrollWidth > el.clientWidth)).toBe(true);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(bloqueados).toEqual([]);
});
