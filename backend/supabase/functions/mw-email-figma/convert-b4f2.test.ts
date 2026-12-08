// deno test --allow-read supabase/functions/mw-email-figma/: correções do Codex na B4f (B4f2): só o nó visualmente
// simples vira texto, faixa ou cartão (o resto continua imagem, como antes da B4f); padding na forma curta. Sem rede
import { assert, assertEquals } from "jsr:@std/assert@1";
import { buildTemplate } from "../mw-email-template/build.ts";
import { MAX_MJML_BYTES } from "../mw-email-template/mjml.ts";
import { convertFrame, type FigmaNode } from "./convert.ts";
import { nodeFrom } from "./figma.ts";

const fixture = (name: string) =>
  JSON.parse(Deno.readTextFileSync(new URL(`./fixtures/figma/${name}.json`, import.meta.url))) as unknown;
const solto = () => nodeFrom(fixture("frame-solto"), "1:2") as FigmaNode;
const conv = (root: FigmaNode) => {
  const r = convertFrame(root);
  if (!r.ok) throw new Error(r.reason);
  return r;
};
const find = (n: FigmaNode, id: string): FigmaNode => {
  if (n.id === id) return n;
  for (const c of n.children ?? []) {
    try {
      return find(c, id);
    } catch { /* segue */ }
  }
  throw new Error(`sem ${id}`);
};
const LAYER = "camada fora da convenção";

Deno.test("B4f2 1 cartão que não é simples continua imagem: texto girado, efeito, máscara, opacidade, cantos", () => {
  const cases: [string, (r: FigmaNode) => void][] = [
    ["texto girado", (r) => find(r, "2:5").rotation = 15],
    ["texto girado pela matriz", (r) => find(r, "2:5").relativeTransform = [[0.97, -0.26, 0], [0.26, 0.97, 0]]],
    ["sombra no cartão", (r) => find(r, "2:3").effects = [{ type: "DROP_SHADOW" }]],
    ["desfoque no texto", (r) => find(r, "2:6").effects = [{ type: "LAYER_BLUR", visible: true }]],
    ["fundo do cartão é máscara", (r) => find(r, "2:4").isMask = true],
    ["cartão mascarado pela faixa", (r) => find(r, "2:2").isMask = true],
    ["texto semitransparente", (r) => find(r, "2:5").opacity = 0.5],
    ["fundo com cantos", (r) => find(r, "2:4").cornerRadius = 12],
    ["fundo com borda", (r) => Object.assign(find(r, "2:4"), { strokes: [{ type: "SOLID", color: { r: 0, g: 0, b: 0 } }], strokeWeight: 1 })],
  ];
  for (const [what, patch] of cases) {
    const root = solto();
    patch(root);
    const r = conv(root);
    assert(r.images.includes("2:3"), `${what}: ${r.images}`);
    assert(r.fallback.some((f) => f.id === "2:3" && f.nome === "Cartão" && f.motivo === LAYER), `${what}: ${JSON.stringify(r.fallback)}`);
    assertEquals(r.mjml.includes("Desconto de 20%"), false, what);
  }
});

Deno.test("B4f2 2 retângulo que não é simples continua imagem: borda, cantos, um canto, giro, opacidade, alfa, degradê", () => {
  const solid = { type: "SOLID", color: { r: 1, g: 0.4, b: 0, a: 1 } };
  const cases: [string, Partial<FigmaNode>][] = [
    ["borda", { strokes: [{ type: "SOLID", color: { r: 0, g: 0, b: 0 } }], strokeWeight: 2 }],
    ["borda só embaixo", {
      strokes: [{ type: "SOLID", color: { r: 0, g: 0, b: 0 } }],
      strokeWeight: 0,
      individualStrokeWeights: { top: 0, right: 0, bottom: 2, left: 0 },
    }],
    ["cantos", { cornerRadius: 4 }],
    ["um canto", { rectangleCornerRadii: [0, 0, 4, 0] }],
    ["giro", { rotation: 45 }],
    ["opacidade", { opacity: 0.5 }],
    ["cor com alfa", { fills: [{ type: "SOLID", color: { r: 1, g: 0.4, b: 0, a: 0.5 } }] }],
    ["preenchimento com opacidade", { fills: [{ ...solid, opacity: 0.4 }] }],
    ["degradê por cima", { fills: [solid, { type: "GRADIENT_LINEAR" }] }],
    ["sombra", { effects: [{ type: "DROP_SHADOW" }] }],
  ];
  for (const [what, patch] of cases) {
    const root = solto();
    Object.assign(find(root, "2:2"), patch);
    const r = conv(root);
    assert(r.images.includes("2:2"), `${what}: ${r.images}`);
    assert(r.fallback.some((f) => f.id === "2:2" && f.nome === "Faixa" && f.motivo === LAYER), `${what}: ${JSON.stringify(r.fallback)}`);
    assertEquals(r.mjml.includes("<mj-spacer"), false, what);
  }
  // o simples com os campos explícitos continua faixa (giro 0, efeito oculto, borda de espessura 0, opacidade 1)
  const root = solto();
  Object.assign(find(root, "2:2"), {
    rotation: 0,
    opacity: 1,
    effects: [{ type: "DROP_SHADOW", visible: false }],
    strokes: [{ type: "SOLID", color: { r: 0, g: 0, b: 0 } }],
    strokeWeight: 0,
    cornerRadius: 0,
    rectangleCornerRadii: [0, 0, 0, 0],
  });
  const r = conv(root);
  assert(r.mjml.includes('<mj-spacer height="8px" container-background-color="#ff6600"'), r.mjml);
  assertEquals(r.images, ["2:7", "2:8"]);
});

Deno.test("B4f2 3 padding curto: centenas de textos cabem no teto do MJML e passam pela montagem do editor", async () => {
  const texts: FigmaNode[] = [...Array(800).keys()].map((i) => ({
    id: `3:${i}`,
    name: `T${i}`,
    type: "TEXT",
    characters: `Linha ${i}`,
    style: { fontSize: 14 },
  }));
  const root: FigmaNode = {
    id: "1:2",
    name: "Muitos textos",
    type: "FRAME",
    layoutMode: "VERTICAL",
    absoluteBoundingBox: { x: 0, y: 0, width: 600, height: 20000 },
    children: [{ id: "2:1", name: "Lista", type: "FRAME", layoutMode: "VERTICAL", children: texts }],
  };
  const m = conv(root).mjml;
  assert(m.includes('<mj-text font-size="14px" padding="0">Linha 0</mj-text>'), m.slice(0, 300));
  const bytes = new TextEncoder().encode(m).byteLength;
  // na B4f, o mesmo frame passava do teto (cada zero escrito por extenso)
  const b4f = new TextEncoder().encode(m.replaceAll(' padding="0"', ' padding="0px 0px 0px 0px"')).byteLength;
  assert(bytes < MAX_MJML_BYTES && b4f > MAX_MJML_BYTES, `${bytes} / ${b4f}`);
  const built = await buildTemplate({ assetBase: "https://isca.supabase.co/x/", customFields: () => Promise.resolve([]) }, "blocks", m);
  assert(!("refusal" in built), JSON.stringify("refusal" in built ? built.refusal : null));
  assert(built.html.includes("Linha 799"));
});

Deno.test("B4f2 4 padding curto: 1, 2 ou 4 valores conforme os lados, e o zero explícito", () => {
  const box = { x: 0, y: 0, width: 600, height: 100 };
  const root = (pad: [number, number, number, number]): FigmaNode => ({
    id: "1:2",
    name: "P",
    type: "FRAME",
    layoutMode: "VERTICAL",
    paddingTop: pad[0],
    paddingRight: pad[1],
    paddingBottom: pad[2],
    paddingLeft: pad[3],
    absoluteBoundingBox: box,
    children: [{ id: "2:1", name: "T", type: "TEXT", characters: "Oi" }],
  });
  const section = (pad: [number, number, number, number]) => /<mj-section( padding="[^"]*")?>/.exec(conv(root(pad)).mjml)?.[1];
  assertEquals(section([0, 0, 0, 0]), ' padding="0"');
  assertEquals(section([8, 8, 8, 8]), ' padding="8px"');
  assertEquals(section([8, 16, 8, 16]), ' padding="8px 16px"');
  assertEquals(section([8, 0, 8, 0]), ' padding="8px 0"');
  assertEquals(section([8, 16, 4, 16]), ' padding="8px 16px 4px 16px"');
  assertEquals(section([8, 0, 0, 0]), ' padding="8px 0 0 0"');
});
