import { expect, test, type Page } from "@playwright/test";

import {
  capturaDeFalhaSemDado,
  claroEEscuro,
  corpo,
  entrarComo,
  erroPg,
  soLeitura,
} from "./v1-apoio";

// B38 item 2 (Manywolf docs/recados-front.md:865-890): o seletor de empresa no topo do menu. Tudo simulado: o login é
// real com o e-mail da sessão trocado por um fictício; as participações, as empresas, a workspaces_list, a
// workspace_enter, a workspace_create, a workspace_restore e as tags de cada empresa respondem pelo mock. Nomes de
// empresa fictícios.
capturaDeFalhaSemDado();

const ID = (n: number) => `00000000-0000-4000-8000-0000000b38${String(n).padStart(2, "0")}`;
type Empresa = { id: string; name: string; label: string; archived_at: string | null };

function banco() {
  return {
    equipe: true,
    // As empresas ativas e arquivadas, e onde a pessoa é membro (com o papel).
    ativas: [] as Empresa[],
    arquivadas: [] as Empresa[],
    membro: new Map<string, string>(),
    entradas: [] as Record<string, unknown>[],
    criadas: [] as Record<string, unknown>[],
    restauradas: [] as Record<string, unknown>[],
    entrar: null as null | { status: number; json: unknown },
    criar: null as null | { status: number; json: unknown },
    restaurar: null as null | { status: number; json: unknown },
    atrasoRestaurar: 0,
    // B40: as exclusões pedidas (workspace_deletions_list) e os pedidos de apagar (workspace_delete_request).
    exclusoes: [] as Record<string, unknown>[],
    leiturasExclusoes: 0,
    apagadas: [] as Record<string, unknown>[],
    apagar: null as null | { status: number; json: unknown },
    atrasoApagar: 0,
  };
}

async function simular(page: Page, b: ReturnType<typeof banco>) {
  const todas = () => [...b.ativas, ...b.arquivadas];
  await page.route(/\/rest\/v1\/rpc\/is_wolf_staff/, (route) => route.fulfill({ json: b.equipe }));
  await page.route(/\/rest\/v1\/rpc\/workspaces_list/, (route) => {
    const arquivadas = new URL(route.request().url()).searchParams.get("p_archived") === "true";
    const lista = (arquivadas ? b.arquivadas : b.ativas).filter(
      (e) => b.equipe || b.membro.has(e.id),
    );
    return route.fulfill({
      json: [...lista].sort((x, y) => x.name.localeCompare(y.name, "pt-BR")),
    });
  });
  await page.route(/\/rest\/v1\/memberships\?/, (route) =>
    route.fulfill({
      json: [...b.membro].map(([workspace_id, role]) => ({ workspace_id, role })),
    }),
  );
  await page.route(/\/rest\/v1\/workspaces\?/, (route) => {
    const ids = new URL(route.request().url()).searchParams.get("id")?.match(/in\.\((.*)\)/)?.[1];
    const pedidos = new Set((ids ?? "").split(","));
    return route.fulfill({
      json: b.ativas
        .filter((e) => pedidos.has(e.id))
        .map(({ id, name }) => ({ id, name, timezone: "America/Sao_Paulo" })),
    });
  });
  await page.route(/\/rest\/v1\/rpc\/workspace_enter/, (route) => {
    const c = corpo(route);
    b.entradas.push(c);
    if (b.entrar) return route.fulfill(b.entrar);
    b.membro.set(String(c["p_id"]), "admin");
    const e = b.ativas.find((x) => x.id === c["p_id"]);
    return route.fulfill({ json: { id: e?.id, name: e?.name, role: "admin" } });
  });
  await page.route(/\/rest\/v1\/rpc\/workspace_create/, (route) => {
    const c = corpo(route);
    b.criadas.push(c);
    if (b.criar) return route.fulfill(b.criar);
    const id = ID(90 + b.criadas.length);
    b.ativas.push({ id, name: String(c["p_name"]), label: "DONO", archived_at: null });
    b.membro.set(id, "admin");
    return route.fulfill({ json: { id, name: c["p_name"], timezone: c["p_timezone"] } });
  });
  await page.route(/\/rest\/v1\/rpc\/workspace_restore/, async (route) => {
    const c = corpo(route);
    b.restauradas.push(c);
    if (b.atrasoRestaurar) await new Promise((r) => setTimeout(r, b.atrasoRestaurar));
    if (b.restaurar) return route.fulfill(b.restaurar);
    const e = b.arquivadas.find((x) => x.id === c["p_id"])!;
    b.arquivadas = b.arquivadas.filter((x) => x.id !== e.id);
    b.ativas.push({ ...e, archived_at: null });
    return route.fulfill({ json: { id: e.id, name: e.name } });
  });
  await page.route(/\/rest\/v1\/rpc\/workspace_deletions_list/, (route) => {
    b.leiturasExclusoes += 1;
    return route.fulfill({ json: b.exclusoes });
  });
  // Pedido aceito: a empresa sai das arquivadas e entra nas exclusões como "apagando" (como o banco faz).
  await page.route(/\/rest\/v1\/rpc\/workspace_delete_request/, async (route) => {
    const c = corpo(route);
    b.apagadas.push(c);
    if (b.atrasoApagar) await new Promise((r) => setTimeout(r, b.atrasoApagar));
    if (b.apagar) return route.fulfill(b.apagar);
    const e = b.arquivadas.find((x) => x.id === c["p_id"])!;
    b.arquivadas = b.arquivadas.filter((x) => x.id !== e.id);
    b.exclusoes = [
      {
        id: ID(70 + b.apagadas.length),
        workspace_id: e.id,
        name: e.name,
        status: "apagando",
        failed_step: null,
        requested_at: new Date().toISOString(),
      },
      ...b.exclusoes,
    ];
    return route.fulfill({
      json: {
        id: ID(70 + b.apagadas.length),
        workspace_id: e.id,
        name: e.name,
        status: "apagando",
        requested_at: new Date().toISOString(),
      },
    });
  });
  // As tags de cada empresa: prova que nada da anterior aparece depois da troca.
  await page.route(/\/rest\/v1\/tags\?/, (route) => {
    const ws = new URL(route.request().url()).searchParams.get("workspace_id")?.replace("eq.", "");
    const nome = todas().find((e) => e.id === ws)?.name ?? "outra";
    return route.fulfill({
      json: [{ id: ID(80), name: `Tag de ${nome}`, created_at: "2026-11-19T12:00:00Z" }],
    });
  });
}

const seletor = (page: Page, nome: RegExp) =>
  page.locator("aside").getByRole("button", { name: nome }).first();
const painel = (page: Page) => page.getByRole("dialog", { name: "Escolher empresa" });
const busca = (page: Page) => page.getByRole("combobox", { name: "Buscar empresa" });
const opcoes = (page: Page) => page.getByRole("listbox", { name: "Empresas" }).getByRole("option");

test("equipe: busca sem caixa e acento, rótulos, teclado, entrar antes de abrir, cache limpo, última escolhida e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  const b = banco();
  b.ativas = [
    { id: ID(1), name: "Academia Força Total", label: "DONO", archived_at: null },
    { id: ID(2), name: "Café da Esquina", label: "EQUIPE WOLF", archived_at: null },
    { id: ID(3), name: "Ótica Visão Clara", label: "EQUIPE WOLF", archived_at: null },
  ];
  b.membro.set(ID(1), "admin");
  await simular(page, b);
  await entrarComo(page, "equipe@wolfgestao.com");
  await page.evaluate(() => localStorage.removeItem("wolflow:workspace-ativo"));

  await test.step("abre na primeira da lista; o painel com a busca, a lista e as ações da equipe", async () => {
    await page.goto("/settings/tags");
    await expect(seletor(page, /Academia Força Total\s*DONO/)).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("Tag de Academia Força Total")).toBeVisible({ timeout: 30_000 });
    await seletor(page, /Academia Força Total/).click();
    await expect(painel(page)).toBeVisible();
    await expect(busca(page)).toBeFocused();
    await expect(opcoes(page)).toHaveText([
      /Academia Força Total\s*DONO/,
      /Café da Esquina\s*EQUIPE WOLF/,
      /Ótica Visão Clara\s*EQUIPE WOLF/,
    ]);
    await expect(opcoes(page).first()).toHaveAttribute("aria-current", "true");
    await expect(painel(page).getByRole("button", { name: "Criar nova empresa" })).toBeVisible();
    await expect(painel(page).getByRole("button", { name: "Empresas arquivadas" })).toBeVisible();
    await claroEEscuro(page, foto, "seletor-1-painel");
  });

  await test.step("busca sem caixa e sem acento; vazio", async () => {
    await busca(page).fill("otica");
    await expect(opcoes(page)).toHaveText([/Ótica Visão Clara/]);
    await busca(page).fill("CAFÉ");
    await expect(opcoes(page)).toHaveText([/Café da Esquina/]);
    await busca(page).fill("forca");
    await expect(opcoes(page)).toHaveText([/Academia Força Total/]);
    await busca(page).fill("padaria");
    await expect(painel(page).getByText("Nenhuma empresa com esse nome.")).toBeVisible();
    await busca(page).fill("");
  });

  await test.step("erro da workspace_enter como veio, no painel", async () => {
    b.entrar = erroPg(404, "P0002", "Esta empresa está arquivada.");
    await opcoes(page).filter({ hasText: "Ótica Visão Clara" }).click();
    await expect(painel(page).getByRole("alert")).toHaveText("Esta empresa está arquivada.");
    await expect(seletor(page, /Academia Força Total/)).toBeVisible();
    b.entrar = null;
  });

  await test.step("teclado: setas e Enter entram antes de abrir; o cache da anterior some", async () => {
    await busca(page).focus();
    // O mouse ficou sobre a Ótica (o destaque segue o mouse): Home volta ao começo.
    await page.keyboard.press("Home");
    await expect(opcoes(page).nth(0)).toHaveAttribute("aria-selected", "true");
    await page.keyboard.press("ArrowDown");
    await expect(opcoes(page).nth(1)).toHaveAttribute("aria-selected", "true");
    await page.keyboard.press("ArrowUp");
    await page.keyboard.press("ArrowUp");
    await expect(opcoes(page).nth(2)).toHaveAttribute("aria-selected", "true");
    await page.keyboard.press("ArrowDown");
    await page.keyboard.press("ArrowDown");
    await expect(opcoes(page).nth(1)).toHaveAttribute("aria-selected", "true");
    const antes = b.entradas.length;
    await page.keyboard.press("Enter");
    await expect(seletor(page, /Café da Esquina\s*EQUIPE WOLF/)).toBeVisible({ timeout: 30_000 });
    expect(b.entradas.slice(antes)).toEqual([{ p_id: ID(2) }]);
    await expect(painel(page)).toHaveCount(0);
    await expect(page.getByText("Tag de Café da Esquina")).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("Tag de Academia Força Total")).toHaveCount(0);
    expect(await page.evaluate(() => localStorage.getItem("wolflow:workspace-ativo"))).toBe(ID(2));
  });

  await test.step("Esc fecha; voltar para a de que já é membro não chama workspace_enter", async () => {
    await seletor(page, /Café da Esquina/).click();
    await expect(painel(page)).toBeVisible();
    await page.keyboard.press("Escape");
    await expect(painel(page)).toHaveCount(0);
    await seletor(page, /Café da Esquina/).click();
    const antes = b.entradas.length;
    await opcoes(page).filter({ hasText: "Academia Força Total" }).click();
    await expect(seletor(page, /Academia Força Total/)).toBeVisible({ timeout: 30_000 });
    // Café já virou membro (entrou antes); a Academia sempre foi: nenhuma entrada nova.
    expect(b.entradas.length).toBe(antes);
  });

  await test.step("abre na última escolhida; arquivada ou sumida, na primeira da lista", async () => {
    await page.evaluate((id) => localStorage.setItem("wolflow:workspace-ativo", id), ID(2));
    await page.reload();
    await expect(seletor(page, /Café da Esquina/)).toBeVisible({ timeout: 30_000 });
    // O Café foi arquivado em outra aba: some da lista de ativas.
    const cafe = b.ativas.find((e) => e.id === ID(2))!;
    b.ativas = b.ativas.filter((e) => e.id !== ID(2));
    b.arquivadas.push({ ...cafe, archived_at: "2026-11-19T12:00:00Z" });
    await page.reload();
    await expect(seletor(page, /Academia Força Total/)).toBeVisible({ timeout: 30_000 });
  });

  await test.step("390 px: o seletor na gaveta, sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    await page.getByRole("button", { name: "Abrir menu" }).click();
    await page
      .getByRole("dialog", { name: "Menu" })
      .getByRole("button", { name: /Academia Força Total/ })
      .click();
    await expect(painel(page)).toBeVisible();
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    const caixa = await painel(page).boundingBox();
    expect(caixa!.x + caixa!.width).toBeLessThanOrEqual(390);
    await claroEEscuro(page, foto, "seletor-2-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(bloqueados).toEqual([]);
});

test("equipe: criar nova empresa (nome e fuso) e restaurar arquivada com confirmação; erros como vieram", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  const b = banco();
  b.ativas = [{ id: ID(1), name: "Academia Força Total", label: "DONO", archived_at: null }];
  b.arquivadas = [
    { id: ID(5), name: "Padaria Antiga", label: "DONO", archived_at: "2026-11-10T12:00:00Z" },
  ];
  b.membro.set(ID(1), "admin");
  await simular(page, b);
  await entrarComo(page, "equipe@wolfgestao.com");
  await page.evaluate((id) => localStorage.setItem("wolflow:workspace-ativo", id), ID(1));
  await page.goto("/settings/tags");
  await expect(seletor(page, /Academia Força Total/)).toBeVisible({ timeout: 30_000 });

  const criar = page.getByRole("dialog", { name: "Criar nova empresa" });
  await test.step("Criar nova empresa: fuso padrão, recusa do banco e criada abre", async () => {
    await seletor(page, /Academia Força Total/).click();
    await painel(page).getByRole("button", { name: "Criar nova empresa" }).click();
    await expect(criar).toBeVisible();
    await expect(criar.getByLabel("Fuso horário")).toHaveValue("America/Sao_Paulo");
    await criar.getByRole("button", { name: "Criar empresa" }).click();
    await expect(criar.getByRole("alert")).toHaveText(
      "O nome da empresa deve ter de 1 a 80 caracteres.",
    );
    expect(b.criadas).toHaveLength(0);
    await criar.getByLabel("Nome da empresa").fill("Barbearia Navalha");
    b.criar = erroPg(409, "23505", "Já existe uma empresa ativa com esse nome.");
    await criar.getByRole("button", { name: "Criar empresa" }).click();
    await expect(criar.getByRole("alert")).toHaveText("Já existe uma empresa ativa com esse nome.");
    await claroEEscuro(page, foto, "seletor-3-criar-erro");
    b.criar = null;
    await criar.getByLabel("Fuso horário").selectOption("America/Manaus");
    await criar.getByRole("button", { name: "Criar empresa" }).click();
    await expect(criar).toHaveCount(0, { timeout: 30_000 });
    expect(b.criadas.at(-1)).toEqual({ p_name: "Barbearia Navalha", p_timezone: "America/Manaus" });
    await expect(seletor(page, /Barbearia Navalha\s*DONO/)).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("Tag de Barbearia Navalha")).toBeVisible({ timeout: 30_000 });
  });

  const arquivadas = page.getByRole("dialog", { name: "Empresas arquivadas" });
  const confirmar = page.getByRole("alertdialog", { name: "Restaurar Padaria Antiga?" });
  await test.step("Empresas arquivadas: Restaurar com confirmação, Cancelar não chama, recusa e clique duplo", async () => {
    await seletor(page, /Barbearia Navalha/).click();
    await painel(page).getByRole("button", { name: "Empresas arquivadas" }).click();
    await expect(arquivadas.getByRole("listitem")).toHaveText([
      /Padaria Antiga\s*Arquivada em 10\/11\/2026\s*Restaurar/,
    ]);
    await claroEEscuro(page, foto, "seletor-4-arquivadas");
    await arquivadas.getByRole("button", { name: "Restaurar Padaria Antiga" }).click();
    await expect(confirmar).toBeVisible();
    await confirmar.getByRole("button", { name: "Cancelar" }).click();
    expect(b.restauradas).toHaveLength(0);
    await arquivadas.getByRole("button", { name: "Restaurar Padaria Antiga" }).click();
    b.restaurar = erroPg(
      409,
      "23505",
      "Já existe uma empresa ativa com esse nome. Renomeie esta antes de restaurar.",
    );
    await confirmar.getByRole("button", { name: "Restaurar" }).click();
    await expect(confirmar.getByRole("alert")).toHaveText(
      "Já existe uma empresa ativa com esse nome. Renomeie esta antes de restaurar.",
    );
    await claroEEscuro(page, foto, "seletor-5-restaurar-erro");
    b.restaurar = null;
    b.atrasoRestaurar = 600;
    const antes = b.restauradas.length;
    await confirmar.getByRole("button", { name: "Restaurar" }).evaluate((el) => {
      (el as HTMLButtonElement).click();
      (el as HTMLButtonElement).click();
    });
    await expect(
      arquivadas.getByText("Empresa restaurada. Tudo voltou pausado: retome o que precisar."),
    ).toBeVisible({ timeout: 30_000 });
    expect(b.restauradas.slice(antes)).toEqual([{ p_id: ID(5) }]);
    await expect(arquivadas.getByText("Nenhuma empresa arquivada.")).toBeVisible();
    await page.keyboard.press("Escape");
    await seletor(page, /Barbearia Navalha/).click();
    await expect(opcoes(page).filter({ hasText: "Padaria Antiga" })).toHaveCount(1);
  });
  expect(bloqueados).toEqual([]);
});

test("membro comum: só as dele com o papel, sem Criar nem Arquivadas, troca direta sem workspace_enter", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  const b = banco();
  b.equipe = false;
  b.ativas = [
    { id: ID(1), name: "Academia Força Total", label: "admin", archived_at: null },
    { id: ID(2), name: "Café da Esquina", label: "viewer", archived_at: null },
    { id: ID(3), name: "Ótica Visão Clara", label: "EQUIPE WOLF", archived_at: null },
  ];
  b.membro.set(ID(1), "admin");
  b.membro.set(ID(2), "viewer");
  await simular(page, b);
  await entrarComo(page, "pessoa@exemplo.com.br");
  await page.evaluate((id) => localStorage.setItem("wolflow:workspace-ativo", id), ID(1));
  await page.goto("/settings/tags");
  await seletor(page, /Academia Força Total\s*Admin/).click({ timeout: 30_000 });
  await expect(opcoes(page)).toHaveText([
    /Academia Força Total\s*Admin/,
    /Café da Esquina\s*Leitor/,
  ]);
  await expect(painel(page).getByRole("button", { name: "Criar nova empresa" })).toHaveCount(0);
  await expect(painel(page).getByRole("button", { name: "Empresas arquivadas" })).toHaveCount(0);
  await claroEEscuro(page, foto, "seletor-6-membro");
  await opcoes(page).filter({ hasText: "Café da Esquina" }).click();
  await expect(seletor(page, /Café da Esquina\s*Leitor/)).toBeVisible({ timeout: 30_000 });
  await expect(page.getByText("Tag de Café da Esquina")).toBeVisible({ timeout: 30_000 });
  expect(b.entradas).toHaveLength(0);
  expect(bloqueados).toEqual([]);
});

// B38 item 5: nem equipe nem membro de nada vê a frase com Sair, sem o menu; a equipe sem empresa ativa vê como criar
// ou restaurar.
test("sem acesso: nem equipe nem membro vê a frase e Sair, sem menu; equipe sem empresa cria ou restaura; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  const b = banco();
  b.equipe = false;
  await simular(page, b);
  await entrarComo(page, "pessoa@exemplo.com.br");
  const frase = page.getByText(
    "Você ainda não tem acesso a nenhuma empresa. Fale com a equipe Wolf.",
  );
  await expect(frase).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("navigation", { name: "Principal" })).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Criar nova empresa" })).toHaveCount(0);
  await claroEEscuro(page, foto, "sem-acesso-1");
  await page.setViewportSize({ width: 390, height: 844 });
  await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(
    true,
  );
  await claroEEscuro(page, foto, "sem-acesso-2-390");
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.getByRole("button", { name: "Sair" }).click();
  await expect(page).toHaveURL(/\/login$/, { timeout: 30_000 });

  // A equipe sem nenhuma empresa ativa: a frase e os dois botões.
  b.equipe = true;
  await entrarComo(page, "equipe@wolfgestao.com");
  await expect(
    page.getByText("Nenhuma empresa ativa. Crie a primeira ou restaure uma arquivada."),
  ).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("button", { name: "Criar nova empresa" })).toBeVisible();
  await expect(page.getByRole("button", { name: "Empresas arquivadas" })).toBeVisible();
  await expect(frase).toHaveCount(0);
  await claroEEscuro(page, foto, "sem-acesso-3-equipe");
  expect(bloqueados).toEqual([]);
});

// B40 e B42c (Manywolf docs/recados-front.md:965-997 e :1112-1129): "Apagar de vez" nas arquivadas, só a equipe (o membro
// comum nem abre "Empresas arquivadas"; teste "membro comum"). Simulado; nomes fictícios.
const erroComDica = (message: string, hint: string) => ({
  status: 400,
  json: { code: "22023", message, details: null, hint },
});
const ha = (ms: number) => new Date(Date.now() - ms).toISOString();
const HORA = 60 * 60 * 1000;

test("equipe: Apagar de vez com o nome digitado, desligado antes de 24 h, recusas pelo hint, Apagando e Falhou, concluída some; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  const b = banco();
  b.ativas = [{ id: ID(1), name: "Academia Força Total", label: "DONO", archived_at: null }];
  b.arquivadas = [
    { id: ID(5), name: "Padaria Antiga", label: "DONO", archived_at: ha(10 * 24 * HORA) },
    { id: ID(6), name: "Ótica do Centro", label: "EQUIPE WOLF", archived_at: ha(2 * 24 * HORA) },
    { id: ID(7), name: "Sorveteria Nova", label: "DONO", archived_at: ha(3 * HORA) },
  ];
  b.exclusoes = [
    {
      id: ID(60),
      workspace_id: ID(8),
      name: "Bar do Zé",
      status: "apagando",
      failed_step: null,
      requested_at: ha(HORA),
    },
    {
      id: ID(61),
      workspace_id: ID(9),
      name: "Loja Velha",
      status: "falhou",
      failed_step: "whatsapp",
      requested_at: ha(5 * HORA),
    },
  ];
  b.membro.set(ID(1), "admin");
  await simular(page, b);
  await page.clock.install();
  await entrarComo(page, "equipe@wolfgestao.com");
  await page.evaluate((id) => localStorage.setItem("wolflow:workspace-ativo", id), ID(1));
  await page.goto("/settings/tags");
  await expect(seletor(page, /Academia Força Total/)).toBeVisible({ timeout: 30_000 });
  const arquivadas = page.getByRole("dialog", { name: "Empresas arquivadas" });
  const linha = (nome: string) =>
    arquivadas.getByRole("list", { name: "Empresas arquivadas" }).getByRole("listitem").filter({
      hasText: nome,
    });
  const apagarDe = (nome: string) =>
    arquivadas.getByRole("button", { name: `Apagar ${nome} de vez` });
  const confirmar = (nome: string) =>
    page.getByRole("alertdialog", { name: `Apagar ${nome} de vez?` });

  await test.step("a lista: Apagando e Falhou ao apagar no topo; desligado antes das 24 h com o tempo que falta", async () => {
    await seletor(page, /Academia Força Total/).click();
    await painel(page).getByRole("button", { name: "Empresas arquivadas" }).click();
    const exclusoes = arquivadas.getByRole("list", { name: "Exclusões" }).getByRole("listitem");
    await expect(exclusoes).toHaveText([
      /Bar do Zé\s*Apagando/,
      /Loja Velha\s*Falhou ao apagar\s*Parou no passo WhatsApp\. Os dados continuam no banco\.\s*Tentar de novo/,
    ]);
    await expect(exclusoes.first().getByRole("button")).toHaveCount(0);
    await expect(apagarDe("Sorveteria Nova")).toBeDisabled();
    await expect(linha("Sorveteria Nova")).toContainText(
      /Disponível 24 horas depois de arquivar \(faltam 2\d h( \d+ min)?\)\./,
    );
    await expect(apagarDe("Padaria Antiga")).toBeEnabled();
    await expect(apagarDe("Ótica do Centro")).toBeEnabled();
    await claroEEscuro(page, foto, "apagar-1-arquivadas");
  });

  await test.step("confirmação: o texto do bloco; nome errado não libera, o nome certo (sem caixa e espaços) libera", async () => {
    await apagarDe("Padaria Antiga").click();
    const c = confirmar("Padaria Antiga");
    await expect(c).toContainText(
      "Isto apaga para sempre os números de WhatsApp na Evolution, as contas do Instagram, o domínio de e-mail, os arquivos e todos os dados desta empresa: contatos, conversas, fluxos, campanhas, grupos e relatórios. Não dá para desfazer nem restaurar.",
    );
    const campo = c.getByLabel("Digite o nome da empresa para confirmar");
    await expect(campo).toHaveAttribute("placeholder", "Padaria Antiga");
    const botao = c.getByRole("button", { name: "Apagar de vez" });
    await expect(botao).toBeDisabled();
    await campo.fill("Padaria");
    await expect(botao).toBeDisabled();
    await campo.fill("Padaria Antigas");
    await expect(botao).toBeDisabled();
    await campo.fill("  padaria antiga ");
    await expect(botao).toBeEnabled();
    expect(b.apagadas).toHaveLength(0);
    await claroEEscuro(page, foto, "apagar-2-confirmacao");
  });

  await test.step("limite_exclusoes: o texto como veio, o botão desliga até reabrir", async () => {
    const c = confirmar("Padaria Antiga");
    b.apagar = erroComDica(
      "Você já pediu 3 exclusões nas últimas 24 horas. Tente de novo mais tarde.",
      "limite_exclusoes",
    );
    await c.getByRole("button", { name: "Apagar de vez" }).click();
    await expect(c.getByRole("alert")).toHaveText(
      "Você já pediu 3 exclusões nas últimas 24 horas. Tente de novo mais tarde.",
    );
    await expect(c).not.toContainText("limite_exclusoes");
    await expect(c.getByRole("button", { name: "Apagar de vez" })).toBeDisabled();
    await claroEEscuro(page, foto, "apagar-3-limite");
    await c.getByRole("button", { name: "Cancelar" }).click();
    await expect(c).toHaveCount(0);
  });

  await test.step("arquivada_ha_pouco: o texto como veio e o Apagar de vez dela desliga", async () => {
    b.apagar = erroComDica(
      "A empresa precisa estar arquivada há pelo menos 24 horas para ser apagada.",
      "arquivada_ha_pouco",
    );
    await apagarDe("Ótica do Centro").click();
    const c = confirmar("Ótica do Centro");
    await c.getByLabel("Digite o nome da empresa para confirmar").fill("Ótica do Centro");
    await c.getByRole("button", { name: "Apagar de vez" }).click();
    await expect(c.getByRole("alert")).toHaveText(
      "A empresa precisa estar arquivada há pelo menos 24 horas para ser apagada.",
    );
    await expect(c.getByRole("button", { name: "Apagar de vez" })).toBeDisabled();
    await c.getByRole("button", { name: "Cancelar" }).click();
    await expect(apagarDe("Ótica do Centro")).toBeDisabled();
    await expect(linha("Ótica do Centro")).toContainText("Disponível 24 horas depois de arquivar.");
  });

  await test.step("sem texto: a frase padrão; outra recusa como veio", async () => {
    await apagarDe("Padaria Antiga").click();
    const c = confirmar("Padaria Antiga");
    await c.getByLabel("Digite o nome da empresa para confirmar").fill("Padaria Antiga");
    b.apagar = { status: 500, json: {} };
    await c.getByRole("button", { name: "Apagar de vez" }).click();
    await expect(c.getByRole("alert")).toHaveText(
      "Não foi possível concluir agora. Tente de novo em instantes.",
    );
    b.apagar = erroPg(403, "42501", "Acesso só para a equipe Wolf.");
    await c.getByRole("button", { name: "Apagar de vez" }).click();
    await expect(c.getByRole("alert")).toHaveText("Acesso só para a equipe Wolf.");
    await expect(c.getByRole("button", { name: "Apagar de vez" })).toBeEnabled();
  });

  await test.step("pedido: clique duplo, um pedido só; aviso; sai das arquivadas e entra em Apagando", async () => {
    b.apagar = null;
    b.atrasoApagar = 600;
    const antes = b.apagadas.length;
    const c = confirmar("Padaria Antiga");
    await c.getByRole("button", { name: "Apagar de vez" }).evaluate((el) => {
      (el as HTMLButtonElement).click();
      (el as HTMLButtonElement).click();
    });
    await expect(c).toHaveCount(0, { timeout: 30_000 });
    expect(b.apagadas.slice(antes)).toEqual([{ p_id: ID(5), p_confirm_name: "Padaria Antiga" }]);
    await expect(
      arquivadas.getByText("A empresa está sendo apagada. Isso leva alguns minutos."),
    ).toBeVisible();
    await expect(linha("Padaria Antiga")).toHaveCount(0);
    await expect(
      arquivadas.getByRole("list", { name: "Exclusões" }).getByRole("listitem").first(),
    ).toHaveText(/Padaria Antiga\s*Apagando/);
    b.atrasoApagar = 0;
  });

  await test.step("Falhou: Tentar de novo abre a mesma confirmação", async () => {
    await arquivadas.getByRole("button", { name: "Tentar apagar Loja Velha de novo" }).click();
    const c = confirmar("Loja Velha");
    await expect(c.getByRole("button", { name: "Apagar de vez" })).toBeDisabled();
    await c.getByRole("button", { name: "Cancelar" }).click();
  });

  await test.step("a concluída some na releitura de 30 s", async () => {
    const leituras = b.leiturasExclusoes;
    b.exclusoes = b.exclusoes.filter((x) => x["name"] !== "Bar do Zé");
    await page.clock.fastForward(31_000);
    await expect.poll(() => b.leiturasExclusoes, { timeout: 30_000 }).toBeGreaterThan(leituras);
    await expect(
      arquivadas.getByRole("list", { name: "Exclusões" }).getByText("Bar do Zé"),
    ).toHaveCount(0);
  });

  await test.step("390 px: sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    const caixa = await arquivadas.boundingBox();
    expect(caixa!.x + caixa!.width).toBeLessThanOrEqual(390);
    await claroEEscuro(page, foto, "apagar-4-390");
    await apagarDe("Sorveteria Nova").scrollIntoViewIfNeeded();
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(bloqueados).toEqual([]);
});
