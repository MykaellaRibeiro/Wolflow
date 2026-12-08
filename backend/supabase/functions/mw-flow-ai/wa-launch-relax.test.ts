// deno test --allow-env --allow-read supabase/functions/mw-flow-ai/wa-launch-relax.test.ts
// B18c-4: a IA de lançamento robusta nas datas. Puras: a distribuição por dia no pedido (o caso do 679a5453: a oferta com
// a noite da live sem limite e o dia seguinte com 2), também na nova chamada depois de por_dia; a fase encurtada pede as
// enquetes na proporção da cota; a contagem antes do início da janela é pulada (live às 10:00) e a cota do dia da live
// respeita as vagas.
import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  type Ctx,
  dayPlan,
  type Fases,
  launchCtx,
  launchProblem,
  type LaunchStep,
  manualParams,
  nextCall,
  PHASE_ERROR_TEXT,
  phaseUserText,
  planInput,
  required,
  validateLaunch,
  validatePhaseSteps,
} from "./wa-launch-plan.ts";
// B18e: o texto no formato do manual em volta do conteúdo do teste
import { msg } from "./msg-fixture.ts";

const LIVE = "https://youtube.com/live/abc";
const OFFER = "https://loja.com.br/oferta";
// o manual v2 ativo em 12/11 (af5387b2)
const V2 = {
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
// as datas da prova 679a5453
const INPUT = {
  group_ids: ["00000000-0000-4000-8000-000000000001"],
  media: [],
  group_created_on: "2026-11-12",
  live_at: "2026-11-15T20:00",
  live_url: LIVE,
  offer_url: OFFER,
  offer_ends_at: "2026-11-16T21:00",
  tone: "direto",
  timezone: "America/Recife",
};
function ctxOf(input: Record<string, unknown> = {}, today = "2026-11-12"): Ctx {
  return launchCtx(planInput({ ...INPUT, ...input })!, manualParams(V2)!, today);
}
const done = (phase: LaunchStep["phase"], perDay: Record<string, number>): LaunchStep[] =>
  Object.entries(perDay).flatMap(([date, n]) => Array.from({ length: n }, (_, i) => ({
    phase, papel: "livre" as const, date, minutes: 600 + i * 60, marco: null, kind: "text" as const, body: "Oi",
    poll_question: null, poll_options: null, poll_multi: false, mention_all: false, media_asset_id: null,
  })));
const t = (dia: string, hora: string, papel: string, texto: string) => ({
  dia, hora, papel, tipo: "text", texto: msg(texto), pergunta: null, opcoes: null, multipla: false, marcar_todos: false, midia: null,
  marco_min: null,
});

Deno.test("B18c-4 679a5453: a oferta pede 15/11 a partir das 20:00 até 4 e 16/11 até 2; 3 no dia 16 é recusado com a mesma distribuição na nova chamada", () => {
  const ctx = ctxOf();
  const fases: Fases = { antes_da_live: done("antes_da_live", { "2026-11-12": 2, "2026-11-13": 2, "2026-11-14": 3 }),
    dia_da_live: done("dia_da_live", { "2026-11-15": 6 }) };
  const call = nextCall(ctx, fases)!;
  assertEquals(call, { phase: "oferta", count: 5, done: 0 });
  assertEquals(dayPlan(ctx, "oferta", fases).map((d) => [d.date, d.max]), [["2026-11-15", 4], ["2026-11-16", 2]]);
  const line = "Mensagens por dia nesta chamada (no máximo em cada dia, nesta ordem): 15/11 a partir das 20:00: até 4; " +
    "16/11 até as 21:00: até 2. Distribua as 5 mensagens sem passar desses números.";
  assert(phaseUserText(ctx, fases, call, "manual", {}).includes(line));
  // a IA falsa do 679a5453: 2 no dia da live e 3 no dia seguinte
  const fake = [t("2026-11-15", "20:30", "oferta", `A oferta abriu: ${OFFER}`), t("2026-11-15", "21:00", "livre", "Obrigada"),
    t("2026-11-16", "10:00", "livre", "Vitrine 1"), t("2026-11-16", "12:00", "livre", "Vitrine 2"),
    t("2026-11-16", "19:00", "livre", "Último dia")];
  const r = validatePhaseSteps({ steps: fake }, ctx, fases, call);
  assert(!r.ok && r.code === "por_dia");
  // a nova chamada leva o erro e a mesma distribuição
  const retry = phaseUserText(ctx, fases, call, "manual", {}, r.ok ? [] : r.errors);
  assert(retry.includes(line) && retry.includes(PHASE_ERROR_TEXT.por_dia));
  // seguindo a distribuição (3 na noite da live, 2 no dia seguinte) passa
  const good = [t("2026-11-15", "20:30", "oferta", `A oferta abriu: ${OFFER}`), t("2026-11-15", "21:00", "livre", "Obrigada"),
    t("2026-11-15", "21:30", "livre", "Vitrine 1"), t("2026-11-16", "10:00", "livre", "Vitrine 2"),
    t("2026-11-16", "19:00", "livre", "Último dia")];
  assert(validatePhaseSteps({ steps: good }, ctx, fases, call).ok);
});

Deno.test("B18c-4 fase encurtada: as enquetes mínimas na proporção da cota (para baixo), sem tirar link, lembrete, contagens e oferta", () => {
  // grupo 2 dias antes da live: antes da live com 13 e 14 (véspera): cota 5, enquetes 1 x 5 / 7 = 0
  const two = ctxOf({ group_created_on: "2026-11-13" }, "2026-11-13");
  assertEquals([two.quotas, two.pollsMin], [{ aquecimento: 0, antes_da_live: 5, dia_da_live: 6, oferta: 5 },
    { aquecimento: 0, antes_da_live: 0, dia_da_live: 1, oferta: 0 }]);
  assertEquals(launchProblem(two), null);
  // o link continua obrigatório na fase do link, mesmo sem enquete mínima
  const req = required(two, {}, nextCall(two, {})!);
  assertEquals([req.polls, req.link], [0, true]);
  // grupo 5 dias antes (aquecimento de 1 dia, 11/11): cota 2, enquetes 2 x 2 / 8 = 0
  const one = launchCtx(planInput({ ...INPUT, group_created_on: "2026-11-10", live_at: "2026-11-15T20:00" })!,
    manualParams(V2)!, "2026-11-11");
  assertEquals([one.quotas.aquecimento, one.pollsMin.aquecimento, launchProblem(one)], [2, 0, null]);
  // sem encurtar, o mínimo do manual
  const long = launchCtx(planInput({ ...INPUT, group_created_on: "2026-11-01" })!, manualParams(V2)!, "2026-11-01");
  assertEquals([long.quotas.aquecimento, long.pollsMin.aquecimento], [8, 2]);
});

Deno.test("B18c-4 live às 10:00: a contagem das 08:00 é pulada, a das 09:30 fica, e a campanha cabe", () => {
  const ctx = ctxOf({ live_at: "2026-11-15T10:00" });
  assertEquals([ctx.marcos, ctx.skippedMarcos], [[30], [120]]);
  // o dia da live: 09:00 (a contagem das 09:30 ocupa a outra vaga) mais a contagem
  assertEquals([ctx.quotas.dia_da_live, ctx.pollsMin.dia_da_live, launchProblem(ctx)], [2, 0, null]);
  const fases: Fases = { antes_da_live: done("antes_da_live", { "2026-11-12": 2, "2026-11-13": 2, "2026-11-14": 3 }) };
  const call = nextCall(ctx, fases)!;
  assertEquals([call.phase, call.count, required(ctx, fases, call).marcos], ["dia_da_live", 2, [30]]);
  const cont = (marco: number) => ({ ...t("2026-11-15", "09:00", "contagem", "Falta pouco"), hora: null, marco_min: marco });
  // o marco pulado é recusado pela regra da contagem (mesmo com o que fica presente); o que fica passa
  const skipped = validatePhaseSteps({ steps: [cont(30), cont(120)] }, ctx, fases, call);
  assert(!skipped.ok && skipped.code === "contagem");
  const ok = validatePhaseSteps({ steps: [t("2026-11-15", "09:00", "livre", "É hoje"), cont(30)] }, ctx, fases, call);
  assert(ok.ok);
  // o conjunto confere as contagens que ficam (não as do manual)
  const all = { ...fases, dia_da_live: ok.ok ? ok.steps : [], oferta: done("oferta", { "2026-11-15": 3, "2026-11-16": 2 }) };
  const v = validateLaunch(ctx, all);
  assert(v.ok || !v.code.startsWith("contagem"), v.ok ? "" : v.code);
});
