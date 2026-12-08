import { expect, test, type Locator } from "@playwright/test";

// Prova real da I3a, SOMENTE LEITURA e com o mesmo usuário: abre a conversa de teste no Wolf Gestão (o @ vem de
// WOLFLOW_CONTATO_TESTE), troca para o WolFlow Teste B pelo seletor e confere que voltou para /inbox sem dado da
// conversa; abre a URL da conversa no Teste B e confere o "não encontrado"; volta para o Wolf Gestão e abre Fluxos.
// Nenhuma captura de tela. Toda escrita que sair do navegador é bloqueada. Mesmas proteções do login.spec.ts.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const TESTE_B = "WolFlow Teste B";
const RPC_LEITURA = [
  "conversations_list",
  "inbox_counters",
  "contacts_list",
  "dashboard_kpis",
  "ig_list_media",
  // B38: a lista do seletor de empresa (stable, GET).
  "workspaces_list",
];

async function preencher(campo: Locator, valor: string) {
  await campo.evaluate((el, v) => {
    const input = el as HTMLInputElement;
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(input, v);
    input.dispatchEvent(new Event("input", { bubbles: true }));
  }, valor);
}

test.afterEach(async ({ page }, testInfo) => {
  if (testInfo.status === testInfo.expectedStatus) return;
  try {
    for (const id of ["#email", "#senha"]) {
      const campo = page.locator(id);
      if (await campo.count()) await preencher(campo, "");
    }
  } finally {
    await page.goto("about:blank").catch(() => {});
  }
});

test("isolamento entre workspaces na conversa", async ({ page, context }) => {
  test.setTimeout(150_000);
  const email = process.env["WOLFLOW_EMAIL"];
  const senha = process.env["WOLFLOW_SENHA"];
  if (!email || !senha) throw new Error("Defina WOLFLOW_EMAIL e WOLFLOW_SENHA.");
  const contato = process.env["WOLFLOW_CONTATO_TESTE"]?.trim().replace(/^@/, "").toLowerCase();
  if (!contato) throw new Error("Defina WOLFLOW_CONTATO_TESTE.");
  await page.setViewportSize({ width: 1440, height: 900 });

  const bloqueados: string[] = [];
  await context.route(/supabase\.co\/(rest|functions|storage)\/v1\//, (route) => {
    const req = route.request();
    const metodo = req.method();
    const { pathname } = new URL(req.url());
    const rpc = pathname.match(/\/rest\/v1\/rpc\/([^/]+)$/);
    const leitura =
      metodo === "OPTIONS" ||
      (rpc ? RPC_LEITURA.includes(rpc[1]!) : metodo === "GET" || metodo === "HEAD");
    if (leitura) return route.fallback();
    bloqueados.push(`${metodo} ${pathname}`);
    return route.abort("blockedbyclient");
  });

  // B38: a conta de teste é @wolfgestao.com e a confirmação da equipe é feita uma vez, pelo código no e-mail. Aqui a
  // is_wolf_staff responde "verificada" para seguir até o seletor; as leituras de cada workspace continuam reais.
  await page.route(/\/rest\/v1\/rpc\/is_wolf_staff/, (route) => route.fulfill({ json: true }));

  await page.goto("/login");
  const entrar = page.getByRole("button", { name: "Entrar", exact: true });
  await expect(entrar).toBeEnabled({ timeout: 60_000 });
  await preencher(page.locator("#email"), email);
  await preencher(page.locator("#senha"), senha);
  await entrar.click();
  await expect(page).not.toHaveURL(/\/login/, { timeout: 30_000 });

  const conversa = await page.evaluate(
    async ({ ws, username }) => {
      const api = await import("/src/lib/api.ts");
      localStorage.setItem("wolflow:workspace-ativo", ws);
      const { items } = await api.listConversations(ws, { search: username });
      const c = items.find((i) => (i.username ?? "").replace(/^@/, "").toLowerCase() === username);
      return c ? c.id : null;
    },
    { ws: WOLF_GESTAO, username: contato },
  );
  expect(conversa, "conversa de teste encontrada no Wolf Gestão").not.toBeNull();

  // 1. Conversa aberta no Wolf Gestão
  await page.goto(`/inbox/${conversa}`);
  await expect(page.getByTestId("mensagens")).toBeVisible({ timeout: 30_000 });
  const temContato = () =>
    page.evaluate((u) => document.body.innerText.toLowerCase().includes(`@${u}`), contato);
  expect(await temContato(), "a conversa de teste está aberta").toBe(true);

  // 2. Troca para o Teste B pelo seletor: volta para /inbox, sem dado da conversa
  const seletor = page
    .locator("aside")
    .getByRole("button", { name: /Wolf Gestão/ })
    .first();
  await seletor.click();
  await page.getByRole("option", { name: new RegExp(TESTE_B) }).click();
  await expect(page).toHaveURL(/\/inbox$/, { timeout: 30_000 });
  await expect(page.getByTestId("mensagens")).toHaveCount(0);
  await page.waitForLoadState("networkidle");
  expect(await temContato(), "nenhum dado da conversa depois da troca").toBe(false);
  console.log("troca para o Teste B: voltou para /inbox sem dado da conversa");

  // 3. A URL da conversa no Teste B: não encontrado, sem dado
  await page.goto(`/inbox/${conversa}`);
  await expect(page.getByText("Essa conversa não existe mais.")).toBeVisible({ timeout: 30_000 });
  await expect(page.getByTestId("mensagens")).toHaveCount(0);
  expect(await temContato(), "nenhum dado da conversa no Teste B").toBe(false);
  console.log("URL da conversa no Teste B: não encontrado, sem dado");

  // 4. Volta para o Wolf Gestão e abre Fluxos
  await page
    .locator("aside")
    .getByRole("button", { name: new RegExp(TESTE_B) })
    .first()
    .click();
  await page.getByRole("option", { name: /Wolf Gestão/ }).click();
  await page.goto("/flows");
  await expect(page.locator("main h1").first()).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("button", { name: "Tentar de novo" })).toHaveCount(0);
  console.log("de volta ao Wolf Gestão: Fluxos abriu");
  console.log(`escritas bloqueadas: ${bloqueados.length} ${bloqueados.join(", ")}`);
});
