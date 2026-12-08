// B26f (14/11, a partir da importação real do 34:1451 da Soluar): botão sem nome de camada e colunas alinhadas.
//   deno test -A supabase/functions/mw-email-figma/convert-b26f.test.ts
import { assert, assertEquals } from "jsr:@std/assert@1";
import { listEditables } from "../mw-email-template/editables.ts";
import { convertFrame, type FigmaNode } from "./convert.ts";
import { diagnosticar } from "./diagnostico.ts";

const gold = { type: "SOLID", color: { r: 0.871, g: 0.737, b: 0.337, a: 1 } };
const cream = { type: "SOLID", color: { r: 0.98, g: 0.976, b: 0.965, a: 1 } };
const white = { type: "SOLID", color: { r: 1, g: 1, b: 1, a: 1 } };
const box = (x: number, y: number, width: number, height: number) => ({ x, y, width, height });
const text = (id: string, characters: string, y = 0, x = 0, w = 80): FigmaNode => ({
  id,
  name: characters.slice(0, 20),
  type: "TEXT",
  characters,
  absoluteBoundingBox: box(x, y, w, 16),
  style: { fontFamily: "Century Gothic", fontSize: 9, fontWeight: 400, lineHeightPx: 15, textAlignHorizontal: "CENTER" },
  fills: [{ type: "SOLID", color: { r: 0.957, g: 0.957, b: 0.957, a: 1 } }],
});
// o "CONFERIR AGORA" do 48-3: frame dourado, auto layout, um texto só
const conferir = (id: string, x: number, y: number): FigmaNode => ({
  id,
  name: "Frame 13",
  type: "FRAME",
  layoutMode: "HORIZONTAL",
  paddingTop: 3,
  paddingRight: 13,
  paddingBottom: 3,
  paddingLeft: 14,
  cornerRadius: 4,
  absoluteBoundingBox: box(x, y, 102, 22),
  fills: [gold],
  children: [text(`${id}t`, "CONFERIR AGORA", y + 3, x + 12)],
});
const frame = (...children: FigmaNode[]): FigmaNode => ({
  id: "1:1",
  name: "email/B26f",
  type: "FRAME",
  layoutMode: "VERTICAL",
  absoluteBoundingBox: box(0, 0, 600, 900),
  fills: [white],
  children,
});
// cartão de produto: imagem, título e o botão dourado, numa coluna com fundo creme e padding próprio
const card = (id: string, x: number, pad: [number, number, number, number]): FigmaNode => ({
  id,
  name: "Frame 17",
  type: "FRAME",
  layoutMode: "HORIZONTAL",
  paddingTop: pad[0],
  paddingRight: pad[1],
  paddingBottom: pad[2],
  paddingLeft: pad[3],
  absoluteBoundingBox: box(x, 100, 300, 387),
  fills: [cream],
  children: [{
    id: `${id}c`,
    name: "Frame 15",
    type: "FRAME",
    layoutMode: "VERTICAL",
    itemSpacing: 25,
    absoluteBoundingBox: box(x + pad[3], 116, 228, 369),
    children: [
      { id: `${id}i`, name: "Rectangle 10", type: "RECTANGLE", absoluteBoundingBox: box(x + pad[3], 116, 228, 296), fills: [{ type: "IMAGE" }] },
      {
        id: `${id}f`,
        name: "Frame 14",
        type: "FRAME",
        layoutMode: "VERTICAL",
        itemSpacing: 8,
        absoluteBoundingBox: box(x + pad[3], 437, 226, 48),
        children: [text(`${id}n`, "PULSEIRA STYLE INFINITO", 437, x + pad[3], 199), conferir(`${id}b`, x + 63, 463)],
      },
    ],
  }],
});
const row = (...cards: FigmaNode[]): FigmaNode => ({
  id: "3:1",
  name: "Frame 19",
  type: "FRAME",
  layoutMode: "HORIZONTAL",
  primaryAxisAlignItems: "SPACE_BETWEEN",
  absoluteBoundingBox: box(0, 100, 600, 387),
  fills: [white],
  children: cards,
} as FigmaNode);
const mjml = (root: FigmaNode) => {
  const c = convertFrame(root);
  if (!c.ok) throw new Error(c.reason);
  return c.mjml;
};

Deno.test("B26f botão sem nome: o CONFERIR AGORA dourado vira mj-button com a cor, o raio, o tamanho e o link pendente", () => {
  const m = mjml(frame(conferir("2:1", 249, 20)));
  assertEquals((m.match(/<mj-button /g) ?? []).length, 1, m);
  const b = /<mj-button [^>]*>CONFERIR AGORA<\/mj-button>/.exec(m)?.[0] ?? "";
  for (const attr of ['href="#"', 'background-color="#debc56"', 'border-radius="4px"', 'width="102px"', 'height="22px"',
    'inner-padding="3px 13px 3px 14px"', 'font-size="9px"', 'color="#f4f4f4"']) {
    assert(b.includes(attr), `${attr} em ${b}`);
  }
  assertEquals(m.includes("container-background-color"), false, m);
  // o aviso "Botão sem link" da edição sem código vale para ele
  const ed = listEditables("blocks", m, "https://x/");
  assertEquals(ed.warnings.filter((w) => w.type === "button_no_link").length, 1);
});

Deno.test("B26f botão sem nome: grupo com retângulo de fundo e um texto; o que não é botão continua texto", () => {
  const group: FigmaNode = {
    id: "2:1",
    name: "Group 4",
    type: "GROUP",
    absoluteBoundingBox: box(200, 20, 120, 30),
    children: [
      { id: "2:2", name: "Rectangle 1", type: "RECTANGLE", absoluteBoundingBox: box(200, 20, 120, 30), fills: [gold], cornerRadius: 15 },
      text("2:3", "COMPRAR", 27, 230, 60),
    ],
  };
  const m = mjml(frame(group));
  assert(/<mj-button [^>]*border-radius="15px"[^>]*>COMPRAR<\/mj-button>/.test(m), m);
  // texto longo (mais de 30), duas linhas, sem fundo ou com 2 textos: não é botão
  const notButtons: FigmaNode[] = [
    { ...conferir("4:1", 0, 0), children: [text("4:2", "ESPECIAL ANIVERSÁRIO DE 15 ANOS SOLUAR, USE O CUPOM")] },
    { ...conferir("5:1", 0, 0), children: [text("5:2", "CONFERIR\nAGORA")] },
    { ...conferir("6:1", 0, 0), fills: [] },
    { ...conferir("7:1", 0, 0), children: [text("7:2", "UM"), text("7:3", "DOIS", 20)] },
    // mais largo que o texto (o cupom ANIVERSARIO15 do 50:306: 227 px para 191 de texto; a coluna com fundo): texto
    { ...conferir("8:1", 0, 0), paddingLeft: 3, paddingRight: 1, absoluteBoundingBox: box(0, 0, 227, 39),
      children: [{ ...text("8:2", "ANIVERSARIO15", 6, 18, 191), absoluteBoundingBox: box(18, 6, 191, 27) }] },
  ];
  for (const n of notButtons) {
    const out = mjml(frame(n));
    assertEquals(out.includes("<mj-button"), false, out);
  }
});

Deno.test("B26f colunas: 2 cartões lado a lado com o mesmo fundo, alinhadas em cima e botões de mesma largura e altura", () => {
  // paddings diferentes nos 2 cartões (como no 48-3: 16,0,3,46 e 16,18,17,26)
  const m = mjml(frame(row(card("2:1", 0, [16, 0, 3, 46]), card("2:2", 300, [16, 18, 17, 26]))));
  const section = /<mj-section[^>]*>(?:(?!<\/mj-section>).)*CONFERIR(?:(?!<\/mj-section>).)*<\/mj-section>/s.exec(m)?.[0] ?? "";
  // o fundo creme vai para a seção (as 2 colunas com a mesma altura de fundo); as colunas sem fundo próprio
  assert(section.startsWith('<mj-section background-color="#faf9f6"'), section);
  const cols = section.match(/<mj-column[^>]*>/g) ?? [];
  assertEquals(cols.length, 2);
  for (const c of cols) {
    assertEquals(c.includes("background-color"), false, c);
    assert(c.includes('vertical-align="top"'), c);
  }
  // botões iguais: mesma largura, altura, raio e padding de dentro; nenhuma faixa dourada pelo padding da coluna
  const buttons = (section.match(/<mj-button [^>]*>/g) ?? []).map((b) =>
    ["width", "height", "border-radius", "inner-padding", "background-color"].map((a) => new RegExp(`\\s${a}="([^"]*)"`).exec(b)?.[1])
  );
  assertEquals(buttons.length, 2);
  assertEquals(buttons[0], buttons[1]);
  assertEquals(buttons[0], ["102px", "22px", "4px", "3px 13px 3px 14px", "#debc56"]);
  assertEquals(section.includes("container-background-color"), false, section);
});

Deno.test("B26f colunas: fundo diferente em cada coluna continua na coluna; a linha dentro de um frame com fundo herda o fundo", () => {
  const other = { ...card("2:2", 300, [16, 18, 17, 26]), fills: [white] };
  const m = mjml(frame(row(card("2:1", 0, [16, 0, 3, 46]), other)));
  assert(m.includes('<mj-column background-color="#faf9f6" vertical-align="top">'), m);
  // o mesmo fundo, mas com espaço entre as colunas (o fundo da linha aparece no meio): o fundo continua em cada coluna
  const narrow = (c: FigmaNode, x: number) => ({ ...c, absoluteBoundingBox: box(x, 100, 280, 387) });
  const gap = mjml(frame(row(narrow(card("2:1", 0, [16, 0, 3, 46]), 0), narrow(card("2:2", 320, [16, 18, 17, 26]), 320))));
  assertEquals((gap.match(/<mj-column background-color="#faf9f6" vertical-align="top">/g) ?? []).length, 2, gap);
  // rodapé do 48-3: frame azul vertical com o logo e, dentro, a linha de 3 colunas sem fundo próprio
  const blue = { type: "SOLID", color: { r: 0.149, g: 0.271, b: 0.373, a: 1 } };
  const footer: FigmaNode = {
    id: "5:1",
    name: "Frame 13",
    type: "FRAME",
    layoutMode: "VERTICAL",
    paddingTop: 35,
    paddingRight: 66,
    paddingBottom: 30,
    paddingLeft: 66,
    absoluteBoundingBox: box(0, 500, 600, 242),
    fills: [blue],
    children: [
      { id: "5:2", name: "logo", type: "RECTANGLE", absoluteBoundingBox: box(258, 535, 83, 41), fills: [{ type: "IMAGE" }] },
      {
        id: "5:3",
        name: "Frame 25",
        type: "FRAME",
        layoutMode: "HORIZONTAL",
        absoluteBoundingBox: box(66, 620, 468, 78),
        children: [text("5:4", "Frete Grátis", 640, 66, 120), text("5:5", "6x sem juros", 640, 246, 120), text("5:6", "Cashback", 640, 426, 108)],
      },
    ],
  };
  const f = mjml(frame(footer));
  const sections = f.match(/<mj-section[^>]*>/g) ?? [];
  assertEquals(sections.length, 2, f);
  for (const s of sections) assert(s.includes('background-color="#26455f"'), `${s} em ${f}`);
});

Deno.test("B26f frame real Soluar (50:306): os 3 CONFERIR AGORA viram botão; a linha do rodapé com o fundo azul", async () => {
  let raw: string;
  try {
    raw = await Deno.readTextFile("C:/mw-previa/b26/QkOmNA-50-306.json");
  } catch {
    return; // fora da máquina com os frames reais (C:/mw-previa/b26)
  }
  const root = JSON.parse(raw) as FigmaNode;
  const m = mjml(root);
  assertEquals((m.match(/<mj-button [^>]*>CONFERIR AGORA<\/mj-button>/g) ?? []).length, 3, m);
  assert(!/container-background-color="#c79c5b"[^>]*>CONFERIR/.test(m), m);
  assert(/<mj-section background-color="#26455f"[^>]*><mj-column[^>]*><mj-image[^>]*alt="Group"/.test(m), m);
  const d = diagnosticar(root);
  assertEquals(d.botoes, 3); // os 3 CONFERIR AGORA; o cupom ANIVERSARIO15, mais largo que o texto, continua texto
  assert(m.includes(">ANIVERSARIO15</mj-text>"), m);
});
