import { expect, test, type Locator, type Page, type Route } from "@playwright/test";
import { gruposComBusca } from "./grupos-busca";

// Prova da B18c-2 ("Lançamento com live" no "Criar com IA" da lista de campanhas, whatsapp-5). Tudo simulado por
// page.route: o número, os grupos, a lista, o envio de arquivos (mw-flow-asset e a URL assinada), request_ai_wa_launch,
// a mw-flow-ai, a leitura de ai_flow_drafts e o relatório do editor. Nomes e números fictícios; nenhuma escrita chega ao banco. Claro, escuro e
// 390 px.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const CONTA = "00000000-0000-4000-8000-0000000000a1";
const CAMPANHA = "00000000-0000-4000-8000-0000000000c2";
const DRAFT = "00000000-0000-4000-8000-0000000000d2";
const NOME = "Lançamento: Curso de teste";
const FAIXA = "Campanha gerada por IA. Revise antes de agendar.";
const SEM_MANUAL = "Cadastre o manual de disparos antes de gerar a campanha.";
const NAO_CABE =
  "As mensagens não cabem nos dias e horários do lançamento. Revise as datas, os grupos ou o manual.";
const DEMORANDO =
  "A geração está demorando. Você pode fechar; a campanha aparece em rascunho quando ficar pronta.";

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
  await page.waitForTimeout(400);
  await page.screenshot({ path: foto(`${nome}-escuro`), mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await page.waitForTimeout(400);
}

const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});
const conta = {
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
};
const grupos = ["Turma de teste 1", "Turma de teste 2", "Turma de teste 3"].map((s, i) => ({
  id: `00000000-0000-4000-8000-00000000010${i}`,
  wa_account_id: CONTA,
  subject: s,
  size: 300 - i * 50,
  synced_at: "2026-10-20T12:00:00.000Z",
  created_at: new Date(Date.parse("2026-10-20T12:00:00.000Z") - i * 60_000).toISOString(),
}));
const assetId = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const plano = (vez: number) =>
  vez < 2
    ? null
    : vez < 3
      ? { etapa: "ficha_pronta", ficha: { produto: "Curso de teste" } }
      : {
          etapa: "fases",
          ficha: { produto: "Curso de teste" },
          fases: { aquecimento: [{}, {}, {}], antes_da_live: [{}, {}] },
          ...(vez >= 4 ? { retry: { fase: "antes_da_live" } } : {}),
        };

type Estado = {
  pedidos: Record<string, unknown>[];
  chutes: Record<string, unknown>[];
  leituras: number;
  reservas: Record<string, unknown>[];
  pedido: (c: Record<string, unknown>) => { status?: number; json: unknown };
  draft: (vez: number) => Record<string, unknown>;
  marcas: Record<string, unknown>[];
  // Leituras da lista do manual: desde a B18e (whatsapp-5) a tela não lê mais o manual.
  leiturasManual: number;
};

// Grupos automáticos simulados (B19c): um do número da campanha e um de outro número. A wa_rotation_list não traz o
// número; a tela lê cada um pela wa_rotation_get para filtrar.
const ROT_A = "00000000-0000-4000-8000-0000000000f1";
const ROT_B = "00000000-0000-4000-8000-0000000000f2";
const CONTA_2 = "00000000-0000-4000-8000-0000000000a2";
const rotacoesSimuladas = [
  { id: ROT_A, name_base: "MW teste Mentoria", wa_account_id: CONTA },
  { id: ROT_B, name_base: "MW teste Black", wa_account_id: CONTA_2 },
];
async function rotacoesNaPagina(page: Page) {
  await page.route(/\/rest\/v1\/rpc\/wa_rotation_list/, (route) =>
    route.fulfill({
      json: {
        items: rotacoesSimuladas.map((r) => ({
          id: r.id,
          name_base: r.name_base,
          status: "active",
          entry_code: "mwteste1",
          current_position: 1,
          grupos: 1,
          pessoas: 10,
          created_at: "2026-11-05T12:00:00.000Z",
        })),
      },
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_rotation_get/, (route) => {
    const id = (route.request().postDataJSON() as { p_id: string }).p_id;
    const r = rotacoesSimuladas.find((x) => x.id === id)!;
    return route.fulfill({
      json: {
        id: r.id,
        name_base: r.name_base,
        wa_account_id: r.wa_account_id,
        status: "active",
        entry_code: "mwteste1",
        grupos: [],
        cliques_pessoa_7d: 0,
        cliques_robo_7d: 0,
      },
    });
  });
}

async function simular(page: Page) {
  const s: Estado = {
    pedidos: [],
    chutes: [],
    leituras: 0,
    reservas: [],
    marcas: [],
    leiturasManual: 0,
    pedido: () => ({ json: DRAFT }),
    draft: (vez) => ({
      id: DRAFT,
      status: vez < 5 ? "running" : "done",
      error_message: null,
      ai_plan: plano(vez),
      wa_campaign_id: vez < 5 ? null : CAMPANHA,
    }),
  };
  await rotacoesNaPagina(page);
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) => route.fulfill({ json: [conta] }));
  await page.route(/\/rest\/v1\/wa_groups\?/, (route) => route.fulfill({ json: grupos }));
  // B43: a escolha e a busca de grupos vêm da wa_groups_search (a mesma lista).
  await gruposComBusca(page, () => grupos);
  await page.route(/\/rest\/v1\/wa_group_campaigns\?/, (route) => route.fulfill({ json: [] }));
  await page.route(/\/rest\/v1\/wa_group_campaign_steps\?/, (route) => route.fulfill({ json: [] }));
  await page.route(/\/rest\/v1\/rpc\/wa_launch_manuals_list/, (route) => {
    s.leiturasManual += 1;
    return route.fulfill({ json: [] });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_report/, (route) =>
    route.fulfill({
      json: {
        id: CAMPANHA,
        workspace_id: WOLF_GESTAO,
        wa_account_id: CONTA,
        name: NOME,
        group_ids: grupos.slice(0, 2).map((g) => g.id),
        status: "draft",
        draft_revision: 1,
        created_by: null,
        created_at: "2026-11-10T12:00:00.000Z",
        updated_at: "2026-11-10T12:00:00.000Z",
        steps: [],
      },
    }),
  );
  // Envio de arquivos: reserve devolve o asset e a URL assinada; o PUT e o confirm respondem 200.
  await page.route(/\/functions\/v1\/mw-flow-asset\/reserve/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    s.reservas.push(corpo(route));
    const id = assetId(s.reservas.length);
    return route.fulfill({
      json: { asset: { id }, upload: { path: `${WOLF_GESTAO}/${id}`, token: "token-de-teste" } },
    });
  });
  await page.route(/\/functions\/v1\/mw-flow-asset\/confirm/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    return route.fulfill({ json: { ok: true } });
  });
  await page.route(/\/storage\/v1\/object\/upload\/sign\//, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    return route.fulfill({ json: { Key: "ok" } });
  });
  await page.route(/\/rest\/v1\/rpc\/request_ai_wa_launch/, async (route) => {
    const c = corpo(route);
    s.pedidos.push(c);
    await new Promise((r) => setTimeout(r, 300));
    const r = s.pedido(c);
    return route.fulfill({ status: r.status ?? 200, json: r.json });
  });
  await page.route(/\/functions\/v1\/mw-flow-ai/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    s.chutes.push(corpo(route));
    return route.fulfill({ status: 202, json: { processado: false } });
  });
  await page.route(/\/rest\/v1\/ai_flow_drafts\?/, (route) => {
    const q = new URL(route.request().url()).searchParams;
    // A faixa do editor procura o draft done da campanha.
    if (q.get("wa_campaign_id")) {
      return route.fulfill({
        json: [
          {
            id: DRAFT,
            status: "done",
            error_message: null,
            page_status: null,
            wa_campaign_id: CAMPANHA,
          },
        ],
      });
    }
    s.leituras += 1;
    return route.fulfill({ json: [s.draft(s.leituras)] });
  });
  await page.route(/\/rest\/v1\/rpc\/set_ai_flow_draft_status/, (route) => {
    s.marcas.push(corpo(route));
    return route.fulfill({ json: true });
  });
  return s;
}

const janela = (page: Page) => page.getByRole("dialog", { name: "Lançamento com IA" });
const gerar = (page: Page) => janela(page).getByRole("button", { name: "Gerar", exact: true });
const etapaAtual = (page: Page) => janela(page).locator("li[aria-current=step]");

async function abrirJanela(page: Page) {
  await page.goto("/groups/campaigns");
  await page.getByRole("button", { name: "Criar com IA" }).click();
  await page.getByRole("button", { name: "Lançamento com live" }).click();
  await expect(janela(page)).toBeVisible({ timeout: 30_000 });
  await expect(janela(page).getByLabel("Turma de teste 1")).toBeVisible({ timeout: 30_000 });
}

// "AAAA-MM-DD" do dia no fuso do workspace (o mesmo que a tela usa), com `dias` a mais.
async function diaNoFuso(page: Page, dias: number) {
  return page.evaluate((d) => {
    const fuso = "America/Recife";
    const hoje = new Intl.DateTimeFormat("en-CA", { timeZone: fuso }).format(new Date());
    const x = new Date(`${hoje}T00:00:00Z`);
    x.setUTCDate(x.getUTCDate() + d);
    return x.toISOString().slice(0, 10);
  }, dias);
}

async function preencherObrigatorios(page: Page) {
  const j = janela(page);
  await j.getByLabel("Turma de teste 1").check();
  await j.getByLabel("Turma de teste 2").check();
  await j
    .getByLabel("Briefing")
    .fill("Live de lançamento do curso de teste, oferta para quem está no grupo.");
  await j.getByLabel("Dia em que o grupo foi criado").fill(await diaNoFuso(page, 0));
  await j.getByLabel("Dia da live").fill(await diaNoFuso(page, 10));
  await j.getByLabel("Hora da live").fill("20:00");
  await j.getByLabel("Link da live").fill("https://live.exemplo.com.br/aula");
  await j.getByRole("radio", { name: "Animado" }).click();
}

const arquivo = (name: string, mimeType: string, bytes: number) => ({
  name,
  mimeType,
  buffer: Buffer.alloc(bytes, 7),
});

test("B18c-2: validação de cada campo, limites de arquivo e envio simulado", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  await abrirJanela(page);
  const j = janela(page);

  await test.step("obrigatórios: cada campo diz o que falta", async () => {
    await gerar(page).click();
    await expect(j.getByText("Escolha de 1 a 50 grupos.")).toBeVisible();
    await expect(j.getByText("Escreva o briefing (até 8.000 caracteres).")).toBeVisible();
    await expect(
      j.getByText("Escolha o dia em que o grupo foi criado, até o dia da live."),
    ).toBeVisible();
    await expect(
      j.getByText("Escolha a live entre amanhã e daqui a 60 dias, com a hora."),
    ).toBeVisible();
    await expect(
      j.getByText("O link da live precisa começar com https://", { exact: false }),
    ).toBeVisible();
    await expect(j.getByText("America/Recife")).toBeVisible();
    await claroEEscuro(page, foto, "lancamento-erros");
  });

  await test.step("datas, links e fim da oferta", async () => {
    await preencherObrigatorios(page);
    await j.getByLabel("Dia da live").fill(await diaNoFuso(page, 0));
    await expect(
      j.getByText("Escolha a live entre amanhã e daqui a 60 dias, com a hora."),
    ).toBeVisible();
    await j.getByLabel("Dia da live").fill(await diaNoFuso(page, 61));
    await expect(
      j.getByText("Escolha a live entre amanhã e daqui a 60 dias, com a hora."),
    ).toBeVisible();
    await j.getByLabel("Dia da live").fill(await diaNoFuso(page, 10));
    await j.getByLabel("Dia em que o grupo foi criado").fill(await diaNoFuso(page, 11));
    await expect(
      j.getByText("Escolha o dia em que o grupo foi criado, até o dia da live."),
    ).toBeVisible();
    await j.getByLabel("Dia em que o grupo foi criado").fill(await diaNoFuso(page, 0));
    await j.getByLabel("Link da live").fill("http://live.exemplo.com.br");
    await expect(
      j.getByText("O link da live precisa começar com https://", { exact: false }),
    ).toBeVisible();
    await j.getByLabel("Link da live").fill("https://live.exemplo.com.br/aula");
    await j.getByLabel("Link da oferta").fill("loja.exemplo.com.br");
    await expect(
      j.getByText("O link da oferta precisa começar com https://", { exact: false }),
    ).toBeVisible();
    await j.getByLabel("Link da oferta").fill("https://loja.exemplo.com.br/oferta");
    await j.getByLabel("Dia do fim da oferta").fill(await diaNoFuso(page, 11));
    await expect(
      j.getByText("Preencha o dia e a hora do fim da oferta, ou deixe os dois vazios."),
    ).toBeVisible();
    await j.getByLabel("Hora do fim da oferta").fill("22:00");
    await j.getByLabel("Dia do fim da oferta").fill(await diaNoFuso(page, 9));
    await expect(
      j.getByText("O fim da oferta precisa ser depois do início da live."),
    ).toBeVisible();
    await j.getByLabel("Dia do fim da oferta").fill(await diaNoFuso(page, 11));
    await expect(j.getByText("O fim da oferta precisa ser depois do início da live.")).toHaveCount(
      0,
    );
    expect(s.pedidos).toHaveLength(0);
  });

  await test.step("transcrição: só .txt, .vtt ou .srt de até 1 MB, lida como texto", async () => {
    const entrada = j.locator('input[type=file][accept^=".txt"]');
    await entrada.setInputFiles(arquivo("aula.docx", "application/octet-stream", 100));
    await expect(
      j.getByText("Escolha um arquivo .txt, .vtt ou .srt de até 1 MB.", { exact: true }),
    ).toBeVisible();
    await entrada.setInputFiles(arquivo("aula.txt", "text/plain", 1_000_001));
    await expect(
      j.getByText("Escolha um arquivo .txt, .vtt ou .srt de até 1 MB.", { exact: true }),
    ).toBeVisible();
    await entrada.setInputFiles({
      name: "aula.srt",
      mimeType: "application/x-subrip",
      buffer: Buffer.from("1\n00:00:01,000 --> 00:00:03,000\nBoa noite, turma de teste.\n"),
    });
    await expect(j.getByLabel("Transcrição")).toHaveValue(/Boa noite, turma de teste\./);
    await expect(
      j.getByText("Escolha um arquivo .txt, .vtt ou .srt de até 1 MB.", { exact: true }),
    ).toHaveCount(0);
  });

  await test.step("PDF: só PDF de até 10 MB; envio com progresso pela mw-flow-asset", async () => {
    const entrada = j.locator('input[type=file][accept="application/pdf"]');
    await entrada.setInputFiles(arquivo("material.png", "image/png", 100));
    await expect(j.getByText("Escolha um PDF de até 10 MB.")).toBeVisible();
    await entrada.setInputFiles(arquivo("material.pdf", "application/pdf", 10_000_001));
    await expect(j.getByText("Escolha um PDF de até 10 MB.")).toBeVisible();
    expect(s.reservas).toHaveLength(0);
    await entrada.setInputFiles(arquivo("material.pdf", "application/pdf", 2_000));
    await expect(j.getByRole("button", { name: "Remover material.pdf" })).toBeVisible({
      timeout: 20_000,
    });
    expect(s.reservas[0]).toMatchObject({
      kind: "file",
      mime: "application/pdf",
      size_bytes: 2_000,
    });
  });

  await test.step("mídias: tipo e tamanho, até 20, descrição de 1 a 200", async () => {
    const entrada = j.locator("input[type=file][multiple]");
    await entrada.setInputFiles(arquivo("planilha.pdf", "application/pdf", 100));
    await expect(
      j.getByText("planilha.pdf: A imagem pode ter até 8 MB", { exact: false }),
    ).toBeVisible();
    await entrada.setInputFiles(arquivo("foto-grande.png", "image/png", 8_000_001));
    await expect(
      j.getByText("foto-grande.png: A imagem pode ter até 8 MB", { exact: false }),
    ).toBeVisible();
    await entrada.setInputFiles([
      arquivo("foto-1.png", "image/png", 300),
      arquivo("video-1.mp4", "video/mp4", 400),
    ]);
    await expect(j.getByLabel("Descrição de foto-1.png")).toBeVisible({ timeout: 20_000 });
    await expect(j.getByLabel("Descrição de video-1.mp4")).toBeVisible({ timeout: 20_000 });
    await gerar(page).click();
    await expect(j.getByText("Descreva a mídia em 1 a 200 caracteres.").first()).toBeVisible();
    await expect(j.getByText("Descreva cada mídia em 1 a 200 caracteres.")).toBeVisible();
    await j.getByLabel("Descrição de foto-1.png").fill("Capa do curso de teste");
    await j.getByLabel("Descrição de video-1.mp4").fill("x".repeat(201));
    await gerar(page).click();
    await expect(j.getByText("Descreva cada mídia em 1 a 200 caracteres.")).toBeVisible();
    expect(s.pedidos).toHaveLength(0);

    // 19 a mais passam do teto de 20 (já há 2): entram 18 e o aviso aparece.
    await entrada.setInputFiles(
      Array.from({ length: 19 }, (_, i) => arquivo(`extra-${i + 1}.png`, "image/png", 50 + i)),
    );
    await expect(j.getByText("Escolha até 20 mídias.")).toBeVisible();
    await expect(j.getByText("20 de 20")).toBeVisible({ timeout: 30_000 });
    await expect(j.getByRole("button", { name: "Adicionar mídias" })).toHaveCount(0);
    await claroEEscuro(page, foto, "lancamento-material");
  });

  expect(s.pedidos).toHaveLength(0);
  expect(bloqueados).toEqual([]);
});

test("B18c-2: gerar manda o pedido uma vez, mostra as fases e pronto abre o editor com a faixa", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  await abrirJanela(page);
  const j = janela(page);
  await preencherObrigatorios(page);
  await j.getByLabel("Transcrição").fill("Boa noite, turma de teste.");
  await j
    .locator('input[type=file][accept="application/pdf"]')
    .setInputFiles(arquivo("material.pdf", "application/pdf", 2_000));
  await expect(j.getByRole("button", { name: "Remover material.pdf" })).toBeVisible({
    timeout: 20_000,
  });
  await j
    .locator("input[type=file][multiple]")
    .setInputFiles(arquivo("foto-1.png", "image/png", 300));
  await j.getByLabel("Descrição de foto-1.png").fill("Capa do curso de teste");
  await j.getByLabel("Link da oferta").fill("https://loja.exemplo.com.br/oferta");
  const live = await diaNoFuso(page, 10);
  const fim = await diaNoFuso(page, 11);
  await j.getByLabel("Dia do fim da oferta").fill(fim);
  await j.getByLabel("Hora do fim da oferta").fill("22:00");

  await test.step("clique duplo: um pedido só, com todos os campos", async () => {
    await gerar(page).dblclick();
    await expect(etapaAtual(page)).toHaveText("Lendo o material", { timeout: 20_000 });
    expect(s.pedidos).toHaveLength(1);
    expect(s.pedidos[0]).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_wa_account_id: CONTA,
      p_group_ids: grupos.slice(0, 2).map((g) => g.id),
      p_briefing: "Live de lançamento do curso de teste, oferta para quem está no grupo.",
      p_group_created_on: await diaNoFuso(page, 0),
      p_live_at: `${live}T20:00:00`,
      p_live_url: "https://live.exemplo.com.br/aula",
      p_tone: "animado",
      p_rotation_id: null,
      p_transcript: "Boa noite, turma de teste.",
      p_pdf_asset_id: assetId(1),
      p_media: [{ asset_id: assetId(2), description: "Capa do curso de teste" }],
      p_offer_url: "https://loja.exemplo.com.br/oferta",
      p_offer_ends_at: `${fim}T22:00:00`,
    });
    await expect.poll(() => s.chutes).toEqual([{ draft_id: DRAFT }]);
    await claroEEscuro(page, foto, "lancamento-lendo");
  });

  await test.step("fases pelo ai_plan, a cada 4 s; o retry não muda o texto", async () => {
    await expect(etapaAtual(page)).toHaveText("Ficha da oferta pronta", { timeout: 15_000 });
    await expect(etapaAtual(page)).toHaveText("Escrevendo as mensagens: 5 prontas", {
      timeout: 15_000,
    });
    await claroEEscuro(page, foto, "lancamento-fases");
    await expect.poll(() => s.leituras, { timeout: 15_000 }).toBeGreaterThanOrEqual(4);
    await expect(etapaAtual(page)).toHaveText("Escrevendo as mensagens: 5 prontas");
  });

  await test.step("pronto: abre o editor com a faixa da IA", async () => {
    await expect(page).toHaveURL(new RegExp(`/groups/campaigns/${CAMPANHA}$`), { timeout: 20_000 });
    await expect(page.getByText(FAIXA)).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Manter" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Descartar" })).toBeVisible();
    await expect
      .poll(() =>
        page.evaluate(
          (nome) =>
            document.querySelector("main")!.innerText.includes(nome) ||
            [...document.querySelectorAll("main input")].some(
              (i) => (i as HTMLInputElement).value === nome,
            ),
          NOME,
        ),
      )
      .toBe(true);
    await claroEEscuro(page, foto, "lancamento-editor");
  });
  // A IA nunca agenda: nenhuma marca nem agendamento saiu da tela.
  expect(s.marcas).toEqual([]);
  expect(bloqueados).toEqual([]);
});

test("B18c-2: falha, sem manual, erros do pedido e cancelar", async ({ page }, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  const j = janela(page);

  await test.step("failed mostra o motivo; Tentar de novo volta ao formulário preenchido", async () => {
    s.draft = () => ({
      id: DRAFT,
      status: "failed",
      error_message: NAO_CABE,
      ai_plan: null,
      wa_campaign_id: null,
    });
    await abrirJanela(page);
    await preencherObrigatorios(page);
    await gerar(page).click();
    await expect(j.getByRole("alert")).toHaveText(NAO_CABE, { timeout: 20_000 });
    await page.screenshot({ path: foto("lancamento-falhou"), mask: [rodape(page)] });
    await j.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(j.getByLabel("Briefing")).toHaveValue(/Live de lançamento do curso de teste/);
    await expect(j.getByLabel("Link da live")).toHaveValue("https://live.exemplo.com.br/aula");
  });

  await test.step("sem manual: o texto do banco como veio, sem link para o manual", async () => {
    s.pedido = () => erroPg(400, "22023", SEM_MANUAL);
    await gerar(page).click();
    await expect(j.getByRole("alert")).toHaveText(SEM_MANUAL, { timeout: 20_000 });
    await expect(j.getByRole("link", { name: /manual/i })).toHaveCount(0);
    await expect(
      j.getByText(
        "A IA segue o manual de mensagens da Wolf e monta a campanha em rascunho: você revisa e agenda.",
      ),
    ).toBeVisible();
    await page.screenshot({ path: foto("lancamento-sem-manual"), mask: [rodape(page)] });
    expect(s.leiturasManual).toBe(0);
  });

  await test.step("P0002 e 42501 com os textos padrão", async () => {
    s.pedido = () => erroPg(404, "P0002", "Grupo não encontrado.");
    await gerar(page).click();
    await expect(j.getByRole("alert")).toHaveText("Não encontrado.", { timeout: 20_000 });
    s.pedido = () =>
      erroPg(403, "42501", "Seu papel neste workspace não permite gerar rascunho por IA.");
    await gerar(page).click();
    await expect(j.getByText("Você não tem permissão para isso.")).toBeVisible({ timeout: 20_000 });
    // Só o pedido que deu certo (o da falha, no 1º passo) chamou a mw-flow-ai.
    expect(s.chutes).toHaveLength(1);
  });

  await test.step("Cancelar geração marca discarded e fecha", async () => {
    s.pedido = () => ({ json: DRAFT });
    s.draft = () => ({
      id: DRAFT,
      status: "running",
      error_message: null,
      ai_plan: null,
      wa_campaign_id: null,
    });
    await page.keyboard.press("Escape");
    await abrirJanela(page);
    await preencherObrigatorios(page);
    await gerar(page).click();
    await expect(etapaAtual(page)).toHaveText("Lendo o material", { timeout: 20_000 });
    await j.getByRole("button", { name: "Cancelar geração" }).click();
    await expect(j).toHaveCount(0);
    expect(s.marcas).toEqual([{ p_draft_id: DRAFT, p_status: "discarded" }]);
  });
  expect(bloqueados).toEqual([]);
});

test("B18c-2: fechar para a leitura e 5 min sem pronto", async ({ page }) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  s.draft = () => ({
    id: DRAFT,
    status: "running",
    error_message: null,
    ai_plan: null,
    wa_campaign_id: null,
  });

  await test.step("fechar a janela para a leitura", async () => {
    await abrirJanela(page);
    await preencherObrigatorios(page);
    await gerar(page).click();
    await expect.poll(() => s.leituras, { timeout: 20_000 }).toBeGreaterThan(0);
    await page.keyboard.press("Escape");
    await expect(janela(page)).toHaveCount(0);
    const depois = s.leituras;
    await page.waitForTimeout(9_000);
    expect(s.leituras).toBeLessThanOrEqual(depois + 1);
  });

  await test.step("5 min: a leitura para e a janela diz que pode fechar", async () => {
    await page.clock.install();
    await abrirJanela(page);
    await preencherObrigatorios(page);
    // Relógio parado: só o runFor anda; a rede segue no tempo real.
    await page.clock.pauseAt(new Date(Date.now() + 60_000));
    await gerar(page).click();
    await expect(etapaAtual(page)).toHaveText("Lendo o material", { timeout: 20_000 });
    const antes = s.leituras;
    for (const n of [1, 2]) {
      await page.clock.runFor(3_800);
      await page.waitForTimeout(600);
      expect(s.leituras).toBe(antes + n - 1);
      await page.clock.runFor(300);
      await expect.poll(() => s.leituras).toBe(antes + n);
    }
    await page.clock.runFor(300_000);
    await page.waitForTimeout(600);
    await page.clock.runFor(5_000);
    await expect(janela(page).locator("p", { hasText: DEMORANDO })).toBeVisible({
      timeout: 20_000,
    });
    const parou = s.leituras;
    await page.clock.runFor(20_000);
    expect(s.leituras).toBe(parou);
    await expect(page).toHaveURL(/\/groups\/campaigns$/);
  });
  expect(bloqueados).toEqual([]);
});

test("B18c-2: viewer sem o botão; 390 px", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await simular(page);

  await test.step("390 px: a janela cabe sem rolar na horizontal", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await abrirJanela(page);
    await gerar(page).click();
    await expect(janela(page).getByText("Escolha de 1 a 50 grupos.")).toBeVisible();
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    const caixa = await janela(page).boundingBox();
    expect(caixa!.width).toBeLessThanOrEqual(390);
    expect(await janela(page).evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    await claroEEscuro(page, foto, "lancamento-390");
    await janela(page).getByLabel("Hora da live").scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "lancamento-390-datas");
    await page.keyboard.press("Escape");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("viewer: sem Criar com IA", async () => {
    await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
      const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
      await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
    });
    await page.goto("/groups/campaigns");
    await expect(
      page.getByText("Nenhuma campanha. Monte a sequência de mensagens do seu lançamento."),
    ).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Criar com IA" })).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});

// B19c no Lançamento com IA: o mesmo seletor (Nenhum de padrão, só os do número) e p_rotation_id com o escolhido.
test("B19c: grupo automático no Lançamento manda p_rotation_id com o escolhido", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await simular(page);
  await abrirJanela(page);
  const j = janela(page);
  await preencherObrigatorios(page);
  const seletor = j.getByLabel("Incluir os grupos novos do grupo automático");
  await expect(seletor).toHaveValue("");
  await expect(seletor.getByRole("option")).toHaveText(["Nenhum", "MW teste Mentoria"]);
  await seletor.selectOption({ label: "MW teste Mentoria" });
  await seletor.scrollIntoViewIfNeeded();
  await claroEEscuro(page, foto, "b19c-lancamento-seletor");
  await gerar(page).click();
  await expect.poll(() => s.pedidos.length, { timeout: 20_000 }).toBe(1);
  expect(s.pedidos[0]).toMatchObject({ p_wa_account_id: CONTA, p_rotation_id: ROT_A });
  expect(bloqueados).toEqual([]);
});
