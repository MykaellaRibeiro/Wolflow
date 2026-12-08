import { expect, test, type Page } from "@playwright/test";

import {
  WOLF_GESTAO,
  capturaDeFalhaSemDado,
  claroEEscuro,
  corpo,
  em390,
  entrar,
  soLeitura,
} from "./v1-apoio";
import { gruposComBusca } from "./grupos-busca";

// #315 (R8b): enquete na campanha de grupo. 1 opção e 11 opções recusadas (a regra aparece e o Agendar fica
// indisponível; a 11ª não entra pela tela), escolha única e múltipla e a pergunta de até 255 caracteres, conferidos no
// payload do wa_group_campaign_save. Tudo simulado: a campanha (wa_group_campaign_report), o número, os grupos e o save.
capturaDeFalhaSemDado();

const CONTA = "00000000-0000-4000-8000-0000000000a1";
const CAMPANHA = "00000000-0000-4000-8000-0000000000c1";
const ETAPA = "00000000-0000-4000-8000-0000000000f1";
const REGRA =
  "A enquete precisa de uma pergunta de até 255 caracteres e de 2 a 10 opções diferentes.";
const daqui = (h: number) => new Date(Date.now() + h * 3_600_000).toISOString();

const grupos = ["Mentoria Turma Simulada", "Clientes VIP Simulados"].map((s, i) => ({
  id: `00000000-0000-4000-8000-00000000010${i}`,
  wa_account_id: CONTA,
  subject: s,
  size: 500 - i * 100,
  synced_at: "2026-10-20T12:00:00.000Z",
  created_at: "2026-10-20T12:00:00.000Z",
}));
const etapa = (extra: Record<string, unknown> = {}) => ({
  id: ETAPA,
  send_at: daqui(48),
  kind: "poll",
  body: null,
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

async function campanhaSimulada(page: Page) {
  const s = {
    etapa: etapa() as Record<string, unknown>,
    revisao: 1,
    salvos: [] as Record<string, unknown>[],
  };
  // B19c: o rascunho tem o seletor de grupo automático, que lê a wa_rotation_list (lista vazia aqui).
  await page.route(/\/rest\/v1\/rpc\/wa_rotation_list/, (route) =>
    route.fulfill({ json: { items: [] } }),
  );
  await page.route(/\/rest\/v1\/wa_accounts\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: CONTA,
          workspace_id: WOLF_GESTAO,
          provider: "evolution",
          phone: "5511900000000",
          profile_name: "Número simulado",
          status: "connected",
          status_reason: null,
          connected_at: "2026-10-20T12:00:00.000Z",
          private_send_risk_accepted_at: null,
          private_send_risk_accepted_by: null,
          private_send_risk_terms_version: null,
          created_at: "2026-10-20T12:00:00.000Z",
          updated_at: "2026-10-20T12:00:00.000Z",
        },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/wa_groups\?/, (route) => route.fulfill({ json: grupos }));
  // B43: a escolha e a busca de grupos vêm da wa_groups_search (a mesma lista).
  await gruposComBusca(page, () => grupos);
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_report/, (route) =>
    route.fulfill({
      json: {
        id: CAMPANHA,
        workspace_id: WOLF_GESTAO,
        wa_account_id: CONTA,
        name: "Lançamento simulado",
        group_ids: grupos.map((g) => g.id),
        status: "draft",
        draft_revision: s.revisao,
        created_by: null,
        created_at: "2026-10-20T12:00:00.000Z",
        updated_at: "2026-10-20T12:00:00.000Z",
        steps: [s.etapa],
      },
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/wa_group_campaign_save/, (route) => {
    const c = corpo(route);
    s.salvos.push(c);
    s.revisao += 1;
    return route.fulfill({ json: { campaign_id: CAMPANHA, draft_revision: s.revisao } });
  });
  return s;
}

// Prova de que algo NÃO aconteceu, sem espera fixa: o page.clock adianta o tempo dos timers da página (intervalo da
// leitura ou atraso do salvar) e um pedido marcador sai depois; o que os timers tivessem disparado sai antes dele.
async function depoisDosTimers(page: Page) {
  await page.evaluate(() =>
    fetch(`${location.origin}/?barreira=${Date.now()}`, { cache: "no-store" }).then(
      () => null,
      () => null,
    ),
  );
}

const cartao = (page: Page) => page.getByRole("group", { name: "Mensagem 1", exact: true });

test("enquete: 1 e 11 opções recusadas, escolha única e múltipla, pergunta de 255 caracteres", async ({
  page,
}, testInfo) => {
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await campanhaSimulada(page);
  const enquete = () => {
    const ultimo = s.salvos.at(-1)?.["p_payload"] as
      { steps?: Record<string, unknown>[] } | undefined;
    return ultimo?.steps?.[0] ?? null;
  };
  const agendar = page.getByRole("button", { name: "Agendar", exact: true });
  const salvou = async (antes: number) =>
    expect.poll(() => s.salvos.length, { timeout: 20_000 }).toBeGreaterThan(antes);

  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  await cartao(page).getByRole("button", { name: "Editar" }).click({ timeout: 30_000 });
  const c = cartao(page);

  await test.step("antes de preencher: a regra uma vez, no cartão", async () => {
    await expect(c.getByText(REGRA)).toHaveCount(1);
  });

  await test.step("1 opção: a regra uma vez, junto do campo, e o Agendar indisponível com o motivo", async () => {
    await c.getByLabel("Pergunta", { exact: true }).fill("Qual horário é melhor para a aula?");
    await c.getByLabel("Opção 1", { exact: true }).fill("19h");
    // #338: a regra aparece uma vez no cartão aberto, junto do campo das opções, que a anuncia por aria-describedby.
    await expect(c.getByText(REGRA)).toHaveCount(1);
    await expect(c.getByRole("group", { name: /^Opções/ })).toHaveAccessibleDescription(REGRA);
    await expect(agendar).toBeDisabled();
    await expect(page.getByText(REGRA).first()).toBeVisible();
    await claroEEscuro(page, foto, "enquete-1-uma-opcao");
  });

  await test.step("escolha única: 2 opções, sem a regra, poll_multi false no save", async () => {
    const antes = s.salvos.length;
    await c.getByLabel("Opção 2", { exact: true }).fill("20h");
    await expect(c.getByText(REGRA)).toHaveCount(0);
    await expect(
      c.getByRole("checkbox", { name: "Permitir mais de uma resposta" }),
    ).not.toBeChecked();
    await salvou(antes);
    await expect
      .poll(() => enquete(), { timeout: 20_000 })
      .toMatchObject({
        id: ETAPA,
        kind: "poll",
        poll_question: "Qual horário é melhor para a aula?",
        poll_options: ["19h", "20h"],
        poll_multi: false,
      });
  });

  await test.step("escolha múltipla: poll_multi true no save", async () => {
    const antes = s.salvos.length;
    await c.getByRole("checkbox", { name: "Permitir mais de uma resposta" }).click();
    await salvou(antes);
    await expect.poll(() => enquete()?.["poll_multi"], { timeout: 20_000 }).toBe(true);
    await claroEEscuro(page, foto, "enquete-2-multipla");
  });

  await test.step("até 10 opções pela tela: a 11ª não entra", async () => {
    const adicionar = c.getByRole("button", { name: "Adicionar opção" });
    for (let i = 3; i <= 10; i++) {
      await adicionar.click();
      await c.getByLabel(`Opção ${i}`, { exact: true }).fill(`Horário ${i}`);
    }
    await expect(c.getByText("10/10")).toBeVisible();
    await expect(adicionar).toBeDisabled();
    await expect(c.getByLabel("Opção 11", { exact: true })).toHaveCount(0);
    await expect
      .poll(() => (enquete()?.["poll_options"] as string[] | undefined)?.length, {
        timeout: 20_000,
      })
      .toBe(10);
    await expect(c.getByText(REGRA)).toHaveCount(0);
  });

  await test.step("pergunta de 255 caracteres: o campo para no limite e o save leva 255", async () => {
    const antes = s.salvos.length;
    const pergunta = c.getByLabel("Pergunta", { exact: true });
    await pergunta.fill("P".repeat(255));
    await pergunta.press("End");
    await page.keyboard.type("xyz");
    await expect(pergunta).toHaveValue("P".repeat(255));
    await expect(c.getByText("255/255")).toBeVisible();
    await salvou(antes);
    await expect
      .poll(() => String(enquete()?.["poll_question"] ?? "").length, { timeout: 20_000 })
      .toBe(255);
  });

  await test.step("11 opções vindas do banco: a regra e o Agendar indisponível", async () => {
    s.etapa = etapa({
      poll_question: "Qual tema para a próxima aula?",
      poll_options: Array.from({ length: 11 }, (_, i) => `Tema ${i + 1}`),
      poll_multi: false,
    });
    s.revisao += 1;
    await page.goto(`/groups/campaigns/${CAMPANHA}`);
    await expect(page.getByText(REGRA).first()).toBeVisible({ timeout: 30_000 });
    await expect(agendar).toBeDisabled();
    await cartao(page).getByRole("button", { name: "Editar" }).click();
    await expect(cartao(page).getByText("11/10")).toBeVisible();
    await expect(cartao(page).getByText(REGRA)).toHaveCount(1);
    await expect(cartao(page).getByRole("button", { name: "Adicionar opção" })).toBeDisabled();
    await claroEEscuro(page, foto, "enquete-3-onze-opcoes");
  });

  await test.step("390 px", async () => {
    await em390(page, foto, "enquete-4-390");
  });
  expect(bloqueados).toEqual([]);
});

// Enquete inválida não salva: o banco recusa a enquete fora da regra em qualquer status, rascunho incluso
// (wa_group_campaign_save → wa_group_poll_problem, Manywolf mw_b9_group_campaigns_poll.sql:179-190; a versão de hoje em
// 20270145120000_mw_b19e_group_create_now.sql:778-781). O editor não manda o save (GroupCampaignEditor.tsx, invalido):
// a tela mostra "Não salvo" com a regra no cartão, e o que foi editado enquanto inválido entra no save ao corrigir.
test("enquete inválida não salva: Não salvo com o motivo e nada se perde ao corrigir", async ({
  page,
}, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await campanhaSimulada(page);
  s.etapa = etapa({ poll_question: "Qual horário?", poll_options: ["19h", "20h"] });
  const naoSalvo = page.getByRole("status").filter({ hasText: /^Não salvo$/ });
  const savesNaRede: string[] = [];
  page.on("request", (r) => {
    if (r.url().includes("/rpc/wa_group_campaign_save")) savesNaRede.push(r.url());
  });
  // Relógio controlável (o tempo corre normal até o teste adiantar).
  await page.clock.install();

  await page.goto(`/groups/campaigns/${CAMPANHA}`);
  await cartao(page).getByRole("button", { name: "Editar" }).click({ timeout: 30_000 });
  const c = cartao(page);

  await test.step("apagar a 2ª opção: Não salvo, a regra uma vez e nenhum save", async () => {
    await c.getByLabel("Opção 2", { exact: true }).fill("");
    await expect(naoSalvo).toBeVisible();
    await expect(c.getByText(REGRA)).toHaveCount(1);
    // 5 s adiantados (mais que o atraso de 1,5 s do salvar automático): nada sai fora da regra.
    await page.clock.runFor(5_000);
    await depoisDosTimers(page);
    expect(savesNaRede).toEqual([]);
    expect(s.salvos).toEqual([]);
    await expect(naoSalvo).toBeVisible();
    await claroEEscuro(page, foto, "enquete-5-nao-salvo");
  });

  await test.step("editar a pergunta ainda inválida: continua sem salvar", async () => {
    await c.getByLabel("Pergunta", { exact: true }).fill("Qual o melhor horário para a aula?");
    await page.clock.runFor(5_000);
    await depoisDosTimers(page);
    expect(savesNaRede).toEqual([]);
    expect(s.salvos).toEqual([]);
  });

  await test.step("corrigir: o save leva a pergunta nova e as 2 opções", async () => {
    await c.getByLabel("Opção 2", { exact: true }).fill("21h");
    await expect.poll(() => s.salvos.length, { timeout: 20_000 }).toBe(1);
    const payload = s.salvos[0]!["p_payload"] as { steps: Record<string, unknown>[] };
    expect(payload.steps[0]).toMatchObject({
      id: ETAPA,
      kind: "poll",
      poll_question: "Qual o melhor horário para a aula?",
      poll_options: ["19h", "21h"],
    });
    await expect(
      page.getByRole("status").filter({ hasText: /^Salvo às \d{2}:\d{2}$/ }),
    ).toBeVisible({ timeout: 20_000 });
    await expect(c.getByText(REGRA)).toHaveCount(0);
  });
  expect(bloqueados).toEqual([]);
});
