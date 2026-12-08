import { assertEquals } from "jsr:@std/assert@1";
import { FakeTime } from "jsr:@std/testing@1/time";
import { BODY_DEADLINE_MS } from "../_shared/http.ts";
import { createHandler, type DbError, type PublishArgs } from "./handler.ts";

const FLOW_ID = "11111111-1111-4111-8111-111111111111";
const ACCOUNT_ID = "33333333-3333-4333-8333-333333333333";

const VALID_GRAPH = {
  schema_version: 1,
  nodes: [
    {
      id: "t1",
      type: "trigger",
      data: { kind: "ig_comment", ig_account_id: ACCOUNT_ID, keywords: ["quero"], match_mode: "contains" },
    },
    { id: "m1", type: "send_message", data: { text: "Oi", buttons: [{ id: "b1", title: "Falar" }] } },
    { id: "h1", type: "handoff", data: {} },
  ],
  edges: [
    { id: "e1", source: "t1", target: "m1", sourceHandle: null },
    { id: "e2", source: "m1", target: "h1", sourceHandle: "b1" },
  ],
};

const WS = "44444444-4444-4444-8444-444444444444";
const OTHER_WS = "55555555-5555-4555-8555-555555555555";
// arquivo como o banco guarda (o membro de dois workspaces lê os dois pela RLS)
type Asset = { id: string; workspace_id: string; kind: string; uploaded_at: string | null };

function setup(
  draft: unknown,
  rpc: { data: unknown; error: DbError | null },
  o: { assets?: Asset[]; assetsThrow?: string } = {},
) {
  const calls: PublishArgs[] = [];
  const assetCalls: { workspaceId: string; ids: string[] }[] = [];
  const logs: Record<string, unknown>[] = [];
  const handler = createHandler({
    forUser: () => ({
      userId: () => Promise.resolve("user-1"),
      readDraft: (flowId) =>
        Promise.resolve(flowId === FLOW_ID ? { draft_graph: draft, draft_revision: 7, workspace_id: WS } : null),
      assets: (workspaceId, ids) => {
        assetCalls.push({ workspaceId, ids });
        if (o.assetsThrow) return Promise.reject(new Error(o.assetsThrow));
        return Promise.resolve((o.assets ?? []).filter((a) => a.workspace_id === workspaceId && ids.includes(a.id)));
      },
    }),
    publish: (args) => {
      calls.push(args);
      return Promise.resolve(rpc);
    },
    log: (entry) => logs.push(entry),
  });
  return { handler, calls, assetCalls, logs };
}

function post(body: string, headers: Record<string, string> = {}): Request {
  return new Request("http://local/mw-flow-publish", {
    method: "POST",
    headers: { authorization: "Bearer jwt", "content-type": "application/json", ...headers },
    body,
  });
}

const OK = { data: [{ version_id: "v-1", version: 1 }], error: null };

Deno.test("corpo inválido: 400", async () => {
  const { handler, calls } = setup(VALID_GRAPH, OK);
  for (const body of ["", "{", "null", JSON.stringify({ flow_id: "nao-uuid" })]) {
    const res = await handler(post(body));
    assertEquals(res.status, 400, body);
  }
  assertEquals(calls.length, 0);
});

Deno.test("corpo acima de 1 MB: 413", async () => {
  const { handler, calls } = setup(VALID_GRAPH, OK);
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID, pad: "x".repeat(1_048_576) })));
  assertEquals(res.status, 413);
  assertEquals(calls.length, 0);
});

Deno.test("fluxo fora do alcance do usuário: 404", async () => {
  const { handler, calls } = setup(VALID_GRAPH, OK);
  const res = await handler(post(JSON.stringify({ flow_id: "22222222-2222-4222-8222-222222222222" })));
  assertEquals(res.status, 404);
  assertEquals(calls.length, 0);
});

Deno.test("rascunho inválido: 422 com a lista e sem chamar a rpc", async () => {
  const { handler, calls } = setup({ schema_version: 1, nodes: [], edges: [] }, OK);
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID })));
  const body = await res.json();

  assertEquals(res.status, 422);
  assertEquals(body.validation_errors.map((e: { code: string }) => e.code), ["trigger_count"]);
  assertEquals(calls.length, 0);
});

Deno.test("publish ok: 200 com versão e rpc recebe usuário e grafo normalizado", async () => {
  const { handler, calls } = setup(VALID_GRAPH, OK);
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID })));

  assertEquals(res.status, 200);
  assertEquals(await res.json(), { version_id: "v-1", version: 1 });
  assertEquals(calls.length, 1);
  assertEquals(calls[0].p_flow_id, FLOW_ID);
  assertEquals(calls[0].p_user_id, "user-1");
  assertEquals(calls[0].p_expected_revision, 7);
  // sourceHandle null sai no grafo normalizado
  const edges = (calls[0].p_graph as { edges: Record<string, unknown>[] }).edges;
  assertEquals("sourceHandle" in edges[0], false);
  assertEquals(edges[1].sourceHandle, "b1");
});

Deno.test("próximo post com armed_from no passado: 200 com aviso; futuro ou sem armed_from: sem aviso", async () => {
  const withTrigger = (data: Record<string, unknown>) => ({
    ...VALID_GRAPH,
    nodes: [{ ...VALID_GRAPH.nodes[0], data: { ...VALID_GRAPH.nodes[0].data, ...data } }, ...VALID_GRAPH.nodes.slice(1)],
  });
  const past = setup(withTrigger({ post_mode: "next", armed_from: "2020-01-01T00:00:00-03:00" }), OK);
  const res = await past.handler(post(JSON.stringify({ flow_id: FLOW_ID })));
  assertEquals(res.status, 200);
  assertEquals(await res.json(), {
    version_id: "v-1",
    version: 1,
    warnings: [{
      code: "armed_from_past",
      node_id: "t1",
      message: "O horário de início já passou. O gatilho vale para o próximo post publicado a partir de agora.",
    }],
  });
  assertEquals(past.calls.length, 1);

  for (const data of [{ post_mode: "next", armed_from: "2999-01-01T00:00:00Z" }, { post_mode: "next" }]) {
    const other = setup(withTrigger(data), OK);
    const r = await other.handler(post(JSON.stringify({ flow_id: FLOW_ID })));
    assertEquals(await r.json(), { version_id: "v-1", version: 1 }, JSON.stringify(data));
  }
});

// B3.21: gatilho de comentário → atrasos → mensagem
function delayGraph(seconds: number[]) {
  const delays = seconds.map((s, i) => ({ id: `d${i}`, type: "delay", data: { seconds: s } }));
  const chain = [VALID_GRAPH.nodes[0], ...delays, { id: "m9", type: "send_message", data: { text: "Oi" } }];
  return {
    schema_version: 1,
    nodes: chain,
    edges: chain.slice(1).map((n, i) => ({ id: `e${i}`, source: chain[i].id, target: n.id })),
  };
}

Deno.test("B3.21: atraso acima de 23 h dá 422 com delay_seconds e sem chamar a rpc", async () => {
  const { handler, calls } = setup(delayGraph([82801]), OK);
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID })));
  assertEquals(res.status, 422);
  assertEquals((await res.json()).validation_errors.map((e: { code: string; reason: string }) => [e.code, e.reason]), [
    ["delay_seconds", "over_window_limit"],
  ]);
  assertEquals(calls.length, 0);
});

Deno.test("B3.21: avisos de janela e de resposta privada no 200, com node_id; sem atraso longo, sem warnings", async () => {
  const long = setup(delayGraph(Array(8).fill(82800)), OK);
  const res = await long.handler(post(JSON.stringify({ flow_id: FLOW_ID })));
  assertEquals(res.status, 200);
  const body = await res.json();
  assertEquals(body.warnings.map((w: { code: string; node_id: string }) => [w.code, w.node_id]), [
    ["private_reply_expiry", "m9"],
  ]);
  assertEquals(long.calls.length, 1);

  const short = setup(delayGraph([10]), OK);
  assertEquals(await (await short.handler(post(JSON.stringify({ flow_id: FLOW_ID })))).json(), { version_id: "v-1", version: 1 });
});

Deno.test("B3.14b: erro de gatilho chega no 422 com code, message e reason", async () => {
  const trigger = { ...VALID_GRAPH.nodes[0], data: { ...VALID_GRAPH.nodes[0].data, post_mode: "specific" } };
  const { handler, calls } = setup({ ...VALID_GRAPH, nodes: [trigger, ...VALID_GRAPH.nodes.slice(1)] }, OK);
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID })));

  assertEquals(res.status, 422);
  assertEquals((await res.json()).validation_errors, [
    { code: "trigger_data", message: 'Escolha o post do gatilho "t1".', node_id: "t1", reason: "missing_media_id" },
  ]);
  assertEquals(calls.length, 0);
});

Deno.test("rpc 42501 vira 403 e 22023 vira 400", async () => {
  const forbidden = setup(VALID_GRAPH, { data: null, error: { code: "42501", message: "Sem permissão" } });
  assertEquals((await forbidden.handler(post(JSON.stringify({ flow_id: FLOW_ID })))).status, 403);

  const invalid = setup(VALID_GRAPH, { data: null, error: { code: "22023", message: "Arquivado" } });
  assertEquals((await invalid.handler(post(JSON.stringify({ flow_id: FLOW_ID })))).status, 400);
});

Deno.test("rpc PT409 e 40001 (rascunho mudou no meio) viram o mesmo 409, sem log e sem a mensagem do banco", async () => {
  const isca = "o rascunho mudou GET /flows?token=segredo para pessoa@example.com";
  for (const code of ["PT409", "40001"]) {
    const { handler, calls, logs } = setup(VALID_GRAPH, { data: null, error: { code, message: isca } });
    const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID })));
    const text = await res.text();

    assertEquals(res.status, 409, code);
    assertEquals(JSON.parse(text), { error: "O rascunho foi alterado por outra pessoa. Revise e publique de novo." });
    assertEquals(calls.length, 1);
    assertEquals(logs.length, 0, code);
    for (const bad of ["segredo", "token", "pessoa@example.com", "/flows"]) assertEquals(text.includes(bad), false, bad);
  }
});

Deno.test("B3.11b: código parecido com o do conflito (40P01, PT408, pt409, PT4090) não vira 409: 500 e log só com o código", async () => {
  const isca = "o rascunho mudou GET /flows?token=segredo para pessoa@example.com";
  for (const code of ["40P01", "PT408", "pt409", "PT4090"]) {
    const { handler, logs } = setup(VALID_GRAPH, { data: null, error: { code, message: isca } });
    const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID })));
    const text = JSON.stringify(logs) + (await res.text());

    assertEquals(res.status, 500, code);
    for (const bad of ["segredo", "token", "pessoa@example.com", "/flows", "rascunho mudou"]) {
      assertEquals(text.includes(bad), false, `${code}: ${bad}`);
    }
    assertEquals(Object.keys(logs[0]).sort(), ["codigo", "msg", "requestId"]);
  }
});

Deno.test("rpc 23503 (conta ig de outro workspace) vira 422 com trigger_account no gatilho", async () => {
  const { handler } = setup(VALID_GRAPH, { data: null, error: { code: "23503", message: "violates foreign key" } });
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID })));
  const body = await res.json();

  assertEquals(res.status, 422);
  assertEquals(body.validation_errors.length, 1);
  assertEquals(body.validation_errors[0].code, "trigger_account");
  assertEquals(body.validation_errors[0].node_id, "t1");
});

Deno.test("sem usuário: 401", async () => {
  const handler = createHandler({
    forUser: () => ({
      userId: () => Promise.resolve(null),
      readDraft: () => Promise.resolve(null),
      assets: () => Promise.resolve([]),
    }),
    publish: () => Promise.resolve(OK),
    log: () => {},
  });
  assertEquals((await handler(post(JSON.stringify({ flow_id: FLOW_ID })))).status, 401);
});

// ---------- B3.20c: anexos e image_url ----------

const A1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
function withM1(data: Record<string, unknown>) {
  return {
    ...VALID_GRAPH,
    nodes: [VALID_GRAPH.nodes[0], { id: "m1", type: "send_message", data }],
    edges: [VALID_GRAPH.edges[0]],
  };
}

Deno.test("B3.20d: nó com anexo válido é publicado (200, a rpc recebe o grafo com os anexos)", async () => {
  const A2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
  const up = "2026-10-14T12:00:00Z";
  const cases: [Record<string, unknown>[], Asset[]][] = [
    [[{ type: "image", asset_id: A1 }, { type: "image", asset_id: A2 }], [
      { id: A1, workspace_id: WS, kind: "image", uploaded_at: up },
      { id: A2, workspace_id: WS, kind: "image", uploaded_at: up },
    ]],
    [[{ type: "video", asset_id: A1 }], [{ id: A1, workspace_id: WS, kind: "video", uploaded_at: up }]],
    [[{ type: "audio", asset_id: A1 }], [{ id: A1, workspace_id: WS, kind: "audio", uploaded_at: up }]],
    [[{ type: "file", asset_id: A1 }], [{ id: A1, workspace_id: WS, kind: "file", uploaded_at: up }]],
  ];
  for (const [attachments, assets] of cases) {
    const s = setup(withM1({ attachments }), OK, { assets });
    const res = await s.handler(post(JSON.stringify({ flow_id: FLOW_ID })));
    const sent = (s.calls[0]?.p_graph as { nodes: { id: string; data: unknown }[] } | undefined)?.nodes
      .find((n) => n.id === "m1")?.data;
    // B13c: o gatilho de VALID_GRAPH é de comentário, então o anexo como 1ª mensagem avisa, sem bloquear
    assertEquals([res.status, await res.json(), s.calls.length, sent], [
      200,
      {
        version_id: "v-1",
        version: 1,
        warnings: [{
          code: "private_reply_content",
          node_id: "m1",
          message: "Arquivo, imagem ou resposta rápida não sai como resposta ao comentário. Comece com uma mensagem " +
            "de texto (pode ter botão) e mande o arquivo depois que a pessoa responder.",
        }],
      },
      1,
      { attachments },
    ], String(attachments[0].type));
  }
});

Deno.test("B3.20c/d: asset de outro workspace, não enviado ou de tipo diferente → 422 com o erro do arquivo", async () => {
  const cases: [Asset[], string, string][] = [
    [[{ id: A1, workspace_id: OTHER_WS, kind: "image", uploaded_at: "2026-10-14T12:00:00Z" }], "attachment_asset",
      'O nó "m1" usa um arquivo que não existe neste workspace.'],
    [[{ id: A1, workspace_id: WS, kind: "image", uploaded_at: null }], "attachment_not_uploaded",
      'O nó "m1" usa um arquivo que ainda não terminou de enviar.'],
    [[{ id: A1, workspace_id: WS, kind: "audio", uploaded_at: "2026-10-14T12:00:00Z" }], "attachment_type",
      'O nó "m1" tem um anexo de tipo diferente do arquivo escolhido.'],
  ];
  for (const [assets, code, message] of cases) {
    const s = setup(withM1({ attachments: [{ type: "image", asset_id: A1 }] }), OK, { assets });
    const res = await s.handler(post(JSON.stringify({ flow_id: FLOW_ID })));
    assertEquals([res.status, (await res.json()).validation_errors, s.calls.length], [422, [
      { code, message, node_id: "m1" },
    ], 0], code);
  }
});

Deno.test("B3.20c: image_url → 422 image_url_legacy sem chamar a rpc; fluxo sem mídia continua publicando", async () => {
  const s = setup(withM1({ text: "Oi", image_url: "https://exemplo.com/a.png" }), OK);
  const res = await s.handler(post(JSON.stringify({ flow_id: FLOW_ID })));
  assertEquals([res.status, (await res.json()).validation_errors, s.calls.length, s.assetCalls], [422, [{
    code: "image_url_legacy",
    message: 'O nó "m1" usa image_url, que não é mais aceito. Anexe a imagem pelo upload ou por link.',
    node_id: "m1",
  }], 0, []]);
  const plain = setup(VALID_GRAPH, OK);
  const ok = await plain.handler(post(JSON.stringify({ flow_id: FLOW_ID })));
  assertEquals([ok.status, plain.calls.length, plain.assetCalls], [200, 1, []]);
});

Deno.test("B3.20c: isca no log: falha na busca de arquivos dá 500 sem detalhe e log só com o código", async () => {
  const isca = "GET /flow_assets?token=segredo para pessoa@example.com";
  const s = setup(withM1({ attachments: [{ type: "image", asset_id: A1 }] }), OK, { assetsThrow: isca });
  const res = await s.handler(post(JSON.stringify({ flow_id: FLOW_ID })));
  assertEquals([res.status, s.calls.length], [500, 0]);
  const text = JSON.stringify(s.logs) + (await res.text());
  for (const bad of ["segredo", "token", "pessoa@example.com", "flow_assets", A1]) assertEquals(text.includes(bad), false, bad);
  assertEquals(Object.keys(s.logs[0]).sort(), ["codigo", "msg", "requestId"]);
});

// ---------- L.43: corpo parado ----------

Deno.test("L.43: corpo que manda 1 byte e para: 408 \"A requisição demorou demais.\" no prazo de 60 s do readJson, sem publicar", async () => {
  using time = new FakeTime();
  const { handler, calls } = setup(VALID_GRAPH, OK);
  let sent = false;
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (!sent) {
        sent = true;
        controller.enqueue(new Uint8Array([0x7b]));
        return;
      }
      return new Promise<void>(() => {});
    },
  });
  const pending = handler(new Request("http://local/mw-flow-publish", {
    method: "POST",
    headers: { authorization: "Bearer jwt", "content-type": "application/json" },
    body,
  }));
  await time.runMicrotasks();
  await time.tickAsync(BODY_DEADLINE_MS);
  const res = await pending;
  assertEquals([res.status, await res.json()], [408, { error: "A requisição demorou demais." }]);
  assertEquals(calls.length, 0);
});

// B13c (fix-ig, 05/11): avisos do fluxo de comentário no publish, depois dos de janela; não bloqueiam
const ASSET_ID = "66666666-6666-4666-8666-666666666666";
const WARNED_GRAPH = {
  schema_version: 1,
  nodes: [
    VALID_GRAPH.nodes[0],
    { id: "arq", type: "send_message", data: { attachments: [{ type: "image", asset_id: ASSET_ID }] } },
    { id: "m2", type: "send_message", data: { text: "Gostou?" } },
  ],
  edges: [{ id: "e1", source: "t1", target: "arq" }, { id: "e2", source: "arq", target: "m2" }],
};
const UPLOADED = [{ id: ASSET_ID, workspace_id: WS, kind: "image", uploaded_at: "2026-10-29T12:00:00Z" }];

Deno.test("B13c: os avisos de comentário não bloqueiam: publica e devolve depois dos de janela", async () => {
  const { handler, calls } = setup(WARNED_GRAPH, OK, { assets: UPLOADED });
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID })));
  const body = await res.json();
  assertEquals([res.status, calls.length], [200, 1]);
  assertEquals(body.warnings.map((w: { code: string; node_id: string }) => `${w.code}:${w.node_id}`), [
    "private_reply_content:arq",
    "reply_needed:m2",
  ]);
});
