// deno test --allow-env --allow-read supabase/functions/mw-flow-ai/wa-launch-guard.test.ts
// B18c-6 (correções do Codex no pedido 14). (1) Contato: as iscas sintéticas (e-mail, telefone do Brasil e de fora, 0800,
// link do WhatsApp, tel: e mailto:) são achadas pelo código; na ficha saem de todos os campos e a ficha segue; no texto, na
// pergunta e nas opções de cada mensagem a chamada é recusada (contato); o conjunto recusa a mensagem salva antes da regra;
// o nome da campanha sai sem contato; os links do formulário não contam. (2) Teto diário compartilhado: 50 grupos (4 envios
// por dia no número), o dia da live e a oferta na mesma data: a oferta fica com o saldo da data e o plano cabe nos horários.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { hasContact, stripContacts } from "./contact.ts";
// as iscas (as mesmas do teste da redact_contact do banco, B22c)
import { BAITS, NOT_CONTACT } from "./contact-baits.ts";
import { validateFicha } from "./wa-launch.ts";
import {
  type Ctx,
  dayPlan,
  type Fases,
  launchCtx,
  launchName,
  type LaunchStep,
  manualParams,
  nextCall,
  PHASE_ERROR_TEXT,
  phaseUserText,
  planInput,
  scheduleLaunch,
  validateLaunch,
  validatePhaseSteps,
} from "./wa-launch-plan.ts";
// B18e: o texto no formato do manual em volta do conteúdo do teste
import { msg } from "./msg-fixture.ts";

const LIVE = "https://youtube.com/live/5581999990000";
const OFFER = "https://loja.com.br/oferta?id=81999990000";

Deno.test("B18c-6 contato: as iscas são achadas, sozinhas e no meio da frase; o que não é contato passa", () => {
  for (const b of BAITS) {
    assert(hasContact(b), b);
    assert(hasContact(`Fale com a gente: ${b}. Até já`), b);
  }
  for (const n of NOT_CONTACT) assert(!hasContact(n), n);
  // os links do formulário (com dígitos) não contam; fora da lista, contam
  assert(!hasContact(`Ative o lembrete: ${LIVE} e compre em ${OFFER}`, [LIVE, OFFER]));
  assert(hasContact(`Ative o lembrete: ${LIVE}`));
  assertEquals(stripContacts("Fale: (81) 99999-0000 ou isca.teste@exemplo.com. Até já"),
    { text: "Fale: ou. Até já", removed: 2 });
});

const FICHA_FIELDS = ["produto", "promessa", "publico", "preco_condicoes", "garantia"] as const;
const FICHA_LISTS = ["bonus", "objecoes", "provas", "datas_citadas", "frases_chave"] as const;
const strings = (x: unknown): string[] =>
  typeof x === "string" ? [x] : Array.isArray(x) ? x.flatMap(strings) : x && typeof x === "object"
    ? Object.values(x).flatMap(strings)
    : [];

Deno.test("B18c-6 ficha: contato sai de todos os campos e a ficha segue; o obrigatório só com contato falha", () => {
  BAITS.forEach((bait, i) => {
    const raw: Record<string, unknown> = {};
    for (const k of FICHA_FIELDS) raw[k] = `Texto de ${k} ${bait}`;
    for (const k of FICHA_LISTS) raw[k] = [`Item de ${k} ${bait}`, bait];
    const r = validateFicha(raw);
    assert(r.ok, `${i} ${bait}`);
    if (!r.ok) return;
    assert(strings(r.ficha).every((t) => !hasContact(t)), `${i} ${bait}: ${JSON.stringify(r.ficha)}`);
    assertEquals([r.ficha.produto, r.ficha.bonus], ["Texto de produto", ["Item de bonus"]], bait);
    assertEquals(r.contatos, FICHA_FIELDS.length + 2 * FICHA_LISTS.length, bait);
  });
  const base = Object.fromEntries([...FICHA_FIELDS.map((k) => [k, "Texto"]), ...FICHA_LISTS.map((k) => [k, []])]);
  // o opcional só com contato vira null; o obrigatório só com contato falha
  const opt = validateFicha({ ...base, garantia: "isca.teste@exemplo.com" });
  assert(opt.ok && opt.ficha.garantia === null && opt.contatos === 1);
  for (const k of ["produto", "promessa", "publico"]) {
    assertEquals(validateFicha({ ...base, [k]: "(81) 99999-0000" }), { ok: false, code: k });
  }
  // sem contato, nada muda
  const clean = validateFicha(base);
  assert(clean.ok && clean.contatos === 0);
});

// o caso do dc9f26d7 (manual v2, 1 grupo): a fase do dia da live depois da antes da live salva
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
const INPUT = {
  group_ids: ["00000000-0000-4000-8000-000000000001"], media: [], group_created_on: "2026-11-12",
  live_at: "2026-11-15T20:00", live_url: LIVE, offer_url: OFFER, offer_ends_at: "2026-11-16T21:00", tone: "direto",
  timezone: "America/Recife",
};
const ctx: Ctx = launchCtx(planInput(INPUT)!, manualParams(V2)!, "2026-11-12");
const step = (phase: LaunchStep["phase"], papel: LaunchStep["papel"], date: string, minutes: number | null,
  extra: Partial<LaunchStep> = {}): LaunchStep => ({
  phase, papel, date, minutes, marco: null, kind: "text", body: papel === "link_live" ? `Lembrete: ${LIVE}` : "Oi",
  poll_question: null, poll_options: null, poll_multi: false, mention_all: false, media_asset_id: null, ...extra,
});
const ANTES: LaunchStep[] = [
  step("antes_da_live", "link_live", "2026-11-12", 600), step("antes_da_live", "livre", "2026-11-12", 1140),
  step("antes_da_live", "enquete_lembrete", "2026-11-13", 600, { kind: "poll", body: null,
    poll_question: "Ativou o lembrete?", poll_options: ["Sim", "Talvez"] }),
  step("antes_da_live", "livre", "2026-11-13", 1140), step("antes_da_live", "livre", "2026-11-14", 600),
  step("antes_da_live", "livre", "2026-11-14", 900), step("antes_da_live", "livre", "2026-11-14", 1140),
];
const raw = (hora: string | null, papel: string, extra: Record<string, unknown> = {}) => ({
  dia: "2026-11-15", hora, papel, tipo: "text", texto: msg(`Hoje tem live: ${LIVE}`), pergunta: null, opcoes: null,
  multipla: false, marcar_todos: false, midia: null, marco_min: null, ...extra,
});
const poll = (hora: string, papel: string, pergunta: string) => ({
  ...raw(hora, papel), tipo: "poll", texto: null, pergunta, opcoes: ["Sim", "Ainda não"],
});
const DIA = () => [
  raw("09:00", "livre"), poll("12:00", "enquete_lembrete", "Você já ativou o lembrete?"),
  poll("14:00", "enquete", "Qual produto você quer ver?"), raw("16:00", "livre"),
  raw(null, "contagem", { marco_min: 120 }), raw(null, "contagem", { marco_min: 30 }),
];

Deno.test("B18c-6 mensagens: contato no texto, na pergunta ou numa opção recusa a chamada; o link do formulário passa", () => {
  const fases: Fases = { antes_da_live: ANTES };
  const call = nextCall(ctx, fases)!;
  assertEquals(call.phase, "dia_da_live");
  // os links do formulário (com dígitos) passam
  assert(validatePhaseSteps({ steps: DIA() }, ctx, fases, call).ok);
  for (const bait of BAITS) {
    const where: [string, (s: ReturnType<typeof DIA>) => void, number][] = [
      ["texto", (s) => (s[0].texto = `É hoje! ${bait}`), 1],
      ["texto da contagem", (s) => (s[5].texto = `Falta pouco ${bait}`), 6],
      ["pergunta", (s) => (s[2].pergunta = `Fala no ${bait}?`), 3],
      ["opção", (s) => (s[2].opcoes = ["Sim", `Chama no ${bait}`]), 3],
    ];
    for (const [label, put, n] of where) {
      const s = DIA();
      put(s);
      const r = validatePhaseSteps({ steps: s }, ctx, fases, call);
      assert(!r.ok && r.errors.includes(`mensagem ${n}: ${PHASE_ERROR_TEXT.contato}`), `${label}: ${bait} ${JSON.stringify(r)}`);
    }
  }
  // a nova chamada leva o erro
  const s = DIA();
  s[0].texto = "Chame no (81) 99999-0000";
  const r = validatePhaseSteps({ steps: s }, ctx, fases, call);
  const retry = phaseUserText(ctx, fases, call, "manual", {}, r.ok ? [] : r.errors);
  assert(retry.includes(PHASE_ERROR_TEXT.contato));
});

Deno.test("B18c-6 conjunto: mensagem salva com contato (antes da regra) não vira campanha; o nome sai sem contato", () => {
  const dia = validatePhaseSteps({ steps: DIA() }, ctx, { antes_da_live: ANTES }, nextCall(ctx, { antes_da_live: ANTES })!);
  assert(dia.ok);
  const oferta: LaunchStep[] = [
    step("oferta", "oferta", "2026-11-15", 1230, { body: `A oferta abriu: ${OFFER}` }),
    step("oferta", "livre", "2026-11-15", 1260), step("oferta", "livre", "2026-11-15", 1290),
    step("oferta", "livre", "2026-11-16", 600), step("oferta", "livre", "2026-11-16", 1140),
  ];
  const fases: Fases = { antes_da_live: ANTES, dia_da_live: dia.ok ? dia.steps : [], oferta };
  assert(validateLaunch(ctx, fases).ok);
  for (const bait of BAITS) {
    const bad = (p: Partial<LaunchStep>) => ({ ...fases, oferta: [{ ...oferta[0], ...p }, ...oferta.slice(1)] });
    assertEquals(validateLaunch(ctx, bad({ body: `${oferta[0].body} ${bait}` })), { ok: false, code: "contato" }, bait);
    assertEquals(validateLaunch(ctx, { ...fases, antes_da_live: ANTES.map((x) => x.kind === "poll"
      ? { ...x, poll_options: ["Sim", bait] } : x) }), { ok: false, code: "contato" }, bait);
    assert(!hasContact(launchName({ produto: `Curso ${bait}` })), bait);
  }
  assertEquals(launchName({ produto: "Curso de bolos isca.teste@exemplo.com" }), "Lançamento: Curso de bolos");
});

// (2) 50 grupos: 4 envios por dia no número (200 / 50) e intervalo de 150 min; a live às 20:00 com 1 contagem (19:00);
// o dia da live (4 com a contagem) e a oferta (5) dividem o 15/11
const M50 = {
  janela: { inicio: "09:00", fim: "21:30" },
  fases: {
    aquecimento: { mensagens: 0, enquetes_min: 0 },
    antes_da_live: { mensagens: 0, enquetes_min: 0 },
    dia_da_live: { mensagens: 4, enquetes_min: 0 },
    oferta: { mensagens: 5, enquetes_min: 0 },
  },
  antes_da_live_dias: 1,
  contagem_min: [60],
  marcar_todos_max: 1,
  max_por_dia: 0,
};
const G50 = Array.from({ length: 50 }, (_, i) => `00000000-0000-4000-8000-${String(i + 1).padStart(12, "0")}`);
const c50 = launchCtx(planInput({ ...INPUT, group_ids: G50, group_created_on: "2026-11-15", offer_url: null })!,
  manualParams(M50)!, "2026-11-15");
const DIA50: LaunchStep[] = [
  step("dia_da_live", "link_live", "2026-11-15", 540), step("dia_da_live", "livre", "2026-11-15", 690),
  step("dia_da_live", "livre", "2026-11-15", 840), step("dia_da_live", "contagem", "2026-11-15", null, { marco: 60 }),
];
const o50 = (date: string, min: number, papel: LaunchStep["papel"] = "livre") => step("oferta", papel, date, min);

Deno.test("B18c-6 teto diário: 50 grupos, dia da live e oferta no mesmo dia: a oferta fica com o saldo e a campanha cabe", () => {
  // o 15/11 tem 4 envios: a contagem e 3 do dia da live; a oferta (5 no manual) fica com 0 no 15/11 e 4 no 16/11
  assertEquals(c50.quotas, { aquecimento: 0, antes_da_live: 0, dia_da_live: 4, oferta: 4 });
  const fases: Fases = { dia_da_live: DIA50 };
  const call = nextCall(c50, fases)!;
  assertEquals([call.phase, call.count], ["oferta", 4]);
  assertEquals(dayPlan(c50, "oferta", fases).map((d) => [d.date, d.max]), [["2026-11-15", 0], ["2026-11-16", 4]]);
  // sem max_por_dia, o pedido leva a distribuição porque o teto da data aperta
  assert(phaseUserText(c50, fases, call, "manual", {}).includes(
    "Mensagens por dia nesta chamada (no máximo em cada dia, nesta ordem): 15/11 a partir das 20:00: até 0; 16/11 até " +
      "as 21:00: até 4.",
  ));
  // 1 no 15/11 (a 5ª do dia) é recusada pela conferência; os 4 no 16/11 passam
  const t = (dia: string, hora: string, papel = "livre") => ({ dia, hora, papel, tipo: "text", texto: msg("Oferta aberta"),
    pergunta: null, opcoes: null, multipla: false, marcar_todos: false, midia: null, marco_min: null });
  const late = validatePhaseSteps({ steps: [t("2026-11-15", "20:00", "oferta"), t("2026-11-16", "09:00"),
    t("2026-11-16", "11:30"), t("2026-11-16", "14:00")] }, c50, fases, call);
  assert(!late.ok && late.code === "por_dia", JSON.stringify(late));
  const ok = validatePhaseSteps({ steps: [t("2026-11-16", "09:00", "oferta"), t("2026-11-16", "11:30"),
    t("2026-11-16", "14:00"), t("2026-11-16", "16:30")] }, c50, fases, call);
  assert(ok.ok);
  const all = validateLaunch(c50, { ...fases, oferta: ok.ok ? ok.steps : [] });
  assert(all.ok);
  const placed = scheduleLaunch(c50, all.ok ? all.steps : [], new Date("2026-11-15T03:00:00Z"));
  assert(placed, "não cabe");
  const perDay = new Map<string, number>();
  for (const p of placed!) {
    const d = new Date(Date.parse(p.at) - 3 * 3600_000).toISOString().slice(0, 10);
    perDay.set(d, (perDay.get(d) ?? 0) + 1);
  }
  assertEquals([...perDay], [["2026-11-15", 4], ["2026-11-16", 4]]);
  // o plano de antes (5 na oferta, 1 deles no 15/11) não cabe nos horários
  const before = [...DIA50, o50("2026-11-15", 1200, "oferta"), ...[540, 690, 840, 990].map((m) => o50("2026-11-16", m))];
  assertEquals(scheduleLaunch(c50, before, new Date("2026-11-15T03:00:00Z")), null);
});

// auditoria 14/11 (B18f): a correção do formato tira o emoji do meio e pode juntar um contato ou um link partido por ele;
// o texto e a legenda corrigidos são conferidos de novo e a mensagem falha como contato (a 2ª saída vira launch_contact)
Deno.test("auditoria 14/11 mensagens: contato ou link partido por emoji, junto pela correção, falha como contato", () => {
  const IMG = "00000000-0000-4000-8000-0000000000a1";
  const ctxM: Ctx = launchCtx(planInput({ ...INPUT, media: [{ asset_id: IMG, kind: "image", description: "Foto" }] })!,
    manualParams(V2)!, "2026-11-12");
  const fases: Fases = { antes_da_live: ANTES };
  const call = nextCall(ctxM, fases)!;
  assert(validatePhaseSteps({ steps: DIA() }, ctxM, fases, call, true).ok);
  for (const bait of ["pelo 11 98765🔥4321", "contato🔥@empresa.com.br", "https:🔥//golpe.com"]) {
    const where: [string, (s: ReturnType<typeof DIA>) => void][] = [
      ["texto", (s) => (s[0].texto = msg(`Hoje tem live: ${LIVE} Fale ${bait} hoje.`))],
      ["legenda", (s) => Object.assign(s[3], { tipo: "image", midia: "m1", texto: `Foto da live\n\nFale ${bait} hoje.` })],
    ];
    for (const [label, put] of where) {
      const s = DIA();
      put(s);
      // sem a correção: o formato (nada de contato achado antes)
      const first = validatePhaseSteps({ steps: s }, ctxM, fases, call);
      assert(!first.ok && first.code === "estilo", `${label} ${bait} ${JSON.stringify(first)}`);
      const r = validatePhaseSteps({ steps: s }, ctxM, fases, call, true);
      const n = label === "texto" ? 1 : 4;
      assert(!r.ok && r.errors.includes(`mensagem ${n}: ${PHASE_ERROR_TEXT.contato}`), `${label} ${bait} ${JSON.stringify(r)}`);
    }
  }
});
