import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  attachmentAssetIds,
  attachmentErrors,
  checkChannelLimits,
  commentWarnings,
  type FlowGraphError,
  type FlowGraphErrorCode,
  type TriggerDataReason,
  validateFlowGraph,
  windowWarnings,
} from "./flow-graph.ts";

type Obj = Record<string, unknown>;
type Graph = { schema_version: unknown; nodes: Obj[]; edges: Obj[] };

const ACCOUNT = "11111111-1111-4111-8111-111111111111";
function triggerData(): Obj {
  return { kind: "ig_comment", ig_account_id: ACCOUNT, keywords: ["link"], match_mode: "contains" };
}

// Grafo válido com os 8 tipos de nó; cada teste muda uma coisa numa cópia.
function validGraph(): Graph {
  return {
    schema_version: 1,
    nodes: [
      { id: "gatilho", type: "trigger", position: { x: 0, y: 0 }, data: triggerData() },
      {
        id: "msg",
        type: "send_message",
        data: { text: "Quer o link?", buttons: [{ id: "b_sim", title: "Sim" }, { id: "b_nao", title: "Não" }] },
      },
      { id: "espera", type: "wait_reply", data: { timeout_minutes: 60 } },
      { id: "cond", type: "condition", data: { rules: [{ field: "tag", op: "has", value: "tag-1" }] } },
      { id: "atraso", type: "delay", data: { minutes: 5 } },
      { id: "acao", type: "action", data: { kind: "add_tag", tag_id: "tag-1" } },
      { id: "publica", type: "public_reply", data: { variants: ["Te chamei no direct", "Olha o direct"] } },
      { id: "humano", type: "handoff", data: {} },
      {
        id: "rapidas",
        type: "send_message",
        data: { text: "Escolha", quick_replies: [{ id: "q1", title: "Um" }, { id: "q2", title: "Dois" }] },
      },
      { id: "fim", type: "send_message", data: { text: "Até mais", image_url: "https://exemplo.com/a.png" } },
    ],
    edges: [
      { id: "e1", source: "gatilho", target: "msg" },
      { id: "e2", source: "msg", target: "espera", sourceHandle: "b_sim" },
      { id: "e3", source: "msg", target: "cond", sourceHandle: "b_nao" },
      { id: "e4", source: "espera", target: "atraso", sourceHandle: "reply" },
      { id: "e5", source: "espera", target: "rapidas", sourceHandle: "timeout" },
      { id: "e6", source: "atraso", target: "acao" },
      { id: "e7", source: "acao", target: "publica" },
      { id: "e8", source: "publica", target: "humano" },
      { id: "e9", source: "rapidas", target: "humano", sourceHandle: "q1" },
      { id: "e10", source: "rapidas", target: "humano", sourceHandle: "q2" },
      { id: "e11", source: "cond", target: "humano", sourceHandle: "true" },
      { id: "e12", source: "cond", target: "fim", sourceHandle: "false" },
    ],
  };
}

function node(g: Graph, id: string): Obj {
  const found = g.nodes.find((n) => n.id === id);
  if (!found) throw new Error(`nó ${id} não existe no grafo de teste`);
  return found;
}

function data(g: Graph, id: string): Obj {
  return node(g, id).data as Obj;
}

function codes(input: unknown): FlowGraphErrorCode[] {
  const result = validateFlowGraph(input);
  return result.ok ? [] : result.errors.map((e) => e.code);
}

function mutate(change: (g: Graph) => void): Graph {
  const g = validGraph();
  change(g);
  return g;
}

Deno.test("grafo válido com os 8 tipos de nó", () => {
  const g = validGraph();
  const result = validateFlowGraph(g);

  assert(result.ok, JSON.stringify(result));
  assertEquals(result.graph, g);
  assertEquals(new Set(g.nodes.map((n) => n.type)).size, 8);
});

Deno.test("invalid_shape", () => {
  assertEquals(codes(null), ["invalid_shape"]);
  assertEquals(codes([]), ["invalid_shape"]);
  assertEquals(codes({ schema_version: 1, nodes: [] }), ["invalid_shape"]);
  assertEquals(codes(mutate((g) => (data(g, "fim").text = 42))), ["invalid_shape"]);
  assertEquals(codes(mutate((g) => (node(g, "fim").position = { x: "1", y: 0 }))), ["invalid_shape"]);
  assertEquals(codes(mutate((g) => g.edges.push({ id: "e99", source: "fim" }))), ["invalid_shape"]);
});

Deno.test("schema_version", () => {
  assertEquals(codes(mutate((g) => (g.schema_version = 2))), ["schema_version"]);
});

Deno.test("node_type", () => {
  assertEquals(codes(mutate((g) => (node(g, "fim").type = "foo"))), ["node_type"]);
});

Deno.test("duplicate_id: nó, aresta, botão e resposta rápida", () => {
  assertEquals(codes(mutate((g) => g.nodes.push({ ...node(g, "fim") }))), ["duplicate_id"]);
  assertEquals(
    codes(mutate((g) => g.edges.push({ id: "e1", source: "fim", target: "humano" }))),
    ["duplicate_id"],
  );

  const button = codes(mutate((g) => {
    data(g, "msg").buttons = [{ id: "b_sim", title: "Sim" }, { id: "b_sim", title: "Não" }];
  }));
  assert(button.includes("duplicate_id"), button.join());

  const quick = codes(mutate((g) => {
    data(g, "rapidas").quick_replies = [{ id: "q1", title: "Um" }, { id: "q1", title: "Dois" }];
  }));
  assert(quick.includes("duplicate_id"), quick.join());
});

Deno.test("trigger_count: zero e dois gatilhos", () => {
  assertEquals(
    codes(mutate((g) => {
      g.nodes = g.nodes.filter((n) => n.id !== "gatilho");
      g.edges = g.edges.filter((e) => e.source !== "gatilho");
    })),
    ["trigger_count"],
  );
  assertEquals(
    codes(mutate((g) => {
      g.nodes.push({ id: "gatilho2", type: "trigger", data: triggerData() });
      g.edges.push({ id: "e99", source: "gatilho2", target: "fim" });
    })),
    ["trigger_count"],
  );
});

Deno.test("edge_dangling", () => {
  assertEquals(codes(mutate((g) => g.edges.push({ id: "e99", source: "fim", target: "nao_existe" }))), [
    "edge_dangling",
  ]);
});

Deno.test("edge_handle: handle inexistente, handle em saída padrão e handle ausente", () => {
  assertEquals(codes(mutate((g) => g.edges.push({ id: "e99", source: "fim", target: "humano", sourceHandle: "x" }))), [
    "edge_handle",
  ]);
  assertEquals(codes(mutate((g) => (g.edges[0].sourceHandle = "x"))), ["edge_handle", "missing_edge"]);
  assertEquals(codes(mutate((g) => delete g.edges[10].sourceHandle)), ["edge_handle", "missing_edge"]);
});

Deno.test("sourceHandle null em nó de saída padrão é válido e volta sem o campo", () => {
  const g = mutate((g) => (g.edges[0].sourceHandle = null));
  const result = validateFlowGraph(g);

  assert(result.ok, JSON.stringify(result));
  assertEquals(result.graph.edges[0], { id: "e1", source: "gatilho", target: "msg" });
  assert(!("sourceHandle" in result.graph.edges[0]));
  assertEquals(g.edges[0].sourceHandle, null);
});

Deno.test("sourceHandle null em nó com botões conta como saída padrão e gera edge_handle", () => {
  assertEquals(codes(mutate((g) => (g.edges[1].sourceHandle = null))), ["edge_handle", "missing_edge"]);
});

Deno.test("missing_edge", () => {
  assertEquals(codes(mutate((g) => (g.edges = g.edges.filter((e) => e.id !== "e10")))), ["missing_edge"]);
});

Deno.test("duplicate_edge", () => {
  assertEquals(codes(mutate((g) => g.edges.push({ id: "e99", source: "atraso", target: "fim" }))), [
    "duplicate_edge",
  ]);
});

Deno.test("terminal_edge", () => {
  assertEquals(codes(mutate((g) => g.edges.push({ id: "e99", source: "humano", target: "fim" }))), [
    "terminal_edge",
  ]);
});

Deno.test("unreachable", () => {
  assertEquals(codes(mutate((g) => g.nodes.push({ id: "solto", type: "delay", data: { minutes: 1 } }))), [
    "unreachable",
  ]);
});

Deno.test("cycle", () => {
  const result = validateFlowGraph(mutate((g) => g.edges.push({ id: "e99", source: "fim", target: "msg" })));
  assertEquals(result.ok ? [] : result.errors, [
    { code: "cycle", message: 'A aresta "e99" fecha um ciclo no fluxo.', node_id: "fim", edge_id: "e99" },
  ]);
});

Deno.test("text_length", () => {
  assertEquals(codes(mutate((g) => (data(g, "fim").text = " "))), ["text_length"]);
  assertEquals(codes(mutate((g) => (data(g, "fim").text = "a".repeat(1001)))), ["text_length"]);
  assertEquals(codes(mutate((g) => (data(g, "fim").text = "a".repeat(1000)))), []);
});

Deno.test("buttons_limit", () => {
  assertEquals(
    codes(mutate((g) => {
      (data(g, "msg").buttons as Obj[]).push({ id: "b3", title: "Três" }, { id: "b4", title: "Quatro" });
      g.edges.push(
        { id: "e98", source: "msg", target: "humano", sourceHandle: "b3" },
        { id: "e99", source: "msg", target: "humano", sourceHandle: "b4" },
      );
    })),
    ["buttons_limit"],
  );
});

Deno.test("quick_replies_limit", () => {
  assertEquals(
    codes(mutate((g) => {
      const list = data(g, "rapidas").quick_replies as Obj[];
      for (let i = 3; i <= 14; i++) {
        list.push({ id: `q${i}`, title: `Opção ${i}` });
        g.edges.push({ id: `eq${i}`, source: "rapidas", target: "humano", sourceHandle: `q${i}` });
      }
    })),
    ["quick_replies_limit"],
  );
});

Deno.test("button_title", () => {
  assertEquals(codes(mutate((g) => ((data(g, "msg").buttons as Obj[])[0].title = ""))), ["button_title"]);
  assertEquals(codes(mutate((g) => ((data(g, "msg").buttons as Obj[])[0].title = "a".repeat(21)))), [
    "button_title",
  ]);
});

Deno.test("quick_reply_title", () => {
  assertEquals(codes(mutate((g) => ((data(g, "rapidas").quick_replies as Obj[])[0].title = ""))), [
    "quick_reply_title",
  ]);
  assertEquals(codes(mutate((g) => ((data(g, "rapidas").quick_replies as Obj[])[1].title = "a".repeat(21)))), [
    "quick_reply_title",
  ]);
});

Deno.test("buttons_and_quick_replies", () => {
  assertEquals(
    codes(mutate((g) => {
      data(g, "msg").quick_replies = [{ id: "q9", title: "Nove" }];
      g.edges.push({ id: "e99", source: "msg", target: "humano", sourceHandle: "q9" });
    })),
    ["buttons_and_quick_replies"],
  );
});

// B3.13: botão de link
const link = (id: string, url = "https://exemplo.com/produto?id=1") => ({ id, title: "Ver site", type: "url", url });

Deno.test("botão de link: só links não exige aresta e aceita a saída padrão", () => {
  assertEquals(codes(mutate((g) => (data(g, "fim").buttons = [link("l1"), link("l2")]))), []);
  assertEquals(
    codes(mutate((g) => {
      data(g, "fim").buttons = [link("l1")];
      g.nodes.push({ id: "depois", type: "send_message", data: { text: "Depois do link" } });
      g.edges.push({ id: "e99", source: "fim", target: "depois", sourceHandle: null });
    })),
    [],
  );
  // handle de link não existe
  assertEquals(
    codes(mutate((g) => {
      data(g, "fim").buttons = [link("l1")];
      g.edges.push({ id: "e99", source: "fim", target: "humano", sourceHandle: "l1" });
    })),
    ["edge_handle"],
  );
});

Deno.test("botão de link: misto exige aresta só do postback", () => {
  assertEquals(codes(mutate((g) => (data(g, "msg").buttons as Obj[]).push(link("l1")))), []);
  assertEquals(
    codes(mutate((g) => (data(g, "msg").buttons = [{ id: "b_sim", title: "Sim", type: "postback" }, link("l1")]))),
    ["edge_handle"],
  );
  assertEquals(
    codes(mutate((g) => {
      (data(g, "msg").buttons as Obj[]).push(link("l1"));
      g.edges.push({ id: "e99", source: "msg", target: "humano", sourceHandle: null });
    })),
    ["edge_handle"],
  );
  assertEquals(
    codes(mutate((g) => {
      (data(g, "msg").buttons as Obj[]).push(link("l1"));
      g.edges = g.edges.filter((e) => e.id !== "e3");
    })),
    ["missing_edge", "unreachable", "unreachable"],
  );
});

Deno.test("button_url", () => {
  const base = "https://exemplo.com/";
  for (const url of ["http://exemplo.com", "https://exemplo.com/a b", " https://exemplo.com", "exemplo.com", "", base + "a".repeat(1981)]) {
    assertEquals(codes(mutate((g) => (data(g, "fim").buttons = [link("l1", url)]))), ["button_url"], url.slice(0, 40));
  }
  assertEquals(codes(mutate((g) => (data(g, "fim").buttons = [link("l1", base + "a".repeat(1980))]))), []);
});

Deno.test("quick_reply_url", () => {
  assertEquals(
    codes(mutate((g) => ((data(g, "rapidas").quick_replies as Obj[])[0] = { ...link("q1"), title: "Um" }))),
    ["quick_reply_url"],
  );
});

Deno.test("link_text_length: até 640 só quando há link", () => {
  assertEquals(
    codes(mutate((g) => Object.assign(data(g, "fim"), { text: "a".repeat(641), buttons: [link("l1")] }))),
    ["link_text_length"],
  );
  assertEquals(codes(mutate((g) => Object.assign(data(g, "fim"), { text: "a".repeat(640), buttons: [link("l1")] }))), []);
  assertEquals(codes(mutate((g) => (data(g, "msg").text = "a".repeat(1000)))), []);
});

Deno.test("buttons_limit com link: mensagem do modelo de botões", () => {
  const result = validateFlowGraph(mutate((g) => (data(g, "fim").buttons = [1, 2, 3, 4].map((i) => link(`l${i}`)))));
  assert(!result.ok);
  assertEquals(result.errors.map((e) => e.code), ["buttons_limit"]);
  assert(result.errors[0].message.includes("no máximo 3 botões no total"), result.errors[0].message);
});

Deno.test("botão com type ou url fora do formato: invalid_shape", () => {
  const cases: Obj[] = [
    { id: "l1", title: "a", type: "foo" },
    { id: "l1", title: "a", type: "url" },
    { id: "l1", title: "a", type: "url", url: 42 },
    { id: "l1", title: "a", url: "https://exemplo.com" },
    { id: "l1", title: "a", type: "postback", url: "https://exemplo.com" },
  ];
  for (const button of cases) {
    assertEquals(codes(mutate((g) => (data(g, "fim").buttons = [button]))), ["invalid_shape"], JSON.stringify(button));
  }
});

Deno.test("delay_minutes", () => {
  for (const minutes of [0, 1.5, 10081]) {
    assertEquals(codes(mutate((g) => (data(g, "atraso").minutes = minutes))), ["delay_minutes"], `${minutes}`);
  }
  assertEquals(codes(mutate((g) => (data(g, "atraso").minutes = 10080))), []);
});

// B3.21: atraso em segundos; o legado minutes continua aceito na validação que o motor roda
function withDelay(delay: Obj): Graph {
  return mutate((g) => (node(g, "atraso").data = delay));
}

Deno.test("delay em seconds: estrutural de 1 a 604800, inteiro; seconds e minutes juntos ou nenhum é invalid_shape", () => {
  for (const seconds of [1, 10, 82800, 82801, 604800]) {
    assertEquals(codes(withDelay({ seconds })), [], `${seconds}`);
  }
  for (const seconds of [0, 1.5, 604801]) {
    const result = validateFlowGraph(withDelay({ seconds }));
    assertEquals(result.ok ? [] : result.errors.map((e) => [e.code, e.reason]), [["delay_seconds", "invalid"]], `${seconds}`);
  }
  for (const delay of [{ seconds: 10, minutes: 1 }, {}, { seconds: "10" }]) {
    assertEquals(codes(withDelay(delay)), ["invalid_shape"], JSON.stringify(delay));
  }
  // versão publicada antes da B3.21: o motor ainda aceita
  assertEquals(codes(withDelay({ minutes: 10080 })), []);
});

function channel(delay: Obj): FlowGraphError[] {
  const g = withDelay(delay);
  // o image_url do grafo base é legado e o editor recusa (teste próprio da B3.20c): fora daqui, para isolar o atraso
  delete (node(g, "fim").data as Obj).image_url;
  const result = validateFlowGraph(g);
  if (!result.ok) throw new Error(JSON.stringify(result.errors));
  return checkChannelLimits(result.graph);
}

Deno.test("checkChannelLimits: seconds de 10 a 82800 e minutes legado até 1380; fora disso, delay_seconds", () => {
  for (const delay of [{ seconds: 10 }, { seconds: 82800 }, { minutes: 1380 }]) {
    assertEquals(channel(delay), [], JSON.stringify(delay));
  }
  assertEquals(channel({ seconds: 9 }), [{
    code: "delay_seconds",
    message: 'O atraso do nó "atraso" precisa ser um número inteiro de 10 a 82800 segundos.',
    node_id: "atraso",
    reason: "invalid",
  }]);
  const over = 'O atraso do nó "atraso" passa de 23 horas. No Instagram, a mensagem só sai até 24 horas depois da ' +
    "última mensagem do contato.";
  for (const delay of [{ seconds: 82801 }, { minutes: 1381 }]) {
    assertEquals(channel(delay), [{ code: "delay_seconds", message: over, node_id: "atraso", reason: "over_window_limit" }]);
  }
});

// grafo linear para os avisos: gatilho, depois os nós na ordem; [origem, destino, handle] para arestas extras
function flow(kind: string, nodes: Obj[], extra: [string, string, string?][] = [], chain = true): Graph {
  const all = [{ id: "t", type: "trigger", data: { ...triggerData(), kind } }, ...nodes];
  const edges: Obj[] = [];
  if (chain) {
    for (let i = 1; i < all.length; i++) edges.push({ id: `c${i}`, source: all[i - 1].id, target: all[i].id });
  }
  extra.forEach(([source, target, sourceHandle], i) => edges.push({ id: `x${i}`, source, target, sourceHandle }));
  return { schema_version: 1, nodes: all, edges };
}
const day23 = (id: string): Obj => ({ id, type: "delay", data: { seconds: 82800 } });
const msg = (id: string, extra: Obj = {}): Obj => ({ id, type: "send_message", data: { text: "Oi", ...extra } });

function warned(g: Graph): string[] {
  const result = validateFlowGraph(g);
  if (!result.ok) throw new Error(JSON.stringify(result.errors));
  return windowWarnings(result.graph).map((w) => `${w.code}:${w.node_id}`);
}

Deno.test("delay_window: 2 x 23 h até a mensagem avisa; 23 h não; texto do aviso", () => {
  assertEquals(warned(flow("ig_dm_keyword", [day23("d1"), day23("d2"), msg("m")])), ["delay_window:m"]);
  assertEquals(warned(flow("ig_dm_keyword", [day23("d1"), msg("m")])), []);
  const result = validateFlowGraph(flow("ig_dm_keyword", [day23("d1"), day23("d2"), msg("m")]));
  assert(result.ok);
  assertEquals(windowWarnings(result.graph)[0].message, "Esta mensagem pode chegar mais de 24 horas depois da última " +
    "mensagem do contato. O Instagram só deixa enviar se ele responder antes.");
});

Deno.test("delay_window: a 1ª mensagem de comentário (private reply) não avisa; a seguinte sim", () => {
  assertEquals(warned(flow("ig_comment", [day23("d1"), day23("d2"), msg("m1")])), []);
  assertEquals(warned(flow("ig_comment", [msg("m1"), day23("d1"), day23("d2"), msg("m2")])), ["delay_window:m2"]);
});

Deno.test("delay_window: wait_reply pela saída reply zera e pela timeout soma o tempo de espera", () => {
  const g = flow("ig_dm_keyword", [
    day23("d1"),
    { id: "w", type: "wait_reply", data: { timeout_minutes: 1440 } },
    msg("viaReply"),
    msg("viaTimeout"),
  ], [["t", "d1"], ["d1", "w"], ["w", "viaReply", "reply"], ["w", "viaTimeout", "timeout"]], false);
  assertEquals(warned(g), ["delay_window:viaTimeout"]);
});

Deno.test("delay_window: ramificação vale o maior caminho", () => {
  const g = flow("ig_dm_keyword", [
    { id: "cond", type: "condition", data: { rules: [{ field: "tag", op: "has", value: "tag-1" }] } },
    day23("d1"),
    day23("d2"),
    msg("m"),
  ], [["t", "cond"], ["cond", "d1", "true"], ["d1", "d2"], ["d2", "m"], ["cond", "m", "false"]], false);
  assertEquals(warned(g), ["delay_window:m"]);
});

Deno.test("delay_window: clique em botão de escolha ou quick reply zera; botão de link não zera", () => {
  const link = { buttons: [{ id: "l1", title: "Site", type: "url", url: "https://exemplo.com" }] };
  assertEquals(warned(flow("ig_dm_keyword", [day23("d1"), msg("m1", link), day23("d2"), msg("m2")])), ["delay_window:m2"]);
  const choice = (extra: Obj, handle: string) =>
    flow("ig_dm_keyword", [day23("d1"), msg("m1", extra), day23("d2"), msg("m2")],
      [["t", "d1"], ["d1", "m1"], ["m1", "d2", handle], ["d2", "m2"]], false);
  assertEquals(warned(choice({ buttons: [{ id: "b1", title: "Sim" }] }, "b1")), []);
  assertEquals(warned(choice({ quick_replies: [{ id: "q1", title: "Sim" }] }, "q1")), []);
});

Deno.test("B3.21b: avisos a 15 s do limite (folga do cron): 86400 e 86385 avisam, 86384 não; idem 604800", () => {
  const delay = (id: string, seconds: number): Obj => ({ id, type: "delay", data: { seconds } });
  const dm = (rest: number) => flow("ig_dm_keyword", [day23("d1"), delay("d2", rest), msg("m")]);
  assertEquals(warned(dm(86400 - 82800)), ["delay_window:m"]);
  assertEquals(warned(dm(86385 - 82800)), ["delay_window:m"]);
  assertEquals(warned(dm(86384 - 82800)), []);
  const days = Array.from({ length: 7 }, (_, i) => day23(`d${i}`));
  const comment = (rest: number) => flow("ig_comment", [...days, delay("resto", rest), msg("m")]);
  assertEquals(warned(comment(604800 - 7 * 82800)), ["private_reply_expiry:m"]);
  assertEquals(warned(comment(604785 - 7 * 82800)), ["private_reply_expiry:m"]);
  assertEquals(warned(comment(604784 - 7 * 82800)), []);
});

Deno.test("private_reply_expiry: 1ª mensagem de comentário com 8 x 23 h avisa, com 7 não; DM não usa", () => {
  const days = (n: number) => Array.from({ length: n }, (_, i) => day23(`d${i}`));
  assertEquals(warned(flow("ig_comment", [...days(8), msg("m")])), ["private_reply_expiry:m"]);
  assertEquals(warned(flow("ig_comment", [...days(7), msg("m")])), []);
  assertEquals(warned(flow("ig_dm_keyword", [...days(8), msg("m")])), ["delay_window:m"]);
  const result = validateFlowGraph(flow("ig_comment", [...days(8), msg("m")]));
  assert(result.ok);
  assertEquals(windowWarnings(result.graph)[0].message, "Esta mensagem pode sair mais de 7 dias depois do comentário. " +
    "O Instagram só aceita resposta privada até 7 dias.");
});

Deno.test("timeout_minutes", () => {
  for (const minutes of [0, 2.5, 1441]) {
    assertEquals(codes(mutate((g) => (data(g, "espera").timeout_minutes = minutes))), ["timeout_minutes"], `${minutes}`);
  }
  assertEquals(codes(mutate((g) => (data(g, "espera").timeout_minutes = 1440))), []);
});

Deno.test("condition_rules", () => {
  assertEquals(codes(mutate((g) => (data(g, "cond").rules = []))), ["condition_rules"]);
  assertEquals(codes(mutate((g) => (data(g, "cond").rules = [{ field: "tag", op: "x", value: "t" }]))), [
    "condition_rules",
  ]);
  assertEquals(codes(mutate((g) => (data(g, "cond").rules = [{ field: "tag", op: "not_has", value: "" }]))), [
    "condition_rules",
  ]);
});

Deno.test("condition_rules: follows_account (B45)", () => {
  for (const op of ["is", "is_not"]) {
    assertEquals(codes(mutate((g) => (data(g, "cond").rules = [{ field: "follows_account", op }]))), []);
  }
  assertEquals(
    codes(mutate((g) => (data(g, "cond").rules = [{ field: "follows_account", op: "is" }, { field: "tag", op: "has", value: "t" }]))),
    [],
  );
  for (const rule of [{ field: "follows_account", op: "has" }, { field: "follows_account", op: "is", value: "x" }, { field: "follows", op: "is" }]) {
    assertEquals(codes(mutate((g) => (data(g, "cond").rules = [rule]))), ["condition_rules"]);
  }
});

Deno.test("action_data", () => {
  assertEquals(codes(mutate((g) => delete data(g, "acao").tag_id)), ["action_data"]);
  assertEquals(codes(mutate((g) => (node(g, "acao").data = { kind: "set_field", value: 1 }))), ["action_data"]);
  assertEquals(codes(mutate((g) => (node(g, "acao").data = { kind: "notify", message: " " }))), ["action_data"]);
  assertEquals(codes(mutate((g) => (node(g, "acao").data = { kind: "foo" }))), ["action_data"]);
  assertEquals(codes(mutate((g) => (node(g, "acao").data = { kind: "pause_automation" }))), []);
});

Deno.test("public_reply_variants", () => {
  assertEquals(codes(mutate((g) => (data(g, "publica").variants = []))), ["public_reply_variants"]);
  assertEquals(codes(mutate((g) => (data(g, "publica").variants = ["ok", ""]))), ["public_reply_variants"]);
  assertEquals(codes(mutate((g) => (data(g, "publica").variants = ["a".repeat(1001)]))), ["public_reply_variants"]);
});

Deno.test("vários erros voltam juntos", () => {
  const g = mutate((g) => {
    g.schema_version = 2;
    data(g, "fim").text = "";
    data(g, "atraso").minutes = 0;
    g.edges.push({ id: "e99", source: "humano", target: "fim" });
    g.nodes.push({ id: "solto", type: "handoff", data: {} });
  });
  assertEquals(codes(g), ["schema_version", "delay_minutes", "text_length", "terminal_edge", "unreachable"]);
});

Deno.test("invalid_id: id com \\u0000 não satisfaz a saída true da condição", () => {
  const g = mutate((g) => {
    g.edges = g.edges.filter((e) => e.id !== "e11");
    g.nodes.push({ id: "cond\u0000true", type: "delay", data: { minutes: 1 } });
    g.edges.push({ id: "e99", source: "cond\u0000true", target: "humano" });
  });
  assertEquals(codes(g), ["invalid_id", "edge_dangling", "missing_edge"]);
  const result = validateFlowGraph(g);
  assert(!result.ok);
  assertEquals(result.errors[2].node_id, "cond");
});

Deno.test("invalid_id: aresta, handle e botão fora do padrão", () => {
  assertEquals(codes(mutate((g) => (g.edges[9].id = "e 10"))), ["invalid_id", "missing_edge"]);
  assertEquals(codes(mutate((g) => (g.edges[9].sourceHandle = "q2!"))), ["invalid_id", "missing_edge"]);
  assertEquals(codes(mutate((g) => ((data(g, "msg").buttons as Obj[])[0].id = "x".repeat(65)))), ["invalid_id"]);
});

Deno.test("set_field com value Infinity: action_data", () => {
  const g = mutate((g) => (node(g, "acao").data = { kind: "set_field", field_key: "cidade", value: Infinity }));
  assertEquals(codes(g), ["action_data"]);
  assertEquals(codes(JSON.parse(JSON.stringify(validGraph()).replace('"tag_id":"tag-1"}', '"tag_id":"tag-1","value":1e400}'))), [
    "action_data",
  ]);
});

Deno.test("buttons com posição vazia: invalid_shape sem exceção", () => {
  const result = validateFlowGraph(mutate((g) => (data(g, "fim").buttons = new Array(1))));
  // erro do nó, não o invalid_shape genérico do catch
  assertEquals(result.ok ? [] : result.errors.map((e) => [e.code, e.node_id]), [["invalid_shape", "fim"]]);
  assertEquals(codes(mutate((g) => (data(g, "fim").quick_replies = [null]))), ["invalid_shape"]);
});

Deno.test("texto de 8 MiB: text_length sem exceção", () => {
  assertEquals(codes(mutate((g) => (data(g, "fim").text = "a".repeat(8 * 1024 * 1024)))), ["text_length"]);
});

Deno.test("20 entradas malformadas: nenhuma lança", () => {
  const hostile = (change: (g: Graph) => void) => mutate(change);
  const inputs: unknown[] = [
    undefined,
    null,
    42,
    "grafo",
    [],
    { schema_version: 1, nodes: {}, edges: [] },
    { schema_version: 1, nodes: new Array(3), edges: new Array(2) },
    { schema_version: 1, nodes: [null, 1, "x", []], edges: [null, 1, "x", []] },
    hostile((g) => (node(g, "fim").data = [])),
    hostile((g) => (node(g, "fim").data = null)),
    hostile((g) => (data(g, "msg").buttons = "botões")),
    hostile((g) => (data(g, "rapidas").quick_replies = new Array(2))),
    hostile((g) => (data(g, "cond").rules = new Array(1))),
    hostile((g) => (data(g, "publica").variants = new Array(1))),
    hostile((g) => (data(g, "publica").variants = [1, {}])),
    hostile((g) => (g.edges[0].sourceHandle = 5)),
    hostile((g) => (node(g, "fim").id = { toString: () => "fim" })),
    hostile((g) => (node(g, "fim").id = "x".repeat(8 * 1024 * 1024))),
    { schema_version: 1, get nodes() { throw new Error("getter hostil"); }, edges: [] },
    new Proxy({}, { get: () => { throw new Error("proxy hostil"); } }),
  ];
  assertEquals(inputs.length, 20);
  for (const [i, input] of inputs.entries()) {
    let result;
    try {
      result = validateFlowGraph(input);
    } catch (err) {
      throw new Error(`entrada ${i} lançou: ${err}`);
    }
    assert(!result.ok, `entrada ${i} passou como válida`);
    assert(result.errors.length > 0, `entrada ${i} sem erros`);
  }
});

function triggerCodes(change: Obj): FlowGraphErrorCode[] {
  return codes(mutate((g) => (node(g, "gatilho").data = { ...triggerData(), ...change })));
}

Deno.test("trigger: configurações válidas", () => {
  assertEquals(triggerCodes({ match_mode: "any", keywords: [], media_id: "17890000000000001" }), []);
  assertEquals(triggerCodes({ kind: "ig_dm_keyword", match_mode: "exact", keywords: ["oi", "Olá"] }), []);
  assertEquals(triggerCodes({ kind: "ig_dm_keyword", match_mode: "any", keywords: [] }), []);
});

Deno.test("trigger: data sem os campos é invalid_shape", () => {
  assertEquals(codes(mutate((g) => (node(g, "gatilho").data = {}))), ["invalid_shape"]);
  assertEquals(triggerCodes({ keywords: [1] }), ["invalid_shape"]);
  assertEquals(triggerCodes({ keywords: new Array(1) }), ["invalid_shape"]);
});

Deno.test("trigger_data: kind fora da lista", () => {
  assertEquals(triggerCodes({ kind: "ig_story_reply" }), ["trigger_data"]);
});

Deno.test("trigger_data: ig_account_id não uuid", () => {
  assertEquals(triggerCodes({ ig_account_id: "conta-1" }), ["trigger_data"]);
});

Deno.test("trigger_data: media_id em ig_dm_keyword", () => {
  assertEquals(triggerCodes({ kind: "ig_dm_keyword", media_id: "17890000000000001" }), ["trigger_data"]);
});

function triggerMessages(change: Obj): string[] {
  const result = validateFlowGraph(mutate((g) => (node(g, "gatilho").data = { ...triggerData(), ...change })));
  return result.ok ? [] : result.errors.map((e) => e.message);
}

Deno.test("post_mode: combinações válidas e gatilho sem post_mode como antes", () => {
  assertEquals(triggerCodes({ post_mode: "any" }), []);
  assertEquals(triggerCodes({ post_mode: "specific", media_id: "17890000000000001" }), []);
  assertEquals(triggerCodes({ post_mode: "next" }), []);
  assertEquals(triggerCodes({ post_mode: "next", armed_from: "2026-10-10T18:30:00-03:00" }), []);
  assertEquals(triggerCodes({ post_mode: "next", armed_from: "2026-10-10T21:30Z" }), []);
  assertEquals(triggerCodes({ post_mode: "next", armed_from: "2026-10-10T21:30:00.123456+00:00" }), []);
  // armed_from no passado é aceito (o publish avisa)
  assertEquals(triggerCodes({ post_mode: "next", armed_from: "2020-01-01T00:00:00Z" }), []);
  assertEquals(triggerCodes({ kind: "ig_dm_keyword", post_mode: "any" }), []);
  assertEquals(triggerCodes({ media_id: "17890000000000001" }), []);
});

Deno.test("post_mode: erros com mensagem", () => {
  assertEquals(triggerMessages({ post_mode: "proximo" }), ['O gatilho "gatilho" tem um modo de post desconhecido.']);
  assertEquals(triggerMessages({ kind: "ig_dm_keyword", post_mode: "next" }), [
    'O gatilho de DM "gatilho" não aceita escolha de post.',
  ]);
  assertEquals(triggerMessages({ post_mode: "specific" }), ['Escolha o post do gatilho "gatilho".']);
  for (const mode of ["any", "next"]) {
    assertEquals(triggerMessages({ post_mode: mode, media_id: "17890000000000001" }), [
      'O gatilho "gatilho" só usa post escolhido no modo post específico.',
    ]);
  }
  assertEquals(triggerCodes({ post_mode: 1 }), ["invalid_shape"]);
});

Deno.test("armed_from: só em next, com data e hora com fuso", () => {
  for (const change of [{ armed_from: "2026-10-10T18:30:00Z" }, { post_mode: "any", armed_from: "2026-10-10T18:30:00Z" }]) {
    assertEquals(triggerMessages(change), ['O gatilho "gatilho" só usa horário de início no modo próximo post.']);
  }
  const invalidas = [
    "2026-10-10T18:30:00", // sem fuso
    "2026-10-10 18:30:00Z", // espaço no lugar do T
    "2026-10-10", // sem hora
    "2026-02-30T10:00:00Z", // dia fora do calendário
    "2026-10-10T24:00:00Z",
    "2026-10-10T18:60:00Z",
    "2026-10-10T18:30:00+15:00",
    "2026-10-10T18:30:00.1234567Z",
    "amanhã",
    "",
  ];
  for (const armed_from of invalidas) {
    assertEquals(triggerMessages({ post_mode: "next", armed_from }), [
      'O gatilho "gatilho" tem um horário de início inválido. Use data e hora com fuso.',
    ], armed_from);
  }
  assertEquals(triggerCodes({ post_mode: "next", armed_from: 1700000000 }), ["invalid_shape"]);
});

// B3.14b: cada caso de trigger_data com o code e a message de sempre e o reason próprio
Deno.test("trigger_data: reason por caso, code e message iguais", () => {
  const cases: [Obj, string, TriggerDataReason][] = [
    [{ kind: "ig_story_reply" }, 'O gatilho "gatilho" tem um tipo desconhecido.', "unknown_kind"],
    [{ ig_account_id: "conta-1" }, 'O gatilho "gatilho" precisa de uma conta do Instagram válida.', "invalid_account"],
    [{ kind: "ig_dm_keyword", media_id: "17890000000000001" }, 'O gatilho de DM "gatilho" não aceita post específico.',
      "dm_media_id"],
    [{ media_id: "post 1" }, 'O gatilho "gatilho" tem um post inválido.', "invalid_media_id"],
    [{ post_mode: "proximo" }, 'O gatilho "gatilho" tem um modo de post desconhecido.', "unknown_post_mode"],
    [{ kind: "ig_dm_keyword", post_mode: "next" }, 'O gatilho de DM "gatilho" não aceita escolha de post.', "dm_post_mode"],
    [{ post_mode: "specific" }, 'Escolha o post do gatilho "gatilho".', "missing_media_id"],
    [{ post_mode: "next", media_id: "17890000000000001" },
      'O gatilho "gatilho" só usa post escolhido no modo post específico.', "media_id_not_specific"],
    [{ armed_from: "2026-10-10T18:30:00Z" }, 'O gatilho "gatilho" só usa horário de início no modo próximo post.',
      "armed_from_not_next"],
    [{ post_mode: "next", armed_from: "amanhã" },
      'O gatilho "gatilho" tem um horário de início inválido. Use data e hora com fuso.', "invalid_armed_from"],
    [{ match_mode: "regex" }, 'O gatilho "gatilho" tem um modo de comparação desconhecido.', "unknown_match_mode"],
    [{ match_mode: "any" }, 'O gatilho "gatilho" com modo "any" não usa palavras-chave.', "any_with_keywords"],
    [{ keywords: [] }, 'O gatilho "gatilho" precisa de pelo menos uma palavra-chave.', "missing_keywords"],
    [{ keywords: Array.from({ length: 21 }, (_, i) => `palavra${i}`) },
      'O gatilho "gatilho" pode ter no máximo 20 palavras-chave.', "too_many_keywords"],
    [{ keywords: [" "] }, 'A palavra-chave 1 do gatilho "gatilho" precisa ter de 1 a 50 caracteres.', "keyword_length"],
    [{ keywords: ["Promoção", "promocao"] }, 'A palavra-chave 2 do gatilho "gatilho" está repetida.', "duplicate_keyword"],
  ];
  for (const [change, message, reason] of cases) {
    const result = validateFlowGraph(mutate((g) => (node(g, "gatilho").data = { ...triggerData(), ...change })));
    assertEquals(result.ok ? [] : result.errors, [{ code: "trigger_data", message, node_id: "gatilho", reason }], reason);
  }
  // erro de outro code não tem reason
  const other = validateFlowGraph(mutate((g) => (data(g, "fim").text = "")));
  assert(!other.ok && other.errors.length > 0 && other.errors.every((e) => !("reason" in e)));
});

Deno.test("trigger_data: any com keywords e contains/exact sem keywords", () => {
  assertEquals(triggerCodes({ match_mode: "any" }), ["trigger_data"]);
  assertEquals(triggerCodes({ match_mode: "contains", keywords: [] }), ["trigger_data"]);
  assertEquals(triggerCodes({ match_mode: "exact", keywords: [] }), ["trigger_data"]);
});

Deno.test("trigger_data: mais de 20 keywords", () => {
  assertEquals(triggerCodes({ keywords: Array.from({ length: 21 }, (_, i) => `palavra${i}`) }), ["trigger_data"]);
  assertEquals(triggerCodes({ keywords: Array.from({ length: 20 }, (_, i) => `palavra${i}`) }), []);
});

Deno.test("trigger_data: keyword vazia ou acima de 50 caracteres", () => {
  assertEquals(triggerCodes({ keywords: [" "] }), ["trigger_data"]);
  assertEquals(triggerCodes({ keywords: ["a".repeat(51)] }), ["trigger_data"]);
  assertEquals(triggerCodes({ keywords: ["a".repeat(50)] }), []);
});

Deno.test("trigger_data: keyword repetida ignorando caixa e acento", () => {
  assertEquals(triggerCodes({ keywords: ["Promoção", "promocao"] }), ["trigger_data"]);
  assertEquals(triggerCodes({ keywords: ["LINK", "link "] }), ["trigger_data"]);
});

Deno.test("rules com posição vazia: invalid_shape", () => {
  assertEquals(codes(mutate((g) => (data(g, "cond").rules = new Array(1)))), ["invalid_shape"]);
  assertEquals(codes(mutate((g) => (data(g, "cond").rules = [{ field: "tag", op: "has", value: "t" }, null]))), [
    "invalid_shape",
  ]);
});

Deno.test("determinismo: mesma entrada, mesma saída", () => {
  const g = mutate((g) => {
    data(g, "cond").rules = [];
    g.edges.push({ id: "e99", source: "fim", target: "msg" }, { id: "e98", source: "fim", target: "nao_existe" });
    g.nodes.push({ id: "x", type: "foo", data: {} });
  });
  const first = validateFlowGraph(structuredClone(g));
  const second = validateFlowGraph(structuredClone(g));

  assertEquals(first, second);
  assert(!first.ok);
  assert(first.errors.every((e) => !e.message.includes("—") && !e.message.includes("–")));
});

// ---------- B3.20c: anexos e image_url legado ----------

const A1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const A2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const ids = (n: number) => Array.from({ length: n }, (_, i) => `${String(i).padStart(8, "0")}-0000-4000-8000-000000000000`);
function withFim(data: Obj): Graph {
  return mutate((g) => (node(g, "fim").data = data));
}
function errorsOf(input: unknown): FlowGraphError[] {
  const r = validateFlowGraph(input);
  return r.ok ? [] : r.errors;
}

Deno.test("image_url: aceito no modo do motor (validateFlowGraph) e recusado no do editor (checkChannelLimits)", () => {
  const g = validGraph();
  assertEquals((node(g, "fim").data as Obj).image_url, "https://exemplo.com/a.png");
  const motor = validateFlowGraph(g);
  assert(motor.ok, "o motor continua aceitando fluxo publicado com image_url");
  assertEquals(checkChannelLimits(motor.graph), [{
    code: "image_url_legacy",
    message: 'O nó "fim" usa image_url, que não é mais aceito. Anexe a imagem pelo upload ou por link.',
    node_id: "fim",
  }]);
});

Deno.test("attachments válidos: 1 a 10 imagens ou 1 arquivo; text vazio e listas vazias do editor não contam", () => {
  const cases: Obj[] = [
    { attachments: [{ type: "image", asset_id: A1 }] },
    { attachments: ids(10).map((asset_id) => ({ type: "image", asset_id })) },
    { attachments: [{ type: "file", asset_id: A1 }] },
    { attachments: [{ type: "video", asset_id: A1 }] },
    { attachments: [{ type: "audio", asset_id: A1.toUpperCase() }] },
    { attachments: [{ type: "image", asset_id: A1 }], text: "  ", buttons: [], quick_replies: [] },
  ];
  for (const data of cases) {
    const r = validateFlowGraph(withFim(data));
    assert(r.ok, JSON.stringify(r));
    assertEquals(checkChannelLimits(r.graph), [], JSON.stringify(data).slice(0, 80));
  }
});

Deno.test("attachments: quantidade fora de 1 a 10 imagens ou 1 arquivo → attachments_count com o texto exato", () => {
  const message = 'O nó "fim" pode ter de 1 a 10 imagens ou 1 arquivo.';
  const cases: Obj[][] = [
    [],
    ids(11).map((asset_id) => ({ type: "image", asset_id })),
    [{ type: "file", asset_id: A1 }, { type: "file", asset_id: A2 }],
    [{ type: "image", asset_id: A1 }, { type: "video", asset_id: A2 }],
    [{ type: "audio", asset_id: A1 }, { type: "audio", asset_id: A2 }],
  ];
  for (const attachments of cases) {
    assertEquals(errorsOf(withFim({ attachments })), [{ code: "attachments_count", message, node_id: "fim" }],
      `${attachments.length} anexos`);
  }
});

Deno.test("attachments com texto, botões ou respostas rápidas → attachments_with_content com o texto exato", () => {
  const message = 'O nó "fim" com mídia não pode ter texto, botões nem respostas rápidas.';
  const attachments = [{ type: "image", asset_id: A1 }];
  for (const extra of [{ text: "Oi" }, { buttons: [{ id: "b1", title: "Sim" }] }, { quick_replies: [{ id: "q1", title: "Um" }] }]) {
    const found = errorsOf(withFim({ attachments, ...extra })).filter((e) => e.code === "attachments_with_content");
    assertEquals(found, [{ code: "attachments_with_content", message, node_id: "fim" }], JSON.stringify(extra));
  }
});

Deno.test("attachments com forma inválida → invalid_shape com o texto exato", () => {
  const message = 'O nó "fim" tem attachments inválido: use uma lista de { type, asset_id }.';
  const cases: unknown[] = [
    { type: "image", asset_id: A1 },
    [{ type: "image" }],
    [{ type: "pdf", asset_id: A1 }],
    [{ type: "image", asset_id: "nao-e-uuid" }],
    [null],
    "x",
  ];
  for (const attachments of cases) {
    assertEquals(errorsOf(withFim({ attachments })), [{ code: "invalid_shape", message, node_id: "fim" }],
      JSON.stringify(attachments));
  }
});

Deno.test("attachmentAssetIds sem repetir e em minúsculas; attachmentErrors: inexistente, não enviado e tipo diferente", () => {
  const g = mutate((g) => {
    node(g, "fim").data = { attachments: [{ type: "image", asset_id: A1.toUpperCase() }, { type: "image", asset_id: A2 }] };
    node(g, "rapidas").data = { attachments: [{ type: "video", asset_id: A1 }] };
    // rapidas sem respostas rápidas: só a saída padrão, para humano
    g.edges = g.edges.filter((e) => e.source !== "rapidas");
    g.edges.push({ id: "e9", source: "rapidas", target: "humano" });
  });
  const r = validateFlowGraph(g);
  assert(r.ok, JSON.stringify(r));
  assertEquals(attachmentAssetIds(r.graph).sort(), [A1, A2].sort());
  // na ordem dos nós do grafo ("rapidas" vem antes de "fim"). A1 é imagem enviada: "rapidas" (video) fica com tipo
  // diferente; A2 não existe neste workspace
  assertEquals(attachmentErrors(r.graph, new Map([[A1, { kind: "image", uploaded: true }]])), [
    {
      code: "attachment_type",
      message: 'O nó "rapidas" tem um anexo de tipo diferente do arquivo escolhido.',
      node_id: "rapidas",
    },
    { code: "attachment_asset", message: 'O nó "fim" usa um arquivo que não existe neste workspace.', node_id: "fim" },
  ]);
  const pending = new Map([[A1, { kind: "image", uploaded: false }], [A2, { kind: "image", uploaded: true }]]);
  assertEquals(attachmentErrors(r.graph, pending).map((e) => [e.code, e.node_id, e.message]), [
    ["attachment_not_uploaded", "rapidas", 'O nó "rapidas" usa um arquivo que ainda não terminou de enviar.'],
    ["attachment_type", "rapidas", 'O nó "rapidas" tem um anexo de tipo diferente do arquivo escolhido.'],
    ["attachment_not_uploaded", "fim", 'O nó "fim" usa um arquivo que ainda não terminou de enviar.'],
  ]);
  const fixed = withFim({ attachments: [{ type: "image", asset_id: A1 }, { type: "image", asset_id: A2 }] });
  const rf = validateFlowGraph(fixed);
  assert(rf.ok);
  const ok = new Map([[A1, { kind: "image", uploaded: true }], [A2, { kind: "image", uploaded: true }]]);
  assertEquals(attachmentErrors(rf.graph, ok), []);
});

// ---------- B3.28: tempo sem resposta no nó de mensagem ----------

// DM: m1 com botão de resposta e tempo sem resposta; b1 → m2 (o toque), timeout → m3 (o lembrete)
function reminderFlow(m1: Obj = {}, edges: [string, string, string?][] = [["m1", "m2", "b1"], ["m1", "m3", "timeout"]]): Graph {
  return flow("ig_dm_keyword", [
    msg("m1", { buttons: [{ id: "b1", title: "Quero o guia" }], timeout_minutes: 120, ...m1 }),
    msg("m2"),
    msg("m3", { text: "Lembrete" }),
  ], [["t", "m1"], ...edges], false);
}
const errorTexts = (g: unknown) => errorsOf(g).map((e) => `${e.code}|${e.node_id ?? ""}|${e.message}`);

Deno.test("B3.28: botão de resposta ou resposta rápida com timeout_minutes e a saída timeout é válido; sem o campo, como antes", () => {
  assertEquals(errorTexts(reminderFlow()), []);
  const qr = flow("ig_dm_keyword", [
    msg("m1", { quick_replies: [{ id: "q1", title: "Sim" }], timeout_minutes: 1 }),
    msg("m2"),
    msg("m3"),
  ], [["t", "m1"], ["m1", "m2", "q1"], ["m1", "m3", "timeout"]], false);
  assertEquals(errorTexts(qr), []);
  assertEquals(errorTexts(reminderFlow({ timeout_minutes: 1380 })), []);
  // fluxo antigo, sem o campo: só a saída do botão, e um botão de id "timeout" continua sendo uma escolha comum
  const old = flow("ig_dm_keyword", [msg("m1", { buttons: [{ id: "b1", title: "Sim" }] }), msg("m2")],
    [["t", "m1"], ["m1", "m2", "b1"]], false);
  assertEquals(errorTexts(old), []);
  const oldTimeoutId = flow("ig_dm_keyword", [msg("m1", { buttons: [{ id: "timeout", title: "Depois" }] }), msg("m2")],
    [["t", "m1"], ["m1", "m2", "timeout"]], false);
  assertEquals(errorTexts(oldTimeoutId), []);
});

Deno.test("B3.28: timeout_minutes fora de 1 a 1380 ou não inteiro recusa com o texto exato", () => {
  for (const v of [0, 1381, 1.5, -5]) {
    assertEquals(errorTexts(reminderFlow({ timeout_minutes: v }, [["m1", "m2", "b1"]])).filter((e) => !e.startsWith("unreachable")), [
      "timeout_minutes|m1|O tempo sem resposta do nó \"m1\" precisa ser um número inteiro de 1 a 1380 minutos.",
    ], String(v));
  }
  assertEquals(errorTexts(reminderFlow({ timeout_minutes: "60" }, [["m1", "m2", "b1"]])).filter((e) => !e.startsWith("unreachable")), [
    "invalid_shape|m1|O nó \"m1\" precisa de timeout_minutes numérico.",
  ]);
});

Deno.test("B3.28: timeout_minutes sem botão de resposta (só texto, só link, anexo) recusa com o texto exato", () => {
  const only = "timeout_minutes|m1|O nó \"m1\" só pode ter tempo sem resposta se tiver botão de resposta ou resposta " +
    "rápida. O toque num link não chega até nós.";
  const text = flow("ig_dm_keyword", [msg("m1", { timeout_minutes: 60 })]);
  assertEquals(errorTexts(text), [only]);
  const link = flow("ig_dm_keyword", [
    msg("m1", { buttons: [{ id: "l1", title: "Abrir o guia", type: "url", url: "https://exemplo.com/guia" }], timeout_minutes: 60 }),
  ]);
  assertEquals(errorTexts(link), [only]);
  const media = flow("ig_dm_keyword", [{
    id: "m1",
    type: "send_message",
    data: { attachments: [{ type: "image", asset_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa" }], timeout_minutes: 60 },
  }]);
  assertEquals(errorTexts(media), [only]);
});

Deno.test("B3.28: id \"timeout\" em botão ou resposta rápida do nó com tempo sem resposta é reservado", () => {
  const g = flow("ig_dm_keyword", [
    msg("m1", { buttons: [{ id: "timeout", title: "Depois" }], timeout_minutes: 60 }),
    msg("m2"),
  ], [["t", "m1"], ["m1", "m2", "timeout"]], false);
  assertEquals(errorTexts(g), [
    "invalid_id|m1|O id \"timeout\" de botão ou resposta rápida do nó \"m1\" é reservado para a saída \"Sem resposta\". " +
    "Troque o id.",
  ]);
});

Deno.test("B3.28: aresta timeout sem timeout_minutes, e timeout_minutes sem a aresta, recusam com o texto exato", () => {
  const noField = flow("ig_dm_keyword", [msg("m1", { buttons: [{ id: "b1", title: "Sim" }] }), msg("m2"), msg("m3")],
    [["t", "m1"], ["m1", "m2", "b1"], ["m1", "m3", "timeout"]], false);
  assertEquals(errorTexts(noField), [
    "edge_handle|m1|O nó \"m1\" não tem a saída \"Sem resposta\": defina o tempo sem resposta (timeout_minutes) num nó " +
    "com botão de resposta ou resposta rápida, ou tire a aresta.",
  ]);
  const noEdge = reminderFlow({}, [["m1", "m2", "b1"]]);
  assertEquals(errorTexts(noEdge).filter((t) => t.startsWith("missing_edge")), [
    "missing_edge|m1|A saída \"Sem resposta\" do nó \"m1\" precisa de uma aresta (o lembrete).",
  ]);
});

Deno.test("B3.28: delay_window soma o tempo sem resposta pela saída timeout; pelo toque, zera", () => {
  // 1 h de espera antes + 23 h sem resposta: o lembrete pode passar das 24 h; o caminho do toque não
  const g = flow("ig_dm_keyword", [
    { id: "d1", type: "delay", data: { seconds: 3600 } },
    msg("m1", { buttons: [{ id: "b1", title: "Quero o guia" }], timeout_minutes: 1380 }),
    msg("m2"),
    msg("m3"),
  ], [["t", "d1"], ["d1", "m1"], ["m1", "m2", "b1"], ["m1", "m3", "timeout"]], false);
  assertEquals(warned(g), ["delay_window:m3"]);
  assertEquals(warned(reminderFlow({ timeout_minutes: 1380 })), []);
  assertEquals(warned(reminderFlow({ timeout_minutes: 60 })), []);
});

// B13c (fix-ig, 05/11): os avisos do fluxo de comentário da B13, sem o keyword_conflict
function commented(g: Graph): string[] {
  const result = validateFlowGraph(g);
  if (!result.ok) throw new Error(JSON.stringify(result.errors));
  return commentWarnings(result.graph).map((w) => `${w.code}:${w.node_id}`);
}
const ASSET = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const file = { attachments: [{ type: "image", asset_id: ASSET }] };
const button = { buttons: [{ id: "b1", title: "Quero" }] };

Deno.test("B13c reply_needed: 2 mensagens seguidas depois do comentário avisam na 2ª; com botão ou espera não", () => {
  assertEquals(commented(flow("ig_comment", [msg("m1"), msg("m2")])), ["reply_needed:m2"]);
  assertEquals(commented(flow("ig_comment", [msg("m1"), msg("m2"), msg("m3")])), ["reply_needed:m2", "reply_needed:m3"]);
  // atraso, condição e link entre as duas não contam como resposta
  const link = { buttons: [{ id: "l1", title: "Site", type: "url", url: "https://exemplo.com" }] };
  assertEquals(commented(flow("ig_comment", [msg("m1", link), day23("d1"), msg("m2")])), ["reply_needed:m2"]);
  // clique no botão da 1ª
  assertEquals(
    commented(flow("ig_comment", [msg("m1", button), msg("m2"), msg("m3")], [["t", "m1"], ["m1", "m2", "b1"], ["m2", "m3"]],
      false)),
    [],
  );
  // sem clique (saída timeout do lembrete) segue sem resposta
  assertEquals(
    commented(flow("ig_comment", [msg("m1", { ...button, timeout_minutes: 60 }), msg("m2"), msg("m3")],
      [["t", "m1"], ["m1", "m2", "b1"], ["m1", "m3", "timeout"]], false)),
    ["reply_needed:m3"],
  );
  // espera de resposta: reply abre; timeout não
  const wait = { id: "w", type: "wait_reply", data: { timeout_minutes: 60 } };
  assertEquals(
    commented(flow("ig_comment", [msg("m1"), wait, msg("viaReply"), msg("viaTimeout")],
      [["t", "m1"], ["m1", "w"], ["w", "viaReply", "reply"], ["w", "viaTimeout", "timeout"]], false)),
    ["reply_needed:viaTimeout"],
  );
  // DM: a conversa já está aberta
  assertEquals(commented(flow("ig_dm_keyword", [msg("m1"), msg("m2")])), []);
});

Deno.test("B13c private_reply_content: anexo ou resposta rápida como 1ª mensagem avisa; depois da resposta não", () => {
  assertEquals(commented(flow("ig_comment", [{ id: "a", type: "send_message", data: file }])), [
    "private_reply_content:a",
  ]);
  assertEquals(
    commented(flow("ig_comment", [msg("q", { quick_replies: [{ id: "q1", title: "Sim" }] }), msg("fim")],
      [["t", "q"], ["q", "fim", "q1"]], false)),
    ["private_reply_content:q"],
  );
  // 1ª por um caminho e 2ª por outro: avisa (um caminho basta)
  const cond = { id: "c", type: "condition", data: { rules: [{ field: "tag", op: "has", value: "tag-1" }] } };
  assertEquals(
    commented(flow("ig_comment", [cond, msg("m1", button), { id: "a", type: "send_message", data: file }],
      [["t", "c"], ["c", "m1", "true"], ["c", "a", "false"], ["m1", "a", "b1"]], false)),
    ["private_reply_content:a"],
  );
  // texto com botão primeiro e o arquivo depois do clique: sem aviso
  assertEquals(
    commented(flow("ig_comment", [msg("m1", button), { id: "a", type: "send_message", data: file }],
      [["t", "m1"], ["m1", "a", "b1"]], false)),
    [],
  );
  assertEquals(commented(flow("ig_dm_keyword", [{ id: "a", type: "send_message", data: file }])), []);
  const result = validateFlowGraph(flow("ig_comment", [{ id: "a", type: "send_message", data: file }, msg("m2")]));
  assert(result.ok);
  assertEquals(commentWarnings(result.graph).map((w) => w.message), [
    "Arquivo, imagem ou resposta rápida não sai como resposta ao comentário. Comece com uma mensagem de texto (pode " +
    "ter botão) e mande o arquivo depois que a pessoa responder.",
    // B24: a espera é automática; o aviso só diz que as próximas aguardam a resposta
    "As próximas mensagens só saem quando a pessoa responder. Para ir mais rápido, coloque um botão na mensagem " +
    "anterior.",
  ]);
});

Deno.test("B13c: fluxo certo (o grafo completo dos testes) não avisa", () => {
  assertEquals(commented(validGraph()), []);
});
