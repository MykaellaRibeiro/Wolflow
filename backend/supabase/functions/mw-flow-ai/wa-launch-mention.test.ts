// deno test --allow-env --allow-read supabase/functions/mw-flow-ai/wa-launch-mention.test.ts
// B18c-5: o "Marcar todos" da campanha inteira (o caso do dc9f26d7: manual v2, grupo em 12/11, live em 15/11 às 20:00).
// (a) cada chamada leva o saldo; (b) a fase acima do saldo é recusada e a nova chamada leva o erro; (c) no conjunto, os
// excedentes são desligados (ficam o link da live e as contagens, depois a ordem de envio), sem falhar.
import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  type Ctx,
  type Fases,
  launchCtx,
  type LaunchStep,
  manualParams,
  mentionBudget,
  nextCall,
  PHASE_ERROR_TEXT,
  phaseUserText,
  planInput,
  validateLaunch,
  validatePhaseSteps,
} from "./wa-launch-plan.ts";
// B18e: o texto no formato do manual em volta do conteúdo do teste
import { msg } from "./msg-fixture.ts";

const LIVE = "https://youtube.com/live/abc";
const OFFER = "https://loja.com.br/oferta";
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
const ctx: Ctx = launchCtx(planInput({
  group_ids: ["00000000-0000-4000-8000-000000000001"], media: [], group_created_on: "2026-11-12",
  live_at: "2026-11-15T20:00", live_url: LIVE, offer_url: OFFER, offer_ends_at: "2026-11-16T21:00", tone: "direto",
  timezone: "America/Recife",
})!, manualParams(V2)!, "2026-11-12");

const step = (phase: LaunchStep["phase"], papel: LaunchStep["papel"], date: string, minutes: number | null,
  mention: boolean, extra: Partial<LaunchStep> = {}): LaunchStep => ({
  phase, papel, date, minutes, marco: null, kind: "text", body: papel === "link_live" ? `Lembrete: ${LIVE}` : "Oi",
  poll_question: null, poll_options: null, poll_multi: false, mention_all: mention, media_asset_id: null, ...extra,
});
// antes da live salva com 2 "Marcar todos" (o saldo do manual já gasto)
const ANTES: LaunchStep[] = [
  step("antes_da_live", "link_live", "2026-11-12", 600, true), step("antes_da_live", "livre", "2026-11-12", 1140, true),
  step("antes_da_live", "enquete_lembrete", "2026-11-13", 600, false, { kind: "poll", body: null, poll_question: "Ativou o lembrete?",
    poll_options: ["Sim", "Talvez"] }),
  step("antes_da_live", "livre", "2026-11-13", 1140, false),
  step("antes_da_live", "livre", "2026-11-14", 600, false), step("antes_da_live", "livre", "2026-11-14", 900, false),
  step("antes_da_live", "livre", "2026-11-14", 1140, false),
];
const raw = (hora: string | null, papel: string, marcar: boolean, extra: Record<string, unknown> = {}) => ({
  dia: "2026-11-15", hora, papel, tipo: "text", texto: msg("Hoje é dia de live"), pergunta: null, opcoes: null,
  multipla: false, marcar_todos: marcar, midia: null, marco_min: null, ...extra,
});
const poll = (hora: string, papel: string, pergunta: string, marcar: boolean) => ({
  ...raw(hora, papel, marcar), tipo: "poll", texto: null, pergunta, opcoes: ["Sim", "Ainda não"],
});
// o dia da live do dc9f26d7: 6 mensagens, 4 com "Marcar todos"
const DIA = (marcar: boolean) => [
  raw("09:00", "livre", marcar), poll("12:00", "enquete_lembrete", "Você já ativou o lembrete?", marcar),
  poll("14:00", "enquete", "Qual produto você quer ver?", false), raw("16:00", "livre", false),
  raw(null, "contagem", marcar, { marco_min: 120 }), raw(null, "contagem", marcar, { marco_min: 30 }),
];

Deno.test("B18c-5 (a)+(b): o dia da live chega com 4 Marcar todos depois de 2 usados: o pedido diz no máximo 0 e a fase é recusada", () => {
  const fases: Fases = { antes_da_live: ANTES };
  const call = nextCall(ctx, fases)!;
  assertEquals([call.phase, call.count, mentionBudget(ctx, fases)], ["dia_da_live", 6, 0]);
  const text = phaseUserText(ctx, fases, call, "manual", {});
  assert(text.includes("Marcar todos: no máximo 0 nesta chamada (marcar_todos true; a campanha inteira tem no máximo 2)."));
  const r = validatePhaseSteps({ steps: DIA(true) }, ctx, fases, call);
  assert(!r.ok && r.errors.includes(PHASE_ERROR_TEXT.marcar_todos), JSON.stringify(r));
  // a nova chamada leva o erro e o mesmo saldo
  const retry = phaseUserText(ctx, fases, call, "manual", {}, r.ok ? [] : r.errors);
  assert(retry.includes("Marcar todos: no máximo 0 nesta chamada") && retry.includes(PHASE_ERROR_TEXT.marcar_todos));
  // sem "Marcar todos" a fase passa
  assert(validatePhaseSteps({ steps: DIA(false) }, ctx, fases, call).ok);
  // no começo, o saldo é o do manual
  assert(phaseUserText(ctx, {}, nextCall(ctx, {})!, "manual", {}).includes("Marcar todos: no máximo 2 nesta chamada"));
});

Deno.test("B18c-5 (c): o conjunto do dc9f26d7 (2 + 4 + 3) fica com 2: o link da live e as contagens primeiro, depois a ordem de envio", () => {
  const dia: LaunchStep[] = [
    step("dia_da_live", "livre", "2026-11-15", 540, true), step("dia_da_live", "enquete_lembrete", "2026-11-15", 720, true,
      { kind: "poll", body: null, poll_question: "Já ativou o lembrete?", poll_options: ["Sim", "Não"] }),
    step("dia_da_live", "enquete", "2026-11-15", 840, false, { kind: "poll", body: null, poll_question: "Qual?",
      poll_options: ["A", "B"] }),
    step("dia_da_live", "livre", "2026-11-15", 960, false),
    step("dia_da_live", "contagem", "2026-11-15", null, true, { marco: 120 }),
    step("dia_da_live", "contagem", "2026-11-15", null, true, { marco: 30 }),
  ];
  const oferta: LaunchStep[] = [
    step("oferta", "oferta", "2026-11-15", 1230, true, { body: `A oferta abriu: ${OFFER}` }),
    step("oferta", "livre", "2026-11-15", 1260, true), step("oferta", "livre", "2026-11-15", 1290, false),
    step("oferta", "livre", "2026-11-16", 600, true), step("oferta", "livre", "2026-11-16", 1140, false),
  ];
  const fases: Fases = { antes_da_live: ANTES, dia_da_live: dia, oferta };
  assertEquals(Object.values(fases).flat().filter((s) => s.mention_all).length, 9);
  const v = validateLaunch(ctx, fases);
  assert(v.ok, JSON.stringify(v));
  if (!v.ok) return;
  const kept = v.steps.filter((s) => s.mention_all).map((s) => `${s.papel}:${s.marco ?? s.date}`);
  // o link da live (12/11) e a contagem de 120 min (a 1ª das contagens) ficam; os outros 7 são desligados
  assertEquals([kept, v.mentionsOff], [["link_live:2026-11-12", "contagem:120"], 7]);
  // dentro do limite, nada muda
  const ok = validateLaunch(ctx, { ...fases, dia_da_live: dia.map((s) => ({ ...s, mention_all: false })),
    oferta: oferta.map((s) => ({ ...s, mention_all: false })) });
  assert(ok.ok && ok.mentionsOff === 0 && ok.steps.filter((s) => s.mention_all).length === 2);
});
