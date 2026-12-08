import { expect, type Locator, type Page } from "@playwright/test";

// #322: contraste das abas do ui/tabs.tsx, medido nas cores calculadas pelo navegador (WCAG 2.1, luminância relativa).
// indicador: o sublinhado da aba ativa contra o fundo da lista e contra o fundo da própria aba (mínimo 3:1, componente
// gráfico); ativo e inativo: o texto contra o fundo em que está (mínimo 4,5:1).
export type MedidaAbas = {
  indicadorLista: number;
  indicadorAba: number;
  ativo: number;
  inativo: number;
};

/** Troca o tema pela classe .dark, espera as transições acabarem (sem espera fixa) e mede a lista de abas. */
export async function medirAbas(page: Page, lista: Locator, escuro: boolean): Promise<MedidaAbas> {
  await page.evaluate(async (e) => {
    document.documentElement.classList.toggle("dark", e);
    await Promise.all(
      document
        .getAnimations()
        .filter((a) => a.effect?.getTiming().iterations !== Infinity)
        .map((a) => a.finished.catch(() => null)),
    );
  }, escuro);
  return lista.evaluate((el) => {
    const cor = (s: string) => {
      const m = /rgba?\(([^)]+)\)/.exec(s);
      if (!m) throw new Error(`cor fora de rgb(): ${s}`);
      const [r = 0, g = 0, b = 0, a = 1] = m[1]!
        .split(/[\s,/]+/)
        .filter(Boolean)
        .map(Number);
      if (a !== 1) throw new Error(`cor com transparência: ${s}`);
      return [r, g, b];
    };
    const lum = (c: number[]) => {
      const [r = 0, g = 0, b = 0] = c.map((v) => {
        const x = v / 255;
        return x <= 0.03928 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4;
      });
      return 0.2126 * r + 0.7152 * g + 0.0722 * b;
    };
    const razao = (a: number[], b: number[]) => {
      const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p) as [number, number];
      return Math.round(((x + 0.05) / (y + 0.05)) * 100) / 100;
    };
    const ativa = el.querySelector<HTMLElement>('[role="tab"][data-state="active"]');
    const inativa = el.querySelector<HTMLElement>('[role="tab"][data-state="inactive"]');
    if (!ativa || !inativa) throw new Error("a lista precisa de uma aba ativa e uma inativa");
    const fundoLista = cor(getComputedStyle(el).backgroundColor);
    const sa = getComputedStyle(ativa);
    const fundoAba = cor(sa.backgroundColor);
    // O box-shadow do Tailwind 4 junta as camadas (anéis vazios, anel de foco); o sublinhado é a camada inset.
    const sublinhado = /rgba?\([^)]*\)[^,]*inset/.exec(sa.boxShadow)?.[0];
    if (!sublinhado) throw new Error(`aba ativa sem sublinhado: ${sa.boxShadow}`);
    const indicador = cor(sublinhado);
    return {
      indicadorLista: razao(indicador, fundoLista),
      indicadorAba: razao(indicador, fundoAba),
      ativo: razao(cor(sa.color), fundoAba),
      inativo: razao(cor(getComputedStyle(inativa).color), fundoLista),
    };
  });
}

/** Mede nos dois temas, confere os mínimos e volta ao claro. Devolve as medidas para o log do teste. */
export async function conferirAbas(page: Page, lista: Locator) {
  const medidas: Record<string, MedidaAbas> = {};
  for (const escuro of [false, true]) {
    const m = await medirAbas(page, lista, escuro);
    medidas[escuro ? "escuro" : "claro"] = m;
    expect(m.indicadorLista, "indicador contra a lista").toBeGreaterThanOrEqual(3);
    expect(m.indicadorAba, "indicador contra a aba").toBeGreaterThanOrEqual(3);
    expect(m.ativo, "texto da aba ativa").toBeGreaterThanOrEqual(4.5);
    expect(m.inativo, "texto da aba inativa").toBeGreaterThanOrEqual(4.5);
  }
  await medirAbas(page, lista, false);
  return medidas;
}
