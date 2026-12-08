// deno test --allow-read supabase/functions/mw-email-figma/: conversão do frame do Figma para MJML (B4), com as
// fixtures de resposta da API montadas à mão no repositório (sem rede)
import { assert, assertEquals } from "jsr:@std/assert@1";
import { convertFrame, type FigmaNode, MAX_IMAGES, MAX_NODES, tooManyNodes, withImages } from "./convert.ts";
import { nodeFrom } from "./figma.ts";

const fixture = (name: string) =>
  JSON.parse(Deno.readTextFileSync(new URL(`./fixtures/figma/${name}.json`, import.meta.url))) as unknown;
const frame = (name: string) => nodeFrom(fixture(name), "1:2") as FigmaNode;

Deno.test("frame válido: seções, colunas, texto, imagem, botão https e as camadas que viram imagem com o motivo", () => {
  const r = convertFrame(frame("frame-ok"));
  if (!r.ok) throw new Error(r.reason);
  assertEquals(r.name, "email/Boas-vindas");
  assert(r.mjml.startsWith('<mjml><mj-body width="600px">') && r.mjml.endsWith("</mj-body></mjml>"), r.mjml);
  // texto escapado, com a variável e o estilo
  // B4f: cada item e seção com o padding explícito (aqui 0: o frame não tem padding nem itemSpacing); B4f2: forma curta
  const pad0 = ' padding="0"';
  assert(r.mjml.includes(
    `<mj-text font-size="24px" font-weight="700" align="center" line-height="32px" color="#336699"${pad0}>` +
      "Olá {{first_name}} &amp; &lt;bem-vindo&gt;</mj-text>",
  ), r.mjml);
  // seção vertical com o texto e a imagem
  assert(r.mjml.includes(`<mj-section${pad0}><mj-column><mj-text font-size="24px"`), r.mjml);
  assert(r.mjml.includes(`<mj-image src="__MWIMG_0__" alt="Foto"${pad0} />`), r.mjml);
  // linha horizontal com 2 colunas
  assert(r.mjml.includes(
    `<mj-section${pad0}><mj-column vertical-align="top"><mj-text font-size="14px"${pad0}>Coluna A</mj-text></mj-column>` +
      `<mj-column vertical-align="top"><mj-text font-size="14px"${pad0}>Coluna B</mj-text></mj-column></mj-section>`,
  ), r.mjml);
  // botão com link https literal e o rótulo do texto filho
  assert(r.mjml.includes(
    `<mj-button href="https://wolfgestao.com/oferta?x=1&amp;y=2" background-color="#ff0000"${pad0}>Quero &lt;já&gt;</mj-button>`,
  ), r.mjml);
  // camada fora da convenção vira imagem; B26b: botão com variável no link vira botão com "#" (a B26a avisa "Botão sem
  // link" e a dona põe o link)
  assert(r.mjml.includes(`<mj-image src="__MWIMG_1__" alt="Logo vetor"${pad0} />`), r.mjml);
  assert(r.mjml.includes(`<mj-button href="#"${pad0}>Carrinho</mj-button>`), r.mjml);
  assertEquals(r.mjml.includes("não aparece"), false);
  assertEquals(r.images, ["1:5", "1:13"]);
  assertEquals(r.fallback, [{ id: "1:13", nome: "Logo vetor", motivo: "camada fora da convenção" }]);
});

Deno.test("nome: o do frame como está (sem exigir email/), aparado, sem quebras de linha, até 120; vazio vira Sem nome", () => {
  const base = frame("frame-nome");
  const named = (name: string) => {
    const r = convertFrame({ ...base, name });
    if (!r.ok) throw new Error(r.reason);
    return r.name;
  };
  assertEquals(named("Boas-vindas"), "Boas-vindas");
  assertEquals(named("email/Promo"), "email/Promo");
  assertEquals(named("  Linha 1\nLinha 2\r\nLinha 3  "), "Linha 1 Linha 2 Linha 3");
  assertEquals(named("x".repeat(200)), "x".repeat(120));
  assertEquals(named(`${"é".repeat(119)}🙂🙂`), `${"é".repeat(119)}🙂`);
  for (const empty of ["", "   ", "\n\r\n"]) assertEquals(named(empty), "Sem nome", JSON.stringify(empty));
});

Deno.test("largura: de 480 a 800 px (arredondada) passa e o MJML usa a largura do frame; fora disso, width", () => {
  const base = frame("frame-nome");
  const sized = (width: number) => ({ ...base, absoluteBoundingBox: { x: 0, y: 0, width, height: 1 } });
  for (const [width, used] of [[480, 480], [600, 600], [640, 640], [800, 800], [640.4, 640], [479.6, 480]]) {
    const r = convertFrame(sized(width));
    if (!r.ok) throw new Error(`${width}: ${r.reason}`);
    assert(r.mjml.startsWith(`<mjml><mj-body width="${used}px">`), r.mjml);
  }
  for (const width of [479, 801, 800.6, 0]) assertEquals(convertFrame(sized(width)), { ok: false, reason: "width" }, String(width));
  assertEquals(convertFrame(frame("frame-largura")), { ok: false, reason: "width" });
  assertEquals(convertFrame({ ...base, absoluteBoundingBox: undefined }), { ok: false, reason: "width" });
});

Deno.test("tipo da raiz: FRAME, COMPONENT e INSTANCE passam; GROUP, SECTION, CANVAS e outros dão frame_type", () => {
  const base = frame("frame-nome");
  for (const type of ["FRAME", "COMPONENT", "INSTANCE"]) assert(convertFrame({ ...base, type }).ok, type);
  for (const type of ["GROUP", "SECTION", "CANVAS", "COMPONENT_SET", "RECTANGLE"]) {
    assertEquals(convertFrame({ ...base, type }), { ok: false, reason: "frame_type" }, type);
  }
  // o tipo vem antes da largura
  assertEquals(convertFrame({ ...base, type: "GROUP", absoluteBoundingBox: { x: 0, y: 0, width: 9, height: 1 } }),
    { ok: false, reason: "frame_type" });
});

Deno.test("B26b colunas: linha só de textos até 4 colunas; a 5ª vira imagem; linha com frames continua com até 3", () => {
  // 4 textos: 4 colunas, nenhum em imagem (decisão de 12/11)
  const r = convertFrame(frame("frame-colunas"));
  if (!r.ok) throw new Error(r.reason);
  assertEquals((r.mjml.match(/<mj-column[ >]/g) ?? []).length, 4);
  assert(r.mjml.includes("três</mj-text>") && r.mjml.includes("quatro</mj-text>"), r.mjml);
  assertEquals([r.fallback, r.images], [[], []]);
  // 5 textos: 4 colunas e o 5º em imagem, com o motivo
  const five = structuredClone(frame("frame-colunas"));
  const row = five.children![0];
  row.children!.push({ ...structuredClone(row.children![3]), id: "2:6", name: "C5", characters: "cinco" });
  const r5 = convertFrame(five);
  if (!r5.ok) throw new Error(r5.reason);
  assertEquals((r5.mjml.match(/<mj-column[ >]/g) ?? []).length, 5);
  assert(r5.mjml.includes("quatro</mj-text>") && !r5.mjml.includes("cinco"), r5.mjml);
  assertEquals(r5.fallback, [{ id: "2:6", nome: "C5", motivo: "coluna além da 4ª" }]);
  // 4 frames: 3 colunas e o 4º em imagem
  const frames = structuredClone(frame("frame-colunas"));
  frames.children![0].children = frames.children![0].children!.map((t, i) => ({
    id: `9:${i}`, name: `F${i + 1}`, type: "FRAME", layoutMode: "VERTICAL", children: [t],
  }));
  const rf = convertFrame(frames);
  if (!rf.ok) throw new Error(rf.reason);
  assertEquals((rf.mjml.match(/<mj-column[ >]/g) ?? []).length, 4);
  assert(rf.mjml.includes("três</mj-text>") && !rf.mjml.includes("quatro"), rf.mjml);
  assertEquals(rf.fallback, [{ id: "9:3", nome: "F4", motivo: "coluna além da 3ª" }]);
});

Deno.test("teto de 40 imagens: 40 passam, 41 recusam", () => {
  const rect = (i: number): FigmaNode => ({ id: `9:${i}`, name: `F${i}`, type: "RECTANGLE", fills: [{ type: "IMAGE" }] });
  const make = (n: number): FigmaNode => ({
    id: "1:2",
    name: "email/Muitas",
    type: "FRAME",
    absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 10 },
    children: [{ id: "8:1", name: "S", type: "FRAME", layoutMode: "VERTICAL", children: [...Array(n).keys()].map(rect) }],
  });
  assertEquals(MAX_IMAGES, 40);
  const ok = convertFrame(make(40));
  assert(ok.ok && ok.images.length === 40);
  assertEquals(convertFrame(make(41)), { ok: false, reason: "too_many_images" });
});

Deno.test("B26b botão: botao ou button no nome; só https literal vira o link; http, javascript, variável, vazio ou com espaço viram \"#\"", () => {
  for (const name of ["botao | https://x.com/a", "Button | https://x.com/a", "button"]) {
    const r = convertFrame({
      id: "1:2",
      name: "email/B",
      type: "FRAME",
      absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 10 },
      children: [{ id: "3:1", name, type: "FRAME", children: [] }],
    });
    assert(r.ok && r.mjml.includes(`<mj-button href="${name.includes("https") ? "https://x.com/a" : "#"}"`), name);
    assert(r.ok && r.fallback.length === 0, name);
  }
  for (const link of ["http://x.com", "javascript:alert(1)", "{{cart_url}}", "", "https://x.com/a b", "https://"]) {
    const r = convertFrame({
      id: "1:2",
      name: "email/B",
      type: "FRAME",
      absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 10 },
      children: [{ id: "3:1", name: `botao | ${link}`, type: "FRAME", children: [] }],
    });
    assert(r.ok && r.mjml.includes('<mj-button href="#"') && !r.mjml.includes("javascript") && r.fallback.length === 0, link);
  }
});

Deno.test("withImages troca cada marcador pela URL do bucket, escapada", () => {
  const out = withImages('<mj-image src="__MWIMG_0__" /><mj-image src="__MWIMG_1__" />', [
    "https://b.supabase.co/storage/v1/object/public/mw-email-assets/a.png",
    'https://b.supabase.co/x"y.png',
  ]);
  assertEquals(
    out,
    '<mj-image src="https://b.supabase.co/storage/v1/object/public/mw-email-assets/a.png" />' +
      '<mj-image src="https://b.supabase.co/x&quot;y.png" />',
  );
});

Deno.test("auditoria 15/11: a 41ª imagem interrompe a conversão; as camadas depois dela nem são lidas", () => {
  let reads = 0;
  const rect = (i: number, counted: boolean): FigmaNode => {
    const n: FigmaNode = { id: `9:${i}`, name: `F${i}`, type: "RECTANGLE" };
    Object.defineProperty(n, "fills", {
      enumerable: true,
      get: () => {
        if (counted) reads++;
        return [{ type: "IMAGE" }];
      },
    });
    return n;
  };
  const r = convertFrame({
    id: "1:2",
    name: "email/Muitas",
    type: "FRAME",
    absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 10 },
    children: [{
      id: "8:1",
      name: "S",
      type: "FRAME",
      layoutMode: "VERTICAL",
      children: [...[...Array(41).keys()].map((i) => rect(i, false)), ...[...Array(20).keys()].map((i) => rect(100 + i, true))],
    }],
  });
  assertEquals(r, { ok: false, reason: "too_many_images" });
  assertEquals(reads, 0);
});

Deno.test("auditoria 15/11: teto de camadas contado antes de converter (5.000 passam, 5.001 recusam), sem recursão", () => {
  assertEquals(MAX_NODES, 5000);
  const make = (total: number): FigmaNode => ({
    id: "1:2",
    name: "email/Camadas",
    type: "FRAME",
    absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 10 },
    // o raiz, a seção e o resto em textos
    children: [{
      id: "8:1",
      name: "S",
      type: "FRAME",
      layoutMode: "VERTICAL",
      children: [...Array(total - 2).keys()].map((i) => ({ id: `9:${i}`, name: "T", type: "TEXT", characters: "a" })),
    }],
  });
  assertEquals(convertFrame(make(5000)).ok, true);
  assertEquals(convertFrame(make(5001)), { ok: false, reason: "too_many_nodes" });
  // invisível conta; profundidade de 100 mil sem estourar a pilha
  let deep: FigmaNode = { id: "0:0", name: "x", type: "FRAME", visible: false };
  for (let i = 1; i < 100_000; i++) deep = { id: `0:${i}`, name: "x", type: "FRAME", visible: false, children: [deep] };
  assertEquals([tooManyNodes(deep), tooManyNodes(deep, 100_000), tooManyNodes(deep, 99_999)], [true, false, true]);
});

Deno.test("auditoria 15/11: hasText da linha uma vez por linha, não por ícone (as leituras do texto não crescem com os ícones)", () => {
  const readsWith = (icons: number) => {
    let reads = 0;
    const text: FigmaNode = { id: "7:1", name: "T", type: "TEXT", absoluteBoundingBox: { x: 0, y: 0, width: 100, height: 20 } };
    Object.defineProperty(text, "characters", { enumerable: true, get: () => (reads++, "Oi") });
    const row: FigmaNode = {
      id: "6:1",
      name: "Linha",
      type: "FRAME",
      layoutMode: "HORIZONTAL",
      children: [
        ...[...Array(icons).keys()].map((i) => ({ id: `5:${i}`, name: "i", type: "VECTOR" })),
        text,
        { id: "4:1", name: "U", type: "TEXT", characters: "Outra" },
      ],
    };
    const r = convertFrame({
      id: "1:2",
      name: "email/Linha",
      type: "FRAME",
      absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 10 },
      children: [row],
    });
    assert(r.ok, JSON.stringify(r));
    return reads;
  };
  assertEquals(readsWith(30), readsWith(1));
});
