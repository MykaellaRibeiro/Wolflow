// deno test --allow-read supabase/functions/mw-email-figma/: importação mais fiel (B4f, opção (c3) do diagnóstico de
// 29/10), com as fixtures frame-fiel (auto layout) e frame-solto (sem auto layout), sem rede
import { assert, assertEquals } from "jsr:@std/assert@1";
import { convertFrame, type FigmaNode } from "./convert.ts";
import { nodeFrom } from "./figma.ts";

const fixture = (name: string) =>
  JSON.parse(Deno.readTextFileSync(new URL(`./fixtures/figma/${name}.json`, import.meta.url))) as unknown;
const frame = (name: string) => nodeFrom(fixture(name), "1:2") as FigmaNode;
const mjml = (name: string) => {
  const r = convertFrame(frame(name));
  if (!r.ok) throw new Error(r.reason);
  return r;
};

Deno.test("B4f 1 fundos: a cor do frame raiz vai para o corpo; a das seções e colunas, para cada seção e coluna", () => {
  const { mjml: m } = mjml("frame-fiel");
  assert(m.startsWith('<mjml><mj-body width="600px" background-color="#f4f4f4">'), m);
  assert(m.includes('<mj-section background-color="#ffffff"'), m);
  assert(m.includes('<mj-column background-color="#ffeedd" vertical-align="top">'), m);
  assert(m.includes('<mj-column background-color="#ddeeff" vertical-align="top">'), m);
});

Deno.test("B4f 2 espaçamento: padding e itemSpacing do auto layout viram padding das seções e dos itens", () => {
  const { mjml: m } = mjml("frame-fiel");
  // 1ª seção: padding do raiz (24 em cima, 32 dos lados) somado ao da seção (20); itens com o itemSpacing (12)
  assert(m.includes('<mj-section background-color="#ffffff" padding="44px 52px 20px 52px">'), m);
  assert(m.includes('padding="0">Olá, '), m);
  assert(m.includes('alt="Foto" width="200px" padding="12px 0 0 0" />'), m);
  // seções seguintes: o itemSpacing do raiz (16) em cima; a última com o padding de baixo do raiz (40)
  assert(m.includes('<mj-section padding="16px 32px 0 32px"><mj-column background-color="#ffeedd" vertical-align="top">'), m);
  assert(m.includes('<mj-section padding="16px 32px 40px 32px"><mj-column><mj-button'), m);
  // colunas: o padding da coluna (16) e, depois da 1ª, o itemSpacing da linha (24) à esquerda
  assert(m.includes('padding="16px">Coluna A'), m);
  assert(m.includes('padding="16px 16px 16px 40px">Coluna B'), m);
});

Deno.test("B4f 3 fonte: font-family com reserva segura e estilo misto do mesmo texto em span", () => {
  const { mjml: m } = mjml("frame-fiel");
  assert(m.includes(
    `<mj-text font-family="'Inter', Arial, Helvetica, sans-serif" font-size="28px" font-weight="400" color="#111111"` +
      ` padding="0">Olá, <span style="font-weight:700">Mundo</span></mj-text>`,
  ), m);
  assert(m.includes(`font-family="'Open Sans', Arial, Helvetica, sans-serif" font-size="14px"`), m);
  // nome de fonte fora do formato não entra; estilo que cortaria uma variável fica de fora (o texto sai inteiro)
  const base = frame("frame-fiel");
  const title = (patch: Partial<FigmaNode>): string => {
    const root = structuredClone(base);
    Object.assign(root.children![0].children![0], patch);
    const r = convertFrame(root);
    if (!r.ok) throw new Error(r.reason);
    return r.mjml;
  };
  const bad = title({ style: { fontFamily: 'Inter"><script>', fontSize: 28 } });
  assert(!bad.includes("script") && bad.includes('<mj-text font-size="28px" color="#111111"'), bad);
  const vars = title({ characters: "Oi {{first_name}}", characterStyleOverrides: [0, 0, 0, 0, 0, 0, 1, 1, 1] });
  assert(vars.includes(">Oi {{first_name}}</mj-text>") && !vars.includes("<span"), vars);
});

Deno.test("B4f 4 imagem: largura igual à do Figma, sem esticar", () => {
  const { mjml: m } = mjml("frame-fiel");
  assert(m.includes('<mj-image src="__MWIMG_0__" alt="Foto" width="200px"'), m);
  const solto = mjml("frame-solto").mjml;
  assert(solto.includes('alt="Banner" width="520px"'), solto);
});

Deno.test("B4f 5 ordem: sem auto layout, os filhos de cima para baixo e da esquerda para a direita", () => {
  const { mjml: m } = mjml("frame-solto");
  const at = (s: string) => m.indexOf(s);
  const order = ['container-background-color="#ff6600"', "Desconto de 20%", "Só esta semana", 'alt="Banner"', 'alt="Ícone"', "Rodapé da promoção"];
  for (const s of order) assert(at(s) >= 0, `${s} ausente: ${m}`);
  for (let i = 1; i < order.length; i++) assert(at(order[i - 1]) < at(order[i]), `${order[i - 1]} antes de ${order[i]}: ${m}`);
  // espaço pela posição: a 2ª seção começa 32 px abaixo da faixa e fica a 40 px de cada lado
  assert(m.includes('<mj-section background-color="#fff4e5" padding="32px 40px 0 40px">'), m);
});

Deno.test("B4f 6 menos imagem: retângulo de cor vira faixa e cartão de texto sobre retângulo vira texto", () => {
  const r = mjml("frame-solto");
  assert(r.mjml.includes('<mj-spacer height="8px" container-background-color="#ff6600" padding="0" />'), r.mjml);
  assert(r.mjml.includes('padding="24px 24px 0 24px">Desconto de 20%</mj-text>'), r.mjml);
  assert(r.mjml.includes('padding="24px 24px 96px 24px">Só esta semana</mj-text>'), r.mjml);
  assertEquals(r.images, ["2:7", "2:8"]);
  assertEquals(r.fallback, [{ id: "2:8", nome: "Ícone", motivo: "camada fora da convenção" }]);
  // no frame com auto layout, o divisor de cor também não vira imagem
  const fiel = mjml("frame-fiel");
  assert(fiel.mjml.includes('<mj-spacer height="2px" container-background-color="#dddddd"'), fiel.mjml);
  assertEquals(fiel.fallback, []);
});
