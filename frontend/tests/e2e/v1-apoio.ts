import {
  expect,
  test,
  type Locator,
  type Page,
  type Route,
  type WebSocketRoute,
} from "@playwright/test";

// Apoio dos specs de cobertura da v1 (#308 a #315): login real no Wolf Gestão só para abrir as telas; todo o resto é
// simulado por page.route e qualquer escrita real sai bloqueada e anotada. As capturas só mostram dado simulado; na
// falha, a captura cobre o rodapé (e-mail da sessão) e os cartões que poderiam ter dado real (#329, mesmo padrão do
// canais-whatsapp.spec.ts).
export const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";

export async function preencher(campo: Locator, valor: string) {
  await campo.evaluate((el, v) => {
    const input = el as HTMLInputElement;
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(input, v);
    input.dispatchEvent(new Event("input", { bubbles: true }));
  }, valor);
}
export const rodape = (page: Page) => page.locator("aside div.mt-auto.border-t");
const dadosReais = (page: Page) => [
  rodape(page),
  // Contas do Instagram (@, nome e foto) e números do WhatsApp, se algum vier do banco.
  page.locator("main li").filter({ hasText: "@" }),
  page.getByRole("region", { name: "WhatsApp" }).getByRole("listitem"),
];

/** Captura de falha sem dado pessoal: os campos do login limpos e os cartões de dado real cobertos. */
export function capturaDeFalhaSemDado(extra: (page: Page) => Locator[] = () => []) {
  test.afterEach(async ({ page }, testInfo) => {
    if (testInfo.status === testInfo.expectedStatus) return;
    try {
      for (const id of ["#email", "#senha"]) {
        const campo = page.locator(id);
        if (await campo.count()) await preencher(campo, "");
      }
      const caminho = testInfo.outputPath("falha-sanitizada.png");
      await page.screenshot({
        path: caminho,
        fullPage: true,
        mask: [...dadosReais(page), ...extra(page)],
      });
      await testInfo.attach("falha-sanitizada", { path: caminho, contentType: "image/png" });
    } finally {
      await page.goto("about:blank").catch(() => {});
    }
  });
}

/** Só leitura chega ao Supabase (GET e as RPCs de leitura liberadas); o resto é bloqueado e anotado. As simulações
 *  da página respondem antes deste bloqueio. */
export async function soLeitura(page: Page, rpcsDeLeitura: string[] = []) {
  const bloqueados: string[] = [];
  await page.context().route(/supabase\.co\/(rest|functions|storage)\/v1\//, (route) => {
    const req = route.request();
    const { pathname } = new URL(req.url());
    const rpc = pathname.match(/\/rest\/v1\/rpc\/([^/]+)$/)?.[1];
    if (["GET", "HEAD", "OPTIONS"].includes(req.method()) || (rpc && rpcsDeLeitura.includes(rpc))) {
      return route.fallback();
    }
    bloqueados.push(`${req.method()} ${pathname}`);
    return route.abort("blockedbyclient");
  });
  return bloqueados;
}

/** Login real com o e-mail da sessão trocado por um fictício na resposta do login (B38): nenhum e-mail real aparece,
 *  e a tela decide pela equipe Wolf pelo domínio fictício. */
export async function entrarComo(page: Page, email: string) {
  await page.route(/\/auth\/v1\/token\?grant_type=password/, async (route) => {
    const r = await route.fetch();
    const json = (await r.json()) as { user?: Record<string, unknown> };
    if (json.user) json.user = { ...json.user, email };
    await route.fulfill({ response: r, json });
  });
  await entrar(page);
}

export async function entrar(page: Page) {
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

/** Espera a tela parar: fontes carregadas, animações e transições finitas terminadas (cancelada conta como terminada) e
 *  um quadro pintado depois disso. Sem pausa fixa: cada passo espera uma condição que a página expõe. */
const quieta = (page: Page) =>
  page.evaluate(async () => {
    await document.fonts.ready;
    await Promise.all(
      document
        .getAnimations()
        .filter((a) => a.effect?.getTiming().iterations !== Infinity)
        .map((a) => a.finished.catch(() => null)),
    );
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    return null;
  });

/** Captura em claro e escuro (a classe .dark do styles.css), com o rodapé coberto. */
export async function claroEEscuro(
  page: Page,
  foto: (n: string) => string,
  nome: string,
  alvo?: Locator,
) {
  for (const escuro of [false, true]) {
    await page.evaluate((v) => document.documentElement.classList.toggle("dark", v), escuro);
    const html = expect(page.locator("html"));
    await (escuro
      ? html.toHaveClass(/(^|\s)dark(\s|$)/)
      : html.not.toHaveClass(/(^|\s)dark(\s|$)/));
    await quieta(page);
    const caminho = foto(`${nome}-${escuro ? "escuro" : "claro"}`);
    await (alvo
      ? alvo.screenshot({ path: caminho, mask: [rodape(page)] })
      : page.screenshot({ path: caminho, mask: [rodape(page)] }));
  }
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
}

/** 390 px sem rolagem lateral, com captura em claro e escuro; volta a 1440 px. */
export async function em390(page: Page, foto: (n: string) => string, nome: string) {
  await page.setViewportSize({ width: 390, height: 844 });
  await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
  await quieta(page);
  expect(
    await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    "sem rolagem lateral a 390 px",
  ).toBe(true);
  await claroEEscuro(page, foto, nome);
  await page.setViewportSize({ width: 1440, height: 900 });
}

export const corpo = (route: Route) =>
  (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
export const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});

/** Servidor Phoenix falso do Realtime: aceita as assinaturas e empurra eventos postgres_changes. */
export function realtimeFalso(page: Page) {
  const canais: { ws: WebSocketRoute; topic: string; ids: Record<string, number> }[] = [];
  void page.routeWebSocket(/\/realtime\/v1\/websocket/, (ws) => {
    ws.onMessage((raw) => {
      const [joinRef, ref, topic, event, payload] = JSON.parse(String(raw)) as [
        string | null,
        string | null,
        string,
        string,
        Record<string, unknown>,
      ];
      if (event === "phx_join") {
        const filtros = ((payload["config"] as Record<string, unknown>)?.["postgres_changes"] ??
          []) as { event: string; table: string }[];
        const ids: Record<string, number> = {};
        const resposta = filtros.map((f, i) => {
          ids[`${f.table}:${f.event}`] = 9300 + i;
          return { ...f, id: 9300 + i };
        });
        if (filtros.length) canais.push({ ws, topic, ids });
        ws.send(
          JSON.stringify([
            joinRef,
            ref,
            topic,
            "phx_reply",
            { status: "ok", response: { postgres_changes: resposta } },
          ]),
        );
      } else if (event === "heartbeat" || event === "access_token" || event === "phx_leave") {
        ws.send(JSON.stringify([joinRef, ref, topic, "phx_reply", { status: "ok", response: {} }]));
      }
    });
  });
  return (tabela: string, tipo: "INSERT" | "UPDATE", record: Record<string, unknown>) => {
    const chave = `${tabela}:${tipo}`;
    const canal =
      canais.filter((c) => chave in c.ids).at(-1) ??
      canais.filter((c) => `${tabela}:*` in c.ids).at(-1);
    if (!canal) throw new Error("Realtime sem assinatura.");
    const id = canal.ids[chave] ?? canal.ids[`${tabela}:*`];
    canal.ws.send(
      JSON.stringify([
        null,
        null,
        canal.topic,
        "postgres_changes",
        {
          ids: [id],
          data: {
            type: tipo,
            schema: "manywolf",
            table: tabela,
            commit_timestamp: new Date().toISOString(),
            columns: Object.keys(record).map((name) => ({ name, type: "text" })),
            record,
            old_record: {},
            errors: null,
          },
        },
      ]),
    );
  };
}
