import { expect, test, type Locator, type Page, type Route } from "@playwright/test";
import { conferirAbas, medirAbas } from "./contraste";
import { esperarWorkspace } from "./espera";

// Prova da F1 (Grupos VIP). Provas reais no Wolf Gestão com o usuário do ambiente: a lista (só leitura), o drawer (só
// leitura) e o Sincronizar, que é escrita real (a RPC request_wa_group_sync, uma vez) e só roda com PROVA_REAL=1; sem a
// variável, o mesmo caso roda com a RPC simulada (#331). Os 5 estados também saem simulados por page.route (carregando, vazio
// com número, erro, sem permissão e sucesso com 31 grupos), em claro, escuro e 390 px. Proteções do login.spec.ts.
const WOLF_GESTAO = "aee72acf-eaca-466b-b3b1-3d05c90800cf";
const CONTA = "00000000-0000-4000-8000-0000000000a1";
const GRUPO = "00000000-0000-4000-8000-0000000000b1";

async function preencher(campo: Locator, valor: string) {
  await campo.evaluate((el, v) => {
    const input = el as HTMLInputElement;
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(input, v);
    input.dispatchEvent(new Event("input", { bubbles: true }));
  }, valor);
}
const rodape = (page: Page) => page.locator("aside div.mt-auto.border-t");
// Provas reais (#329): o número (telefone e nome do perfil), os nomes dos grupos e o drawer (nome do grupo, participantes
// e eventos) saem cobertos nas capturas.
const pessoais = (page: Page) => [
  rodape(page),
  page.locator('section[aria-labelledby^="numero-"] h2'),
  page.locator('section[aria-labelledby^="numero-"] h2 ~ span.truncate'),
  page.locator('section[aria-labelledby^="numero-"] tbody td:first-child'),
  page.getByRole("dialog").getByRole("heading"),
  page.getByRole("dialog").getByRole("listitem"),
];

test.afterEach(async ({ page }, testInfo) => {
  if (testInfo.status === testInfo.expectedStatus) return;
  try {
    for (const id of ["#email", "#senha"]) {
      const campo = page.locator(id);
      if (await campo.count()) await preencher(campo, "");
    }
    const caminho = testInfo.outputPath("falha-sanitizada.png");
    // Falha também no caso real: número, grupos e drawer cobertos, além do rodapé (#329).
    await page.screenshot({ path: caminho, fullPage: true, mask: pessoais(page) });
    await testInfo.attach("falha-sanitizada", { path: caminho, contentType: "image/png" });
  } finally {
    await page.goto("about:blank").catch(() => {});
  }
});

// Só leitura passa; a RPC liberada (se houver) também. Todo o resto sai bloqueado e fica anotado.
async function soLeitura(page: Page, rpcLiberada?: string) {
  const bloqueados: string[] = [];
  await page.context().route(/supabase\.co\/(rest|functions|storage)\/v1\//, (route) => {
    const req = route.request();
    const { pathname } = new URL(req.url());
    const rpc = pathname.match(/\/rest\/v1\/rpc\/([^/]+)$/)?.[1];
    const leitura = ["GET", "HEAD", "OPTIONS"].includes(req.method());
    if (leitura || (rpc && rpc === rpcLiberada)) return route.fallback();
    bloqueados.push(`${req.method()} ${pathname}`);
    return route.abort("blockedbyclient");
  });
  return bloqueados;
}

async function entrar(page: Page, workspaceId: string) {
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
  await page.evaluate((ws) => localStorage.setItem("wolflow:workspace-ativo", ws), workspaceId);
}

// Primeiro número conectado do workspace e o papel do usuário nele, pelas funções do app.
async function numeroConectado(page: Page, workspaceId: string) {
  return page.evaluate(async (ws) => {
    const api = await import("/src/lib/api.ts");
    const contas = await api.listWaAccounts(ws);
    const conta = contas.find((c) => c.status === "connected" && c.provider === "evolution");
    return conta ? { id: conta.id, phone: conta.phone } : null;
  }, workspaceId);
}

const telaGrupos = (page: Page) =>
  page.getByRole("heading", { level: 1 }).filter({ hasText: "grupos" });

test("real: lista do Wolf Gestão", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  await page.goto("/groups");
  await esperarWorkspace(page);
  await expect(telaGrupos(page)).toBeVisible();
  // O dado real do momento, pelas funções do app (só leitura): os números do workspace e os grupos de cada um.
  const real = await page.evaluate(async (ws) => {
    const api = await import("/src/lib/api.ts");
    const contas = await api.listWaAccounts(ws);
    return Promise.all(
      contas.map(async (c) => ({
        id: c.id,
        status: c.status,
        grupos: (await api.listWaGroups(ws, c.id, null)).items.length,
      })),
    );
  }, WOLF_GESTAO);
  console.log(`números reais do Wolf Gestão: ${JSON.stringify(real)}`);
  if (real.length === 0) {
    await expect(page.getByText("Conecte um número em Canais.")).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("link", { name: "Ir para Canais" })).toHaveAttribute(
      "href",
      "/settings/channels",
    );
  } else {
    // Um bloco por número; sem grupo, "Nenhum grupo. Sincronize."; com grupos, a tabela.
    for (const c of real) {
      const bloco = page.locator(`section[aria-labelledby="numero-${c.id}"]`);
      await expect(bloco).toBeVisible({ timeout: 30_000 });
      if (c.grupos === 0) {
        await expect(bloco.getByText("Nenhum grupo. Sincronize.")).toBeVisible({ timeout: 30_000 });
      } else {
        await expect(bloco.getByRole("table")).toBeVisible({ timeout: 30_000 });
      }
    }
    await expect(page.getByText("Conecte um número em Canais.")).toHaveCount(0);
  }
  await page.screenshot({
    path: testInfo.outputPath("real-lista.png"),
    fullPage: true,
    mask: pessoais(page),
  });
  expect(bloqueados).toEqual([]);
});

test("real: Sincronizar no Wolf Gestão", async ({ page }, testInfo) => {
  test.skip(process.env["PROVA_REAL"] !== "1", "escrita real, roda só com PROVA_REAL=1");
  test.setTimeout(240_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page, "request_wa_group_sync");
  const pedidos: string[] = [];
  page.on("request", (r) => {
    if (/\/rest\/v1\/rpc\/request_wa_group_sync$/.test(new URL(r.url()).pathname)) {
      pedidos.push(r.method());
    }
  });
  await entrar(page, WOLF_GESTAO);
  const conta = await numeroConectado(page, WOLF_GESTAO);
  expect(conta, "Wolf Gestão com número de WhatsApp conectado").not.toBeNull();
  const antes = await page.evaluate(
    async ({ ws, id }) => (await import("/src/lib/api.ts")).lastWaGroupSync(ws, id),
    { ws: WOLF_GESTAO, id: conta!.id },
  );

  await page.goto("/groups");
  const bloco = page.locator(`section[aria-labelledby="numero-${conta!.id}"]`);
  const botao = bloco.getByRole("button", { name: "Sincronizar" });
  await expect(botao).toBeVisible({ timeout: 30_000 });
  const clique = Date.now();
  await botao.click();
  // Progresso: spinner com o texto mantido.
  await expect(botao).toHaveAttribute("aria-busy", "true");
  await page.screenshot({
    path: testInfo.outputPath("real-sincronizando.png"),
    mask: pessoais(page),
  });
  // Fim da consulta (synced_at novo ou 2 min): o botão volta.
  await expect(botao).not.toHaveAttribute("aria-busy", "true", { timeout: 150_000 });
  const ultimo = await page.evaluate(
    async ({ ws, id }) => (await import("/src/lib/api.ts")).lastWaGroupSync(ws, id),
    { ws: WOLF_GESTAO, id: conta!.id },
  );
  console.log(
    `synced_at antes: ${antes} · clique: ${new Date(clique).toISOString()} · synced_at depois: ${ultimo}`,
  );
  expect(ultimo && Date.parse(ultimo) > clique, "synced_at maior que o clique").toBe(true);
  expect(pedidos).toEqual(["POST"]);
  await expect(bloco.getByRole("table")).toBeVisible();
  await page.screenshot({
    path: testInfo.outputPath("real-sincronizado.png"),
    fullPage: true,
    mask: pessoais(page),
  });
  expect(bloqueados).toEqual([]);
});

// O mesmo Sincronizar sem escrita real (#331): a request_wa_group_sync responde pelo mock e o POST simulado é contado; a
// sincronização termina quando o synced_at simulado passa do clique.
test("simulado: Sincronizar com a request_wa_group_sync simulada, um POST", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  const lista = copia(grupos);
  await simular(page, { contas: "ok", grupos: lista, participantes: copia(participantes) });
  const pedidos: string[] = [];
  await page.route(/\/rest\/v1\/rpc\/request_wa_group_sync/, (route) => {
    pedidos.push(route.request().method());
    return route.fulfill({ json: true });
  });

  await page.goto("/groups");
  const botao = page.getByRole("button", { name: "Sincronizar" });
  await expect(linhasDaTabela(page)).toHaveCount(30, { timeout: 30_000 });
  await botao.click();
  await expect(botao).toHaveAttribute("aria-busy", "true");
  Object.assign(lista[0]!, { synced_at: new Date(Date.now() + 60_000).toISOString() });
  await expect(botao).not.toHaveAttribute("aria-busy", "true", { timeout: 30_000 });
  expect(pedidos).toEqual(["POST"]);
  await page.screenshot({
    path: testInfo.outputPath("simulado-sincronizado.png"),
    mask: [rodape(page)],
  });
  expect(bloqueados).toEqual([]);
});

test("real: drawer do grupo no Wolf Gestão", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  const conta = await numeroConectado(page, WOLF_GESTAO);
  expect(conta, "Wolf Gestão com número de WhatsApp conectado").not.toBeNull();
  // Grupo real da 1ª página da tabela, com nome único na página e participantes, pelas funções do app (só leitura).
  const real = await page.evaluate(
    async ({ ws, id }) => {
      const api = await import("/src/lib/api.ts");
      const grupos = (await api.listWaGroups(ws, id, null)).items;
      for (const g of grupos) {
        if (!g.subject || grupos.filter((x) => x.subject === g.subject).length > 1) continue;
        const participantes = (await api.listWaGroupParticipants(ws, g.id, null)).items.length;
        if (participantes === 0) continue;
        const eventos = (await api.listWaGroupEvents(ws, g.id, null)).items;
        return {
          id: g.id,
          subject: g.subject,
          participantes,
          eventos: eventos.length,
          entrou: eventos.some((e) => e.action === "add"),
          saiu: eventos.some((e) => e.action === "remove"),
        };
      }
      return null;
    },
    { ws: WOLF_GESTAO, id: conta!.id },
  );
  expect(real, "grupo do Wolf Gestão com participantes").not.toBeNull();
  console.log(
    `grupo ${real!.id}: ${real!.participantes} participantes e ${real!.eventos} eventos na 1ª página`,
  );

  await page.goto("/groups");
  const grupo = page
    .locator(`section[aria-labelledby="numero-${conta!.id}"]`)
    .getByRole("table")
    .getByRole("button", { name: real!.subject, exact: true });
  await expect(grupo).toBeVisible({ timeout: 30_000 });
  await grupo.click();
  const drawer = page.getByRole("dialog");
  await expect(drawer).toBeVisible();
  await parado(drawer);
  expect((await drawer.boundingBox())?.width).toBe(360);
  await expect(drawer.getByRole("tab", { name: "Participantes" })).toBeVisible();
  await expect(drawer.getByRole("listitem")).toHaveCount(real!.participantes, { timeout: 30_000 });
  await page.screenshot({
    path: testInfo.outputPath("real-drawer-participantes.png"),
    mask: pessoais(page),
  });
  await drawer.getByRole("tab", { name: "Eventos" }).click();
  if (real!.eventos === 0) {
    await expect(
      drawer.getByText("Ninguém entrou nem saiu desde que o número foi conectado."),
    ).toBeVisible({ timeout: 30_000 });
  } else {
    await expect(drawer.getByRole("listitem")).toHaveCount(real!.eventos, { timeout: 30_000 });
    if (real!.entrou) await expect(drawer.getByText("Entrou").first()).toBeVisible();
    if (real!.saiu) await expect(drawer.getByText("Saiu").first()).toBeVisible();
  }
  await page.screenshot({
    path: testInfo.outputPath("real-drawer-eventos.png"),
    mask: pessoais(page),
  });
  expect(bloqueados).toEqual([]);
});

// Respostas simuladas do PostgREST: ordena pelo parâmetro order da URL (como o banco), lê o cursor (o or() ou os
// filtros simples, nos formatos de cursor que o api.ts já usou) e devolve só as linhas depois dele, até o limit.
// Como a ordem vem da URL, o mesmo mock vale para o código antigo e para o novo.
type Linha = Record<string, unknown>;
type Tabela = "grupos" | "participantes" | "eventos";
const texto = (v: unknown) => String(v ?? "");
function ordemDaUrl(url: URL): (a: Linha, b: Linha) => number {
  const campos = (url.searchParams.get("order") ?? "")
    .split(",")
    .filter(Boolean)
    .map((parte) => {
      const [col = "", dir = "asc", nulos] = parte.split(".");
      const desc = dir === "desc";
      // Padrão do Postgres: asc com nulo no fim, desc com nulo no começo.
      return { col, desc, nuloNoFim: nulos ? nulos === "nullslast" : !desc };
    });
  return (a, b) => {
    for (const { col, desc, nuloNoFim } of campos) {
      const x = a[col];
      const y = b[col];
      if (x === y) continue;
      if (x === null || x === undefined) return nuloNoFim ? 1 : -1;
      if (y === null || y === undefined) return nuloNoFim ? -1 : 1;
      const c = typeof x === "string" ? x.localeCompare(texto(y)) : Number(x) - Number(y);
      if (c !== 0) return desc ? -c : c;
    }
    return 0;
  };
}
function cursorDaUrl(tabela: Tabela, url: URL): Linha | null {
  const or = url.searchParams.get("or") ?? "";
  const aspas = (re: RegExp) => or.match(re)?.[1] ?? null;
  const gt = (campo: string) => url.searchParams.get(campo)?.replace(/^gt\./, "") ?? null;
  if (tabela === "grupos") {
    const criado = aspas(/created_at\.lt\."([^"]+)"/);
    if (criado) return { created_at: criado, id: aspas(/id\.lt\."([^"]+)"/) };
    // Formato antigo (size + id).
    if (url.searchParams.get("size") === "is.null") return { size: null, id: gt("id") };
    const size = or.match(/size\.lt\.(-?\d+)/)?.[1];
    return size ? { size: Number(size), id: aspas(/id\.gt\."([^"]+)"/) } : null;
  }
  if (tabela === "participantes") {
    // Formato antigo (is_admin + participant_jid).
    if (url.searchParams.get("is_admin") === "eq.false") {
      return { is_admin: false, participant_jid: gt("participant_jid") };
    }
    const jid = aspas(/participant_jid\.gt\."([^"]+)"/);
    if (jid) return { is_admin: true, participant_jid: jid };
    const so = gt("participant_jid");
    return so ? { participant_jid: so } : null;
  }
  const t = aspas(/occurred_at\.lt\."([^"]+)"/);
  return t ? { occurred_at: t, id: Number(or.match(/id\.lt\.(\d+)/)?.[1]) } : null;
}
// Busca por nome como o banco: subject=ilike(any).{"%a%","%b%"} (aspas e barra invertida do PostgREST; no LIKE, % e _
// são curingas e a barra invertida é o escape), sem diferenciar maiúscula e com acento (o banco não tira acento).
const escaparRe = (c: string) => c.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
function likeParaRegex(padrao: string) {
  let re = "";
  for (let i = 0; i < padrao.length; i++) {
    const c = padrao[i]!;
    if (c === "\\") re += escaparRe(padrao[++i] ?? "");
    else re += c === "%" ? ".*" : c === "_" ? "." : escaparRe(c);
  }
  return new RegExp(`^${re}$`, "is");
}
function filtroDeNome(url: URL): ((l: Linha) => boolean) | null {
  const lista = url.searchParams.get("subject")?.match(/^ilike\(any\)\.\{(.*)\}$/)?.[1];
  if (lista === undefined) return null;
  const padroes = [...lista.matchAll(/"((?:[^"\\]|\\.)*)"/g)].map((m) =>
    likeParaRegex(m[1]!.replace(/\\(.)/g, "$1")),
  );
  return (l) => padroes.some((re) => re.test(texto(l["subject"])));
}
// B43 (Manywolf docs/recados-front.md:1145-1158): wa_groups_search como o banco (search_fold: sem acento e sem
// maiúscula; p_order "recentes": created_at e id desc, com p_before_created_at e p_before_id; p_limit).
const dobrar = (x: string) => x.normalize("NFD").replace(/\p{M}/gu, "").toLocaleLowerCase("pt-BR");
function responderBusca(route: Route, todas: Linha[]) {
  const q = new URL(route.request().url()).searchParams;
  const busca = dobrar((q.get("p_search") ?? "").trim());
  const numero = q.get("p_wa_account_id");
  const antesDe = q.get("p_before_created_at");
  const antesId = q.get("p_before_id") ?? "";
  const linhas = todas
    .filter(
      (l) =>
        (!busca || dobrar(texto(l["subject"])).includes(busca)) &&
        (!numero || texto(l["wa_account_id"]) === numero),
    )
    .sort(
      (a, b) =>
        texto(b["created_at"]).localeCompare(texto(a["created_at"])) ||
        texto(b["id"]).localeCompare(texto(a["id"])),
    )
    .filter(
      (l) =>
        !antesDe ||
        texto(l["created_at"]) < antesDe ||
        (texto(l["created_at"]) === antesDe && texto(l["id"]) < antesId),
    );
  return route.fulfill({ json: linhas.slice(0, Number(q.get("p_limit") ?? 30)) });
}
function responder(route: Route, todas: Linha[], tabela: Tabela) {
  const url = new URL(route.request().url());
  const filtro = filtroDeNome(url);
  const linhas = filtro ? todas.filter(filtro) : todas;
  // Consulta de progresso do Sincronizar: o maior synced_at.
  if (url.searchParams.get("select") === "synced_at") {
    const maior = linhas
      .map((l) => texto(l["synced_at"]))
      .filter(Boolean)
      .sort()
      .pop();
    return route.fulfill({ json: maior ? [{ synced_at: maior }] : [] });
  }
  // Uma linha pelo id (cabeçalho do drawer).
  const id = url.searchParams.get("id");
  if (id?.startsWith("eq.")) {
    return route.fulfill({ json: linhas.filter((l) => texto(l["id"]) === id.slice(3)) });
  }
  const ordem = ordemDaUrl(url);
  const cursor = cursorDaUrl(tabela, url);
  const depois = [...linhas].sort(ordem).filter((l) => !cursor || ordem(l, cursor) > 0);
  const limit = Number(url.searchParams.get("limit") ?? depois.length);
  return route.fulfill({ json: depois.slice(0, limit) });
}

const agora = "2026-10-21T14:32:00.000Z";
const NOMES = [
  "Mentoria Wolf Turma 7",
  "Clientes VIP Black",
  "Lançamento Outubro",
  "Comunidade Alunos",
  "Avisos da Imersão",
  "Clube de Vantagens",
];
const grupos = Array.from({ length: 31 }, (_, i) => ({
  id: i === 0 ? GRUPO : `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`,
  wa_account_id: CONTA,
  subject: `${NOMES[i % NOMES.length]}${i >= NOMES.length ? ` ${Math.floor(i / NOMES.length) + 1}` : ""}`,
  size: 1024 - i * 31,
  synced_at: agora,
  created_at: new Date(Date.parse("2026-10-01T12:00:00.000Z") - i * 60_000).toISOString(),
}));
const participantes = Array.from({ length: 31 }, (_, i) => ({
  participant_jid: `5511900000${String(i).padStart(3, "0")}@s.whatsapp.net`,
  phone: i === 3 ? null : `5511900000${String(i).padStart(3, "0")}`,
  is_admin: i < 2,
  joined_at: i % 4 === 0 ? "2026-10-18T12:00:00.000Z" : null,
}));
const eventos = Array.from({ length: 8 }, (_, i) => ({
  id: 100 - i,
  participant_jid: `5511988880${i}@s.whatsapp.net`,
  phone: `5511988880${String(i).padStart(2, "0")}`,
  action: i % 3 === 2 ? "remove" : "add",
  occurred_at: `2026-10-2${1 - Math.floor(i / 4)}T1${i}:05:00.000Z`,
}));

async function simular(
  page: Page,
  opcoes: {
    contas?: "ok" | "erro" | "42501" | "atraso";
    grupos?: Linha[];
    participantes?: Linha[];
  },
) {
  await page.unrouteAll({ behavior: "ignoreErrors" });
  await page.route(/\/rest\/v1\/wa_accounts\?/, async (route) => {
    if (opcoes.contas === "erro") {
      return route.fulfill({ status: 500, json: { code: "XX000", message: "falha simulada" } });
    }
    if (opcoes.contas === "42501") {
      return route.fulfill({ status: 403, json: { code: "42501", message: "permission denied" } });
    }
    if (opcoes.contas === "atraso") await new Promise((r) => setTimeout(r, 10_000));
    return route.fulfill({
      json: [
        {
          id: CONTA,
          workspace_id: WOLF_GESTAO,
          provider: "evolution",
          phone: "5511912345678",
          profile_name: "Wolf VIP",
          status: "connected",
          status_reason: null,
          connected_at: agora,
          private_send_risk_accepted_at: null,
          private_send_risk_accepted_by: null,
          private_send_risk_terms_version: null,
          created_at: agora,
          updated_at: agora,
        },
      ],
    });
  });
  await page.route(/\/rest\/v1\/wa_groups\?/, (route) =>
    responder(route, opcoes.grupos ?? grupos, "grupos"),
  );
  // B43: a lista e a busca vêm da wa_groups_search (o número, o trecho do nome sem acento e sem maiúscula, os mais
  // novos primeiro com o cursor do último da página e o limite).
  await page.route(/\/rest\/v1\/rpc\/wa_groups_search/, (route) =>
    responderBusca(route, opcoes.grupos ?? grupos),
  );
  await page.route(/\/rest\/v1\/wa_group_participants\?/, (route) =>
    responder(route, opcoes.participantes ?? participantes, "participantes"),
  );
  await page.route(/\/rest\/v1\/wa_group_events\?/, (route) =>
    responder(route, eventos, "eventos"),
  );
}

// Espera a gaveta terminar de entrar antes da captura.
const parado = (alvo: Locator) =>
  alvo.evaluate((el) => Promise.all(el.getAnimations().map((a) => a.finished)));

const semRolagemLateral = (page: Page) =>
  page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);

test("simulado: os 5 estados, drawer e 390 px", async ({ page }, testInfo) => {
  test.setTimeout(180_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  const foto = (nome: string) => testInfo.outputPath(`${nome}.png`);

  await test.step("carregando", async () => {
    await simular(page, { contas: "atraso" });
    await page.goto("/groups");
    await esperarWorkspace(page);
    await expect(page.getByRole("status", { name: "Carregando números" })).toBeVisible();
    await page.screenshot({ path: foto("simulado-1-carregando"), mask: [rodape(page)] });
  });

  await test.step("vazio com número", async () => {
    await simular(page, { contas: "ok", grupos: [] });
    await page.goto("/groups");
    await esperarWorkspace(page);
    await expect(page.getByText("Nenhum grupo. Sincronize.")).toBeVisible();
    await expect(page.getByRole("button", { name: "Sincronizar" })).toHaveCount(1);
    await page.screenshot({ path: foto("simulado-2-vazio-com-numero"), mask: [rodape(page)] });
  });

  await test.step("vazio com número para viewer: sem botão, com a nota", async () => {
    await simular(page, { contas: "ok", grupos: [] });
    await page.route(/\/rest\/v1\/memberships\?/, async (route) => {
      const resposta = await route.fetch();
      const linhas = (await resposta.json()) as Linha[];
      await route.fulfill({ json: linhas.map((m) => ({ ...m, role: "viewer" })) });
    });
    await page.goto("/groups");
    await esperarWorkspace(page);
    await expect(page.getByText("Nenhum grupo. Sincronize.")).toBeVisible();
    await expect(page.getByText("Só administradores e editores podem sincronizar.")).toBeVisible();
    await expect(page.getByRole("button", { name: "Sincronizar" })).toHaveCount(0);
    await page.screenshot({ path: foto("simulado-2b-vazio-viewer"), mask: [rodape(page)] });
  });

  await test.step("erro", async () => {
    await simular(page, { contas: "erro" });
    await page.goto("/groups");
    await esperarWorkspace(page);
    const alerta = page.getByRole("alert");
    await expect(alerta).toContainText("Não deu para carregar agora. Tente de novo em instantes.");
    await expect(alerta.getByRole("button", { name: "Tentar de novo" })).toBeVisible();
    await expect(telaGrupos(page)).toBeVisible();
    await page.screenshot({ path: foto("simulado-3-erro"), mask: [rodape(page)] });
  });

  await test.step("sem permissão", async () => {
    await simular(page, { contas: "42501" });
    await page.goto("/groups");
    await esperarWorkspace(page);
    await expect(page.getByText("Você não tem permissão para isso.")).toBeVisible();
    await page.screenshot({ path: foto("simulado-4-sem-permissao"), mask: [rodape(page)] });
  });

  await test.step("sucesso: tabela de 30 e paginação", async () => {
    await simular(page, { contas: "ok" });
    await page.goto("/groups");
    await esperarWorkspace(page);
    const linhas = page.getByRole("table").getByRole("row");
    await expect(linhas).toHaveCount(31); // cabeçalho + 30
    await page.screenshot({
      path: foto("simulado-5-sucesso"),
      fullPage: true,
      mask: [rodape(page)],
    });
    await page.getByRole("button", { name: "Próxima" }).click();
    await expect(linhas).toHaveCount(2);
    await expect(page.getByText("Página 2")).toBeVisible();
    await page.evaluate(() => document.documentElement.classList.add("dark"));
    await page.getByRole("button", { name: "Anterior" }).click();
    await expect(linhas).toHaveCount(31);
    await page.screenshot({ path: foto("simulado-5-sucesso-escuro"), mask: [rodape(page)] });
    await page.evaluate(() => document.documentElement.classList.remove("dark"));
  });

  await test.step("drawer: participantes (30) e eventos", async () => {
    await page.getByRole("button", { name: NOMES[0]!, exact: true }).click();
    const drawer = page.getByRole("dialog");
    await expect(drawer).toBeVisible();
    await parado(drawer);
    expect((await drawer.boundingBox())?.width).toBe(360);
    await expect(drawer.getByRole("listitem")).toHaveCount(30);
    await expect(drawer.getByText("Número oculto")).toBeVisible();
    await page.screenshot({ path: foto("simulado-6-drawer-participantes"), mask: [rodape(page)] });
    await drawer.getByRole("button", { name: "Próxima" }).click();
    await expect(drawer.getByRole("listitem")).toHaveCount(1);
    await drawer.getByRole("tab", { name: "Eventos" }).click();
    await expect(drawer.getByText("Entrou").first()).toBeVisible();
    await expect(drawer.getByText("Saiu").first()).toBeVisible();
    await page.screenshot({ path: foto("simulado-7-drawer-eventos"), mask: [rodape(page)] });
    // #322: a aba ativa (Eventos) com o indicador do ui/tabs.tsx; mínimos medidos nos dois temas.
    const abas = drawer.getByRole("tablist");
    console.log("abas do grupo", JSON.stringify(await conferirAbas(page, abas)));
    await medirAbas(page, abas, true);
    await page.screenshot({ path: foto("simulado-7-drawer-eventos-escuro"), mask: [rodape(page)] });
    await medirAbas(page, abas, false);
    await drawer.getByRole("button", { name: "Fechar" }).click();
    await expect(drawer).toBeHidden();
  });

  await test.step("390 px sem rolagem lateral", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto("/groups");
    await esperarWorkspace(page);
    await expect(page.getByRole("table")).toBeVisible();
    expect(await semRolagemLateral(page)).toBe(true);
    await page.screenshot({ path: foto("simulado-8-390-sucesso"), fullPage: true });
    await page.getByRole("button", { name: NOMES[0]!, exact: true }).click();
    await expect(page.getByRole("dialog")).toBeVisible();
    await parado(page.getByRole("dialog"));
    expect(await semRolagemLateral(page)).toBe(true);
    await page.screenshot({ path: foto("simulado-9-390-drawer") });
  });

  expect(bloqueados).toEqual([]);
});

// Revisão do Codex da F1: os três blockers, simulados.
const copia = (linhas: Linha[]) => linhas.map((l) => ({ ...l }));
const linhasDaTabela = (page: Page) =>
  page
    .getByRole("table")
    .first()
    .getByRole("row")
    .filter({ has: page.getByRole("button") });

test("blocker 1: Sincronizar pendente volta ao normal em 2 min", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await page.clock.install();
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  await simular(page, { contas: "ok" });
  let leiturasDaLista = 0;
  // B43: a lista (relida no fim do Sincronizar) vem da wa_groups_search.
  await page.route(/\/rest\/v1\/rpc\/wa_groups_search/, (route) => {
    leiturasDaLista += 1;
    return route.fallback();
  });
  // A RPC nunca responde.
  await page.route(/\/rest\/v1\/rpc\/request_wa_group_sync/, () => {});

  await page.goto("/groups");
  const botao = page.getByRole("button", { name: "Sincronizar" });
  await expect(linhasDaTabela(page)).toHaveCount(30, { timeout: 30_000 });
  await botao.click();
  await expect(botao).toHaveAttribute("aria-busy", "true");
  const antes = leiturasDaLista;
  await page.clock.fastForward("01:59");
  await expect(botao).toHaveAttribute("aria-busy", "true");
  await page.clock.fastForward("00:02");
  await expect(botao).not.toHaveAttribute("aria-busy", "true");
  await expect.poll(() => leiturasDaLista).toBeGreaterThan(antes);
  await page.screenshot({
    path: testInfo.outputPath("blocker1-depois-de-2-min.png"),
    mask: [rodape(page)],
  });
  await page.unrouteAll({ behavior: "ignoreErrors" });
  expect(bloqueados).toEqual([]);
});

test("blocker 2: grupo novo entre a página 1 e a 2 não repete nem pula", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  const lista = copia(grupos);
  await simular(page, { contas: "ok", grupos: lista });

  await page.goto("/groups");
  const linhas = linhasDaTabela(page);
  await expect(linhas).toHaveCount(30, { timeout: 30_000 });
  const pagina1 = await linhas.getByRole("button").allTextContents();
  // Entra um grupo mais novo (e maior) que todos: na paginação por offset, a página 2 repetiria a última linha da 1.
  lista.push({
    id: "00000000-0000-4000-8000-0000000000ff",
    wa_account_id: CONTA,
    subject: "Grupo novo do lançamento",
    size: 5000,
    synced_at: agora,
    created_at: "2026-10-02T12:00:00.000Z",
  });
  await page.getByRole("button", { name: "Próxima" }).click();
  await expect(page.getByText("Página 2")).toBeVisible();
  await expect(linhas).toHaveCount(1);
  const pagina2 = await linhas.getByRole("button").allTextContents();
  const vistas = [...pagina1, ...pagina2];
  console.log(`página 2: ${JSON.stringify(pagina2)}`);
  expect(new Set(vistas).size, "nenhuma linha repetida").toBe(vistas.length);
  expect([...vistas].sort(), "nenhuma linha pulada").toEqual(grupos.map((g) => g.subject).sort());
  await page.screenshot({
    path: testInfo.outputPath("blocker2-pagina-2.png"),
    mask: [rodape(page)],
  });
  expect(bloqueados).toEqual([]);
});

test("blocker 3: drawer aberto mostra o dado novo ao fim do Sincronizar", async ({
  page,
}, testInfo) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  const lista = copia(grupos);
  const membros = copia(participantes);
  await simular(page, { contas: "ok", grupos: lista, participantes: membros });
  await page.route(/\/rest\/v1\/rpc\/request_wa_group_sync/, (route) =>
    route.fulfill({ json: true }),
  );

  await page.goto("/groups");
  const botao = page.getByRole("button", { name: "Sincronizar" });
  await expect(linhasDaTabela(page)).toHaveCount(30, { timeout: 30_000 });
  await botao.click();
  await expect(botao).toHaveAttribute("aria-busy", "true");
  await page.getByRole("button", { name: NOMES[0]!, exact: true }).click();
  const drawer = page.getByRole("dialog");
  await expect(drawer.getByText("1.024 participantes")).toBeVisible();
  await expect(drawer.getByText("+55 11 80000-0999")).toHaveCount(0);

  // A sincronização termina no banco: grupo com outro tamanho e um participante novo.
  const g = lista.find((l) => l["id"] === GRUPO)!;
  Object.assign(g, { size: 1025, synced_at: new Date(Date.now() + 60_000).toISOString() });
  membros.unshift({
    participant_jid: "5511800000999@s.whatsapp.net",
    phone: "5511800000999",
    is_admin: true,
    joined_at: null,
  });

  await expect(drawer.getByText("1.025 participantes")).toBeVisible({ timeout: 20_000 });
  await expect(drawer.getByText("+55 11 80000-0999")).toBeVisible();
  await expect(drawer).toBeVisible();
  await parado(drawer);
  await page.screenshot({
    path: testInfo.outputPath("blocker3-drawer-atualizado.png"),
    mask: [rodape(page)],
  });
  expect(bloqueados).toEqual([]);
});

test("critique: página do drawer que esvazia no Sincronizar volta para a anterior", async ({
  page,
}) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  const lista = copia(grupos);
  const membros = copia(participantes);
  await simular(page, { contas: "ok", grupos: lista, participantes: membros });
  await page.route(/\/rest\/v1\/rpc\/request_wa_group_sync/, (route) =>
    route.fulfill({ json: true }),
  );

  await page.goto("/groups");
  const botao = page.getByRole("button", { name: "Sincronizar" });
  await expect(linhasDaTabela(page)).toHaveCount(30, { timeout: 30_000 });
  await botao.click();
  await page.getByRole("button", { name: NOMES[0]!, exact: true }).click();
  const drawer = page.getByRole("dialog");
  await drawer.getByRole("button", { name: "Próxima" }).click();
  await expect(drawer.getByText("Página 2")).toBeVisible();
  await expect(drawer.getByRole("listitem")).toHaveCount(1);

  // A sincronização tira o único participante da página 2.
  membros.splice(
    membros.findIndex((m) => m["participant_jid"] === "5511900000030@s.whatsapp.net"),
    1,
  );
  const g = lista.find((l) => l["id"] === GRUPO)!;
  g["synced_at"] = new Date(Date.now() + 60_000).toISOString();

  // De volta à página 1 (só uma página agora, então a paginação some).
  await expect(drawer.getByRole("listitem")).toHaveCount(30, { timeout: 20_000 });
  await expect(drawer.getByText("Página 2")).toHaveCount(0);
  await expect(drawer.getByText(/Nenhum participante ainda/)).toHaveCount(0);
  expect(bloqueados).toEqual([]);
});

// Segunda revisão do Codex da F1: colunas de ordem que a sincronização e o promote/demote mudam.
const telefones = async (alvo: Locator) =>
  (await alvo.getByRole("listitem").allTextContents()).map(
    (t) => t.match(/\+55 11 \d{4,5}-\d{4}|Número oculto/)?.[0] ?? t,
  );

test("revisão 2 · blocker 1: size muda entre as páginas e o fim do Sincronizar volta à página 1", async ({
  page,
}) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  const lista = copia(grupos);
  await simular(page, { contas: "ok", grupos: lista });
  await page.route(/\/rest\/v1\/rpc\/request_wa_group_sync/, (route) =>
    route.fulfill({ json: true }),
  );

  await page.goto("/groups");
  const linhas = linhasDaTabela(page);
  await expect(linhas).toHaveCount(30, { timeout: 30_000 });
  const pagina1 = await linhas.getByRole("button").allTextContents();
  // Outra sincronização muda o tamanho: o 31º fica maior que todos e o 1º, menor que todos.
  lista[30]!["size"] = 5000;
  lista[0]!["size"] = 1;
  await page.getByRole("button", { name: "Próxima" }).click();
  await expect(page.getByText("Página 2")).toBeVisible();
  await expect(linhas).toHaveCount(1);
  const pagina2 = await linhas.getByRole("button").allTextContents();
  const vistas = [...pagina1, ...pagina2];
  expect(new Set(vistas).size, "nenhum grupo repetido").toBe(vistas.length);
  expect([...vistas].sort(), "nenhum grupo sumido").toEqual(grupos.map((g) => g.subject).sort());

  // Sincronizar na página 2: no fim, a lista volta à página 1.
  await page.getByRole("button", { name: "Sincronizar" }).click();
  lista[5]!["synced_at"] = new Date(Date.now() + 60_000).toISOString();
  await expect(page.getByText("Página 1")).toBeVisible({ timeout: 20_000 });
  await expect(linhas).toHaveCount(30);
  expect(bloqueados).toEqual([]);
});

test("revisão 2 · blocker 2: is_admin muda entre as páginas do drawer sem repetir nem sumir", async ({
  page,
}) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  const membros = copia(participantes);
  await simular(page, { contas: "ok", participantes: membros });

  await page.goto("/groups");
  await page.getByRole("button", { name: NOMES[0]!, exact: true }).click({ timeout: 30_000 });
  const drawer = page.getByRole("dialog");
  await expect(drawer.getByRole("listitem")).toHaveCount(30);
  const pagina1 = await telefones(drawer);
  // Promote e demote entre as páginas: o último vira admin e o primeiro deixa de ser.
  membros[30]!["is_admin"] = true;
  membros[0]!["is_admin"] = false;
  await drawer.getByRole("button", { name: "Próxima" }).click();
  await expect(drawer.getByText("Página 2")).toBeVisible();
  await expect(drawer.getByRole("listitem")).toHaveCount(1);
  const pagina2 = await telefones(drawer);
  const vistos = [...pagina1, ...pagina2];
  console.log(`drawer página 2: ${JSON.stringify(pagina2)}`);
  expect(new Set(vistos).size, "nenhum participante repetido").toBe(vistos.length);
  expect(vistos).toHaveLength(participantes.length);
  expect(bloqueados).toEqual([]);
});

test("revisão 2 · blocker 3: grupo aberto sai da página e o drawer mostra nome e quantidade novos", async ({
  page,
}) => {
  test.setTimeout(120_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  const lista = copia(grupos);
  await simular(page, { contas: "ok", grupos: lista });
  await page.route(/\/rest\/v1\/rpc\/request_wa_group_sync/, (route) =>
    route.fulfill({ json: true }),
  );

  await page.goto("/groups");
  await expect(linhasDaTabela(page)).toHaveCount(30, { timeout: 30_000 });
  await page.getByRole("button", { name: "Sincronizar" }).click();
  await page.getByRole("button", { name: NOMES[0]!, exact: true }).click();
  const drawer = page.getByRole("dialog");
  await expect(drawer.getByText("1.024 participantes")).toBeVisible();

  // A sincronização traz 30 grupos mais novos e maiores (o aberto vai para a página 2 em qualquer ordem) e muda o
  // nome e o tamanho dele.
  for (let i = 0; i < 30; i += 1) {
    lista.push({
      id: `00000000-0000-4000-8000-0000000001${String(i).padStart(2, "0")}`,
      wa_account_id: CONTA,
      subject: `Turma nova ${i + 1}`,
      size: 2000 + i,
      synced_at: agora,
      created_at: new Date(Date.parse("2026-10-05T12:00:00.000Z") + i * 60_000).toISOString(),
    });
  }
  Object.assign(
    lista.find((l) => l["id"] === GRUPO)!,
    {
      subject: "Mentoria Wolf Turma 8",
      size: 1100,
      synced_at: new Date(Date.now() + 60_000).toISOString(),
    },
  );

  await expect(drawer.getByText("Mentoria Wolf Turma 8", { exact: true })).toBeVisible({
    timeout: 20_000,
  });
  await expect(drawer.getByText("1.100 participantes")).toBeVisible();
  expect(bloqueados).toEqual([]);
});

// Busca de grupos (B43: wa_groups_search, sem acento e sem maiúscula no banco), simulada pelo responderBusca do mock.
test("simulado: Buscar grupo com maiúscula e acento, volta à página 1, vazio com Limpar e 390 px", async ({
  page,
}, testInfo) => {
  test.setTimeout(150_000);
  await page.setViewportSize({ width: 1440, height: 900 });
  const bloqueados = await soLeitura(page);
  await entrar(page, WOLF_GESTAO);
  await simular(page, { contas: "ok" });
  const foto = (nome: string) => testInfo.outputPath(`${nome}.png`);
  const comBusca: URL[] = [];
  page.on("request", (r) => {
    const url = new URL(r.url());
    if (
      url.pathname.endsWith("/rest/v1/rpc/wa_groups_search") &&
      url.searchParams.has("p_search")
    ) {
      comBusca.push(url);
    }
  });

  await page.goto("/groups");
  const linhas = linhasDaTabela(page);
  const campo = page.getByRole("searchbox", { name: "Buscar grupo" });
  const vazio = page.getByText("Nenhum grupo com esse nome.", { exact: true });
  await expect(linhas).toHaveCount(30, { timeout: 30_000 });
  const lancamentos = grupos.map((g) => g.subject).filter((n) => n.startsWith("Lançamento"));
  expect(lancamentos).toHaveLength(5);

  await test.step("na página 2, buscar com maiúscula e acento volta à página 1 sem cursor", async () => {
    await page.getByRole("button", { name: "Próxima" }).click();
    await expect(page.getByText("Página 2")).toBeVisible();
    await campo.fill("LANÇAMENTO");
    await expect(linhas).toHaveCount(5);
    expect((await linhas.getByRole("button").allTextContents()).sort()).toEqual(
      [...lancamentos].sort(),
    );
    await expect(page.getByText(/^Página \d/)).toHaveCount(0);
    expect(comBusca.at(-1)?.searchParams.get("p_search")).toBe("LANÇAMENTO");
    expect(
      comBusca.filter((u) => u.searchParams.has("p_before_created_at")),
      "nenhuma busca leva o cursor da página 2",
    ).toEqual([]);
    expect(comBusca.at(-1)?.searchParams.get("p_order")).toBe("recentes");
    await page.screenshot({ path: foto("busca-1-maiuscula-acento"), mask: [rodape(page)] });
  });

  await test.step("minúscula com acento, sem acento e só um trecho acham os mesmos (B43)", async () => {
    await campo.fill("lançamento");
    await expect(linhas).toHaveCount(5);
    await campo.fill("lancamento");
    await expect(linhas).toHaveCount(5);
    await campo.fill("LANCAMENTO");
    await expect(linhas).toHaveCount(5);
  });

  await test.step("% e _ vão como digitados (trecho, sem curinga); vazio com Limpar busca devolve a lista e o foco", async () => {
    // O vazio do passo anterior já está na tela: espera o pedido do termo novo, não só o vazio.
    await campo.fill("50%_");
    await expect.poll(() => comBusca.at(-1)?.searchParams.get("p_search")).toBe("50%_");
    await expect(vazio).toBeVisible();
    await page.screenshot({ path: foto("busca-2-vazio"), mask: [rodape(page)] });
    await page.getByRole("button", { name: "Limpar busca" }).click();
    await expect(campo).toHaveValue("");
    await expect(campo).toBeFocused();
    await expect(linhas).toHaveCount(30);
    await expect(page.getByText("Página 1")).toBeVisible();
  });

  await test.step("390 px sem rolagem lateral, com resultado e com o vazio", async () => {
    await page.setViewportSize({ width: 390, height: 844 });
    await campo.fill("Lançamento");
    await expect(linhas).toHaveCount(5);
    expect(await semRolagemLateral(page)).toBe(true);
    await page.screenshot({ path: foto("busca-3-390"), fullPage: true, mask: [rodape(page)] });
    await campo.fill("nada parecido");
    await expect(vazio).toBeVisible();
    expect(await semRolagemLateral(page)).toBe(true);
    await page.screenshot({
      path: foto("busca-4-390-vazio"),
      fullPage: true,
      mask: [rodape(page)],
    });
  });

  expect(bloqueados).toEqual([]);
});
