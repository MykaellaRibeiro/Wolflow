import {
  expect,
  test,
  type Locator,
  type Page,
  type Route,
  type WebSocketRoute,
} from "@playwright/test";

import { buscaDoPedido, gruposComBusca } from "./grupos-busca";

// Prova da F9 + F10 (campanha de grupo), simulada por page.route: login real no Wolf Gestão; toda escrita sai
// bloqueada e as RPCs da campanha, a Edge mw-flow-asset, o Storage, os números e os grupos respondem pelo mock. O
// Realtime é um servidor Phoenix falso (page.routeWebSocket) que aceita as 6 assinaturas (3 tabelas, INSERT e UPDATE)
// e empurra eventos. Cada estado sai em claro e escuro; lista e editor também em 390 px.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const CONTA = "00000000-0000-4000-8000-0000000000a1";
const CAMPANHA = "00000000-0000-4000-8000-0000000000c1";
const PNG = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==",
  "base64",
);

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
  // B38: a conta de teste é @wolfgestao.com; a confirmação da equipe (código no e-mail) não é o assunto daqui.
  await page.route(/\/rest\/v1\/rpc\/is_wolf_staff/, (route) => route.fulfill({ json: true }));
  await page.goto("/login");
  const botao = page.getByRole("button", { name: "Entrar", exact: true });
  await expect(botao).toBeEnabled({ timeout: 60_000 });
  await preencher(page.locator("#email"), email);
  await preencher(page.locator("#senha"), senha);
  // Indisponível (aria-disabled): o clique chega ao botão e não abre nada.
  await botao.click({ force: true });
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
          .map((a) => a.finished),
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
  await expect
    .poll(() => page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth))
    .toBe(true);
  await claroEEscuro(page, foto, nome);
  await page.setViewportSize({ width: 1440, height: 900 });
}

const erroPg = (status: number, code: string, message: string) => ({
  status,
  json: { code, message, details: null, hint: null },
});
const corpo = (route: Route) => (route.request().postDataJSON() ?? {}) as Record<string, unknown>;
const hora = (deslocamentoMs: number) => new Date(Date.now() + deslocamentoMs).toISOString();

// Datas relativas ao dia do teste, pelo relógio do navegador (o mesmo que a tela usa): amanhã em São Paulo mais
// `dias`, como "AAAA-MM-DD". São Paulo fica em UTC-3 o ano todo (sem horário de verão desde 2019).
async function diaEmSaoPaulo(page: Page, dias = 0) {
  const agora = await page.evaluate(() => Date.now());
  return new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(
    new Date(agora + (1 + dias) * 86_400_000),
  );
}
const emSaoPaulo = (dia: string, h: number) =>
  new Date(`${dia}T${String(h).padStart(2, "0")}:00:00-03:00`).toISOString();
const dataBr = (dia: string) => dia.split("-").reverse().join("/");

const conta = {
  id: CONTA,
  workspace_id: WOLF_GESTAO,
  provider: "evolution",
  phone: "5511912345678",
  profile_name: "Wolf VIP",
  status: "connected",
  status_reason: null,
  connected_at: "2026-10-20T12:00:00.000Z",
  private_send_risk_accepted_at: null,
  private_send_risk_accepted_by: null,
  private_send_risk_terms_version: null,
  created_at: "2026-10-20T12:00:00.000Z",
  updated_at: "2026-10-20T12:00:00.000Z",
};
const grupos = ["Mentoria Wolf Turma 7", "Clientes VIP Black", "Lançamento Outubro"].map(
  (s, i) => ({
    id: `00000000-0000-4000-8000-00000000010${i}`,
    wa_account_id: CONTA,
    subject: s,
    size: 900 - i * 100,
    synced_at: "2026-10-20T12:00:00.000Z",
    created_at: new Date(Date.parse("2026-10-20T12:00:00.000Z") - i * 60_000).toISOString(),
  }),
);
const GRUPOS = grupos.map((g) => g.id);

type Etapa = Record<string, unknown>;
const etapa = (id: string, kind: string, sendAt: string, extra: Etapa = {}): Etapa => ({
  id,
  send_at: sendAt,
  kind,
  body: kind === "text" ? "A aula de hoje começa às 20h." : null,
  media_asset_id: null,
  poll_question: null,
  poll_options: null,
  poll_multi: false,
  mention_all: false,
  status: "pending",
  broadcast_id: null,
  broadcast: null,
  groups: [],
  votos: null,
  votantes: null,
  leitura: null,
  ...extra,
});
const relatorio = (status: string, steps: Etapa[], rev = 1, extra: Etapa = {}) => ({
  id: CAMPANHA,
  workspace_id: WOLF_GESTAO,
  wa_account_id: CONTA,
  name: "Lançamento de outubro",
  group_ids: GRUPOS,
  status,
  draft_revision: rev,
  created_by: null,
  created_at: "2026-10-20T12:00:00.000Z",
  updated_at: "2026-10-20T12:00:00.000Z",
  steps,
  ...extra,
});

// Servidor Phoenix falso do Realtime: responde ao join com um id por assinatura (tabela e evento) e guarda o socket
// para empurrar eventos postgres_changes.
function realtimeFalso(page: Page) {
  // Um canal por assinatura (o sino e outras telas também assinam): o evento vai ao canal que tem a tabela.
  const canais: { ws: WebSocketRoute; topic: string; ids: Record<string, number> }[] = [];
  const estado = {
    get topic() {
      return canais.find((c) => "wa_group_campaigns:UPDATE" in c.ids)?.topic ?? null;
    },
  };
  const joins: { event: string; table: string; filter?: string }[][] = [];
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
        joins.push(filtros);
        const ids: Record<string, number> = {};
        const resposta = filtros.map((f, i) => {
          ids[`${f.table}:${f.event}`] = 9000 + i;
          return { ...f, id: 9000 + i };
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
  return { estado, joins, empurrar };
}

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

type Rpc = (route: Route, c: Record<string, unknown>) => Promise<void>;
// Campanha simulada: a lista, as etapas da próxima mensagem, o report e as 3 RPCs de escrita. O save devolve a
// revisão seguinte e passa a lista de etapas para o report (como o banco); schedule e control mudam o status.
async function campanhaSimulada(page: Page, inicial: ReturnType<typeof relatorio>) {
  const s = {
    rel: inicial,
    lista: [] as Etapa[],
    etapasLista: [] as Etapa[],
    relatorios: 0,
    salvos: [] as Record<string, unknown>[],
    agendados: [] as Record<string, unknown>[],
    controles: [] as Record<string, unknown>[],
    assets: [] as string[],
    ativos: 0,
    maxAtivos: 0,
    atrasoSave: 0,
    atrasoUpload: 0,
    salvar: null as Rpc | null,
    agendar: null as Rpc | null,
    controlar: null as Rpc | null,
    // B16: as trocas de UTM e o handler da vez.
    utms: [] as Record<string, unknown>[],
    utm: null as Rpc | null,
    arquivados: [] as Record<string, unknown>[],
    arquivar: null as Rpc | null,
    leiturasLista: [] as URLSearchParams[],
    contas: [conta] as Record<string, unknown>[],
  };
  await rotacoesNaPagina(page);
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) => route.fulfill({ json: s.contas }));
  await page.route(/\/rest\/v1\/wa_groups\?/, (route) => route.fulfill({ json: grupos }));
  // B43: a escolha e a busca de grupos vêm da wa_groups_search (a mesma lista).
  await gruposComBusca(page, () => grupos);
  await page.route(/\/rest\/v1\/wa_group_campaigns\?/, (route) => {
    s.leiturasLista.push(new URL(route.request().url()).searchParams);
    return route.fulfill({ json: s.lista });
  });
  // Apagar (arquivar): a campanha sai da lista, como no banco (a leitura filtra archived_at is null).
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_archive/, async (route) => {
    const c = corpo(route);
    s.arquivados.push(c);
    if (s.arquivar) return s.arquivar(route, c);
    await new Promise((r) => setTimeout(r, 500));
    const item = s.lista.find((x) => x["id"] === c["p_campaign_id"]);
    s.lista = s.lista.filter((x) => x["id"] !== c["p_campaign_id"]);
    return route.fulfill({ json: { status: item?.["status"] ?? s.rel.status, draft_revision: 9 } });
  });
  await page.route(/\/rest\/v1\/wa_group_campaign_steps\?/, (route) =>
    route.fulfill({ json: s.etapasLista }),
  );
  // B16: o cartão UTM do editor lê a troca (só a coluna utm) e a prévia; simuladas aqui, fora da lista.
  await page.route(/\/rest\/v1\/wa_group_campaigns\?select=id%2Cutm/, (route) =>
    route.fulfill({ json: { id: CAMPANHA, utm: null } }),
  );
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
  await page.route(/\/rest\/v1\/rpc\/campaign_utm_set/, (route) => {
    const c = corpo(route);
    s.utms.push(c);
    if (s.utm) return s.utm(route, c);
    return route.fulfill({ json: { override: c["p_utm"], utm: null } });
  });
  await page.route(/\/rest\/v1\/rpc\/utm_preview/, (route) =>
    route.fulfill({
      json: "https://exemplo.com/?utm_source=whatsapp&utm_medium=grupo-vip&utm_campaign=lancamento-de-outubro&utm_content=link-1&utm_id=w-1a2b3c4d",
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_report/, (route) => {
    s.relatorios += 1;
    return route.fulfill({ json: s.rel });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_save/, async (route) => {
    const c = corpo(route);
    s.salvos.push(c);
    s.ativos += 1;
    s.maxAtivos = Math.max(s.maxAtivos, s.ativos);
    if (s.atrasoSave) await new Promise((r) => setTimeout(r, s.atrasoSave));
    s.ativos -= 1;
    if (s.salvar) return s.salvar(route, c);
    const rev = c["p_campaign_id"] ? Number(c["p_draft_revision"]) + 1 : 1;
    const p = c["p_payload"] as Record<string, unknown>;
    const antigas = new Map((s.rel.steps as Etapa[]).map((e) => [e["id"], e]));
    s.rel = {
      ...s.rel,
      name: String(p["name"]),
      wa_account_id: String(p["wa_account_id"]),
      rotation_id: (p["rotation_id"] as string | null | undefined) ?? null,
      group_ids: p["group_ids"] as string[],
      draft_revision: rev,
      // Travada fica como estava no banco; a editável é refeita com o que veio.
      steps: (p["steps"] as Etapa[]).map((e) => {
        const a = antigas.get(e["id"]);
        return a && (a["broadcast_id"] || a["status"] !== "pending")
          ? a
          : etapa(String(e["id"]), String(e["kind"]), String(e["send_at"]), e);
      }),
    };
    return route.fulfill({ json: { campaign_id: CAMPANHA, draft_revision: rev } });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_schedule/, async (route) => {
    const c = corpo(route);
    s.agendados.push(c);
    if (s.agendar) return s.agendar(route, c);
    await new Promise((r) => setTimeout(r, 500));
    s.rel = { ...s.rel, status: "scheduled", draft_revision: s.rel.draft_revision + 1 };
    return route.fulfill({ json: { status: "scheduled", draft_revision: s.rel.draft_revision } });
  });
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_control/, async (route) => {
    const c = corpo(route);
    s.controles.push(c);
    if (s.controlar) return s.controlar(route, c);
    await new Promise((r) => setTimeout(r, 500));
    const novo = { pause: "paused", resume: "running", cancel: "canceled" }[String(c["p_action"])]!;
    s.rel = { ...s.rel, status: novo, draft_revision: s.rel.draft_revision + 1 };
    return route.fulfill({ json: { status: novo, draft_revision: s.rel.draft_revision } });
  });
  let n = 0;
  await page.route(/\/functions\/v1\/mw-flow-asset\//, (route) => {
    const acao = new URL(route.request().url()).pathname.split("/").pop()!;
    s.assets.push(acao);
    if (acao === "reserve") n += 1;
    const id = `00000000-0000-4000-8000-0000000000e${n}`;
    const asset = { id, kind: "image", mime: "image/png", original_name: "arquivo" };
    return acao === "reserve"
      ? route.fulfill({
          json: {
            status: "new",
            asset: { ...asset, uploaded: false },
            upload: {
              path: `${WOLF_GESTAO}/${id}`,
              token: "token-de-teste",
              content_type: "image/png",
            },
          },
        })
      : route.fulfill({ json: { asset: { ...asset, uploaded: true } } });
  });
  await page.route(/\/storage\/v1\/object\/upload\/sign\/mw-flow-assets\//, async (route) => {
    s.assets.push(`upload ${route.request().method()}`);
    if (s.atrasoUpload) await new Promise((r) => setTimeout(r, s.atrasoUpload));
    return route.fulfill({ json: { Key: "mw-flow-assets/arquivo" } });
  });
  return s;
}

const cartao = (page: Page, n: number) =>
  page.getByRole("group", { name: `Mensagem ${n}`, exact: true });
const linhaDoTempo = (page: Page) => page.getByRole("list", { name: "Linha do tempo" });

test("lista: status, próxima mensagem, vazio e 390 px", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(page, relatorio("draft", []));

  await test.step("vazio", async () => {
    await page.goto("/groups/campaigns");
    await expect(
      page.getByText("Nenhuma campanha. Monte a sequência de mensagens do seu lançamento."),
    ).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Nova campanha" })).toHaveCount(1);
    await claroEEscuro(page, foto, "lista-1-vazio");
  });

  await test.step("os 6 status e a próxima mensagem", async () => {
    const status: [string, string][] = [
      ["draft", "Rascunho"],
      ["scheduled", "Agendada"],
      ["running", "Rodando"],
      ["paused", "Pausada"],
      ["done", "Concluída"],
      ["canceled", "Cancelada"],
    ];
    s.lista = status.map(([st], i) => ({
      id: `00000000-0000-4000-8000-00000000030${i}`,
      workspace_id: WOLF_GESTAO,
      wa_account_id: CONTA,
      name: `Lançamento ${i + 1}`,
      group_ids: GRUPOS.slice(0, (i % 3) + 1),
      status: st,
      draft_revision: 1,
      created_at: new Date(Date.parse("2026-10-20T12:00:00.000Z") - i * 60_000).toISOString(),
      updated_at: "2026-10-20T12:00:00.000Z",
    }));
    const base = await diaEmSaoPaulo(page);
    const primeira = emSaoPaulo(base, 10);
    s.etapasLista = [
      {
        campaign_id: "00000000-0000-4000-8000-000000000301",
        send_at: emSaoPaulo(await diaEmSaoPaulo(page, 2), 10),
      },
      { campaign_id: "00000000-0000-4000-8000-000000000301", send_at: primeira },
    ];
    await page.goto("/groups/campaigns");
    const lista = page.getByRole("list", { name: "Campanhas" });
    await expect(lista.getByRole("listitem")).toHaveCount(6, { timeout: 30_000 });
    for (const [i, [, rotulo]] of status.entries()) {
      await expect(lista.getByRole("listitem").nth(i)).toContainText(rotulo);
    }
    // A menor das pendentes, no fuso do workspace, em mono.
    const proxima = lista.getByRole("listitem").nth(1).locator("time");
    await expect(proxima).toHaveAttribute("datetime", primeira);
    await expect(proxima).toHaveClass(/font-mono/);
    await expect(lista.getByRole("listitem").nth(2)).toContainText("3 grupos");
    await expect(lista.getByRole("listitem").nth(0)).toContainText("+55 11 91234-5678");
    await claroEEscuro(page, foto, "lista-2-status");
    await em390(page, foto, "lista-3-390");
  });
  expect(bloqueados).toEqual([]);
});

test("nova campanha e editor: texto, imagem, áudio, enquete, duplicar, apagar e o save", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(page, relatorio("draft", []));

  await test.step("nova campanha: nome, número, grupos e abre o editor", async () => {
    await page.goto("/groups/campaigns");
    await page.getByRole("button", { name: "Nova campanha" }).click({ timeout: 30_000 });
    await page.getByLabel("Nome da campanha").fill("Lançamento de outubro");
    for (const g of grupos) await page.getByRole("checkbox", { name: g.subject }).check();
    await claroEEscuro(page, foto, "nova-1-formulario");
    await page.getByRole("button", { name: "Criar campanha" }).click();
    await expect(page).toHaveURL(new RegExp(`/groups/campaigns/${CAMPANHA}$`), { timeout: 30_000 });
    expect(s.salvos[0]).toEqual({
      p_campaign_id: null,
      p_draft_revision: null,
      p_payload: {
        workspace_id: WOLF_GESTAO,
        name: "Lançamento de outubro",
        wa_account_id: CONTA,
        group_ids: GRUPOS,
        // B19c: a chave vai sempre, também na criação.
        rotation_id: null,
        steps: [],
      },
    });
    await expect(
      page.getByText("Escolha pelo menos um grupo e uma mensagem.").first(),
    ).toBeVisible();
    await claroEEscuro(page, foto, "editor-1-vazio");
  });

  s.atrasoSave = 400;

  await test.step("texto com Marcar todos", async () => {
    await page.getByRole("button", { name: "Adicionar mensagem" }).click();
    const c = cartao(page, 1);
    await c.getByRole("textbox", { name: "Texto" }).fill("Bem-vindos à turma! Começamos amanhã.");
    await c.getByRole("radio", { name: "Sim" }).check();
    await c.getByRole("button", { name: "Fechar" }).click();
  });

  await test.step("imagem com legenda", async () => {
    await page.getByRole("button", { name: "Adicionar mensagem" }).click();
    const c = cartao(page, 2);
    await c.getByRole("radio", { name: "Imagem" }).check();
    await c
      .locator('input[type="file"]')
      .setInputFiles({ name: "aula.png", mimeType: "image/png", buffer: PNG });
    await expect(c.getByRole("button", { name: "Remover aula.png" })).toBeVisible();
    await c.getByRole("textbox", { name: "Legenda" }).fill("Material da aula 1");
    await c.getByRole("button", { name: "Fechar" }).click();
  });

  await test.step("áudio", async () => {
    await page.getByRole("button", { name: "Adicionar mensagem" }).click();
    const c = cartao(page, 3);
    await c.getByRole("radio", { name: "Áudio" }).check();
    await c
      .locator('input[type="file"]')
      .setInputFiles({ name: "recado.m4a", mimeType: "audio/x-m4a", buffer: Buffer.from("m4a") });
    await expect(c.getByRole("button", { name: "Remover recado.m4a" })).toBeVisible();
    await c.getByRole("button", { name: "Fechar" }).click();
  });

  await test.step("enquete com mais de uma resposta", async () => {
    await page.getByRole("button", { name: "Adicionar mensagem" }).click();
    const c = cartao(page, 4);
    await c.getByRole("radio", { name: "Enquete" }).check();
    await c.getByLabel("Pergunta").fill("Qual horário é melhor para a aula ao vivo?");
    await c.getByRole("textbox", { name: "Opção 1", exact: true }).fill("19h");
    await c.getByRole("textbox", { name: "Opção 2", exact: true }).fill("20h");
    await c.getByRole("button", { name: "Adicionar opção" }).click();
    await c.getByRole("textbox", { name: "Opção 3", exact: true }).fill("21h");
    await c.getByRole("checkbox", { name: "Permitir mais de uma resposta" }).check();
    await claroEEscuro(page, foto, "editor-2-enquete-aberta");
    await c.getByRole("button", { name: "Fechar" }).click();
  });

  await test.step("duplicar e apagar (com confirmação)", async () => {
    await cartao(page, 1).getByRole("button", { name: "Duplicar a mensagem 1" }).click();
    await expect(linhaDoTempo(page).locator(":scope > li")).toHaveCount(5);
    await cartao(page, 2).getByRole("button", { name: "Fechar" }).click();
    await cartao(page, 2).getByRole("button", { name: "Apagar a mensagem 2" }).click();
    const dialogo = page.getByRole("alertdialog", { name: "Apagar a mensagem 2?" });
    await expect(dialogo).toBeVisible();
    await dialogo.getByRole("button", { name: "Apagar mensagem" }).click();
    await expect(linhaDoTempo(page).locator(":scope > li")).toHaveCount(4);
  });

  await test.step("o save: lista inteira, revisão mais recente, um por vez", async () => {
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible({
      timeout: 30_000,
    });
    const ultimo = s.salvos.at(-1)!;
    const p = ultimo["p_payload"] as Record<string, unknown>;
    const steps = p["steps"] as Record<string, unknown>[];
    expect(steps.map((e) => e["kind"])).toEqual(["text", "image", "audio", "poll"]);
    expect(steps[0]).toMatchObject({
      body: "Bem-vindos à turma! Começamos amanhã.",
      mention_all: true,
    });
    expect(steps[1]).toMatchObject({
      body: "Material da aula 1",
      media_asset_id: "00000000-0000-4000-8000-0000000000e1",
    });
    expect(steps[2]).toMatchObject({ media_asset_id: "00000000-0000-4000-8000-0000000000e2" });
    expect(steps[3]).toMatchObject({
      poll_question: "Qual horário é melhor para a aula ao vivo?",
      poll_options: ["19h", "20h", "21h"],
      poll_multi: true,
      body: null,
    });
    expect(p).not.toHaveProperty("workspace_id");
    // Cada save leva a revisão que o anterior devolveu, e nunca dois ao mesmo tempo.
    const revs = s.salvos.slice(1).map((c) => c["p_draft_revision"]);
    expect(revs).toEqual(revs.map((_, i) => i + 1));
    expect(s.maxAtivos).toBe(1);
    expect(s.assets.filter((a) => a === "reserve")).toHaveLength(2);
    await claroEEscuro(page, foto, "editor-3-quatro-mensagens");
    await em390(page, foto, "editor-4-390");
  });
  expect(bloqueados).toEqual([]);
});

test("agendar: horário passado em vermelho bloqueia; revisão e Confirmar", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const passada = "00000000-0000-4000-8000-0000000000f1";
  const futura = "00000000-0000-4000-8000-0000000000f2";
  // Ontem às 10:00 (passada), amanhã às 10:00 (futura) e, na edição, depois de amanhã às 10:00.
  const base = await diaEmSaoPaulo(page);
  const depois = await diaEmSaoPaulo(page, 1);
  const s = await campanhaSimulada(
    page,
    relatorio("draft", [
      etapa(passada, "text", emSaoPaulo(await diaEmSaoPaulo(page, -2), 10)),
      etapa(futura, "text", emSaoPaulo(base, 10)),
    ]),
  );
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  const c1 = cartao(page, 1);
  await expect(c1.getByText("Horário já passou", { exact: true })).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("button", { name: "Agendar" })).toBeDisabled();
  // O motivo aparece junto do Agendar indisponível.
  await expect(page.getByText("Horário já passou", { exact: true })).toHaveCount(2);
  await claroEEscuro(page, foto, "agendar-1-horario-passou");

  await c1.getByRole("button", { name: "Editar" }).click();
  await c1.getByLabel(/Dia e horário/).fill(`${depois}T10:00`);
  await expect(page.getByText("Horário já passou", { exact: true })).toHaveCount(0);
  await expect(page.getByRole("status").filter({ hasText: /^Salvo às/ })).toBeVisible({
    timeout: 30_000,
  });
  await page.getByRole("button", { name: "Agendar" }).click();
  const revisao = page.getByRole("dialog", { name: "Revisão" });
  await expect(revisao).toContainText("Mensagens2");
  await expect(revisao).toContainText("Grupos3");
  await expect(revisao).toContainText("3 grupos em cerca de 2 a 6 min");
  await expect(revisao).toContainText(`${dataBr(depois)}, 10:00`);
  await claroEEscuro(page, foto, "agendar-2-revisao");
  await revisao.getByRole("button", { name: "Confirmar" }).evaluate((b) => {
    (b as HTMLButtonElement).click();
    (b as HTMLButtonElement).click();
  });
  await expect(revisao).toHaveCount(0, { timeout: 30_000 });
  await expect(page.getByText("Agendada", { exact: true })).toBeVisible({ timeout: 30_000 });
  expect(s.agendados).toEqual([{ p_campaign_id: CAMPANHA }]);
  await claroEEscuro(page, foto, "agendar-3-agendada");
  expect(bloqueados).toEqual([]);
});

// O texto exato da nota (TETO_DIA_NOTA em rotulos.ts), escrito aqui para a prova não repetir a fonte.
const TETO_DIA_NOTA = "Acima de 200 envios por dia, o restante sai no dia seguinte.";
const idsDeGrupos = (n: number) =>
  Array.from(
    { length: n },
    (_, i) => `00000000-0000-4000-8000-0000000a${String(i).padStart(4, "0")}`,
  );

// Abre a revisão da campanha simulada com estas mensagens e estes grupos.
async function abrirRevisao(
  page: Page,
  s: Awaited<ReturnType<typeof campanhaSimulada>>,
  etapas: Etapa[],
  grupos: number,
) {
  s.rel = relatorio("draft", etapas, 1, { group_ids: idsDeGrupos(grupos) });
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  const agendar = page.getByRole("button", { name: "Agendar" });
  await expect(agendar).toBeEnabled({ timeout: 30_000 });
  await agendar.click();
  const revisao = page.getByRole("dialog", { name: "Revisão" });
  await expect(revisao).toContainText(`Grupos${grupos}`);
  return revisao;
}

// Ritmo da revisão pelo intervalo do banco: 1 grupo e 60 a 180 s até o próximo (claim_wa_group_send,
// mw_b9_group_campaigns_poll.sql:913); acima de 200 envios no dia, o resto fica para o dia seguinte (:773).
test("revisão: ritmo com 1, 12, 40, 200 e 201 grupos", async ({ page }, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const futura = etapa(
    "00000000-0000-4000-8000-0000000000f3",
    "text",
    emSaoPaulo(await diaEmSaoPaulo(page), 10),
  );
  const s = await campanhaSimulada(page, relatorio("draft", [futura]));
  for (const [n, texto] of [
    [1, "1 grupo na hora"],
    [12, "12 grupos em cerca de 11 a 33 min"],
    [40, "40 grupos em cerca de 39 min a 1 h 57"],
    [200, "200 grupos em cerca de 3 h 19 a 9 h 57"],
    [201, "201 grupos em cerca de 3 h 20 a 10 h"],
  ] as const) {
    await test.step(`${n} ${n === 1 ? "grupo" : "grupos"}`, async () => {
      const revisao = await abrirRevisao(page, s, [futura], n);
      // A faixa na definição do termo "Ritmo por mensagem" (#320: o dd logo depois do dt, não a última célula) e o
      // teto do dia como nota logo abaixo da tabela, só acima de 200 grupos.
      const ritmo = revisao
        .getByRole("term")
        .filter({ hasText: /^Ritmo por mensagem$/ })
        .locator("xpath=following-sibling::*[1]");
      await expect(ritmo).toHaveRole("definition");
      await expect(ritmo).toHaveText(texto);
      const nota = revisao.getByText(TETO_DIA_NOTA, { exact: true });
      if (n > 200) await expect(nota).toBeVisible();
      else await expect(nota).toHaveCount(0);
      if (n === 12) await claroEEscuro(page, foto, "revisao-ritmo-12-grupos");
      if (n === 201) await em390(page, foto, "revisao-ritmo-201-grupos-390");
    });
  }
  expect(s.agendados).toEqual([]);
  expect(bloqueados).toEqual([]);
});

// Teto do dia pelos envios de cada mensagem (wa_group_step_parts, mw_b9_group_campaigns_poll.sql:163-174): áudio
// com texto gasta 2 por grupo; imagem com legenda e texto gastam 1. A soma vale por dia no fuso do workspace.
test("revisão: teto do dia pela soma de grupos × envios das mensagens do dia", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(page, relatorio("draft", []));
  // Amanhã em São Paulo às 10:00 e 11:00 (mesmo dia) e depois de amanhã às 10:00 (outro dia).
  const base = await diaEmSaoPaulo(page);
  const base10h = emSaoPaulo(base, 10);
  const base11h = emSaoPaulo(base, 11);
  const outroDia10h = emSaoPaulo(await diaEmSaoPaulo(page, 1), 10);
  const legenda = {
    body: "Material da aula de hoje.",
    media_asset_id: "00000000-0000-4000-8000-0000000000e1",
  };
  for (const [nome, etapas, grupos, comNota] of [
    [
      "150 grupos com áudio e texto",
      [etapa("00000000-0000-4000-8000-0000000000f4", "audio", base10h, legenda)],
      150,
      true,
    ],
    [
      "150 grupos com imagem e legenda",
      [etapa("00000000-0000-4000-8000-0000000000f4", "image", base10h, legenda)],
      150,
      false,
    ],
    [
      "150 grupos com só texto",
      [etapa("00000000-0000-4000-8000-0000000000f4", "text", base10h)],
      150,
      false,
    ],
    [
      "2 textos para 120 grupos no mesmo dia",
      [
        etapa("00000000-0000-4000-8000-0000000000f4", "text", base10h),
        etapa("00000000-0000-4000-8000-0000000000f5", "text", base11h),
      ],
      120,
      true,
    ],
    [
      "2 textos para 120 grupos em dias diferentes",
      [
        etapa("00000000-0000-4000-8000-0000000000f4", "text", base10h),
        etapa("00000000-0000-4000-8000-0000000000f5", "text", outroDia10h),
      ],
      120,
      false,
    ],
  ] as const) {
    await test.step(nome, async () => {
      const revisao = await abrirRevisao(page, s, [...etapas], grupos);
      const nota = revisao.getByText(TETO_DIA_NOTA, { exact: true });
      if (comNota) await expect(nota).toBeVisible();
      else await expect(nota).toHaveCount(0);
      if (nome === "150 grupos com áudio e texto")
        await claroEEscuro(page, foto, "revisao-teto-audio");
    });
  }
  expect(s.agendados).toEqual([]);
  expect(bloqueados).toEqual([]);
});

test("rodando: enviada travada, futura editável; pausar, retomar e cancelar", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(
    page,
    relatorio("running", [
      etapa("00000000-0000-4000-8000-0000000000f1", "text", hora(-60 * 60_000), {
        status: "sent",
        broadcast_id: "00000000-0000-4000-8000-0000000000b1",
        broadcast: {
          status: "done",
          pause_reason: null,
          failed_reason: null,
          started_at: hora(-60 * 60_000),
          finished_at: hora(-59 * 60_000),
        },
        groups: grupos.map((g) => ({
          group_id: g.id,
          subject: g.subject,
          status: "sent",
          parts: [{ part: "text", status: "sent", error_code: null, sent_at: hora(-59 * 60_000) }],
        })),
      }),
      etapa("00000000-0000-4000-8000-0000000000f2", "text", hora(3 * 60 * 60_000)),
    ]),
  );
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  await expect(page.getByText("Rodando", { exact: true })).toBeVisible({ timeout: 30_000 });
  const enviada = cartao(page, 1);
  await expect(enviada.getByText("Enviada", { exact: true })).toBeVisible();
  await expect(enviada.getByRole("button", { name: "Editar" })).toHaveCount(0);
  await expect(enviada.getByRole("button", { name: /Apagar/ })).toHaveCount(0);
  await expect(cartao(page, 2).getByRole("button", { name: "Editar" })).toBeVisible();
  await expect(page.getByLabel("Número", { exact: true })).toHaveCount(0);
  await claroEEscuro(page, foto, "controle-1-rodando");

  const duplo = (nome: string) =>
    page.getByRole("button", { name: nome, exact: true }).evaluate((b) => {
      (b as HTMLButtonElement).click();
      (b as HTMLButtonElement).click();
    });
  await duplo("Pausar");
  await expect(page.getByText("Pausada", { exact: true })).toBeVisible({ timeout: 30_000 });
  expect(s.controles).toEqual([{ p_campaign_id: CAMPANHA, p_action: "pause" }]);
  await claroEEscuro(page, foto, "controle-2-pausada");
  await duplo("Retomar");
  await expect(page.getByText("Rodando", { exact: true })).toBeVisible({ timeout: 30_000 });
  expect(s.controles.at(-1)).toEqual({ p_campaign_id: CAMPANHA, p_action: "resume" });
  expect(s.controles).toHaveLength(2);

  await page.getByRole("button", { name: "Cancelar campanha", exact: true }).click();
  const dialogo = page.getByRole("alertdialog", { name: "Cancelar a campanha?" });
  await expect(dialogo).toBeVisible();
  await claroEEscuro(page, foto, "controle-3-cancelar");
  await dialogo.getByRole("button", { name: "Cancelar campanha" }).evaluate((b) => {
    (b as HTMLButtonElement).click();
    (b as HTMLButtonElement).click();
  });
  await expect(page.getByText("Cancelada", { exact: true })).toBeVisible({ timeout: 30_000 });
  expect(s.controles).toHaveLength(3);
  expect(s.controles.at(-1)).toEqual({ p_campaign_id: CAMPANHA, p_action: "cancel" });
  await expect(
    page.getByRole("button", { name: /Pausar|Retomar|Agendar|Adicionar mensagem/ }),
  ).toHaveCount(0);
  expect(bloqueados).toEqual([]);
});

test("resultado: grupos com cada error_code, motivo do disparo, votos e releitura de 15 s", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.clock.install();
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const CODIGOS: [string, string][] = [
    ["not_member", "O número não está mais no grupo."],
    ["not_admin", "Só administradores podem enviar neste grupo."],
    // B42b (Manywolf docs/recados-front.md:1077-1081): a trava de teste, e o out_of_filter antigo com o mesmo texto.
    ["out_of_filter", "Pulado: envio em modo teste"],
    ["skipped_test_gate", "Pulado: envio em modo teste"],
    ["media_invalid", "Mídia inválida."],
    ["account_disconnected", "Número desconectado."],
    ["provider_error", "O WhatsApp recusou o envio."],
    ["not_confirmed", "Não confirmado. Pode ter saído; não será reenviado."],
    ["canceled", "Cancelado."],
  ];
  const disparo = (status: string, extra: Etapa = {}) => ({
    status,
    pause_reason: null,
    failed_reason: null,
    started_at: hora(-60 * 60_000),
    finished_at: null,
    ...extra,
  });
  const enquete = (id: string, votos: [string, number][], votantes: number, minutos: number) =>
    etapa(id, "poll", hora(-minutos * 60_000), {
      poll_question: "Qual horário é melhor?",
      poll_options: votos.map(([o]) => o),
      status: "sent",
      broadcast_id: `${id.slice(0, -2)}b${id.slice(-1)}`,
      broadcast: disparo("done"),
      votos: votos.map(([opcao, total]) => ({ opcao, total })),
      votantes,
      leitura: "ativa",
    });
  const s = await campanhaSimulada(
    page,
    relatorio("running", [
      etapa("00000000-0000-4000-8000-0000000000f1", "text", hora(-90 * 60_000), {
        status: "partial",
        broadcast_id: "00000000-0000-4000-8000-0000000000b1",
        broadcast: disparo("paused", { pause_reason: "account_disconnected" }),
        groups: CODIGOS.map(([codigo], i) => ({
          group_id: `00000000-0000-4000-8000-00000000040${i}`,
          subject: `Turma ${i + 1}`,
          status:
            codigo === "canceled" ? "canceled" : codigo === "not_confirmed" ? "unknown" : "failed",
          parts: [{ part: "text", status: "failed", error_code: codigo, sent_at: null }],
        })),
      }),
      enquete(
        "00000000-0000-4000-8000-0000000000f2",
        [
          ["19h", 2],
          ["20h", 1],
        ],
        3,
        80,
      ),
      enquete(
        "00000000-0000-4000-8000-0000000000f3",
        [
          ["19h", 1],
          ["20h", 0],
        ],
        1,
        70,
      ),
      enquete(
        "00000000-0000-4000-8000-0000000000f4",
        [
          ["19h", 0],
          ["20h", 0],
        ],
        0,
        60,
      ),
    ]),
  );
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  const c1 = cartao(page, 1);
  await expect(c1.getByText("Parcial", { exact: true })).toBeVisible({ timeout: 30_000 });
  await expect(c1).toContainText("Número desconectado. Reconecte em Canais.");
  for (const [, texto] of CODIGOS) await expect(c1).toContainText(texto);
  await expect(c1).toContainText("Falhou");
  await expect(c1).toContainText("Não confirmado");
  const c2 = cartao(page, 2);
  await expect(c2).toContainText("19h: 2 votos");
  await expect(c2).toContainText("20h: 1 voto");
  await expect(c2).toContainText("3 pessoas votaram");
  await expect(cartao(page, 3)).toContainText("1 pessoa votou");
  await expect(cartao(page, 4)).toContainText("Ninguém votou ainda.");
  await claroEEscuro(page, foto, "resultado-1-grupos-e-votos");
  await em390(page, foto, "resultado-2-390");

  const antes = s.relatorios;
  await page.clock.fastForward(15_500);
  await expect.poll(() => s.relatorios).toBeGreaterThan(antes);
  expect(bloqueados).toEqual([]);
});

test("erros: PT409 com Recarregar, 22023 junto do cartão e 42501", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(
    page,
    relatorio("draft", [
      etapa("00000000-0000-4000-8000-0000000000f1", "text", hora(3 * 60 * 60_000)),
    ]),
  );
  await page.goto(`/groups/campaigns/${CAMPANHA}`);

  await test.step("PT409: texto do banco e Recarregar relê a campanha inteira", async () => {
    s.salvar = (route) =>
      route.fulfill(erroPg(409, "PT409", "A campanha foi alterada por outra pessoa. Recarregue."));
    await page
      .getByLabel("Nome da campanha")
      .fill("Lançamento de outubro (nova)", { timeout: 30_000 });
    await expect(page.getByRole("alert")).toHaveText(
      "A campanha foi alterada por outra pessoa. Recarregue.",
      { timeout: 30_000 },
    );
    await expect(
      page.getByRole("status").filter({ hasText: "Não salvo · Tentar de novo" }),
    ).toBeVisible();
    await claroEEscuro(page, foto, "erro-1-conflito");
    s.salvar = null;
    s.rel = { ...s.rel, name: "Lançamento da outra aba", draft_revision: 7 };
    await page.getByRole("button", { name: "Recarregar" }).click();
    await expect(page.getByLabel("Nome da campanha")).toHaveValue("Lançamento da outra aba");
    await expect(page.getByRole("alert")).toHaveCount(0);
  });

  await test.step("22023 de mensagem: junto do cartão aberto", async () => {
    s.salvar = (route) => route.fulfill(erroPg(400, "22023", "Horário já passou."));
    const c = cartao(page, 1);
    await c.getByRole("button", { name: "Editar" }).click();
    await c.getByRole("textbox", { name: "Texto" }).fill("Aula nova às 20h.");
    await expect(c.getByRole("alert")).toHaveText("Horário já passou.", { timeout: 30_000 });
    await claroEEscuro(page, foto, "erro-2-22023-cartao");
  });

  await test.step("42501", async () => {
    s.salvar = (route) =>
      route.fulfill(erroPg(403, "42501", "Só admin e editor podem gerenciar disparos."));
    await cartao(page, 1).getByRole("textbox", { name: "Texto" }).fill("Aula nova às 21h.");
    await expect(page.getByText("Você não tem permissão para isso.")).toBeVisible({
      timeout: 30_000,
    });
    await claroEEscuro(page, foto, "erro-3-42501");
  });
  expect(bloqueados).toEqual([]);
});

// B9b: o limite é 80 mensagens (antes 30). Campanha com 79, a 80ª entra e salva; a 81ª não entra.
const LIMITE = "A campanha pode ter até 80 mensagens.";
test("limite: 80 mensagens salvam; a 81ª fica indisponível com o aviso", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const setentaENove = Array.from({ length: 79 }, (_, i) =>
    etapa(
      `00000000-0000-4000-8000-0000000003${String(i).padStart(2, "0")}`,
      "text",
      hora((i + 3) * 60 * 60_000),
    ),
  );
  const s = await campanhaSimulada(page, relatorio("draft", setentaENove));
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  const adicionarBotao = page.getByRole("button", { name: "Adicionar mensagem" });

  await test.step("79: Adicionar disponível, sem o aviso", async () => {
    await expect(page.getByRole("heading", { name: /Mensagens\s+79\/80/ })).toBeVisible({
      timeout: 30_000,
    });
    await expect(adicionarBotao).not.toHaveAttribute("aria-disabled");
    await expect(page.getByText(LIMITE)).toHaveCount(0);
  });

  await test.step("a 80ª entra e a campanha com 80 salva", async () => {
    await adicionarBotao.click();
    const c = cartao(page, 80);
    await c.getByRole("textbox", { name: "Texto" }).fill("Última chamada: as vagas fecham hoje.");
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible({ timeout: 30_000 });
    const steps = (s.salvos.at(-1)!["p_payload"] as Record<string, unknown>)["steps"] as Etapa[];
    expect(steps).toHaveLength(80);
    expect(steps.at(-1)).toMatchObject({ body: "Última chamada: as vagas fecham hoje." });
    await expect(page.getByRole("heading", { name: /Mensagens\s+80\/80/ })).toBeVisible();
  });

  await test.step("a 81ª: aviso e Adicionar indisponível (clique e Enter não criam)", async () => {
    await cartao(page, 80).getByRole("button", { name: "Fechar" }).click();
    await expect(adicionarBotao).toHaveAttribute("aria-disabled", "true");
    await expect(adicionarBotao).toHaveAccessibleDescription(LIMITE);
    await expect(page.getByText(LIMITE)).toBeVisible();
    // Duplicar some no limite (duplicar seria a 81ª).
    await expect(linhaDoTempo(page).getByRole("button", { name: "Duplicar" })).toHaveCount(0);
    const salvos = s.salvos.length;
    await adicionarBotao.click({ force: true });
    await adicionarBotao.focus();
    await page.keyboard.press("Enter");
    await expect(cartao(page, 81)).toHaveCount(0);
    await expect(linhaDoTempo(page).getByRole("group", { name: /^Mensagem \d+$/ })).toHaveCount(80);
    await page.waitForTimeout(2_000);
    expect(s.salvos).toHaveLength(salvos);
    // Só a janela no fim da lista (a página inteira com 80 cartões não diz nada); o tema troca e a captura espera
    // a transição acabar.
    await adicionarBotao.scrollIntoViewIfNeeded();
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
      await page.screenshot({ path: foto(`limite-80-${tema}`), mask: [rodape(page)] });
    }
    await page.evaluate(() => document.documentElement.classList.remove("dark"));
  });
  expect(bloqueados).toEqual([]);
});

test("viewer: lista e editor só leitura", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(
    page,
    relatorio("scheduled", [
      etapa("00000000-0000-4000-8000-0000000000f1", "text", hora(3 * 60 * 60_000)),
    ]),
  );
  s.lista = [
    {
      id: CAMPANHA,
      workspace_id: WOLF_GESTAO,
      wa_account_id: CONTA,
      name: "Lançamento de outubro",
      group_ids: GRUPOS,
      status: "scheduled",
      draft_revision: 1,
      created_at: "2026-10-20T12:00:00.000Z",
      updated_at: "2026-10-20T12:00:00.000Z",
    },
  ];
  await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
    const linhas = (await (await route.fetch()).json()) as Record<string, unknown>[];
    await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
  });
  await page.goto("/groups/campaigns");
  await expect(page.getByRole("list", { name: "Campanhas" })).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole("button", { name: "Nova campanha" })).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Apagar campanha" })).toHaveCount(0);
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  await expect(cartao(page, 1)).toBeVisible({ timeout: 30_000 });
  await expect(
    page.getByRole("button", {
      name: /Adicionar mensagem|Agendar|Pausar|Retomar|Cancelar|Editar|Duplicar|Apagar/,
    }),
  ).toHaveCount(0);
  await expect(page.getByLabel("Nome da campanha")).toHaveCount(0);
  await claroEEscuro(page, foto, "viewer-1-so-leitura");
  expect(s.salvos).toEqual([]);
  expect(bloqueados).toEqual([]);
});

test("Realtime relê o report; troca de workspace sem dado do anterior; /groups/broadcasts leva às campanhas", async ({
  page,
}) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const rt = realtimeFalso(page);
  const s = await campanhaSimulada(
    page,
    relatorio("scheduled", [
      etapa("00000000-0000-4000-8000-0000000000f1", "text", hora(3 * 60 * 60_000)),
    ]),
  );

  await test.step("assinaturas: 3 tabelas, INSERT e UPDATE, filtro do workspace", async () => {
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(cartao(page, 1)).toBeVisible({ timeout: 30_000 });
    await expect.poll(() => rt.estado.topic).not.toBeNull();
    const filtros = rt.joins.find((j) => j.some((f) => f.table === "wa_group_campaigns"))!;
    expect(filtros.map((f) => `${f.table}:${f.event}`).sort()).toEqual([
      "wa_group_broadcasts:INSERT",
      "wa_group_broadcasts:UPDATE",
      "wa_group_campaign_steps:INSERT",
      "wa_group_campaign_steps:UPDATE",
      "wa_group_campaigns:INSERT",
      "wa_group_campaigns:UPDATE",
    ]);
    expect(new Set(filtros.map((f) => f.filter))).toEqual(
      new Set([`workspace_id=eq.${WOLF_GESTAO}`]),
    );
  });

  await test.step("UPDATE com draft_revision novo relê o report", async () => {
    const antes = s.relatorios;
    s.rel = { ...s.rel, name: "Lançamento mudado em outra aba", draft_revision: 2 };
    rt.empurrar("wa_group_campaigns", "UPDATE", {
      id: CAMPANHA,
      workspace_id: WOLF_GESTAO,
      draft_revision: 2,
      status: "scheduled",
    });
    await expect.poll(() => s.relatorios).toBeGreaterThan(antes);
    await expect(page.getByLabel("Nome da campanha")).toHaveValue("Lançamento mudado em outra aba");
  });

  await test.step("trocar de workspace: a campanha do anterior não aparece", async () => {
    await page
      .locator("aside")
      .getByRole("button", { name: /Wolf Gestão/ })
      .click();
    await page.locator('[role="option"]:not([aria-current="true"])').first().click();
    await expect(page.getByText("Não encontrado.")).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("Lançamento mudado em outra aba")).toHaveCount(0);
    await expect(page.getByLabel("Nome da campanha")).toHaveCount(0);
  });

  await test.step("/groups/broadcasts leva a /groups/campaigns", async () => {
    for (const antigo of [
      "/groups/broadcasts",
      "/groups/broadcasts/new",
      `/groups/broadcasts/${CAMPANHA}`,
    ]) {
      await page.goto(antigo);
      await expect(page).toHaveURL(/\/groups\/campaigns$/, { timeout: 30_000 });
    }
    await expect(
      page.locator("aside").getByRole("link", { name: "Campanhas" }).first(),
    ).toBeVisible();
    await expect(
      page.locator("aside").getByRole("link", { name: "Disparos", exact: true }),
    ).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});

// Revisão do Codex da F9/F10: um caso por BLOCKER.
test("revisão 1: o que foi editado no cartão durante o envio da mídia continua lá", async ({
  page,
}) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(page, relatorio("draft", []));
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  await page.getByRole("button", { name: "Adicionar mensagem" }).click({ timeout: 30_000 });
  const c = cartao(page, 1);
  await c.getByRole("radio", { name: "Imagem" }).check();
  // O envio para o Storage leva 3 s; a legenda e o "Marcar todos" mudam enquanto ele corre.
  s.atrasoUpload = 3_000;
  await c
    .locator('input[type="file"]')
    .setInputFiles({ name: "aula.png", mimeType: "image/png", buffer: PNG });
  await expect(c.getByRole("progressbar")).toBeVisible();
  await c.getByRole("textbox", { name: "Legenda" }).fill("Legenda digitada durante o envio");
  await c.getByRole("radio", { name: "Sim" }).check();
  await expect(c.getByRole("button", { name: "Remover aula.png" })).toBeVisible({
    timeout: 30_000,
  });
  await expect(c.getByRole("textbox", { name: "Legenda" })).toHaveValue(
    "Legenda digitada durante o envio",
  );
  await expect(c.getByRole("radio", { name: "Sim" })).toBeChecked();
  await expect(page.getByRole("status").filter({ hasText: /^Salvo às/ })).toBeVisible({
    timeout: 30_000,
  });
  const steps = (s.salvos.at(-1)!["p_payload"] as Record<string, unknown>)["steps"] as Record<
    string,
    unknown
  >[];
  expect(steps[0]).toMatchObject({
    kind: "image",
    body: "Legenda digitada durante o envio",
    mention_all: true,
    media_asset_id: "00000000-0000-4000-8000-0000000000e1",
  });
  expect(bloqueados).toEqual([]);
});

test("revisão 2: dois pedidos de save esperando o mesmo save em voo não saem juntos", async ({
  page,
}) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(
    page,
    relatorio("draft", [
      etapa("00000000-0000-4000-8000-0000000000f1", "text", hora(3 * 60 * 60_000)),
    ]),
  );
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  const nome = page.getByLabel("Nome da campanha");
  await expect(nome).toBeVisible({ timeout: 30_000 });
  s.atrasoSave = 2_500;
  // 1º save em voo por 2,5 s; a mudança seguinte arma o timer de 1,5 s, que dispara e espera esse save.
  await nome.fill("Lançamento de outubro A");
  await expect.poll(() => s.salvos.length, { timeout: 10_000 }).toBe(1);
  await nome.fill("Lançamento de outubro B");
  await page.waitForTimeout(1_800);
  // Agendar também pede o save pendente: são dois pedidos esperando o mesmo save.
  await page.getByRole("button", { name: "Agendar" }).click();
  await expect(page.getByRole("dialog", { name: "Revisão" })).toBeVisible({ timeout: 30_000 });
  await page.waitForTimeout(3_000);
  expect(s.maxAtivos).toBe(1);
  const revs = s.salvos.map((c) => c["p_draft_revision"]);
  expect(new Set(revs).size).toBe(revs.length);
  expect((s.salvos.at(-1)!["p_payload"] as Record<string, unknown>)["name"]).toBe(
    "Lançamento de outubro B",
  );
  expect(bloqueados).toEqual([]);
});

// Apagar campanha (arquivar, contrato de 27/10): simulado por page.route e o Realtime falso.
const STATUS_LISTA: [string, string][] = [
  ["draft", "Rascunho"],
  ["scheduled", "Agendada"],
  ["running", "Rodando"],
  ["paused", "Pausada"],
  ["done", "Concluída"],
  ["canceled", "Cancelada"],
];
const listaComStatus = () =>
  STATUS_LISTA.map(([st], i) => ({
    id: `00000000-0000-4000-8000-00000000030${i}`,
    workspace_id: WOLF_GESTAO,
    wa_account_id: CONTA,
    name: `Lançamento ${STATUS_LISTA[i]![1]}`,
    group_ids: GRUPOS,
    status: st,
    draft_revision: 1,
    created_at: new Date(Date.parse("2026-10-20T12:00:00.000Z") - i * 60_000).toISOString(),
    updated_at: "2026-10-20T12:00:00.000Z",
    archived_at: null,
  }));
const linhaDe = (page: Page, rotulo: string) =>
  page
    .getByRole("list", { name: "Campanhas" })
    .locator(":scope > li")
    .filter({ hasText: `Lançamento ${rotulo}` });

test("apagar na lista: rascunho, concluída e cancelada somem; os outros ficam indisponíveis com a dica", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(page, relatorio("draft", []));
  s.lista = listaComStatus();
  await page.goto("/groups/campaigns");
  await expect(page.getByRole("list", { name: "Campanhas" }).locator(":scope > li")).toHaveCount(
    6,
    {
      timeout: 30_000,
    },
  );
  // A leitura pede archived_at e só as não arquivadas.
  const q = s.leiturasLista.at(-1)!;
  expect(q.get("select")).toContain("archived_at");
  expect(q.get("archived_at")).toBe("is.null");

  await test.step("agendada, rodando e pausada: indisponível com a dica", async () => {
    for (const rotulo of ["Agendada", "Rodando", "Pausada"]) {
      const botao = linhaDe(page, rotulo).getByRole("button", { name: "Apagar campanha" });
      await expect(botao).toHaveAttribute("aria-disabled", "true");
      await expect(botao).toHaveAccessibleDescription("Cancele a campanha antes de apagar.");
      // Indisponível (aria-disabled): o clique chega ao botão e não abre nada.
      await botao.click({ force: true });
      await expect(page.getByRole("alertdialog")).toHaveCount(0);
    }
    // No toque ou no clique (sem passar o mouse), a dica abre também.
    await page.mouse.move(0, 0);
    await linhaDe(page, "Pausada")
      .getByRole("button", { name: "Apagar campanha" })
      .click({ force: true });
    await expect(page.locator('[role="tooltip"][data-state$="open"]')).toHaveText(
      "Cancele a campanha antes de apagar.",
    );
    await page.keyboard.press("Escape");
    // Cada botão tem o nome da campanha no nome acessível.
    await expect(
      linhaDe(page, "Rodando").getByRole("button", { name: "Apagar campanha Lançamento Rodando" }),
    ).toHaveCount(1);
    await linhaDe(page, "Rodando").getByRole("button", { name: "Apagar campanha" }).hover();
    await expect(page.locator('[role="tooltip"][data-state$="open"]')).toHaveText(
      "Cancele a campanha antes de apagar.",
    );
    await claroEEscuro(page, foto, "apagar-1-indisponivel-dica");
    expect(s.arquivados).toEqual([]);
  });

  await test.step("rascunho: confirmação e clique duplo gera uma chamada", async () => {
    await page.mouse.move(0, 0);
    await linhaDe(page, "Rascunho").getByRole("button", { name: "Apagar campanha" }).click();
    const dialogo = page.getByRole("alertdialog", { name: "Apagar a campanha?" });
    await expect(dialogo).toContainText(
      "A campanha sai da lista. O histórico de envios continua no relatório e no Painel.",
    );
    await claroEEscuro(page, foto, "apagar-2-confirmacao");
    await dialogo.getByRole("button", { name: "Apagar campanha" }).evaluate((b) => {
      (b as HTMLButtonElement).click();
      (b as HTMLButtonElement).click();
    });
    await expect(dialogo).toHaveCount(0, { timeout: 30_000 });
    await expect(linhaDe(page, "Rascunho")).toHaveCount(0);
    expect(s.arquivados).toEqual([{ p_campaign_id: "00000000-0000-4000-8000-000000000300" }]);
  });

  await test.step("concluída e cancelada", async () => {
    for (const rotulo of ["Concluída", "Cancelada"]) {
      await linhaDe(page, rotulo).getByRole("button", { name: "Apagar campanha" }).click();
      await page
        .getByRole("alertdialog", { name: "Apagar a campanha?" })
        .getByRole("button", { name: "Apagar campanha" })
        .click();
      await expect(linhaDe(page, rotulo)).toHaveCount(0, { timeout: 30_000 });
    }
    expect(s.arquivados).toHaveLength(3);
    await expect(page.getByRole("list", { name: "Campanhas" }).locator(":scope > li")).toHaveCount(
      3,
    );
    await claroEEscuro(page, foto, "apagar-3-lista-depois");
    await em390(page, foto, "apagar-4-390");
  });
  expect(bloqueados).toEqual([]);
});

test("apagar no editor: volta para a lista sem o aviso de mudança não salva; agendada indisponível", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(
    page,
    relatorio("draft", [
      etapa("00000000-0000-4000-8000-0000000000f1", "text", hora(3 * 60 * 60_000)),
    ]),
  );
  const perguntas: string[] = [];
  page.on("dialog", (d) => {
    perguntas.push(d.message());
    void d.dismiss();
  });
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  // Mudança ainda não salva: o save fica 10 s no ar.
  s.atrasoSave = 10_000;
  await page.getByLabel("Nome da campanha").fill("Nome que não vai ser salvo", { timeout: 30_000 });
  await page.getByRole("button", { name: "Apagar campanha" }).click();
  const dialogo = page.getByRole("alertdialog", { name: "Apagar a campanha?" });
  await claroEEscuro(page, foto, "apagar-5-editor-confirmacao");
  await dialogo.getByRole("button", { name: "Apagar campanha" }).click();
  await expect(page).toHaveURL(/\/groups\/campaigns$/, { timeout: 30_000 });
  expect(perguntas).toEqual([]);
  expect(s.arquivados).toEqual([{ p_campaign_id: CAMPANHA }]);

  s.atrasoSave = 0;
  s.rel = relatorio("scheduled", [
    etapa("00000000-0000-4000-8000-0000000000f1", "text", hora(3 * 60 * 60_000)),
  ]);
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  const botao = page.getByRole("button", { name: "Apagar campanha" });
  await expect(botao).toHaveAttribute("aria-disabled", "true", { timeout: 30_000 });
  await expect(botao).toHaveAccessibleDescription("Cancele a campanha antes de apagar.");
  // Indisponível (aria-disabled): o clique chega ao botão e não abre nada.
  await botao.click({ force: true });
  await expect(page.getByRole("alertdialog")).toHaveCount(0);
  expect(s.arquivados).toHaveLength(1);
  expect(bloqueados).toEqual([]);
});

test("apagar no editor com save em voo: nenhum save sai depois do arquivamento", async ({
  page,
}) => {
  test.setTimeout(180_000);
  await page.clock.install();
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(
    page,
    relatorio("draft", [
      etapa("00000000-0000-4000-8000-0000000000f1", "text", hora(3 * 60 * 60_000)),
    ]),
  );
  // No arquivamento: quantos saves já tinham saído e se um ainda estava no ar.
  let salvosAoArquivar = -1;
  let saveNoAr = false;
  s.arquivar = (route) => {
    salvosAoArquivar = s.salvos.length;
    saveNoAr = s.ativos > 0;
    return route.fulfill({ json: { status: "draft", draft_revision: 9 } });
  };
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  const nome = page.getByLabel("Nome da campanha");
  await expect(nome).toBeVisible({ timeout: 30_000 });
  // 1º save no ar por 1 s; a edição seguinte acontece durante a espera e o apagar vem antes da resposta.
  s.atrasoSave = 1_000;
  await nome.fill("Lançamento de outubro A");
  await page.clock.runFor(1_600);
  await expect.poll(() => s.salvos.length, { timeout: 10_000 }).toBe(1);
  await nome.fill("Lançamento de outubro B");
  await page.getByRole("button", { name: "Apagar campanha" }).click();
  await page
    .getByRole("alertdialog", { name: "Apagar a campanha?" })
    .getByRole("button", { name: "Apagar campanha" })
    .click();
  await expect(page).toHaveURL(/\/groups\/campaigns$/, { timeout: 30_000 });
  expect(saveNoAr).toBe(true);
  // A resposta do save chega depois do arquivamento; o relógio anda além do salvar automático.
  await expect.poll(() => s.ativos, { timeout: 10_000 }).toBe(0);
  await page.waitForTimeout(500);
  await page.clock.runFor(5_000);
  await page.waitForTimeout(500);
  expect(s.salvos).toHaveLength(salvosAoArquivar);
  expect(bloqueados).toEqual([]);
});

test("apagar: 22023, 42501 e P0002 com o texto certo", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(page, relatorio("draft", []));
  s.lista = listaComStatus();
  for (const [status, code, message, esperado] of [
    [400, "22023", "Cancele a campanha antes de apagar.", "Cancele a campanha antes de apagar."],
    [
      403,
      "42501",
      "Só admin e editor podem gerenciar disparos.",
      "Você não tem permissão para isso.",
    ],
    [404, "P0002", "Campanha não encontrada.", "Não encontrado."],
  ] as const) {
    await test.step(`erro ${code}`, async () => {
      s.arquivar = (route) => route.fulfill(erroPg(status, code, message));
      await page.goto("/groups/campaigns");
      await linhaDe(page, "Rascunho")
        .getByRole("button", { name: "Apagar campanha" })
        .click({ timeout: 30_000 });
      const dialogo = page.getByRole("alertdialog", { name: "Apagar a campanha?" });
      await dialogo.getByRole("button", { name: "Apagar campanha" }).click();
      await expect(dialogo.getByRole("alert")).toHaveText(esperado);
      await claroEEscuro(page, foto, `apagar-6-erro-${code}`);
    });
  }
  expect(bloqueados).toEqual([]);
});

test("apagar: UPDATE do Realtime com archived_at tira a campanha da lista", async ({ page }) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const rt = realtimeFalso(page);
  const s = await campanhaSimulada(page, relatorio("draft", []));
  s.lista = listaComStatus();
  await page.goto("/groups/campaigns");
  await expect(linhaDe(page, "Concluída")).toHaveCount(1, { timeout: 30_000 });
  await expect.poll(() => rt.estado.topic).not.toBeNull();
  const arquivada = s.lista.find((c) => c["status"] === "done")!;
  s.lista = s.lista.filter((c) => c !== arquivada);
  rt.empurrar("wa_group_campaigns", "UPDATE", {
    ...arquivada,
    archived_at: new Date().toISOString(),
  });
  await expect(linhaDe(page, "Concluída")).toHaveCount(0, { timeout: 30_000 });
  expect(bloqueados).toEqual([]);
});

test("UTM: agendar com a UTM não salva grava a UTM antes; se a UTM falhar, não agenda", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const futura = etapa(
    "00000000-0000-4000-8000-0000000000f7",
    "text",
    emSaoPaulo(await diaEmSaoPaulo(page, 1), 10),
  );
  const s = await campanhaSimulada(page, relatorio("draft", [futura]));
  const cartao = page.getByRole("region", { name: "UTM", exact: true });

  await test.step("editar a UTM marca a seção como não salva", async () => {
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(cartao.getByLabel("utm_source")).toHaveAttribute(
      "placeholder",
      "Padrão: whatsapp",
      { timeout: 30_000 },
    );
    await expect(cartao.getByText("UTM não salva")).toHaveCount(0);
    await cartao.getByLabel("utm_campaign").fill("lancamento-teste");
    await expect(cartao.getByText("UTM não salva")).toBeVisible();
    await cartao.scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "utm-agendar-1-nao-salva");
  });

  const revisao = page.getByRole("dialog", { name: "Revisão" });
  await test.step("a UTM falha: o erro aparece na revisão e nada é agendado", async () => {
    s.utm = (route) =>
      route.fulfill({
        status: 400,
        json: {
          code: "22023",
          message: "Configuração de UTM inválida.",
          details: null,
          hint: null,
        },
      });
    await page.getByRole("button", { name: "Agendar" }).click();
    await revisao.getByRole("button", { name: "Confirmar" }).click();
    await expect(revisao.getByText("Configuração de UTM inválida.")).toBeVisible({
      timeout: 30_000,
    });
    expect(s.utms).toHaveLength(1);
    expect(s.agendados).toHaveLength(0);
    await expect(cartao.getByText("UTM não salva")).toBeVisible();
  });

  await test.step("de novo: grava a UTM e só depois agenda", async () => {
    s.utm = null;
    let utmsAoAgendar = -1;
    s.agendar = async (route) => {
      utmsAoAgendar = s.utms.length;
      s.rel = { ...s.rel, status: "scheduled", draft_revision: s.rel.draft_revision + 1 };
      return route.fulfill({ json: { status: "scheduled", draft_revision: s.rel.draft_revision } });
    };
    await revisao.getByRole("button", { name: "Confirmar" }).click();
    await expect(revisao).toHaveCount(0, { timeout: 30_000 });
    await expect(page.getByText("Agendada", { exact: true })).toBeVisible({ timeout: 30_000 });
    expect(s.utms.at(-1)).toEqual({
      p_kind: "wa_campaign",
      p_id: CAMPANHA,
      p_utm: { campaign: "lancamento-teste" },
    });
    expect(utmsAoAgendar).toBe(2);
    expect(s.agendados).toEqual([{ p_campaign_id: CAMPANHA }]);
    await expect(cartao.getByText("UTM não salva")).toHaveCount(0);
  });

  await test.step("390 px: a seção cabe sem rolar na horizontal", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.waitForTimeout(300);
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);
    await cartao.scrollIntoViewIfNeeded();
    await claroEEscuro(page, foto, "utm-agendar-2-390");
    await page.setViewportSize({ width: 1440, height: 900 });
  });
  expect(bloqueados).toEqual([]);
});

// B19c (Manywolf docs/recados-front.md:137-147): no rascunho, "Incluir os grupos novos do grupo automático" com
// "Nenhum" de padrão e só os do número da campanha; o save manda sempre rotation_id (uuid ou null); trocar o número
// limpa a escolha; reabrir mostra o salvo; o 22023 do banco aparece como veio.
test("B19c: grupo automático no rascunho, rotation_id sempre no save e trocar o número limpa; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(
    page,
    relatorio("draft", [
      etapa("00000000-0000-4000-8000-000000000401", "text", hora(3 * 3_600_000)),
    ]),
  );
  s.contas = [conta, { ...conta, id: CONTA_2, phone: "5521987654321", profile_name: "Wolf Black" }];
  const seletor = page.getByLabel("Incluir os grupos novos do grupo automático");
  const payload = () => s.salvos.at(-1)!["p_payload"] as Record<string, unknown>;
  const salvo = () =>
    expect(page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ })).toBeVisible({
      timeout: 30_000,
    });

  await test.step("Nenhum de padrão; só os grupos automáticos do número", async () => {
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(seletor).toHaveValue("", { timeout: 30_000 });
    await expect(seletor.getByRole("option")).toHaveText(["Nenhum", "MW teste Mentoria"]);
    await expect(
      page.getByText(
        "Os grupos novos entram nas próximas mensagens da campanha, até 50 grupos no total.",
      ),
    ).toBeVisible();
    await claroEEscuro(page, foto, "b19c-1-seletor");
  });

  await test.step("escolher manda o uuid; Nenhum manda null; a chave vai sempre", async () => {
    await seletor.selectOption({ label: "MW teste Mentoria" });
    await salvo();
    expect(payload()["rotation_id"]).toBe(ROT_A);
    await seletor.selectOption({ label: "Nenhum" });
    await expect.poll(() => payload()["rotation_id"], { timeout: 30_000 }).toBeNull();
    expect(
      s.salvos.every((c) => "rotation_id" in (c["p_payload"] as Record<string, unknown>)),
    ).toBe(true);
  });

  await test.step("reabrir mostra o salvo; trocar o número limpa", async () => {
    await seletor.selectOption({ label: "MW teste Mentoria" });
    await expect.poll(() => payload()["rotation_id"], { timeout: 30_000 }).toBe(ROT_A);
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(seletor).toHaveValue(ROT_A, { timeout: 30_000 });
    await page.getByLabel("Número", { exact: true }).selectOption(CONTA_2);
    await expect(seletor).toHaveValue("");
    await expect(seletor.getByRole("option")).toHaveText(["Nenhum", "MW teste Black"]);
    // Trocar o número limpa os grupos: o save sai quando um grupo do número novo é escolhido.
    await page.getByRole("checkbox", { name: grupos[0]!.subject }).check();
    await expect.poll(() => payload()["wa_account_id"], { timeout: 30_000 }).toBe(CONTA_2);
    expect(payload()["rotation_id"]).toBeNull();
    await em390(page, foto, "b19c-2-390");
  });

  await test.step("22023 do banco aparece como veio", async () => {
    s.salvar = (route) =>
      route.fulfill(
        erroPg(400, "22023", "O grupo automático precisa ser do mesmo número da campanha."),
      );
    await seletor.selectOption({ label: "MW teste Black" });
    await expect(
      page.getByText("O grupo automático precisa ser do mesmo número da campanha."),
    ).toBeVisible({ timeout: 30_000 });
  });
  expect(bloqueados).toEqual([]);
});

// Busca na escolha de grupos (03-FLUXO 8; B43: wa_groups_search, sem acento e sem maiúscula) simulada por gruposComBusca (64 grupos, 30 por página; os
// 2 mais antigos só aparecem na página 3 ou pela busca). Número com o nome do perfil igual ao telefone: uma vez só.
test("escolha de grupos: busca com maiúscula e acento no banco, marcados ficam, contador, limite de 50, vazio e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(300_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  const s = await campanhaSimulada(page, relatorio("draft", []));
  s.contas = [
    { ...conta, profile_name: "+55 11 91234-5678" },
    { ...conta, id: CONTA_2, phone: "5521987654321", profile_name: "Wolf Black" },
  ];
  const nomes = [
    ...Array.from({ length: 62 }, (_, i) => `Turma ${String(i + 1).padStart(2, "0")}`),
    "Lista Amanhã",
    "Promoção Verão",
  ];
  const muitos = nomes.map((subject, i) => ({
    id: `00000000-0000-4000-8000-0000000002${String(i).padStart(2, "0")}`,
    wa_account_id: CONTA,
    subject,
    size: null,
    synced_at: "2026-10-20T12:00:00.000Z",
    created_at: new Date(Date.parse("2026-10-20T12:00:00.000Z") - i * 60_000).toISOString(),
  }));
  const idDe = (nome: string) => muitos.find((g) => g.subject === nome)!.id;
  const pedidos = await gruposComBusca(page, () => muitos);
  const ultimo = () => pedidos.at(-1)!;
  const busca = page.getByRole("searchbox", { name: "Buscar grupo" });
  const contador = page.getByText(/^\d+\/50$/);
  const caixa = (nome: string) => page.getByRole("checkbox", { name: nome, exact: true });
  const caixas = page.getByRole("group", { name: /^Grupos/ }).getByRole("checkbox");
  const carregarMais = page.getByRole("button", { name: "Carregar mais" });

  await test.step("Número: o telefone uma vez só quando o perfil é o próprio telefone", async () => {
    await page.goto("/groups/campaigns");
    await page.getByRole("button", { name: "Nova campanha" }).click({ timeout: 30_000 });
    await page.getByLabel("Nome da campanha").fill("Lançamento de novembro");
    await expect(page.getByLabel("Número", { exact: true }).getByRole("option")).toHaveText([
      "+55 11 91234-5678",
      "+55 21 98765-4321 · Wolf Black",
    ]);
    await expect(caixa("Turma 01")).toBeVisible();
    await expect(caixas).toHaveCount(30);
  });

  await test.step("sem acento e sem maiúscula: promocao, PROMOÇÃO e ção acham Promoção Verão", async () => {
    for (const termo of ["promocao", "ção", "PROMOÇÃO"]) {
      await busca.fill(termo);
      // O texto vai como digitado; quem tira acento e maiúscula é o banco.
      await expect.poll(() => buscaDoPedido(ultimo())).toBe(termo);
      await expect(caixa("Promoção Verão")).toBeVisible();
    }
    expect(ultimo().searchParams.get("p_order")).toBe("recentes");
    expect(ultimo().searchParams.has("p_before_created_at")).toBe(false);
    await caixa("Promoção Verão").check();
    await expect(contador).toHaveText("1/50");
    await busca.fill("lista amanhã");
    await expect.poll(() => buscaDoPedido(ultimo())).toBe("lista amanhã");
    await caixa("Lista Amanhã").check();
    await expect(contador).toHaveText("2/50");
    await busca.fill("promoção");
    await expect(caixa("Promoção Verão")).toBeChecked();
    await claroEEscuro(page, foto, "busca-1-resultado");
  });

  await test.step("fora do resultado contam; Carregar mais segue a busca; trocar volta à página 1", async () => {
    await busca.fill("turma");
    await expect(caixa("Turma 01")).toBeVisible();
    await expect(caixa("Promoção Verão")).toHaveCount(0);
    await expect(contador).toHaveText("2/50");
    await carregarMais.click();
    await expect(caixa("Turma 60")).toBeVisible();
    expect(buscaDoPedido(ultimo())).toBe("turma");
    expect(ultimo().searchParams.get("p_before_created_at")).toBeTruthy();
    expect(ultimo().searchParams.get("p_before_id")).toBeTruthy();
    await busca.fill("turma 0");
    await expect(caixa("Turma 10")).toHaveCount(0);
    expect(buscaDoPedido(ultimo())).toBe("turma 0");
    expect(ultimo().searchParams.has("p_before_created_at")).toBe(false);
    // Sem busca: a página 1 de sempre, sem o cursor de antes; os marcados (da página 3) seguem no contador.
    await busca.fill("");
    await expect(caixas).toHaveCount(30);
    expect(buscaDoPedido(ultimo())).toBeNull();
    expect(ultimo().searchParams.has("p_before_created_at")).toBe(false);
    await expect(carregarMais).toBeVisible();
    await expect(contador).toHaveText("2/50");
  });

  await test.step("vazio da busca com Limpar busca", async () => {
    await busca.fill("zzz");
    await expect(page.getByText("Nenhum grupo com esse nome.", { exact: true })).toBeVisible();
    await claroEEscuro(page, foto, "busca-2-vazio");
    await em390(page, foto, "busca-3-vazio-390");
    await page.getByRole("button", { name: "Limpar busca" }).click();
    await expect(busca).toHaveValue("");
    await expect(busca).toBeFocused();
    await expect(caixa("Turma 01")).toBeVisible();
    await expect(contador).toHaveText("2/50");
  });

  await test.step("limite de 50 com marcados fora do resultado; Criar leva os 50", async () => {
    for (let i = 1; i <= 30; i++) await caixa(`Turma ${String(i).padStart(2, "0")}`).check();
    await carregarMais.click();
    for (let i = 31; i <= 48; i++) await caixa(`Turma ${i}`).check();
    await expect(contador).toHaveText("50/50");
    await expect(caixa("Turma 49")).toBeDisabled();
    await busca.fill("Promoção");
    await expect(caixa("Promoção Verão")).toBeChecked();
    await expect(caixa("Promoção Verão")).toBeEnabled();
    await busca.fill("turma 6");
    await expect(caixa("Turma 60")).toBeDisabled();
    await expect(contador).toHaveText("50/50");
    await claroEEscuro(page, foto, "busca-4-limite");
    await em390(page, foto, "busca-5-limite-390");
    await page.getByRole("button", { name: "Criar campanha" }).click();
    await expect(page).toHaveURL(new RegExp(`/groups/campaigns/${CAMPANHA}$`), { timeout: 30_000 });
    const ids = (s.salvos[0]!["p_payload"] as Record<string, unknown>)["group_ids"] as string[];
    expect(ids).toHaveLength(50);
    expect(ids).toEqual(expect.arrayContaining([idDe("Promoção Verão"), idDe("Lista Amanhã")]));
  });
  expect(bloqueados).toEqual([]);
});

// B38 (Manywolf docs/recados-front.md:894-896): a empresa arquivada pausa o disparo da etapa com o motivo 'archived'
// (a campanha fica 'paused', sem motivo próprio). O cartão mostra o motivo do MOTIVO_PAUSA.
test("B38: etapa com o disparo pausado por empresa arquivada mostra o motivo; 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  realtimeFalso(page);
  await campanhaSimulada(
    page,
    relatorio("paused", [
      etapa("00000000-0000-4000-8000-0000000000f1", "text", hora(-30 * 60_000), {
        status: "sending",
        broadcast_id: "00000000-0000-4000-8000-0000000000b1",
        broadcast: {
          status: "paused",
          pause_reason: "archived",
          failed_reason: null,
          started_at: hora(-30 * 60_000),
          finished_at: null,
        },
      }),
    ]),
  );
  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  const c1 = cartao(page, 1);
  await expect(
    c1.getByText("Pausado: a empresa foi arquivada. Retome depois de restaurar.", { exact: true }),
  ).toBeVisible({ timeout: 30_000 });
  await claroEEscuro(page, foto, "b38-etapa-arquivada");
  await em390(page, foto, "b38-etapa-arquivada-390");
  expect(bloqueados).toEqual([]);
});
