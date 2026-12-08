import { expect, test, type Page } from "@playwright/test";

import {
  WOLF_GESTAO,
  capturaDeFalhaSemDado,
  claroEEscuro,
  corpo,
  em390,
  entrar,
  realtimeFalso,
  soLeitura,
} from "./v1-apoio";

// #311 (R5): caixa de entrada com as 4 abas (colunas Novos, Responderam, Em atendimento e Resolvidos), busca, envio
// manual com "Enviando" e "Enviado", janela de 24 h fechada que bloqueia, pausar automação e mensagem nova pelo
// Realtime (servidor falso) na tela em até 3 s. Tudo simulado: conversas, contatos, mensagens, contadores e as RPCs
// send_manual_message, set_automation_paused e mark_conversation_read.
capturaDeFalhaSemDado(() => []);

const CONTA = "00000000-0000-4000-8000-0000000000a1";
const hora = (atras: number) => new Date(Date.now() - atras * 3_600_000).toISOString();
const ID = (n: number) => `00000000-0000-4000-8000-0000000001${String(n).padStart(2, "0")}`;
const CONTATO = (n: number) => `00000000-0000-4000-8000-0000000002${String(n).padStart(2, "0")}`;

const ABAS = [
  ["awaiting_lead", "Novos", "Ana Simulada", "ana.simulada"],
  ["lead_replied", "Responderam", "Bruna Teste", "bruna.teste"],
  ["in_service", "Em atendimento", "Carla Exemplo", "carla.exemplo"],
  ["resolved", "Resolvidos", "Diana Modelo", "diana.modelo"],
] as const;

const item = (i: number) => {
  const [tab, , nome, user] = ABAS[i]!;
  return {
    id: ID(i + 1),
    contact_id: CONTATO(i + 1),
    contact_name: nome,
    username: user,
    avatar_url: null,
    channel: "instagram",
    ig_account_id: CONTA,
    last_message_preview: "Quero saber mais sobre a mentoria",
    last_message_at: hora(1),
    last_direction: "inbound",
    unread_count: tab === "lead_replied" ? 1 : 0,
    assigned_to: null,
    automation_paused: false,
    window_open: i !== 2,
    status: tab === "resolved" ? "resolved" : "open",
    lead_engaged_at: tab === "awaiting_lead" ? null : hora(2),
    tab,
    tags: [],
    origin: null,
  };
};

type Msg = Record<string, unknown>;
const msg = (id: string, direction: string, body: string, status: string, atras: number): Msg => ({
  id,
  direction,
  body,
  attachments: [],
  status,
  error_message: null,
  sent_at: direction === "outbound" && status !== "sending" ? hora(atras) : null,
  created_at: hora(atras),
  sent_by: null,
  media_type: null,
  run_id: null,
  run: null,
});

async function caixaSimulada(page: Page) {
  const s = {
    listas: [] as Record<string, unknown>[],
    enviados: [] as Record<string, unknown>[],
    pausas: [] as Record<string, unknown>[],
    pausada: false,
    // Conversa 2 (Bruna): janela aberta; conversa 3 (Carla): última mensagem dela há 30 h.
    mensagens: {
      [ID(2)]: [msg("m1", "inbound", "Quero saber mais sobre a mentoria", "received", 1)],
      [ID(3)]: [msg("m9", "inbound", "Oi, ainda tem vaga?", "received", 30)],
    } as Record<string, Msg[]>,
  };
  await page.route(/\/rest\/v1\/ig_accounts\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: CONTA,
          username: "conta_simulada",
          name: "Conta simulada",
          profile_picture_url: null,
          account_type: "BUSINESS",
          status: "connected",
          webhook_subscribed: true,
          token_expires_at: "2027-03-01T12:00:00.000Z",
          connected_at: "2026-09-01T12:00:00.000Z",
        },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/inbox_counters/, (route) =>
    route.fulfill({
      json: {
        tabs: Object.fromEntries(
          ABAS.map(([t]) => [t, { total: 1, unread: t === "lead_replied" ? 1 : 0 }]),
        ),
        folders: [],
        post_folders: [],
      },
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/conversations_list/, (route) => {
    const c = corpo(route);
    s.listas.push(c);
    const busca = String(c["p_search"] ?? "").toLowerCase();
    const items = ABAS.map((_, i) => item(i))
      .filter((x) => !c["p_tab"] || x.tab === c["p_tab"])
      .filter((x) => !busca || `${x.contact_name} ${x.username}`.toLowerCase().includes(busca));
    return route.fulfill({ json: { items, next_cursor: null } });
  });
  await page.route(/\/rest\/v1\/conversations\?/, (route) => {
    const id = new URL(route.request().url()).searchParams.get("id")?.replace("eq.", "");
    const n = ABAS.findIndex((_, i) => ID(i + 1) === id);
    if (n < 0) return route.fulfill({ json: [] });
    const x = item(n);
    return route.fulfill({
      json: [
        {
          id: x.id,
          contact_id: x.contact_id,
          ig_account_id: CONTA,
          channel: "instagram",
          status: x.status,
          automation_paused: s.pausada,
          assigned_to: null,
          unread_count: 0,
          last_inbound_at: n === 2 ? hora(30) : hora(1),
          last_message_at: hora(1),
        },
      ],
    });
  });
  await page.route(/\/rest\/v1\/contacts\?/, (route) => {
    const id = new URL(route.request().url()).searchParams.get("id")?.replace("eq.", "");
    const n = ABAS.findIndex((_, i) => CONTATO(i + 1) === id);
    if (n < 0) return route.fulfill({ json: [] });
    return route.fulfill({
      json: [
        {
          id,
          name: ABAS[n]![2],
          first_name: ABAS[n]![2].split(" ")[0],
          username: ABAS[n]![3],
          avatar_url: null,
          unreachable_at: null,
        },
      ],
    });
  });
  await page.route(/\/rest\/v1\/messages\?/, (route) => {
    const conversa = new URL(route.request().url()).searchParams
      .get("conversation_id")
      ?.replace("eq.", "");
    // Mais nova primeiro, como a leitura pede (a tela inverte).
    const lista = [...(s.mensagens[conversa ?? ""] ?? [])].reverse();
    return route.fulfill({ json: lista });
  });
  for (const tabela of ["contact_tags", "contact_field_values", "tags", "custom_fields"]) {
    await page.route(new RegExp(`/rest/v1/${tabela}\\?`), (route) => route.fulfill({ json: [] }));
  }
  await page.route(/\/rest\/v1\/rpc\/mark_conversation_read/, (route) =>
    route.fulfill({ json: null }),
  );
  await page.route(/\/rest\/v1\/rpc\/send_manual_message/, async (route) => {
    const c = corpo(route);
    s.enviados.push(c);
    await new Promise((r) => setTimeout(r, 1_200));
    s.mensagens[String(c["p_conversation_id"])]!.push(
      msg("enviada-1", "outbound", String(c["p_body"]), "sending", 0),
    );
    return route.fulfill({
      json: { message_id: "enviada-1", status: "sending", existed: false },
    });
  });
  await page.route(/\/rest\/v1\/rpc\/set_automation_paused/, (route) => {
    const c = corpo(route);
    s.pausas.push(c);
    s.pausada = Boolean(c["p_paused"]);
    return route.fulfill({ json: true });
  });
  return s;
}

const coluna = (page: Page, nome: string) => page.getByRole("region", { name: nome, exact: true });

test("caixa: abas, busca, envio manual, janela fechada, pausar e mensagem nova em até 3 s", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  const empurrar = realtimeFalso(page);
  await entrar(page);
  const s = await caixaSimulada(page);

  await test.step("as 4 abas, cada uma com a sua conversa", async () => {
    await page.goto("/inbox");
    for (const [tab, nome, contato] of ABAS) {
      await expect(coluna(page, nome)).toContainText(contato, { timeout: 30_000 });
      expect(s.listas.some((c) => c["p_tab"] === tab && c["p_workspace_id"] === WOLF_GESTAO)).toBe(
        true,
      );
    }
    await claroEEscuro(page, foto, "caixa-1-abas");
  });

  await test.step("busca: o texto vai para a leitura e só a conversa achada fica", async () => {
    await page.getByLabel("Buscar conversa por nome ou @").fill("bruna");
    await expect
      .poll(() => s.listas.some((c) => c["p_search"] === "bruna"), { timeout: 15_000 })
      .toBe(true);
    await expect(coluna(page, "Responderam")).toContainText("Bruna Teste");
    for (const nome of ["Novos", "Em atendimento", "Resolvidos"]) {
      await expect(coluna(page, nome)).not.toContainText(/Ana Simulada|Carla Exemplo|Diana Modelo/);
    }
    await claroEEscuro(page, foto, "caixa-2-busca");
    await page.getByLabel("Buscar conversa por nome ou @").fill("");
  });

  const fio = (page: Page) =>
    page.getByRole("list").filter({ hasText: "Quero saber mais sobre a mentoria" }).last();

  await test.step('envio manual: "Enviando" e depois "Enviado"', async () => {
    await page.goto(`/inbox/${ID(2)}`);
    const campo = page.getByLabel("Sua resposta");
    await campo.fill("Oi, Bruna! Te mando o link agora.", { timeout: 30_000 });
    await page.getByRole("button", { name: "Enviar", exact: true }).click();
    await expect(page.getByRole("button", { name: "Enviando" })).toBeVisible();
    await expect(fio(page)).toContainText("Oi, Bruna! Te mando o link agora.", { timeout: 15_000 });
    await expect(fio(page).getByText("· Enviando")).toBeVisible();
    expect(s.enviados).toHaveLength(1);
    expect(s.enviados[0]).toMatchObject({
      p_conversation_id: ID(2),
      p_body: "Oi, Bruna! Te mando o link agora.",
    });
    expect(String(s.enviados[0]!["p_client_message_id"])).toMatch(/[0-9a-f-]{36}/);
    // O provedor confirma: UPDATE da mensagem pelo Realtime.
    empurrar("messages", "UPDATE", {
      id: "enviada-1",
      workspace_id: WOLF_GESTAO,
      conversation_id: ID(2),
      status: "sent",
      sent_at: new Date().toISOString(),
      error_message: null,
    });
    await expect(fio(page).getByText("· Enviado")).toBeVisible({ timeout: 10_000 });
    await expect(campo).toHaveValue("");
    await claroEEscuro(page, foto, "caixa-3-enviado");
  });

  await test.step("mensagem nova pelo Realtime na tela em até 3 s", async () => {
    s.mensagens[ID(2)]!.push(msg("nova-1", "inbound", "Chegou o link, obrigada!", "received", 0));
    const inicio = Date.now();
    empurrar("messages", "INSERT", {
      id: "nova-1",
      workspace_id: WOLF_GESTAO,
      conversation_id: ID(2),
      direction: "inbound",
      status: "received",
      created_at: new Date().toISOString(),
    });
    await expect(page.getByText("Chegou o link, obrigada!")).toBeVisible({ timeout: 3_000 });
    const ms = Date.now() - inicio;
    console.log(`mensagem nova na tela em ${ms} ms`);
    expect(ms).toBeLessThanOrEqual(3_000);
  });

  await test.step("pausar automação: a RPC e o aviso na conversa", async () => {
    await page.getByRole("button", { name: "Pausar automação" }).click();
    await expect(
      page.getByText(
        "Automação pausada nesta conversa. A equipe responde até alguém voltar à automação.",
      ),
    ).toBeVisible({ timeout: 15_000 });
    await expect(page.getByRole("button", { name: "Voltar à automação" })).toBeVisible();
    expect(s.pausas).toEqual([{ p_conversation_id: ID(2), p_paused: true }]);
    await claroEEscuro(page, foto, "caixa-4-pausada");
    s.pausada = false;
  });

  await test.step("janela de 24 h fechada: sem campo de resposta, com o aviso", async () => {
    await page.goto(`/inbox/${ID(3)}`);
    await expect(
      page.getByText("A janela de 24 h fechou. Aguarde o contato responder."),
    ).toBeVisible({ timeout: 30_000 });
    await expect(page.getByLabel("Sua resposta")).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Enviar", exact: true })).toHaveCount(0);
    await claroEEscuro(page, foto, "caixa-5-janela-fechada");
  });

  await test.step("390 px", async () => {
    await page.goto("/inbox");
    await expect(page.getByText("Ana Simulada").first()).toBeVisible({ timeout: 30_000 });
    await em390(page, foto, "caixa-6-390");
  });
  expect(s.enviados).toHaveLength(1);
  expect(bloqueados).toEqual([]);
});
