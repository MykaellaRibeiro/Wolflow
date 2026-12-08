import { assertEquals } from "jsr:@std/assert@1";
import { type IncomingEvent, matchTriggers, normalizeText, type TriggerCandidate } from "./flow-matcher.ts";

const POST = "17900000000000001";
const OUTRO_POST = "17900000000000002";

// id uuid a partir de um rótulo curto (até 16 caracteres ASCII), na mesma ordem do rótulo
function uid(label: string): string {
  const hex = [...label].map((c) => c.charCodeAt(0).toString(16).padStart(2, "0")).join("").padEnd(32, "0");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

function label(id: string): string {
  const hex = id.replaceAll("-", "");
  let out = "";
  for (let i = 0; i < hex.length && hex.slice(i, i + 2) !== "00"; i += 2) {
    out += String.fromCharCode(parseInt(hex.slice(i, i + 2), 16));
  }
  return out;
}

// com media_id e sem post_mode: specific, como o publish grava
function trigger(name: string, over: Partial<TriggerCandidate> = {}): TriggerCandidate {
  return {
    id: uid(name),
    kind: "ig_comment",
    media_id: null,
    post_mode: over.media_id === undefined || over.media_id === null ? "any" : "specific",
    bound_media_id: null,
    keywords: ["quero"],
    match_mode: "contains",
    created_at: "2026-09-25T12:00:00Z",
    ...over,
  };
}

const comment = (text: string, media_id = POST): IncomingEvent => ({ type: "comment", text, media_id });
const dm = (text: string): IncomingEvent => ({ type: "dm", text });
const ids = (event: IncomingEvent, triggers: TriggerCandidate[]) =>
  matchTriggers(event, triggers).map((t) => label(t.id));

Deno.test("normalizeText: caixa, acento, pontuação e emoji", () => {
  assertEquals(normalizeText("QUERO o Link!!!"), "quero o link");
  assertEquals(normalizeText("Promoção de São João"), "promocao de sao joao");
  assertEquals(normalizeText("quero🔥🔥 o link😍"), "quero o link");
  assertEquals(normalizeText("  eu...   quero,,, \n o\tlink  "), "eu quero o link");
  assertEquals(normalizeText("🙏❤️"), "");
  assertEquals(normalizeText(""), "");
});

// comentários e DMs como chegam no Instagram: [texto, casa "quero" em contains?]
const REAIS: [string, boolean][] = [
  ["Quero o link!", true],
  ["QUERO", true],
  ["quero!!! 😍😍", true],
  ["Eu quero muito saber o preço", true],
  ["quero🔥", true],
  ["@maria.silva quero", true],
  ["Quéro", true],
  ["queroooo", false],
  ["requero", false],
  ["queria saber mais", false],
  ["Qual o valor?", false],
  ["😍😍😍", false],
  ["", false],
  ["quero-quero é um pássaro", true],
  ["#quero", true],
];

Deno.test("contains: comentários reais com caixa, acento, pontuação, emoji e palavra dentro de outra", () => {
  const t = [trigger("t1")];
  for (const [text, expected] of REAIS) {
    assertEquals(ids(comment(text), t).length === 1, expected, text);
  }
});

Deno.test("contains: frase de várias palavras só casa como sequência inteira", () => {
  const t = [trigger("t1", { keywords: ["quero link"] })];
  assertEquals(ids(comment("eu quero link agora"), t), ["t1"]);
  assertEquals(ids(comment("Quero, LINK!"), t), ["t1"]);
  assertEquals(ids(comment("quero o link"), t), []);
  assertEquals(ids(comment("quero linkedin"), t), []);
});

Deno.test("exact: com e sem pontuação", () => {
  const t = [trigger("t1", { keywords: ["Eu quero!"], match_mode: "exact" })];
  assertEquals(ids(comment("eu quero"), t), ["t1"]);
  assertEquals(ids(comment("EU QUERO!!! 🔥"), t), ["t1"]);
  assertEquals(ids(comment("eu quero o link"), t), []);
  assertEquals(ids(comment("quero"), t), []);
});

Deno.test("any: casa sempre, inclusive texto vazio", () => {
  const t = [trigger("t1", { keywords: [], match_mode: "any" })];
  assertEquals(ids(comment(""), t), ["t1"]);
  assertEquals(ids(comment("🔥"), t), ["t1"]);
  assertEquals(ids(dm(""), [trigger("t2", { kind: "ig_dm_keyword", keywords: [], match_mode: "any" })]), ["t2"]);
});

Deno.test("post específico x qualquer post", () => {
  const especifico = trigger("esp", { media_id: POST });
  const qualquer = trigger("qualquer");
  assertEquals(ids(comment("quero", POST), [especifico, qualquer]), ["esp", "qualquer"]);
  assertEquals(ids(comment("quero", OUTRO_POST), [especifico, qualquer]), ["qualquer"]);
});

Deno.test("próximo post: sem vínculo casa em qualquer post; vinculado vale como post específico", () => {
  const armado = trigger("next", { post_mode: "next" });
  assertEquals(ids(comment("quero", POST), [armado]), ["next"]);
  assertEquals(ids(comment("nada", POST), [armado]), []);
  const vinculado = trigger("next-v", { post_mode: "next", bound_media_id: POST });
  assertEquals(ids(comment("quero", POST), [vinculado]), ["next-v"]);
  assertEquals(ids(comment("quero", OUTRO_POST), [vinculado]), []);
});

Deno.test("prioridade por post: específico e vinculado, depois next sem vínculo, depois qualquer post", () => {
  const qualquer = trigger("qualquer", { keywords: ["quero"], match_mode: "exact", created_at: "2019-01-01T00:00:00Z" });
  const armado = trigger("next", { post_mode: "next", created_at: "2020-01-01T00:00:00Z" });
  const vinculado = trigger("next-v", { post_mode: "next", bound_media_id: POST, keywords: [], match_mode: "any" });
  const especifico = trigger("esp", { media_id: POST, created_at: "2021-01-01T00:00:00Z" });
  const all = [qualquer, armado, vinculado, especifico];
  // entre os dois do post decide o modo (contains antes de any)
  assertEquals(ids(comment("quero", POST), all), ["esp", "next-v", "next", "qualquer"]);
  assertEquals(ids(comment("quero", OUTRO_POST), all), ["next", "qualquer"]);
});

Deno.test("post_mode: combinações fora dos checks de flow_triggers são ignoradas", () => {
  const ruins = [
    trigger("sem-modo", { post_mode: undefined }),
    trigger("modo", { post_mode: "novo" as TriggerCandidate["post_mode"] }),
    trigger("any-media", { post_mode: "any", media_id: POST }),
    trigger("any-bound", { post_mode: "any", bound_media_id: POST }),
    trigger("esp-sem", { post_mode: "specific" }),
    trigger("esp-bound", { media_id: POST, bound_media_id: POST }),
    trigger("next-media", { post_mode: "next", media_id: POST }),
    trigger("next-bound", { post_mode: "next", bound_media_id: "post com espaço" }),
    { ...trigger("sem-bound"), bound_media_id: undefined } as unknown as TriggerCandidate,
  ];
  assertEquals(ids(comment("quero", POST), [...ruins, trigger("ok")]), ["ok"]);
  assertEquals(ids(dm("quero"), [trigger("next-dm", { post_mode: "next", kind: "ig_dm_keyword" })]), []);
});

Deno.test("comment não casa gatilho de DM e DM não casa gatilho de comentário", () => {
  const deComentario = trigger("c1");
  const deDm = trigger("d1", { kind: "ig_dm_keyword" });
  assertEquals(ids(comment("quero"), [deComentario, deDm]), ["c1"]);
  assertEquals(ids(dm("Oi, quero o link"), [deComentario, deDm]), ["d1"]);
  // DM não tem post: gatilho com media_id nunca casa DM
  assertEquals(ids(dm("quero"), [trigger("d2", { kind: "ig_dm_keyword", media_id: POST })]), []);
});

Deno.test("prioridade entre 3 gatilhos que casam: post, depois modo, depois data", () => {
  const anyEspecifico = trigger("any-esp", { media_id: POST, keywords: [], match_mode: "any" });
  const exactQualquer = trigger("exact-q", { keywords: ["quero"], match_mode: "exact" });
  const containsQualquer = trigger("contains-q", { created_at: "2020-01-01T00:00:00Z" });
  const anyQualquer = trigger("any-q", { keywords: [], match_mode: "any", created_at: "2019-01-01T00:00:00Z" });
  const all = [anyQualquer, containsQualquer, exactQualquer, anyEspecifico];
  assertEquals(ids(comment("Quero!"), all), ["any-esp", "exact-q", "contains-q", "any-q"]);
});

Deno.test("empate: created_at mais antigo primeiro, depois id", () => {
  const novo = trigger("a", { created_at: "2026-09-25T12:00:01.500000+00:00" });
  const antigo = trigger("z", { created_at: "2026-09-25T12:00:00.100000+00:00" });
  const mesmaData = trigger("b", { created_at: "2026-09-25T12:00:01.500000+00:00" });
  assertEquals(ids(comment("quero"), [mesmaData, novo, antigo]), ["z", "a", "b"]);
});

Deno.test("keyword que vira vazia depois de normalizar é ignorada", () => {
  const soEmoji = trigger("t1", { keywords: ["🔥", "!!!", "  "] });
  assertEquals(ids(comment("🔥 !!!"), [soEmoji]), []);
  assertEquals(ids(comment(""), [trigger("t2", { keywords: ["🔥"], match_mode: "exact" })]), []);
  assertEquals(ids(comment("quero"), [trigger("t3", { keywords: ["🔥", "quero"] })]), ["t3"]);
});

Deno.test("texto gigante: só os primeiros 2200 caracteres contam", () => {
  const t = [trigger("t1", { keywords: ["link"] })];
  const pad = "😍".repeat(2195);
  // "link" termina no caractere 2200
  assertEquals(ids(comment(`${pad} link`), t), ["t1"]);
  // "link" começa depois do 2200
  assertEquals(ids(comment(`${pad}      link`), t), []);
  assertEquals(ids(comment("a ".repeat(500_000) + "link"), t), []);
});

Deno.test("gatilho malformado é ignorado sozinho: os outros do mesmo evento casam", () => {
  const meio = { ...trigger("t2"), keywords: null } as unknown as TriggerCandidate;
  assertEquals(ids(comment("quero"), [trigger("t1"), meio, trigger("t3")]), ["t1", "t3"]);

  const outros = [
    { ...trigger("modo"), match_mode: "regex" },
    { ...trigger("tipo"), created_at: 123 },
    { ...trigger("kw"), keywords: ["quero", 1] },
    { ...trigger("media"), media_id: 179 },
    null,
  ] as unknown as TriggerCandidate[];
  assertEquals(ids(comment("quero"), [...outros, trigger("ok")]), ["ok"]);
});

Deno.test("evento malformado devolve lista vazia", () => {
  const any = [trigger("t1", { keywords: [], match_mode: "any" })];
  const events = [
    { type: "comment", text: 123, media_id: POST },
    { type: "comment", text: "x" },
    { type: "x", text: "" },
  ];
  for (const event of events) {
    assertEquals(matchTriggers(event as unknown as IncomingEvent, any), [], JSON.stringify(event));
  }
});

Deno.test("Unicode: marcas de outras escritas ficam, acento latino sai", () => {
  // Hindi: दिन (dia) e दान (doação) só diferem na vogal combinante
  assertEquals(normalizeText("दिन"), "दिन");
  assertEquals(ids(comment("दिन"), [trigger("hi", { keywords: ["दान"], match_mode: "exact" })]), []);
  assertEquals(ids(comment("दिन"), [trigger("hi", { keywords: ["दिन"], match_mode: "exact" })]), ["hi"]);
  // Tamil: நன்றி (obrigado) com virama e vogal combinante
  assertEquals(normalizeText("நன்றி!"), "நன்றி");
  assertEquals(ids(comment("நன்றி சகோ 🙏"), [trigger("ta", { keywords: ["நன்றி"] })]), ["ta"]);
  assertEquals(ids(comment("நனற"), [trigger("ta", { keywords: ["நன்றி"] })]), []);
  // latino continua sem acento
  assertEquals(normalizeText("Ação"), "acao");
  assertEquals(ids(comment("Ação!"), [trigger("pt", { keywords: ["acao"], match_mode: "exact" })]), ["pt"]);
  assertEquals(normalizeText("1️⃣ ❤️"), "1");
});

Deno.test("desempate por created_at respeita os microssegundos", () => {
  const depois = trigger("a", { created_at: "2026-09-25 12:00:00.100999+00" });
  const antes = trigger("b", { created_at: "2026-09-25T12:00:00.100001Z" });
  assertEquals(ids(comment("quero"), [depois, antes]), ["b", "a"]);
  // fração curta completa com zeros: .1 = .100000
  const curta = trigger("c", { created_at: "2026-09-25T12:00:00.1+0000" });
  assertEquals(ids(comment("quero"), [depois, antes, curta]), ["c", "b", "a"]);
});

Deno.test("created_at inválido, id vazio e any com keywords são ignorados sem derrubar os outros", () => {
  const ruins = [
    trigger("data", { created_at: "invalida" }),
    trigger("fuso", { created_at: "2026-09-25T12:00:00-03:00" }),
    trigger("vazio", { id: "" }),
    trigger("longo", { id: "x".repeat(129) }),
    trigger("any-kw", { match_mode: "any", keywords: ["quero"] }),
    trigger("sem-kw", { keywords: [] }),
    trigger("kw-longa", { keywords: ["q".repeat(51)] }),
    trigger("media", { media_id: "post com espaço" }),
  ];
  assertEquals(ids(comment("quero"), [...ruins, trigger("ok")]), ["ok"]);
});

Deno.test("id não uuid e data fora do calendário são ignorados sem derrubar os outros", () => {
  const ruins = [
    trigger("espaco", { id: "11111111-1111-4111-8111-11111111111 " }),
    trigger("espaco2", { id: "11111111 1111 4111 8111 111111111111" }),
    trigger("nao-uuid", { id: "gatilho-1" }),
    trigger("99", { created_at: "2026-99-99T99:99:99Z" }),
    trigger("fev30", { created_at: "2026-02-30T12:00:00Z" }),
    trigger("fev29", { created_at: "2026-02-29T12:00:00Z" }),
    trigger("abr31", { created_at: "2026-04-31T12:00:00Z" }),
    trigger("h24", { created_at: "2026-09-25T24:00:00Z" }),
    trigger("mes0", { created_at: "2026-00-10T12:00:00Z" }),
    trigger("seg60", { created_at: "2026-09-25T12:00:60Z" }),
  ];
  const bissexto = trigger("bissexto", { created_at: "2028-02-29T12:00:00Z" });
  const maiusculo = trigger("m", { id: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE", created_at: "2029-01-01T00:00:00Z" });
  const found = matchTriggers(comment("quero"), [...ruins, bissexto, trigger("ok"), maiusculo]).map((t) => t.id);
  assertEquals(found, [uid("ok"), uid("bissexto"), "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"]);
});

Deno.test("texto de 8 MiB e gatilho com 10 mil keywords não travam nem lançam", () => {
  const grande = "quero ".repeat(Math.ceil((8 * 1024 * 1024) / 6));
  const start = performance.now();
  assertEquals(ids(comment(grande), [trigger("t1")]), ["t1"]);
  const muitas = trigger("muitas", { keywords: Array.from({ length: 10_000 }, (_, i) => `palavra${i}`) });
  assertEquals(ids(comment("palavra1"), [muitas, trigger("ok", { keywords: ["palavra1"] })]), ["ok"]);
  const ms = performance.now() - start;
  assertEquals(ms < 500, true, `levou ${ms} ms`);
});

Deno.test("nunca lança com entrada hostil", () => {
  const hostil = [{ id: "x", kind: "ig_comment", media_id: null, keywords: null, match_mode: "contains" }];
  assertEquals(matchTriggers(comment("quero"), hostil as unknown as TriggerCandidate[]), []);
  assertEquals(matchTriggers(null as unknown as IncomingEvent, [trigger("t1")]), []);
  assertEquals(matchTriggers(comment("quero"), null as unknown as TriggerCandidate[]), []);
  assertEquals(normalizeText(undefined as unknown as string), "");
});
