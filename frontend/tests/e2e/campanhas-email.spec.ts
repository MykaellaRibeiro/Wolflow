import {
  expect,
  test,
  type ConsoleMessage,
  type Locator,
  type Page,
  type Route,
} from "@playwright/test";

// Prova da F6 (campanhas de e-mail). Real, só leitura: a lista do Wolf Gestão abre. Simulado por page.route: lista
// (carregando, erro, vazio, status), nova campanha (contagem ao vivo, agora e agendar, revisão, Confirmar com clique
// duplo, domínio não verificado, 22023, 42501 e conflito com Recarregar), detalhe (totais e lista por contato
// paginada) e viewer só leitura. Toda escrita real é bloqueada; as RPCs respondem pelo mock. Claro, escuro e 390 px.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const CAMPANHA = "00000000-0000-4000-8000-0000000000c1";
const TEMPLATE = "00000000-0000-4000-8000-0000000000f1";
const TAG_A = "00000000-0000-4000-8000-0000000000a1";
const TAG_B = "00000000-0000-4000-8000-0000000000a2";
const agora = "2026-10-27T14:00:00.000Z";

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

// Só leitura chega ao Supabase; o resto é bloqueado e anotado (as simulações da página respondem antes).
async function soLeitura(page: Page) {
  const bloqueados: string[] = [];
  await page.context().route(/supabase\.co\/(rest|functions|storage)\/v1\//, (route) => {
    const req = route.request();
    if (["GET", "HEAD", "OPTIONS"].includes(req.method())) return route.fallback();
    // email_send_status (B23) só lê: a faixa do envio passa.
    if (new URL(req.url()).pathname.endsWith("/rpc/email_send_status")) return route.fallback();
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

async function claroEEscuro(page: Page, foto: (n: string) => string, nome: string) {
  const semTransicao = () =>
    page.evaluate(() =>
      Promise.all(
        document
          .getAnimations()
          .filter((a) => a.effect?.getTiming().iterations !== Infinity)
          // Animação cancelada no meio (o menu que fecha) rejeita o finished: conta como terminada.
          .map((a) => a.finished.catch(() => null)),
      ),
    );
  await page.screenshot({ path: foto(`${nome}-claro`), fullPage: true, mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.add("dark"));
  await semTransicao();
  await page.screenshot({ path: foto(`${nome}-escuro`), fullPage: true, mask: [rodape(page)] });
  await page.evaluate(() => document.documentElement.classList.remove("dark"));
  await semTransicao();
}

async function em390(page: Page, foto: (n: string) => string, nome: string) {
  await page.setViewportSize({ width: 390, height: 844 });
  await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(
    true,
  );
  await claroEEscuro(page, foto, nome);
  await page.setViewportSize({ width: 1440, height: 900 });
}

const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
const campanha = (
  id: string,
  nome: string,
  status: string,
  extra: Record<string, unknown> = {},
) => ({
  id,
  name: nome,
  status,
  pause_reason: null,
  scheduled_at: status === "draft" ? null : agora,
  started_at: null,
  finished_at: null,
  created_at: agora,
  subject: "A aula de hoje começa às 20h",
  preheader: null,
  revision: 2,
  template_id: TEMPLATE,
  tag_any: [TAG_A],
  ...extra,
});

// Leituras simuladas: campanhas (lista e uma pelo id), templates, tags e domínio.
async function leituras(
  page: Page,
  o: {
    campanhas?: () => Record<string, unknown>[];
    dominio?: () => Record<string, unknown>[];
  } = {},
) {
  await page.route(/\/rest\/v1\/email_campaigns\?/, (route) => {
    const id = new URL(route.request().url()).searchParams.get("id");
    const todas = o.campanhas?.() ?? [];
    return route.fulfill({
      json: id?.startsWith("eq.") ? todas.filter((c) => c["id"] === id.slice(3)) : todas,
    });
  });
  await page.route(/\/rest\/v1\/email_templates\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: TEMPLATE,
          name: "Boas-vindas da mentoria",
          kind: "blocks",
          html: "<p>Oi</p>",
          revision: 2,
          updated_at: agora,
        },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/tags\?/, (route) =>
    route.fulfill({
      json: [
        { id: TAG_A, name: "Mentoria outubro", created_at: agora },
        { id: TAG_B, name: "Lista de espera", created_at: agora },
      ],
    }),
  );
  // B28: a audiência da campanha nova lê só as tags com contato que recebe e-mail, com a contagem.
  await page.route(/\/rest\/v1\/rpc\/email_audience_tags/, (route) =>
    route.fulfill({
      json: [
        { id: TAG_B, name: "Lista de espera", contatos: 10 },
        { id: TAG_A, name: "Mentoria outubro", contatos: 12 },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/email_domains\?/, (route) =>
    route.fulfill({
      json: o.dominio?.() ?? [
        {
          id: "00000000-0000-4000-8000-0000000000d1",
          workspace_id: WOLF_GESTAO,
          name: "mail.wolf.com.br",
          status: "verified",
          records: [],
          region: "sa-east-1",
          verify_requested_at: null,
          check_until: null,
          last_checked_at: null,
          verified_at: agora,
          last_error: null,
          created_at: agora,
          updated_at: agora,
          dmarc_status: null,
          dmarc_checked_at: null,
        },
      ],
    }),
  );
}

type Rpc = (route: Route, c: Record<string, unknown>) => Promise<void>;
// As RPCs da campanha: cada uma anota o corpo e responde pelo handler da vez.
async function rpcs(page: Page) {
  const s = {
    estimativas: [] as Record<string, unknown>[],
    salvos: [] as Record<string, unknown>[],
    agendados: [] as Record<string, unknown>[],
    relatorios: [] as Record<string, unknown>[],
    editaveis: [] as Record<string, unknown>[],
    editavel: ((route) => route.fulfill({ json: { revision: 1, items: [], warnings: [] } })) as (
      route: Route,
    ) => Promise<void>,
    // B29: o que saiu na campanha agendada (email_campaign_content, por GET), de onde o detalhe tira o link da UTM.
    conteudos: 0,
    conteudo: ((route) =>
      route.fulfill({
        json: {
          subject: "A aula de hoje começa às 20h",
          preheader: null,
          html: '<p>Oi</p><a href="https://loja.exemplo.com.br/aula">Ver a aula</a>',
        },
      })) as (route: Route) => Promise<void>,
    // B32: o painel (email_campaign_summary, por GET) e o link para o cliente (criar, listar e desligar).
    resumos: [] as Record<string, string>[],
    resumo: ((route) => route.fulfill({ json: RESUMO_ZERO })) as (route: Route) => Promise<void>,
    linksLidos: 0,
    links: [] as Record<string, unknown>[],
    lista: null as null | { status: number; json: unknown },
    criados: [] as Record<string, unknown>[],
    criar: null as null | { status: number; json: unknown },
    desligados: [] as Record<string, unknown>[],
    // B16: a troca da UTM e a ordem das chamadas do Confirmar.
    utms: [] as Record<string, unknown>[],
    ordem: [] as string[],
    utm: ((route, c) => route.fulfill({ json: { override: c["p_utm"], utm: null } })) as Rpc,
    // B30: os inválidos da contagem; B31: elegíveis fixos (null = 10 por tag + 2), quem vai receber e os tirados.
    invalidos: 0,
    elegiveis: null as number | null,
    destinatarios: [] as Record<string, unknown>[],
    destinatario: ((route) =>
      route.fulfill({ json: { contatos: [], total: 0, proximo: null } })) as Rpc,
    tirados: [] as Record<string, unknown>[],
    tirar: ((route, c) =>
      route.fulfill({ json: { excluidos: (c["p_contact_ids"] as string[]).length } })) as Rpc,
    excluidosGet: ((route) => route.fulfill({ json: { excluidos: [] } })) as Rpc,
    // A revisão da campanha no banco simulado (email_campaigns.revision).
    revisao: 0,
    salvar: ((route, c) =>
      route.fulfill({
        json: { id: CAMPANHA, revision: c["p_id"] ? Number(c["p_revision"]) + 1 : 1 },
      })) as Rpc,
    agendar: ((route, c) =>
      route.fulfill({
        json: { revision: Number(c["p_revision"]) + 1, scheduled_at: agora, elegiveis: 12 },
      })) as Rpc,
    relatorio: ((route) =>
      route.fulfill({
        json: {
          totais: {
            enviados: 0,
            entregues: 0,
            aberturas: 0,
            cliques: 0,
            bounces: 0,
            descadastros: 0,
          },
          contatos: [],
          proximo: null,
        },
      })) as Rpc,
  };
  // O banco como as migrations: email_campaign_save (com id), email_campaign_exclusions_set (auditoria 15/11,
  // 20270172120000) e email_campaign_schedule conferem p_revision com email_campaigns.revision, sobem 1 e devolvem a
  // nova em revision; campaign_utm_set não mexe na revisão. Revisão velha: o PT409 do banco.
  const conflito = (route: Route) =>
    route.fulfill(erroPg(409, "PT409", "A campanha foi alterada por outra pessoa. Recarregue."));
  const velha = (c: Record<string, unknown>) => Number(c["p_revision"]) !== s.revisao;
  const banco = {
    salvar: ((route, c) => {
      if (c["p_id"]) {
        if (velha(c)) return conflito(route);
        s.revisao += 1;
      } else s.revisao = 1;
      return route.fulfill({ json: { id: CAMPANHA, revision: s.revisao } });
    }) as Rpc,
    tirar: ((route, c) => {
      if (velha(c)) return conflito(route);
      s.revisao += 1;
      return route.fulfill({
        json: { excluidos: (c["p_contact_ids"] as string[]).length, revision: s.revisao },
      });
    }) as Rpc,
    agendar: ((route, c) => {
      if (velha(c)) return conflito(route);
      s.revisao += 1;
      return route.fulfill({ json: { revision: s.revisao, scheduled_at: agora, elegiveis: 12 } });
    }) as Rpc,
  };
  s.salvar = banco.salvar;
  s.tirar = banco.tirar;
  s.agendar = banco.agendar;
  // B26a: a revisão lê os editáveis do modelo escolhido para o aviso "Botão sem link" (sem aviso aqui).
  await page.route(/\/functions\/v1\/mw-email-template\/editaveis/, (route) => {
    s.editaveis.push(corpo(route));
    return s.editavel(route);
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_estimate/, (route) => {
    const c = corpo(route);
    s.estimativas.push(c);
    const n = (c["p_tag_any"] as string[]).length;
    return route.fulfill({
      json: {
        elegiveis: s.elegiveis ?? 10 * n + 2,
        sem_consentimento: 3,
        bloqueados: 2,
        a_revisar: n,
        invalidos: s.invalidos,
      },
    });
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_audience_list/, (route) => {
    const c = corpo(route);
    s.destinatarios.push(c);
    return s.destinatario(route, c);
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_exclusions_set/, (route) => {
    const c = corpo(route);
    s.tirados.push(c);
    s.ordem.push("tirados");
    return s.tirar(route, c);
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_exclusions_get/, (route) =>
    s.excluidosGet(route, corpo(route)),
  );
  await page.route(/\/rest\/v1\/rpc\/email_campaign_save/, (route) => {
    const c = corpo(route);
    s.salvos.push(c);
    s.ordem.push("salvar");
    return s.salvar(route, c);
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_schedule/, (route) => {
    const c = corpo(route);
    s.agendados.push(c);
    s.ordem.push("agendar");
    return s.agendar(route, c);
  });
  // B16: o padrão do workspace, a prévia da UTM (a do padrão vai por POST) e a troca na campanha.
  await page.route(/\/rest\/v1\/rpc\/utm_settings_get/, (route) =>
    route.fulfill({
      json: {
        enabled: true,
        whatsapp: { source: "whatsapp", medium: "grupo-vip" },
        email: { source: "wolflow", medium: "email" },
        instagram: { source: "instagram", medium: "dm" },
      },
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/utm_preview/, (route) => {
    const q = new URL(route.request().url()).searchParams;
    const comId = Boolean(q.get("p_id"));
    return route.fulfill({
      json: `https://loja.exemplo.com.br/aula?utm_source=wolflow&utm_medium=email&utm_campaign=${comId ? "convite-da-aula-ao-vivo" : "nome-da-campanha"}&utm_content=link-1${comId ? "&utm_id=e-1a2b3c4d" : ""}`,
    });
  });
  await page.route(/\/rest\/v1\/rpc\/campaign_utm_set/, (route) => {
    const c = corpo(route);
    s.utms.push(c);
    s.ordem.push("utm");
    return s.utm(route, c);
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_report/, (route) => {
    const c = corpo(route);
    s.relatorios.push(c);
    return s.relatorio(route, c);
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_content/, (route) => {
    s.conteudos += 1;
    return s.conteudo(route);
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_summary/, (route) => {
    s.resumos.push(Object.fromEntries(new URL(route.request().url()).searchParams));
    return s.resumo(route);
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_links_list/, (route) => {
    s.linksLidos += 1;
    return route.fulfill(s.lista ?? { json: s.links });
  });
  await page.route(/\/rest\/v1\/rpc\/email_campaign_link_create/, (route) => {
    const c = corpo(route);
    s.criados.push(c);
    if (s.criar) return route.fulfill(s.criar);
    s.links = [linkEmail("00000000-0000-4000-8000-0000000000e9", "ativo"), ...s.links];
    return route.fulfill({
      json: {
        id: "00000000-0000-4000-8000-0000000000e9",
        token: TOKEN_EMAIL,
        expires_at: agora,
        caminho: CAMINHO_EMAIL,
      },
    });
  });
  await page.route(/\/functions\/v1\/mw-link$/, (route) =>
    route.request().method() === "OPTIONS"
      ? route.fallback()
      : route.fulfill({ json: { base: BASE_PUBLICA } }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_results_link_revoke/, (route) => {
    const c = corpo(route);
    s.desligados.push(c);
    s.links = s.links.map((l) =>
      l["id"] === c["p_link_id"] ? { ...l, status: "desligado", revoked_at: agora } : l,
    );
    return route.fulfill({ json: null });
  });
  return Object.assign(s, { banco });
}

// B32: o painel da campanha (email_campaign_summary) e os links para o cliente.
const RESUMO_ZERO = {
  enviados: 0,
  entregues: 0,
  taxa_entrega: null,
  abertos: 0,
  taxa_abertura: null,
  cliques: 0,
  taxa_clique: null,
  descadastros: 0,
  devolucoes: 0,
  spam: 0,
  links: [],
};
const RESUMO = {
  enviados: 1240,
  entregues: 1198,
  taxa_entrega: 96.6,
  abertos: 640,
  taxa_abertura: 53.4,
  cliques: 212,
  taxa_clique: 17.7,
  descadastros: 4,
  devolucoes: 9,
  spam: 2,
  links: [
    { link: "wolfgestao.com.br/mentoria", cliques: 37 },
    {
      link: "loja.exemplo.com.br/oferta/black-de-novembro/turma-de-dezembro-com-bonus",
      cliques: 128,
    },
  ],
};
const TOKEN_EMAIL = "tok_b32_simulado_4d1e8a7c2b9f6e3a5c0d7b4e1f8a2c6d9e3b";
// B39 (Manywolf docs/recados-front.md:943-946): a criação devolve o caminho e o endereço é <base>/<caminho>.
const BASE_PUBLICA = "https://wolflowv1.lovable.app";
const CAMINHO_EMAIL = `r/loja-teste/convite-${TOKEN_EMAIL}`;
const linkEmail = (id: string, status: string) => ({
  id,
  created_at: agora,
  expires_at: status === "vencido" ? "2026-10-28T14:00:00.000Z" : "2026-11-26T14:00:00.000Z",
  revoked_at: status === "desligado" ? "2026-10-29T14:00:00.000Z" : null,
  status,
});

// Faixa do envio (B23): o status com um dos 4 textos.
const faixa = (page: Page) =>
  page.getByRole("status").filter({
    hasText: /^(E-mail em liberação|Envios de e-mail pausados|Envios pausados|Envio liberado)/,
  });
const ESTADOS_ENVIO = {
  em_liberacao: {
    json: { liberado: false, teto_hoje: null, usado_hoje: null, motivo: "em_liberacao" },
    texto: "E-mail em liberação: a equipe da Wolf confere o domínio e libera o envio.",
  },
  freio: {
    json: { liberado: false, teto_hoje: null, usado_hoje: null, motivo: "freio" },
    texto: "Envios de e-mail pausados pela Wolf.",
  },
  reputacao: {
    json: { liberado: false, teto_hoje: 2000, usado_hoje: 120, motivo: "reputacao" },
    texto:
      "Envios pausados pela Wolf: devoluções ou reclamações acima do limite hoje. A Wolf confere antes de liberar de novo.",
  },
  liberado: {
    json: { liberado: true, teto_hoje: 2000, usado_hoje: 340, motivo: null },
    texto: "Envio liberado · hoje 340 de 2.000",
  },
} as const;

const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});

// Hora local "AAAA-MM-DDTHH:mm:ss" no fuso → milissegundos (para comparar dois horários do mesmo fuso).
const msLocal = (local: string) => {
  const m = local.match(/^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})$/)!;
  return Date.UTC(+m[1]!, +m[2]! - 1, +m[3]!, +m[4]!, +m[5]!, +m[6]!);
};
const agoraNoFuso = (tz: string) => {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat("en-CA", {
      timeZone: tz,
      hourCycle: "h23",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
    })
      .formatToParts(new Date())
      .map((x) => [x.type, x.value]),
  );
  return `${p["year"]}-${p["month"]}-${p["day"]}T${p["hour"]}:${p["minute"]}:${p["second"]}`;
};

test("real: lista de campanhas do Wolf Gestão", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await page.goto("/email/campaigns");
  const lista = page.getByRole("list", { name: "Campanhas" });
  const vazio = page.getByText(
    "Nenhuma campanha de e-mail. Crie a primeira a partir de um modelo.",
  );
  await expect(lista.or(vazio)).toBeVisible({ timeout: 30_000 });
  const n = (await lista.count()) ? await lista.getByRole("listitem").count() : 0;
  console.log(`campanhas reais no Wolf Gestão: ${n}`);
  // B23: o que a faixa do envio mostra hoje no Wolf Gestão (email_send_status real, só leitura).
  await expect(faixa(page)).toBeVisible({ timeout: 30_000 });
  console.log(`faixa do envio real no Wolf Gestão: "${await faixa(page).innerText()}"`);
  await claroEEscuro(page, foto, "real-lista");
  expect(bloqueados).toEqual([]);
});

test("lista simulada: carregando, erro, vazio, status e 390 px", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  let todas: Record<string, unknown>[] = [];
  let modo: "ok" | "lento" | "erro" = "lento";
  await page.route(/\/rest\/v1\/email_campaigns\?/, async (route) => {
    if (modo === "lento") await new Promise((r) => setTimeout(r, 4_000));
    if (modo === "erro") return route.fulfill(erroPg(500, "XX000", "falhou"));
    return route.fulfill({ json: todas });
  });

  await test.step("carregando", async () => {
    await page.goto("/email/campaigns");
    await expect(page.getByRole("status", { name: "Carregando campanhas" })).toBeVisible({
      timeout: 30_000,
    });
    await claroEEscuro(page, foto, "lista-1-carregando");
  });

  await test.step("erro", async () => {
    modo = "erro";
    await page.goto("/email/campaigns");
    await expect(page.getByRole("button", { name: /Tentar/ })).toBeVisible({ timeout: 30_000 });
    await claroEEscuro(page, foto, "lista-2-erro");
  });

  await test.step("vazio", async () => {
    modo = "ok";
    await page.goto("/email/campaigns");
    await expect(
      page.getByText("Nenhuma campanha de e-mail. Crie a primeira a partir de um modelo."),
    ).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("link", { name: "Nova campanha" })).toBeVisible();
    await claroEEscuro(page, foto, "lista-3-vazio");
  });

  await test.step("os 7 status", async () => {
    const status: [string, string][] = [
      ["draft", "Rascunho"],
      ["scheduled", "Agendada"],
      ["sending", "Enviando"],
      ["paused", "Pausada"],
      ["done", "Enviada"],
      ["canceled", "Cancelada"],
      ["failed", "Falhou"],
    ];
    todas = status.map(([st], i) =>
      campanha(`00000000-0000-4000-8000-00000000010${i}`, `Campanha de outubro ${i + 1}`, st),
    );
    await page.goto("/email/campaigns");
    const lista = page.getByRole("list", { name: "Campanhas" });
    await expect(lista.getByRole("listitem")).toHaveCount(7, { timeout: 30_000 });
    for (const [i, [, rotulo]] of status.entries()) {
      await expect(lista.getByRole("listitem").nth(i)).toContainText(rotulo);
    }
    await claroEEscuro(page, foto, "lista-4-status");
    await em390(page, foto, "lista-5-390");
  });
  expect(bloqueados).toEqual([]);
});

async function preencherCampanha(page: Page) {
  await page.getByLabel("Nome da campanha").fill("Convite da aula ao vivo", { timeout: 30_000 });
  await expect(page.getByLabel("Modelo", { exact: true })).toHaveValue(TEMPLATE);
  await page.getByLabel("Mentoria outubro").check();
  await page.getByLabel("Assunto").fill("A aula de hoje começa às 20h");
  await page.getByLabel("Pré-cabeçalho").fill("Entre 5 minutos antes");
}

test("nova campanha: contagem ao vivo, agora e agendar, revisão e Confirmar com clique duplo", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Convite da aula ao vivo", "scheduled")],
  });
  const s = await rpcs(page);
  s.salvar = async (route, c) => {
    await new Promise((r) => setTimeout(r, 800));
    return s.banco.salvar(route, c);
  };

  await test.step("contagem ao vivo", async () => {
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    const contagem = page.getByRole("status").filter({ hasText: "Vão receber" });
    await expect(contagem).toContainText("Vão receber12");
    await expect(contagem).toContainText("Sem consentimento3");
    await expect(contagem).toContainText("Descadastrados ou bloqueados2");
    await expect(contagem).toContainText("A revisar1");
    await expect(contagem).toContainText("Total18");
    await expect(contagem.getByRole("link", { name: "Contatos" })).toHaveAttribute(
      "href",
      "/contacts",
    );
    await page.getByLabel("Lista de espera").check();
    await expect(contagem).toContainText("Vão receber22");
    expect(s.estimativas.at(-1)).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_tag_any: [TAG_A, TAG_B].sort(),
      p_tag_none: [],
    });
    await claroEEscuro(page, foto, "nova-1-formulario");
    await em390(page, foto, "nova-2-390");
  });

  await test.step("agora: revisão e Confirmar com clique duplo", async () => {
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(page.getByText("Sai em cerca de 5 min.")).toBeVisible();
    await expect(page.getByText("Enviada por contato@mail.wolf.com.br")).toBeVisible();
    await claroEEscuro(page, foto, "nova-3-revisao");
    const antes = agoraNoFuso("America/Sao_Paulo");
    await page.getByRole("button", { name: "Confirmar" }).evaluate((b) => {
      (b as HTMLButtonElement).click();
      (b as HTMLButtonElement).click();
    });
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
    expect(s.salvos).toHaveLength(1);
    expect(s.agendados).toHaveLength(1);
    // B31: os tirados vão sempre, vazio também, antes de agendar.
    expect(s.tirados).toEqual([{ p_campaign_id: CAMPANHA, p_revision: 1, p_contact_ids: [] }]);
    expect(s.salvos[0]).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_id: null,
      p_revision: null,
      p_name: "Convite da aula ao vivo",
      p_template_id: TEMPLATE,
      p_subject: "A aula de hoje começa às 20h",
      p_preheader: "Entre 5 minutos antes",
      p_from_local: "",
      p_reply_to: null,
      p_tag_any: [TAG_A, TAG_B],
      p_tag_none: [],
    });
    const a = s.agendados[0]!;
    expect(a["p_id"]).toBe(CAMPANHA);
    // Os tirados subiram a revisão (1 → 2): o agendar vai com a devolvida.
    expect(a["p_revision"]).toBe(2);
    const tz = String(a["p_timezone"]);
    console.log(`fuso do workspace: ${tz}`);
    const folga =
      msLocal(String(a["p_local"])) - msLocal(tz === "America/Sao_Paulo" ? antes : agoraNoFuso(tz));
    expect(folga).toBeGreaterThanOrEqual(325_000);
    expect(folga).toBeLessThanOrEqual(345_000);
  });

  await test.step("agendar: o horário escolhido no fuso", async () => {
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByLabel("Agendar").check();
    await page.getByLabel(/Data e hora/).fill("2026-11-03T09:30");
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(page.getByText("03/11/2026, 09:30")).toBeVisible();
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
    expect(s.agendados.at(-1)!["p_local"]).toBe("2026-11-03T09:30:00");
  });
  expect(bloqueados).toEqual([]);
});

test("nova campanha: domínio não verificado, 22023, 42501 e conflito com Recarregar", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  let dominio: Record<string, unknown>[] = [];
  let lida = campanha(CAMPANHA, "Convite da aula ao vivo", "draft", { revision: 5 });
  await leituras(page, { dominio: () => dominio, campanhas: () => [lida] });
  const s = await rpcs(page);

  await test.step("domínio não verificado: bloqueio e Confirmar indisponível", async () => {
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    const bloqueio = page.getByRole("status").filter({ hasText: "Verifique o domínio em" });
    await expect(bloqueio).toHaveText("Verifique o domínio em Configurações › E-mail.");
    await expect(bloqueio.getByRole("link", { name: "Configurações › E-mail" })).toHaveAttribute(
      "href",
      "/settings/email",
    );
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(page.getByRole("button", { name: "Confirmar" })).toBeDisabled();
    await claroEEscuro(page, foto, "nova-4-dominio");
    expect(s.salvos).toHaveLength(0);
  });

  dominio = [
    {
      id: "00000000-0000-4000-8000-0000000000d1",
      workspace_id: WOLF_GESTAO,
      name: "mail.wolf.com.br",
      status: "verified",
      records: [],
      region: "sa-east-1",
      verify_requested_at: null,
      check_until: null,
      last_checked_at: null,
      verified_at: agora,
      last_error: null,
      created_at: agora,
      updated_at: agora,
      dmarc_status: null,
      dmarc_checked_at: null,
    },
  ];

  await test.step("22023 do agendamento como veio; o novo Confirmar não cria outra campanha", async () => {
    s.agendar = (route) =>
      route.fulfill(erroPg(400, "22023", "Agende para pelo menos 5 minutos a partir de agora."));
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page.getByRole("alert")).toHaveText(
      "Agende para pelo menos 5 minutos a partir de agora.",
    );
    await claroEEscuro(page, foto, "nova-5-erro-22023");
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect.poll(() => s.salvos.length).toBe(2);
    expect(s.salvos[1]!["p_id"]).toBe(CAMPANHA);
    // A revisão de depois dos tirados (o agendar recusou sem mudar nada).
    expect(s.salvos[1]!["p_revision"]).toBe(2);
  });

  await test.step("42501", async () => {
    s.salvar = (route) =>
      route.fulfill(erroPg(403, "42501", "Só admin e editor podem criar e enviar campanhas."));
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page.getByRole("alert")).toHaveText("Você não tem permissão para isso.");
    await claroEEscuro(page, foto, "nova-6-erro-42501");
  });

  await test.step("conflito de revision: texto do banco e Recarregar", async () => {
    s.salvar = s.banco.salvar;
    s.agendar = (route) =>
      route.fulfill(erroPg(409, "PT409", "A campanha foi alterada por outra pessoa. Recarregue."));
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page.getByRole("alert")).toHaveText(
      "A campanha foi alterada por outra pessoa. Recarregue.",
    );
    await expect(page.getByRole("button", { name: "Confirmar" })).toBeDisabled();
    await claroEEscuro(page, foto, "nova-7-conflito");
    lida = campanha(CAMPANHA, "Convite da aula ao vivo", "draft", { revision: 5 });
    s.revisao = 5;
    await page.getByRole("button", { name: "Recarregar" }).click();
    await expect(page.getByRole("alert")).toHaveCount(0);
    s.agendar = s.banco.agendar;
    await page.getByRole("button", { name: "Revisar" }).click();
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
    expect(s.salvos.at(-1)!["p_revision"]).toBe(5);
  });
  expect(bloqueados).toEqual([]);
});

test("detalhe: totais, lista por contato paginada, pausa e 390 px", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  let c = campanha(CAMPANHA, "Convite da aula ao vivo", "sending");
  await leituras(page, { campanhas: () => [c] });
  const s = await rpcs(page);
  const STATUS = [
    "sent",
    "queued",
    "sending",
    "skipped_consent",
    "skipped_suppressed",
    "skipped_review",
    "unknown",
    "failed",
    "bounced",
    "complained",
  ];
  const contato = (i: number) => ({
    id: `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`,
    contact_id: null,
    nome: i % 3 === 0 ? null : `Contato ${i}`,
    email: `contato${i}@exemplo.com.br`,
    status: STATUS[i % STATUS.length],
    sent_at: agora,
    delivered_at: null,
    opened_at: null,
    clicked_at: null,
    open_count: i % 4,
    click_count: i % 2,
    unsubscribed_at: null,
  });
  s.relatorio = (route, b) =>
    route.fulfill({
      json: {
        totais: {
          enviados: 1240,
          entregues: 1198,
          aberturas: 640,
          cliques: 212,
          bounces: 9,
          descadastros: 4,
        },
        contatos: b["p_after"]
          ? Array.from({ length: 5 }, (_, i) => contato(31 + i))
          : Array.from({ length: 30 }, (_, i) => contato(1 + i)),
        proximo: b["p_after"] ? null : contato(30).id,
      },
    });

  s.resumo = (route) => route.fulfill({ json: RESUMO });

  await test.step("totais (o painel da B32) e primeira página", async () => {
    await page.goto(`/email/campaigns/${CAMPANHA}`);
    const totais = page.getByLabel("Números da campanha");
    await expect(totais).toContainText("Enviados1.240", { timeout: 30_000 });
    for (const t of [
      "Entregues1.198",
      "Abertos640",
      "Cliques212",
      "Devoluções9",
      "Descadastros4",
    ]) {
      await expect(totais).toContainText(t);
    }
    const contatos = page.getByRole("list", { name: "Contatos da campanha" });
    await expect(contatos.getByRole("listitem")).toHaveCount(30);
    for (const r of [
      "Enviado",
      "Na fila",
      "Sem consentimento",
      "Bloqueado",
      "A revisar",
      "Não confirmado",
      "Falhou",
      "Voltou",
      "Marcou como spam",
    ]) {
      await expect(contatos).toContainText(r);
    }
    expect(s.relatorios.at(-1)).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_campaign_id: CAMPANHA,
      p_limit: 30,
    });
    await claroEEscuro(page, foto, "detalhe-1-totais");
  });

  await test.step("próxima página pelo cursor", async () => {
    await page.getByRole("button", { name: "Próxima" }).click();
    const contatos = page.getByRole("list", { name: "Contatos da campanha" });
    await expect(contatos.getByRole("listitem")).toHaveCount(5);
    expect(s.relatorios.at(-1)!["p_after"]).toBe(contato(30).id);
    await em390(page, foto, "detalhe-2-390");
  });

  await test.step("pausada pelo domínio e sem contatos ainda", async () => {
    c = campanha(CAMPANHA, "Convite da aula ao vivo", "paused", {
      pause_reason: "domain_unverified",
    });
    s.relatorio = (route) =>
      route.fulfill({
        json: {
          totais: {
            enviados: 0,
            entregues: 0,
            aberturas: 0,
            cliques: 0,
            bounces: 0,
            descadastros: 0,
          },
          contatos: [],
          proximo: null,
        },
      });
    await page.goto(`/email/campaigns/${CAMPANHA}`);
    await expect(
      page.getByText("Pausada: domínio não verificado. Verifique em Configurações › E-mail."),
    ).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("Pausada", { exact: true })).toBeVisible();
    await expect(
      page.getByText("A lista por contato aparece quando a campanha começar a sair."),
    ).toBeVisible();
    await claroEEscuro(page, foto, "detalhe-3-pausada-vazia");
  });

  await test.step("não encontrada", async () => {
    await page.goto("/email/campaigns/00000000-0000-4000-8000-0000000000c9");
    await expect(page.getByText("Não encontrado.")).toBeVisible({ timeout: 30_000 });
    await claroEEscuro(page, foto, "detalhe-4-nao-encontrada");
  });
  expect(bloqueados).toEqual([]);
});

test("detalhe enviando relê a campanha e o relatório a cada 15 s", async ({ page }) => {
  test.setTimeout(120_000);
  await page.clock.install();
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  let leiturasCampanha = 0;
  let status = "sending";
  await leituras(page);
  await page.route(/\/rest\/v1\/email_campaigns\?/, (route) => {
    leiturasCampanha += 1;
    return route.fulfill({ json: [campanha(CAMPANHA, "Convite da aula ao vivo", status)] });
  });
  const s = await rpcs(page);
  await page.goto(`/email/campaigns/${CAMPANHA}`);
  await expect(page.getByLabel("Números da campanha")).toBeVisible({
    timeout: 30_000,
  });
  const c0 = leiturasCampanha;
  const r0 = s.relatorios.length;
  const p0 = s.resumos.length;
  await page.clock.fastForward(15_500);
  await expect.poll(() => leiturasCampanha).toBeGreaterThan(c0);
  await expect.poll(() => s.relatorios.length).toBeGreaterThan(r0);
  // B32: o painel relê junto.
  await expect.poll(() => s.resumos.length).toBeGreaterThan(p0);
  // Enviada: as releituras param.
  status = "done";
  await page.clock.fastForward(15_500);
  await expect(page.getByText("Enviada", { exact: true })).toBeVisible();
  const c1 = leiturasCampanha;
  await page.clock.fastForward(31_000);
  // Nada em voo na rede: se uma releitura tivesse saído, já teria sido contada.
  await page.waitForLoadState("networkidle");
  expect(leiturasCampanha).toBe(c1);
  expect(bloqueados).toEqual([]);
});

test("viewer: lista e detalhe só leitura, sem nova campanha", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Convite da aula ao vivo", "done")],
  });
  await rpcs(page);
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });
  await page.goto("/email/campaigns");
  await expect(page.getByRole("list", { name: "Campanhas" })).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("link", { name: "Nova campanha" })).toHaveCount(0);
  await page.goto("/email/campaigns/new");
  await expect(page.getByText("Você não tem permissão para isso.")).toBeVisible({
    timeout: 30_000,
  });
  await expect(page.getByLabel("Nome da campanha")).toHaveCount(0);
  await claroEEscuro(page, foto, "viewer-1-sem-permissao");
  await em390(page, foto, "viewer-2-nova-390");
  await page.goto(`/email/campaigns/${CAMPANHA}`);
  await expect(page.getByLabel("Números da campanha")).toBeVisible({
    timeout: 30_000,
  });
  await expect(page.getByText("Enviada", { exact: true })).toBeVisible();
  expect(bloqueados).toEqual([]);
});

// B32 (Manywolf docs/lovable-prompts/email-9.md, PASSO 2): o painel do detalhe pelo email_campaign_summary (GET), no
// lugar dos 6 totais de hoje. 7 cartões com as 3 taxas, "sem dados", cliques por link do mais clicado, o "i" da taxa,
// erro sem derrubar o detalhe e 390 px. Simulado; sem espera fixa.
test("B32 detalhe: 7 cartões com as taxas, sem dados, cliques por link, erro sem derrubar o detalhe e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(150_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Black de novembro", "done", { started_at: agora })],
  });
  const s = await rpcs(page);
  s.resumo = (route) => route.fulfill({ json: RESUMO });
  const numeros = page.getByLabel("Números da campanha");
  const colunas = () =>
    numeros.evaluate((el) => getComputedStyle(el).gridTemplateColumns.split(" ").length);
  const titulo = page.getByRole("heading", { level: 1, name: "Black de novembro" });

  await test.step("os 7 cartões, as 3 taxas com 1 casa e os cliques por link", async () => {
    await page.goto(`/email/campaigns/${CAMPANHA}`);
    await expect(numeros.locator("dt")).toHaveText(
      [
        "Enviados",
        "Entregues",
        "Abertos",
        "Cliques",
        "Descadastros",
        "Devoluções",
        "Marcados como spam",
      ],
      { timeout: 30_000 },
    );
    for (const t of [
      "Enviados1.240",
      "Entregues1.198taxa de entrega 96,6%",
      "Abertos640taxa de abertura 53,4%",
      "Cliques212taxa de clique 17,7%",
      "Descadastros4",
      "Devoluções9",
      "Marcados como spam2",
    ]) {
      await expect(numeros).toContainText(t);
    }
    expect(s.resumos.at(-1)).toEqual({ p_workspace_id: WOLF_GESTAO, p_campaign_id: CAMPANHA });
    expect(await colunas()).toBe(4);
    const cliques = page.getByRole("region", { name: "Cliques por link" });
    const itens = cliques.getByRole("listitem");
    await expect(itens).toHaveText([
      /loja\.exemplo\.com\.br\/oferta\/black-de-novembro\/turma-de-dezembro-com-bonus\s*128/,
      /wolfgestao\.com\.br\/mentoria\s*37/,
    ]);
    await expect(itens.first().getByText(/^loja\.exemplo/)).toHaveClass(/font-mono/);
    // A lista por contato continua pelo email_campaign_report.
    await expect(page.getByRole("heading", { level: 2, name: "Contatos" })).toBeVisible();
    await claroEEscuro(page, foto, "b32-detalhe-1-painel");
  });

  await test.step("o i: a definição no toque", async () => {
    await page.getByRole("button", { name: "O que é a taxa de abertura" }).click();
    await expect(page.getByRole("tooltip")).toHaveText(
      "Contatos que abriram (cada um conta uma vez) divididos pelos entregues.",
    );
    await page.screenshot({ path: foto("b32-detalhe-2-tooltip"), mask: [rodape(page)] });
    await page.keyboard.press("Escape");
    await expect(page.getByRole("tooltip")).toHaveCount(0);
  });

  await test.step("390 px: 2 cartões por linha, sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(await colunas()).toBe(2);
    await em390(page, foto, "b32-detalhe-3-390");
  });

  await test.step("sem denominador: sem dados; sem cliques: Nenhum clique ainda.", async () => {
    s.resumo = (route) => route.fulfill({ json: RESUMO_ZERO });
    await page.reload();
    await expect(titulo).toBeVisible({ timeout: 30_000 });
    for (const t of [
      "taxa de entrega sem dados",
      "taxa de abertura sem dados",
      "taxa de clique sem dados",
    ]) {
      await expect(numeros).toContainText(t);
    }
    await expect(page.getByText("Nenhum clique ainda.")).toBeVisible();
  });

  await test.step("P0002 Não encontrado. e 42501 com a frase do banco, o resto do detalhe de pé", async () => {
    s.resumo = (route) => route.fulfill(erroPg(404, "P0002", "Campanha não encontrada."));
    await page.reload();
    await expect(titulo).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("Não encontrado.", { exact: true })).toBeVisible();
    await expect(numeros).toHaveCount(0);
    await expect(page.getByRole("heading", { level: 2, name: "Contatos" })).toBeVisible();
    s.resumo = (route) => route.fulfill(erroPg(403, "42501", "Sem acesso a esta campanha."));
    await page.reload();
    await expect(page.getByText("Sem acesso a esta campanha.")).toBeVisible({ timeout: 30_000 });
    // Tentar de novo relê e o painel volta.
    s.resumo = (route) => route.fulfill({ json: RESUMO });
    await page.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(numeros).toContainText("Enviados1.240");
  });
  expect(bloqueados).toEqual([]);
});

// O token não pode sobrar no QueryClient (o mesmo teste do link-resultados.spec.ts): o client é achado pela árvore do
// React a partir do <main> e cada mutation e cada query é conferida.
async function tokenNoCache(page: Page, token: string) {
  return page.evaluate((t) => {
    const no = document.querySelector("main") ?? document.body;
    const chave = Object.keys(no).find((k) => k.startsWith("__reactFiber$"));
    type Fibra = { memoizedProps?: Record<string, unknown> | null; return: Fibra | null };
    let f = chave ? ((no as unknown as Record<string, Fibra>)[chave] ?? null) : null;
    while (
      f &&
      !(f.memoizedProps?.["client"] as { getMutationCache?: unknown } | undefined)?.getMutationCache
    ) {
      f = f.return;
    }
    if (!f) throw new Error("QueryClient não encontrado");
    const client = f.memoizedProps!["client"] as {
      getMutationCache: () => { getAll: () => { state: unknown }[] };
      getQueryCache: () => { getAll: () => { state: { data: unknown } }[] };
    };
    return [
      ...client
        .getMutationCache()
        .getAll()
        .map((m) => JSON.stringify(m.state)),
      ...client
        .getQueryCache()
        .getAll()
        .map((q) => JSON.stringify(q.state.data ?? null)),
    ].some((x) => x.includes(t));
  }, token);
}

// B32 (email-9.md, PASSO 3): o "Link para o cliente" à direita do status, só depois que a campanha começou a sair.
// Gerar (7, 30 ou 90 dias), o endereço uma vez só e fora do cache, Copiar, a lista com o estado, Desligar com
// confirmação, os erros e 390 px. As capturas com o endereço coberto. Simulado; sem espera fixa.
test("B32 link para o cliente: sem botão antes de sair, gerar uma vez, fora do cache, lista, Desligar, erros e 390 px", async ({
  page,
  context,
}, testInfo) => {
  test.setTimeout(180_000);
  await context.grantPermissions(["clipboard-read", "clipboard-write"]);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  let c = campanha(CAMPANHA, "Black de novembro", "draft");
  await leituras(page, { campanhas: () => [c] });
  const s = await rpcs(page);
  s.links = [
    linkEmail("00000000-0000-4000-8000-0000000000e1", "ativo"),
    linkEmail("00000000-0000-4000-8000-0000000000e2", "vencido"),
    linkEmail("00000000-0000-4000-8000-0000000000e3", "desligado"),
  ];
  const titulo = page.getByRole("heading", { level: 1, name: "Black de novembro" });
  const botao = page.getByRole("button", { name: "Link para o cliente" });
  const janela = page.getByRole("dialog", { name: "Link para o cliente" });
  const itens = janela.getByRole("list", { name: "Links desta campanha" }).getByRole("listitem");
  const endereco = janela.getByLabel("Endereço do link");

  await test.step("rascunho e agendada (ainda sem sair): sem o botão", async () => {
    await page.goto(`/email/campaigns/${CAMPANHA}`);
    await expect(titulo).toBeVisible({ timeout: 30_000 });
    await expect(botao).toHaveCount(0);
    c = campanha(CAMPANHA, "Black de novembro", "scheduled");
    await page.reload();
    await expect(page.getByText("Agendada", { exact: true })).toBeVisible({ timeout: 30_000 });
    await expect(botao).toHaveCount(0);
    expect(s.linksLidos).toBe(0);
  });

  await test.step("enviada: o botão à direita do status; a janela com 30 dias e a lista", async () => {
    c = campanha(CAMPANHA, "Black de novembro", "done", { started_at: agora });
    await page.reload();
    await expect(botao).toBeVisible({ timeout: 30_000 });
    const status = page.getByText("Enviada", { exact: true });
    const [b, e] = [await botao.boundingBox(), await status.boundingBox()];
    expect(b!.x).toBeGreaterThan(e!.x + e!.width);
    expect(Math.abs(b!.y + b!.height / 2 - (e!.y + e!.height / 2))).toBeLessThan(8);
    await botao.click();
    await expect(janela).toBeVisible();
    const validade = janela.getByRole("group", { name: "Validade" });
    await expect(validade.getByRole("button", { name: "30 dias" })).toHaveAttribute(
      "aria-pressed",
      "true",
    );
    await expect(itens).toHaveCount(3);
    for (const [i, rotulo] of ["Ativo", "Vencido", "Desligado"].entries()) {
      await expect(itens.nth(i)).toContainText(rotulo);
    }
    await expect(janela.getByRole("button", { name: "Desligar" })).toHaveCount(1);
    await expect(itens.nth(0).getByRole("button", { name: "Desligar" })).toBeVisible();
    await claroEEscuro(page, foto, "b32-link-1-janela");
  });

  await test.step("erros do gerar: 22023 e 42501 com a frase do banco, P0002 Não encontrado.", async () => {
    for (const [r, texto] of [
      [
        erroPg(400, "22023", "O link fica disponível depois que a campanha começar a sair."),
        "O link fica disponível depois que a campanha começar a sair.",
      ],
      [
        erroPg(403, "42501", "Só admin e editor podem gerar o link para o cliente."),
        "Só admin e editor podem gerar o link para o cliente.",
      ],
      [erroPg(404, "P0002", "Campanha não encontrada."), "Não encontrado."],
    ] as const) {
      s.criar = r;
      await janela.getByRole("button", { name: "Gerar" }).click();
      await expect(janela.getByRole("alert")).toHaveText(texto);
      await expect(endereco).toHaveCount(0);
    }
    s.criar = null;
    s.criados = [];
  });

  await test.step("gerar com 90 dias: o endereço uma vez, Copiar, fora do cache e do navegador", async () => {
    const antes = s.linksLidos;
    await janela.getByRole("button", { name: "90 dias" }).click();
    await janela.getByRole("button", { name: "Gerar" }).click();
    // B39: <base>/<caminho> da criação, nunca a origem do app.
    await expect(endereco).toHaveValue(`${BASE_PUBLICA}/${CAMINHO_EMAIL}`);
    expect(s.criados).toEqual([{ p_campaign_id: CAMPANHA, p_days: 90 }]);
    await expect(
      janela.getByText("Este link só aparece agora. Copie e mande para o cliente."),
    ).toBeVisible();
    await janela.getByRole("button", { name: "Copiar" }).click();
    await expect(janela.getByRole("status").filter({ hasText: "Endereço copiado." })).toBeVisible();
    expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(
      `${BASE_PUBLICA}/${CAMINHO_EMAIL}`,
    );
    // A lista relê e o link novo entra como ativo, sem o token.
    await expect.poll(() => s.linksLidos).toBeGreaterThan(antes);
    await expect(itens).toHaveCount(4);
    await expect(janela.getByRole("list", { name: "Links desta campanha" })).not.toContainText(
      TOKEN_EMAIL,
    );
    const guardado = await page.evaluate(
      () => JSON.stringify({ ...localStorage }) + JSON.stringify({ ...sessionStorage }),
    );
    expect(guardado).not.toContain(TOKEN_EMAIL);
    expect(page.url()).not.toContain(TOKEN_EMAIL);
    await expect.poll(() => tokenNoCache(page, TOKEN_EMAIL)).toBe(false);
    // Captura com o endereço coberto.
    await page.screenshot({
      path: foto("b32-link-2-gerado"),
      fullPage: true,
      mask: [rodape(page), endereco],
    });
  });

  await test.step("fechar some com o endereço; nada no cache", async () => {
    await page.keyboard.press("Escape");
    await expect(janela).toHaveCount(0);
    await botao.click();
    await expect(janela).toBeVisible();
    await expect(endereco).toHaveCount(0);
    expect(await page.content()).not.toContain(TOKEN_EMAIL);
    await expect.poll(() => tokenNoCache(page, TOKEN_EMAIL)).toBe(false);
  });

  await test.step("Desligar: Voltar não chama; Desligar chama uma vez e a lista relê", async () => {
    await itens.nth(0).getByRole("button", { name: "Desligar" }).click();
    const confirma = page.getByRole("alertdialog", { name: "Desligar o link?" });
    await expect(confirma).toContainText("Quem tiver o link deixa de ver os resultados.");
    await confirma.getByRole("button", { name: "Voltar" }).click();
    expect(s.desligados).toEqual([]);
    await itens.nth(0).getByRole("button", { name: "Desligar" }).click();
    await confirma.getByRole("button", { name: "Desligar" }).click();
    await expect(page.getByRole("alertdialog")).toHaveCount(0);
    expect(s.desligados).toEqual([{ p_link_id: "00000000-0000-4000-8000-0000000000e9" }]);
    await expect(itens.filter({ hasText: "Desligado" })).toHaveCount(2);
    await expect(janela.getByRole("button", { name: "Desligar" })).toHaveCount(1);
  });

  await test.step("390 px: a janela cabe, sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    expect((await janela.boundingBox())!.width).toBeLessThanOrEqual(390);
    await claroEEscuro(page, foto, "b32-link-3-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("lista com erro: a frase e Tentar de novo", async () => {
    await page.keyboard.press("Escape");
    s.lista = erroPg(404, "P0002", "Campanha não encontrada.");
    await page.reload();
    await botao.click();
    await expect(janela.getByText("Não encontrado.", { exact: true })).toBeVisible({
      timeout: 30_000,
    });
    s.lista = null;
    await janela.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(itens).toHaveCount(4);
  });
  expect(bloqueados).toEqual([]);
});

test("B32 viewer: o painel e a lista dos links, sem gerar nem desligar", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Black de novembro", "done", { started_at: agora })],
  });
  const s = await rpcs(page);
  s.resumo = (route) => route.fulfill({ json: RESUMO });
  s.links = [
    linkEmail("00000000-0000-4000-8000-0000000000e1", "ativo"),
    linkEmail("00000000-0000-4000-8000-0000000000e2", "vencido"),
  ];
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });
  await page.goto(`/email/campaigns/${CAMPANHA}`);
  await expect(page.getByLabel("Números da campanha")).toContainText("Enviados1.240", {
    timeout: 30_000,
  });
  await expect(page.getByRole("button", { name: "Link para o cliente" })).toHaveCount(0);
  await page.getByRole("button", { name: "Links para o cliente" }).click();
  const janela = page.getByRole("dialog", { name: "Links para o cliente" });
  const itens = janela.getByRole("list", { name: "Links desta campanha" }).getByRole("listitem");
  await expect(itens).toHaveCount(2);
  await expect(janela.getByRole("button", { name: "Gerar" })).toHaveCount(0);
  await expect(janela.getByRole("group", { name: "Validade" })).toHaveCount(0);
  await expect(janela.getByRole("button", { name: "Desligar" })).toHaveCount(0);
  await claroEEscuro(page, foto, "b32-viewer");
  expect(s.criados).toEqual([]);
  expect(s.desligados).toEqual([]);
  expect(bloqueados).toEqual([]);
});

// Revisão do Codex da F6: um caso por item corrigido, simulado por page.route.
test("revisão 1: trocar a tag não mostra a contagem da seleção anterior", async ({ page }) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page);
  await rpcs(page);
  // Duas tags: a contagem chega 1 s depois.
  await page.route(/\/rest\/v1\/rpc\/email_campaign_estimate/, async (route) => {
    const n = (corpo(route)["p_tag_any"] as string[]).length;
    if (n > 1) await new Promise((r) => setTimeout(r, 1_000));
    return route.fulfill({
      json: { elegiveis: 10 * n + 2, sem_consentimento: 3, bloqueados: 2, a_revisar: n },
    });
  });
  await page.goto("/email/campaigns/new");
  await preencherCampanha(page);
  const revisar = page.getByRole("button", { name: "Revisar" });
  await expect(page.getByText("Vão receber")).toBeVisible();
  await expect(revisar).toBeEnabled();
  await page.getByLabel("Lista de espera").check();
  await expect(page.getByText("Carregando a contagem")).toBeAttached();
  await expect(page.getByText("Vão receber")).toHaveCount(0);
  await expect(revisar).toBeDisabled();
  const contagem = page.getByRole("status").filter({ hasText: "Vão receber" });
  await expect(contagem).toContainText("Vão receber22");
  await expect(revisar).toBeEnabled();
  expect(bloqueados).toEqual([]);
});

test("revisão 2: trocar de workspace na página 2 volta à página 1", async ({ page }) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const chamadas: URLSearchParams[] = [];
  await page.route(/\/rest\/v1\/email_campaigns\?/, (route) => {
    const q = new URL(route.request().url()).searchParams;
    chamadas.push(q);
    if (q.get("workspace_id") !== `eq.${WOLF_GESTAO}`) return route.fulfill({ json: [] });
    const pagina2 = q.has("or");
    return route.fulfill({
      json: Array.from({ length: pagina2 ? 3 : 31 }, (_, i) =>
        campanha(
          `00000000-0000-4000-8000-${String((pagina2 ? 100 : 0) + i).padStart(12, "0")}`,
          `Campanha ${(pagina2 ? 31 : 1) + i}`,
          "done",
          {
            created_at: new Date(
              Date.parse(agora) - ((pagina2 ? 31 : 0) + i) * 60_000,
            ).toISOString(),
          },
        ),
      ),
    });
  });
  await page.goto("/email/campaigns");
  await page.getByRole("button", { name: "Próxima" }).click({ timeout: 30_000 });
  await expect(page.getByText("Página 2")).toBeVisible();
  expect(chamadas.at(-1)!.has("or")).toBe(true);
  // Troca para o outro workspace pelo seletor da casca.
  await page
    .locator("aside")
    .getByRole("button", { name: /Wolf Gestão/ })
    .click();
  await page.locator('[role="option"]:not([aria-current="true"])').first().click();
  await expect(
    page.getByText("Nenhuma campanha de e-mail. Crie a primeira a partir de um modelo."),
  ).toBeVisible({ timeout: 30_000 });
  const doOutro = chamadas.filter((q) => q.get("workspace_id") !== `eq.${WOLF_GESTAO}`);
  expect(doOutro.length).toBeGreaterThan(0);
  expect(doOutro.filter((q) => q.has("or"))).toEqual([]);
  expect(bloqueados).toEqual([]);
});

test("revisão 3: Recarregar depois do conflito traz o rascunho do banco para o formulário", async ({
  page,
}) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [
      campanha(CAMPANHA, "Convite da aula ao vivo", "draft", {
        revision: 5,
        template_id: TEMPLATE,
        tag_any: [TAG_B],
        subject: "Assunto da outra aba",
        preheader: "Pré-cabeçalho da outra aba",
      }),
    ],
  });
  const s = await rpcs(page);
  s.agendar = (route) =>
    route.fulfill(erroPg(409, "PT409", "A campanha foi alterada por outra pessoa. Recarregue."));
  await page.goto("/email/campaigns/new");
  await preencherCampanha(page);
  await page.getByRole("button", { name: "Revisar" }).click();
  await page.getByRole("button", { name: "Confirmar" }).click();
  await expect(page.getByRole("alert")).toHaveText(
    "A campanha foi alterada por outra pessoa. Recarregue.",
  );
  s.revisao = 5;
  await page.getByRole("button", { name: "Recarregar" }).click();
  await expect(page.getByLabel("Assunto")).toHaveValue("Assunto da outra aba");
  await expect(page.getByLabel("Pré-cabeçalho")).toHaveValue("Pré-cabeçalho da outra aba");
  await expect(page.getByLabel("Lista de espera")).toBeChecked();
  await expect(page.getByLabel("Mentoria outubro")).not.toBeChecked();
  s.agendar = s.banco.agendar;
  await page.getByRole("button", { name: "Revisar" }).click();
  await page.getByRole("button", { name: "Confirmar" }).click();
  await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), { timeout: 30_000 });
  const ultimo = s.salvos.at(-1)!;
  expect(ultimo["p_id"]).toBe(CAMPANHA);
  expect(ultimo["p_revision"]).toBe(5);
  expect(ultimo["p_subject"]).toBe("Assunto da outra aba");
  expect(ultimo["p_preheader"]).toBe("Pré-cabeçalho da outra aba");
  expect(ultimo["p_tag_any"]).toEqual([TAG_B]);
  expect(bloqueados).toEqual([]);
});

// B23 (Manywolf docs/recados-front.md:552-586): a faixa do envio em Campanhas, simulada pela email_send_status.
test("B23 faixa em Campanhas: carregando, 4 estados, erro sem faixa com a tela de pé, 42501, empresa arquivada (B42) e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Convite da aula ao vivo", "scheduled")],
  });
  // O passo "ler ao abrir a tela" passa pelo detalhe (email_campaign_report simulado).
  await rpcs(page);
  let estado: keyof typeof ESTADOS_ENVIO | "lento" | "erro" | "42501" | "arquivada" = "lento";
  const pedidos: unknown[] = [];
  await page.route(/\/rest\/v1\/rpc\/email_send_status/, async (route) => {
    pedidos.push(route.request().postDataJSON());
    if (estado === "lento") {
      await new Promise((r) => setTimeout(r, 4_000));
      return route.fulfill({ json: ESTADOS_ENVIO.liberado.json });
    }
    if (estado === "erro") return route.fulfill(erroPg(500, "XX000", "falhou"));
    if (estado === "42501") return route.fulfill(erroPg(403, "42501", "permission denied"));
    // B42 (Manywolf docs/recados-front.md:1026-1028): a mesma 42501 com o hint workspace_archived.
    if (estado === "arquivada") {
      return route.fulfill({
        status: 403,
        json: {
          code: "42501",
          message: "Esta empresa está arquivada.",
          details: null,
          hint: "workspace_archived",
        },
      });
    }
    return route.fulfill({ json: ESTADOS_ENVIO[estado].json });
  });
  const lista = page.getByRole("list", { name: "Campanhas" });

  await test.step("carregando: esqueleto da faixa", async () => {
    await page.goto("/email/campaigns");
    await expect(page.getByRole("status", { name: "Carregando o estado do envio" })).toBeVisible({
      timeout: 30_000,
    });
    await expect(lista).toBeVisible({ timeout: 30_000 });
    await claroEEscuro(page, foto, "faixa-campanhas-0-carregando");
    expect(pedidos.at(-1)).toEqual({ p_workspace_id: WOLF_GESTAO });
  });

  for (const nome of ["em_liberacao", "freio", "reputacao", "liberado"] as const) {
    await test.step(`estado ${nome}`, async () => {
      estado = nome;
      await page.goto("/email/campaigns");
      await expect(faixa(page)).toHaveText(ESTADOS_ENVIO[nome].texto, { timeout: 30_000 });
      await expect(lista).toBeVisible();
      await claroEEscuro(page, foto, `faixa-campanhas-${nome}`);
    });
  }

  await test.step("liberado: X e Y em JetBrains Mono", async () => {
    // Os números achados pelo texto; a fonte medida no elemento que os mostra.
    for (const numero of ["340", "2.000"]) {
      const alvo = faixa(page).getByText(numero, { exact: true });
      await expect(alvo).toHaveCount(1);
      expect(await alvo.evaluate((e) => getComputedStyle(e).fontFamily)).toMatch(/JetBrains Mono/);
    }
  });

  await test.step("ler ao abrir a tela", async () => {
    const antes = pedidos.length;
    await page.getByRole("link", { name: /Convite da aula ao vivo/ }).click();
    await page.getByRole("main").getByRole("link", { name: "Campanhas", exact: true }).click();
    await expect(faixa(page)).toBeVisible({ timeout: 30_000 });
    await expect.poll(() => pedidos.length).toBeGreaterThan(antes);
  });

  await test.step("erro: sem faixa, a lista de pé e o erro no console", async () => {
    estado = "erro";
    const noConsole: string[] = [];
    const ouvir = (m: ConsoleMessage) => {
      if (m.type() === "error") noConsole.push(m.text());
    };
    page.on("console", ouvir);
    const antes = pedidos.length;
    await page.goto("/email/campaigns");
    await expect(lista.getByRole("listitem")).toHaveCount(1, { timeout: 30_000 });
    await expect(page.getByRole("link", { name: "Nova campanha" })).toBeVisible();
    await expect.poll(() => pedidos.length).toBeGreaterThan(antes);
    await expect(page.getByRole("status", { name: "Carregando o estado do envio" })).toHaveCount(0);
    await expect(faixa(page)).toHaveCount(0);
    await expect(page.getByRole("alert")).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Tentar de novo" })).toHaveCount(0);
    await expect
      .poll(() =>
        noConsole.some((t) => t.includes("Não foi possível ler o estado do envio de e-mail.")),
      )
      .toBe(true);
    page.off("console", ouvir);
    await claroEEscuro(page, foto, "faixa-campanhas-erro");
    estado = "em_liberacao";
    await page.reload();
    await expect(faixa(page)).toHaveText(ESTADOS_ENVIO.em_liberacao.texto, { timeout: 30_000 });
  });

  await test.step("42501: sem faixa", async () => {
    estado = "42501";
    const antes = pedidos.length;
    await page.goto("/email/campaigns");
    await expect(lista).toBeVisible({ timeout: 30_000 });
    await expect.poll(() => pedidos.length).toBeGreaterThan(antes);
    await expect(page.getByRole("status", { name: "Carregando o estado do envio" })).toHaveCount(0);
    await expect(faixa(page)).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Tentar de novo" })).toHaveCount(0);
  });

  await test.step("B42 empresa arquivada: a faixa com o texto do banco, a lista de pé", async () => {
    estado = "arquivada";
    await page.goto("/email/campaigns");
    await expect(lista).toBeVisible({ timeout: 30_000 });
    await expect(
      page.getByRole("alert").filter({ hasText: "Esta empresa está arquivada." }),
    ).toBeVisible({ timeout: 30_000 });
    await expect(faixa(page)).toHaveCount(0);
    await em390(page, foto, "faixa-campanhas-390-arquivada");
  });

  await test.step("390 px: em liberação e liberado", async () => {
    for (const nome of ["em_liberacao", "liberado"] as const) {
      estado = nome;
      await page.goto("/email/campaigns");
      await expect(faixa(page)).toHaveText(ESTADOS_ENVIO[nome].texto, { timeout: 30_000 });
      await em390(page, foto, `faixa-campanhas-390-${nome}`);
    }
  });
  expect(bloqueados).toEqual([]);
});

// email-1 (Manywolf docs/lovable-prompts/email-1.md:80): com o motivo em_liberacao, a revisão da campanha nova mostra a
// mesma faixa no topo, antes do Confirmar, que continua disponível; liberado, a revisão não tem faixa.
test("B23 revisão: em liberação mostra a faixa antes do Confirmar; liberado, sem faixa; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, { campanhas: () => [] });
  const s = await rpcs(page);
  let estado: "em_liberacao" | "liberado" = "em_liberacao";
  await page.route(/\/rest\/v1\/rpc\/email_send_status/, (route) =>
    route.fulfill({ json: ESTADOS_ENVIO[estado].json }),
  );
  const revisao = page.getByRole("heading", { name: "Revisão" }).locator("..");
  const confirmar = page.getByRole("button", { name: "Confirmar" });

  await test.step("em liberação: a faixa no topo da revisão, antes do Confirmar", async () => {
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(revisao.getByRole("status")).toHaveText(ESTADOS_ENVIO.em_liberacao.texto, {
      timeout: 30_000,
    });
    await expect(confirmar).toBeEnabled();
    const yFaixa = (await revisao.getByRole("status").boundingBox())!.y;
    const yConfirmar = (await confirmar.boundingBox())!.y;
    expect(yFaixa).toBeLessThan(yConfirmar);
    expect(s.agendados).toEqual([]);
    await claroEEscuro(page, foto, "revisao-1-em-liberacao");
    await em390(page, foto, "revisao-2-em-liberacao-390");
  });

  await test.step("liberado: a revisão sem faixa", async () => {
    estado = "liberado";
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(confirmar).toBeVisible({ timeout: 30_000 });
    await expect(faixa(page)).toHaveCount(0);
    expect(s.agendados).toEqual([]);
  });
  expect(bloqueados).toEqual([]);
});

test("B23 agendar: 22023 da liberação como veio e o status relido depois de agendar", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Convite da aula ao vivo", "scheduled")],
  });
  const s = await rpcs(page);
  let usado = 340;
  let leiturasStatus = 0;
  await page.route(/\/rest\/v1\/rpc\/email_send_status/, (route) => {
    leiturasStatus += 1;
    return route.fulfill({
      json: { liberado: true, teto_hoje: 2000, usado_hoje: usado, motivo: null },
    });
  });

  await test.step("22023 da liberação aparece como veio", async () => {
    s.agendar = (route) =>
      route.fulfill(
        erroPg(
          400,
          "22023",
          "O envio de e-mail deste workspace ainda está em liberação pela Wolf.",
        ),
      );
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page.getByRole("alert")).toHaveText(
      "O envio de e-mail deste workspace ainda está em liberação pela Wolf.",
    );
    await claroEEscuro(page, foto, "agendar-22023-liberacao");
  });

  await test.step("depois de agendar, a faixa relê o status", async () => {
    s.agendar = s.banco.agendar;
    await page.goto("/email/campaigns");
    await expect(faixa(page)).toHaveText("Envio liberado · hoje 340 de 2.000", { timeout: 30_000 });
    await page.getByRole("link", { name: "Nova campanha" }).click();
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    const antes = leiturasStatus;
    usado = 352;
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
    await page.getByRole("main").getByRole("link", { name: "Campanhas", exact: true }).click();
    await expect(faixa(page)).toHaveText("Envio liberado · hoje 352 de 2.000", { timeout: 30_000 });
    expect(leiturasStatus).toBeGreaterThan(antes);
  });
  expect(bloqueados).toEqual([]);
});

test("B23 pausas: not_released e reputation na lista e no detalhe", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const LIBERACAO = "00000000-0000-4000-8000-0000000000c2";
  const REPUTACAO = "00000000-0000-4000-8000-0000000000c3";
  await leituras(page, {
    campanhas: () => [
      campanha(LIBERACAO, "Convite da aula ao vivo", "paused", { pause_reason: "not_released" }),
      campanha(REPUTACAO, "Oferta da semana", "paused", { pause_reason: "reputation" }),
    ],
  });
  await rpcs(page);
  await page.route(/\/rest\/v1\/rpc\/email_send_status/, (route) =>
    route.fulfill({ json: ESTADOS_ENVIO.em_liberacao.json }),
  );
  const rotulos: [string, string][] = [
    [LIBERACAO, "Pausada: e-mail em liberação pela Wolf"],
    [REPUTACAO, "Pausada pela Wolf: devoluções ou reclamações acima do limite"],
  ];

  await test.step("lista", async () => {
    await page.goto("/email/campaigns");
    const itens = page.getByRole("list", { name: "Campanhas" }).getByRole("listitem");
    await expect(itens).toHaveCount(2, { timeout: 30_000 });
    for (const [i, [, rotulo]] of rotulos.entries()) {
      await expect(itens.nth(i)).toContainText("Pausada");
      await expect(itens.nth(i).getByText(rotulo, { exact: true })).toBeVisible();
    }
    await claroEEscuro(page, foto, "pausas-lista");
    await em390(page, foto, "pausas-lista-390");
  });

  await test.step("detalhe", async () => {
    for (const [id, rotulo] of rotulos) {
      await page.goto(`/email/campaigns/${id}`);
      await expect(page.getByText(rotulo, { exact: true })).toBeVisible({ timeout: 30_000 });
      await expect(page.getByText("Pausada", { exact: true })).toBeVisible();
    }
    await claroEEscuro(page, foto, "pausas-detalhe-reputation");
  });
  expect(bloqueados).toEqual([]);
});

test("B16 UTM: troca na revisão vai entre salvar e agendar; falha para antes de agendar; detalhe só leitura", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Convite da aula ao vivo", "scheduled")],
  });
  const s = await rpcs(page);
  const cartao = page.getByRole("region", { name: "UTM" });

  await test.step("revisão: o cartão com a prévia do padrão e o campo validado", async () => {
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(cartao).toBeVisible();
    await expect(cartao.getByText("Prévia do link (link de exemplo)")).toBeVisible();
    await expect(cartao).toContainText("utm_campaign=nome-da-campanha");
    // O padrão do canal e-mail aparece no campo (utm_settings_get).
    await expect(cartao.getByLabel("utm_source")).toHaveAttribute("placeholder", "Padrão: wolflow");
    await expect(cartao.getByLabel("utm_medium")).toHaveAttribute("placeholder", "Padrão: email");
    await expect(cartao.getByText("UTM não salva")).toHaveCount(0);
    // Igual ao padrão do canal e-mail não é troca: sem aviso.
    await cartao.getByLabel("utm_source").fill("wolflow");
    await expect(cartao.getByText("UTM não salva")).toHaveCount(0);
    await cartao.getByLabel("utm_campaign").fill("Aula Ao Vivo");
    await expect(cartao.getByText("UTM não salva")).toBeVisible();
    await expect(
      cartao.getByText(
        "Use só letras minúsculas, números, ponto, hífen e sublinhado, até 100 caracteres.",
      ),
    ).toBeVisible();
    await page.getByRole("button", { name: "Confirmar" }).click();
    expect(s.salvos).toHaveLength(0);
    await claroEEscuro(page, foto, "utm-email-1-revisao");
  });

  await test.step("a troca falha: para antes de agendar, a campanha fica em rascunho", async () => {
    await cartao.getByLabel("utm_campaign").fill("aula-ao-vivo");
    s.utm = (route) =>
      route.fulfill({
        status: 400,
        json: {
          code: "22023",
          message: "A UTM desta campanha ficou congelada no agendamento.",
          details: null,
          hint: null,
        },
      });
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(
      page.getByText("A UTM desta campanha ficou congelada no agendamento."),
    ).toBeVisible({
      timeout: 30_000,
    });
    expect(s.ordem).toEqual(["salvar", "utm"]);
    expect(s.agendados).toHaveLength(0);
  });

  await test.step("de novo: salvar, a troca e agendar, nesta ordem", async () => {
    s.utm = (route, c) => route.fulfill({ json: { override: c["p_utm"], utm: null } });
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
    expect(s.ordem).toEqual(["salvar", "utm", "salvar", "utm", "tirados", "agendar"]);
    expect(s.utms.at(-1)).toEqual({
      p_kind: "email_campaign",
      p_id: CAMPANHA,
      p_utm: { campaign: "aula-ao-vivo" },
    });
  });

  await test.step("detalhe: resumo em texto, sem campos, com a prévia e o utm_id", async () => {
    await expect(cartao).toBeVisible({ timeout: 30_000 });
    await expect(cartao).toContainText("utm_id=e-1a2b3c4d");
    await expect(cartao.getByRole("term")).toHaveText(["utm_source", "utm_medium"]);
    await expect(cartao.getByRole("definition").nth(0)).toHaveText(/wolflow\s*padrão do workspace/);
    await expect(cartao.getByRole("definition").nth(1)).toHaveText(/email\s*padrão do workspace/);
    await expect(cartao.getByRole("textbox")).toHaveCount(0);
    await expect(cartao.getByRole("switch")).toHaveCount(0);
    await expect(cartao.getByRole("button", { name: "Salvar UTM" })).toHaveCount(0);
    await expect(
      cartao.getByText("Depois de agendada, a UTM da campanha fica congelada."),
    ).toBeVisible();
    await claroEEscuro(page, foto, "utm-email-2-detalhe");
  });
  expect(bloqueados).toEqual([]);
});

// B29 (Manywolf docs/lovable-prompts/email-6.md, PASSO 3): campanha enviada com o modelo apagado. A lista de modelos
// vem vazia; o cartão da UTM tira o link do que saiu (email_campaign_content) e a prévia leva esse link. Erro da leitura:
// o cartão fica como sem link, com a frase embaixo, e o detalhe continua de pé. Simulado; sem espera fixa.
test("B29 detalhe: campanha enviada com o modelo apagado, a UTM pelo que saiu; erro da leitura sem derrubar o detalhe", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Black de novembro", "done")],
  });
  const s = await rpcs(page);
  // O modelo da campanha foi apagado: a lista de modelos não o traz mais.
  await page.route(/\/rest\/v1\/email_templates\?/, (route) => route.fulfill({ json: [] }));
  const links: string[] = [];
  await page.route(/\/rest\/v1\/rpc\/utm_preview/, (route) => {
    const url = new URL(route.request().url()).searchParams.get("p_url") ?? "";
    links.push(url);
    return route.fulfill({ json: `${url}?utm_source=wolflow&utm_medium=email&utm_id=e-1a2b3c4d` });
  });
  s.conteudo = (route) =>
    route.fulfill({
      json: {
        subject: "Black de novembro",
        preheader: null,
        html: '<p>Oferta</p><a href="https://loja.exemplo.com.br/black">Comprar</a>',
      },
    });
  const cartao = page.getByRole("region", { name: "UTM" });
  const titulo = page.getByRole("heading", { level: 1, name: "Black de novembro" });

  await test.step("a prévia da UTM com o link do e-mail que saiu, sem o modelo na lista", async () => {
    await page.goto(`/email/campaigns/${CAMPANHA}`);
    await expect(titulo).toBeVisible({ timeout: 30_000 });
    await expect(cartao).toContainText(
      "https://loja.exemplo.com.br/black?utm_source=wolflow&utm_medium=email&utm_id=e-1a2b3c4d",
    );
    expect(links).toContain("https://loja.exemplo.com.br/black");
    expect(s.conteudos).toBeGreaterThan(0);
    await expect(cartao.getByText("Prévia do link (link de exemplo)")).toHaveCount(0);
    await claroEEscuro(page, foto, "b29-detalhe-conteudo");
  });

  await test.step("42501 com a frase do banco: o cartão sem link e o detalhe de pé", async () => {
    s.conteudo = (route) =>
      route.fulfill({
        status: 403,
        json: { code: "42501", message: "Sem acesso a esta campanha.", details: null, hint: null },
      });
    await page.reload();
    await expect(titulo).toBeVisible({ timeout: 30_000 });
    await expect(cartao.getByText("Prévia do link (link de exemplo)")).toBeVisible();
    await expect(page.getByText("Sem acesso a esta campanha.")).toBeVisible();
    await expect(page.getByText("Black de novembro").first()).toBeVisible();
  });

  await test.step("P0002: Não encontrado., o cartão sem link e o detalhe de pé", async () => {
    s.conteudo = (route) =>
      route.fulfill({
        status: 404,
        json: { code: "P0002", message: "Campanha não encontrada.", details: null, hint: null },
      });
    await page.reload();
    await expect(titulo).toBeVisible({ timeout: 30_000 });
    await expect(cartao.getByText("Prévia do link (link de exemplo)")).toBeVisible();
    await expect(page.getByText("Não encontrado.", { exact: true })).toBeVisible();
    await page.screenshot({ path: foto("b29-detalhe-erro"), animations: "disabled" });
  });
  expect(bloqueados).toEqual([]);
});

// B26a (Manywolf docs/lovable-prompts/email-2.md:60-61): na revisão, "Botão sem link: <rótulo>" do modelo escolhido, com
// "Editar o modelo" em outra aba; o Confirmar continua disponível. Erro da leitura: nada na tela.
test("B26a revisão: aviso de botão sem link, sem bloquear o Confirmar; erro da leitura não mostra nada", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, { campanhas: () => [] });
  const s = await rpcs(page);
  s.editavel = (route) =>
    route.fulfill({
      json: {
        revision: 3,
        items: [{ id: "b1", tipo: "botao", texto: "Garantir minha vaga", link: null }],
        warnings: [{ type: "button_no_link", id: "b1", rotulo: "Garantir minha vaga" }],
      },
    });
  const aviso = page.getByRole("list", { name: "Avisos do modelo" }).getByRole("listitem");

  await test.step("o aviso com Editar o modelo e o Confirmar disponível", async () => {
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(aviso).toHaveCount(1, { timeout: 30_000 });
    await expect(aviso).toContainText("Botão sem link: Garantir minha vaga");
    const editar = aviso.getByRole("link", { name: "Editar o modelo" });
    await expect(editar).toHaveAttribute("href", `/email/templates/${TEMPLATE}`);
    await expect(editar).toHaveAttribute("target", "_blank");
    await expect(page.getByRole("button", { name: "Confirmar" })).toBeEnabled();
    expect(s.editaveis.at(-1)).toEqual({ template_id: TEMPLATE });
    await claroEEscuro(page, foto, "b26a-revisao-1-botao-sem-link");
    await em390(page, foto, "b26a-revisao-2-390");
  });

  await test.step("erro da leitura: nada na tela e o Confirmar disponível", async () => {
    s.editavel = (route) => route.fulfill({ status: 500, json: { error: "falhou" } });
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(page.getByRole("button", { name: "Confirmar" })).toBeEnabled({ timeout: 30_000 });
    await expect.poll(() => s.editaveis.length).toBeGreaterThan(1);
    await expect(page.getByText(/Botão sem link/)).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});

// B28 (email-4): audiência só de e-mail com a contagem e "Subir lista (CSV)" na campanha nova. Tudo simulado: a RPC
// email_audience_tags, o termo de consentimento e a Edge mw-contact-import (preview e commit). E-mails fictícios.
const TAG_LISTA = "00000000-0000-4000-8000-0000000000a9";
const IMPORTACAO_LISTA = "00000000-0000-4000-8000-0000000000c9";
const TERMO_LISTA = {
  version: "v3",
  body: "Confirmo que estes contatos autorizaram receber e-mails da empresa e que posso comprovar a autorização.",
};
const LINHAS_LISTA = [
  ["nova@exemplo.com.br", "Nova"],
  ["existente@exemplo.com.br", "Existente"],
  ["bloqueado@exemplo.com.br", "Bloqueado"],
];
const AUDIENCIA = [
  { id: TAG_B, name: "Lista de espera", contatos: 10 },
  { id: TAG_A, name: "Mentoria outubro", contatos: 1 },
];

test("B28: audiência só de e-mail com contagem, Subir lista (CSV) com consentimento, audiência atualizada, erros e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(300_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page);
  const s = await rpcs(page);
  const b28 = {
    audiencia: (): { status: number; json: unknown } => ({ status: 200, json: AUDIENCIA }),
    leituras: 0,
    tagsFixas: [] as string[],
    commits: [] as Record<string, unknown>[],
    // O commit espera esta promessa: dá tempo de tentar fechar a janela no meio da gravação.
    liberar: Promise.resolve(),
  };
  // A lista geral de tags tem a lead-ai-drop (só Instagram): a audiência não pode lê-la.
  await page.route(/\/rest\/v1\/tags\?/, (route) =>
    route.fulfill({
      json: [
        { id: TAG_A, name: "Mentoria outubro", created_at: agora },
        { id: TAG_B, name: "Lista de espera", created_at: agora },
        { id: "00000000-0000-4000-8000-0000000000a3", name: "lead-ai-drop", created_at: agora },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/email_audience_tags/, (route) => {
    b28.leituras += 1;
    return route.fulfill(b28.audiencia());
  });
  await page.route(/\/rest\/v1\/consent_terms\?/, (route) =>
    route.fulfill({ json: [TERMO_LISTA] }),
  );
  await page.route(/\/functions\/v1\/mw-contact-import\//, async (route) => {
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fallback();
    const acao = new URL(req.url()).pathname.split("/").pop();
    if (acao === "preview") {
      const multipart = req.postDataBuffer()?.toString("utf8") ?? "";
      if (!multipart.includes('name="mapping"')) {
        return route.fulfill({
          json: { headers: ["email", "nome"], total_rows: 3, sample: LINHAS_LISTA },
        });
      }
      const fixa = multipart.match(/"fixed_tag":"([^"]+)"/)?.[1];
      if (fixa) b28.tagsFixas.push(fixa);
      return route.fulfill({
        json: {
          import_id: IMPORTACAO_LISTA,
          headers: ["email", "nome"],
          total_rows: 3,
          valid: 3,
          invalid: {},
          warnings: {},
          sample: LINHAS_LISTA.map(([email, name], i) => ({
            line: i + 2,
            ignored: null,
            email,
            name,
            tags: fixa ? [fixa] : [],
          })),
        },
      });
    }
    if (acao === "commit") {
      b28.commits.push(req.postDataJSON() as Record<string, unknown>);
      await b28.liberar;
      return route.fulfill({
        json: {
          status: "done",
          total_rows: 3,
          processed_rows: 3,
          created: 1,
          updated: 1,
          new_tags: b28.tagsFixas.slice(-1),
          ignored: { blocked: 1 },
          warnings: {},
        },
      });
    }
    return route.fallback();
  });

  const janela = page.getByRole("dialog", { name: "Subir lista (CSV)" });
  const aviso = page.getByText(
    "Nenhum contato desta lista pode receber e-mail (bloqueado ou inválido).",
    { exact: true },
  );

  // Do arquivo ao relatório: colunas com a tag fixa, consentimento obrigatório e Importar.
  async function subirLista(fotos: boolean) {
    const commitsAntes = b28.commits.length;
    await page.getByRole("button", { name: "Subir lista (CSV)" }).click();
    await expect(janela).toBeVisible();
    await janela.locator('input[type="file"]').setInputFiles({
      name: "lista.csv",
      mimeType: "text/csv",
      buffer: Buffer.from(["email,nome", ...LINHAS_LISTA.map((l) => l.join(","))].join("\n")),
    });
    await janela.getByRole("button", { name: /^E-mail:/ }).click();
    await page.getByRole("menuitemradio", { name: "email" }).click();
    await expect(janela.getByText("Como as 10 primeiras linhas entram")).toBeVisible({
      timeout: 20_000,
    });
    const tag = b28.tagsFixas.at(-1) ?? "";
    expect(tag).toMatch(/^lista-convite-da-aula-ao-vivo-\d{4}-\d{2}-\d{2}$/);
    await expect(janela).toContainText(`Todos os contatos desta lista ganham a tag ${tag}.`);
    if (fotos) await claroEEscuro(page, foto, "b28-2-colunas");
    await janela.getByRole("button", { name: "Continuar" }).click();

    const consentimento = janela.getByRole("region", { name: "Consentimento" });
    const origem = consentimento.getByLabel("De onde vieram estes contatos?");
    await expect(origem).toHaveValue("importação CSV");
    await expect(origem).toHaveAttribute("readonly", "");
    await expect(consentimento.getByText(TERMO_LISTA.body)).toBeVisible();
    const importar = consentimento.getByRole("button", { name: "Importar", exact: true });
    await expect(importar).toBeDisabled();
    expect(b28.commits, "sem a marcação, nada vai ao commit").toHaveLength(commitsAntes);
    await consentimento.getByLabel("Esses contatos autorizaram receber e-mail da marca").click();
    await expect(importar).toBeEnabled();
    if (fotos) {
      await claroEEscuro(page, foto, "b28-3-consentimento");
      await em390(page, foto, "b28-4-consentimento-390");
    }
    return { tag, importar };
  }

  await test.step("audiência só de e-mail: tags com a contagem, sem a lead-ai-drop", async () => {
    await page.goto("/email/campaigns/new");
    await page.getByLabel("Nome da campanha").fill("Convite da aula ao vivo", { timeout: 30_000 });
    await expect(page.getByLabel("Lista de espera")).toBeVisible();
    const linhas = page.getByRole("group", { name: "Audiência" }).getByRole("listitem");
    await expect(linhas).toHaveCount(2);
    await expect(linhas.nth(0)).toContainText("Lista de espera10 contatos");
    await expect(linhas.nth(1)).toContainText("Mentoria outubro1 contato");
    await expect(page.getByText("lead-ai-drop")).toHaveCount(0);
    await claroEEscuro(page, foto, "b28-1-audiencia");
  });

  let tagDaLista = "";
  await test.step("subir lista: consentimento obrigatório; fechar no meio da gravação pede confirmação", async () => {
    let soltar = () => {};
    b28.liberar = new Promise<void>((r) => (soltar = r));
    const { tag, importar } = await subirLista(true);
    tagDaLista = tag;
    await importar.click();
    await expect.poll(() => b28.commits.length).toBe(1);
    // O confirm bloqueia a página: a resposta fica registrada antes da tecla.
    const perguntas: string[] = [];
    page.once("dialog", (d) => {
      perguntas.push(d.message());
      void d.dismiss();
    });
    await page.keyboard.press("Escape");
    await expect
      .poll(() => perguntas)
      .toEqual(["A importação continua no servidor. Fechar mesmo assim?"]);
    await expect(janela).toBeVisible();
    soltar();
    await expect(janela.getByRole("heading", { name: "Importação concluída" })).toBeVisible({
      timeout: 30_000,
    });
    expect(b28.commits[0]).toMatchObject({
      import_id: IMPORTACAO_LISTA,
      consent_source: "importação CSV",
      consent_confirmed: true,
      consent_terms_version: "v3",
    });
    await claroEEscuro(page, foto, "b28-5-relatorio");
  });

  await test.step("Usar na campanha: a tag da lista marcada na audiência com 2 contatos", async () => {
    b28.audiencia = () => ({
      status: 200,
      json: [...AUDIENCIA, { id: TAG_LISTA, name: tagDaLista, contatos: 2 }].sort((a, b) =>
        a.name.localeCompare(b.name),
      ),
    });
    const antes = b28.leituras;
    await janela.getByRole("button", { name: "Usar na campanha" }).click();
    await expect(janela).toBeHidden();
    await expect(page.getByRole("checkbox", { name: tagDaLista })).toBeChecked();
    await expect(page.getByRole("listitem").filter({ hasText: tagDaLista })).toContainText(
      "2 contatos",
    );
    expect(b28.leituras).toBeGreaterThan(antes);
    await expect.poll(() => s.estimativas.at(-1)?.["p_tag_any"]).toEqual([TAG_LISTA]);
    await expect(aviso).toHaveCount(0);
    await claroEEscuro(page, foto, "b28-6-audiencia-atualizada");
    await em390(page, foto, "b28-7-audiencia-390");
  });

  await test.step("lista sem ninguém que recebe e-mail: o aviso", async () => {
    b28.audiencia = () => ({ status: 200, json: AUDIENCIA });
    const { importar } = await subirLista(false);
    await importar.click();
    await janela.getByRole("button", { name: "Usar na campanha" }).click({ timeout: 30_000 });
    await expect(janela).toBeHidden();
    await expect(aviso).toBeVisible();
  });

  await test.step("sem nenhuma tag: o vazio com Subir lista (CSV)", async () => {
    b28.audiencia = () => ({ status: 200, json: [] });
    await page.goto("/email/campaigns/new");
    await expect(
      page.getByText(
        "Nenhuma tag com contatos que recebem e-mail. Suba uma lista CSV ou importe contatos.",
        { exact: true },
      ),
    ).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Subir lista (CSV)" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Revisar" })).toBeDisabled();
    await claroEEscuro(page, foto, "b28-8-vazio");
    await em390(page, foto, "b28-9-vazio-390");
  });

  await test.step("erros: 42501 com a frase do banco e P0002 Não encontrado.", async () => {
    b28.audiencia = () => ({
      status: 403,
      json: { code: "42501", message: "Só admin e editor podem montar campanhas de e-mail." },
    });
    await page.goto("/email/campaigns/new");
    await expect(
      page.getByText("Só admin e editor podem montar campanhas de e-mail.", { exact: true }),
    ).toBeVisible({ timeout: 30_000 });
    await claroEEscuro(page, foto, "b28-10-42501");
    b28.audiencia = () => ({
      status: 404,
      json: { code: "P0002", message: "Workspace não encontrado." },
    });
    await page.goto("/email/campaigns/new");
    await expect(page.getByRole("alert")).toContainText("Não encontrado.", { timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Tentar de novo" })).toBeVisible();
    await claroEEscuro(page, foto, "b28-11-p0002");
  });

  expect(bloqueados).toEqual([]);
});

// email-8 (Manywolf docs/lovable-prompts/email-8.md): B30, o e-mail inválido na contagem e o motivo por contato no
// detalhe; B31, "Apagar a lista" na audiência e "Quem vai receber" na revisão, com os tirados no Confirmar. Tudo
// simulado; nomes e e-mails fictícios (exemplo.com.br e example.com).
type Destinatario = { contact_id: string; nome: string | null; email: string; tags: string[] };
const destinatario = (i: number, tags: string[], semNome = false): Destinatario => {
  const n = String(i).padStart(2, "0");
  return {
    contact_id: `00000000-0000-4000-8000-1000000000${n}`,
    nome: semNome ? null : `Contato ${n}`,
    email: `contato${n}@exemplo.com.br`,
    tags,
  };
};

// email_campaign_audience_list simulada: a audiência pelas tags (qualquer uma), a busca sem caixa no nome e no e-mail,
// o cursor pelo contact_id e o limite.
function audienciaSimulada(s: Awaited<ReturnType<typeof rpcs>>, contatos: () => Destinatario[]) {
  s.destinatario = (route, c) => {
    const tags = c["p_tag_any"] as string[];
    const q = typeof c["p_search"] === "string" ? c["p_search"].toLowerCase() : null;
    const todos = contatos()
      .filter((x) => x.tags.some((t) => tags.includes(t)))
      .filter(
        (x) => !q || (x.nome ?? "").toLowerCase().includes(q) || x.email.toLowerCase().includes(q),
      );
    const after = typeof c["p_after"] === "string" ? c["p_after"] : null;
    const depois = after ? todos.filter((x) => x.contact_id > after) : todos;
    const limite = Number(c["p_limit"]);
    const pagina = depois.slice(0, limite);
    return route.fulfill({
      json: {
        contatos: pagina.map(({ contact_id, nome, email }) => ({ contact_id, nome, email })),
        total: todos.length,
        proximo: depois.length > limite ? pagina[pagina.length - 1]!.contact_id : null,
      },
    });
  };
}

const vaoReceber = (page: Page) => page.getByText(/^Vão receber \d/);

test("email-8 B30: e-mail inválido na contagem e o motivo por contato no detalhe, 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Convite da aula ao vivo", "done")],
  });
  const s = await rpcs(page);
  s.invalidos = 2;

  await test.step("contagem: a linha E-mail inválido, o total e o aviso", async () => {
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    const contagem = page.getByRole("status").filter({ hasText: "Vão receber" });
    await expect(contagem).toContainText("A revisar1E-mail inválido2Total20");
    await expect(
      contagem.getByText(
        "E-mails de teste ou de domínio reservado (como example.com) não recebem e-mail.",
      ),
    ).toBeVisible();
    await claroEEscuro(page, foto, "email8-1-contagem");
    s.invalidos = 0;
    await page.getByLabel("Lista de espera").check();
    await expect(contagem).toContainText("E-mail inválido0Total29");
    await expect(contagem.getByText(/domínio reservado/)).toHaveCount(0);
  });

  await test.step("detalhe: E-mail inválido e Recusado pelo provedor embaixo do contato", async () => {
    const linha = (nome: string, email: string, status: string, motivo: string | null) => ({
      id: email,
      contact_id: null,
      nome,
      email,
      status,
      sent_at: agora,
      delivered_at: null,
      opened_at: null,
      clicked_at: null,
      open_count: 0,
      click_count: 0,
      unsubscribed_at: null,
      motivo,
    });
    s.relatorio = (route) =>
      route.fulfill({
        json: {
          totais: {
            enviados: 1,
            entregues: 1,
            aberturas: 0,
            cliques: 0,
            bounces: 0,
            descadastros: 0,
          },
          contatos: [
            linha("Teste um", "teste1@example.com", "skipped_invalid", "E-mail inválido"),
            linha("Pessoa recusada", "recusada@exemplo.com.br", "failed", "Recusado pelo provedor"),
            linha("Pessoa enviada", "enviada@exemplo.com.br", "sent", null),
          ],
          proximo: null,
        },
      });
    await page.goto(`/email/campaigns/${CAMPANHA}`);
    const item = (t: string) => page.getByRole("listitem").filter({ hasText: t });
    await expect(item("Teste um")).toContainText("teste1@example.com", { timeout: 30_000 });
    await expect(item("Teste um").getByText("E-mail inválido", { exact: true })).toHaveCount(2);
    await expect(item("Pessoa recusada")).toContainText("Falhou");
    await expect(item("Pessoa recusada").getByText("Recusado pelo provedor")).toBeVisible();
    await expect(item("Pessoa enviada")).toContainText("Enviado");
    await expect(item("Pessoa enviada")).not.toContainText(/inválido|Recusado/);
    await claroEEscuro(page, foto, "email8-2-detalhe");
    await em390(page, foto, "email8-3-detalhe-390");
  });
  expect(bloqueados).toEqual([]);
});

test("email-8 B31: Apagar a lista só na tag lista-, recusas dentro da confirmação, clique duplo e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page);
  const s = await rpcs(page);
  const LISTA = "lista-convite-da-aula-ao-vivo-2026-11-15";
  let tags = [
    { id: TAG_B, name: "Lista de espera", contatos: 10 },
    { id: TAG_LISTA, name: LISTA, contatos: 3 },
    { id: TAG_A, name: "Mentoria outubro", contatos: 12 },
  ];
  await page.route(/\/rest\/v1\/rpc\/email_audience_tags/, (route) =>
    route.fulfill({ json: tags }),
  );
  const apagados: Record<string, unknown>[] = [];
  let apagar: Rpc = (route) => route.fulfill({ json: TAG_LISTA });
  await page.route(/\/rest\/v1\/rpc\/delete_tag/, (route) => {
    const c = corpo(route);
    apagados.push(c);
    return apagar(route, c);
  });
  const janela = page.getByRole("alertdialog", { name: "Apagar a lista?" });
  const botaoApagar = janela.getByRole("button", { name: "Apagar lista" });
  const abrir = () => page.getByRole("button", { name: `Apagar a lista ${LISTA}` }).click();

  await test.step("o ícone só na tag lista-; Cancelar não chama nada", async () => {
    await page.goto("/email/campaigns/new");
    await page.getByLabel("Nome da campanha").fill("Convite da aula ao vivo", { timeout: 30_000 });
    await page.getByRole("checkbox", { name: LISTA }).check();
    await expect(page.getByRole("button", { name: /^Apagar a lista / })).toHaveCount(1);
    await expect(page.getByRole("button", { name: "Apagar a lista Mentoria outubro" })).toHaveCount(
      0,
    );
    await abrir();
    await expect(janela).toContainText(
      `A tag ${LISTA} sai de todos os contatos. Os contatos continuam em Contatos.`,
    );
    await claroEEscuro(page, foto, "email8-4-apagar-lista");
    await em390(page, foto, "email8-5-apagar-lista-390");
    await janela.getByRole("button", { name: "Cancelar" }).click();
    await expect(janela).toBeHidden();
    expect(apagados).toHaveLength(0);
  });

  await test.step("recusas dentro da confirmação: 22023 da campanha agendada, 42501 e P0002", async () => {
    const MSG =
      'Esta tag está na campanha "Convite de sexta", que está agendada ou em envio. Espere o envio terminar ou cancele a campanha antes de apagar.';
    apagar = (route) => route.fulfill(erroPg(400, "22023", MSG));
    await abrir();
    await botaoApagar.click();
    await expect(janela.getByRole("alert")).toHaveText(MSG);
    await expect(janela).toBeVisible();
    await expect(botaoApagar).toBeDisabled();
    await claroEEscuro(page, foto, "email8-6-apagar-22023");
    await page.keyboard.press("Escape");
    apagar = (route) =>
      route.fulfill(erroPg(403, "42501", "Seu papel neste workspace não permite editar tags."));
    await abrir();
    await expect(janela.getByRole("alert")).toHaveCount(0);
    await botaoApagar.click();
    await expect(janela.getByRole("alert")).toHaveText(
      "Seu papel neste workspace não permite editar tags.",
    );
    await expect(botaoApagar).toBeEnabled();
    apagar = (route) => route.fulfill(erroPg(404, "P0002", "Tag não encontrada."));
    await botaoApagar.click();
    await expect(janela.getByRole("alert")).toHaveText("Não encontrado.");
    expect(apagados).toHaveLength(3);
    await page.keyboard.press("Escape");
    await expect(page.getByRole("checkbox", { name: LISTA })).not.toBeChecked();
  });

  await test.step("apagar: clique duplo um pedido só; a tag sai da audiência", async () => {
    await page.getByRole("checkbox", { name: LISTA }).check();
    await expect(page.getByRole("status").filter({ hasText: "Vão receber" })).toBeVisible();
    apagar = async (route) => {
      await new Promise((r) => setTimeout(r, 800));
      tags = tags.filter((t) => t.id !== TAG_LISTA);
      return route.fulfill({ json: TAG_LISTA });
    };
    await abrir();
    await botaoApagar.evaluate((b) => {
      (b as HTMLButtonElement).click();
      (b as HTMLButtonElement).click();
    });
    await expect(janela).toBeHidden({ timeout: 30_000 });
    expect(apagados).toHaveLength(4);
    expect(apagados.at(-1)).toEqual({ p_tag_id: TAG_LISTA });
    await expect(page.getByRole("checkbox", { name: LISTA })).toHaveCount(0);
    await expect(page.getByRole("status").filter({ hasText: "Vão receber" })).toHaveCount(0);
    await expect(page.getByLabel("Mentoria outubro")).toBeVisible();
  });
  expect(bloqueados).toEqual([]);
});

test("email-8 B31: quem vai receber na revisão, busca, páginas, tirados na contagem e no Confirmar, erros e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(300_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Convite da aula ao vivo", "scheduled")],
  });
  const s = await rpcs(page);
  const contatos = Array.from({ length: 62 }, (_, i) => destinatario(i + 1, [TAG_A], i === 4));
  audienciaSimulada(s, () => contatos);
  s.elegiveis = 62;
  const lento = s.destinatario;
  s.destinatario = async (route, c) => {
    await new Promise((r) => setTimeout(r, 600));
    return lento(route, c);
  };
  const caixa = (nome: string) => page.getByRole("checkbox", { name: `Enviar para ${nome}` });
  const busca = page.getByRole("searchbox", { name: "Buscar por nome ou e-mail" });
  const lista = page.getByRole("region", { name: "Quem vai receber" });

  await test.step("recolhida: o botão com N e nenhuma leitura antes de abrir", async () => {
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(vaoReceber(page)).toHaveText("Vão receber 62");
    const ver = page.getByRole("button", { name: "Ver e escolher quem vai (62)" });
    await expect(ver).toHaveAttribute("aria-expanded", "false");
    expect(s.destinatarios).toHaveLength(0);
    await ver.click();
    await expect(page.getByRole("status", { name: "Carregando quem vai receber" })).toBeVisible();
    await expect(caixa("Contato 01")).toBeChecked({ timeout: 30_000 });
    s.destinatario = lento;
    await expect(lista.getByRole("checkbox")).toHaveCount(50);
    expect(s.destinatarios[0]).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_tag_any: [TAG_A],
      p_tag_none: [],
      p_limit: 50,
    });
    // Sem nome: o e-mail no lugar do nome.
    await expect(caixa("contato05@exemplo.com.br")).toBeVisible();
  });

  await test.step("tirar 2: contagem, Tirados, clique na linha e Desfazer tudo", async () => {
    await caixa("Contato 03").click();
    await caixa("contato05@exemplo.com.br").click();
    await expect(caixa("Contato 03")).not.toBeChecked();
    await expect(lista).toContainText("Tirados: 2");
    await expect(vaoReceber(page)).toHaveText("Vão receber 60 (2 tirados por você)");
    await expect(page.getByRole("button", { name: "Ver e escolher quem vai (60)" })).toBeVisible();
    // Clicar no nome alterna a caixa.
    await lista.getByText("Contato 07", { exact: true }).click();
    await expect(caixa("Contato 07")).not.toBeChecked();
    await expect(vaoReceber(page)).toHaveText("Vão receber 59 (3 tirados por você)");
    await lista.getByText("Contato 07", { exact: true }).click();
    await expect(vaoReceber(page)).toHaveText("Vão receber 60 (2 tirados por você)");
    await claroEEscuro(page, foto, "email8-7-quem-vai");
  });

  await test.step("páginas: Próxima pelo cursor, Anterior com os tirados de pé", async () => {
    await lista.getByRole("button", { name: "Próxima" }).click();
    await expect(caixa("Contato 62")).toBeVisible({ timeout: 30_000 });
    await expect(lista.getByRole("checkbox")).toHaveCount(12);
    expect(s.destinatarios.at(-1)?.["p_after"]).toBe(contatos[49]!.contact_id);
    await lista.getByRole("button", { name: "Anterior" }).click();
    await expect(caixa("Contato 03")).not.toBeChecked({ timeout: 30_000 });
  });

  await test.step("busca: maiúscula como digitada, volta para a 1ª página; vazio; erro com Tentar de novo", async () => {
    await lista.getByRole("button", { name: "Próxima" }).click();
    await expect(caixa("Contato 62")).toBeVisible({ timeout: 30_000 });
    await busca.fill("CONTATO 0");
    await expect.poll(() => s.destinatarios.at(-1)?.["p_search"]).toBe("CONTATO 0");
    expect(s.destinatarios.at(-1)?.["p_after"]).toBeUndefined();
    await expect(lista.getByRole("checkbox")).toHaveCount(8);
    await expect(caixa("Contato 03")).not.toBeChecked();
    await busca.fill("zzz");
    await expect(lista.getByText("Ninguém encontrado com essa busca.")).toBeVisible({
      timeout: 30_000,
    });
    await claroEEscuro(page, foto, "email8-8-busca-vazia");
    s.destinatario = (route) =>
      route.fulfill(erroPg(403, "42501", "Só admin e editor podem montar campanhas de e-mail."));
    await busca.fill("contato 1");
    await expect(lista.getByRole("alert")).toContainText(
      "Só admin e editor podem montar campanhas de e-mail.",
      { timeout: 30_000 },
    );
    await claroEEscuro(page, foto, "email8-9-erro");
    audienciaSimulada(s, () => contatos);
    await lista.getByRole("button", { name: "Tentar de novo" }).click();
    await expect(lista.getByRole("checkbox")).toHaveCount(10, { timeout: 30_000 });
    await busca.fill("");
    await expect(lista.getByRole("checkbox")).toHaveCount(50, { timeout: 30_000 });
    await em390(page, foto, "email8-10-quem-vai-390");
  });

  await test.step("Desfazer tudo e tirar de novo", async () => {
    await lista.getByRole("button", { name: "Desfazer tudo" }).click();
    await expect(vaoReceber(page)).toHaveText("Vão receber 62");
    await expect(lista.getByRole("button", { name: "Desfazer tudo" })).toHaveCount(0);
    await caixa("Contato 03").click();
    await caixa("contato05@exemplo.com.br").click();
    await expect(vaoReceber(page)).toHaveText("Vão receber 60 (2 tirados por você)");
  });

  await test.step("Confirmar: salvar, os tirados e agendar, nesta ordem", async () => {
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
    expect(s.ordem).toEqual(["salvar", "tirados", "agendar"]);
    const t = s.tirados[0]!;
    expect(t["p_campaign_id"]).toBe(CAMPANHA);
    expect(t["p_revision"]).toBe(1);
    expect([...(t["p_contact_ids"] as string[])].sort()).toEqual([
      contatos[2]!.contact_id,
      contatos[4]!.contact_id,
    ]);
  });
  expect(bloqueados).toEqual([]);
});

test("email-8 B31: todos tirados, recusa dos tirados no Confirmar, Recarregar com os tirados do rascunho e troca de tags", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [
      campanha(CAMPANHA, "Convite da aula ao vivo", "draft", { revision: 4, tag_any: [TAG_A] }),
    ],
  });
  const s = await rpcs(page);
  const contatos = [destinatario(1, [TAG_A]), destinatario(2, [TAG_A]), destinatario(3, [TAG_B])];
  audienciaSimulada(s, () => contatos);
  const caixa = (nome: string) => page.getByRole("checkbox", { name: `Enviar para ${nome}` });
  const confirmar = page.getByRole("button", { name: "Confirmar" });

  await test.step("todos tirados: Confirmar indisponível com a nota", async () => {
    s.elegiveis = 2;
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await page.getByRole("button", { name: "Ver e escolher quem vai (2)" }).click();
    await caixa("Contato 01").click();
    await caixa("Contato 02").click();
    await expect(vaoReceber(page)).toHaveText("Vão receber 0 (2 tirados por você)");
    await expect(page.getByText("Escolha pelo menos 1 contato para receber.")).toBeVisible();
    await expect(confirmar).toBeDisabled();
    await claroEEscuro(page, foto, "email8-11-todos-tirados");
    await caixa("Contato 02").click();
    await expect(confirmar).toBeEnabled();
  });

  await test.step("recusa dos tirados (PT409): para antes de agendar, com o Recarregar", async () => {
    s.tirar = (route) =>
      route.fulfill(erroPg(409, "PT409", "Esta campanha já começou e não pode ser editada."));
    await confirmar.click();
    await expect(page.getByRole("alert")).toHaveText(
      "Esta campanha já começou e não pode ser editada.",
      { timeout: 30_000 },
    );
    expect(s.ordem).toEqual(["salvar", "tirados"]);
    expect(s.agendados).toHaveLength(0);
    await claroEEscuro(page, foto, "email8-12-pt409");
  });

  await test.step("Recarregar: os tirados do rascunho, conferidos na audiência no Revisar", async () => {
    s.tirar = s.banco.tirar;
    // Guardados: o 01 (na audiência da tag A) e o 03 (só na tag B, sem efeito).
    s.excluidosGet = (route) =>
      route.fulfill({
        json: {
          excluidos: [contatos[0]!, contatos[2]!].map(({ contact_id, nome, email }) => ({
            contact_id,
            nome,
            email,
          })),
        },
      });
    s.revisao = 4;
    await page.getByRole("button", { name: "Recarregar" }).click();
    await expect(page.getByLabel("Mentoria outubro")).toBeChecked({ timeout: 30_000 });
    const antes = s.destinatarios.length;
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(vaoReceber(page)).toHaveText("Vão receber 1 (1 tirado por você)", {
      timeout: 30_000,
    });
    const conferidos = s.destinatarios.slice(antes);
    expect(conferidos.map((c) => c["p_search"]).sort()).toEqual([
      contatos[0]!.email,
      contatos[2]!.email,
    ]);
    expect(conferidos.every((c) => c["p_limit"] === 100)).toBe(true);
  });

  await test.step("troca de tags: o tirado de fora da nova audiência sai da conta", async () => {
    await page.getByRole("button", { name: "Voltar e editar" }).click();
    await page.getByLabel("Lista de espera").check();
    await page.getByLabel("Mentoria outubro").uncheck();
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(vaoReceber(page)).toHaveText("Vão receber 2", { timeout: 30_000 });
    await confirmar.click();
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
    expect(s.tirados.at(-1)).toEqual({
      p_campaign_id: CAMPANHA,
      p_revision: 5,
      p_contact_ids: [],
    });
  });
  expect(bloqueados).toEqual([]);
});

// fix (15/11): o Confirmar dava sempre o PT409 desde a auditoria de 15/11 (os tirados sobem a revisão e o agendar ia com
// a do salvar), e "UTM não salva" ficava com a UTM já gravada. O banco simulado confere a revisão em cada RPC.
test("fix revisão: Confirmar com UTM e tirados agenda sem 409, 409 de outra pessoa, Recarregar e UTM desligada sem aviso falso", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  // A campanha como está no banco simulado: a revisão e a UTM gravadas.
  await leituras(page, {
    campanhas: () => [
      campanha(CAMPANHA, "Convite da aula ao vivo", "draft", {
        revision: s.revisao,
        tag_any: [TAG_A],
        utm: s.utms.at(-1)?.["p_utm"] ?? null,
      }),
    ],
  });
  const s = await rpcs(page);
  audienciaSimulada(s, () => [destinatario(1, [TAG_A]), destinatario(2, [TAG_A])]);
  const naoSalva = page.getByText("UTM não salva");
  const chave = page.getByRole("switch", { name: "UTM nesta campanha" });
  const confirmar = page.getByRole("button", { name: "Confirmar" });

  async function revisarComUmTirado() {
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(chave).toBeChecked();
    await expect(naoSalva).toHaveCount(0);
    // Desligar é mudar: até o Confirmar, a UTM ainda não está na campanha.
    await chave.click();
    await expect(naoSalva).toBeVisible();
    await page.getByRole("button", { name: "Ver e escolher quem vai (12)" }).click();
    await page.getByRole("checkbox", { name: "Enviar para Contato 01" }).click();
    await expect(vaoReceber(page)).toHaveText("Vão receber 11 (1 tirado por você)");
  }

  await test.step("UTM desligada e 1 tirado: agenda de primeira, com a revisão de cada passo", async () => {
    await revisarComUmTirado();
    await confirmar.click();
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
    expect(s.ordem).toEqual(["salvar", "utm", "tirados", "agendar"]);
    expect(s.utms[0]!["p_utm"]).toEqual({ enabled: false });
    expect(s.tirados[0]!["p_revision"]).toBe(1);
    expect(s.agendados[0]!["p_revision"]).toBe(2);
    expect(s.revisao).toBe(3);
  });

  await test.step("409 de outra pessoa continua; a UTM já gravada não fica como não salva", async () => {
    s.ordem.length = 0;
    await revisarComUmTirado();
    // Outra pessoa salva a campanha entre o salvar e os tirados.
    s.tirar = (route, c) => {
      s.revisao += 1;
      return s.banco.tirar(route, c);
    };
    await confirmar.click();
    await expect(page.getByRole("alert")).toHaveText(
      "A campanha foi alterada por outra pessoa. Recarregue.",
      { timeout: 30_000 },
    );
    expect(s.ordem).toEqual(["salvar", "utm", "tirados"]);
    expect(s.agendados).toHaveLength(1);
    await expect(confirmar).toBeDisabled();
    await expect(chave).not.toBeChecked();
    await expect(naoSalva).toHaveCount(0);
    await claroEEscuro(page, foto, "fix-1-conflito-real");
  });

  await test.step("Recarregar traz a revisão atual e a UTM gravada; o Confirmar agenda", async () => {
    s.tirar = s.banco.tirar;
    s.ordem.length = 0;
    const atual = s.revisao;
    await page.getByRole("button", { name: "Recarregar" }).click();
    await expect(page.getByRole("alert")).toHaveCount(0);
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(chave).not.toBeChecked();
    await expect(naoSalva).toHaveCount(0);
    await em390(page, foto, "fix-2-recarregado-390");
    await confirmar.click();
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
    // Sem a UTM de novo (já gravada); salvar com a revisão lida, os tirados e o agendar com a devolvida.
    expect(s.ordem).toEqual(["salvar", "tirados", "agendar"]);
    expect(s.salvos.at(-1)!["p_revision"]).toBe(atual);
    expect(s.tirados.at(-1)!["p_revision"]).toBe(atual + 1);
    expect(s.agendados.at(-1)!["p_revision"]).toBe(atual + 2);
  });
  expect(bloqueados).toEqual([]);
});

// Rascunho editável: o detalhe sem números, "Continuar editando" com o rascunho do banco (?rascunho=<id>: a revisão
// atual, os tirados e a UTM gravada) e a lista que leva ao formulário. O banco simulado confere a revisão em cada RPC.
test("rascunho: detalhe sem painel, Continuar editando com o rascunho carregado e agendando sem 409, lista, papéis e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(300_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const contatos = [destinatario(1, [TAG_A]), destinatario(2, [TAG_A])];
  // O rascunho como está no banco simulado: revisão, UTM gravada e status (agendado depois do Confirmar).
  await leituras(page, {
    campanhas: () => [
      campanha(CAMPANHA, "Convite da aula ao vivo", s.agendados.length ? "scheduled" : "draft", {
        revision: s.revisao,
        tag_any: [TAG_A],
        preheader: "Entre 5 minutos antes",
        utm: s.utms.at(-1)?.["p_utm"] ?? { enabled: false },
      }),
    ],
  });
  const s = await rpcs(page);
  s.revisao = 6;
  audienciaSimulada(s, () => contatos);
  s.excluidosGet = (route) =>
    route.fulfill({
      json: {
        excluidos: [
          { contact_id: contatos[0]!.contact_id, nome: "Contato 01", email: contatos[0]!.email },
        ],
      },
    });
  const chave = page.getByRole("switch", { name: "UTM nesta campanha" });
  const continuar = page.getByRole("link", { name: "Continuar editando" });

  await test.step("lista: o rascunho leva ao formulário com ele carregado", async () => {
    await page.goto("/email/campaigns");
    await expect(page.getByRole("link", { name: /Convite da aula ao vivo/ })).toHaveAttribute(
      "href",
      `/email/campaigns/new?rascunho=${CAMPANHA}`,
      { timeout: 30_000 },
    );
  });

  await test.step("detalhe do rascunho: o resumo e a UTM, sem números, contatos nem link", async () => {
    await page.goto(`/email/campaigns/${CAMPANHA}`);
    await expect(page.getByRole("heading", { name: "Rascunho" })).toBeVisible({ timeout: 30_000 });
    const resumo = page.locator("dl").filter({ hasText: "Modelo" }).first();
    await expect(resumo).toContainText("ModeloBoas-vindas da mentoria");
    await expect(resumo).toContainText("AudiênciaMentoria outubro");
    await expect(resumo).toContainText("AssuntoA aula de hoje começa às 20h");
    await expect(resumo).toContainText("Pré-cabeçalhoEntre 5 minutos antes");
    await expect(continuar).toHaveAttribute("href", `/email/campaigns/new?rascunho=${CAMPANHA}`);
    await expect(chave).not.toBeChecked();
    await expect(page.getByText(/fica congelada/)).toHaveCount(0);
    await expect(page.getByLabel("Números da campanha")).toHaveCount(0);
    await expect(page.getByRole("heading", { name: "Contatos" })).toHaveCount(0);
    await expect(
      page.getByRole("button", { name: /Link para o cliente|Links para o cliente/ }),
    ).toHaveCount(0);
    expect(s.resumos).toHaveLength(0);
    await claroEEscuro(page, foto, "rascunho-1-detalhe");
    await em390(page, foto, "rascunho-2-detalhe-390");
  });

  await test.step("Continuar editando: o rascunho do banco no formulário", async () => {
    await continuar.click();
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/new\\?rascunho=${CAMPANHA}$`));
    await expect(page.getByRole("heading", { name: "Continuar a campanha" })).toBeVisible();
    await expect(page.getByLabel("Nome da campanha")).toHaveValue("Convite da aula ao vivo", {
      timeout: 30_000,
    });
    await expect(page.getByLabel("Modelo", { exact: true })).toHaveValue(TEMPLATE);
    await expect(page.getByLabel("Mentoria outubro")).toBeChecked();
    await expect(page.getByLabel("Assunto")).toHaveValue("A aula de hoje começa às 20h");
    await expect(page.getByLabel("Pré-cabeçalho")).toHaveValue("Entre 5 minutos antes");
    await claroEEscuro(page, foto, "rascunho-3-formulario");
    await page.getByRole("button", { name: "Revisar" }).click();
    // O tirado guardado, conferido na audiência; a UTM gravada, sem "UTM não salva".
    await expect(vaoReceber(page)).toHaveText("Vão receber 11 (1 tirado por você)", {
      timeout: 30_000,
    });
    await expect(chave).not.toBeChecked();
    await expect(page.getByText("UTM não salva")).toHaveCount(0);
    await em390(page, foto, "rascunho-4-revisao-390");
  });

  await test.step("409 de outra pessoa: o Recarregar traz a revisão atual", async () => {
    s.revisao += 1;
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page.getByRole("alert")).toHaveText(
      "A campanha foi alterada por outra pessoa. Recarregue.",
      { timeout: 30_000 },
    );
    expect(s.salvos.at(-1)!["p_revision"]).toBe(6);
    expect(s.agendados).toHaveLength(0);
    await page.getByRole("button", { name: "Recarregar" }).click();
    await expect(page.getByRole("alert")).toHaveCount(0);
  });

  await test.step("Confirmar: salvar com a revisão atual, os tirados e agendar sem 409", async () => {
    s.ordem.length = 0;
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(vaoReceber(page)).toHaveText("Vão receber 11 (1 tirado por você)", {
      timeout: 30_000,
    });
    await page.getByRole("button", { name: "Confirmar" }).click();
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
    expect(s.ordem).toEqual(["salvar", "tirados", "agendar"]);
    expect(s.salvos.at(-1)).toMatchObject({ p_id: CAMPANHA, p_revision: 7 });
    expect(s.tirados.at(-1)).toEqual({
      p_campaign_id: CAMPANHA,
      p_revision: 8,
      p_contact_ids: [contatos[0]!.contact_id],
    });
    expect(s.agendados.at(-1)!["p_revision"]).toBe(9);
    expect(s.utms).toHaveLength(0);
  });

  await test.step("já agendada: o ?rascunho= abre o detalhe", async () => {
    await page.goto(`/email/campaigns/new?rascunho=${CAMPANHA}`);
    await expect(page).toHaveURL(new RegExp(`/email/campaigns/${CAMPANHA}$`), {
      timeout: 30_000,
    });
  });

  await test.step("rascunho que não existe: Não encontrado.; erro da leitura com Tentar de novo", async () => {
    await page.goto("/email/campaigns/new?rascunho=00000000-0000-4000-8000-0000000000ff");
    await expect(page.getByRole("alert")).toContainText("Não encontrado.", { timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Tentar de novo" })).toBeVisible();
    await expect(page.getByLabel("Nome da campanha")).toHaveCount(0);
    s.agendados.length = 0;
    s.excluidosGet = (route) =>
      route.fulfill(erroPg(400, "22023", "Campanha inválida para esta leitura."));
    await page.goto(`/email/campaigns/new?rascunho=${CAMPANHA}`);
    await expect(page.getByRole("alert")).toContainText("Campanha inválida para esta leitura.", {
      timeout: 30_000,
    });
    await claroEEscuro(page, foto, "rascunho-5-erro");
  });
  expect(bloqueados).toEqual([]);
});

test("rascunho: agent e viewer veem o resumo sem Continuar editando; a lista leva ao detalhe", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [campanha(CAMPANHA, "Convite da aula ao vivo", "draft")],
  });
  await rpcs(page);
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });
  await page.goto("/email/campaigns");
  await expect(page.getByRole("link", { name: /Convite da aula ao vivo/ })).toHaveAttribute(
    "href",
    `/email/campaigns/${CAMPANHA}`,
    { timeout: 30_000 },
  );
  await page.goto(`/email/campaigns/${CAMPANHA}`);
  await expect(page.getByRole("heading", { name: "Rascunho" })).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("link", { name: "Continuar editando" })).toHaveCount(0);
  await expect(page.getByText("Só admin e editor mudam a UTM da campanha.")).toBeVisible();
  await claroEEscuro(page, foto, "rascunho-6-viewer");
  // O ?rascunho= também barra quem não edita.
  await page.goto(`/email/campaigns/new?rascunho=${CAMPANHA}`);
  await expect(page.getByText("Você não tem permissão para isso.")).toBeVisible({
    timeout: 30_000,
  });
  expect(bloqueados).toEqual([]);
});

// B33 (Manywolf docs/recados-front.md, bloco 25): apagar o rascunho pela lista e pelo detalhe. A email_campaign_delete
// simulada como o banco: só rascunho, p_revision igual à revisão de agora (senão o PT409), e a campanha some das
// leituras; a que não existe dá P0002.
const AGENDADA = "00000000-0000-4000-8000-0000000000c2";
const NOME_RASCUNHO = "Convite da aula ao vivo";

async function apagarSimulado(page: Page) {
  const s = {
    revisao: 2,
    existe: true,
    pedidos: [] as Record<string, unknown>[],
  };
  await leituras(page, {
    campanhas: () => [
      ...(s.existe ? [campanha(CAMPANHA, NOME_RASCUNHO, "draft", { revision: s.revisao })] : []),
      campanha(AGENDADA, "Aviso da turma de dezembro", "scheduled"),
    ],
  });
  await rpcs(page);
  await page.route(/\/rest\/v1\/rpc\/email_campaign_delete/, async (route) => {
    const c = corpo(route);
    s.pedidos.push(c);
    // O tempo de um pedido de verdade: o clique duplo cai com o primeiro ainda em curso.
    await new Promise((r) => setTimeout(r, 400));
    if (c["p_id"] === AGENDADA) {
      return route.fulfill(
        erroPg(409, "PT409", "Esta campanha já começou e não pode ser editada."),
      );
    }
    if (c["p_id"] !== CAMPANHA || !s.existe) {
      return route.fulfill(erroPg(404, "P0002", "Campanha não encontrada."));
    }
    if (Number(c["p_revision"]) !== s.revisao) {
      return route.fulfill(
        erroPg(409, "PT409", "A campanha foi alterada por outra pessoa. Recarregue."),
      );
    }
    s.existe = false;
    return route.fulfill({ json: true });
  });
  return s;
}

async function comPapel(page: Page, role: string) {
  await page.unroute(/\/rest\/v1\/memberships\?/);
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role })) });
  });
}

const janelaApagar = (page: Page) =>
  page.getByRole("alertdialog", { name: `Apagar a campanha '${NOME_RASCUNHO}'?` });
const botaoApagar = (page: Page) =>
  janelaApagar(page).getByRole("button", { name: "Apagar", exact: true });
const avisoApagada = (page: Page) =>
  page.getByRole("status").filter({ hasText: "Campanha apagada." });

// Revisão velha: a frase do banco dentro da confirmação e o "Apagar" desligado; reaberta, já com a revisão relida.
async function revisaoVelha(page: Page, s: { revisao: number }, abrir: () => Promise<void>) {
  s.revisao += 1;
  await abrir();
  await botaoApagar(page).click();
  await expect(janelaApagar(page).getByRole("alert")).toHaveText(
    "A campanha foi alterada por outra pessoa. Recarregue.",
    { timeout: 20_000 },
  );
  await expect(botaoApagar(page)).toBeDisabled();
}

// Clique duplo no "Apagar": um pedido só, com a revisão de agora.
async function apagarComCliqueDuplo(page: Page, s: { revisao: number; pedidos: unknown[] }) {
  const antes = s.pedidos.length;
  await expect(botaoApagar(page)).toBeEnabled();
  await botaoApagar(page).evaluate((b) => {
    (b as HTMLButtonElement).click();
    (b as HTMLButtonElement).click();
  });
  await expect(janelaApagar(page)).toHaveCount(0, { timeout: 20_000 });
  expect(s.pedidos.slice(antes)).toEqual([{ p_id: CAMPANHA, p_revision: s.revisao }]);
}

test("B33 apagar pela lista: Cancelar não chama, revisão velha, clique duplo, agendada sem menu e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await apagarSimulado(page);
  const menu = page.getByRole("button", { name: `Mais ações da campanha ${NOME_RASCUNHO}` });
  const abrir = async () => {
    await menu.click();
    await page.getByRole("menuitem", { name: "Apagar" }).click();
    await expect(janelaApagar(page)).toBeVisible();
  };

  await test.step("o menu só no rascunho; Cancelar não chama", async () => {
    await page.goto("/email/campaigns");
    await expect(menu).toBeVisible({ timeout: 30_000 });
    await expect(
      page.getByRole("button", { name: "Mais ações da campanha Aviso da turma de dezembro" }),
    ).toHaveCount(0);
    await abrir();
    await expect(janelaApagar(page)).toContainText(
      "O rascunho some da lista, com os contatos que você tirou dele. Não dá para desfazer.",
    );
    await claroEEscuro(page, foto, "b33-1-lista-confirmacao");
    await janelaApagar(page).getByRole("button", { name: "Cancelar" }).click();
    await expect(janelaApagar(page)).toHaveCount(0);
    await expect(menu).toBeFocused();
    expect(s.pedidos).toHaveLength(0);
  });

  await test.step("revisão velha: a frase do banco e o Apagar desligado", async () => {
    await revisaoVelha(page, s, abrir);
    expect(s.pedidos.at(-1)).toEqual({ p_id: CAMPANHA, p_revision: 2 });
    await claroEEscuro(page, foto, "b33-2-lista-revisao-velha");
    await janelaApagar(page).getByRole("button", { name: "Cancelar" }).click();
  });

  await test.step("390 px: a confirmação cabe", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    await abrir();
    expect((await janelaApagar(page).boundingBox())!.width).toBeLessThanOrEqual(390);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "b33-3-lista-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("reaberta com a revisão relida: clique duplo manda um pedido só", async () => {
    await apagarComCliqueDuplo(page, s);
    await expect(avisoApagada(page)).toBeVisible();
    await expect(page.getByRole("link", { name: new RegExp(NOME_RASCUNHO) })).toHaveCount(0);
    await expect(page.getByRole("link", { name: /Aviso da turma de dezembro/ })).toBeVisible();
    await claroEEscuro(page, foto, "b33-4-lista-apagada");
  });
  expect(bloqueados).toEqual([]);
});

test("B33 apagar pelo detalhe: ao lado de Continuar editando, revisão velha, clique duplo, volta à lista, Não encontrado. no formulário e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await apagarSimulado(page);
  const apagarRascunho = page.getByRole("button", { name: "Apagar rascunho" });
  const abrir = async () => {
    await apagarRascunho.click();
    await expect(janelaApagar(page)).toBeVisible();
  };

  await test.step("agendada: sem Apagar rascunho", async () => {
    await page.goto(`/email/campaigns/${AGENDADA}`);
    await expect(page.getByRole("heading", { name: "Aviso da turma de dezembro" })).toBeVisible({
      timeout: 30_000,
    });
    await expect(apagarRascunho).toHaveCount(0);
  });

  await test.step("rascunho: Apagar rascunho ao lado de Continuar editando; Cancelar não chama", async () => {
    await page.goto(`/email/campaigns/${CAMPANHA}`);
    await expect(apagarRascunho).toBeVisible({ timeout: 30_000 });
    const continuar = page.getByRole("link", { name: "Continuar editando" });
    const [a, b] = [(await continuar.boundingBox())!, (await apagarRascunho.boundingBox())!];
    expect(Math.abs(a.y - b.y)).toBeLessThan(4);
    expect(b.x).toBeGreaterThan(a.x);
    await claroEEscuro(page, foto, "b33-5-detalhe");
    await abrir();
    await janelaApagar(page).getByRole("button", { name: "Cancelar" }).click();
    await expect(janelaApagar(page)).toHaveCount(0);
    await expect(apagarRascunho).toBeFocused();
    expect(s.pedidos).toHaveLength(0);
  });

  await test.step("revisão velha: a frase do banco e o Apagar desligado", async () => {
    await revisaoVelha(page, s, abrir);
    await claroEEscuro(page, foto, "b33-6-detalhe-revisao-velha");
    await janelaApagar(page).getByRole("button", { name: "Cancelar" }).click();
  });

  await test.step("390 px: os dois botões e a confirmação cabem", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    await apagarRascunho.scrollIntoViewIfNeeded();
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await claroEEscuro(page, foto, "b33-7-detalhe-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await test.step("reaberta com a revisão relida: clique duplo, um pedido e a lista com Campanha apagada.", async () => {
    await abrir();
    await apagarComCliqueDuplo(page, s);
    await expect(page).toHaveURL(/\/email\/campaigns$/, { timeout: 20_000 });
    await expect(avisoApagada(page)).toBeVisible();
    await expect(page.getByRole("link", { name: new RegExp(NOME_RASCUNHO) })).toHaveCount(0);
    await claroEEscuro(page, foto, "b33-8-detalhe-apagada");
    // O aviso não volta no F5.
    await page.reload();
    await expect(page.getByRole("link", { name: /Aviso da turma de dezembro/ })).toBeVisible({
      timeout: 30_000,
    });
    await expect(avisoApagada(page)).toHaveCount(0);
  });

  await test.step("o formulário com ?rascunho= do apagado: Não encontrado.", async () => {
    await page.goto(`/email/campaigns/new?rascunho=${CAMPANHA}`);
    await expect(page.getByRole("alert")).toContainText("Não encontrado.", { timeout: 30_000 });
    await expect(page.getByLabel("Nome da campanha")).toHaveCount(0);
    await claroEEscuro(page, foto, "b33-9-formulario-nao-encontrado");
  });
  expect(bloqueados).toEqual([]);
});

test("B33 papéis: editor apaga; agent e viewer sem o menu na lista nem Apagar rascunho no detalhe", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await apagarSimulado(page);
  const menu = page.getByRole("button", { name: `Mais ações da campanha ${NOME_RASCUNHO}` });
  const apagarRascunho = page.getByRole("button", { name: "Apagar rascunho" });

  for (const role of ["editor", "agent", "viewer"]) {
    await test.step(role, async () => {
      await comPapel(page, role);
      const pode = role === "editor";
      await page.goto("/email/campaigns");
      await expect(page.getByRole("link", { name: new RegExp(NOME_RASCUNHO) })).toBeVisible({
        timeout: 30_000,
      });
      await expect(menu).toHaveCount(pode ? 1 : 0);
      await page.goto(`/email/campaigns/${CAMPANHA}`);
      await expect(page.getByRole("heading", { name: "Rascunho" })).toBeVisible({
        timeout: 30_000,
      });
      await expect(apagarRascunho).toHaveCount(pode ? 1 : 0);
      await claroEEscuro(page, foto, `b33-10-${role}`);
    });
  }
  expect(s.pedidos).toHaveLength(0);
  expect(bloqueados).toEqual([]);
});

// B36 (Manywolf docs/recados-front.md:818-843): o "Enviar teste" da campanha, o mesmo componente do modelo, com
// { campaign_id, emails }. No detalhe em rascunho, agendada, enviando e pausada (admin e editor); na revisão da campanha
// nova só com o rascunho salvo. O e-mail da sessão vira um simulado e os e-mails das capturas saem cobertos.
const EMAIL_SIMULADO = "teste.simulado@exemplo.com.br";
async function emailDaSessao(page: Page, email: string) {
  await page.evaluate((e) => {
    const chave = Object.keys(localStorage).find((k) => /^sb-.+-auth-token$/.test(k));
    if (!chave) throw new Error("sem sessão guardada");
    const sessao = JSON.parse(localStorage.getItem(chave) ?? "{}") as { user?: { email?: string } };
    if (!sessao.user) throw new Error("sessão sem usuário");
    sessao.user.email = e;
    localStorage.setItem(chave, JSON.stringify(sessao));
  }, email);
}

test("B36 enviar teste da campanha: detalhe por status e papel, revisão só com rascunho salvo, e-mails, pulados, teto e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(300_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await emailDaSessao(page, EMAIL_SIMULADO);
  let status = "draft";
  await leituras(page, {
    campanhas: () => [
      campanha(CAMPANHA, "Convite da aula ao vivo", status, {
        started_at: ["sending", "paused", "done", "canceled", "failed"].includes(status)
          ? agora
          : null,
      }),
    ],
  });
  await rpcs(page);
  const envios: Record<string, unknown>[] = [];
  let resposta: (route: Route) => Promise<void> = (route) =>
    route.fulfill({ json: { enviados: 1, pulados: [] } });
  await page.route(/\/functions\/v1\/mw-email-send-test/, (route) => {
    envios.push(corpo(route));
    return resposta(route);
  });
  const ANA = "ana.teste@exemplo.com.br";
  const BIA = "bia.teste@exemplo.com.br";
  const BLOQUEIO = "Está na lista de bloqueio deste workspace (devolução ou reclamação).";
  const gatilho = page.getByRole("button", { name: "Enviar teste" });
  const janela = page.getByRole("dialog", { name: "Enviar teste" });
  const campo = janela.getByLabel("Enviar para");
  const enviar = janela.getByRole("button", { name: /^(Enviar teste|Enviando…)$/ });
  const foto390 = async (nome: string) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(() => page.evaluate(() => window.innerWidth)).toBe(390);
    // A janela já aberta se ajusta depois da troca de largura: espera o novo tamanho.
    await expect.poll(async () => (await janela.boundingBox())!.width).toBeLessThanOrEqual(390);
    expect(await janela.evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await page.screenshot({
      path: foto(nome),
      mask: [rodape(page), campo, janela.locator("[data-email]")],
    });
    await page.setViewportSize({ width: 1440, height: 900 });
  };
  const detalhe = async () => {
    await page.goto(`/email/campaigns/${CAMPANHA}`);
    await expect(page.getByRole("heading", { name: "Convite da aula ao vivo" })).toBeVisible({
      timeout: 30_000,
    });
  };

  await test.step("detalhe do rascunho: o campo com o e-mail da sessão; troca, acréscimo e repetido", async () => {
    await detalhe();
    await gatilho.click();
    await expect(campo).toHaveValue(EMAIL_SIMULADO);
    await expect(campo).toHaveAccessibleDescription(
      "Um por linha ou separados por vírgula. Até 5.",
    );
    resposta = async (route) => {
      await new Promise((r) => setTimeout(r, 600));
      return route.fulfill({ json: { enviados: 1, pulados: [{ email: BIA, motivo: BLOQUEIO }] } });
    };
    await campo.fill(`Ana.Teste@Exemplo.com.br, ${BIA}\n  ${ANA}  `);
    await enviar.dblclick();
    await expect(janela.getByRole("button", { name: "Enviando…" })).toBeVisible();
    await expect(janela.getByRole("status")).toContainText(`Teste enviado para: ${ANA}.`);
    await expect(janela.getByRole("status")).toContainText(`Não enviado para ${BIA}: ${BLOQUEIO}`);
    expect(envios).toEqual([{ campaign_id: CAMPANHA, emails: [ANA, BIA] }]);
    await foto390("b36-campanha-1-detalhe-390");
  });

  await test.step("6 e-mails e vazio desligam; teto e e-mail inválido com o texto como veio", async () => {
    const seis = Array.from({ length: 6 }, (_, i) => `pessoa${i + 1}@exemplo.com.br`);
    await campo.fill(seis.join(","));
    await expect(janela.getByText("Até 5 e-mails por teste.")).toBeVisible();
    await expect(enviar).toBeDisabled();
    await campo.fill("");
    await expect(enviar).toBeDisabled();
    for (const [st, texto] of [
      [429, "Limite de 20 e-mails de teste por hora atingido. Tente de novo mais tarde."],
      [400, "E-mail inválido: ana@."],
    ] as const) {
      resposta = (route) => route.fulfill({ status: st, json: { error: texto } });
      await campo.fill(ANA);
      await enviar.click();
      await expect(janela.getByRole("alert")).toHaveText(texto);
    }
    await foto390("b36-campanha-2-teto-390");
    await page.keyboard.press("Escape");
    await expect(janela).toHaveCount(0);
  });

  await test.step("status: agendada, enviando e pausada têm; enviada, cancelada e com falha não", async () => {
    for (const [st, tem] of [
      ["scheduled", true],
      ["sending", true],
      ["paused", true],
      ["done", false],
      ["canceled", false],
      ["failed", false],
    ] as const) {
      status = st;
      await detalhe();
      await expect(gatilho, st).toHaveCount(tem ? 1 : 0);
    }
  });

  await test.step("revisão sem rascunho salvo: sem o botão", async () => {
    await page.goto("/email/campaigns/new");
    await preencherCampanha(page);
    await page.getByRole("button", { name: "Revisar" }).click();
    await expect(page.getByRole("button", { name: "Confirmar" })).toBeVisible({ timeout: 30_000 });
    await expect(gatilho).toHaveCount(0);
  });

  await test.step("revisão do rascunho salvo: entre Voltar e editar e Confirmar; manda campaign_id", async () => {
    status = "draft";
    await page.goto(`/email/campaigns/new?rascunho=${CAMPANHA}`);
    await expect(page.getByLabel("Nome da campanha")).toHaveValue("Convite da aula ao vivo", {
      timeout: 30_000,
    });
    await page.getByRole("button", { name: "Revisar" }).click();
    const confirmar = page.getByRole("button", { name: "Confirmar" });
    await expect(confirmar).toBeVisible({ timeout: 30_000 });
    const x = async (l: Locator) => (await l.boundingBox())!.x;
    const voltar = page.getByRole("button", { name: "Voltar e editar" });
    expect(await x(voltar)).toBeLessThan(await x(gatilho));
    expect(await x(gatilho)).toBeLessThan(await x(confirmar));
    resposta = (route) => route.fulfill({ json: { enviados: 1, pulados: [] } });
    await gatilho.click();
    await expect(campo).toHaveValue(EMAIL_SIMULADO);
    await enviar.click();
    await expect(janela.getByRole("status")).toHaveText(`Teste enviado para: ${EMAIL_SIMULADO}.`);
    expect(envios.at(-1)).toEqual({ campaign_id: CAMPANHA, emails: [EMAIL_SIMULADO] });
    await foto390("b36-campanha-3-revisao-390");
    await page.keyboard.press("Escape");
  });

  await test.step("viewer: o detalhe do rascunho sem o botão", async () => {
    await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
      const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
      await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
    });
    await detalhe();
    await expect(gatilho).toHaveCount(0);
  });

  expect(bloqueados).toEqual([]);
});

// B38 (Manywolf docs/recados-front.md:895-896): a campanha de e-mail pausada por empresa arquivada, na lista e no
// detalhe, com o texto do MOTIVO_PAUSA_CAMPANHA.
test("B38 pausa: empresa arquivada na lista e no detalhe; 390 px", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  await leituras(page, {
    campanhas: () => [
      campanha(CAMPANHA, "Convite da aula ao vivo", "paused", {
        pause_reason: "archived",
        started_at: agora,
      }),
    ],
  });
  await rpcs(page);
  const ARQUIVADA = "Pausada: a empresa foi arquivada. Retome depois de restaurar.";

  await test.step("lista", async () => {
    await page.goto("/email/campaigns");
    const itens = page.getByRole("list", { name: "Campanhas" }).getByRole("listitem");
    await expect(itens).toHaveCount(1, { timeout: 30_000 });
    await expect(itens.first().getByText(ARQUIVADA, { exact: true })).toBeVisible();
    await em390(page, foto, "b38-pausa-lista-390");
  });

  await test.step("detalhe", async () => {
    await page.goto(`/email/campaigns/${CAMPANHA}`);
    await expect(page.getByText(ARQUIVADA, { exact: true })).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("Pausada", { exact: true })).toBeVisible();
    await em390(page, foto, "b38-pausa-detalhe-390");
  });
  expect(bloqueados).toEqual([]);
});
