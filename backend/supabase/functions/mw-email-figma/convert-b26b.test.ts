// deno test -A supabase/functions/mw-email-figma/convert-b26b.test.ts (B26b): as regras novas da conversão (linha de
// textos em colunas, ícone na coluna do texto, linha vira divisor, linha vertical sai, linha com texto dentro de pilhas
// sobe para uma seção, invólucro de um filho, cartão com ícone e fundo em degradê, imagem com link pelo nome) e os 2
// frames reais da dona (C:/mw-previa/b26; o teste pula se os arquivos não estão na máquina): pelo menos 80% dos textos
// visíveis editáveis, fallback só em logo, ícone ou banner (texto sobre imagem), o MJML passa pela montagem do editor e
// os ids da edição (B26a) saem dele.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { convertFrame, type FigmaNode, withImages } from "./convert.ts";
import { diagnosticar } from "./diagnostico.ts";
import { buildTemplate } from "../mw-email-template/build.ts";
import { listEditables } from "../mw-email-template/editables.ts";

const solid = (r: number, g: number, b: number) => ({ type: "SOLID", color: { r, g, b, a: 1 } });
const at = (x: number, y: number, width: number, height: number) => ({ absoluteBoundingBox: { x, y, width, height } });
const text = (id: string, characters: string, x = 0, y = 0): FigmaNode =>
  ({ id, name: characters, type: "TEXT", characters, style: { fontSize: 14 }, ...at(x, y, 100, 20) });
const vector = (id: string, x = 0, y = 0): FigmaNode =>
  ({ id, name: "Vector", type: "VECTOR", fills: [solid(0, 0, 0)], ...at(x, y, 12, 12) });
const root = (children: FigmaNode[]): FigmaNode =>
  ({ id: "1:1", name: "email/B26b", type: "FRAME", layoutMode: "VERTICAL", ...at(0, 0, 600, 800), children });
const ok = (n: FigmaNode) => {
  const r = convertFrame(n);
  if (!r.ok) throw new Error(r.reason);
  return r;
};

Deno.test("B26b (1) linha de textos com ícones e linhas verticais: colunas de texto; o ícone na coluna do texto seguinte; a linha vertical sai", () => {
  const r = ok(root([{
    id: "2:1", name: "Infos", type: "FRAME", layoutMode: "HORIZONTAL", ...at(0, 0, 600, 20),
    children: [text("3:1", "FALE CONOSCO"), vector("3:2"), text("3:3", "Telefone 1"),
      { id: "3:4", name: "Line 2", type: "LINE", strokes: [solid(0, 0, 0)], strokeWeight: 1, ...at(0, 0, 0, 20) },
      vector("3:5"), text("3:6", "Telefone 2")],
  }]));
  assertEquals((r.mjml.match(/<mj-column/g) ?? []).length, 3);
  // a 2ª coluna: o ícone (imagem pequena) e depois o texto
  assert(/<mj-column vertical-align="top"><mj-image src="__MWIMG_0__"[^>]*\/><mj-text[^>]*>Telefone 1<\/mj-text><\/mj-column>/.test(r.mjml), r.mjml);
  assert(!r.mjml.includes("mj-divider"), r.mjml);
  assertEquals(r.fallback.map((f) => f.id), ["3:2", "3:5"]);
});

Deno.test("B26b (2) linha horizontal vira divisor com a cor (sólida ou a 1ª do degradê) e a espessura", () => {
  const r = ok(root([
    { id: "2:1", name: "Line 1", type: "LINE", strokes: [solid(1, 0, 0)], strokeWeight: 0.5, ...at(0, 0, 468, 0) },
    { id: "2:2", name: "Line 5", type: "LINE", strokeWeight: 2, ...at(0, 0, 460, 0),
      strokes: [{ type: "GRADIENT_LINEAR", gradientStops: [{ color: { r: 0, g: 0, b: 1, a: 1 } }, { color: { r: 1, g: 1, b: 1 } }] }] },
  ]));
  assert(r.mjml.includes('<mj-divider border-color="#ff0000" border-width="1px" border-style="solid" width="468px"'), r.mjml);
  assert(r.mjml.includes('<mj-divider border-color="#0000ff" border-width="2px" border-style="solid" width="460px"'), r.mjml);
  assertEquals([r.images, r.fallback], [[], []]);
});

Deno.test("B26b (3) linha com frames dentro de pilhas verticais sobe para uma seção com colunas; cada frame convertido", () => {
  const card = (id: string, label: string): FigmaNode => ({
    id, name: `Card ${label}`, type: "FRAME", layoutMode: "VERTICAL", ...at(0, 0, 150, 80),
    children: [{ id: `${id}a`, name: "Group", type: "GROUP", ...at(0, 0, 20, 20), children: [vector(`${id}v`)] },
      text(`${id}t`, label)],
  });
  const r = ok(root([{
    id: "2:1", name: "Meio", type: "FRAME", layoutMode: "VERTICAL", ...at(0, 0, 600, 200),
    children: [text("3:1", "Antes"), {
      id: "3:2", name: "Beneficios", type: "FRAME", layoutMode: "VERTICAL", ...at(0, 0, 600, 100),
      children: [{ id: "4:1", name: "Linha", type: "FRAME", layoutMode: "HORIZONTAL", ...at(0, 0, 600, 80),
        children: [card("5:1", "Frete"), card("5:2", "Parcelas"), card("5:3", "Cashback")] }],
    }, text("3:3", "Depois")],
  }]));
  // 3 seções: o texto de antes, a linha (3 colunas) e o texto de depois
  assertEquals((r.mjml.match(/<mj-section/g) ?? []).length, 3);
  assert(/<mj-section[^>]*><mj-column><mj-text[^>]*>Antes<\/mj-text><\/mj-column><\/mj-section>/.test(r.mjml), r.mjml);
  const row = r.mjml.split("<mj-section").find((s) => s.includes("Frete"))!;
  assertEquals((row.match(/<mj-column/g) ?? []).length, 3);
  assert(row.includes("Parcelas</mj-text>") && row.includes("Cashback</mj-text>"), row);
  // os ícones (grupos de vetores) continuam imagem; nenhum texto em imagem
  assertEquals(r.fallback.every((f) => f.nome === "Group"), true);
});

Deno.test("B26b invólucro de um filho, cartão com ícone e fundo em degradê, linha dentro de coluna empilhada, imagem com link", () => {
  const r = ok(root([
    { id: "2:1", name: "Group 50", type: "GROUP", ...at(0, 0, 355, 100), children: [{
      id: "2:2", name: "Group 58", type: "GROUP", ...at(0, 0, 355, 100), children: [
        { id: "2:3", name: "Rect", type: "RECTANGLE", ...at(0, 0, 355, 100),
          fills: [{ type: "GRADIENT_LINEAR", gradientStops: [{ color: { r: 0, g: 0.5, b: 0, a: 1 } }] }] },
        text("2:4", "A faca vai com proteção", 10, 10), vector("2:5", 290, 10),
      ],
    }] },
    { id: "3:1", name: "Coluna", type: "FRAME", layoutMode: "VERTICAL", ...at(0, 0, 600, 60), children: [{
      id: "3:2", name: "Cupom", type: "FRAME", layoutMode: "HORIZONTAL", fills: [solid(1, 1, 0)], ...at(0, 0, 200, 30),
      children: [text("3:3", "ANIVERSARIO15")],
    }] },
    { id: "4:1", name: "imagem | https://loja.com/oferta", type: "RECTANGLE", fills: [{ type: "IMAGE" }], ...at(0, 0, 600, 200) },
  ]));
  assert(r.mjml.includes('container-background-color="#008000"') && r.mjml.includes(">A faca vai com proteção</mj-text>"), r.mjml);
  assert(r.mjml.includes('container-background-color="#ffff00"') && r.mjml.includes(">ANIVERSARIO15</mj-text>"), r.mjml);
  assert(r.mjml.includes('alt="imagem | https://loja.com/oferta" width="600px" href="https://loja.com/oferta"'), r.mjml);
  // o ícone do cartão vira imagem pequena logo depois do texto (pela posição), sem ir para o fallback
  assertEquals(r.images, ["2:5", "4:1"]);
  assert(/proteção<\/mj-text><mj-image src="__MWIMG_0__" alt="Vector"/.test(r.mjml), r.mjml);
  assertEquals(r.fallback, []);
});

Deno.test("B26b o MJML convertido passa pela montagem do editor e os ids da edição (B26a) saem dele", async () => {
  const r = ok(root([
    text("2:1", "Olá {{first_name}}"),
    { id: "2:2", name: "botao", type: "FRAME", fills: [solid(0, 0, 0)], ...at(0, 0, 200, 40), children: [text("2:3", "Comprar")] },
    { id: "2:4", name: "Line", type: "LINE", strokes: [solid(0, 0, 0)], strokeWeight: 1, ...at(0, 0, 400, 0) },
    { id: "2:5", name: "Foto", type: "RECTANGLE", fills: [{ type: "IMAGE" }], ...at(0, 0, 600, 200) },
  ]));
  const asset = "https://proj.supabase.co/storage/v1/object/public/mw-email-assets/";
  const mjml = withImages(r.mjml, r.images.map((_, i) => `${asset}${i}.png`));
  const built = await buildTemplate({ assetBase: asset, customFields: () => Promise.resolve([]) }, "blocks", mjml);
  assert(!("refusal" in built), JSON.stringify(built));
  const ed = listEditables("blocks", mjml, asset);
  assertEquals(ed.items.map((i) => `${i.id}:${i.tipo}`), ["t1:texto", "b1:botao", "i1:imagem"]);
  assertEquals(ed.warnings, [{ type: "button_no_link", id: "b1", rotulo: "Comprar" }]);
});

// os 2 frames reais da dona (12/11), fora do repositório: o teste pula se os arquivos não estão nesta máquina
const REAIS = [
  { file: "C:/mw-previa/b26/xj7gdq-1261-1222.json", nome: "Rei da Cutelaria", antes: 33 },
  { file: "C:/mw-previa/b26/QkOmNA-50-306.json", nome: "Soluar", antes: 29 },
];
const exists = (f: string) => {
  try {
    return Deno.statSync(f).isFile;
  } catch {
    return false;
  }
};
for (const real of REAIS) {
  Deno.test({
    name: `B26b frame real ${real.nome}: 80% ou mais dos textos editáveis; fallback só em logo, ícone ou banner; passa pela montagem`,
    ignore: !exists(real.file),
    fn: async () => {
      const node = JSON.parse(Deno.readTextFileSync(real.file)) as FigmaNode;
      const d = diagnosticar(node);
      assert(d.ok && d.editaveisPct >= 80 && d.editaveisPct > real.antes, JSON.stringify(d));
      // camada em imagem com texto dentro só se for banner (texto sobre uma imagem); o resto não tem texto
      const map = new Map<string, FigmaNode>();
      const idx = (n: FigmaNode) => {
        map.set(n.id, n);
        for (const c of n.children ?? []) idx(c);
      };
      idx(node);
      const r = convertFrame(node);
      if (!r.ok) throw new Error(r.reason);
      const textIn = (n: FigmaNode): boolean => n.visible !== false && (n.type === "TEXT" || (n.children ?? []).some(textIn));
      const imageIn = (n: FigmaNode): boolean =>
        (n.fills ?? []).some((p) => p.type === "IMAGE") || (n.children ?? []).some(imageIn);
      for (const f of r.fallback) {
        const n = map.get(f.id)!;
        assert(!textIn(n) || imageIn(n), `${f.nome}: texto em imagem fora de banner`);
      }
      const asset = "https://proj.supabase.co/storage/v1/object/public/mw-email-assets/";
      const built = await buildTemplate({ assetBase: asset, customFields: () => Promise.resolve([]) }, "blocks",
        withImages(r.mjml, r.images.map((_, i) => `${asset}${i}.png`)));
      assert(!("refusal" in built), JSON.stringify(built).slice(0, 300));
    },
  });
}
