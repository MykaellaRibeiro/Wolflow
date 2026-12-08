import { expect, test, type Page, type Route } from "@playwright/test";

import {
  WOLF_GESTAO,
  capturaDeFalhaSemDado,
  claroEEscuro,
  corpo,
  em390,
  entrar,
  erroPg,
  soLeitura,
} from "./v1-apoio";

// #313 (R10): Configurações > E-mail. Domínio de envio (cadastrar, os registros DNS para copiar, verificar), remetente
// e endereço da empresa, frase do rodapé, e os erros 22023 e 42501. Tudo simulado: a leitura de email_domains e de
// email_sender_settings, a Edge mw-email-domain (create e verify) e as RPCs email_sender_settings_save e
// email_sender_footer_save.
capturaDeFalhaSemDado();

const DOMINIO = "news.lojasimulada.com.br";
const registro = (record: string, type: string, name: string, value: string, status: string) => ({
  record,
  type,
  name,
  value,
  status,
  ttl: "Auto",
  ...(type === "MX" ? { priority: 10 } : {}),
});
const registros = (status: string) => [
  registro(
    "DKIM",
    "TXT",
    `resend._domainkey.${DOMINIO}`,
    "p=MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQ",
    status,
  ),
  registro("SPF", "MX", `send.${DOMINIO}`, "feedback-smtp.sa-east-1.amazonses.com", status),
  registro("SPF", "TXT", `send.${DOMINIO}`, "v=spf1 include:amazonses.com ~all", status),
];
const dominio = (status: string) => ({
  id: "00000000-0000-4000-8000-0000000000e1",
  workspace_id: WOLF_GESTAO,
  name: DOMINIO,
  status,
  records: registros(status === "verified" ? "verified" : "not_started"),
  region: "sa-east-1",
  verify_requested_at: null,
  check_until: null,
  last_checked_at: null,
  verified_at: status === "verified" ? new Date().toISOString() : null,
  last_error: null,
  created_at: "2026-11-10T12:00:00.000Z",
  updated_at: "2026-11-10T12:00:00.000Z",
  dmarc_status: "present",
  dmarc_checked_at: null,
});

async function emailSimulado(page: Page) {
  const s = {
    dominio: null as Record<string, unknown> | null,
    remetente: null as Record<string, unknown> | null,
    acoes: [] as { acao: string; workspace: string | null; corpo: unknown }[],
    salvos: [] as Record<string, unknown>[],
    rodapes: [] as Record<string, unknown>[],
    criar: null as ((route: Route) => Promise<void>) | null,
    salvar: null as ((route: Route) => Promise<void>) | null,
  };
  await page.route(/\/rest\/v1\/email_domains\?/, (route) =>
    route.fulfill({ json: s.dominio ? [s.dominio] : [] }),
  );
  await page.route(/\/rest\/v1\/email_sender_settings\?/, (route) =>
    route.fulfill({ json: s.remetente ? [s.remetente] : [] }),
  );
  await page.route(/\/functions\/v1\/mw-email-domain\//, async (route) => {
    const req = route.request();
    if (req.method() === "OPTIONS") return route.fallback();
    const url = new URL(req.url());
    const acao = url.pathname.split("/").pop()!;
    s.acoes.push({
      acao,
      workspace: url.searchParams.get("workspace_id"),
      corpo: req.postData() ? req.postDataJSON() : null,
    });
    if (acao === "create") {
      if (s.criar) return s.criar(route);
      s.dominio = dominio("not_started");
    }
    if (acao === "verify") s.dominio = dominio("verified");
    return route.fulfill({ json: { ok: true } });
  });
  await page.route(/\/rest\/v1\/rpc\/email_sender_settings_save/, (route) => {
    const c = corpo(route);
    s.salvos.push(c);
    if (s.salvar) return s.salvar(route);
    s.remetente = {
      workspace_id: WOLF_GESTAO,
      from_name: c["p_from_name"],
      company_address: c["p_company_address"],
      footer_reason: null,
      updated_at: new Date().toISOString(),
    };
    return route.fulfill({ json: true });
  });
  await page.route(/\/rest\/v1\/rpc\/email_sender_footer_save/, (route) => {
    const c = corpo(route);
    s.rodapes.push(c);
    const frase = String(c["p_footer_reason"] ?? "").trim();
    if (s.remetente) s.remetente = { ...s.remetente, footer_reason: frase || null };
    return route.fulfill({ json: frase || null });
  });
  return s;
}

test("configurações de e-mail: domínio, registros, verificar, remetente, rodapé, 22023 e 42501", async ({
  page,
  context,
}, testInfo) => {
  test.setTimeout(240_000);
  await context.grantPermissions(["clipboard-read", "clipboard-write"]);
  await page.setViewportSize({ width: 1440, height: 900 });
  const foto = (n: string) => testInfo.outputPath(`${n}.png`);
  const bloqueados = await soLeitura(page);
  await entrar(page);
  const s = await emailSimulado(page);
  const secaoDominio = page.getByRole("region", { name: "Domínio de envio" });
  const secaoRemetente = page.getByRole("region", { name: "Remetente" });

  await test.step("domínio inválido: a frase da Edge e nada cadastrado", async () => {
    s.criar = (route) =>
      route.fulfill({
        status: 400,
        json: { error: "Domínio inválido. Use um nome como news.suaempresa.com.br." },
      });
    await page.goto("/settings/email");
    await secaoDominio.getByLabel("Domínio").fill("lojasimulada", { timeout: 30_000 });
    await secaoDominio.getByRole("button", { name: "Cadastrar" }).click();
    await expect(secaoDominio.getByRole("alert")).toHaveText(
      "Domínio inválido. Use um nome como news.suaempresa.com.br.",
    );
    s.criar = null;
  });

  await test.step("cadastrar: os registros DNS para publicar e o Copiar", async () => {
    await secaoDominio.getByLabel("Domínio").fill(DOMINIO);
    await secaoDominio.getByRole("button", { name: "Cadastrar" }).click();
    await expect(secaoDominio.getByText("Registros DNS para publicar")).toBeVisible({
      timeout: 30_000,
    });
    expect(s.acoes.at(-1)).toEqual({
      acao: "create",
      workspace: WOLF_GESTAO,
      corpo: { name: DOMINIO },
    });
    await expect(secaoDominio.getByText("Aguardando verificação").first()).toBeVisible();
    const copiar = secaoDominio.getByRole("button", {
      name: `Copiar o valor do registro TXT send.${DOMINIO}`,
    });
    await copiar.click();
    await expect(copiar).toContainText("Copiado");
    expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(
      "v=spf1 include:amazonses.com ~all",
    );
    await claroEEscuro(page, foto, "email-1-registros");
  });

  await test.step("verificar: a Edge e a situação Verificado", async () => {
    await secaoDominio.getByRole("button", { name: "Verificar" }).click();
    await expect(secaoDominio.getByText("Verificado").first()).toBeVisible({ timeout: 30_000 });
    expect(s.acoes.at(-1)).toMatchObject({ acao: "verify", workspace: WOLF_GESTAO });
    await claroEEscuro(page, foto, "email-2-verificado");
  });

  await test.step("remetente: 22023 com a frase do contrato", async () => {
    s.salvar = (route) =>
      route.fulfill(
        erroPg(
          400,
          "22023",
          "Preencha o nome do remetente (até 100 caracteres) e o endereço da empresa (de 5 a 300).",
        ),
      );
    await secaoRemetente.getByLabel("Nome do remetente").fill("Loja Simulada");
    await secaoRemetente.getByLabel("Endereço da empresa").fill("Rua");
    await secaoRemetente.getByRole("button", { name: "Salvar", exact: true }).click();
    await expect(secaoRemetente.getByRole("alert")).toHaveText(
      "Preencha o nome do remetente (até 100 caracteres) e o endereço da empresa (de 5 a 300).",
    );
    await claroEEscuro(page, foto, "email-3-22023");
  });

  await test.step("remetente: 42501 com a frase do contrato", async () => {
    s.salvar = (route) =>
      route.fulfill(
        erroPg(403, "42501", "Só o admin do workspace pode editar o remetente e o endereço."),
      );
    await secaoRemetente.getByRole("button", { name: "Salvar", exact: true }).click();
    await expect(
      page.getByText("Só o admin do workspace pode editar o remetente e o endereço.").first(),
    ).toBeVisible();
    s.salvar = null;
  });

  await test.step("remetente salvo: a RPC com o nome e o endereço", async () => {
    await page.goto("/settings/email");
    await secaoRemetente.getByLabel("Nome do remetente").fill("Loja Simulada", { timeout: 30_000 });
    await secaoRemetente
      .getByLabel("Endereço da empresa")
      .fill("Rua das Flores, 100, Centro, São Paulo, SP");
    await secaoRemetente.getByRole("button", { name: "Salvar", exact: true }).click();
    await expect(secaoRemetente.getByText("Remetente e endereço salvos.")).toBeVisible();
    expect(s.salvos.at(-1)).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_from_name: "Loja Simulada",
      p_company_address: "Rua das Flores, 100, Centro, São Paulo, SP",
    });
  });

  await test.step("rodapé: a frase salva", async () => {
    const frase = page.getByLabel("Frase do rodapé");
    await expect(frase).toBeEnabled({ timeout: 30_000 });
    await frase.fill("Você recebeu este e-mail porque se inscreveu na lista da Loja Simulada.");
    await page.getByRole("button", { name: "Salvar frase" }).click();
    await expect(page.getByText("Frase do rodapé salva.")).toBeVisible();
    expect(s.rodapes.at(-1)).toEqual({
      p_workspace_id: WOLF_GESTAO,
      p_footer_reason: "Você recebeu este e-mail porque se inscreveu na lista da Loja Simulada.",
    });
    await claroEEscuro(page, foto, "email-4-remetente-rodape");
  });

  await test.step("390 px", async () => {
    await em390(page, foto, "email-5-390");
  });
  expect(bloqueados).toEqual([]);
});
