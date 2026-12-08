// deno test --allow-env --allow-read supabase/functions/mw-flow-ai/wa-launch-fit.test.ts
// B18c-3: o manual que cabe nas datas. Puras: max_por_dia nos params; a cota de cada fase pelos dias (N por dia, N + 1 na
// véspera, sem limite no dia da live); launchProblem (a fase que não cabe antes da IA: mínimo de enquetes mais link,
// contagens e oferta; vagas da janela); o limite por dia na conferência de uma chamada e nos horários; o pedido à IA.
import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  activePhases,
  type Ctx,
  launchCtx,
  launchProblem,
  type LaunchStep,
  manualParams,
  nextCall,
  phaseUserText,
  planInput,
  scheduleLaunch,
  validatePhaseSteps,
} from "./wa-launch-plan.ts";
import { localParts } from "./wa-campaign.ts";
// B18e: o texto no formato do manual em volta do conteúdo do teste
import { msg } from "./msg-fixture.ts";

const LIVE = "https://youtube.com/live/abc";
// os aprovados em 11/11 (manual v1 da Wolf), com o limite de 2 por dia
const APPROVED = {
  janela: { inicio: "09:00", fim: "21:30" },
  fases: {
    aquecimento: { mensagens: 8, enquetes_min: 2 },
    antes_da_live: { mensagens: 7, enquetes_min: 1 },
    dia_da_live: { mensagens: 6, enquetes_min: 1 },
    oferta: { mensagens: 5, enquetes_min: 0 },
  },
  antes_da_live_dias: 3,
  contagem_min: [120, 30],
  marcar_todos_max: 2,
  max_por_dia: 2,
};
const INPUT = {
  group_ids: ["00000000-0000-4000-8000-000000000001"],
  media: [],
  group_created_on: "2026-11-12",
  live_at: "2026-11-17T20:00",
  live_url: LIVE,
  offer_url: "https://loja.com.br/oferta",
  offer_ends_at: "2026-11-18T21:00",
  tone: "direto",
  timezone: "America/Sao_Paulo",
};
function ctxOf(input: Record<string, unknown> = {}, params: Record<string, unknown> = {}, today = "2026-11-12"): Ctx {
  return launchCtx(planInput({ ...INPUT, ...input })!, manualParams({ ...APPROVED, ...params })!, today);
}
const step = (date: string, minutes: number): LaunchStep => ({
  phase: "antes_da_live", papel: "livre", date, minutes, marco: null, kind: "text", body: "Oi", poll_question: null,
  poll_options: null, poll_multi: false, mention_all: false, media_asset_id: null,
});
const t = (dia: string, hora: string, papel: string, texto: string) => ({
  dia, hora, papel, tipo: "text", texto: msg(texto), pergunta: null, opcoes: null, multipla: false, marcar_todos: false, midia: null,
  marco_min: null,
});
const poll = (dia: string, hora: string) => ({
  dia, hora, papel: "enquete", tipo: "poll", texto: null, pergunta: "Você vem?", opcoes: ["Sim", "Não"], multipla: false,
  marcar_todos: false, midia: null, marco_min: null,
});

Deno.test("B18c-3 manualParams: max_por_dia opcional (ausente 0), inteiro de 0 a 10", () => {
  const { max_por_dia: _, ...without } = APPROVED;
  assertEquals(manualParams(without)?.max_por_dia, 0);
  assertEquals(manualParams(APPROVED)?.max_por_dia, 2);
  assertEquals(manualParams({ ...APPROVED, max_por_dia: 10 })?.max_por_dia, 10);
  for (const bad of [11, -1, 1.5, "2", null]) assertEquals(manualParams({ ...APPROVED, max_por_dia: bad }), null);
});

Deno.test("B18c-3 cota: N por dia, N + 1 na véspera, sem limite no dia da live; sem max_por_dia, a do manual", () => {
  // grupo em 12/11 e live em 17/11: aquecimento 12 e 13 (2 dias), antes da live 14, 15 e 16 (véspera)
  assertEquals(ctxOf().quotas, { aquecimento: 4, antes_da_live: 7, dia_da_live: 6, oferta: 5 });
  assertEquals(ctxOf({}, { max_por_dia: 0 }).quotas, { aquecimento: 8, antes_da_live: 7, dia_da_live: 6, oferta: 5 });
  assertEquals(ctxOf({}, { max_por_dia: 1 }).quotas, { aquecimento: 2, antes_da_live: 4, dia_da_live: 6, oferta: 5 });
  // grupo aberto em 01/11: o aquecimento tem dias de sobra e fica com as 8 do manual
  const c = ctxOf({ group_created_on: "2026-11-01" }, {}, "2026-11-01");
  assertEquals([c.quotas.aquecimento, activePhases(c)], [8, ["aquecimento", "antes_da_live", "dia_da_live", "oferta"]]);
  // a próxima chamada pede a cota, não as mensagens do manual
  assertEquals(nextCall(ctxOf(), {}), { phase: "aquecimento", count: 4, done: 0 });
});

Deno.test("B18c-3 launchProblem: os aprovados cabem; o manual de teste de 11/11 não; a live cedo e o aquecimento curto cabem (B18c-4)", () => {
  assertEquals(launchProblem(ctxOf()), null);
  assertEquals(launchProblem(ctxOf({}, { max_por_dia: 0 })), null);
  // o manual de teste ativo em 11/11 (grupo em 11/11, live em 14/11 às 20:00): a oferta com 1 mensagem e 1 enquete
  const test = {
    janela: { inicio: "09:00", fim: "21:00" },
    fases: { aquecimento: { mensagens: 2, enquetes_min: 1 }, antes_da_live: { mensagens: 1, enquetes_min: 0 },
      dia_da_live: { mensagens: 1, enquetes_min: 1 }, oferta: { mensagens: 1, enquetes_min: 1 } },
    antes_da_live_dias: 5,
    contagem_min: [],
    marcar_todos_max: 5,
  };
  assertEquals(launchProblem(launchCtx(planInput({ ...INPUT, group_created_on: "2026-11-11", live_at: "2026-11-14T20:00",
    offer_ends_at: "2026-11-16T20:46" })!, manualParams(test)!, "2026-11-11")), "oferta");
  // B18c-4: live às 10:00 (a contagem das 08:00 é pulada e a cota do dia da live cai para as vagas) e grupo 4 dias
  // antes (o aquecimento de 1 dia pede as enquetes na proporção da cota) passam a caber
  assertEquals(launchProblem(ctxOf({ live_at: "2026-11-17T10:00" })), null);
  assertEquals(launchProblem(ctxOf({ group_created_on: "2026-11-13" }, {}, "2026-11-13")), null);
  // sem max_por_dia o mesmo pedido cabe (8 mensagens num dia)
  assertEquals(launchProblem(ctxOf({ group_created_on: "2026-11-13" }, { max_por_dia: 0 }, "2026-11-13")), null);
});

Deno.test("B18c-3 conferência: mais mensagens num dia que o limite é recusado (por_dia)", () => {
  const ctx = ctxOf();
  const call = nextCall(ctx, {})!;
  const link = t("2026-11-12", "19:00", "link_live", `Ative o lembrete da live: ${LIVE}`);
  const ok = validatePhaseSteps({ steps: [poll("2026-11-12", "10:00"), link, poll("2026-11-13", "10:00"),
    t("2026-11-13", "19:00", "livre", "Bom dia")] }, ctx, {}, call);
  assert(ok.ok);
  const bad = validatePhaseSteps({ steps: [poll("2026-11-12", "10:00"), link, poll("2026-11-12", "12:00"),
    t("2026-11-13", "19:00", "livre", "Bom dia")] }, ctx, {}, call);
  assert(!bad.ok);
  // B18c-6: o texto passou a dizer também o teto do número no dia (somando todas as fases)
  assert(!bad.ok && bad.errors.includes("mais mensagens num dia do que cabem nele (o limite do manual, fora o dia da " +
    "live, e o teto de envios do número no dia, somando todas as fases)"));
  // sem max_por_dia, o mesmo dia cheio passa
  const free = ctxOf({}, { max_por_dia: 0 });
  const freeCall = { ...call, count: 8 };
  const many = [poll("2026-11-12", "10:00"), link, poll("2026-11-12", "12:00"),
    ...[13, 14, 15, 16, 17].map((h) => t("2026-11-13", `${h}:00`, "livre", "Oi"))];
  assert(validatePhaseSteps({ steps: many }, free, {}, freeCall).ok);
});

Deno.test("B18c-3 horários: o limite do dia empurra para o dia seguinte; a véspera aceita 1 a mais", () => {
  const ctx = ctxOf();
  const now = new Date("2026-11-12T12:00:00Z");
  const steps = [0, 1, 2, 3, 4, 5, 6].map((i) => step("2026-11-14", 600 + i * 60));
  const placed = scheduleLaunch(ctx, steps, now)!;
  const perDay = new Map<string, number>();
  for (const p of placed) {
    const d = localParts(new Date(p.at), "America/Sao_Paulo").date;
    perDay.set(d, (perDay.get(d) ?? 0) + 1);
  }
  assertEquals([...perDay], [["2026-11-14", 2], ["2026-11-15", 2], ["2026-11-16", 3]]);
  // 8 no antes da live não cabem (2 + 2 + 3)
  assertEquals(scheduleLaunch(ctx, [...steps, step("2026-11-14", 1200)], now), null);
  // sem max_por_dia, os 7 ficam no mesmo dia
  const free = scheduleLaunch(ctxOf({}, { max_por_dia: 0 }), steps, now)!;
  assertEquals(new Set(free.map((p) => localParts(new Date(p.at), "America/Sao_Paulo").date)).size, 1);
});

Deno.test("B18c-3 pedido à IA: a cota da fase e o limite por dia (fora o dia da live)", () => {
  const ctx = ctxOf();
  const text = phaseUserText(ctx, {}, nextCall(ctx, {})!, "manual", { produto: "x" });
  assert(text.includes("Mensagens desta chamada: 4 (a fase tem 4; já existem 0)"));
  // B18c-4: a distribuição por dia calculada pelo código, no lugar do limite genérico
  assert(text.includes("Mensagens por dia nesta chamada (no máximo em cada dia, nesta ordem): 12/11: até 2; 13/11: até 2. " +
    "Distribua as 4 mensagens sem passar desses números."));
  const free = ctxOf({}, { max_por_dia: 0 });
  assert(!phaseUserText(free, {}, nextCall(free, {})!, "manual", {}).includes("Mensagens por dia"));
});
