// B26d: formato e escalas de cada imagem exportada do Figma (puro).
import { assertEquals } from "jsr:@std/assert@1";
import type { FigmaNode } from "./convert.ts";
import { exportPlan, layerName, opaqueBackground, scalesFor } from "./export-plan.ts";

const box = (width: number) => ({ x: 0, y: 0, width, height: 100 });
const solid = { type: "SOLID", color: { r: 1, g: 1, b: 1, a: 1 } };
const image = { type: "IMAGE" };
const rect = (o: Partial<FigmaNode> = {}): FigmaNode => ({ id: "2:1", name: "Banner", type: "RECTANGLE", ...o });

Deno.test("B26d fundo opaco: cor ou degradê opaco por baixo de tudo vira JPG; o resto continua PNG", () => {
  // JPG: cor sólida opaca por baixo da imagem; degradê opaco; frame que recorta os filhos
  assertEquals(opaqueBackground(rect({ fills: [solid, image] })), true);
  assertEquals(opaqueBackground(rect({
    fills: [{ type: "GRADIENT_LINEAR", gradientStops: [{ color: { r: 0, g: 0, b: 0, a: 1 } }, { color: { r: 1, g: 1, b: 1 } }] }],
  })), true);
  assertEquals(opaqueBackground({ id: "2:2", name: "C", type: "FRAME", fills: [solid], clipsContent: true,
    children: [rect({ fills: [image] })] }), true);
  // PNG: só imagem (o bitmap pode ter transparência: logo, selo), sem fundo, grupo, transparências e o que sai da borda
  const png: FigmaNode[] = [
    rect({ fills: [image] }),
    rect({ fills: [] }),
    rect({ fills: [image, solid] }),
    rect({ fills: [{ ...solid, opacity: 0.5 }] }),
    rect({ fills: [{ ...solid, color: { r: 1, g: 1, b: 1, a: 0.9 } }] }),
    rect({ fills: [{ ...solid, visible: false }, image] }),
    rect({ fills: [{ type: "GRADIENT_LINEAR", gradientStops: [{ color: { r: 0, g: 0, b: 0, a: 0 } }] }] }),
    rect({ fills: [solid], cornerRadius: 8 }),
    rect({ fills: [solid], rectangleCornerRadii: [0, 0, 4, 0] }),
    rect({ fills: [solid], opacity: 0.8 }),
    rect({ fills: [solid], effects: [{ type: "DROP_SHADOW" }] }),
    rect({ fills: [solid], isMask: true }),
    rect({ fills: [solid], rotation: 0.3 }),
    rect({ fills: [solid], strokes: [solid], strokeWeight: 2 }),
    { id: "2:3", name: "G", type: "GROUP", children: [rect({ fills: [solid] })] },
    // vetor, elipse e texto: a cor cobre só o desenho, o resto da caixa é transparente (o ícone "Vector" do 50-306)
    { id: "2:5", name: "Vector", type: "VECTOR", fills: [solid] },
    { id: "2:6", name: "Bola", type: "ELLIPSE", fills: [solid] },
    { id: "2:7", name: "T", type: "TEXT", characters: "Oi", fills: [solid] },
    { id: "2:4", name: "F", type: "FRAME", fills: [solid], children: [rect({ fills: [image] })] },
  ];
  for (const n of png) assertEquals(opaqueBackground(n), false, JSON.stringify(n));
  // a borda por dentro não sai da camada; sombra desligada não conta
  assertEquals(opaqueBackground(rect({ fills: [solid], strokes: [solid], strokeWeight: 2, strokeAlign: "INSIDE" })), true);
  assertEquals(opaqueBackground(rect({ fills: [solid], effects: [{ type: "DROP_SHADOW", visible: false }] })), true);
});

Deno.test("B26d escalas: até 1200 px de largura (2x de 600), no mínimo 1x, reduzindo até 1", () => {
  assertEquals(scalesFor(rect({ absoluteBoundingBox: box(600) })), [2, 1.5, 1]);
  assertEquals(scalesFor(rect({ absoluteBoundingBox: box(105) })), [2, 1.5, 1]);
  // 800 px: 1,5x = 1200 px; 700 px: 1,71 cai para 1,5 (múltiplo de 0,25 que não passa de 1200)
  assertEquals(scalesFor(rect({ absoluteBoundingBox: box(800) })), [1.5, 1.25, 1]);
  assertEquals(scalesFor(rect({ absoluteBoundingBox: box(700) })), [1.5, 1.25, 1]);
  // 1000 px: 1,2 cai para 1 (1,25 passaria de 1200)
  assertEquals(scalesFor(rect({ absoluteBoundingBox: box(1000) })), [1]);
  assertEquals(scalesFor(rect({ absoluteBoundingBox: box(1400) })), [1]);
  // sem largura, como antes: 2x
  assertEquals(scalesFor(rect()), [2, 1.5, 1]);
  for (const w of [480, 600, 640, 800, 1200]) {
    const s = scalesFor(rect({ absoluteBoundingBox: box(w) }));
    assertEquals(s[0] * w <= 1200 || s[0] === 1, true, String(w));
    assertEquals(s.at(-1), 1);
  }
});

Deno.test("B26g plano: a mesma escala para todas as imagens do mesmo formato (1 GET images por formato)", () => {
  const root: FigmaNode = {
    id: "1:1", name: "email", type: "FRAME", absoluteBoundingBox: box(600),
    children: [
      rect({ id: "2:1", name: "Largo", fills: [image], absoluteBoundingBox: box(800) }),
      rect({ id: "2:2", name: "Selo", fills: [image], absoluteBoundingBox: box(72) }),
      rect({ id: "2:3", name: "Banner", fills: [solid, image], absoluteBoundingBox: box(600) }),
    ],
  };
  assertEquals(exportPlan(root, ["2:1", "2:2", "2:3"], true).map((p) => [p.id, p.format, p.scales]), [
    ["2:1", "png", [1.5, 1.25, 1]],
    ["2:2", "png", [1.5, 1.25, 1]],
    ["2:3", "jpg", [2, 1.5, 1]],
  ]);
});

Deno.test("B26d nome da camada: até 40 caracteres, sem quebra de linha", () => {
  assertEquals(layerName("Banner topo"), "Banner topo");
  assertEquals(layerName("  Linha 1\nLinha\t2  "), "Linha 1 Linha 2");
  assertEquals(layerName("x".repeat(60)), "x".repeat(40));
  assertEquals([...layerName("😀".repeat(50))].length, 40);
  assertEquals(layerName("   "), "sem nome");
});

Deno.test("B26d plano: cada imagem com nome, formato e escalas; sem a escala alta, só 1x", () => {
  const root: FigmaNode = {
    id: "1:1", name: "email", type: "FRAME", absoluteBoundingBox: box(600),
    children: [
      rect({ id: "2:1", name: "Foto com fundo", fills: [solid, image], absoluteBoundingBox: box(800) }),
      rect({ id: "2:2", name: "Selo", fills: [image], absoluteBoundingBox: box(72) }),
    ],
  };
  assertEquals(exportPlan(root, ["2:1", "2:2"], true), [
    { id: "2:1", idx: 0, nome: "Foto com fundo", format: "jpg", scales: [1.5, 1.25, 1], level: 0 },
    { id: "2:2", idx: 1, nome: "Selo", format: "png", scales: [2, 1.5, 1], level: 0 },
  ]);
  assertEquals(exportPlan(root, ["2:2", "2:1"], false).map((p) => [p.id, p.format, p.scales]), [
    ["2:2", "png", [1]],
    ["2:1", "jpg", [1]],
  ]);
});
