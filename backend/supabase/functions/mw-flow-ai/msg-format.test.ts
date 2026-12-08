// deno test --allow-env --allow-read supabase/functions/mw-flow-ai/msg-format.test.ts
// B18e: o formato das mensagens do manual de mensagens da Wolf (v3, seção 2). Aceitação: os exemplos da seção 7
// (preenchidos) passam; o texto real dos canivetes num bloco só, sem emoji, é recusado e a correção do código o deixa no
// formato. Cada regra recusa; a correção não mexe no link; as 2 regras estão nos 2 pedidos à IA; no lançamento, a 1ª
// chamada recusa (estilo, com os problemas) e a nova chamada corrige.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { fitSize, fixFormat, FORMAT_RULES, formatErrorText, formatProblems } from "./msg-format.ts";
import { CAMPAIGN_SYSTEM_PROMPT } from "./wa-campaign.ts";
import { launchCtx, manualParams, nextCall, PHASE_SYSTEM_PROMPT, planInput, validatePhaseSteps } from "./wa-launch-plan.ts";

const LIVE = "https://youtube.com/live/abc";
// exemplos da seção 7 do manual v3, com o { } preenchido
export const EXAMPLES: Record<string, string> = {
  "É hoje": "É HOJE! 🔥\n\nLive do Brilho às 20h, no Instagram da loja.\n\n" +
    "Para comprar é simples: gostou, comente QUERO e o código, tipo QUERO B3.\n\n" + `Link da live: ${LIVE}`,
  "Regras da live": "Bom dia! Anote as regras da live 📝\n\n" +
    "• A live é sexta, 15/11, às 20h, no Instagram da loja\n• Para comprar, comente QUERO e o código do produto, tipo QUERO B3\n" +
    "• Quando um modelo acaba, vale a ordem dos comentários\n• Eu te chamo no WhatsApp para fechar o pedido\n" +
    "• Pagamento: Pix ou cartão em até 3 vezes\n• Entrega: envio pelos Correios ou retirada na loja\n\n" +
    "Ficou alguma dúvida? Me chame no privado.",
  "O que vem na live": "Bom dia! O que vai ter na live 👇\n\n• Brincos, de argola e de pérola\n" +
    "• Colares, delicados e de camada\n• Anéis, ajustáveis\n• Kits, prontos para presentear\n\n" +
    "Tudo com 20% de desconto, que só vale ao vivo.",
  "Ao vivo": `🔴 ESTAMOS AO VIVO\n\nA Live do Brilho começou. Entra agora: ${LIVE}\n\n` +
    "Gostou de um produto? Comenta QUERO e o código no chat.",
};
// o texto real de exemplo (a semana dos canivetes), num bloco só e sem emoji
export const CANIVETES = "Começou a Semana 3 de ofertas: canivetes! A melhor seleção chegou com modelos para o dia a dia, a " +
  "pescaria e o camping. São lâminas de aço inox, cabos firmes e preços especiais só nesta semana. Aproveite enquanto " +
  "durar o estoque e garanta o seu pelo link: https://loja.com.br/canivetes";

Deno.test("B18e formato: os exemplos da seção 7 do manual passam; os canivetes num bloco só são recusados", () => {
  for (const [name, text] of Object.entries(EXAMPLES)) assertEquals(formatProblems(text), [], name);
  assertEquals(formatProblems(CANIVETES), ["primeira_linha", "paragrafo", "bloco", "emoji"]);
  assert(formatErrorText(formatProblems(CANIVETES)).startsWith("fora do formato do manual: a primeira linha"));
});

Deno.test("B18e formato: cada regra recusa (emojis, emoji no meio, lista, caixa alta, travessão, tamanho, 1ª linha)", () => {
  const ok = EXAMPLES["É hoje"];
  const cases: [string, string][] = [
    ["emoji", ok.replace("🔥", "🔥🔥") + " ✨ 💎"],
    ["emoji", ok.replace(" 🔥", "")],
    ["emoji_meio", ok.replace("comente QUERO", "comente 💎 QUERO")],
    ["lista", EXAMPLES["O que vem na live"].replaceAll("• ", "- ")],
    ["caixa_alta", ok.replace("Para comprar é simples", "PARA COMPRAR É MUITO SIMPLES MESMO")],
    ["travessao", ok.replace("às 20h, no", "às 20h — no")],
    ["tamanho", "Oi! ✨\n\nCurto demais."],
    ["tamanho", `Oi! ✨\n\n${"Frase de teste com tamanho bom. ".repeat(30)}`.replace(/\. F/g, ".\n\nF")],
    ["primeira_linha", ok.replace("É HOJE! 🔥\n\n", "É HOJE! 🔥\n")],
    ["primeira_linha", ok.replace("É HOJE! 🔥", "É hoje a live mais esperada do ano inteiro para quem ama joias e acessórios 🔥")],
    ["bloco", ok.replace("Live do Brilho às 20h, no Instagram da loja.",
      "Live do Brilho às 20h. No Instagram da loja. Com tudo novo. E com brinde.")],
  ];
  for (const [code, text] of cases) assert(formatProblems(text).includes(code), `${code}: ${JSON.stringify(formatProblems(text))}`);
  // a lista pode ir até 800; sem lista, até 600
  const list = `Bom dia! Lista 👇\n\n${Array.from({ length: 16 }, (_, i) => `• Item ${i + 1} com um detalhe do produto e da cor`).join("\n")}\n\n` +
    "Tudo com desconto só ao vivo.";
  assert([...list].length > 600 && [...list].length <= 800 && formatProblems(list).length === 0, String([...list].length));
});

Deno.test("B18e correção: os canivetes passam a ter 1ª linha com emoji e blocos; travessão, caixa alta, lista e emojis; o link fica", () => {
  const fixed = fixFormat(CANIVETES);
  assertEquals(formatProblems(fixed), []);
  assert(fixed.startsWith("Começou a Semana 3 de ofertas: canivetes! ✨\n\n") && fixed.includes("https://loja.com.br/canivetes"));
  const bad = `PROMOÇÃO DA SEMANA — SÓ HOJE ✨ 🔥 💎 👀\n\nVEJA TUDO AQUI NO LINK DA LOJA E GARANTA JÁ O SEU: ${LIVE}/AbC\n\n` +
    "- Item um\n- Item dois\n\nQualquer dúvida, me chame no privado que eu respondo ainda hoje com calma.";
  const f = fixFormat(bad);
  assertEquals(formatProblems(f), [], f);
  assert(f.includes(`${LIVE}/AbC`) && f.includes("• Item um") && !/[—–]/.test(f), f);
  // no formato, a correção não muda nada que importe para a regra
  assertEquals(formatProblems(fixFormat(EXAMPLES["Regras da live"])), []);
});

Deno.test("B18e pedido: as regras de formato vão nos 2 pedidos à IA, sem travessão", () => {
  assert(CAMPAIGN_SYSTEM_PROMPT.includes(FORMAT_RULES) && PHASE_SYSTEM_PROMPT.includes(FORMAT_RULES));
  assert(CAMPAIGN_SYSTEM_PROMPT.includes("<manual>") && !/[—–]/.test(CAMPAIGN_SYSTEM_PROMPT + PHASE_SYSTEM_PROMPT));
});

// o lançamento: a fase do dia da live com 1 grupo, manual v2, grupo e live no mesmo dia (1 chamada só)
const V2 = {
  janela: { inicio: "09:00", fim: "21:30" },
  fases: {
    aquecimento: { mensagens: 0, enquetes_min: 0 },
    antes_da_live: { mensagens: 0, enquetes_min: 0 },
    dia_da_live: { mensagens: 2, enquetes_min: 0 },
    oferta: { mensagens: 1, enquetes_min: 0 },
  },
  antes_da_live_dias: 1,
  contagem_min: [60],
  marcar_todos_max: 1,
  max_por_dia: 0,
};
const ctx = launchCtx(planInput({
  group_ids: ["00000000-0000-4000-8000-000000000001"], media: [], group_created_on: "2026-11-15",
  live_at: "2026-11-15T20:00", live_url: LIVE, offer_url: null, offer_ends_at: "2026-11-16T21:00", tone: "direto",
  timezone: "America/Recife",
})!, manualParams(V2)!, "2026-11-15");
const t = (hora: string | null, papel: string, texto: string, marco: number | null = null) => ({
  dia: "2026-11-15", hora, papel, tipo: "text", texto, pergunta: null, opcoes: null, multipla: false, marcar_todos: false,
  midia: null, marco_min: marco,
});

Deno.test("B18e lançamento: a 1ª chamada recusa o texto fora do formato (com os problemas); a nova chamada corrige", () => {
  const call = nextCall(ctx, {})!;
  assertEquals([call.phase, call.count], ["dia_da_live", 2]);
  const lembrete = `Ative o lembrete da live: ${LIVE}. ${CANIVETES.replace(" pelo link: https://loja.com.br/canivetes", ".")}`;
  const contagem = "Falta 1 hora para a live ⏰\n\nSalva o link e chama quem ainda não viu: as condições valem só durante a " +
    "transmissão de hoje.";
  const steps = [t("10:00", "link_live", lembrete), t(null, "contagem", contagem, 60)];
  const r = validatePhaseSteps({ steps }, ctx, {}, call);
  // a mensagem recusada não conta: falta também o link_live
  assert(!r.ok && r.code === "estilo" && r.errors.length === 2 && r.errors[1] === "faltou a mensagem link_live",
    JSON.stringify(r));
  assert(!r.ok && r.errors[0].startsWith("mensagem 1: fora do formato do manual: a primeira linha"), JSON.stringify(r));
  const fixed = validatePhaseSteps({ steps }, ctx, {}, call, true);
  assert(fixed.ok, JSON.stringify(fixed));
  if (!fixed.ok) return;
  assertEquals(formatProblems(fixed.steps[0].body!), []);
  assert(fixed.steps[0].body!.includes(LIVE) && fixed.steps[0].body!.includes("lembrete"));
  // a contagem no formato não muda
  assertEquals(fixed.steps[1].body, contagem);
});

// ---- B18f: legenda de foto e vídeo, corte por tamanho e a curta aceita
const CAPTION = "Olha o brilho dessa peça na luz\n\nÉ uma das peças da live, com acabamento em prata e pedra natural.\n\n" +
  "Comente QUERO e o código B3 para garantir a sua.";
const block = (i: number) => `Bloco ${i} com uma frase de apoio sobre a peça da live. E mais uma frase curta aqui.`;

Deno.test("B18f legenda: a mesma checagem com 0 a 3 emojis (a 1ª linha sem emoji vale)", () => {
  assertEquals(formatProblems(CAPTION, { minEmoji: 0 }), []);
  // como texto (de 1 a 3 emojis), a mesma legenda não passa
  assertEquals(formatProblems(CAPTION), ["primeira_linha", "emoji"]);
  assert(formatProblems(`${CAPTION} ✨🔥💎👀`, { minEmoji: 0 }).includes("emoji"));
  assert(formatProblems(CAPTION.replaceAll("\n\n", " "), { minEmoji: 0 }).includes("primeira_linha"));
  assert(formatProblems(CAPTION.replace("prata", "prata — e"), { minEmoji: 0 }).includes("travessao"));
  // a correção da legenda não põe emoji
  const fixed = fixFormat("Olha o brilho dessa peça na luz. É uma das peças da live, com acabamento em prata e pedra " +
    "natural. Comente QUERO e o código B3 para garantir a sua.", { minEmoji: 0 });
  assertEquals([formatProblems(fixed, { minEmoji: 0 }), fixed.includes("✨")], [[], false]);
  assert(FORMAT_RULES.includes("legenda de foto ou vídeo: o mesmo formato, com 0 a 3 emojis"));
});

Deno.test("B18f corte: acima do limite, sai o último bloco; se ele tem o link, sai o bloco antes dele", () => {
  const head = "Novidade na loja ✨";
  // sem link: corta no fim de um bloco, do fim para o começo
  const plain = [head, ...Array.from({ length: 8 }, (_, i) => block(i + 1))];
  const cut = fitSize(plain);
  assert([...cut.join("\n\n")].length <= 600 && cut.length < plain.length, String([...cut.join("\n\n")].length));
  assertEquals(cut, plain.slice(0, cut.length));
  // o link no último bloco fica: saem os blocos antes dele
  const withLink = [head, ...Array.from({ length: 8 }, (_, i) => block(i + 1)), `Veja tudo: ${LIVE}`];
  const kept = fitSize(withLink);
  assert([...kept.join("\n\n")].length <= 600, String([...kept.join("\n\n")].length));
  assertEquals([kept[0], kept.at(-1)], [head, `Veja tudo: ${LIVE}`]);
  assertEquals(kept.slice(0, -1), withLink.slice(0, kept.length - 1));
  // só a 1ª linha e o bloco do link: nada sai (a 1ª linha nunca sai), mesmo acima do limite
  const onlyLink = [head, `${"Texto longo antes do link. ".repeat(30)}${LIVE}`];
  assertEquals(fitSize(onlyLink), onlyLink);
  // com lista, até 800
  const list = [head, block(1), Array.from({ length: 14 }, (_, i) => `• Item ${i + 1} com detalhe`).join("\n"),
    ...Array.from({ length: 6 }, (_, i) => block(i + 2))];
  const listCut = fitSize(list);
  const n = [...listCut.join("\n\n")].length;
  assert(n > 600 && n <= 800, String(n));
  // pela correção inteira: no formato, com o link
  const long = `${head}\n\n${withLink.slice(1).join("\n\n")}`;
  const f = fixFormat(long);
  assertEquals(formatProblems(f), []);
  assert(f.endsWith(`Veja tudo: ${LIVE}`), f);
  // curta: a correção não inventa texto (fica curta; na 2ª saída é aceita)
  const short = "Oi! ✨\n\nCurto demais.";
  assertEquals([fixFormat(short), formatProblems(fixFormat(short))], [short, ["tamanho"]]);
});

// o lançamento com foto: a fase do dia da live com a mídia m1 (imagem)
const ctxM = launchCtx(planInput({
  group_ids: ["00000000-0000-4000-8000-000000000001"], group_created_on: "2026-11-15",
  media: [{ asset_id: "00000000-0000-4000-8000-0000000000aa", kind: "image", description: "Foto da peça" }],
  live_at: "2026-11-15T20:00", live_url: LIVE, offer_url: null, offer_ends_at: "2026-11-16T21:00", tone: "direto",
  timezone: "America/Recife",
})!, manualParams(V2)!, "2026-11-15");
const CONTAGEM = "Falta 1 hora para a live ⏰\n\nSalva o link e chama quem ainda não viu: as condições valem só durante a " +
  "transmissão de hoje.";

Deno.test("B18f lançamento: legenda fora do formato recusada na 1ª chamada e corrigida na nova; curta aceita na nova", () => {
  const call = nextCall(ctxM, {})!;
  const img = (texto: string) => ({ ...t("12:00", "link_live", texto), tipo: "image", midia: "m1" });
  const flat = `Olha o brilho dessa peça na luz que eu separei para a live de hoje. Ative o lembrete: ${LIVE}. ` +
    "Ela abre a live às 20h com condição especial. Vai ser rápido e as peças são poucas.";
  const steps = [img(flat), t(null, "contagem", CONTAGEM, 60)];
  const r = validatePhaseSteps({ steps }, ctxM, {}, call);
  assert(!r.ok && r.code === "estilo" && r.errors[0].startsWith("mensagem 1: fora do formato do manual"), JSON.stringify(r));
  const ok = validatePhaseSteps({ steps }, ctxM, {}, call, true);
  assert(ok.ok, JSON.stringify(ok));
  if (!ok.ok) return;
  assertEquals(formatProblems(ok.steps[0].body!, { minEmoji: 0 }), []);
  assert(!ok.steps[0].body!.includes("✨") && ok.steps[0].body!.includes(LIVE));
  // legenda no formato e sem emoji passa já na 1ª
  const good = `Olha o brilho dessa peça na luz\n\nÉ a peça que abre a live, com acabamento em prata.\n\nAtive o lembrete: ${LIVE}`;
  assert(validatePhaseSteps({ steps: [img(good), t(null, "contagem", CONTAGEM, 60)] }, ctxM, {}, call).ok);
  // curta: recusada na 1ª, aceita como está na nova
  const short = `Live hoje ✨\n\nAtive o lembrete: ${LIVE}`;
  const s1 = [t("10:00", "link_live", short), t(null, "contagem", CONTAGEM, 60)];
  assert(!validatePhaseSteps({ steps: s1 }, ctxM, {}, call).ok);
  const s2 = validatePhaseSteps({ steps: s1 }, ctxM, {}, call, true);
  assert(s2.ok && s2.steps[0].body === short, JSON.stringify(s2));
});

Deno.test("B18f lançamento: o corte que tiraria a palavra lembrete do link_live não vale (fica o texto da IA)", () => {
  const call = nextCall(ctxM, {})!;
  const long = ["Live hoje às 20h ✨", ...Array.from({ length: 6 }, (_, i) => block(i + 1)),
    "Ative o lembrete agora mesmo para não perder.", `Link da live: ${LIVE}`].join("\n\n");
  assert([...long].length > 600 && formatProblems(long).includes("tamanho"));
  const r = validatePhaseSteps({ steps: [t("10:00", "link_live", long), t(null, "contagem", CONTAGEM, 60)] }, ctxM, {},
    call, true);
  assert(r.ok, JSON.stringify(r));
  if (!r.ok) return;
  // o corte tiraria o bloco do lembrete (o mais perto antes do link): fica o texto como veio
  assertEquals(r.steps[0].body, long);
});
