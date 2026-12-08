import { expect, test, type Locator } from "@playwright/test";

// Prova real da I2 no Wolf Gestão, SOMENTE LEITURA e só na conversa de teste (o @ do contato vem de
// WOLFLOW_CONTATO_TESTE e não aparece no código, no console nem no relatório): abre a conversa, conta por tipo de
// mídia as mensagens visíveis (só contagens, sem conteúdo) e confere que todo link da conversa tem host permitido ou
// é o perfil do contato. Nenhuma captura de tela, nem na falha. Toda escrita que sair do navegador é bloqueada (abrir
// uma conversa com não lidas marcaria como lida). Mesmas proteções de credencial do login.spec.ts.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
// RPCs que só leem e que a caixa e a conversa chamam.
const RPC_LEITURA = ["conversations_list", "inbox_counters", "contacts_list", "ig_list_media"];
const ROTULOS = [
  "Foto",
  "Figurinha",
  "Vídeo",
  "Áudio",
  "Publicação compartilhada",
  "Mencionou você no story",
  "Menção no story",
  "Mensagem com botão",
  "Anexo",
];

async function preencher(campo: Locator, valor: string) {
  await campo.evaluate((el, v) => {
    const input = el as HTMLInputElement;
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(input, v);
    input.dispatchEvent(new Event("input", { bubbles: true }));
  }, valor);
}

// Falha: limpa os campos do login e sai da página, sem captura (a conversa tem dado de contato).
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

test("conversa de teste: cartões de mídia", async ({ page, context }) => {
  test.setTimeout(120_000);
  const email = process.env["WOLFLOW_EMAIL"];
  const senha = process.env["WOLFLOW_SENHA"];
  if (!email || !senha) throw new Error("Defina WOLFLOW_EMAIL e WOLFLOW_SENHA.");
  const contato = process.env["WOLFLOW_CONTATO_TESTE"]?.trim().replace(/^@/, "").toLowerCase();
  if (!contato) throw new Error("Defina WOLFLOW_CONTATO_TESTE.");
  await page.setViewportSize({ width: 1440, height: 900 });

  // Somente leitura: o login (auth) passa; GET em /rest/v1 passa; RPC só as de leitura; o resto é abortado.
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

  await page.goto("/login");
  const entrar = page.getByRole("button", { name: "Entrar", exact: true });
  await expect(entrar).toBeEnabled({ timeout: 60_000 });
  await preencher(page.locator("#email"), email);
  await preencher(page.locator("#senha"), senha);
  await entrar.click();
  await expect(page).not.toHaveURL(/\/login/, { timeout: 30_000 });

  // Só a conversa de teste: busca pelo username e exige o username exato.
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

  await page.goto(`/inbox/${conversa}`);
  const thread = page.getByTestId("mensagens");
  await expect(thread).toBeVisible({ timeout: 30_000 });
  await page.waitForLoadState("networkidle");
  await page.waitForTimeout(1500);
  // A conversa aberta é a do contato de teste (conferido sem levar o @ para o relatório).
  const doContato = await page.evaluate(
    (u) => document.body.innerText.toLowerCase().includes(`@${u}`),
    contato,
  );
  expect(doContato, "a conversa aberta é a do contato de teste").toBe(true);

  // Contagens por tipo (cartão pelo rótulo; imagem pelo alt), sem ler conteúdo de mensagem.
  const contagem = await thread.evaluate((t, rotulos) => {
    const lis = [...t.querySelectorAll("li")];
    const porTipo: Record<string, number> = Object.fromEntries(rotulos.map((r) => [r, 0]));
    for (const li of lis) {
      const alt = li.querySelector("img")?.getAttribute("alt");
      const rotulo =
        alt ?? rotulos.find((r) => li.querySelector("span.font-medium")?.textContent === r);
      if (rotulo && rotulo in porTipo) porTipo[rotulo]! += 1;
    }
    return { total: lis.length, porTipo };
  }, ROTULOS);
  console.log(
    `mensagens visíveis: ${contagem.total}; por tipo: ${JSON.stringify(contagem.porTipo)}`,
  );

  // Todo link da conversa: host permitido (https) ou o perfil do contato; nova aba com noopener noreferrer.
  const resumo = await thread.locator("a").evaluateAll((as, u) => {
    const permitido = (href: string) => {
      try {
        const url = new URL(href);
        const h = url.hostname;
        return (
          url.protocol === "https:" &&
          !url.port &&
          (h === "instagram.com" ||
            h === "www.instagram.com" ||
            h.endsWith(".cdninstagram.com") ||
            h.endsWith(".fbcdn.net"))
        );
      } catch {
        return false;
      }
    };
    const perfil = `https://instagram.com/${u}`;
    const links = as.map((a) => ({
      href: a.getAttribute("href") ?? "",
      target: a.getAttribute("target"),
      rel: (a.getAttribute("rel") ?? "").split(" "),
    }));
    return {
      total: links.length,
      perfil: links.filter((l) => l.href.toLowerCase() === perfil).length,
      fora: links.filter((l) => !(l.href.toLowerCase() === perfil || permitido(l.href))).length,
      semNovaAba: links.filter(
        (l) =>
          l.target !== "_blank" || !l.rel.includes("noopener") || !l.rel.includes("noreferrer"),
      ).length,
    };
  }, contato);
  console.log(
    `links: ${resumo.total}; perfil do contato: ${resumo.perfil}; fora da regra: ${resumo.fora}; sem nova aba: ${resumo.semNovaAba}`,
  );
  expect(resumo.fora, "links fora da regra").toBe(0);
  expect(resumo.semNovaAba, "links sem nova aba com noopener noreferrer").toBe(0);
  console.log(`escritas bloqueadas: ${bloqueados.length} ${bloqueados.join(", ")}`);
});
