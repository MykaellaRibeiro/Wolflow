import type { Page, Route } from "@playwright/test";

// wa_groups_search simulada (B43, Manywolf docs/recados-front.md:1145-1158), a busca de grupos da tela (03-FLUXO 7, 7b e
// 8): o trecho do nome sem acento e sem maiúscula (como o search_fold do banco), a ordem ("recentes": a das linhas, com
// o cursor p_before_created_at + p_before_id; "nome": pelo nome sem acento) e o p_limit. As linhas valem para qualquer
// número (como o mock de wa_groups de antes: o número vai no pedido, em `pedidos`).
type Grupo = {
  id: string;
  subject: string | null;
  created_at?: string;
  wa_account_id?: string;
} & Record<string, unknown>;

/** Sem acento e sem maiúscula: "PROMOÇÃO" e "promocao" viram o mesmo texto. */
export const dobrar = (s: string) =>
  s.normalize("NFD").replace(/\p{M}/gu, "").toLocaleLowerCase("pt-BR");

/** O texto da busca que o pedido levou (null = sem busca). */
export function buscaDoPedido(url: URL): string | null {
  return url.searchParams.get("p_search");
}

export async function gruposComBusca(page: Page, linhas: () => Grupo[]) {
  const pedidos: URL[] = [];
  await page.route(/\/rest\/v1\/rpc\/wa_groups_search/, (route: Route) => {
    const url = new URL(route.request().url());
    pedidos.push(url);
    const q = url.searchParams;
    const busca = dobrar((q.get("p_search") ?? "").trim());
    let todas = linhas().filter((g) => !busca || dobrar(g.subject ?? "").includes(busca));
    if (q.get("p_order") === "nome") {
      todas = [...todas].sort((a, b) =>
        dobrar(a.subject ?? "").localeCompare(dobrar(b.subject ?? ""), "pt-BR"),
      );
    }
    const antesDe = q.get("p_before_created_at");
    const antesId = q.get("p_before_id") ?? "";
    if (antesDe) {
      todas = todas.filter(
        (g) =>
          (g.created_at ?? "") < antesDe || ((g.created_at ?? "") === antesDe && g.id < antesId),
      );
    }
    const limite = Number(q.get("p_limit") ?? 30);
    return route.fulfill({ json: todas.slice(0, limite) });
  });
  return pedidos;
}
