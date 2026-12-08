import { expect, test, type Locator, type Page, type WebSocketRoute } from "@playwright/test";
import { conferirAbas } from "./contraste";

// Prova dos acertos de tela (03-FLUXO). Login real no Wolf Gestão, só leitura: toda escrita sai bloqueada e as
// respostas de erro do backend (409, PT409, P0002, 42501), as mensagens da conversa, a prévia da importação e o
// descadastro são simulados por page.route. Cada estado novo sai em claro e escuro. Proteções do login.spec.ts.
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

// RPCs que só leem (como no isolamento.spec.ts).
const RPC_LEITURA = ["conversations_list", "inbox_counters", "contacts_list", "ig_list_media"];

// Só leitura chega ao Supabase; o resto é bloqueado e anotado (as simulações da página respondem antes).
async function soLeitura(page: Page) {
  const bloqueados: string[] = [];
  await page.context().route(/supabase\.co\/(rest|functions|storage)\/v1\//, (route) => {
    const req = route.request();
    const rpc = new URL(req.url()).pathname.match(/\/rest\/v1\/rpc\/([^/]+)$/)?.[1];
    if (["GET", "HEAD", "OPTIONS"].includes(req.method()) || (rpc && RPC_LEITURA.includes(rpc))) {
      return route.fallback();
    }
    bloqueados.push(`${req.method()} ${new URL(req.url()).pathname}`);
    return route.abort("blockedbyclient");
  });
  return bloqueados;
}

async function entrar(page: Page) {
  const email = process.env["WOLFLOW_EMAIL"];
  const senha = process.env["WOLFLOW_SENHA"];
  if (!email || !senha) throw new Error("Defina WOLFLOW_EMAIL e WOLFLOW_SENHA.");
  // B38: a conta de teste é @wolfgestao.com; a confirmação da equipe (código no e-mail) não é o assunto daqui.
  await page.route(/\/rest\/v1\/rpc\/is_wolf_staff/, (route) => route.fulfill({ json: true }));
  await page.goto("/login");
  const botao = page.getByRole("button", { name: "Entrar", exact: true });
  await expect(botao).toBeEnabled({ timeout: 60_000 });
  await preencher(page.locator("#email"), email);
  await preencher(page.locator("#senha"), senha);
  await botao.click();
  await expect(page).not.toHaveURL(/\/login/, { timeout: 30_000 });
  await page.evaluate((ws) => localStorage.setItem("wolflow:workspace-ativo", ws), WOLF_GESTAO);
}

// Captura em claro e em escuro (a classe .dark do styles.css). `cobrir`: campos com dado real que saem cobertos (#329).
async function claroEEscuro(
  page: Page,
  foto: (n: string) => string,
  nome: string,
  alvo?: Locator,
  cobrir: Locator[] = [],
) {
  const tirar = (caminho: string) =>
    alvo
      ? alvo.screenshot({ path: caminho, mask: cobrir })
      : page.screenshot({ path: caminho, mask: [rodape(page), ...cobrir] });
  await tirar(foto(`${nome}-claro`));
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await tirar(foto(`${nome}-escuro`));
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
}

const erroRpc = (codigo: string, status: number) => ({
  status,
  json: { code: codigo, message: "texto do banco que não aparece", details: null, hint: null },
});

test("fluxos: 409 e PT409, P0002, 42501 e papel", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);

  await test.step("save e publicar: 409 e PT409 pelo código", async () => {
    // save: 409 com o texto da Edge; publicar: PT409 no corpo mesmo com outro status.
    await page.route(/\/functions\/v1\/mw-flow-save/, (route) =>
      route.fulfill({ status: 409, json: { code: "draft_conflict", error: "texto da Edge" } }),
    );
    await page.route(/\/functions\/v1\/mw-flow-publish/, (route) =>
      route.fulfill({ status: 500, json: { code: "PT409", error: "texto da Edge" } }),
    );
    const textos = await page.evaluate(async () => {
      const api = await import("/src/lib/api.ts");
      const msg = (p: Promise<unknown>) =>
        p.then(
          () => "sem erro",
          (e: Error & { code?: string }) => `${e.code} ${e.message}`,
        );
      const grafo = { schema_version: 1 as const, nodes: [], edges: [] };
      return {
        save: await msg(api.saveFlowDraft("00000000-0000-4000-8000-000000000001", grafo, 1)),
        publicar: await msg(api.publishFlow("00000000-0000-4000-8000-000000000002")),
      };
    });
    console.log(JSON.stringify(textos));
    expect(textos.save).toBe("409 Fluxo alterado em outra aba.");
    expect(textos.publicar).toBe("409 Fluxo alterado em outra aba.");
    await page.unroute(/\/functions\/v1\/mw-flow-save/);
    await page.unroute(/\/functions\/v1\/mw-flow-publish/);
  });

  const fluxo = await page.evaluate(async (ws) => {
    const api = await import("/src/lib/api.ts");
    const { items } = await api.listFlows(ws, { status: "todos", search: "", page: 0 });
    return items[0] ? { id: items[0].id!, nome: items[0].name ?? "" } : null;
  }, WOLF_GESTAO);
  expect(fluxo, "um fluxo não arquivado no Wolf Gestão").not.toBeNull();

  await test.step("builder: faixa do 409 com Recarregar", async () => {
    await page.route(/\/functions\/v1\/mw-flow-publish/, (route) =>
      route.fulfill({
        status: 409,
        json: { code: "PT409", error: "texto da Edge que não aparece" },
      }),
    );
    await page.goto(`/flows/${fluxo!.id}`);
    await page
      .getByRole("button", { name: /Publicar/ })
      .first()
      .click();
    const faixa = page.getByRole("alert").filter({ hasText: "Fluxo alterado em outra aba." });
    await expect(faixa).toBeVisible({ timeout: 20_000 });
    await expect(faixa.getByRole("button", { name: "Recarregar" })).toBeVisible();
    await expect(page.getByText("texto da Edge que não aparece")).toHaveCount(0);
    await claroEEscuro(page, foto, "fluxos-1-409");
    await page.unroute(/\/functions\/v1\/mw-flow-publish/);
  });

  await test.step("lista: P0002 mostra Não encontrado. e recarrega", async () => {
    let leituras = 0;
    await page.route(/\/rest\/v1\/flows_overview\?/, (route) => {
      leituras += 1;
      return route.fallback();
    });
    await page.route(/\/rest\/v1\/rpc\/set_flow_status/, (route) =>
      route.fulfill(erroRpc("P0002", 404)),
    );
    await page.goto("/flows");
    const arquivar = page.getByRole("button", {
      name: `Arquivar o fluxo ${fluxo!.nome}`,
      exact: true,
    });
    await expect(arquivar).toBeVisible({ timeout: 20_000 });
    const antes = leituras;
    await arquivar.click();
    await page.getByRole("alertdialog").getByRole("button", { name: "Arquivar" }).click();
    const aviso = page.getByRole("status").filter({ hasText: "Não encontrado." });
    await expect(aviso).toBeVisible();
    await expect.poll(() => leituras).toBeGreaterThan(antes);
    await claroEEscuro(page, foto, "fluxos-2-p0002");
    await page.unroute(/\/rest\/v1\/rpc\/set_flow_status/);
  });

  await test.step("lista: 42501 mostra Você não tem permissão para isso.", async () => {
    await page.route(/\/rest\/v1\/rpc\/set_flow_status/, (route) =>
      route.fulfill(erroRpc("42501", 403)),
    );
    await page.goto("/flows");
    await page
      .getByRole("button", { name: `Arquivar o fluxo ${fluxo!.nome}`, exact: true })
      .click();
    await page.getByRole("alertdialog").getByRole("button", { name: "Arquivar" }).click();
    await expect(
      page.getByRole("alert").filter({ hasText: "Você não tem permissão para isso." }),
    ).toBeVisible();
    await claroEEscuro(page, foto, "fluxos-3-42501");
    await page.unroute(/\/rest\/v1\/rpc\/set_flow_status/);
  });

  await test.step("viewer: sem Pausar e sem Arquivar", async () => {
    await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
      const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
      await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
    });
    await page.goto("/flows");
    await expect(page.getByRole("link", { name: fluxo!.nome, exact: true })).toBeVisible({
      timeout: 20_000,
    });
    await expect(page.getByRole("button", { name: /^(Pausar|Arquivar) o fluxo/ })).toHaveCount(0);
    await claroEEscuro(page, foto, "fluxos-4-viewer");
    await page.unroute(/\/rest\/v1\/memberships\?/);
  });

  expect(bloqueados).toEqual([]);
});

test("caixa: Enviado e motivo da falha", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const contato = process.env["WOLFLOW_CONTATO_TESTE"]?.trim().replace(/^@/, "").toLowerCase();
  if (!contato) throw new Error("Defina WOLFLOW_CONTATO_TESTE.");
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const conversa = await page.evaluate(
    async ({ ws, username }) => {
      const api = await import("/src/lib/api.ts");
      const { items } = await api.listConversations(ws, { search: username });
      const c = items.find((i) => (i.username ?? "").replace(/^@/, "").toLowerCase() === username);
      return c ? c.id : null;
    },
    { ws: WOLF_GESTAO, username: contato },
  );
  expect(conversa, "conversa de teste encontrada").not.toBeNull();

  const base = { attachments: [], media_type: null, sent_by: null };
  const msgs = [
    {
      ...base,
      id: "m5",
      direction: "outbound",
      body: "Ficou alguma dúvida sobre a mentoria?",
      status: "failed",
      error_message: null,
      sent_at: null,
      created_at: "2026-10-21T14:35:00Z",
    },
    {
      ...base,
      id: "m4",
      direction: "outbound",
      body: "Te mando o link da aula agora.",
      status: "failed",
      error_message: "O contato não aceita mensagens desta conta agora.",
      sent_at: null,
      created_at: "2026-10-21T14:34:00Z",
    },
    {
      ...base,
      id: "m3",
      direction: "outbound",
      body: "Só um instante.",
      status: "sending",
      error_message: null,
      sent_at: null,
      created_at: "2026-10-21T14:33:00Z",
    },
    {
      ...base,
      id: "m2",
      direction: "outbound",
      body: "Oi! Aqui está o material que você pediu.",
      status: "delivered",
      error_message: null,
      sent_at: "2026-10-21T14:32:00Z",
      created_at: "2026-10-21T14:32:00Z",
    },
    {
      ...base,
      id: "m1",
      direction: "inbound",
      body: "Quero o material",
      status: "received",
      error_message: null,
      sent_at: null,
      created_at: "2026-10-21T14:31:00Z",
    },
  ];
  await page.route(/\/rest\/v1\/messages\?/, (route) => route.fulfill({ json: msgs }));
  await page.route(/\/rest\/v1\/rpc\/mark_conversation_read/, (route) =>
    route.fulfill({ json: null }),
  );
  await page.goto(`/inbox/${conversa}`);
  const fio = page.getByRole("list").filter({ hasText: "Quero o material" });
  await expect(fio).toBeVisible({ timeout: 30_000 });
  await expect(fio.getByText("· Enviado")).toHaveCount(1);
  await expect(fio.getByText("· Enviando")).toHaveCount(1);
  await expect(fio.getByText("O contato não aceita mensagens desta conta agora.")).toBeVisible();
  await expect(fio.getByText("Não foi entregue.")).toHaveCount(1);
  await claroEEscuro(page, foto, "caixa-1-enviado-e-falha", fio);
  expect(bloqueados).toEqual([]);
});

// B24 (Manywolf docs/recados-front.md:497-523): a mensagem do fluxo que espera a resposta. Realtime falso (servidor
// Phoenix por page.routeWebSocket) que aceita as assinaturas e empurra o INSERT da resposta da pessoa.
function realtimeFalsoCaixa(page: Page) {
  const canais: { ws: WebSocketRoute; topic: string; ids: Record<string, number> }[] = [];
  const assinaturas: { event: string; table: string; filter?: string }[] = [];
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
          []) as { event: string; table: string; filter?: string }[];
        assinaturas.push(...filtros);
        const ids: Record<string, number> = {};
        const resposta = filtros.map((f, i) => {
          ids[`${f.table}:${f.event}`] = 9100 + i;
          return { ...f, id: 9100 + i };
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
  const empurrar = (tabela: string, tipo: "INSERT" | "UPDATE", record: Record<string, unknown>) => {
    const chave = `${tabela}:${tipo}`;
    const canal = canais.filter((c) => chave in c.ids).at(-1);
    if (!canal) throw new Error("Realtime sem assinatura.");
    canal.ws.send(
      JSON.stringify([
        null,
        null,
        canal.topic,
        "postgres_changes",
        {
          ids: [canal.ids[chave]],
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
  return Object.assign(empurrar, { assinaturas });
}

// A conversa de teste do Wolf Gestão (só o id; o fio é simulado e nenhum texto real é capturado, #329).
async function conversaDeTeste(page: Page) {
  const contato = process.env["WOLFLOW_CONTATO_TESTE"]?.trim().replace(/^@/, "").toLowerCase();
  if (!contato) throw new Error("Defina WOLFLOW_CONTATO_TESTE.");
  const conversa = await page.evaluate(
    async ({ ws, username }) => {
      const api = await import("/src/lib/api.ts");
      const { items } = await api.listConversations(ws, { search: username });
      const c = items.find((i) => (i.username ?? "").replace(/^@/, "").toLowerCase() === username);
      return c ? c.id : null;
    },
    { ws: WOLF_GESTAO, username: contato },
  );
  expect(conversa, "conversa de teste encontrada").not.toBeNull();
  return conversa!;
}

const ESPERA_VENCIDA = "A pessoa não respondeu em 7 dias.";
const ESPERA_PAUSADA = "Não enviada: o fluxo foi pausado ou arquivado antes de a pessoa responder.";
const AGUARDANDO = "· Aguardando a pessoa responder";

test("caixa B24: aguardando a resposta, enviando, as 2 falhas, Realtime e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(150_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  const empurrar = realtimeFalsoCaixa(page);
  await entrar(page);
  const conversa = await conversaDeTeste(page);

  const run = (status: string) => ({ status, waiting_until: "2026-11-17T14:30:00Z" });
  const base = { attachments: [], media_type: null, sent_by: null, error_message: null };
  const espera = {
    ...base,
    id: "b24-espera",
    direction: "outbound",
    body: "Assim que você responder, te mando o link da aula.",
    status: "pending",
    sent_at: null,
    created_at: "2026-11-10T14:36:00Z",
    run_id: "00000000-0000-4000-8000-00000000b241",
    run: run("waiting_input"),
  };
  let msgs: Record<string, unknown>[] = [
    espera,
    {
      ...base,
      id: "b24-rodando",
      direction: "outbound",
      body: "Separando o material para você.",
      status: "pending",
      sent_at: null,
      created_at: "2026-11-10T14:35:00Z",
      run_id: "00000000-0000-4000-8000-00000000b242",
      run: run("running"),
    },
    {
      ...base,
      id: "b24-comum",
      direction: "outbound",
      body: "Só um instante.",
      status: "pending",
      sent_at: null,
      created_at: "2026-11-10T14:34:00Z",
      run_id: null,
      run: null,
    },
    {
      ...base,
      id: "b24-pausada",
      direction: "outbound",
      body: "Última chamada para a turma de novembro.",
      status: "failed",
      error_message: ESPERA_PAUSADA,
      sent_at: null,
      created_at: "2026-11-10T14:33:00Z",
      run_id: "00000000-0000-4000-8000-00000000b243",
      run: run("completed"),
    },
    {
      ...base,
      id: "b24-vencida",
      direction: "outbound",
      body: "Ainda quer o material da mentoria?",
      status: "failed",
      error_message: ESPERA_VENCIDA,
      sent_at: null,
      created_at: "2026-11-10T14:32:00Z",
      run_id: "00000000-0000-4000-8000-00000000b244",
      run: run("expired"),
    },
    {
      ...base,
      id: "b24-entrada",
      direction: "inbound",
      body: "Quero o link da aula",
      status: "received",
      sent_at: null,
      created_at: "2026-11-10T14:31:00Z",
      run_id: null,
      run: null,
    },
  ];
  const leituras: URLSearchParams[] = [];
  await page.route(/\/rest\/v1\/messages\?/, (route) => {
    leituras.push(new URL(route.request().url()).searchParams);
    return route.fulfill({ json: msgs });
  });
  await page.route(/\/rest\/v1\/rpc\/mark_conversation_read/, (route) =>
    route.fulfill({ json: null }),
  );
  await page.goto(`/inbox/${conversa}`);
  const fio = page.getByRole("list").filter({ hasText: "Quero o link da aula" });

  await test.step("a leitura pede run_id e o run embutido, sem select('*') nem owner_*", async () => {
    await expect(fio).toBeVisible({ timeout: 30_000 });
    const select = leituras.at(-1)!.get("select") ?? "";
    expect(select).toContain("run_id");
    expect(select).toContain("run:flow_runs!messages_run_fkey(status,waiting_until)");
    expect(select).not.toContain("*");
    expect(select).not.toContain("owner_");
  });

  await test.step("pending em espera, pending comum e as 2 falhas", async () => {
    await expect(fio.getByText(AGUARDANDO)).toHaveCount(1);
    await expect(
      fio.getByRole("listitem").filter({ hasText: espera.body }).getByText(AGUARDANDO),
    ).toBeVisible();
    // Sem run e com o run em outro status: "Enviando".
    await expect(fio.getByText("· Enviando")).toHaveCount(2);
    await expect(fio.getByText(ESPERA_VENCIDA)).toBeVisible();
    await expect(fio.getByText(ESPERA_PAUSADA)).toBeVisible();
    await claroEEscuro(page, foto, "caixa-b24-1-espera", fio);
  });

  await test.step("390 px", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.waitForTimeout(300);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await expect(fio.getByText(AGUARDANDO)).toBeVisible();
    await claroEEscuro(page, foto, "caixa-b24-2-390", fio);
    // O fio rola por trás do campo de resposta: o cartão em espera sai na própria captura.
    const cartaoEspera = fio.getByRole("listitem").filter({ hasText: espera.body });
    await cartaoEspera.scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "caixa-b24-2b-390-espera", cartaoEspera);
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("Realtime: a resposta da pessoa entra, a conversa relê e a espera vira Enviado", async () => {
    const antes = leituras.length;
    const resposta = {
      ...base,
      id: "b24-resposta",
      direction: "inbound",
      body: "Pode mandar!",
      status: "received",
      sent_at: null,
      created_at: "2026-11-10T14:40:00Z",
      run_id: null,
      run: null,
    };
    msgs = [
      resposta,
      { ...espera, status: "sent", sent_at: "2026-11-10T14:40:05Z", run: run("running") },
      ...msgs.slice(1),
    ];
    // O payload do Realtime não traz o run embutido: só a linha de messages.
    empurrar("messages", "INSERT", {
      id: resposta.id,
      workspace_id: WOLF_GESTAO,
      conversation_id: conversa,
      direction: "inbound",
      status: "received",
      created_at: resposta.created_at,
    });
    await expect.poll(() => leituras.length).toBeGreaterThan(antes);
    await expect(fio.getByText(AGUARDANDO)).toHaveCount(0);
    await expect(fio.getByRole("listitem").filter({ hasText: espera.body })).toContainText(
      "· Enviado",
    );
    await expect(fio.getByText("Pode mandar!")).toBeVisible();
    await expect(fio.getByText("· Enviando")).toHaveCount(2);
    await claroEEscuro(page, foto, "caixa-b24-3-enviada", fio);
  });
  expect(bloqueados).toEqual([]);
});

// #334: o UPDATE de messages pelo Realtime atualiza só aquela mensagem da conversa aberta (status, error_message e
// sent_at), sem reler; o run que a linha já tinha fica. A leitura simulada continua devolvendo o estado antigo: se o
// UPDATE relesse a conversa, a linha voltaria.
test("caixa B24: UPDATE pelo Realtime muda só aquela mensagem, sem reler a conversa", async ({
  page,
}, testInfo) => {
  test.setTimeout(150_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  const empurrar = realtimeFalsoCaixa(page);
  await entrar(page);
  const conversa = await conversaDeTeste(page);

  const base = { attachments: [], media_type: null, sent_by: null, error_message: null };
  const espera = {
    ...base,
    id: "b24u-espera",
    direction: "outbound",
    body: "Assim que você responder, te mando o link da aula.",
    status: "pending",
    sent_at: null,
    created_at: "2026-11-10T14:36:00Z",
    run_id: "00000000-0000-4000-8000-00000000b251",
    run: { status: "waiting_input", waiting_until: "2026-11-17T14:30:00Z" },
  };
  const comum = {
    ...base,
    id: "b24u-comum",
    direction: "outbound",
    body: "Só um instante.",
    status: "pending",
    sent_at: null,
    created_at: "2026-11-10T14:35:00Z",
    run_id: null,
    run: null,
  };
  const entrada = {
    ...base,
    id: "b24u-entrada",
    direction: "inbound",
    body: "Quero o link da aula",
    status: "received",
    sent_at: null,
    created_at: "2026-11-10T14:31:00Z",
    run_id: null,
    run: null,
  };
  let leituras = 0;
  await page.route(/\/rest\/v1\/messages\?/, (route) => {
    leituras += 1;
    return route.fulfill({ json: [espera, comum, entrada] });
  });
  await page.route(/\/rest\/v1\/rpc\/mark_conversation_read/, (route) =>
    route.fulfill({ json: null }),
  );
  await page.goto(`/inbox/${conversa}`);
  const fio = page.getByRole("list").filter({ hasText: "Quero o link da aula" });
  await expect(fio.getByText(AGUARDANDO)).toHaveCount(1, { timeout: 30_000 });
  await expect(fio.getByText("· Enviando")).toHaveCount(1);
  const linha = (body: string) => fio.getByRole("listitem").filter({ hasText: body });
  const mudar = (record: Record<string, unknown>) =>
    empurrar("messages", "UPDATE", {
      workspace_id: WOLF_GESTAO,
      conversation_id: conversa,
      ...record,
    });

  await test.step("o canal escuta o UPDATE de messages com o filtro do workspace", async () => {
    await expect
      .poll(() => empurrar.assinaturas.filter((a) => a.table === "messages").map((a) => a.event))
      .toEqual(expect.arrayContaining(["INSERT", "UPDATE"]));
    const doUpdate = empurrar.assinaturas.find(
      (a) => a.table === "messages" && a.event === "UPDATE",
    );
    expect(doUpdate?.filter).toBe(`workspace_id=eq.${WOLF_GESTAO}`);
    // Nenhuma outra tabela entrou no canal da caixa.
    expect(
      [...new Set(empurrar.assinaturas.map((a) => `${a.table}:${a.event}`))].filter((t) =>
        t.startsWith("messages:"),
      ),
    ).toEqual(["messages:INSERT", "messages:UPDATE"]);
  });
  // Espera a leitura do SUBSCRIBED (onReconectar) assentar antes de contar.
  await page.waitForTimeout(1_500);
  const lidas = leituras;

  await test.step("pending em espera vira sent: Enviado, sem mensagem nova e sem releitura", async () => {
    mudar({ id: espera.id, status: "sent", sent_at: "2026-11-10T14:40:05Z", error_message: null });
    await expect(linha(espera.body)).toContainText("· Enviado");
    await expect(fio.getByText(AGUARDANDO)).toHaveCount(0);
    await expect(fio.getByRole("listitem")).toHaveCount(3);
    await claroEEscuro(page, foto, "caixa-b24-4-update-enviada", fio);
  });

  await test.step("pending vira failed: o error_message como veio", async () => {
    mudar({
      id: comum.id,
      status: "failed",
      sent_at: null,
      error_message: "O contato não aceita mensagens desta conta agora.",
    });
    await expect(linha(comum.body)).toContainText(
      "O contato não aceita mensagens desta conta agora.",
    );
    await expect(fio.getByText("· Enviando")).toHaveCount(0);
    await claroEEscuro(page, foto, "caixa-b24-5-update-falhou", fio);
  });

  await test.step("UPDATE de outra conversa não mexe na aberta", async () => {
    empurrar("messages", "UPDATE", {
      id: entrada.id,
      workspace_id: WOLF_GESTAO,
      conversation_id: "00000000-0000-4000-8000-0000000000c9",
      status: "failed",
      error_message: "Texto de outra conversa.",
    });
    await page.waitForTimeout(1_000);
    await expect(fio.getByText("Texto de outra conversa.")).toHaveCount(0);
    await expect(linha(entrada.body)).not.toContainText("Não foi entregue.");
  });

  await page.waitForTimeout(1_000);
  expect(leituras, "nenhuma releitura de messages por UPDATE").toBe(lidas);
  expect(bloqueados).toEqual([]);
});

// Prova b do grant da B24a com sessão real (login do front no Wolf Gestão, só leitura): a leitura com run_id e o run
// embutido sai sem 42501. Nada de texto de conversa na saída nem captura (#329): só contagens e status.
test("caixa real: mensagens com run_id e o run embutido, sem erro de permissão", async ({
  page,
}) => {
  test.setTimeout(90_000);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const conversa = await conversaDeTeste(page);
  const r = await page.evaluate(
    async ({ ws, id }) => {
      const api = await import("/src/lib/api.ts");
      const { supabase } = await import("/src/lib/supabase.ts");
      let daConversa: { total: number; comRun: number; chaves: boolean } | { erro: string };
      try {
        const lista = await api.listMessages(ws, id);
        daConversa = {
          total: lista.length,
          comRun: lista.filter((m) => m.run_id !== null).length,
          chaves: lista.every((m) => "run_id" in m && "run" in m),
        };
      } catch (e) {
        daConversa = { erro: (e as { code?: string }).code ?? "sem código" };
      }
      // As do workspace com run: confere que o run embutido vem pela FK (status), sem o corpo da mensagem.
      const { data, error } = await supabase
        .from("messages")
        .select("id, run_id, run:flow_runs!messages_run_fkey(status)")
        .eq("workspace_id", ws)
        .not("run_id", "is", null)
        .limit(3);
      return {
        daConversa,
        doWorkspace: error
          ? { erro: error.code }
          : {
              linhas: data.length,
              todasComRunId: data.every((m) => typeof m.run_id === "string"),
              status: data.map((m) => m.run?.status ?? null),
            },
      };
    },
    { ws: WOLF_GESTAO, id: conversa },
  );
  console.log(`B24a real: ${JSON.stringify(r)}`);
  expect(r.daConversa).not.toHaveProperty("erro");
  expect(r.daConversa).toMatchObject({ chaves: true });
  expect(r.doWorkspace).not.toHaveProperty("erro");
  expect(r.doWorkspace).toMatchObject({ linhas: 3, todasComRunId: true });
  expect(
    (r.doWorkspace as { status: (string | null)[] }).status.every((s) => typeof s === "string"),
  ).toBe(true);
  expect(bloqueados).toEqual([]);
});

test("contatos: Importar CSV e prévia de 10 linhas", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);

  const linhas = Array.from({ length: 12 }, (_, i) => [
    `pessoa${i + 1}@exemplo.com.br`,
    `Pessoa ${i + 1}`,
  ]);
  await page.route(/\/functions\/v1\/mw-contact-import\/preview/, async (route) => {
    const corpo = route.request().postDataBuffer()?.toString("utf8") ?? "";
    if (!corpo.includes('name="mapping"')) {
      return route.fulfill({
        json: { headers: ["email", "nome"], total_rows: 12, sample: linhas.slice(0, 5) },
      });
    }
    return route.fulfill({
      json: {
        import_id: "00000000-0000-4000-8000-0000000000c1",
        headers: ["email", "nome"],
        total_rows: 12,
        valid: 12,
        invalid: {},
        warnings: {},
        // A Edge devolve 10 linhas de prévia (SAMPLE_SIZE do mw-contact-import).
        sample: linhas
          .slice(0, 10)
          .map(([email, name], i) => ({ line: i + 2, ignored: null, email, name })),
      },
    });
  });

  await page.goto("/contacts");
  const importar = page.getByRole("button", { name: "Importar CSV" }).first();
  await expect(importar).toBeVisible({ timeout: 30_000 });
  // A lista é a real do Wolf Gestão (contacts_list não é simulada neste teste): sai coberta.
  await claroEEscuro(page, foto, "contatos-1-botao", undefined, [
    page.getByRole("list", { name: "Contatos" }),
  ]);
  await importar.click();
  await page.locator('input[type="file"]').setInputFiles({
    name: "contatos.csv",
    mimeType: "text/csv",
    buffer: Buffer.from(["email,nome", ...linhas.map((l) => l.join(","))].join("\n")),
  });
  // Com os cabeçalhos lidos, a tela já passa ao passo das colunas.
  await page.getByRole("button", { name: /^E-mail:/ }).click();
  await page.getByRole("menuitemradio", { name: "email" }).click();
  await expect(page.getByText("Como as 10 primeiras linhas entram")).toBeVisible({
    timeout: 20_000,
  });
  await expect(page.getByRole("row").filter({ hasText: "@exemplo.com.br" })).toHaveCount(10);
  await claroEEscuro(page, foto, "contatos-2-previa-10");
  expect(bloqueados).toEqual([]);
});

test("contatos: 30 por página pelo next_cursor, vazio = acabou", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);

  // Real, só leitura: a primeira página do Wolf Gestão tem até 30 contatos.
  const real = await page.evaluate(async (ws) => {
    const api = await import("/src/lib/api.ts");
    const p = await api.contactsList(ws);
    return { itens: p.items.length, temProxima: p.next_cursor !== null };
  }, WOLF_GESTAO);
  console.log(`contacts_list real: ${real.itens} itens, próxima página: ${real.temProxima}`);
  expect(real.itens).toBeLessThanOrEqual(30);

  const contato = (i: number) => ({
    id: `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`,
    name: `Contato ${i}`,
    first_name: `Contato`,
    username: null,
    avatar_url: null,
    email: `contato${i}@exemplo.com.br`,
    phone: null,
    instagram_username: null,
    channels: ["email"],
    tags: [],
    email_status: "consented",
    email_suppression_reason: null,
    origin: "import",
    created_at: "2026-10-21T12:00:00Z",
  });
  const cursores: (string | null)[] = [];
  await page.route(/\/rest\/v1\/rpc\/contacts_list/, (route) => {
    const corpo = (route.request().postDataJSON() ?? {}) as { p_cursor?: string };
    cursores.push(corpo.p_cursor ?? null);
    return corpo.p_cursor === "pagina-2"
      ? route.fulfill({
          json: { items: Array.from({ length: 5 }, (_, i) => contato(31 + i)), next_cursor: "" },
        })
      : route.fulfill({
          json: {
            items: Array.from({ length: 30 }, (_, i) => contato(i + 1)),
            next_cursor: "pagina-2",
          },
        });
  });

  await page.goto("/contacts");
  const lista = page.getByRole("list", { name: "Contatos" });
  await expect(lista.locator(":scope > li")).toHaveCount(30, { timeout: 30_000 });
  const mais = page.getByRole("button", { name: "Carregar mais" });
  await expect(mais).toBeVisible();
  await claroEEscuro(page, foto, "contatos-3-pagina-1");
  await mais.click();
  await expect(lista.locator(":scope > li")).toHaveCount(35);
  // next_cursor "" = acabou: o "Carregar mais" some.
  await expect(mais).toHaveCount(0);
  expect(cursores).toEqual([null, "pagina-2"]);
  await lista.locator(":scope > li").last().scrollIntoViewIfNeeded();
  await claroEEscuro(page, foto, "contatos-4-fim");
  expect(bloqueados).toEqual([]);
});

test("contatos: sem a situação do e-mail; e-mail a revisar com a dica e o Confirmar e-mail", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);

  const REVISAR = "00000000-0000-4000-8000-0000000000d1";
  const contato = (id: string, nome: string, email: string, status: string) => ({
    id,
    name: nome,
    first_name: nome.split(" ")[0],
    username: null,
    avatar_url: null,
    email,
    phone: "+55 11 91234-5678",
    instagram_username: null,
    channels: ["email", "whatsapp"],
    tags: [],
    email_status: status,
    email_suppression_reason: null,
    origin: "import",
    created_at: "2026-10-21T12:00:00Z",
  });
  const lista = [
    contato(REVISAR, "Marina Lopes", "marina@exemplo.com.br", "phone_link_review"),
    contato(
      "00000000-0000-4000-8000-0000000000d2",
      "Paulo Reis",
      "paulo@exemplo.com.br",
      "consented",
    ),
  ];
  const pedidos: Record<string, unknown>[] = [];
  await page.route(/\/rest\/v1\/rpc\/contacts_list/, (route) => {
    const corpo = (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
    pedidos.push(corpo);
    // A releitura depois de confirmar busca pelo e-mail e já vem confirmada.
    if (corpo["p_search"] === "marina@exemplo.com.br") {
      return route.fulfill({
        json: { items: [{ ...lista[0], email_status: "consented" }], next_cursor: null },
      });
    }
    return route.fulfill({ json: { items: lista, next_cursor: null } });
  });
  const confirmados: unknown[] = [];
  // Com erroConfirmar, a RPC responde o erro; sem ele, confirma.
  let erroConfirmar: { status: number; code: string; message: string } | null = null;
  await page.route(/\/rest\/v1\/rpc\/contact_email_review_confirm/, (route) => {
    confirmados.push(route.request().postDataJSON());
    if (erroConfirmar) {
      const { status, code, message } = erroConfirmar;
      return route.fulfill({ status, json: { code, message, details: null, hint: null } });
    }
    return route.fulfill({ json: true });
  });

  await page.goto("/contacts");
  const linhas = page.getByRole("list", { name: "Contatos" }).locator(":scope > li");
  await expect(linhas).toHaveCount(2, { timeout: 30_000 });

  // Sem a coluna e sem o filtro da situação do e-mail; a lista é pedida sem p_email_status.
  await expect(page.getByText("situação do e-mail", { exact: true })).toHaveCount(0);
  await expect(page.getByRole("button", { name: /Situação do e-mail/ })).toHaveCount(0);
  await expect(page.getByText("Autorizou e-mails")).toHaveCount(0);
  expect(pedidos.length).toBeGreaterThan(0);
  for (const p of pedidos) expect(p).not.toHaveProperty("p_email_status");

  // Contato a revisar: a etiqueta com a dica e o botão, embaixo do e-mail.
  const marina = linhas.filter({ hasText: "Marina Lopes" });
  const etiqueta = marina.getByRole("button", { name: /^E-mail a revisar\s*, ver o que fazer$/ });
  await expect(etiqueta).toBeVisible();
  await expect(linhas.filter({ hasText: "Paulo Reis" }).getByText("E-mail a revisar")).toHaveCount(
    0,
  );
  await etiqueta.click();
  await expect(
    page.getByText("Confirme que é da mesma pessoa para ele entrar nas campanhas.", {
      exact: false,
    }),
  ).toBeVisible();
  await page.keyboard.press("Escape");
  // A captura espera a dica terminar de fechar.
  await expect(
    page.getByText("Confirme que é da mesma pessoa para ele entrar nas campanhas.", {
      exact: false,
    }),
  ).toHaveCount(0);
  await claroEEscuro(page, foto, "contatos-5-sem-situacao");

  // Erros da confirmação: 22023 com o motivo do banco, 42501 e P0002 com o texto padrão. A linha fica e a página não
  // cai.
  for (const [status, code, message, esperado] of [
    [
      400,
      "22023",
      "E-mail já confirmado por outro usuário",
      "E-mail já confirmado por outro usuário",
    ],
    [403, "42501", "texto do banco que não aparece", "Você não tem permissão para isso."],
    [404, "P0002", "texto do banco que não aparece", "Não encontrado."],
  ] as const) {
    await test.step(`Confirmar e-mail com ${code}`, async () => {
      erroConfirmar = { status, code, message };
      await marina.getByRole("button", { name: "Confirmar e-mail" }).click();
      await expect(page.getByRole("alert")).toHaveText(esperado, { timeout: 30_000 });
      await expect(page.getByText("texto do banco que não aparece")).toHaveCount(0);
      await expect(linhas).toHaveCount(2);
      await expect(marina.getByRole("button", { name: "Confirmar e-mail" })).toBeVisible();
      await expect(page.getByRole("heading", { level: 1 })).toContainText("contatos");
    });
  }
  await claroEEscuro(page, foto, "contatos-7-erro-confirmar");
  erroConfirmar = null;
  confirmados.length = 0;

  await marina.getByRole("button", { name: "Confirmar e-mail" }).click();
  await expect(
    page
      .getByRole("status")
      .filter({ hasText: "E-mail confirmado. O contato já pode entrar nas campanhas." }),
  ).toBeVisible({ timeout: 30_000 });
  expect(confirmados).toEqual([{ p_workspace_id: WOLF_GESTAO, p_contact_id: REVISAR }]);
  await expect(marina.getByRole("button", { name: "Confirmar e-mail" })).toHaveCount(0);

  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto("/contacts");
  await expect(linhas).toHaveCount(2, { timeout: 30_000 });
  await expect(marina.getByRole("button", { name: "Confirmar e-mail" })).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(
    true,
  );
  await claroEEscuro(page, foto, "contatos-6-390");
  expect(bloqueados).toEqual([]);
});

test("contatos: abas por canal, cursor novo a cada filtro, vazios, 22023 e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);

  type Pedido = {
    p_channel?: string | null;
    p_cursor?: string;
    p_search?: string;
    p_tag_ids?: string[];
  };
  const pedidos: Pedido[] = [];
  // "lista": 30 na primeira página e 5 na segunda, com um cursor que diz de qual filtro veio; "vazio" e "erro" para os
  // estados da tela.
  let modo: "lista" | "vazio" | "erro" = "lista";
  const chave = (p: Pedido) =>
    `${p.p_channel ?? "todos"}|${p.p_search ?? ""}|${(p.p_tag_ids ?? []).join(",")}`;
  let n = 0;
  const contato = (canal: string) => {
    n += 1;
    return {
      id: `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`,
      name: `Contato ${n}`,
      first_name: "Contato",
      username: null,
      avatar_url: null,
      email: canal === "email" ? `contato${n}@exemplo.com.br` : null,
      phone: canal === "whatsapp" ? "+55 11 91234-5678" : null,
      instagram_username: canal === "instagram" ? `contato${n}` : null,
      channels: [canal],
      tags: [],
      email_status: "consented",
      email_suppression_reason: null,
      origin: canal === "email" ? "import" : canal,
      created_at: "2026-10-21T12:00:00Z",
    };
  };
  await page.route(/\/rest\/v1\/rpc\/contacts_list/, (route) => {
    const p = (route.request().postDataJSON() ?? {}) as Pedido;
    pedidos.push(p);
    if (modo === "erro") {
      return route.fulfill({
        status: 400,
        json: { code: "22023", message: "Canal inválido.", details: null, hint: null },
      });
    }
    if (modo === "vazio") return route.fulfill({ json: { items: [], next_cursor: null } });
    const canal = p.p_channel ?? "email";
    return p.p_cursor
      ? route.fulfill({
          json: { items: Array.from({ length: 5 }, () => contato(canal)), next_cursor: "" },
        })
      : route.fulfill({
          json: {
            items: Array.from({ length: 30 }, () => contato(canal)),
            next_cursor: `cursor:${chave(p)}`,
          },
        });
  });
  const TAG = {
    id: "00000000-0000-4000-8000-0000000000a7",
    name: "Turma 7",
    created_at: "2026-10-21T12:00:00Z",
  };
  await page.route(/\/rest\/v1\/tags\?/, (route) => route.fulfill({ json: [TAG] }));

  const aba = (nome: string) => page.getByRole("tab", { name: nome, exact: true });
  const linhas = page.getByRole("list", { name: "Contatos" }).locator(":scope > li");
  const mais = page.getByRole("button", { name: "Carregar mais" });
  const ultimo = () => pedidos[pedidos.length - 1]!;

  await page.goto("/contacts");
  await expect(linhas).toHaveCount(30, { timeout: 30_000 });

  await test.step("cada aba manda o p_channel certo; Todos manda null", async () => {
    await expect(page.getByRole("tablist", { name: "Canal" })).toBeVisible();
    await expect(aba("Todos")).toHaveAttribute("aria-selected", "true");
    expect(ultimo()).toHaveProperty("p_channel", null);
    for (const [nome, canal] of [
      ["Instagram", "instagram"],
      ["WhatsApp", "whatsapp"],
      ["E-mail", "email"],
      ["Todos", null],
    ] as const) {
      await aba(nome).click();
      await expect(aba(nome)).toHaveAttribute("aria-selected", "true");
      await expect(page.getByRole("tab", { selected: true })).toHaveCount(1);
      await expect.poll(() => ultimo().p_channel).toBe(canal);
      await expect(linhas).toHaveCount(30, { timeout: 30_000 });
    }
    // Teclado: a seta passa para a próxima aba e já filtra.
    await aba("Todos").focus();
    await page.keyboard.press("ArrowRight");
    await expect(aba("Instagram")).toHaveAttribute("aria-selected", "true");
    await expect(aba("Todos")).toHaveAttribute("aria-selected", "false");
    await expect(aba("Instagram")).toBeFocused();
    await expect.poll(() => ultimo().p_channel).toBe("instagram");
    await expect(linhas).toHaveCount(30, { timeout: 30_000 });
    await claroEEscuro(page, foto, "contatos-abas-1-instagram");
    // #322: o indicador agora vem do ui/tabs.tsx; mínimos medidos nos dois temas.
    const medidas = await conferirAbas(page, page.getByRole("tablist", { name: "Canal" }));
    console.log("abas de Contatos", JSON.stringify(medidas));
    await aba("Todos").click();
    await expect(linhas).toHaveCount(30, { timeout: 30_000 });
  });

  await test.step("na página 2, aba, busca e tag saem sem cursor e o próximo usa o cursor novo", async () => {
    await mais.click();
    await expect(linhas).toHaveCount(35);
    expect(ultimo().p_cursor).toBe("cursor:todos||");

    const trocar = async (acao: () => Promise<void>, esperado: string) => {
      const antes = pedidos.length;
      await acao();
      await expect.poll(() => pedidos.length).toBeGreaterThan(antes);
      const novo = ultimo();
      expect(novo).not.toHaveProperty("p_cursor");
      expect(chave(novo)).toBe(esperado);
      await expect(linhas).toHaveCount(30, { timeout: 30_000 });
      await mais.click();
      await expect(linhas).toHaveCount(35);
      expect(ultimo().p_cursor).toBe(`cursor:${esperado}`);
    };
    await trocar(() => aba("WhatsApp").click(), "whatsapp||");
    await trocar(
      () =>
        page
          .getByRole("searchbox", { name: "Buscar contato por nome, e-mail ou telefone" })
          .fill("ana"),
      "whatsapp|ana|",
    );
    await trocar(async () => {
      await page.getByRole("button", { name: "Adicionar tags" }).click();
      await page.getByRole("option", { name: "Turma 7" }).click();
      await page.keyboard.press("Escape");
    }, `whatsapp|ana|${TAG.id}`);
    // Todo pedido levou p_channel, nunca "".
    for (const p of pedidos) {
      expect(p).toHaveProperty("p_channel");
      expect([null, "instagram", "whatsapp", "email"]).toContain(p.p_channel);
    }
    await page.getByRole("button", { name: "Limpar filtros" }).click();
    await expect(linhas).toHaveCount(30, { timeout: 30_000 });
  });

  await test.step("vazio de cada aba com texto e destino", async () => {
    modo = "vazio";
    for (const [nome, texto, acao, destino] of [
      [
        "Instagram",
        "Nenhum contato do Instagram. Conecte uma conta em Canais.",
        "Ir para Canais",
        "/settings/channels",
      ],
      [
        "WhatsApp",
        "Nenhum contato do WhatsApp ainda. Eles aparecem quando alguém entra ou sai dos grupos ou conversa com o número no privado.",
        "Ir para Grupos",
        "/groups",
      ],
      ["E-mail", "Nenhum contato com e-mail. Importe um CSV.", "Importar CSV", null],
      ["Todos", "Nenhum contato ainda.", "Importar CSV", null],
    ] as const) {
      await aba(nome).click();
      const painel = page.getByRole("tabpanel", { name: nome });
      await expect(painel.getByText(texto, { exact: true })).toBeVisible({ timeout: 30_000 });
      if (destino) {
        await expect(painel.getByRole("link", { name: acao })).toHaveAttribute("href", destino);
      } else {
        await expect(painel.getByRole("button", { name: acao })).toBeVisible();
      }
      if (nome === "WhatsApp") await claroEEscuro(page, foto, "contatos-abas-2-vazio-whatsapp");
    }
  });

  await test.step("22023 com a message do banco, sem tirar as abas", async () => {
    modo = "erro";
    await aba("E-mail").click();
    const alerta = page.getByRole("alert").filter({ hasText: "Canal inválido." });
    await expect(alerta).toBeVisible({ timeout: 30_000 });
    await expect(alerta.getByRole("button", { name: "Tentar de novo" })).toBeVisible();
    await expect(page.getByRole("tablist", { name: "Canal" })).toBeVisible();
    await expect(aba("E-mail")).toHaveAttribute("aria-selected", "true");
    await claroEEscuro(page, foto, "contatos-abas-3-erro-22023");
    modo = "lista";
    await alerta.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(linhas).toHaveCount(30, { timeout: 30_000 });
  });

  await test.step("390 px", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect(page.getByRole("tablist", { name: "Canal" })).toBeVisible();
    for (const nome of ["Todos", "Instagram", "WhatsApp", "E-mail"])
      await expect(aba(nome)).toBeVisible();
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "contatos-abas-4-390");
  });
  expect(bloqueados).toEqual([]);
});

test("descadastro: textos novos", async ({ page }, testInfo) => {
  test.setTimeout(60_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const fotos = async (nome: string) => {
    // A página pública segue o tema do sistema: espera a classe .dark entrar e sair antes de cada captura.
    await page.emulateMedia({ colorScheme: "light" });
    await expect(page.locator(".dark")).toHaveCount(0);
    await page.screenshot({ path: foto(`${nome}-claro`) });
    await page.emulateMedia({ colorScheme: "dark" });
    await expect(page.locator(".dark")).toHaveCount(1);
    await page.screenshot({ path: foto(`${nome}-escuro`) });
    await page.emulateMedia({ colorScheme: "light" });
  };

  await page.goto("/descadastro");
  await expect(page.getByText("Link inválido.", { exact: true })).toBeVisible({ timeout: 30_000 });
  await fotos("descadastro-1-invalido");

  await page.route(/\/functions\/v1\/mw-email-unsubscribe/, (route) =>
    route.fulfill({ json: { resultado: "ok", from_name: "Wolf Gestão" } }),
  );
  await page.goto("/descadastro?t=token-de-teste");
  const botao = page.getByRole("button", { name: "Descadastrar" });
  await expect(botao).toBeEnabled({ timeout: 30_000 });
  await botao.click();
  await expect(page.getByText("Você não receberá mais e-mails de Wolf Gestão.")).toBeVisible();
  await fotos("descadastro-2-feito");
});

// Menu (03-FLUXO › Navegação): sem a seção "Em breve" nem o item "IA", no desktop e na gaveta a 390 px. Sem "Manual de
// disparos" desde a B18e (whatsapp-5): o endereço antigo cai na página de não encontrada.
const ITENS_MENU = [
  "Painel",
  "Fluxos",
  "Caixa de entrada",
  "Contatos",
  "Grupos",
  "Grupos automáticos",
  "Campanhas",
  "Resultados",
  "Modelos",
  "Campanhas",
  "Canais",
  "Tags",
  "E-mail",
  "Falhas",
  "UTM automática",
  // B38: o entrar daqui responde como equipe Wolf, que vê "Empresa" no fim de Configurações.
  "Empresa",
];
// Captura do menu em claro e escuro: espera a transição do tema e cobre o rodapé (e-mail da sessão).
async function menuClaroEEscuro(
  page: Page,
  foto: (n: string) => string,
  nome: string,
  alvo?: Locator,
) {
  for (const tema of ["claro", "escuro"]) {
    await page.evaluate((escuro) => {
      document.documentElement.classList.toggle("dark", escuro);
      return Promise.all(
        document
          .getAnimations()
          .filter((a) => a.effect?.getTiming().iterations !== Infinity)
          .map((a) => a.finished.catch(() => null)),
      ).then(() => null);
    }, tema === "escuro");
    await page.waitForTimeout(400);
    const opcoes = { path: foto(`${nome}-${tema}`), mask: [rodape(page)] };
    await (alvo ? alvo.screenshot(opcoes) : page.screenshot(opcoes));
  }
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
}
async function semEmBreve(menu: Locator) {
  await expect(menu.getByRole("link")).toHaveText(ITENS_MENU, { timeout: 30_000 });
  await expect(menu.getByText("Em breve")).toHaveCount(0);
  await expect(menu.getByText("IA", { exact: true })).toHaveCount(0);
}

test("menu: sem Em breve nem IA no desktop e na gaveta a 390 px", async ({ page }, testInfo) => {
  test.setTimeout(90_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  // Contatos com dado simulado (contacts_list pelo mock): atrás da gaveta, nenhum contato real aparece.
  const simulado = (i: number) => ({
    id: `00000000-0000-4000-8000-${String(900 + i).padStart(12, "0")}`,
    name: `Contato simulado ${i}`,
    first_name: "Contato",
    username: null,
    avatar_url: null,
    email: `simulado${i}@exemplo.com.br`,
    phone: null,
    instagram_username: null,
    channels: ["email"],
    tags: [],
    email_status: "consented",
    email_suppression_reason: null,
    origin: "import",
    created_at: "2026-10-21T12:00:00Z",
  });
  await page.route(/\/rest\/v1\/rpc\/contacts_list/, (route) =>
    route.fulfill({ json: { items: [1, 2, 3].map(simulado), next_cursor: "" } }),
  );
  await page.goto("/contacts");
  await expect(page.getByText("Contato simulado 1").first()).toBeVisible({ timeout: 30_000 });

  await test.step("desktop", async () => {
    const menu = page.getByRole("navigation", { name: "Principal" });
    await semEmBreve(menu);
    await menuClaroEEscuro(page, foto, "menu-1-desktop", page.locator("aside").first());
  });

  await test.step("gaveta a 390 px", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.getByRole("button", { name: "Abrir menu" }).click();
    const gaveta = page.getByRole("dialog", { name: "Menu" });
    // A gaveta entra deslizando: a captura espera a animação acabar.
    await gaveta.evaluate((el) =>
      Promise.all(el.getAnimations({ subtree: true }).map((a) => a.finished)),
    );
    await semEmBreve(gaveta.getByRole("navigation", { name: "Principal" }));
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await menuClaroEEscuro(page, foto, "menu-2-gaveta-390");
  });

  await test.step("/settings/launch-manual: a página de não encontrada", async () => {
    await page.goto("/settings/launch-manual");
    await expect(
      page.getByRole("heading", { level: 1, name: "Página não encontrada." }),
    ).toBeVisible({ timeout: 30_000 });
  });
  expect(bloqueados).toEqual([]);
});

// Teste geral de 23/11: o nome do contato na lista de Contatos (nomeContato, o mesmo do painel e da caixa): o nome;
// senão o @ do Instagram; senão "telefone final 1234" (nunca o número inteiro no nome); senão "Contato sem nome".
test("contatos: nome, @ do Instagram, telefone final e sem nada; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const TELEFONE = "+55 11 98765-4321";
  const contato = (i: number, extra: Record<string, unknown>) => ({
    id: `00000000-0000-4000-8000-0000000007${String(i).padStart(2, "0")}`,
    name: null,
    first_name: null,
    username: null,
    avatar_url: null,
    email: null,
    phone: null,
    instagram_username: null,
    channels: [],
    tags: [],
    email_status: "no_email",
    email_suppression_reason: null,
    origin: "unknown",
    created_at: "2026-11-23T12:00:00Z",
    ...extra,
  });
  const itens = [
    contato(1, { name: "Ana Teste", phone: TELEFONE, instagram_username: "ana.teste" }),
    contato(2, { instagram_username: "bia.teste", phone: TELEFONE, channels: ["instagram"] }),
    contato(3, { phone: TELEFONE, channels: ["whatsapp"], origin: "whatsapp" }),
    contato(4, {}),
  ];
  await page.route(/\/rest\/v1\/rpc\/contacts_list/, (route) =>
    route.fulfill({ json: { items: itens, next_cursor: "" } }),
  );
  await page.goto("/contacts");
  const nome = (i: number) => page.locator(`#contato-nome-${itens[i - 1]!.id}`);
  await expect(nome(1)).toHaveText("Ana Teste", { timeout: 30_000 });
  await expect(nome(2)).toHaveText("@bia.teste");
  await expect(nome(3)).toHaveText("telefone final 4321");
  await expect(nome(4)).toHaveText("Contato sem nome");
  // O número inteiro nunca vira nome (nem iniciais do avatar): só a coluna de telefone o mostra.
  for (const i of [1, 2, 3, 4]) {
    await expect(nome(i)).not.toContainText("98765");
  }
  const cobrir = [
    page.locator('[id^="contato-nome-"]'),
    page.getByText(TELEFONE, { exact: true }),
    page.getByRole("list", { name: "Contatos" }).getByText(/^@/),
  ];
  await claroEEscuro(page, foto, "contatos-nome-1", undefined, cobrir);
  await page.setViewportSize({ width: 390, height: 844 });
  await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(
    true,
  );
  await claroEEscuro(page, foto, "contatos-nome-2-390", undefined, cobrir);
  expect(bloqueados).toEqual([]);
});
