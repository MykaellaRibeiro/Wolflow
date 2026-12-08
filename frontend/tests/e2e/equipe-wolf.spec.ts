import { expect, test, type Page, type Route } from "@playwright/test";

import { capturaDeFalhaSemDado, claroEEscuro, em390, entrarComo, soLeitura } from "./v1-apoio";

// B38 item 1 (Manywolf docs/recados-front.md:850-864), com o fix de 19/11: login @wolfgestao.com não verificado entra no
// app como membro das empresas dele, sem os poderes da equipe Wolf, com a faixa "Confirme seu e-mail para usar as
// funções da equipe Wolf." no topo; "Confirmar agora" abre "Confirme que este e-mail é seu" e volta ao app depois. Tudo
// simulado: o login é real, mas o e-mail da sessão é trocado por um fictício na resposta do login (nenhum e-mail real
// aparece); a is_wolf_staff, a Edge mw-staff-verify, as empresas (fictícias) e a workspace_enter respondem pelo mock;
// os códigos são fictícios.
capturaDeFalhaSemDado();

const titulo = (page: Page) =>
  page.getByRole("heading", { name: "Confirme que este e-mail é seu" });
const menu = (page: Page) => page.getByRole("navigation", { name: "Principal" });
const campo = (page: Page) => page.locator("#codigo-equipe");
const faixa = (page: Page) =>
  page
    .getByRole("status")
    .filter({ hasText: "Confirme seu e-mail para usar as funções da equipe Wolf." });
const confirmarAgora = (page: Page) => page.getByRole("button", { name: "Confirmar agora" });
const seletor = (page: Page) =>
  page
    .locator("aside")
    .getByRole("button", { name: /Academia|Café/ })
    .first();
const painel = (page: Page) => page.getByRole("dialog", { name: "Escolher empresa" });
const opcoes = (page: Page) => page.getByRole("listbox", { name: "Empresas" }).getByRole("option");

// Duas empresas fictícias: a pessoa é admin da Academia; o Café só a equipe vê (e entra antes de abrir).
const ACADEMIA = "00000000-0000-4000-8000-0000000b3901";
const CAFE = "00000000-0000-4000-8000-0000000b3902";
const NOMES: Record<string, string> = {
  [ACADEMIA]: "Academia Força Total",
  [CAFE]: "Café da Esquina",
};

type Resposta = { status: number; json: unknown };
async function simular(page: Page, equipe: () => boolean) {
  const s = {
    leiturasEquipe: 0,
    pedidos: [] as Record<string, unknown>[],
    responder: (_c: Record<string, unknown>): Resposta => ({
      status: 200,
      json: { verificado: false, enviado: true, vence_em: "2026-11-19T15:10:00Z" },
    }),
    atraso: 0,
    membro: new Map<string, string>([[ACADEMIA, "admin"]]),
    entradas: [] as Record<string, unknown>[],
  };
  await page.route(/\/rest\/v1\/memberships\?/, (route) =>
    route.fulfill({
      json: [...s.membro].map(([workspace_id, role]) => ({ workspace_id, role })),
    }),
  );
  await page.route(/\/rest\/v1\/workspaces\?/, (route) => {
    const ids = new URL(route.request().url()).searchParams.get("id")?.match(/in\.\((.*)\)/)?.[1];
    return route.fulfill({
      json: (ids ?? "")
        .split(",")
        .filter((id) => NOMES[id])
        .map((id) => ({ id, name: NOMES[id], timezone: "America/Sao_Paulo" })),
    });
  });
  // O banco decide pela verificação: a equipe vê todas (DONO e EQUIPE WOLF); o membro, só as dele com o papel.
  await page.route(/\/rest\/v1\/rpc\/workspaces_list/, (route) =>
    route.fulfill({
      json: equipe()
        ? [
            { id: ACADEMIA, name: NOMES[ACADEMIA], label: "DONO", archived_at: null },
            { id: CAFE, name: NOMES[CAFE], label: "EQUIPE WOLF", archived_at: null },
          ]
        : [{ id: ACADEMIA, name: NOMES[ACADEMIA], label: "admin", archived_at: null }],
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/workspace_enter/, (route) => {
    const c = (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
    s.entradas.push(c);
    s.membro.set(String(c["p_id"]), "admin");
    return route.fulfill({
      json: { id: c["p_id"], name: NOMES[String(c["p_id"])], role: "admin" },
    });
  });
  await page.route(/\/rest\/v1\/rpc\/is_wolf_staff/, (route) => {
    s.leiturasEquipe += 1;
    return route.fulfill({ json: equipe() });
  });
  await page.route(/\/functions\/v1\/mw-staff-verify/, async (route: Route) => {
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fallback();
    const c = (req.postDataJSON() ?? {}) as Record<string, unknown>;
    s.pedidos.push(c);
    if (s.atraso) await new Promise((r) => setTimeout(r, s.atraso));
    return route.fulfill(s.responder(c));
  });
  return s;
}

test("equipe não verificada: entra no app com a faixa, sem poderes da equipe; Confirmar agora, erros como vieram, só números, colar e confirmar volta ao app com os poderes; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  let verificado = false;
  const s = await simular(page, () => verificado);
  await entrarComo(page, "equipe@wolfgestao.com");

  await test.step("entra no app com a faixa; sem os poderes da equipe Wolf", async () => {
    await page.goto("/settings/tags");
    await expect(menu(page)).toBeVisible({ timeout: 30_000 });
    await expect(faixa(page)).toBeVisible();
    await expect(titulo(page)).toHaveCount(0);
    await seletor(page).click();
    await expect(opcoes(page)).toHaveText([/Academia Força Total\s*Admin/]);
    await expect(painel(page)).not.toContainText("EQUIPE WOLF");
    await expect(painel(page).getByRole("button", { name: "Criar nova empresa" })).toHaveCount(0);
    await expect(painel(page).getByRole("button", { name: "Empresas arquivadas" })).toHaveCount(0);
    await page.keyboard.press("Escape");
    await expect(menu(page).getByRole("link", { name: "Empresa" })).toHaveCount(0);
    expect(s.pedidos).toHaveLength(0);
    await claroEEscuro(page, foto, "equipe-1-app-com-faixa");
    await em390(page, foto, "equipe-2-app-com-faixa-390");
  });

  await test.step("Confirmar agora abre a verificação; Voltar ao app volta com a faixa", async () => {
    await confirmarAgora(page).click();
    await expect(titulo(page)).toBeVisible();
    await expect(menu(page)).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Enviar código" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Sair" })).toBeVisible();
    await claroEEscuro(page, foto, "equipe-3-verificacao");
    await page.getByRole("button", { name: "Voltar ao app" }).click();
    await expect(menu(page)).toBeVisible();
    await expect(faixa(page)).toBeVisible();
    await confirmarAgora(page).click();
    await expect(titulo(page)).toBeVisible();
  });

  await test.step("erro do envio como veio (429)", async () => {
    s.responder = () => ({
      status: 429,
      json: { error: "Limite de 3 códigos por hora atingido. Tente de novo mais tarde." },
    });
    await page.getByRole("button", { name: "Enviar código" }).click();
    await expect(page.getByRole("alert")).toHaveText(
      "Limite de 3 códigos por hora atingido. Tente de novo mais tarde.",
    );
    await expect(campo(page)).toHaveCount(0);
  });

  await test.step("Enviar código: clique duplo um pedido só; o campo do código (B42b: sem dizer quantos números)", async () => {
    s.responder = () => ({
      status: 200,
      json: { verificado: false, enviado: true, vence_em: "2026-11-19T15:10:00Z" },
    });
    s.atraso = 600;
    const antes = s.pedidos.length;
    await page.getByRole("button", { name: "Enviar código" }).evaluate((b) => {
      (b as HTMLButtonElement).click();
      (b as HTMLButtonElement).click();
    });
    await expect(page.getByText("Código enviado. Ele vale por 10 minutos.")).toBeVisible();
    expect(s.pedidos.slice(antes)).toEqual([{ action: "send" }]);
    s.atraso = 0;
    await expect(campo(page)).toBeFocused();
    await expect(
      page.getByText("Enviamos um código para o seu e-mail da Wolf.", { exact: true }),
    ).toBeVisible();
    await claroEEscuro(page, foto, "equipe-4-codigo");
    await em390(page, foto, "equipe-5-codigo-390");
  });

  await test.step("só números: letras não entram", async () => {
    await campo(page).focus();
    await page.keyboard.type("ab12");
    await expect(campo(page)).toHaveValue("12");
    await page.keyboard.press("Backspace");
    await page.keyboard.press("Backspace");
    await expect(campo(page)).toHaveValue("");
  });

  // B42b (Manywolf docs/recados-front.md:1102-1110): de 6 a 8 números, pelo Confirmar (sem conferir sozinho); fora
  // disso, o erro de formato sem chamar; espaço e traço colados saem.
  const confirmarBotao = () => page.getByRole("button", { name: "Confirmar", exact: true });
  await test.step("código errado: o texto do servidor, o campo volta vazio", async () => {
    s.responder = () => ({
      status: 400,
      json: { error: "Código errado. Restam 4 tentativas.", motivo: "wrong", restantes: 4 },
    });
    const antes = s.pedidos.length;
    await campo(page).focus();
    await page.keyboard.type("11111111");
    // 8 números não conferem sozinhos: o pedido só sai no Confirmar.
    expect(s.pedidos.length).toBe(antes);
    await confirmarBotao().click();
    await expect(page.getByRole("alert")).toHaveText("Código errado. Restam 4 tentativas.");
    expect(s.pedidos.slice(antes)).toEqual([{ action: "confirm", code: "11111111" }]);
    await expect(campo(page)).toHaveValue("");
    await claroEEscuro(page, foto, "equipe-6-errado");
  });

  await test.step("6, 7 e 8 números confirmam; 5 e 9 dão o erro de formato sem chamar", async () => {
    s.responder = () => ({
      status: 400,
      json: { error: "Código errado. Restam 3 tentativas.", motivo: "wrong", restantes: 3 },
    });
    for (const codigo of ["123456", "1234567", "12345678"]) {
      const antes = s.pedidos.length;
      await campo(page).fill(codigo);
      await confirmarBotao().click();
      await expect(page.getByRole("alert")).toHaveText("Código errado. Restam 3 tentativas.");
      expect(s.pedidos.slice(antes)).toEqual([{ action: "confirm", code: codigo }]);
    }
    for (const codigo of ["12345", "123456789"]) {
      const antes = s.pedidos.length;
      await campo(page).fill(codigo);
      await confirmarBotao().click();
      await expect(page.getByRole("alert")).toHaveText(
        "Digite os números do código que chegou no seu e-mail.",
      );
      await expect(campo(page)).toHaveAttribute("aria-invalid", "true");
      expect(s.pedidos.length).toBe(antes);
    }
    await expect(page.getByText(/8 números/)).toHaveCount(0);
    await campo(page).fill("");
  });

  await test.step("colar com espaço e com traço: só os números ficam", async () => {
    await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
    for (const [colado, fica] of [
      ["123 456", "123456"],
      ["1234-5678", "12345678"],
    ] as const) {
      await page.evaluate((t) => navigator.clipboard.writeText(t), colado);
      await campo(page).fill("");
      await campo(page).focus();
      await page.keyboard.press("Control+V");
      await expect(campo(page)).toHaveValue(fica);
    }
    await expect(campo(page)).toHaveAttribute("inputmode", "numeric");
    await expect(campo(page)).toHaveAttribute("autocomplete", "one-time-code");
    await campo(page).fill("");
  });

  await test.step("send: os 429 global_limit e cooldown como vieram", async () => {
    for (const [motivo, texto] of [
      ["global_limit", "Muitos pedidos de código agora. Tente de novo em alguns minutos."],
      ["cooldown", "Código bloqueado por erros demais. Peça um código novo depois de 24 horas."],
    ] as const) {
      s.responder = () => ({ status: 429, json: { error: texto, motivo } });
      await page.getByRole("button", { name: "Enviar outro código" }).click();
      await expect(page.getByRole("alert")).toHaveText(texto);
    }
  });

  await test.step("colar o código confere e volta ao app, sem a faixa e com os poderes da equipe", async () => {
    s.responder = () => {
      verificado = true;
      return { status: 200, json: { verificado: true } };
    };
    const antes = s.pedidos.length;
    const leituras = s.leiturasEquipe;
    // Colar de verdade: o código na área de transferência e Ctrl+V no campo.
    await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
    await page.evaluate(() => navigator.clipboard.writeText("1234 5678"));
    await campo(page).fill("");
    await campo(page).focus();
    await page.keyboard.press("Control+V");
    await page.keyboard.press("Enter");
    await expect(menu(page)).toBeVisible({ timeout: 30_000 });
    await expect(titulo(page)).toHaveCount(0);
    await expect(faixa(page)).toHaveCount(0);
    expect(s.pedidos.slice(antes)).toEqual([{ action: "confirm", code: "12345678" }]);
    expect(s.leiturasEquipe).toBeGreaterThan(leituras);
    // Os poderes da equipe: todas as empresas com o rótulo, criar, arquivadas e entrar antes de abrir.
    await seletor(page).click();
    await expect(opcoes(page)).toHaveText([
      /Academia Força Total\s*DONO/,
      /Café da Esquina\s*EQUIPE WOLF/,
    ]);
    await expect(painel(page).getByRole("button", { name: "Criar nova empresa" })).toBeVisible();
    await expect(painel(page).getByRole("button", { name: "Empresas arquivadas" })).toBeVisible();
    await opcoes(page).filter({ hasText: "Café da Esquina" }).click();
    await expect(seletor(page)).toHaveAccessibleName(/Café da Esquina/, { timeout: 30_000 });
    expect(s.entradas).toEqual([{ p_id: CAFE }]);
  });
  expect(bloqueados).toEqual([]);
});

test("equipe: send de quem já é verificado segue direto; vencido e 401 como vieram", async ({
  page,
}) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  let verificado = false;
  const s = await simular(page, () => verificado);
  await entrarComo(page, "equipe@wolfgestao.com");
  await confirmarAgora(page).click({ timeout: 30_000 });
  await expect(titulo(page)).toBeVisible();

  s.responder = () => ({ status: 200, json: { verificado: false, enviado: true, vence_em: null } });
  await page.getByRole("button", { name: "Enviar código" }).click();
  s.responder = () => ({
    status: 400,
    json: { error: "Código vencido. Peça um código novo.", motivo: "expired" },
  });
  await campo(page).focus();
  await page.keyboard.type("22222222");
  await page.keyboard.press("Enter");
  await expect(page.getByRole("alert")).toHaveText("Código vencido. Peça um código novo.");
  s.responder = () => ({ status: 401, json: { error: "Faça login para continuar." } });
  await page.getByRole("button", { name: "Enviar outro código" }).click();
  await expect(page.getByRole("alert")).toHaveText("Faça login para continuar.");
  s.responder = () => ({ status: 500, json: {} });
  await page.getByRole("button", { name: "Enviar outro código" }).click();
  await expect(page.getByRole("alert")).toHaveText(
    "Não foi possível concluir agora. Tente de novo em instantes.",
  );

  s.responder = () => {
    verificado = true;
    return { status: 200, json: { verificado: true, enviado: false } };
  };
  await page.getByRole("button", { name: "Enviar outro código" }).click();
  await expect(menu(page)).toBeVisible({ timeout: 30_000 });
  await expect(faixa(page)).toHaveCount(0);
  expect(bloqueados).toEqual([]);
});

test("equipe já verificada entra sem a faixa; outro domínio sem a faixa e sem perguntar ao banco", async ({
  page,
}) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  const s = await simular(page, () => true);
  await entrarComo(page, "pessoa@exemplo.com.br");
  await expect(menu(page)).toBeVisible({ timeout: 30_000 });
  await expect(titulo(page)).toHaveCount(0);
  await expect(faixa(page)).toHaveCount(0);
  expect(s.leiturasEquipe).toBe(0);

  await page.context().clearCookies();
  await page.evaluate(() => localStorage.clear());
  await page.unrouteAll({ behavior: "ignoreErrors" });
  const s2 = await simular(page, () => true);
  await entrarComo(page, "equipe@wolfgestao.com");
  await expect(menu(page)).toBeVisible({ timeout: 30_000 });
  await expect(titulo(page)).toHaveCount(0);
  await expect(faixa(page)).toHaveCount(0);
  expect(s2.leiturasEquipe).toBeGreaterThan(0);
  expect(s2.pedidos).toHaveLength(0);
  expect(bloqueados).toEqual([]);
});

// B42b (Manywolf docs/recados-front.md:1105-1108): no 3º código travado, o confirm responde 403 com motivo "blocked". A
// tela trava com o aviso do bloqueio, sem campo, sem Confirmar e sem Enviar outro código. 390 px sem rolagem lateral.
test("equipe bloqueada: o aviso do bloqueio, sem novo envio nem nova tentativa; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  const s = await simular(page, () => false);
  await entrarComo(page, "equipe@wolfgestao.com");
  await confirmarAgora(page).click({ timeout: 30_000 });
  await page.getByRole("button", { name: "Enviar código" }).click();
  await expect(campo(page)).toBeFocused({ timeout: 30_000 });
  s.responder = () => ({
    status: 403,
    json: {
      error:
        "Acesso bloqueado depois de 3 códigos travados. Peça para alguém da equipe Wolf liberar.",
      motivo: "blocked",
    },
  });
  await campo(page).fill("12345678");
  await page.getByRole("button", { name: "Confirmar", exact: true }).click();
  await expect(page.getByRole("alert")).toHaveText(
    "Seu acesso foi bloqueado. Peça para alguém da equipe Wolf liberar.",
  );
  await expect(campo(page)).toHaveCount(0);
  await expect(
    page.getByRole("button", { name: /^(Confirmar|Enviar outro código|Enviar código)$/ }),
  ).toHaveCount(0);
  const antes = s.pedidos.length;
  await claroEEscuro(page, foto, "equipe-bloqueada");
  await em390(page, foto, "equipe-bloqueada-390");
  expect(s.pedidos.length).toBe(antes);
  expect(bloqueados).toEqual([]);
});
