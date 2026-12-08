import type { Page } from "@playwright/test";

import { WOLF_GESTAO, corpo } from "./v1-apoio";

// Editor de fluxo simulado para os specs #309 e #310: o rascunho (flows), a conta do Instagram, os posts
// (ig_list_media), os campos personalizados, o estado do gatilho e as Edges mw-flow-save e mw-flow-publish. O save
// guarda o grafo que a tela mandou e devolve a revisão seguinte; o publish devolve a versão seguinte, sem avisos.
export const FLUXO = "00000000-0000-4000-8000-0000000000fa";
export const CONTA = "00000000-0000-4000-8000-0000000000a1";
const PNG =
  "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";

export const POSTS = [
  {
    media_id: "17900000000000001",
    caption: "Aula ao vivo hoje às 20h",
    posted_at: "2026-11-08T15:00:00.000Z",
  },
  {
    media_id: "17900000000000002",
    caption: "Material da mentoria",
    posted_at: "2026-11-05T15:00:00.000Z",
  },
].map((p, i) => ({
  id: `00000000-0000-4000-8000-00000000c0${i}`,
  media_type: "IMAGE",
  media_url: PNG,
  thumbnail_url: null,
  permalink: `https://www.instagram.com/p/simulado${i}/`,
  ...p,
}));

export type No = {
  id: string;
  type: string;
  position: { x: number; y: number };
  data: Record<string, unknown>;
};
export type Grafo = { schema_version: 1; nodes: No[]; edges: Record<string, unknown>[] };

export async function fluxoSimulado(page: Page, grafo: Grafo) {
  const s = {
    salvos: [] as { flow_id: unknown; graph: Grafo; expected_revision: unknown }[],
    publicados: [] as Record<string, unknown>[],
    revisao: 3,
    versao: 0,
  };
  await page.route(/\/rest\/v1\/flows\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: FLUXO,
          workspace_id: WOLF_GESTAO,
          name: "Fluxo de cobertura (simulado)",
          status: "draft",
          active_version_id: null,
          draft_graph: grafo,
          draft_revision: s.revisao,
          updated_at: "2026-11-10T12:00:00.000Z",
        },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/ig_accounts\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: CONTA,
          username: "conta_simulada",
          name: "Conta simulada",
          profile_picture_url: null,
          account_type: "BUSINESS",
          status: "connected",
          webhook_subscribed: true,
          token_expires_at: "2027-03-01T12:00:00.000Z",
          connected_at: "2026-09-01T12:00:00.000Z",
        },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/rpc\/ig_list_media/, (route) =>
    route.fulfill({ json: { items: POSTS, next_cursor: null } }),
  );
  await page.route(/\/rest\/v1\/custom_fields\?/, (route) =>
    route.fulfill({
      json: [
        {
          id: "00000000-0000-4000-8000-0000000000d1",
          key: "cidade",
          label: "Cidade",
          field_type: "text",
        },
        {
          id: "00000000-0000-4000-8000-0000000000d2",
          key: "idade",
          label: "Idade",
          field_type: "number",
        },
      ],
    }),
  );
  await page.route(/\/rest\/v1\/flow_triggers\?/, (route) => route.fulfill({ json: [] }));
  await page.route(/\/functions\/v1\/mw-flow-save/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    s.salvos.push(corpo(route) as (typeof s.salvos)[number]);
    s.revisao += 1;
    return route.fulfill({
      json: {
        updated_at: new Date().toISOString(),
        draft_revision: s.revisao,
        validation_errors: [],
        warnings: [],
      },
    });
  });
  await page.route(/\/functions\/v1\/mw-flow-publish/, (route) => {
    if (route.request().method() === "OPTIONS") return route.fallback();
    s.publicados.push(corpo(route));
    s.versao += 1;
    return route.fulfill({
      json: {
        version: s.versao,
        version_id: `00000000-0000-4000-8000-00000000e${String(s.versao).padStart(3, "0")}`,
        warnings: [],
      },
    });
  });
  return {
    s,
    /** O grafo do último save. */
    ultimo: () => s.salvos.at(-1)?.graph ?? null,
    no: (id: string) => s.salvos.at(-1)?.graph.nodes.find((n) => n.id === id) ?? null,
  };
}
