import { assertEquals } from "jsr:@std/assert@1";
import { FakeTime } from "jsr:@std/testing@1/time";
import { BODY_DEADLINE_MS } from "../_shared/http.ts";
import { CONFLICT_MESSAGE, createHandler, type DbError, TIMEOUT_MESSAGE, type UserDb } from "./handler.ts";

const FLOW_ID = "11111111-1111-4111-8111-111111111111";
const WS = "44444444-4444-4444-8444-444444444444";
const OTHER_WS = "55555555-5555-4555-8555-555555555555";

type Call = { flowId: string; graph: Record<string, unknown>; expectedRevision?: number | null };
// arquivo como o banco guarda (o membro de dois workspaces lê os dois pela RLS)
type Asset = { id: string; workspace_id: string; kind: string; uploaded_at: string | null };

function setup(
  saveError: DbError | null = null,
  o: { assets?: Asset[]; assetsThrow?: string; revisionThrow?: string } = {},
) {
  const calls: Call[] = [];
  const assetCalls: { workspaceId: string; ids: string[] }[] = [];
  const logs: Record<string, unknown>[] = [];
  const db: UserDb = {
    userId: () => Promise.resolve("user-1"),
    flowWorkspace: (flowId) => Promise.resolve(flowId === FLOW_ID ? WS : null),
    assets: (workspaceId, ids) => {
      assetCalls.push({ workspaceId, ids });
      if (o.assetsThrow) return Promise.reject(new Error(o.assetsThrow));
      return Promise.resolve((o.assets ?? []).filter((a) => a.workspace_id === workspaceId && ids.includes(a.id)));
    },
    saveDraft: (flowId, graph, expectedRevision) => {
      calls.push({ flowId, graph, expectedRevision });
      return Promise.resolve(
        saveError
          ? { data: null, error: saveError }
          : { data: [{ updated_at: "2026-09-25T12:00:00Z", draft_revision: 3 }], error: null },
      );
    },
    draftRevision: (flowId) =>
      o.revisionThrow ? Promise.reject(new Error(o.revisionThrow)) : Promise.resolve(flowId === FLOW_ID ? 5 : null),
  };
  const handler = createHandler({ forUser: () => db, log: (entry) => logs.push(entry) });
  return { handler, calls, assetCalls, logs };
}

function post(body: string, headers: Record<string, string> = {}): Request {
  return new Request("http://local/mw-flow-save", {
    method: "POST",
    headers: { authorization: "Bearer jwt", "content-type": "application/json", ...headers },
    body,
  });
}

Deno.test("corpo inválido: 400 e rpc não chamada", async () => {
  const { handler, calls } = setup();
  for (const body of ["{", "[]", JSON.stringify({ flow_id: "x", graph: {} }), JSON.stringify({ flow_id: FLOW_ID })]) {
    const res = await handler(post(body));
    assertEquals(res.status, 400, body);
  }
  assertEquals(calls.length, 0);
});

Deno.test("corpo acima de 1 MB: 413 pelo Content-Length e pelo tamanho lido", async () => {
  const { handler, calls } = setup();
  const res1 = await handler(post("{}", { "content-length": String(1_048_577) }));
  assertEquals(res1.status, 413);

  const big = JSON.stringify({ flow_id: FLOW_ID, graph: { pad: "x".repeat(1_048_576) } });
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      controller.enqueue(new TextEncoder().encode(big));
      controller.close();
    },
  });
  const res2 = await handler(
    new Request("http://local/mw-flow-save", { method: "POST", headers: { authorization: "Bearer jwt" }, body: stream }),
  );
  assertEquals(res2.status, 413);
  assertEquals(calls.length, 0);
});

Deno.test("sem Authorization: 401", async () => {
  const { handler } = setup();
  const res = await handler(new Request("http://local/mw-flow-save", { method: "POST", body: "{}" }));
  assertEquals(res.status, 401);
});

Deno.test("fluxo fora do alcance do usuário: 404", async () => {
  const { handler, calls } = setup();
  const res = await handler(post(JSON.stringify({ flow_id: "22222222-2222-4222-8222-222222222222", graph: {} })));
  assertEquals(res.status, 404);
  assertEquals(calls.length, 0);
});

Deno.test("grafo com erros de validação: salva e devolve 200 com a lista", async () => {
  const { handler, calls } = setup();
  const graph = { schema_version: 1, nodes: [], edges: [] };
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID, graph })));
  const body = await res.json();

  assertEquals(res.status, 200);
  assertEquals(calls.length, 1);
  assertEquals(calls[0].graph, graph);
  assertEquals(body.flow_id, FLOW_ID);
  assertEquals(body.updated_at, "2026-09-25T12:00:00Z");
  assertEquals(body.draft_revision, 3);
  assertEquals(body.validation_errors.map((e: { code: string }) => e.code), ["trigger_count"]);
});

Deno.test("B3.14b: erro de gatilho chega no 200 com code, message e reason", async () => {
  const { handler, calls } = setup();
  const graph = {
    schema_version: 1,
    nodes: [
      { id: "t1", type: "trigger", data: {
        kind: "ig_dm_keyword", ig_account_id: FLOW_ID, keywords: ["oi"], match_mode: "contains", post_mode: "next",
      } },
      { id: "m1", type: "send_message", data: { text: "Oi" } },
    ],
    edges: [{ id: "e1", source: "t1", target: "m1" }],
  };
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID, graph })));

  assertEquals(res.status, 200);
  assertEquals(calls.length, 1);
  assertEquals((await res.json()).validation_errors, [
    { code: "trigger_data", message: 'O gatilho de DM "t1" não aceita escolha de post.', node_id: "t1", reason: "dm_post_mode" },
  ]);
});

Deno.test("B3.21: teto do canal no atraso chega no 200 só com a estrutura válida", async () => {
  const withDelay = (delay: Record<string, unknown>) => ({
    schema_version: 1,
    nodes: [
      { id: "t1", type: "trigger", data: { kind: "ig_dm_keyword", ig_account_id: FLOW_ID, keywords: ["oi"], match_mode: "contains" } },
      { id: "d1", type: "delay", data: delay },
      { id: "m1", type: "send_message", data: { text: "Oi" } },
    ],
    edges: [{ id: "e1", source: "t1", target: "d1" }, { id: "e2", source: "d1", target: "m1" }],
  });
  const reasons = async (delay: Record<string, unknown>, extra: Record<string, unknown>[] = []) => {
    const { handler, calls } = setup();
    const graph = withDelay(delay);
    graph.nodes.push(...(extra as typeof graph.nodes));
    const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID, graph })));
    assertEquals([res.status, calls.length], [200, 1]);
    return (await res.json()).validation_errors.map((e: { code: string; reason?: string }) => `${e.code}:${e.reason}`);
  };
  assertEquals(await reasons({ seconds: 10 }), []);
  assertEquals(await reasons({ seconds: 9 }), ["delay_seconds:invalid"]);
  assertEquals(await reasons({ seconds: 82801 }), ["delay_seconds:over_window_limit"]);
  assertEquals(await reasons({ minutes: 1380 }), []);
  assertEquals(await reasons({ minutes: 1381 }), ["delay_seconds:over_window_limit"]);
  // estrutura com erro (nó solto): só o erro estrutural
  assertEquals(await reasons({ seconds: 82801 }, [{ id: "solto", type: "handoff", data: {} }]), ["unreachable:undefined"]);
});

Deno.test("rpc 42501 vira 403", async () => {
  const { handler } = setup({ code: "42501", message: "Sem permissão para este fluxo." });
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: {} })));
  assertEquals(res.status, 403);
});

Deno.test("erro inesperado da rpc: 500 sem detalhe", async () => {
  const { handler } = setup({ code: "XX000", message: "detalhe interno" });
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: {} })));
  assertEquals(res.status, 500);
  assertEquals((await res.text()).includes("detalhe interno"), false);
});

// ---------- B3.20c: anexos ----------

const A1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
function mediaGraph(data: Record<string, unknown>) {
  return {
    schema_version: 1,
    nodes: [
      { id: "t1", type: "trigger", data: { kind: "ig_dm_keyword", ig_account_id: FLOW_ID, keywords: ["oi"], match_mode: "contains" } },
      { id: "m1", type: "send_message", data },
    ],
    edges: [{ id: "e1", source: "t1", target: "m1" }],
  };
}
async function saveErrors(data: Record<string, unknown>, assets: Asset[]) {
  const s = setup(null, { assets });
  const res = await s.handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: mediaGraph(data) })));
  assertEquals([res.status, s.calls.length], [200, 1]);
  return { errors: (await res.json()).validation_errors, assetCalls: s.assetCalls };
}

Deno.test("B3.20c: anexo com arquivo do workspace, enviado e do mesmo tipo: 200 sem erros; busca só no workspace do fluxo", async () => {
  const r = await saveErrors({ attachments: [{ type: "image", asset_id: A1 }] }, [
    { id: A1, workspace_id: WS, kind: "image", uploaded_at: "2026-10-14T12:00:00Z" },
  ]);
  assertEquals([r.errors, r.assetCalls], [[], [{ workspaceId: WS, ids: [A1] }]]);
});

Deno.test("B3.20c: outro workspace, inexistente, não enviado e tipo diferente: 200 com o erro e o texto exato", async () => {
  const data = { attachments: [{ type: "image", asset_id: A1 }] };
  const cases: [Asset[], string, string][] = [
    [[{ id: A1, workspace_id: OTHER_WS, kind: "image", uploaded_at: "2026-10-14T12:00:00Z" }], "attachment_asset",
      'O nó "m1" usa um arquivo que não existe neste workspace.'],
    [[], "attachment_asset", 'O nó "m1" usa um arquivo que não existe neste workspace.'],
    [[{ id: A1, workspace_id: WS, kind: "image", uploaded_at: null }], "attachment_not_uploaded",
      'O nó "m1" usa um arquivo que ainda não terminou de enviar.'],
    [[{ id: A1, workspace_id: WS, kind: "video", uploaded_at: "2026-10-14T12:00:00Z" }], "attachment_type",
      'O nó "m1" tem um anexo de tipo diferente do arquivo escolhido.'],
  ];
  for (const [assets, code, message] of cases) {
    const r = await saveErrors(data, assets);
    assertEquals(r.errors, [{ code, message, node_id: "m1" }], code);
  }
});

Deno.test("B3.20c: forma do anexo e image_url legado chegam no 200; sem anexo não busca arquivos", async () => {
  const count = await saveErrors({ attachments: [] }, []);
  assertEquals(count.errors, [{ code: "attachments_count", message: 'O nó "m1" pode ter de 1 a 10 imagens ou 1 arquivo.', node_id: "m1" }]);
  const content = await saveErrors({ attachments: [{ type: "image", asset_id: A1 }], text: "Oi" }, []);
  assertEquals(content.errors.map((e: { code: string }) => e.code), ["attachments_with_content"]);
  const legacy = await saveErrors({ text: "Oi", image_url: "https://exemplo.com/a.png" }, []);
  assertEquals([legacy.errors, legacy.assetCalls], [[{
    code: "image_url_legacy",
    message: 'O nó "m1" usa image_url, que não é mais aceito. Anexe a imagem pelo upload ou por link.',
    node_id: "m1",
  }], []]);
});

Deno.test("B3.20c: isca no log: falha na busca de arquivos dá 500 sem detalhe, log só com o código e nada salvo", async () => {
  const isca = "GET /flow_assets?token=segredo para pessoa@example.com";
  const s = setup(null, { assetsThrow: isca });
  const res = await s.handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: mediaGraph({ attachments: [{ type: "image", asset_id: A1 }] }) })));
  assertEquals([res.status, s.calls.length], [500, 0]);
  const text = JSON.stringify(s.logs) + (await res.text());
  for (const bad of ["segredo", "token", "pessoa@example.com", "flow_assets", A1]) assertEquals(text.includes(bad), false, bad);
  assertEquals(Object.keys(s.logs[0]).sort(), ["codigo", "msg", "requestId"]);
});

// ---------- B3.11: revisão esperada ----------

Deno.test("B3.11: expected_revision vai para a rpc; ausente ou null vai como null (comportamento de antes)", async () => {
  const { handler, calls } = setup();
  for (const body of [
    { flow_id: FLOW_ID, graph: {}, expected_revision: 4 },
    { flow_id: FLOW_ID, graph: {}, expected_revision: 0 },
    { flow_id: FLOW_ID, graph: {}, expected_revision: null },
    { flow_id: FLOW_ID, graph: {} },
  ]) {
    const res = await handler(post(JSON.stringify(body)));
    assertEquals(res.status, 200, JSON.stringify(body));
  }
  assertEquals(calls.map((c) => c.expectedRevision), [4, 0, null, null]);
});

Deno.test("B3.11: expected_revision inválido (negativo, texto, fracionário, booleano, enorme) dá 400 sem chamar a rpc", async () => {
  const { handler, calls } = setup();
  for (const v of [-1, "3", 2.5, true, 1e20, {}, []]) {
    const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: {}, expected_revision: v })));
    assertEquals([res.status, await res.json()], [400, { error: "Requisição inválida." }], JSON.stringify(v));
  }
  assertEquals(calls.length, 0);
});

Deno.test("B3.11/B3.11b: rpc PT409 e 40001 viram o mesmo 409 draft_conflict, sem log e sem a mensagem do banco", async () => {
  const isca = "O rascunho foi alterado GET /flows?token=segredo para pessoa@example.com";
  for (const code of ["PT409", "40001"]) {
    const { handler, logs } = setup({ code, message: isca });
    const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: {}, expected_revision: 4 })));
    const text = await res.text();
    assertEquals([res.status, JSON.parse(text)], [409, {
      code: "draft_conflict",
      error: "O rascunho foi alterado em outra aba ou por outra pessoa. Recarregue para ver a versão mais nova antes de salvar.",
      draft_revision: 5,
    }], code);
    assertEquals(logs.length, 0, code);
    for (const bad of ["segredo", "token", "pessoa@example.com", "/flows"]) assertEquals(text.includes(bad), false, bad);
  }
  assertEquals(CONFLICT_MESSAGE.includes("—"), false);
});

Deno.test("B3.11b: código parecido com o do conflito (40P01, PT408, pt409, PT4090) não vira 409: 500 e log só com o código", async () => {
  const isca = "O rascunho foi alterado GET /flows?token=segredo para pessoa@example.com";
  for (const code of ["40P01", "PT408", "pt409", "PT4090"]) {
    const s = setup({ code, message: isca });
    const res = await s.handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: {}, expected_revision: 4 })));
    assertEquals(res.status, 500, code);
    const text = JSON.stringify(s.logs) + (await res.text());
    for (const bad of ["segredo", "token", "pessoa@example.com", "/flows", "foi alterado"]) {
      assertEquals(text.includes(bad), false, `${code}: ${bad}`);
    }
    assertEquals(Object.keys(s.logs[0]).sort(), ["codigo", "msg", "requestId"]);
  }
});

Deno.test("B3.11: isca no log: falha ao ler a revisão depois do conflito dá 500 sem detalhe e log só com o código", async () => {
  const isca = "GET /flows?draft_revision token=segredo para pessoa@example.com";
  for (const code of ["PT409", "40001"]) {
    const s = setup({ code, message: isca }, { revisionThrow: isca });
    const res = await s.handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: {}, expected_revision: 4 })));
    assertEquals(res.status, 500, code);
    const text = JSON.stringify(s.logs) + (await res.text());
    for (const bad of ["segredo", "token", "pessoa@example.com", "/flows"]) assertEquals(text.includes(bad), false, bad);
    assertEquals(Object.keys(s.logs[0]).sort(), ["codigo", "msg", "requestId"]);
  }
});

// ---------- B3.28c: tempo sem resposta recusado pelo banco ----------

const timeoutGraph = (timeout: unknown) => ({
  schema_version: 1,
  nodes: [
    { id: "t1", type: "trigger", data: { kind: "ig_dm_keyword", ig_account_id: "33333333-3333-4333-8333-333333333333", keywords: ["oi"], match_mode: "contains" } },
    { id: "m1", type: "send_message", data: { text: "Quer?", buttons: [{ id: "b1", title: "Sim" }], timeout_minutes: timeout } },
    { id: "m2", type: "send_message", data: { text: "ok" } },
  ],
  edges: [
    { id: "e1", source: "t1", target: "m1" },
    { id: "e2", source: "m1", target: "m2", sourceHandle: "b1" },
  ],
});

Deno.test("B3.28c: 22023 do banco com tempo sem resposta inválido: 400 com o texto claro e os erros do nó, sem a mensagem do banco", async () => {
  const isca = "O tempo sem resposta GET /flows?token=segredo para pessoa@example.com";
  for (const timeout of [0, 1381, 1.5]) {
    const s = setup({ code: "22023", message: isca });
    const res = await s.handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: timeoutGraph(timeout) })));
    const text = await res.text();
    const body = JSON.parse(text);
    assertEquals([res.status, body.error], [400, TIMEOUT_MESSAGE], String(timeout));
    assertEquals(body.validation_errors.some((e: { code: string; node_id?: string }) => e.code === "timeout_minutes" && e.node_id === "m1"), true);
    for (const bad of ["segredo", "token", "pessoa@example.com", "/flows"]) assertEquals(text.includes(bad), false, bad);
    assertEquals(s.logs.length, 0);
  }
  // 22023 de outro motivo (arquivado, 1 MB) com tempo válido: o 400 de antes
  const other = setup({ code: "22023", message: "Fluxo arquivado não pode ser editado." });
  const res = await other.handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: timeoutGraph(30) })));
  assertEquals([res.status, await res.json()], [400, { error: "Não foi possível salvar este fluxo." }]);
  assertEquals(TIMEOUT_MESSAGE.includes("—"), false);
});

// ---------- L.43: corpo parado ----------

Deno.test("L.43: corpo que manda 1 byte e para: 408 \"A requisição demorou demais.\" no prazo de 60 s do readJson, sem salvar", async () => {
  using time = new FakeTime();
  const { handler, calls } = setup();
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
  const pending = handler(new Request("http://local/mw-flow-save", {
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

// B13c (fix-ig, 05/11): avisos do fluxo de comentário no save (sem leitura de outros gatilhos)
const ACCOUNT = "33333333-3333-4333-8333-333333333333";
// gatilho de comentário, m1 e m2; com edge2 { sourceHandle: "b1" }, m2 só depois do clique no botão de m1
function commentGraph(edge2: Record<string, unknown> = {}): Record<string, unknown> {
  const first = edge2.sourceHandle === "b1" ? { text: "Oi", buttons: [{ id: "b1", title: "Quero" }] } : { text: "Oi" };
  return {
    schema_version: 1,
    nodes: [
      {
        id: "t1",
        type: "trigger",
        data: { kind: "ig_comment", ig_account_id: ACCOUNT, keywords: ["quero"], match_mode: "contains" },
      },
      { id: "m1", type: "send_message", data: first },
      { id: "m2", type: "send_message", data: { text: "E aí?" } },
    ],
    edges: [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "m2", ...edge2 }],
  };
}

Deno.test("B13c: o aviso no save não bloqueia: salva e devolve warnings", async () => {
  const { handler, calls } = setup();
  const res = await handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: commentGraph() })));
  const body = await res.json();
  assertEquals([res.status, calls.length, body.validation_errors], [200, 1, []]);
  assertEquals(body.warnings.map((w: { code: string; node_id: string }) => `${w.code}:${w.node_id}`), ["reply_needed:m2"]);
});

Deno.test("B13c: fluxo certo sem warnings; grafo inválido salva como antes, sem warnings", async () => {
  const ok = setup();
  const res = await ok.handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: commentGraph({ sourceHandle: "b1" }) })));
  const body = await res.json();
  assertEquals([res.status, "warnings" in body, body.validation_errors], [200, false, []]);
  const bad = setup();
  const res2 = await bad.handler(post(JSON.stringify({ flow_id: FLOW_ID, graph: { schema_version: 1, nodes: [] } })));
  const body2 = await res2.json();
  assertEquals([res2.status, "warnings" in body2, bad.calls.length], [200, false, 1]);
});
