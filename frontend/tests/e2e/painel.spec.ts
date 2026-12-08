import { expect, test, type Locator, type Page } from "@playwright/test";
import { esperarWorkspace } from "./espera";

// Prova da F8 (painel dos 3 canais e sino). Real, só leitura: o painel do Wolf Gestão pelo kpis_overview nos 3
// períodos, com o tempo de cada um, e o cartão do WhatsApp conferido contra a resposta real. Simulado por page.route: carregando, erro, sem
// permissão, vazio de cada canal, sucesso, sino com 0 e com notificações, e o clique que marca lida e navega.
// Cada estado sai em claro e escuro. Proteções do login.spec.ts.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
// As 5 leituras dos blocos detalhados por período: Instagram 1, Grupos 2 e E-mail 2 (B14).
const RPC_BLOCOS = [
  "dashboard_kpis",
  "wa_daily_report",
  "wa_link_ranking",
  "email_daily_report",
  "email_campaign_ranking",
];
const RPC_LEITURA = ["kpis_overview", "list_failed_jobs", ...RPC_BLOCOS];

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

// Só leitura chega ao Supabase (GET e as RPCs que só leem); o resto é bloqueado e anotado.
async function soLeitura(page: Page) {
  const bloqueados: string[] = [];
  const rpcs: string[] = [];
  await page.context().route(/supabase\.co\/(rest|functions|storage)\/v1\//, (route) => {
    const req = route.request();
    const rpc = new URL(req.url()).pathname.match(/\/rest\/v1\/rpc\/([^/]+)$/)?.[1];
    if (rpc) rpcs.push(rpc);
    if (["GET", "HEAD", "OPTIONS"].includes(req.method()) || (rpc && RPC_LEITURA.includes(rpc))) {
      return route.fallback();
    }
    bloqueados.push(`${req.method()} ${new URL(req.url()).pathname}`);
    return route.abort("blockedbyclient");
  });
  return { bloqueados, rpcs };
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

// Captura em claro e em escuro; no escuro, espera as transições de cor (as animações infinitas não terminam). Com
// alvo, só o elemento (os blocos do painel detalhado ficam abaixo da dobra, num contêiner que rola).
// `cobrir`: campos com dado real que saem cobertos (#329).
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
  const semTransicao = () =>
    page.evaluate(() =>
      Promise.all(
        document
          .getAnimations()
          .filter((a) => a.effect?.getTiming().iterations !== Infinity)
          // Animação cancelada no meio (troca de tema ou de tela) rejeita com AbortError: conta como terminada.
          .map((a) => a.finished.catch(() => null)),
      ),
    );
  await tirar(foto(`${nome}-claro`));
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await semTransicao();
  await tirar(foto(`${nome}-escuro`));
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await semTransicao();
}

/** A borda de um controle (trilho do período, botão com borda) é a de campo, --input (3:1 medido, Segmentado.tsx),
 *  nos dois temas; a borda dos cartões é decorativa e fica mais fraca. */
async function bordaDeControle(page: Page, controle: Locator) {
  for (const escuro of [false, true]) {
    await page.evaluate((e) => document.documentElement.classList.toggle("dark", e), escuro);
    // O botão tem transição de cor: mede a borda depois de ela terminar.
    await page.evaluate(() =>
      Promise.all(
        document
          .getAnimations()
          .filter((a) => a.effect?.getTiming().iterations !== Infinity)
          .map((a) => a.finished.catch(() => null)),
      ),
    );
    const [borda, esperada] = await controle.evaluate((el) => {
      const sonda = document.createElement("div");
      sonda.style.borderTop = "1px solid hsl(var(--input))";
      el.parentElement!.appendChild(sonda);
      const r = [getComputedStyle(el).borderTopColor, getComputedStyle(sonda).borderTopColor];
      sonda.remove();
      return r;
    });
    expect(borda, `borda do controle (${escuro ? "escuro" : "claro"})`).toBe(esperada);
  }
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
}

const cartao = (page: Page, titulo: string) =>
  page.getByRole("region", { name: titulo, exact: true });
const numeroBR = (n: number) => n.toLocaleString("pt-BR");

/** Dia (AAAA-MM-DD) de um instante no fuso. */
const diaNoFuso = (iso: string, fuso: string) =>
  new Intl.DateTimeFormat("en-CA", {
    timeZone: fuso,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date(iso));
const menosDias = (dia: string, n: number) => {
  const d = new Date(`${dia}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() - n);
  return d.toISOString().slice(0, 10);
};

test("real: painel do Wolf Gestão nos 3 períodos e o WhatsApp como estiver", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const { bloqueados, rpcs } = await soLeitura(page);
  await entrar(page);

  // Os 3 períodos medidos do mesmo jeito: do clique no período até os blocos fora do esqueleto, sem a navegação de
  // entrada. "painel": até os cartões; "blocos": até nenhum bloco em esqueleto com as respostas novas na tela. O 30 é o
  // período da entrada e fica no cache por 1 min (staleTime): ele é medido por último, depois de 61 s da entrada, e
  // conta até as respostas novas dos blocos chegarem e estarem na tela (o dado de antes fica até lá, sem esqueleto).
  const tempos: Record<string, { painel: number; blocos?: number }> = {};
  // Leituras dos blocos por período (esperado: Instagram 1, Grupos 2 e E-mail 2, só dos canais conectados).
  const chamadas: Record<string, string[]> = {};
  // A última resposta real do kpis_overview: a tela é conferida contra ela, sem valor fixo.
  let real: {
    periodo?: { dias: number; de: string; ate: string; fuso: string };
    instagram?: { conectado?: boolean };
    whatsapp?: { conectado?: boolean; grupos?: number; participantes?: number };
    email?: { conectado?: boolean };
  } = {};
  const doPainel = (url: string, corpo: unknown, dias: number) =>
    url.includes("/rest/v1/rpc/kpis_overview") && (corpo as { p_days?: number })?.p_days === dias;
  const doBloco = (rpc: string) =>
    page.waitForResponse((r) => r.url().includes(`/rest/v1/rpc/${rpc}`));

  // Entrada (fora da medida): o 30 carrega, e a hora dela marca quando o cache do 30 vence.
  await page.goto("/dashboard");
  await expect(page.getByRole("button", { name: "30 dias" })).toHaveAttribute(
    "aria-pressed",
    "true",
    { timeout: 60_000 },
  );
  // "Mensagens enviadas" está nos totais e na legenda do gráfico (um nome por métrica): o primeiro é o total.
  await expect(
    cartao(page, "Detalhe dos grupos")
      .getByText(/^Mensagens enviadas/)
      .first(),
  ).toBeVisible({
    timeout: 60_000,
  });
  await expect(page.getByRole("status", { name: /^Carregando/ })).toHaveCount(0, {
    timeout: 30_000,
  });
  const entrada = Date.now();

  const medir = async (dias: number) => {
    const antes = rpcs.length;
    const resposta = page.waitForResponse((r) =>
      doPainel(r.url(), r.request().postDataJSON(), dias),
    );
    const respIg = doBloco("dashboard_kpis");
    const respSerie = doBloco("wa_daily_report");
    const respLinks = doBloco("wa_link_ranking");
    const inicio = Date.now();
    await page.getByRole("button", { name: `${dias} dias` }).click();
    const r = await resposta;
    expect(r.status(), `kpis_overview ${dias} dias`).toBe(200);
    real = (await r.json()) as typeof real;
    await expect(cartao(page, "Instagram")).toBeVisible();
    await expect(page.getByRole("status", { name: "Carregando o painel" })).toHaveCount(0);
    tempos[`${dias}d`] = { painel: Date.now() - inicio };
    expect(real.instagram?.conectado, "Instagram conectado no Wolf Gestão").toBe(true);
    expect(real.whatsapp?.conectado, "WhatsApp conectado no Wolf Gestão").toBe(true);

    const ri = await respIg;
    expect(ri.status(), `dashboard_kpis ${dias} dias`).toBe(200);
    const ig = (await ri.json()) as { comments_received?: number };
    await expect(cartao(page, "Detalhe do Instagram")).toContainText(
      `Comentários recebidos${numeroBR(ig.comments_received ?? 0)}`,
      { timeout: 30_000 },
    );
    // Grupos: os dias em AAAA-MM-DD, de hoje − (dias − 1) até hoje no fuso do workspace, e o dado real na tela.
    const ate = diaNoFuso(real.periodo!.ate, real.periodo!.fuso);
    const rs = await respSerie;
    expect(rs.status(), `wa_daily_report ${dias} dias`).toBe(200);
    expect(rs.request().postDataJSON()).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_from: menosDias(ate, dias - 1),
      p_to: ate,
    });
    const serie = (await rs.json()) as {
      dias: unknown[];
      totais: { enviados: number; falhas: number };
    };
    expect(serie.dias).toHaveLength(dias);
    const blocoGrupos = cartao(page, "Detalhe dos grupos");
    await expect(blocoGrupos).toContainText(`Mensagens enviadas${numeroBR(serie.totais.enviados)}`);
    await expect(blocoGrupos).toContainText(`Falhas${numeroBR(serie.totais.falhas)}`);
    const rl = await respLinks;
    expect(rl.status(), `wa_link_ranking ${dias} dias`).toBe(200);
    const links = ((await rl.json()) as { links: unknown[] }).links;
    if (links.length) {
      await expect(
        blocoGrupos.getByRole("list", { name: "Links mais clicados" }).getByRole("listitem"),
      ).toHaveCount(links.length);
    } else {
      await expect(blocoGrupos.getByText("Nenhum link clicado no período.")).toBeVisible();
    }
    await expect(page.getByRole("status", { name: /^Carregando/ })).toHaveCount(0);
    tempos[`${dias}d`]!.blocos = Date.now() - inicio;
    chamadas[`${dias}d`] = rpcs.slice(antes).filter((x) => RPC_BLOCOS.includes(x));
    // Sem e-mail conectado no Wolf Gestão: o bloco não aparece.
    if (!real.email?.conectado) await expect(cartao(page, "Detalhe do e-mail")).toHaveCount(0);
    await expect(page.getByText("Invalid Date")).toHaveCount(0);
    console.log(
      `${dias}d real: ${JSON.stringify({ enviados: serie.totais.enviados, falhas: serie.totais.falhas, links: links.length, email: real.email?.conectado })}`,
    );
  };

  await medir(7);
  await claroEEscuro(page, foto, "painel-real-7d-grupos", cartao(page, "Detalhe dos grupos"));
  await medir(90);
  await claroEEscuro(page, foto, "painel-real-90d-grupos", cartao(page, "Detalhe dos grupos"));
  // O cache do 30 vence 1 min depois da entrada.
  await page.waitForTimeout(Math.max(0, 61_000 - (Date.now() - entrada)));
  await medir(30);
  console.log(`tempo do painel: ${JSON.stringify(tempos)}`);
  console.log(`leituras dos blocos por período: ${JSON.stringify(chamadas)}`);
  // Meta de 2 s (a oficial é a do app publicado, #184). Na suíte inteira o tempo só fica registrado (anotação e log),
  // porque o servidor de desenvolvimento dividido com os outros specs não mede o app; isolado, com PAINEL_TEMPO=1, a
  // meta vale como asserção.
  const tempoDuro = process.env["PAINEL_TEMPO"] === "1";
  for (const [periodo, t] of Object.entries(tempos)) {
    for (const [nome, valor] of [
      [`painel em ${periodo}`, t.painel],
      [`blocos em ${periodo}`, t.blocos!],
    ] as const) {
      testInfo.annotations.push({ type: "tempo", description: `${nome}: ${valor} ms` });
      if (tempoDuro) expect(valor, nome).toBeLessThanOrEqual(2_000);
    }
  }
  // Uma leitura por consulta e por período, só dos canais conectados.
  const esperadas = [
    "dashboard_kpis",
    "wa_daily_report",
    "wa_link_ranking",
    ...(real.email?.conectado ? ["email_daily_report", "email_campaign_ranking"] : []),
  ].sort();
  for (const [periodo, lista] of Object.entries(chamadas)) {
    expect([...lista].sort(), `leituras em ${periodo}`).toEqual(esperadas);
  }

  // O cartão Grupos segue o "conectado" real do WhatsApp: desconectado pede para conectar; conectado mostra os
  // números da resposta.
  const grupos = cartao(page, "Grupos");
  const wa = real.whatsapp ?? {};
  console.log(`WhatsApp real do Wolf Gestão: ${JSON.stringify(wa)}`);
  if (wa.conectado) {
    await expect(grupos.getByText("Conecte WhatsApp para ver números aqui.")).toHaveCount(0);
    await expect(grupos).toContainText(`Grupos${(wa.grupos ?? 0).toLocaleString("pt-BR")}`);
    await expect(grupos).toContainText(
      `Participantes${(wa.participantes ?? 0).toLocaleString("pt-BR")}`,
    );
  } else {
    await expect(grupos.getByText("Conecte WhatsApp para ver números aqui.")).toBeVisible();
    await expect(grupos.getByRole("link", { name: "Ir para Canais" })).toHaveAttribute(
      "href",
      "/settings/channels",
    );
  }
  await claroEEscuro(page, foto, "painel-real-30d");
  await claroEEscuro(page, foto, "painel-real-30d-instagram", cartao(page, "Detalhe do Instagram"));
  await claroEEscuro(page, foto, "painel-real-30d-grupos", cartao(page, "Detalhe dos grupos"));
  await page.setViewportSize({ width: 390, height: 844 });
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(
    true,
  );
  await claroEEscuro(page, foto, "painel-real-30d-grupos-390", cartao(page, "Detalhe dos grupos"));
  expect(bloqueados).toEqual([]);
});

const kpis = (conectado: boolean) => ({
  periodo: {
    dias: 30,
    de: "2026-09-24T03:00:00Z",
    ate: "2026-10-23T15:00:00Z",
    fuso: "America/Sao_Paulo",
  },
  instagram: { conectado, gatilhos: 1284, dms: 963, cliques: 412, conversas: 357 },
  whatsapp: {
    conectado,
    grupos: 12,
    participantes: 4310,
    enviados: 96,
    falhas: 3,
    entradas: 0,
    saidas: 0,
    links_rastreados: null,
  },
  email: {
    conectado,
    enviados: 5200,
    entregues: 5104,
    aberturas: 2210,
    aberturas_aproximadas: true,
    cliques: 318,
    bounces: 41,
    descadastros: 12,
  },
});

// Blocos detalhados simulados. O período é o do kpis() acima: até 23/10 no fuso de São Paulo; o de 90 dias começa em
// DE_90 (só para distinguir os pedidos na troca de período). As consultas da B14 vão em AAAA-MM-DD.
const DE_90 = "2026-07-26T03:00:00Z";
const DIAS_B14: Record<number, { p_from: string; p_to: string }> = {
  7: { p_from: "2026-10-17", p_to: "2026-10-23" },
  30: { p_from: "2026-09-24", p_to: "2026-10-23" },
  90: { p_from: "2026-07-26", p_to: "2026-10-23" },
};
const MOTIVO_22023 = "Escolha um período de 1 a 92 dias.";
// Erro de uma parte do painel detalhado: a frase fala da parte, não do painel (#292).
const ERRO_DA_PARTE = {
  ig: "Não foi possível carregar o detalhe do Instagram. Tente de novo em instantes.",
  serieGrupos: "Não foi possível carregar os envios dos grupos. Tente de novo em instantes.",
  links: "Não foi possível carregar os links mais clicados. Tente de novo em instantes.",
  serieEmail: "Não foi possível carregar os envios de e-mail. Tente de novo em instantes.",
  campanhas: "Não foi possível carregar as campanhas do período. Tente de novo em instantes.",
} as const;
const FLUXO = "00000000-0000-4000-8000-0000000000f";
const diasDoPeriodo = Array.from({ length: 30 }, (_, i) => {
  const d = new Date(Date.UTC(2026, 8, 24 + i));
  return d.toISOString().slice(0, 10);
});
const igDetalhe = (topFlows = true) => ({
  comments_received: 1520,
  conversations_resolved: 87,
  flows_started: 432,
  top_flows: topFlows
    ? [
        { flow_id: `${FLUXO}1`, name: "Lançamento de outubro", started: 420, completed: 315 },
        { flow_id: `${FLUXO}2`, name: "Material da aula", started: 12, completed: 0 },
      ]
    : [],
  daily: diasDoPeriodo.map((date, i) => ({
    date,
    comments_received: 30 + (i % 7) * 5,
    flows_started: 10 + (i % 5) * 3,
    leads_engaged: 4 + (i % 4),
  })),
});
// wa_daily_report: todos os dias, inclusive os zerados (a tela não preenche nada).
const serieGruposDias = diasDoPeriodo.map((dia, i) => ({
  dia,
  enviados: i === 26 ? 48 : (i % 5) * 4,
  falhas: i % 7 === 0 ? 2 : 0,
}));
const serieGrupos = (vazia = false) => {
  const dias = vazia
    ? serieGruposDias.map((d) => ({ ...d, enviados: 0, falhas: 0 }))
    : serieGruposDias;
  return {
    periodo: { de: "2026-09-24", ate: "2026-10-23", fuso: "America/Sao_Paulo" },
    dias,
    totais: {
      enviados: dias.reduce((t, d) => t + d.enviados, 0),
      falhas: dias.reduce((t, d) => t + d.falhas, 0),
    },
  };
};
const URL_LONGA =
  "https://wolfgestao.com.br/aula-ao-vivo/lancamento-de-outubro?utm_source=whatsapp&utm_medium=grupo&utm_campaign=lancamento-outubro-2026";
const rankingLinks = (aprox = true, vazio = false) => ({
  periodo: { de: "2026-09-24", ate: "2026-10-23", fuso: "America/Sao_Paulo" },
  cliques_aproximados: aprox,
  links: vazio
    ? []
    : [
        {
          url: URL_LONGA,
          cliques: 128,
          disparos: 3,
          // 23:05 em UTC = 20:05 em São Paulo.
          ultimo_disparo: {
            broadcast_id: "00000000-0000-4000-8000-0000000000d1",
            em: "2026-10-22T23:05:00Z",
          },
        },
        // B14b: cliques sem envio confirmado.
        {
          url: "https://wolfgestao.com.br/material",
          cliques: 4,
          disparos: 0,
          ultimo_disparo: null,
        },
      ],
});
const serieEmailDias = diasDoPeriodo.map((dia, i) => ({
  dia,
  enviados: i === 26 ? 5200 : 0,
  entregues: i === 26 ? 5104 : 0,
  aberturas: i === 26 ? 1910 : i === 27 ? 300 : 0,
  cliques: i === 26 ? 250 : i === 27 ? 68 : 0,
  bounces: i === 26 ? 41 : 0,
  descadastros: i === 27 ? 12 : 0,
}));
const serieEmail = (aprox = true) => ({
  periodo: { de: "2026-09-24", ate: "2026-10-23", fuso: "America/Sao_Paulo" },
  aberturas_aproximadas: aprox,
  dias: serieEmailDias,
  totais: {
    enviados: 5200,
    entregues: 5104,
    aberturas: 2210,
    cliques: 318,
    bounces: 41,
    descadastros: 12,
  },
});
const CAMPANHA = "00000000-0000-4000-8000-0000000000c";
const BLACK = {
  campaign_id: `${CAMPANHA}1`,
  nome: "Black Friday",
  status: "done",
  enviados: 5200,
  entregues: 5104,
  aberturas: 2210,
  cliques: 318,
  bounces: 41,
  descadastros: 12,
};
const AQUECIMENTO = {
  campaign_id: `${CAMPANHA}2`,
  nome: "Aquecimento",
  status: "sending",
  enviados: 800,
  entregues: 0,
  aberturas: 0,
  cliques: 0,
  bounces: 0,
  descadastros: 0,
};
// "clicks" põe Aquecimento na frente: os cliques dele valem mais nesta simulação.
const AQUECIMENTO_CLIQUES = { ...AQUECIMENTO, entregues: 790, aberturas: 600, cliques: 400 };
const rankingCampanhas = (ordem: string, aprox = true, vazio = false) => ({
  periodo: { de: "2026-09-24", ate: "2026-10-23", fuso: "America/Sao_Paulo" },
  ordem,
  aberturas_aproximadas: aprox,
  campanhas: vazio ? [] : ordem === "clicks" ? [AQUECIMENTO_CLIQUES, BLACK] : [BLACK, AQUECIMENTO],
});

// Vazios: título e próximo passo no mesmo texto, e a ação com a rota.
const VAZIO_IG = {
  texto: "Nenhum gatilho no período. Publique um fluxo com palavra-chave.",
  acao: "Ir para Fluxos",
  para: "/flows",
};
const VAZIO_FLUXOS = {
  texto: "Nenhum fluxo executado. Ative um fluxo.",
  acao: "Ir para Fluxos",
  para: "/flows",
};
// Instagram sem nada no período: nenhum comentário, fluxo iniciado ou lead.
const IG_VAZIO = {
  comments_received: 0,
  conversations_resolved: 0,
  flows_started: 0,
  top_flows: [],
  daily: diasDoPeriodo.map((date) => ({
    date,
    comments_received: 0,
    flows_started: 0,
    leads_engaged: 0,
  })),
};

type EstadoBloco = "ok" | "vazio" | "erro" | "22023" | "P0002" | "42501" | "atraso";
type Parte = "ig" | "serieGrupos" | "links" | "serieEmail" | "campanhas";
async function simularBlocos(page: Page) {
  const s = {
    estado: {
      ig: "ok",
      serieGrupos: "ok",
      links: "ok",
      serieEmail: "ok",
      campanhas: "ok",
    } as Record<Parte, EstadoBloco>,
    // "aprox." só com a flag do banco.
    aprox: true,
    // Flag de "aprox." fora do contrato em uma das 3 respostas: ausente ou como texto ("true").
    flagRuim: {} as Partial<Record<"links" | "serieEmail" | "campanhas", "ausente" | "texto">>,
    // Fluxo com mais concluídas que iniciadas (concluídas por finished_at, iniciadas por created_at no backend).
    igAcima: false,
    // Comentários e leads no período, mas nenhum fluxo executado: só a tabela dos fluxos fica vazia.
    igSemFluxo: false,
    // Troca de período: o dashboard_kpis de 30 dias demora 3 s; o de 90 dias responde na hora com outro número.
    trocaDePeriodo: false,
    pedidos: {
      ig: [] as Record<string, unknown>[],
      serieGrupos: [] as Record<string, unknown>[],
      links: [] as Record<string, unknown>[],
      serieEmail: [] as Record<string, unknown>[],
      campanhas: [] as Record<string, unknown>[],
    },
  };
  const responder = async (
    route: Parameters<Parameters<Page["route"]>[1]>[0],
    estado: EstadoBloco,
    ok: unknown,
    vazio: unknown,
  ) => {
    if (estado === "atraso") await new Promise((r) => setTimeout(r, 10_000));
    if (estado === "erro")
      return route
        .fulfill({ status: 500, json: { code: "XX000", message: "falha" } })
        .catch(() => null);
    if (estado === "22023" || estado === "P0002" || estado === "42501") {
      const status = estado === "22023" ? 400 : estado === "P0002" ? 404 : 403;
      // 22023 mostra o motivo do banco; P0002 e 42501, o texto padrão.
      const message = estado === "22023" ? MOTIVO_22023 : "texto do banco que não aparece";
      return route.fulfill({ status, json: { code: estado, message } });
    }
    return route.fulfill({ json: estado === "vazio" ? vazio : ok }).catch(() => null);
  };
  const corpo = (route: Parameters<Parameters<Page["route"]>[1]>[0]) =>
    (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
  const comFlag = (
    json: Record<string, unknown>,
    chave: string,
    modo: "ausente" | "texto" | undefined,
  ) => {
    if (!modo) return json;
    const copia = { ...json };
    if (modo === "ausente") delete copia[chave];
    else copia[chave] = "true";
    return copia;
  };
  await page.route(/\/rest\/v1\/rpc\/dashboard_kpis/, async (route) => {
    const c = corpo(route);
    s.pedidos.ig.push(c);
    if (s.trocaDePeriodo) {
      if (c["p_from"] === DE_90) {
        return route.fulfill({ json: { ...igDetalhe(), comments_received: 4500 } });
      }
      await new Promise((r) => setTimeout(r, 3_000));
      // O navegador já pode ter cancelado o pedido: aí não há a quem responder.
      return route.fulfill({ json: igDetalhe() }).catch(() => null);
    }
    if (s.igAcima) {
      return route.fulfill({
        json: {
          ...igDetalhe(),
          top_flows: [{ flow_id: `${FLUXO}9`, name: "Retomada", started: 2, completed: 5 }],
        },
      });
    }
    if (s.igSemFluxo) return route.fulfill({ json: igDetalhe(false) });
    return responder(route, s.estado.ig, igDetalhe(), IG_VAZIO);
  });
  await page.route(/\/rest\/v1\/rpc\/wa_daily_report/, (route) => {
    s.pedidos.serieGrupos.push(corpo(route));
    return responder(route, s.estado.serieGrupos, serieGrupos(), serieGrupos(true));
  });
  await page.route(/\/rest\/v1\/rpc\/wa_link_ranking/, (route) => {
    s.pedidos.links.push(corpo(route));
    const chave = "cliques_aproximados";
    return responder(
      route,
      s.estado.links,
      comFlag(rankingLinks(s.aprox), chave, s.flagRuim.links),
      comFlag(rankingLinks(s.aprox, true), chave, s.flagRuim.links),
    );
  });
  await page.route(/\/rest\/v1\/rpc\/email_daily_report/, (route) => {
    s.pedidos.serieEmail.push(corpo(route));
    const json = comFlag(serieEmail(s.aprox), "aberturas_aproximadas", s.flagRuim.serieEmail);
    return responder(route, s.estado.serieEmail, json, json);
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_ranking/, (route) => {
    const c = corpo(route);
    s.pedidos.campanhas.push(c);
    const ordem = String(c["p_order"]);
    const chave = "aberturas_aproximadas";
    return responder(
      route,
      s.estado.campanhas,
      comFlag(rankingCampanhas(ordem, s.aprox), chave, s.flagRuim.campanhas),
      comFlag(rankingCampanhas(ordem, s.aprox, true), chave, s.flagRuim.campanhas),
    );
  });
  return s;
}

test("simulado: painel detalhado por canal, B14, ordem, aprox. e estados por tabela", async ({
  page,
}, testInfo) => {
  test.setTimeout(900_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const { bloqueados } = await soLeitura(page);
  await entrar(page);
  let k: ReturnType<typeof kpis> = kpis(true);
  // aoVivo: o "ate" é o now() de cada leitura, como no banco. 90 dias começa em DE_90.
  let aoVivo = false;
  await page.route(/\/rest\/v1\/rpc\/kpis_overview/, (route) => {
    const dias = (route.request().postDataJSON() as { p_days: number }).p_days;
    const periodo = { ...k.periodo, dias, ...(dias === 90 ? { de: DE_90 } : {}) };
    return route.fulfill({
      json: { ...k, periodo: aoVivo ? { ...periodo, ate: new Date().toISOString() } : periodo },
    });
  });
  const s = await simularBlocos(page);
  const ig = () => cartao(page, "Detalhe do Instagram");
  const grupos = () => cartao(page, "Detalhe dos grupos");
  const email = () => cartao(page, "Detalhe do e-mail");
  // Os rankings são listas em todas as larguras (sem rolagem lateral, #323): um item por link ou campanha.
  const tabelaLinks = () => grupos().getByRole("list", { name: "Links mais clicados" });
  const tabelaCampanhas = () => email().getByRole("list", { name: "Campanhas do período" });
  const total = () => Object.values(s.pedidos).reduce((t, lista) => t + lista.length, 0);
  // A tela (cartões) e cada bloco que estiver nela.
  const blocos = async (nome: string) => {
    await claroEEscuro(page, foto, nome);
    for (const [sufixo, bloco] of [
      ["instagram", ig()],
      ["grupos", grupos()],
      ["email", email()],
    ] as const) {
      if (await bloco.count()) await claroEEscuro(page, foto, `${nome}-${sufixo}`, bloco);
    }
  };

  await test.step("com dado: séries, totais, rankings e nenhum dado de contato", async () => {
    await page.goto("/dashboard");
    await expect(ig()).toContainText("Comentários recebidos1.520", { timeout: 30_000 });
    await expect(
      ig().getByRole("list", { name: "Fluxos que mais rodaram" }).getByRole("listitem"),
    ).toHaveCount(2);

    // Grupos: totais, gráfico com totais e pico, e as 2 consultas com os dias do período.
    await expect(grupos()).toContainText("Mensagens enviadas284");
    await expect(grupos()).toContainText("Falhas10");
    await expect(grupos().getByRole("img", { name: /^Por dia/ })).toHaveAccessibleName(
      "Por dia no período: 284 mensagens enviadas e 10 falhas; pico de envios em 20/10, com 48.",
    );
    for (const lista of [s.pedidos.serieGrupos, s.pedidos.links]) {
      expect(lista.at(-1)).toEqual({ p_workspace_id: WOLF_GESTAO, ...DIAS_B14[30] });
    }
    const linhas = tabelaLinks().getByRole("listitem");
    await expect(linhas).toHaveCount(2);
    await expect(linhas.nth(0)).toHaveText(
      /Cliques\s*128 aprox\.\s*Disparos\s*3\s*Último envio\s*22\/10\/2026, 20:05/,
    );
    await expect(tabelaLinks().getByTitle(URL_LONGA)).toHaveText(URL_LONGA);
    // B14b: link com cliques e sem envio confirmado continua na tabela.
    await expect(linhas.nth(1)).toHaveText(
      /https:\/\/wolfgestao\.com\.br\/material\s*Cliques\s*4 aprox\.\s*Disparos\s*0\s*Último envio\s*sem envio confirmado/,
    );
    await expect(page.getByText("Invalid Date")).toHaveCount(0);

    // E-mail: totais com "aprox.", gráfico e o ranking por envios.
    await expect(email()).toContainText("Enviados5.200");
    await expect(email()).toContainText("Aberturas2.210 aprox.");
    await expect(email()).toContainText("Cliques318 aprox.");
    await expect(email()).toContainText("Bounces41");
    await expect(email()).toContainText("Descadastros12");
    await expect(email().getByRole("img", { name: /^Por dia/ })).toHaveAccessibleName(
      "Por dia no período: 5.200 e-mails enviados, 2.210 aberturas aproximadas e 318 cliques aproximados; " +
        "pico de envios em 20/10, com 5.200.",
    );
    expect(s.pedidos.serieEmail.at(-1)).toEqual({ p_workspace_id: WOLF_GESTAO, ...DIAS_B14[30] });
    expect(s.pedidos.campanhas.at(-1)).toEqual({
      p_workspace_id: WOLF_GESTAO,
      ...DIAS_B14[30],
      p_order: "sent",
    });
    const campanhas = tabelaCampanhas().getByRole("listitem");
    await expect(campanhas).toHaveCount(2);
    await expect(campanhas.nth(0)).toHaveText(
      /Black Friday\s*Enviada\s*Enviados\s*5\.200\s*Entregues\s*5\.104\s*Aberturas\s*2\.210 aprox\.\s*Cliques\s*318 aprox\.\s*Bounces\s*41\s*Descadastros\s*12\s*Taxa de entrega\s*98,2%\s*Taxa de abertura\s*43,3%\s*Taxa de clique\s*6,2%/,
    );
    // Divisor 0: "—" com o texto do leitor de tela; sem "aprox." no 0 (#294); taxa sempre com 1 casa.
    await expect(campanhas.nth(1)).toHaveText(
      /Aquecimento.*Enviados\s*800\s*Entregues\s*0\s*Aberturas\s*0\s*Cliques\s*0\s*Bounces\s*0\s*Descadastros\s*0\s*Taxa de entrega\s*0,0%\s*Taxa de abertura\s*—sem dado\s*Taxa de clique\s*—sem dado/,
    );
    await expect(tabelaCampanhas().getByRole("link", { name: "Black Friday" })).toHaveAttribute(
      "href",
      `/email/campaigns/${CAMPANHA}1`,
    );
    await expect(
      email().getByText(
        "Conta só os e-mails enviados no período. O relatório da campanha pode mostrar mais.",
      ),
    ).toBeVisible();
    // Nenhum e-mail ou telefone de contato nos blocos.
    for (const bloco of [ig(), grupos(), email()]) {
      const texto = await bloco.innerText();
      expect(texto).not.toMatch(/[^\s@]+@[^\s@]+\.[a-z]{2,}/i);
      expect(texto).not.toMatch(/\+?55\s?\(?\d{2}\)?\s?9?\d{4}-?\d{4}/);
    }
    await blocos("detalhe-1-dados");
  });

  await test.step('"Por cliques" manda clicks e relê só o ranking; a volta mostra o sent', async () => {
    const antes = {
      serieGrupos: s.pedidos.serieGrupos.length,
      serieEmail: s.pedidos.serieEmail.length,
      campanhas: s.pedidos.campanhas.length,
    };
    expect(s.pedidos.campanhas.at(-1)?.["p_order"]).toBe("sent");
    const porCliques = email().getByRole("button", { name: "Por cliques" });
    await porCliques.click();
    await expect(porCliques).toHaveAttribute("aria-pressed", "true");
    await expect(email().getByRole("button", { name: "Por envios" })).toHaveAttribute(
      "aria-pressed",
      "false",
    );
    await expect.poll(() => s.pedidos.campanhas.at(-1)?.["p_order"]).toBe("clicks");
    await expect(tabelaCampanhas().getByRole("listitem").nth(0)).toContainText("Aquecimento");
    await claroEEscuro(page, foto, "detalhe-2-por-cliques", email());
    await email().getByRole("button", { name: "Por envios" }).click();
    await expect(tabelaCampanhas().getByRole("listitem").nth(0)).toContainText("Black Friday");
    // A volta usa o ranking "sent" já lido (staleTime de 1 min, como o resto do painel): nenhum pedido a mais, e o
    // único pedido da troca foi o "clicks".
    await page.waitForTimeout(500);
    expect(s.pedidos.campanhas.slice(antes.campanhas).map((c) => c["p_order"])).toEqual(["clicks"]);
    expect(s.pedidos.serieGrupos.length).toBe(antes.serieGrupos);
    expect(s.pedidos.serieEmail.length).toBe(antes.serieEmail);
  });

  await test.step('"aprox." só com a flag true', async () => {
    s.aprox = false;
    await page.goto("/dashboard");
    await expect(tabelaLinks().getByRole("listitem")).toHaveCount(2, { timeout: 30_000 });
    await expect(tabelaCampanhas().getByRole("listitem")).toHaveCount(2);
    await expect(email()).toContainText("Aberturas2.210");
    for (const bloco of [grupos(), email()]) await expect(bloco.getByText("aprox.")).toHaveCount(0);
    await expect(email().getByRole("img", { name: /^Por dia/ })).toHaveAccessibleName(
      "Por dia no período: 5.200 e-mails enviados, 2.210 aberturas e 318 cliques; pico de envios em 20/10, com 5.200.",
    );
    s.aprox = true;
  });

  // Flag de "aprox." ausente ou como texto: a parte daquela leitura vira o erro com "Tentar de novo", sem "aprox.", e o
  // resto do painel fica de pé.
  const regiaoLinks = () => grupos().getByRole("region", { name: "Links mais clicados" });
  const regiaoCampanhas = () => email().getByRole("region", { name: "Campanhas do período" });
  for (const parte of ["links", "serieEmail", "campanhas"] as const) {
    for (const modo of ["ausente", "texto"] as const) {
      await test.step(`flag de aprox. ${modo} em ${parte}: erro só nessa parte`, async () => {
        s.flagRuim = { [parte]: modo };
        await page.goto("/dashboard");
        await expect(ig()).toContainText("Comentários recebidos1.520", { timeout: 30_000 });
        const alerta = (parte === "links" ? grupos() : email()).getByRole("alert");
        await expect(alerta).toContainText(ERRO_DA_PARTE[parte]);
        await expect(alerta.getByRole("button", { name: "Tentar de novo" })).toBeVisible();
        if (parte === "links") {
          await expect(regiaoLinks().getByRole("alert")).toBeVisible();
          await expect(grupos().getByText("aprox.")).toHaveCount(0);
          await expect(grupos().getByRole("img", { name: /^Por dia/ })).toBeVisible();
          await expect(tabelaCampanhas()).toBeVisible();
        } else if (parte === "campanhas") {
          await expect(regiaoCampanhas().getByRole("alert")).toBeVisible();
          await expect(regiaoCampanhas().getByText("aprox.")).toHaveCount(0);
          await expect(email().getByRole("img", { name: /^Por dia/ })).toBeVisible();
          await expect(tabelaLinks()).toBeVisible();
        } else {
          // Sem a série, o único "aprox." do bloco é o da tabela de campanhas, que continua de pé.
          await expect(email().getByRole("img", { name: /^Por dia/ })).toHaveCount(0);
          await expect(tabelaCampanhas()).toBeVisible();
          await expect(regiaoCampanhas().getByRole("alert")).toHaveCount(0);
          expect(await email().getByText("aprox.").count()).toBe(
            await regiaoCampanhas().getByText("aprox.").count(),
          );
          await expect(tabelaLinks()).toBeVisible();
        }
        await expect(grupos()).toContainText("Mensagens enviadas284");
        await claroEEscuro(
          page,
          foto,
          `detalhe-flag-${parte}-${modo}`,
          parte === "links" ? grupos() : email(),
        );
      });
    }
  }
  s.flagRuim = {};

  await test.step("7, 30 e 90 dias: p_from e p_to em AAAA-MM-DD e 5 leituras por período", async () => {
    // 30 dias na entrada (o cache do 30 fica até a próxima navegação); 7 e 90 pela troca de período.
    for (const dias of [30, 7, 90] as const) {
      const antes = total();
      if (dias === 30) await page.goto("/dashboard");
      else await page.getByRole("button", { name: `${dias} dias` }).click();
      await expect.poll(() => total(), { timeout: 30_000 }).toBe(antes + 5);
      await expect(page.getByRole("status", { name: /^Carregando/ })).toHaveCount(0, {
        timeout: 30_000,
      });
      for (const lista of [s.pedidos.serieGrupos, s.pedidos.links, s.pedidos.serieEmail]) {
        expect(lista.at(-1)).toEqual({ p_workspace_id: WOLF_GESTAO, ...DIAS_B14[dias] });
      }
      expect(s.pedidos.campanhas.at(-1)).toEqual({
        p_workspace_id: WOLF_GESTAO,
        ...DIAS_B14[dias],
        p_order: "sent",
      });
      // Um pouco depois, nenhuma leitura a mais.
      await page.waitForTimeout(500);
      expect(total()).toBe(antes + 5);
    }
  });

  await test.step("taxa acima de 100% vira —", async () => {
    s.igAcima = true;
    await page.goto("/dashboard");
    const top = ig().getByRole("list", { name: "Fluxos que mais rodaram" });
    await expect(top.getByRole("listitem").nth(0)).toHaveText(
      /Retomada\s*Iniciados\s*2\s*Concluídos\s*5\s*Taxa de conclusão\s*—sem dado/,
      {
        timeout: 30_000,
      },
    );
    s.igAcima = false;
  });

  await test.step("voltar à janela não relê nenhum bloco nem volta ao esqueleto", async () => {
    aoVivo = true;
    await page.goto("/dashboard");
    await expect(ig()).toContainText("Comentários recebidos1.520", { timeout: 30_000 });
    await expect(tabelaLinks()).toBeVisible();
    await expect(tabelaCampanhas()).toBeVisible();
    const antes = total();
    // Toda RPC que sair depois do evento, inclusive kpis_overview e dashboard_kpis: nenhuma das leituras do painel
    // (kpis_overview, dashboard_kpis e as 4 da B14) pode subir.
    const depois: string[] = [];
    const ouvir = (r: { url: () => string }) => {
      const rpc = new URL(r.url()).pathname.match(/\/rest\/v1\/rpc\/([^/]+)$/)?.[1];
      if (rpc) depois.push(rpc);
    };
    page.on("request", ouvir);
    await page.evaluate(() => {
      // Como no navegador: o evento sobe do document ao window, onde o React Query escuta.
      document.dispatchEvent(new Event("visibilitychange", { bubbles: true }));
      window.dispatchEvent(new Event("focus"));
    });
    await page.waitForTimeout(1_500);
    page.off("request", ouvir);
    await expect(page.getByRole("status", { name: /^Carregando/ })).toHaveCount(0);
    expect(total()).toBe(antes);
    expect(depois, "RPCs depois do focus e do visibilitychange").toEqual([]);
    aoVivo = false;
  });

  await test.step("trocar de 30 para 90 dias cancela a leitura de 30 e ela não pinta a de 90", async () => {
    s.trocaDePeriodo = true;
    const cancelados: string[] = [];
    const aoFalhar = (r: { url: () => string; failure: () => { errorText: string } | null }) => {
      if (r.url().includes("/rpc/dashboard_kpis")) cancelados.push(r.failure()?.errorText ?? "");
    };
    page.on("requestfailed", aoFalhar);
    const antes = s.pedidos.ig.length;
    await page.goto("/dashboard");
    // O pedido de 30 dias saiu e está esperando os 3 s.
    await expect.poll(() => s.pedidos.ig.length, { timeout: 30_000 }).toBe(antes + 1);
    await page.getByRole("button", { name: "90 dias" }).click();
    await expect(ig()).toContainText("Comentários recebidos4.500", { timeout: 30_000 });
    // Passa o tempo em que a resposta de 30 dias chegaria: a tela continua com o de 90.
    await page.waitForTimeout(3_500);
    await expect(ig()).toContainText("Comentários recebidos4.500");
    await expect(ig()).not.toContainText("1.520");
    expect(cancelados.length, `pedido de 30 dias cancelado: ${JSON.stringify(cancelados)}`).toBe(1);
    page.off("requestfailed", aoFalhar);
    s.trocaDePeriodo = false;
  });

  await test.step("vazios: Instagram inteiro, fluxos, links e campanhas", async () => {
    s.estado.ig = "vazio";
    s.estado.links = "vazio";
    s.estado.campanhas = "vazio";
    await page.goto("/dashboard");
    await expect(ig().getByText(VAZIO_IG.texto)).toBeVisible({ timeout: 30_000 });
    await expect(ig().getByRole("link", { name: VAZIO_IG.acao })).toHaveAttribute(
      "href",
      VAZIO_IG.para,
    );
    await expect(grupos().getByText("Nenhum link clicado no período.")).toBeVisible();
    await expect(email().getByText("Nenhuma campanha com envio no período.")).toBeVisible();
    // A série do mesmo bloco continua na tela.
    await expect(grupos().getByRole("img", { name: /^Por dia/ })).toBeVisible();
    await expect(email().getByRole("img", { name: /^Por dia/ })).toBeVisible();
    await blocos("detalhe-3-vazio");
    s.estado.ig = "ok";
    s.igSemFluxo = true;
    s.estado.links = "ok";
    s.estado.campanhas = "ok";
    await page.goto("/dashboard");
    await expect(ig()).toContainText("Comentários recebidos1.520", { timeout: 30_000 });
    await expect(ig().getByText(VAZIO_FLUXOS.texto)).toBeVisible();
    await expect(ig().getByRole("link", { name: VAZIO_FLUXOS.acao })).toHaveAttribute(
      "href",
      VAZIO_FLUXOS.para,
    );
    await expect(ig().getByRole("list", { name: "Fluxos que mais rodaram" })).toHaveCount(0);
    s.igSemFluxo = false;
  });

  // Cada parte em cada estado, com o resto do painel na tela: carregando, erro 500 com "Tentar de novo", P0002, 42501
  // e 22023 com o motivo do banco. Um ranking com erro não derruba o gráfico do mesmo bloco.
  const PARTES = [
    { chave: "ig", rotulo: "o detalhe do Instagram", alvo: ig, dado: "Comentários recebidos1.520" },
    {
      chave: "serieGrupos",
      rotulo: "os envios dos grupos",
      alvo: grupos,
      dado: "Mensagens enviadas284",
    },
    {
      chave: "links",
      rotulo: "os links mais clicados",
      alvo: grupos,
      dado: "sem envio confirmado",
    },
    { chave: "serieEmail", rotulo: "os envios de e-mail", alvo: email, dado: "Descadastros12" },
    { chave: "campanhas", rotulo: "as campanhas do período", alvo: email, dado: "Black Friday" },
  ] as const;
  const ESTADOS = ["atraso", "erro", "P0002", "42501", "22023"] as const;
  for (const p of PARTES) {
    for (const estado of ESTADOS) {
      await test.step(`${p.rotulo}: ${estado}`, async () => {
        for (const outra of PARTES) s.estado[outra.chave] = "ok";
        s.estado[p.chave] = estado;
        await page.goto("/dashboard");
        await expect(cartao(page, "Instagram")).toContainText("1.284", { timeout: 30_000 });
        for (const outra of PARTES) {
          if (outra !== p)
            await expect(outra.alvo()).toContainText(outra.dado, { timeout: 30_000 });
        }
        const alvo = p.alvo();
        if (estado === "atraso") {
          await expect(page.getByRole("status", { name: `Carregando ${p.rotulo}` })).toBeVisible();
        } else if (estado === "42501") {
          await expect(alvo.getByText("Você não tem permissão para isso.")).toBeVisible();
        } else {
          const texto =
            estado === "erro"
              ? ERRO_DA_PARTE[p.chave]
              : estado === "P0002"
                ? "Não encontrado."
                : MOTIVO_22023;
          const alerta = alvo.getByRole("alert");
          await expect(alerta).toContainText(texto);
          // P0002 não oferece "Tentar de novo", que não resolveria (#292).
          await expect(alerta.getByRole("button", { name: "Tentar de novo" })).toHaveCount(
            estado === "P0002" ? 0 : 1,
          );
        }
        // A tabela com problema não derruba o gráfico do mesmo bloco.
        if (p.chave === "links" || p.chave === "campanhas") {
          await expect(alvo.getByRole("img", { name: /^Por dia/ })).toBeVisible();
        }
        await expect(page.getByText("texto do banco que não aparece")).toHaveCount(0);
        await claroEEscuro(page, foto, `detalhe-${p.chave}-${estado}`, alvo);
        if (estado === "erro") {
          // Tentar de novo relê só a parte.
          s.estado[p.chave] = "ok";
          await alvo.getByRole("alert").getByRole("button", { name: "Tentar de novo" }).click();
          await expect(alvo).toContainText(p.dado, { timeout: 30_000 });
        }
      });
    }
  }
  for (const p of PARTES) s.estado[p.chave] = "ok";

  await test.step("e-mail desconectado: sem o bloco e sem as 2 leituras do e-mail", async () => {
    k = { ...kpis(true), email: { ...kpis(true).email, conectado: false } };
    const antes = { serie: s.pedidos.serieEmail.length, campanhas: s.pedidos.campanhas.length };
    await page.goto("/dashboard");
    await expect(ig()).toContainText("Comentários recebidos1.520", { timeout: 30_000 });
    await expect(grupos()).toContainText("Mensagens enviadas284");
    await expect(email()).toHaveCount(0);
    expect(s.pedidos.serieEmail.length).toBe(antes.serie);
    expect(s.pedidos.campanhas.length).toBe(antes.campanhas);
    k = kpis(true);
  });

  await test.step("Instagram desconectado: sem o bloco e sem o dashboard_kpis", async () => {
    k = { ...kpis(true), instagram: { ...kpis(true).instagram, conectado: false } };
    const antes = s.pedidos.ig.length;
    await page.goto("/dashboard");
    await expect(
      cartao(page, "Instagram").getByText("Conecte Instagram para ver números aqui."),
    ).toBeVisible({ timeout: 30_000 });
    await expect(grupos()).toContainText("Mensagens enviadas284");
    await expect(email()).toContainText("Black Friday");
    await expect(ig()).toHaveCount(0);
    expect(s.pedidos.ig.length).toBe(antes);
    k = kpis(true);
  });

  await test.step("WhatsApp desconectado: sem o bloco e sem as 2 leituras dos grupos", async () => {
    k = { ...kpis(true), whatsapp: { ...kpis(true).whatsapp, conectado: false } };
    const antes = { serie: s.pedidos.serieGrupos.length, links: s.pedidos.links.length };
    await page.goto("/dashboard");
    await expect(
      cartao(page, "Grupos").getByText("Conecte WhatsApp para ver números aqui."),
    ).toBeVisible({ timeout: 30_000 });
    await expect(ig()).toContainText("Comentários recebidos1.520");
    await expect(email()).toContainText("Black Friday");
    await expect(grupos()).toHaveCount(0);
    expect(s.pedidos.serieGrupos.length).toBe(antes.serie);
    expect(s.pedidos.links.length).toBe(antes.links);
    k = kpis(true);
  });

  await test.step("390 px sem rolagem lateral e as tabelas em lista", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto("/dashboard");
    await expect(email()).toContainText("Black Friday", { timeout: 30_000 });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    for (const [bloco, nome] of [
      [grupos(), "Links mais clicados"],
      [email(), "Campanhas do período"],
      [ig(), "Fluxos que mais rodaram"],
    ] as const) {
      await expect(bloco.getByRole("list", { name: nome }).getByRole("listitem")).toHaveCount(2);
      await expect(bloco.getByRole("table", { name: nome })).toBeHidden();
    }
    const lista = grupos().getByRole("list", { name: "Links mais clicados" });
    await expect(lista.getByRole("listitem").nth(1)).toContainText("sem envio confirmado");
    await expect(lista.getByTitle(URL_LONGA)).toBeVisible();
    await expect(page.getByText("Invalid Date")).toHaveCount(0);
    await blocos("detalhe-6-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(bloqueados).toEqual([]);
});

test("simulado: estados do painel, sino e marcar lida", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const { bloqueados } = await soLeitura(page);
  await entrar(page);
  // Os blocos detalhados com dado simulado: este teste cuida dos cartões e do sino.
  await simularBlocos(page);

  let resposta: "atraso" | "erro" | "42501" | "desconectado" | "grande" | "ok" = "ok";
  await page.route(/\/rest\/v1\/rpc\/kpis_overview/, async (route) => {
    if (resposta === "atraso") await new Promise((r) => setTimeout(r, 10_000));
    if (resposta === "erro")
      return route.fulfill({ status: 500, json: { code: "XX000", message: "falha" } });
    if (resposta === "42501") {
      return route.fulfill({ status: 403, json: { code: "42501", message: "permission denied" } });
    }
    if (resposta === "grande") {
      // Todos os números com 6 dígitos: o pior caso de 90 dias.
      const k = kpis(true) as Record<string, unknown>;
      for (const canal of ["instagram", "whatsapp", "email"]) {
        const bloco = k[canal] as Record<string, unknown>;
        for (const c of Object.keys(bloco)) if (typeof bloco[c] === "number") bloco[c] = 999_999;
      }
      return route.fulfill({ json: k });
    }
    return route.fulfill({ json: kpis(resposta !== "desconectado") });
  });
  let notificacoes: Record<string, unknown>[] = [];
  await page.route(/\/rest\/v1\/notifications\?/, (route) => route.fulfill({ json: notificacoes }));
  const marcadas: unknown[] = [];
  await page.route(/\/rest\/v1\/rpc\/mark_notifications_read/, (route) => {
    const corpo = route.request().postDataJSON() as { p_ids: string[] };
    marcadas.push(corpo);
    notificacoes = notificacoes.filter((n) => !corpo.p_ids.includes(String(n["id"])));
    return route.fulfill({ json: corpo.p_ids.length });
  });

  await test.step("carregando", async () => {
    resposta = "atraso";
    await page.goto("/dashboard");
    await esperarWorkspace(page);
    await expect(page.getByRole("status", { name: "Carregando o painel" })).toBeVisible();
    await claroEEscuro(page, foto, "painel-1-carregando");
  });

  await test.step("erro", async () => {
    resposta = "erro";
    await page.goto("/dashboard");
    await esperarWorkspace(page);
    const alerta = page.getByRole("alert");
    await expect(alerta).toContainText(
      "Não foi possível carregar o painel. Tente de novo em instantes.",
    );
    await expect(alerta.getByRole("button", { name: "Tentar de novo" })).toBeVisible();
    await claroEEscuro(page, foto, "painel-2-erro");
  });

  await test.step("sem permissão", async () => {
    resposta = "42501";
    await page.goto("/dashboard");
    await esperarWorkspace(page);
    await expect(page.getByText("Você não tem permissão para isso.")).toBeVisible();
    await claroEEscuro(page, foto, "painel-3-sem-permissao");
  });

  await test.step("vazio de cada canal", async () => {
    resposta = "desconectado";
    await page.goto("/dashboard");
    await esperarWorkspace(page);
    for (const [titulo, canal, rotulo, href] of [
      ["Instagram", "Instagram", "Ir para Canais", "/settings/channels"],
      ["Grupos", "WhatsApp", "Ir para Canais", "/settings/channels"],
      ["E-mail", "e-mail", "Ir para E-mail", "/settings/email"],
    ] as const) {
      await expect(
        cartao(page, titulo).getByText(`Conecte ${canal} para ver números aqui.`),
      ).toBeVisible();
      await expect(cartao(page, titulo).getByRole("link", { name: rotulo })).toHaveAttribute(
        "href",
        href,
      );
      await bordaDeControle(page, cartao(page, titulo).getByRole("link", { name: rotulo }));
    }
    await claroEEscuro(page, foto, "painel-4-vazio");
  });

  await test.step("sucesso: números dos 3 canais, entradas e saídas em 0", async () => {
    resposta = "ok";
    await page.goto("/dashboard");
    await esperarWorkspace(page);
    await expect(cartao(page, "Instagram").getByText("1.284")).toBeVisible();
    await expect(cartao(page, "Grupos").getByText("4.310")).toBeVisible();
    await expect(cartao(page, "Grupos").getByText("Entradas")).toBeVisible();
    await expect(cartao(page, "Grupos").getByText("Saídas")).toBeVisible();
    await expect(cartao(page, "E-mail").getByText("5.104")).toBeVisible();
    // Os cartões não mostram os links rastreados nem a palavra "aproximadas" (os blocos têm "Links mais clicados").
    for (const titulo of ["Instagram", "Grupos", "E-mail"]) {
      await expect(cartao(page, titulo).getByText(/links|aproximad/i)).toHaveCount(0);
    }
    await bordaDeControle(page, page.getByRole("group", { name: "Período" }));
    await claroEEscuro(page, foto, "painel-5-sucesso");
  });

  const sino = page.getByRole("button", { name: /^Notificações/ });

  // O painel inteiro com dado simulado, em claro e escuro, a 1280 e a 390 px. O conteúdo rola dentro do main: a janela
  // cresce até a altura do conteúdo para a captura mostrar tudo.
  await test.step("painel inteiro com dado simulado: 1280 e 390 px", async () => {
    resposta = "ok";
    for (const largura of [1280, 390]) {
      await page.setViewportSize({ width: largura, height: 900 });
      await page.goto("/dashboard");
      await esperarWorkspace(page);
      await expect(cartao(page, "Detalhe do e-mail")).toContainText("Black Friday", {
        timeout: 30_000,
      });
      await expect(page.getByRole("status", { name: /^Carregando/ })).toHaveCount(0);
      expect(
        await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
        `sem rolagem lateral em ${largura} px`,
      ).toBe(true);
      const altura = await page.evaluate(
        () => document.getElementById("conteudo")!.scrollHeight + 52,
      );
      await page.setViewportSize({ width: largura, height: altura });
      await page.waitForTimeout(400);
      await claroEEscuro(page, foto, `painel-7-inteiro-${largura}`);
    }
    // #323: de 640 a 1024 px nada dentro do painel rola na horizontal (as listas não têm rolagem própria).
    for (const largura of [640, 768, 1024]) {
      await page.setViewportSize({ width: largura, height: 900 });
      await page.goto("/dashboard");
      await esperarWorkspace(page);
      await expect(cartao(page, "Detalhe do e-mail")).toContainText("Black Friday", {
        timeout: 30_000,
      });
      const rolam = await page.evaluate(() =>
        [...document.querySelectorAll("#conteudo *")]
          .filter((el) => {
            const x = getComputedStyle(el).overflowX;
            return (x === "auto" || x === "scroll") && el.scrollWidth > el.clientWidth + 1;
          })
          .map((el) => el.getAttribute("aria-label") ?? el.tagName),
      );
      expect(rolam, `nada rola na horizontal em ${largura} px`).toEqual([]);
      expect(
        await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
      ).toBe(true);
    }
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("números de 6 dígitos cabem nos cartões em 1024 e 1280 px", async () => {
    resposta = "grande";
    for (const largura of [1024, 1280]) {
      await page.setViewportSize({ width: largura, height: 900 });
      await page.goto("/dashboard");
      await esperarWorkspace(page);
      await expect(cartao(page, "Instagram").getByText("999.999").first()).toBeVisible();
      const estouros = await page.evaluate(() =>
        [...document.querySelectorAll("dl > div")]
          .filter((el) => el.scrollWidth > el.clientWidth + 1)
          .map((el) => el.textContent),
      );
      expect(estouros, `nada estoura em ${largura} px`).toEqual([]);
      await claroEEscuro(page, foto, `painel-6-numeros-grandes-${largura}`);
    }
    await page.setViewportSize({ width: 1440, height: 900 });
    resposta = "ok";
  });

  await test.step("sino com 0", async () => {
    notificacoes = [];
    await page.goto("/dashboard");
    await esperarWorkspace(page);
    await expect(sino).toHaveAccessibleName("Notificações");
    await sino.click();
    await expect(page.getByText("Nenhuma notificação nova.")).toBeVisible();
    await claroEEscuro(page, foto, "sino-1-vazio");
    await page.keyboard.press("Escape");
  });

  await test.step("sino com notificações: clique marca lida e leva às Falhas", async () => {
    notificacoes = [
      {
        id: "00000000-0000-4000-8000-00000000a001",
        kind: "send_failed",
        body: "Uma mensagem para @mariana.costa não foi enviada.",
        created_at: "2026-10-23T14:20:00Z",
      },
      {
        id: "00000000-0000-4000-8000-00000000a002",
        kind: "wa_groups_truncated",
        body: "O número +55 11 91234-5678 tem mais de 500 grupos; só os 500 maiores foram sincronizados.",
        created_at: "2026-10-23T13:05:00Z",
      },
    ];
    await page.goto("/dashboard");
    await esperarWorkspace(page);
    await expect(sino).toHaveAccessibleName("Notificações, 2 não lidas");
    await sino.click();
    const lista = page.getByRole("list", { name: "Notificações não lidas" });
    await expect(lista.getByRole("listitem")).toHaveCount(2);
    await claroEEscuro(page, foto, "sino-2-com-notificacoes");
    await lista.getByRole("button", { name: /mariana\.costa/ }).click();
    await expect(page).toHaveURL(/\/settings\/failures$/);
    expect(marcadas).toEqual([
      { p_workspace_id: WOLF_GESTAO, p_ids: ["00000000-0000-4000-8000-00000000a001"] },
    ]);
    await expect(sino).toHaveAccessibleName("Notificações, 1 não lidas");
    // Falhas reais (list_failed_jobs não é simulada aqui): o motivo vem do backend e a lista sai coberta.
    await claroEEscuro(page, foto, "sino-3-depois-do-clique", undefined, [
      page.getByRole("main").getByRole("list"),
    ]);
  });

  // B23 (Manywolf docs/recados-front.md:580): os 2 avisos da pausa do e-mail com o texto como vem; levam à lista de
  // campanhas (a notificação não traz o id da campanha, #326).
  await test.step("sino: avisos da pausa do e-mail levam a /email/campaigns", async () => {
    await page.route(/\/rest\/v1\/rpc\/email_send_status/, (route) =>
      route.fulfill({
        json: { liberado: false, teto_hoje: null, usado_hoje: null, motivo: "em_liberacao" },
      }),
    );
    const TEXTOS = [
      "A campanha Convite da aula ao vivo foi pausada: o envio de e-mail deste workspace está em liberação pela Wolf.",
      "A campanha Oferta da semana foi pausada pela Wolf: devoluções ou reclamações acima do limite hoje. A Wolf confere antes de liberar de novo.",
    ];
    notificacoes = [
      {
        id: "00000000-0000-4000-8000-00000000a003",
        kind: "email_campaign_paused_not_released",
        body: TEXTOS[0],
        created_at: "2026-11-09T14:20:00Z",
      },
      {
        id: "00000000-0000-4000-8000-00000000a004",
        kind: "email_campaign_paused_reputation",
        body: TEXTOS[1],
        created_at: "2026-11-09T13:05:00Z",
      },
    ];
    marcadas.length = 0;
    for (const [i, texto] of TEXTOS.entries()) {
      await page.goto("/dashboard");
      await esperarWorkspace(page);
      await expect(sino).toHaveAccessibleName(`Notificações, ${2 - i} não lidas`);
      await sino.click();
      const lista = page.getByRole("list", { name: "Notificações não lidas" });
      const item = lista.getByRole("button", { name: new RegExp(`^${texto.slice(0, 30)}`) });
      await expect(item).toContainText(texto);
      if (i === 0) await claroEEscuro(page, foto, "sino-4-pausas-email");
      await item.click();
      await expect(page).toHaveURL(/\/email\/campaigns$/);
    }
    expect(marcadas).toEqual([
      { p_workspace_id: WOLF_GESTAO, p_ids: ["00000000-0000-4000-8000-00000000a003"] },
      { p_workspace_id: WOLF_GESTAO, p_ids: ["00000000-0000-4000-8000-00000000a004"] },
    ]);
  });

  expect(bloqueados).toEqual([]);
});
