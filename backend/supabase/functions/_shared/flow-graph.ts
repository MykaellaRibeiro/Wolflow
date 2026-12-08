// Validador do grafo do fluxo (B2.2). Função pura, sem banco e sem rede.
// Usado pelo publish_flow (B2.3) e pelo engine (B2.5); o front segue o mesmo formato.
// Formato: ROADMAP seção 3 › "Formato do grafo".

export type Position = { x: number; y: number };
// sem type = postback (fluxos antigos); link só abre a url, não é saída do nó
export type Choice =
  | { id: string; title: string; type?: "postback" }
  | { id: string; title: string; type: "url"; url: string };

export type TriggerKind = "ig_comment" | "ig_dm_keyword";
export type MatchMode = "contains" | "exact" | "any";
// media_id só em ig_comment; ausente = qualquer post. post_mode (B3.14) ausente = pelo media_id, como antes;
// specific exige media_id; next vale para o 1º post publicado depois da publicação ou do armed_from (ISO com fuso)
export type PostMode = "any" | "specific" | "next";
export type TriggerData = {
  kind: TriggerKind;
  ig_account_id: string;
  media_id?: string;
  post_mode?: PostMode;
  armed_from?: string;
  keywords: string[];
  match_mode: MatchMode;
};
// anexo do nó de mensagem (B3.20c): o id do arquivo em flow_assets, nunca a URL; type é o kind do arquivo
export type AttachmentType = "image" | "file" | "video" | "audio";
export type Attachment = { type: AttachmentType; asset_id: string };
// nó com attachments não tem text, botões nem respostas rápidas; o motor envia a mídia (B3.20d) e o text não existe
// nesse nó em tempo de execução; image_url é o legado que o motor recusa (nó ainda não suportado)
// timeout_minutes (B3.28): só com botão de resposta ou resposta rápida; sem toque nesse prazo, o run segue pela saída
// "timeout" ("Sem resposta"); sem o campo, espera 24 h e termina, como antes
export type SendMessageData = {
  text: string;
  image_url?: string;
  attachments?: Attachment[];
  buttons?: Choice[];
  quick_replies?: Choice[];
  timeout_minutes?: number;
};
export type WaitReplyData = { timeout_minutes: number };
// seconds (B3.21) é o formato; minutes é o legado dos fluxos salvos antes; nunca os dois
export type DelayData = { seconds: number; minutes?: never } | { minutes: number; seconds?: never };
// follows_account (B45): a pessoa segue a conta do Instagram do fluxo; sem value. is = segue, is_not = não segue
export type ConditionRule =
  | { field: "tag"; op: "has" | "not_has"; value: string }
  | { field: "follows_account"; op: "is" | "is_not"; value?: never };
export type ConditionData = { rules: ConditionRule[] };
export type ActionKind = "add_tag" | "remove_tag" | "set_field" | "pause_automation" | "notify";
export type ActionData = {
  kind: ActionKind;
  tag_id?: string;
  field_key?: string;
  value?: string | number | boolean;
  message?: string;
};
export type PublicReplyData = { variants: string[] };
export type HandoffData = Record<string, never>;

type NodeOf<T extends string, D> = { id: string; type: T; position?: Position; data: D };

export type FlowNode =
  | NodeOf<"trigger", TriggerData>
  | NodeOf<"send_message", SendMessageData>
  | NodeOf<"wait_reply", WaitReplyData>
  | NodeOf<"delay", DelayData>
  | NodeOf<"condition", ConditionData>
  | NodeOf<"action", ActionData>
  | NodeOf<"public_reply", PublicReplyData>
  | NodeOf<"handoff", HandoffData>;

export type FlowNodeType = FlowNode["type"];
export type FlowEdge = { id: string; source: string; target: string; sourceHandle?: string };
export type FlowGraph = { schema_version: 1; nodes: FlowNode[]; edges: FlowEdge[] };

export type FlowGraphErrorCode =
  | "invalid_shape"
  | "invalid_id"
  | "schema_version"
  | "node_type"
  | "duplicate_id"
  | "trigger_count"
  | "trigger_data"
  | "edge_dangling"
  | "edge_handle"
  | "missing_edge"
  | "duplicate_edge"
  | "terminal_edge"
  | "unreachable"
  | "cycle"
  | "text_length"
  | "buttons_limit"
  | "quick_replies_limit"
  | "button_title"
  | "quick_reply_title"
  | "buttons_and_quick_replies"
  | "button_url"
  | "quick_reply_url"
  | "link_text_length"
  | "delay_seconds"
  | "delay_minutes"
  | "timeout_minutes"
  | "condition_rules"
  | "action_data"
  | "public_reply_variants"
  // B3.20c: anexos (forma, no validador; arquivo, pelo save e pelo publish com o banco) e o legado image_url (só no
  // editor)
  | "attachments_count"
  | "attachments_with_content"
  | "attachment_asset"
  | "attachment_not_uploaded"
  | "attachment_type"
  | "image_url_legacy";

// caso do erro trigger_data, estável para o front (B3.14b); code e message não mudam
export type TriggerDataReason =
  | "unknown_kind"
  | "invalid_account"
  | "dm_media_id"
  | "invalid_media_id"
  | "unknown_post_mode"
  | "dm_post_mode"
  | "missing_media_id"
  | "media_id_not_specific"
  | "armed_from_not_next"
  | "invalid_armed_from"
  | "unknown_match_mode"
  | "any_with_keywords"
  | "missing_keywords"
  | "too_many_keywords"
  | "keyword_length"
  | "duplicate_keyword";
// caso do erro delay_seconds (B3.21): fora de 10 a 82800 s, ou acima do teto de 23 h do canal
export type DelayReason = "invalid" | "over_window_limit";

export type FlowGraphError = {
  code: FlowGraphErrorCode;
  message: string;
  node_id?: string;
  edge_id?: string;
  reason?: TriggerDataReason | DelayReason;
};
export type FlowGraphResult = { ok: true; graph: FlowGraph } | { ok: false; errors: FlowGraphError[] };
// avisos do publish (B3.21): não bloqueiam. B13c: reply_needed e private_reply_content, no save e no publish
export type FlowGraphWarning = {
  code: "delay_window" | "private_reply_expiry" | "reply_needed" | "private_reply_content";
  node_id: string;
  message: string;
};

type Obj = Record<string, unknown>;
type Ref = { node_id?: string; edge_id?: string };
type Add = (code: FlowGraphErrorCode, message: string, ref?: Ref, reason?: TriggerDataReason | DelayReason) => void;
// Saídas do nó: null é a saída padrão (sem handle). outputs null = nó inválido, handles desconhecidos.
type Handle = string | null;
type Outputs = { handles: Set<Handle>; required: Handle[] };

const NODE_TYPES: readonly string[] = [
  "trigger",
  "send_message",
  "wait_reply",
  "delay",
  "condition",
  "action",
  "public_reply",
  "handoff",
];
const ACTION_KINDS: readonly string[] = ["add_tag", "remove_tag", "set_field", "pause_automation", "notify"];
const TRIGGER_KINDS: readonly string[] = ["ig_comment", "ig_dm_keyword"];
const MATCH_MODES: readonly string[] = ["contains", "exact", "any"];
const POST_MODES: readonly string[] = ["any", "specific", "next"];
// data e hora com fuso obrigatório (Z ou ±hh:mm); segundos e fração opcionais
const ARMED_FROM_PATTERN = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.\d{1,6})?)?(?:Z|[+-](\d{2}):(\d{2}))$/;
const KEYWORDS_MAX = 20;
const KEYWORD_MAX = 50;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TEXT_MAX = 1000;
const TITLE_MAX = 20;
const BUTTONS_MAX = 3;
const QUICK_REPLIES_MAX = 13;
// mensagem com link vai no button template do Instagram: texto até 640
const LINK_TEXT_MAX = 640;
const URL_MAX = 2000;
// atraso (B3.21): o motor aceita até 7 dias (versões publicadas antes); save e publish, de 10 s a 23 h no Instagram,
// porque a mensagem só sai até 24 h depois da última mensagem do contato
const DELAY_SECONDS_MAX = 604_800;
const DELAY_MINUTES_MAX = 10_080;
const CHANNEL_DELAY_MIN_SECONDS = 10;
const CHANNEL_DELAY_MAX_SECONDS = 82_800;
const WINDOW_SECONDS = 86_400;
const PRIVATE_REPLY_SECONDS = 604_800;
// o motor só envia antes do limite e o cron rápido atrasa até cerca de 13 s: o aviso sai a 15 s do limite (B3.21b)
const CRON_SLACK_SECONDS = 15;
// tempo sem resposta do nó de mensagem (B3.28): de 1 min a 23 h (o lembrete só sai até 24 h depois da última mensagem
// do contato); a saída "timeout" usa este id, reservado nesse nó
const MESSAGE_TIMEOUT_MAX = 1380;
const TIMEOUT_HANDLE = "timeout";
// anexos (B3.20c): de 1 a 10 imagens ou 1 arquivo (PDF, vídeo ou áudio)
const ATTACHMENT_TYPES: readonly string[] = ["image", "file", "video", "audio"];
const IMAGES_MAX = 10;
// id de nó, aresta, botão, quick reply e handle
const ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;
const ID_RULE = "de 1 a 64 letras, números, _ ou -";
const SPACE = /\s/;

// Nunca lança: qualquer entrada devolve ok ou errors.
export function validateFlowGraph(input: unknown): FlowGraphResult {
  try {
    return validate(input);
  } catch {
    return { ok: false, errors: [{ code: "invalid_shape", message: "O grafo não pôde ser lido." }] };
  }
}

// Atraso do nó delay em segundos: seconds, ou o legado minutes convertido.
export function delaySeconds(data: DelayData): number {
  return data.seconds ?? (data.minutes ?? 0) * 60;
}

// Regras do editor (B3.21 e B3.20c): só o mw-flow-save e o mw-flow-publish chamam, no grafo já válido; o motor nunca
// chama, então versão publicada antes continua valendo. Instagram: atraso de 10 s a 23 h; image_url é legado: o motor
// ainda envia fluxo publicado com ele, mas o editor não aceita mais (anexo pelo upload ou por link)
export function checkChannelLimits(graph: FlowGraph): FlowGraphError[] {
  const errors: FlowGraphError[] = [];
  for (const node of graph.nodes) {
    if (node.type === "send_message" && node.data.image_url !== undefined) {
      errors.push({
        code: "image_url_legacy",
        message: `O nó "${node.id}" usa image_url, que não é mais aceito. Anexe a imagem pelo upload ou por link.`,
        node_id: node.id,
      });
    }
    if (node.type !== "delay") continue;
    const seconds = delaySeconds(node.data);
    if (node.data.seconds !== undefined && seconds < CHANNEL_DELAY_MIN_SECONDS) {
      errors.push({ code: "delay_seconds", message: delaySecondsMessage(node.id), node_id: node.id, reason: "invalid" });
    } else if (seconds > CHANNEL_DELAY_MAX_SECONDS) {
      errors.push({
        code: "delay_seconds",
        message: `O atraso do nó "${node.id}" passa de 23 horas. No Instagram, a mensagem só sai até 24 horas depois ` +
          "da última mensagem do contato.",
        node_id: node.id,
        reason: "over_window_limit",
      });
    }
  }
  return errors;
}

// ids dos arquivos citados pelos anexos do grafo já válido, sem repetir (para o save e o publish buscarem no banco)
export function attachmentAssetIds(graph: FlowGraph): string[] {
  const ids = new Set<string>();
  for (const node of graph.nodes) {
    if (node.type !== "send_message") continue;
    for (const a of node.data.attachments ?? []) ids.add(a.asset_id.toLowerCase());
  }
  return [...ids];
}

// Anexos contra os arquivos do workspace do fluxo (B3.20c), no grafo já válido; assets = os encontrados NO workspace
// do fluxo, por id em minúsculas. Um erro por nó e por caso: arquivo inexistente ou de outro workspace, não enviado
// (uploaded false) ou de kind diferente do type do anexo. O banco repete a regra na publish_flow_version.
export function attachmentErrors(
  graph: FlowGraph,
  assets: Map<string, { kind: string; uploaded: boolean }>,
): FlowGraphError[] {
  const errors: FlowGraphError[] = [];
  for (const node of graph.nodes) {
    if (node.type !== "send_message" || !node.data.attachments) continue;
    const found = node.data.attachments.map((a) => ({ a, asset: assets.get(a.asset_id.toLowerCase()) }));
    const cases: [FlowGraphErrorCode, boolean, string][] = [
      ["attachment_asset", found.some((f) => !f.asset), "usa um arquivo que não existe neste workspace."],
      ["attachment_not_uploaded", found.some((f) => f.asset && !f.asset.uploaded),
        "usa um arquivo que ainda não terminou de enviar."],
      ["attachment_type", found.some((f) => f.asset && f.asset.kind !== f.a.type),
        "tem um anexo de tipo diferente do arquivo escolhido."],
    ];
    for (const [code, hit, text] of cases) {
      if (hit) errors.push({ code, message: `O nó "${node.id}" ${text}`, node_id: node.id });
    }
  }
  return errors;
}

// Avisos do publish (B3.21), no grafo já válido (sem ciclo, 1 gatilho). Por nó, o pior tempo desde a última mensagem
// do contato, separado entre caminhos sem mensagem enviada ainda (first) e com (after): delay soma; wait_reply pela
// saída reply zera e pela timeout soma o timeout; clique em botão de escolha ou quick reply (saída do send_message)
// zera, menos a saída "timeout" do nó de mensagem (B3.28), que soma o tempo sem resposta; botão de link não é saída e não zera; ramificação vale o maior. delay_window: send_message que pode sair a
// menos de 15 s das 24 h depois da última mensagem do contato, ou depois, menos a 1ª mensagem de fluxo de comentário
// (private reply); private_reply_expiry: 1ª mensagem de fluxo de comentário a menos de 15 s dos 7 dias do comentário,
// ou depois.
export function windowWarnings(graph: FlowGraph): FlowGraphWarning[] {
  type Clock = { first: number | null; after: number | null };
  const max = (a: number | null, b: number | null) => (a === null ? b : b === null ? a : Math.max(a, b));
  const shift = (c: Clock, f: (n: number) => number): Clock => ({
    first: c.first === null ? null : f(c.first),
    after: c.after === null ? null : f(c.after),
  });
  const trigger = graph.nodes.find((n) => n.type === "trigger");
  if (!trigger) return [];
  const comment = trigger.data.kind === "ig_comment";
  const byId = new Map(graph.nodes.map((n) => [n.id, n]));
  const pending = new Map(graph.nodes.map((n) => [n.id, 0]));
  for (const e of graph.edges) pending.set(e.target, (pending.get(e.target) ?? 0) + 1);
  const clocks = new Map<string, Clock>([[trigger.id, { first: 0, after: null }]]);
  const warnings: FlowGraphWarning[] = [];
  const late = (seconds: number | null, limit: number) => seconds !== null && seconds + CRON_SLACK_SECONDS >= limit;

  // ordem topológica a partir do gatilho; o grafo válido não tem ciclo nem nó fora do alcance
  const queue = [trigger.id];
  for (let i = 0; i < queue.length; i++) {
    const node = byId.get(queue[i]);
    const clock = clocks.get(queue[i]);
    if (!node || !clock) continue;
    let out = clock;
    if (node.type === "send_message") {
      const firstLate = late(clock.first, comment ? PRIVATE_REPLY_SECONDS : WINDOW_SECONDS);
      if (comment && firstLate) warnings.push(privateReplyWarning(node.id));
      if ((!comment && firstLate) || late(clock.after, WINDOW_SECONDS)) {
        warnings.push(windowWarning(node.id));
      }
      out = { first: null, after: max(clock.first, clock.after) };
    } else if (node.type === "delay") {
      out = shift(clock, (n) => n + delaySeconds(node.data));
    }
    for (const edge of graph.edges) {
      if (edge.source !== node.id) continue;
      let next = out;
      if (node.type === "wait_reply") {
        next = edge.sourceHandle === "reply" ? shift(out, () => 0) : shift(out, (n) => n + node.data.timeout_minutes * 60);
      } else if (node.type === "send_message" && edge.sourceHandle === TIMEOUT_HANDLE && node.data.timeout_minutes) {
        const minutes = node.data.timeout_minutes;
        next = shift(out, (n) => n + minutes * 60);
      } else if (node.type === "send_message" && edge.sourceHandle !== undefined) {
        next = shift(out, () => 0);
      }
      const seen = clocks.get(edge.target);
      clocks.set(edge.target, seen ? { first: max(seen.first, next.first), after: max(seen.after, next.after) } : next);
      const left = (pending.get(edge.target) ?? 1) - 1;
      pending.set(edge.target, left);
      if (left === 0) queue.push(edge.target);
    }
  }
  return warnings;
}

// Avisos do fluxo de comentário (B13c, os da B13 sem o keyword_conflict), no grafo já válido; não bloqueiam. Por nó, os estados possíveis vindos do
// gatilho: nada enviado ainda (a próxima mensagem é a resposta ao comentário), só a resposta ao comentário enviada e
// sem resposta da pessoa, ou conversa aberta (a pessoa respondeu: clique em botão de escolha ou quick reply, ou a
// saída reply do wait_reply). private_reply_content: anexo ou quick reply numa mensagem que pode ser a resposta ao
// comentário (o motor recusa, engine.ts:541-547). reply_needed: mensagem que pode vir depois da resposta ao comentário
// sem a pessoa responder (B24: o motor espera a resposta até 7 dias, com a mensagem pendente; engine.ts, sendNode).
export function commentWarnings(graph: FlowGraph): FlowGraphWarning[] {
  type State = { none: boolean; replyOnly: boolean; open: boolean };
  const trigger = graph.nodes.find((n) => n.type === "trigger");
  if (!trigger || trigger.data.kind !== "ig_comment") return [];
  const byId = new Map(graph.nodes.map((n) => [n.id, n]));
  const pending = new Map(graph.nodes.map((n) => [n.id, 0]));
  for (const e of graph.edges) pending.set(e.target, (pending.get(e.target) ?? 0) + 1);
  const states = new Map<string, State>([[trigger.id, { none: true, replyOnly: false, open: false }]]);
  const warnings: FlowGraphWarning[] = [];

  const queue = [trigger.id];
  for (let i = 0; i < queue.length; i++) {
    const node = byId.get(queue[i]);
    const s = states.get(queue[i]);
    if (!node || !s) continue;
    if (node.type === "send_message") {
      const d = node.data;
      if (s.none && (d.attachments !== undefined || (d.quick_replies ?? []).length > 0)) {
        warnings.push({
          code: "private_reply_content",
          node_id: node.id,
          message: "Arquivo, imagem ou resposta rápida não sai como resposta ao comentário. Comece com uma mensagem de " +
            "texto (pode ter botão) e mande o arquivo depois que a pessoa responder.",
        });
      }
      if (s.replyOnly) {
        warnings.push({
          code: "reply_needed",
          node_id: node.id,
          // B24: o motor espera a resposta sozinho (a mensagem fica pendente); o aviso não bloqueia
          message: "As próximas mensagens só saem quando a pessoa responder. Para ir mais rápido, coloque um botão " +
            "na mensagem anterior.",
        });
      }
    }
    for (const edge of graph.edges) {
      if (edge.source !== node.id) continue;
      let next = s;
      if (node.type === "send_message") {
        const choice = edge.sourceHandle !== undefined && edge.sourceHandle !== TIMEOUT_HANDLE;
        next = choice
          ? { none: false, replyOnly: false, open: true }
          : { none: false, replyOnly: s.none || s.replyOnly, open: s.open };
      } else if (node.type === "wait_reply" && edge.sourceHandle === "reply") {
        // a resposta antes de qualquer mensagem não muda a 1ª: ela segue sendo a resposta ao comentário
        next = { none: s.none, replyOnly: false, open: s.open || s.replyOnly };
      }
      const seen = states.get(edge.target);
      states.set(edge.target, seen
        ? { none: seen.none || next.none, replyOnly: seen.replyOnly || next.replyOnly, open: seen.open || next.open }
        : next);
      const left = (pending.get(edge.target) ?? 1) - 1;
      pending.set(edge.target, left);
      if (left === 0) queue.push(edge.target);
    }
  }
  return warnings;
}

function delaySecondsMessage(id: string | undefined): string {
  return `O atraso do nó "${id}" precisa ser um número inteiro de 10 a 82800 segundos.`;
}

function windowWarning(id: string): FlowGraphWarning {
  return {
    code: "delay_window",
    node_id: id,
    message: "Esta mensagem pode chegar mais de 24 horas depois da última mensagem do contato. O Instagram só deixa " +
      "enviar se ele responder antes.",
  };
}

function privateReplyWarning(id: string): FlowGraphWarning {
  return {
    code: "private_reply_expiry",
    node_id: id,
    message: "Esta mensagem pode sair mais de 7 dias depois do comentário. O Instagram só aceita resposta privada até " +
      "7 dias.",
  };
}

// Devolve todos os erros, na ordem: grafo, nós, arestas, saídas, gatilho, alcance, ciclos.
function validate(input: unknown): FlowGraphResult {
  const errors: FlowGraphError[] = [];
  const add: Add = (code, message, ref = {}, reason) =>
    errors.push(reason === undefined ? { code, message, ...ref } : { code, message, ...ref, reason });

  if (!isObj(input)) {
    add("invalid_shape", "O grafo precisa ser um objeto.");
    return { ok: false, errors };
  }
  if (input.schema_version !== 1) add("schema_version", "A versão do formato do grafo precisa ser 1.");
  if (!Array.isArray(input.nodes)) add("invalid_shape", "O grafo precisa ter a lista nodes.");
  if (!Array.isArray(input.edges)) add("invalid_shape", "O grafo precisa ter a lista edges.");
  if (!Array.isArray(input.nodes) || !Array.isArray(input.edges)) return { ok: false, errors };
  const rawNodes: unknown[] = input.nodes;
  const rawEdges: unknown[] = input.edges;

  // nós
  const nodes = new Map<string, { type: string; outputs: Outputs | null }>();
  const order: string[] = [];
  const triggerIds: string[] = [];
  for (let i = 0; i < rawNodes.length; i++) {
    const raw = rawNodes[i];
    if (!isObj(raw) || typeof raw.id !== "string") {
      add("invalid_shape", `O nó na posição ${i + 1} precisa ser um objeto com id.`);
      continue;
    }
    if (!isId(raw.id)) {
      add("invalid_id", `O id do nó na posição ${i + 1} precisa ter ${ID_RULE}.`);
      continue;
    }
    const id = raw.id;
    const ref = { node_id: id };
    if (nodes.has(id)) {
      add("duplicate_id", `O id de nó "${id}" está repetido.`, ref);
      continue;
    }
    if (raw.position !== undefined && !(isObj(raw.position) && isNum(raw.position.x) && isNum(raw.position.y))) {
      add("invalid_shape", `O nó "${id}" tem position inválida: use x e y numéricos.`, ref);
    }

    let type = "";
    let outputs: Outputs | null = null;
    if (typeof raw.type !== "string") {
      add("invalid_shape", `O nó "${id}" precisa ter type.`, ref);
    } else if (!NODE_TYPES.includes(raw.type)) {
      add("node_type", `O nó "${id}" tem um tipo desconhecido.`, ref);
    } else if (!isObj(raw.data)) {
      type = raw.type;
      add("invalid_shape", `O nó "${id}" precisa ter data.`, ref);
    } else {
      type = raw.type;
      checkData(type, raw.data, ref, add);
      outputs = outputsOf(type, raw.data);
    }
    if (type === "trigger") triggerIds.push(id);
    nodes.set(id, { type, outputs });
    order.push(id);
  }

  // arestas
  const adjacency = new Map<string, { edge_id: string; target: string }[]>(order.map((id) => [id, []]));
  const edgeIds = new Set<string>();
  // handles já ligados, por nó de origem
  const used = new Map<string, Set<Handle>>();
  for (let i = 0; i < rawEdges.length; i++) {
    const raw = rawEdges[i];
    if (
      !isObj(raw) || typeof raw.id !== "string" || typeof raw.source !== "string" || typeof raw.target !== "string" ||
      // null = saída padrão: o xyflow do front manda null por padrão
      (raw.sourceHandle !== undefined && raw.sourceHandle !== null && typeof raw.sourceHandle !== "string")
    ) {
      const ref = isObj(raw) && isId(raw.id) ? { edge_id: raw.id } : {};
      add("invalid_shape", `A aresta na posição ${i + 1} precisa de id, source e target em texto.`, ref);
      continue;
    }
    if (!isId(raw.id) || (typeof raw.sourceHandle === "string" && !isId(raw.sourceHandle))) {
      const ref = isId(raw.id) ? { edge_id: raw.id } : {};
      add("invalid_id", `A aresta na posição ${i + 1} precisa de id e sourceHandle com ${ID_RULE}.`, ref);
      continue;
    }
    const id = raw.id;
    if (edgeIds.has(id)) add("duplicate_id", `O id de aresta "${id}" está repetido.`, { edge_id: id });
    edgeIds.add(id);

    const source = nodes.get(raw.source);
    if (!source || !nodes.has(raw.target)) {
      add("edge_dangling", `A aresta "${id}" liga um nó que não existe.`, { edge_id: id });
      continue;
    }
    const ref = { edge_id: id, node_id: raw.source };
    adjacency.get(raw.source)?.push({ edge_id: id, target: raw.target });

    if (source.type === "handoff") {
      add("terminal_edge", `O nó "${raw.source}" encerra o fluxo e não pode ter aresta de saída.`, ref);
      continue;
    }
    if (!source.outputs) continue;
    const handle: Handle = typeof raw.sourceHandle === "string" ? raw.sourceHandle : null;
    if (!source.outputs.handles.has(handle)) {
      const message = handle === null
        ? `A aresta "${id}" precisa indicar qual saída do nó "${raw.source}" usa.`
        : source.type === "send_message" && handle === TIMEOUT_HANDLE
        ? `O nó "${raw.source}" não tem a saída "Sem resposta": defina o tempo sem resposta (timeout_minutes) num nó ` +
          "com botão de resposta ou resposta rápida, ou tire a aresta."
        : `O nó "${raw.source}" não tem a saída "${handle}".`;
      add("edge_handle", message, ref);
      continue;
    }
    const taken = used.get(raw.source) ?? new Set<Handle>();
    if (taken.has(handle)) {
      add("duplicate_edge", `Já existe uma aresta saindo dessa saída do nó "${raw.source}".`, ref);
      continue;
    }
    taken.add(handle);
    used.set(raw.source, taken);
  }

  // saídas obrigatórias
  for (const id of order) {
    for (const handle of nodes.get(id)?.outputs?.required ?? []) {
      if (used.get(id)?.has(handle)) continue;
      const message = handle === null
        ? `O nó "${id}" precisa de uma aresta de saída.`
        : nodes.get(id)?.type === "send_message" && handle === TIMEOUT_HANDLE
        ? `A saída "Sem resposta" do nó "${id}" precisa de uma aresta (o lembrete).`
        : `A saída "${handle}" do nó "${id}" precisa de uma aresta.`;
      add("missing_edge", message, { node_id: id });
    }
  }

  if (triggerIds.length !== 1) {
    add("trigger_count", `O fluxo precisa de exatamente 1 gatilho, e tem ${triggerIds.length}.`);
  }

  // alcance a partir do gatilho: só faz sentido com exatamente um
  if (triggerIds.length === 1) {
    const seen = new Set<string>(triggerIds);
    const queue = [...triggerIds];
    for (let i = 0; i < queue.length; i++) {
      for (const next of adjacency.get(queue[i]) ?? []) {
        if (seen.has(next.target)) continue;
        seen.add(next.target);
        queue.push(next.target);
      }
    }
    for (const id of order) {
      if (!seen.has(id)) add("unreachable", `O nó "${id}" não é alcançado a partir do gatilho.`, { node_id: id });
    }
  }

  // ciclos: DFS iterativa; cada aresta que volta para um nó em andamento fecha um ciclo
  const state = new Map<string, "open" | "done">();
  for (const start of order) {
    if (state.has(start)) continue;
    state.set(start, "open");
    const stack = [{ id: start, next: 0 }];
    while (stack.length > 0) {
      const top = stack[stack.length - 1];
      const edge = adjacency.get(top.id)?.[top.next++];
      if (!edge) {
        state.set(top.id, "done");
        stack.pop();
        continue;
      }
      const targetState = state.get(edge.target);
      if (targetState === "open") {
        add("cycle", `A aresta "${edge.edge_id}" fecha um ciclo no fluxo.`, { node_id: top.id, edge_id: edge.edge_id });
      } else if (targetState === undefined) {
        state.set(edge.target, "open");
        stack.push({ id: edge.target, next: 0 });
      }
    }
  }

  if (errors.length > 0) return { ok: false, errors };
  // normaliza sourceHandle null para ausente, sem alterar a entrada
  const edges = (rawEdges as Obj[]).map((raw) => {
    if (raw.sourceHandle !== null) return raw;
    const { sourceHandle: _null, ...edge } = raw;
    return edge;
  });
  return { ok: true, graph: { ...input, edges } as unknown as FlowGraph };
}

function checkData(type: string, data: Obj, ref: Ref, add: Add): void {
  const id = ref.node_id;
  switch (type) {
    case "trigger":
      checkTrigger(data, ref, add);
      return;
    case "send_message":
      checkSendMessage(data, ref, add);
      return;
    case "wait_reply":
      if (!isNum(data.timeout_minutes)) {
        add("invalid_shape", `O nó "${id}" precisa de timeout_minutes numérico.`, ref);
      } else if (!inRange(data.timeout_minutes, 1, 1440)) {
        add("timeout_minutes", `O tempo de espera do nó "${id}" precisa ser um número inteiro de 1 a 1440 minutos.`, ref);
      }
      return;
    case "delay":
      // limite estrutural, o que o motor confere a cada passo; o teto do canal fica no checkChannelLimits
      if ((data.seconds === undefined) === (data.minutes === undefined)) {
        add("invalid_shape", `O nó "${id}" precisa de seconds ou de minutes, não dos dois.`, ref);
      } else if (data.seconds !== undefined) {
        if (!isNum(data.seconds)) {
          add("invalid_shape", `O nó "${id}" precisa de seconds numérico.`, ref);
        } else if (!inRange(data.seconds, 1, DELAY_SECONDS_MAX)) {
          add("delay_seconds", delaySecondsMessage(id), ref, "invalid");
        }
      } else if (!isNum(data.minutes)) {
        add("invalid_shape", `O nó "${id}" precisa de minutes numérico.`, ref);
      } else if (!inRange(data.minutes, 1, DELAY_MINUTES_MAX)) {
        add("delay_minutes", `O atraso do nó "${id}" precisa ser um número inteiro de 1 a 10080 minutos.`, ref);
      }
      return;
    case "condition":
      checkCondition(data, ref, add);
      return;
    case "action":
      checkAction(data, ref, add);
      return;
    case "public_reply":
      checkPublicReply(data, ref, add);
      return;
  }
}

function checkTrigger(data: Obj, ref: Ref, add: Add): void {
  const id = ref.node_id;
  const keywords = Array.isArray(data.keywords) ? (data.keywords as unknown[]) : null;
  if (
    typeof data.kind !== "string" || typeof data.ig_account_id !== "string" || typeof data.match_mode !== "string" ||
    (data.media_id !== undefined && typeof data.media_id !== "string") ||
    (data.post_mode !== undefined && typeof data.post_mode !== "string") ||
    (data.armed_from !== undefined && typeof data.armed_from !== "string") ||
    keywords === null || !everyIndex(keywords, (k) => typeof k === "string")
  ) {
    add("invalid_shape", `O gatilho "${id}" precisa de kind, ig_account_id, keywords em texto e match_mode.`, ref);
    return;
  }
  const words = keywords as string[];

  if (!TRIGGER_KINDS.includes(data.kind)) {
    add("trigger_data", `O gatilho "${id}" tem um tipo desconhecido.`, ref, "unknown_kind");
  }
  if (!UUID_PATTERN.test(data.ig_account_id)) {
    add("trigger_data", `O gatilho "${id}" precisa de uma conta do Instagram válida.`, ref, "invalid_account");
  }
  if (data.media_id !== undefined) {
    if (data.kind === "ig_dm_keyword") {
      add("trigger_data", `O gatilho de DM "${id}" não aceita post específico.`, ref, "dm_media_id");
    } else if (!isId(data.media_id)) {
      add("trigger_data", `O gatilho "${id}" tem um post inválido.`, ref, "invalid_media_id");
    }
  }
  if (data.post_mode !== undefined) {
    if (!POST_MODES.includes(data.post_mode)) {
      add("trigger_data", `O gatilho "${id}" tem um modo de post desconhecido.`, ref, "unknown_post_mode");
    } else if (data.kind === "ig_dm_keyword" && data.post_mode !== "any") {
      add("trigger_data", `O gatilho de DM "${id}" não aceita escolha de post.`, ref, "dm_post_mode");
    } else if (data.post_mode === "specific" && data.media_id === undefined) {
      add("trigger_data", `Escolha o post do gatilho "${id}".`, ref, "missing_media_id");
    } else if (data.post_mode !== "specific" && data.media_id !== undefined) {
      add("trigger_data", `O gatilho "${id}" só usa post escolhido no modo post específico.`, ref, "media_id_not_specific");
    }
  }
  if (data.armed_from !== undefined) {
    if (data.post_mode !== "next") {
      add("trigger_data", `O gatilho "${id}" só usa horário de início no modo próximo post.`, ref, "armed_from_not_next");
    } else if (!isArmedFrom(data.armed_from)) {
      add("trigger_data", `O gatilho "${id}" tem um horário de início inválido. Use data e hora com fuso.`, ref,
        "invalid_armed_from");
    }
  }
  if (!MATCH_MODES.includes(data.match_mode)) {
    add("trigger_data", `O gatilho "${id}" tem um modo de comparação desconhecido.`, ref, "unknown_match_mode");
  } else if (data.match_mode === "any" && words.length > 0) {
    add("trigger_data", `O gatilho "${id}" com modo "any" não usa palavras-chave.`, ref, "any_with_keywords");
  } else if (data.match_mode !== "any" && words.length === 0) {
    add("trigger_data", `O gatilho "${id}" precisa de pelo menos uma palavra-chave.`, ref, "missing_keywords");
  }
  if (words.length > KEYWORDS_MAX) {
    add("trigger_data", `O gatilho "${id}" pode ter no máximo ${KEYWORDS_MAX} palavras-chave.`, ref, "too_many_keywords");
    return;
  }

  // repetida ignorando caixa e acento
  const seen = new Set<string>();
  for (let i = 0; i < words.length; i++) {
    if (!textOk(words[i], KEYWORD_MAX)) {
      add("trigger_data", `A palavra-chave ${i + 1} do gatilho "${id}" precisa ter de 1 a ${KEYWORD_MAX} caracteres.`, ref,
        "keyword_length");
      continue;
    }
    const key = words[i].trim().normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();
    if (seen.has(key)) {
      add("trigger_data", `A palavra-chave ${i + 1} do gatilho "${id}" está repetida.`, ref, "duplicate_keyword");
    }
    seen.add(key);
  }
}

function checkSendMessage(data: Obj, ref: Ref, add: Add): void {
  const id = ref.node_id;
  checkMessageTimeout(data, ref, add);
  // nó com anexo (B3.20c): forma e quantidade aqui; o arquivo é conferido no save e no publish, com o banco
  if (data.attachments !== undefined) {
    checkAttachments(data, ref, add);
    return;
  }
  const buttons = choices(data.buttons);
  const quickReplies = choices(data.quick_replies);
  const hasLink = buttons?.some(isLink) ?? false;
  if (typeof data.text !== "string") {
    add("invalid_shape", `O nó "${id}" precisa de text.`, ref);
  } else if (!textOk(data.text, TEXT_MAX)) {
    add("text_length", `O texto do nó "${id}" precisa ter de 1 a ${TEXT_MAX} caracteres.`, ref);
  } else if (hasLink && !textOk(data.text, LINK_TEXT_MAX)) {
    add("link_text_length", `O texto do nó "${id}" tem link e precisa ter de 1 a ${LINK_TEXT_MAX} caracteres.`, ref);
  }
  if (data.image_url !== undefined && typeof data.image_url !== "string") {
    add("invalid_shape", `O nó "${id}" tem image_url inválida.`, ref);
  }

  if (buttons === null) {
    add("invalid_shape", `O nó "${id}" tem buttons inválido: use uma lista de { id, title, type?, url? }.`, ref);
  }
  if (quickReplies === null) {
    add("invalid_shape", `O nó "${id}" tem quick_replies inválido: use uma lista de { id, title }.`, ref);
  }
  const all = [...(buttons ?? []), ...(quickReplies ?? [])];
  if (all.some((c) => !isId(c.id))) {
    add("invalid_id", `Os ids de botões e respostas rápidas do nó "${id}" precisam ter ${ID_RULE}.`, ref);
  }

  if (buttons) {
    if (buttons.length > BUTTONS_MAX) {
      const message = hasLink
        ? `O nó "${id}" tem link e vai no modelo de botões do Instagram: no máximo ${BUTTONS_MAX} botões no total.`
        : `O nó "${id}" pode ter no máximo ${BUTTONS_MAX} botões.`;
      add("buttons_limit", message, ref);
    }
    buttons.forEach((b, i) => {
      if (!textOk(b.title, TITLE_MAX)) {
        add("button_title", `O botão ${i + 1} do nó "${id}" precisa de título com 1 a ${TITLE_MAX} caracteres.`, ref);
      }
      if (isLink(b) && !urlOk(b.url)) {
        add(
          "button_url",
          `O link do botão ${i + 1} do nó "${id}" precisa começar com https://, ter até ${URL_MAX} caracteres e não ter espaço.`,
          ref,
        );
      }
    });
  }
  if (quickReplies) {
    if (quickReplies.length > QUICK_REPLIES_MAX) {
      add("quick_replies_limit", `O nó "${id}" pode ter no máximo ${QUICK_REPLIES_MAX} respostas rápidas.`, ref);
    }
    quickReplies.forEach((q, i) => {
      if (!textOk(q.title, TITLE_MAX)) {
        add(
          "quick_reply_title",
          `A resposta rápida ${i + 1} do nó "${id}" precisa de título com 1 a ${TITLE_MAX} caracteres.`,
          ref,
        );
      }
      if (isLink(q)) {
        add("quick_reply_url", `A resposta rápida ${i + 1} do nó "${id}" não pode ser link: use um botão.`, ref);
      }
    });
  }
  if (buttons && buttons.length > 0 && quickReplies && quickReplies.length > 0) {
    add("buttons_and_quick_replies", `O nó "${id}" não pode ter botões e respostas rápidas ao mesmo tempo.`, ref);
  }

  // id único dentro do nó: o de postback e o de resposta rápida viram handle de saída
  const seen = new Set<string>();
  const repeated = new Set<string>();
  for (const c of all) {
    if (!isId(c.id)) continue;
    if (seen.has(c.id)) repeated.add(c.id);
    seen.add(c.id);
  }
  for (const choiceId of repeated) {
    add("duplicate_id", `O id "${choiceId}" está repetido entre os botões e respostas rápidas do nó "${id}".`, ref);
  }
}

// de 1 a 10 imagens ou 1 arquivo (PDF, vídeo ou áudio); sem texto, botões nem respostas rápidas (text vazio e listas
// vazias, que o editor manda por padrão, não contam)
function checkAttachments(data: Obj, ref: Ref, add: Add): void {
  const id = ref.node_id;
  const list = Array.isArray(data.attachments) ? (data.attachments as unknown[]) : null;
  const valid = list !== null && everyIndex(
    list,
    (a) =>
      isObj(a) && typeof a.type === "string" && ATTACHMENT_TYPES.includes(a.type) && typeof a.asset_id === "string" &&
      UUID_PATTERN.test(a.asset_id),
  );
  if (!valid) {
    add("invalid_shape", `O nó "${id}" tem attachments inválido: use uma lista de { type, asset_id }.`, ref);
  } else {
    const types = (list as Attachment[]).map((a) => a.type);
    const images = types.every((t) => t === "image");
    if (types.length === 0 || (images ? types.length > IMAGES_MAX : types.length !== 1)) {
      add("attachments_count", `O nó "${id}" pode ter de 1 a ${IMAGES_MAX} imagens ou 1 arquivo.`, ref);
    }
  }
  const filled = (v: unknown) => v !== undefined && (typeof v !== "string" || isFilled(v));
  const listed = (v: unknown) => v !== undefined && (!Array.isArray(v) || v.length > 0);
  if (filled(data.text) || listed(data.buttons) || listed(data.quick_replies)) {
    add("attachments_with_content", `O nó "${id}" com mídia não pode ter texto, botões nem respostas rápidas.`, ref);
  }
  if (data.image_url !== undefined && typeof data.image_url !== "string") {
    add("invalid_shape", `O nó "${id}" tem image_url inválida.`, ref);
  }
}

// tempo sem resposta (B3.28): inteiro de 1 a 1380, só em nó com botão de resposta ou resposta rápida (o toque num link
// não chega até nós); o id "timeout" de botão ou resposta rápida fica reservado nesse nó
function checkMessageTimeout(data: Obj, ref: Ref, add: Add): void {
  if (data.timeout_minutes === undefined) return;
  const id = ref.node_id;
  if (!isNum(data.timeout_minutes)) {
    add("invalid_shape", `O nó "${id}" precisa de timeout_minutes numérico.`, ref);
  } else if (!inRange(data.timeout_minutes, 1, MESSAGE_TIMEOUT_MAX)) {
    add(
      "timeout_minutes",
      `O tempo sem resposta do nó "${id}" precisa ser um número inteiro de 1 a ${MESSAGE_TIMEOUT_MAX} minutos.`,
      ref,
    );
  }
  const ids = replyIds(data);
  if (ids === null) return;
  if (ids.length === 0) {
    add(
      "timeout_minutes",
      `O nó "${id}" só pode ter tempo sem resposta se tiver botão de resposta ou resposta rápida. O toque num link não ` +
        "chega até nós.",
      ref,
    );
  } else if (ids.includes(TIMEOUT_HANDLE)) {
    add(
      "invalid_id",
      `O id "timeout" de botão ou resposta rápida do nó "${id}" é reservado para a saída "Sem resposta". Troque o id.`,
      ref,
    );
  }
}

// ids dos botões de resposta e das respostas rápidas (as saídas de escolha); null = listas fora do formato
function replyIds(data: Obj): string[] | null {
  if (data.attachments !== undefined) return [];
  const buttons = choices(data.buttons);
  const quickReplies = choices(data.quick_replies);
  if (buttons === null || quickReplies === null) return null;
  return [...(buttons ?? []).filter((c) => !isLink(c)), ...(quickReplies ?? [])].map((c) => c.id);
}

function checkCondition(data: Obj, ref: Ref, add: Add): void {
  const id = ref.node_id;
  if (!Array.isArray(data.rules)) {
    add("invalid_shape", `O nó "${id}" precisa da lista rules.`, ref);
    return;
  }
  const rules: unknown[] = data.rules;
  // posição vazia ou regra que não é objeto: formato errado, não regra inválida
  if (!everyIndex(rules, isObj)) {
    add("invalid_shape", `O nó "${id}" tem rules inválido: use uma lista de regras.`, ref);
    return;
  }
  if (rules.length === 0) {
    add("condition_rules", `A condição do nó "${id}" precisa de pelo menos uma regra.`, ref);
    return;
  }
  for (let i = 0; i < rules.length; i++) {
    const rule = rules[i];
    const valid = isObj(rule) && (
      (rule.field === "tag" && (rule.op === "has" || rule.op === "not_has") && isFilled(rule.value)) ||
      (rule.field === "follows_account" && (rule.op === "is" || rule.op === "is_not") && rule.value === undefined)
    );
    if (!valid) {
      add(
        "condition_rules",
        `A regra ${i + 1} do nó "${id}" é inválida: use field "tag" (op "has" ou "not_has" e value preenchido) ou field "follows_account" (op "is" ou "is_not", sem value).`,
        ref,
      );
    }
  }
}

function checkAction(data: Obj, ref: Ref, add: Add): void {
  const id = ref.node_id;
  for (const field of ["tag_id", "field_key", "message"]) {
    if (data[field] !== undefined && typeof data[field] !== "string") {
      add("invalid_shape", `O nó "${id}" tem ${field} inválido.`, ref);
    }
  }
  if (data.value !== undefined && !["string", "number", "boolean"].includes(typeof data.value)) {
    add("invalid_shape", `O nó "${id}" tem value inválido.`, ref);
  } else if (typeof data.value === "number" && !Number.isFinite(data.value)) {
    add("action_data", `O value do nó "${id}" precisa ser um número finito.`, ref);
  }
  if (typeof data.kind !== "string") {
    add("invalid_shape", `O nó "${id}" precisa de kind.`, ref);
    return;
  }
  if (!ACTION_KINDS.includes(data.kind)) {
    add("action_data", `O nó "${id}" tem uma ação desconhecida.`, ref);
    return;
  }
  const required = data.kind === "add_tag" || data.kind === "remove_tag"
    ? "tag_id"
    : data.kind === "set_field"
    ? "field_key"
    : data.kind === "notify"
    ? "message"
    : null;
  if (required && !isFilled(data[required])) {
    add("action_data", `A ação "${data.kind}" do nó "${id}" precisa de ${required}.`, ref);
  }
}

function checkPublicReply(data: Obj, ref: Ref, add: Add): void {
  const id = ref.node_id;
  const variants = Array.isArray(data.variants) ? (data.variants as unknown[]) : null;
  if (variants === null || !everyIndex(variants, (v) => typeof v === "string")) {
    add("invalid_shape", `O nó "${id}" precisa da lista variants com textos.`, ref);
    return;
  }
  if (variants.length === 0) {
    add("public_reply_variants", `A resposta pública do nó "${id}" precisa de pelo menos uma variante.`, ref);
    return;
  }
  for (let i = 0; i < variants.length; i++) {
    if (!textOk(variants[i] as string, TEXT_MAX)) {
      add(
        "public_reply_variants",
        `A variante ${i + 1} do nó "${id}" precisa ter de 1 a ${TEXT_MAX} caracteres.`,
        ref,
      );
    }
  }
}

function outputsOf(type: string, data: Obj): Outputs | null {
  switch (type) {
    case "trigger":
      return { handles: new Set([null]), required: [null] };
    case "send_message": {
      const buttons = choices(data.buttons);
      const quickReplies = choices(data.quick_replies);
      if (buttons === null || quickReplies === null) return null;
      const all = [...(buttons ?? []), ...(quickReplies ?? [])];
      if (all.some((c) => !isId(c.id))) return null;
      // botão de link não é saída: nó só com links tem a saída padrão opcional, como mensagem sem botão
      const postbacks = (buttons ?? []).filter((c) => !isLink(c));
      const ids = [...new Set([...postbacks, ...(quickReplies ?? [])].map((c) => c.id))];
      if (ids.length === 0) return { handles: new Set([null]), required: [] };
      // tempo sem resposta válido (B3.28): a saída "timeout" passa a existir e é obrigatória
      if (isNum(data.timeout_minutes) && inRange(data.timeout_minutes, 1, MESSAGE_TIMEOUT_MAX)) {
        return { handles: new Set([...ids, TIMEOUT_HANDLE]), required: [...ids, TIMEOUT_HANDLE] };
      }
      return { handles: new Set(ids), required: ids };
    }
    case "wait_reply":
      return { handles: new Set(["reply", "timeout"]), required: ["reply", "timeout"] };
    case "condition":
      return { handles: new Set(["true", "false"]), required: ["true", "false"] };
    case "handoff":
      return { handles: new Set(), required: [] };
    default:
      return { handles: new Set([null]), required: [] };
  }
}

// undefined: campo ausente; null: formato inválido (inclusive posição vazia ou não objeto)
function choices(value: unknown): Choice[] | undefined | null {
  if (value === undefined) return undefined;
  if (!Array.isArray(value)) return null;
  const list: unknown[] = value;
  const valid = everyIndex(
    list,
    (c) =>
      isObj(c) && typeof c.id === "string" && typeof c.title === "string" &&
      (c.type === undefined || c.type === "postback" || c.type === "url") &&
      (c.type === "url" ? typeof c.url === "string" : c.url === undefined),
  );
  return valid ? (list as Choice[]) : null;
}

function isLink(c: Choice): c is Extract<Choice, { type: "url" }> {
  return c.type === "url";
}

// https, até URL_MAX code points, sem espaço; tamanho antes de parsear
function urlOk(url: string): boolean {
  if (!textOk(url, URL_MAX) || SPACE.test(url)) return false;
  try {
    return new URL(url).protocol === "https:";
  } catch {
    return false;
  }
}

// percorre por índice: every e forEach pulam posições vazias
function everyIndex(list: unknown[], test: (item: unknown) => boolean): boolean {
  for (let i = 0; i < list.length; i++) {
    if (!test(list[i])) return false;
  }
  return true;
}

// conta code points e para ao passar do limite
function textOk(text: string, max: number): boolean {
  let count = 0;
  let filled = false;
  for (const ch of text) {
    if (++count > max) return false;
    if (!filled && !SPACE.test(ch)) filled = true;
  }
  return filled;
}

function inRange(n: number, min: number, max: number): boolean {
  return Number.isInteger(n) && n >= min && n <= max;
}

function isId(value: unknown): value is string {
  return typeof value === "string" && ID_PATTERN.test(value);
}

// formato do ARMED_FROM_PATTERN com data e hora que existem no calendário; fuso até ±14:59
function isArmedFrom(value: string): boolean {
  const m = ARMED_FROM_PATTERN.exec(value);
  if (!m) return false;
  const [year, month, day, hour, minute, second] = m.slice(1, 7).map((v) => Number(v ?? 0));
  const date = new Date(Date.UTC(year, month - 1, day, hour, minute, second));
  return date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day &&
    date.getUTCHours() === hour && date.getUTCMinutes() === minute && date.getUTCSeconds() === second &&
    (m[7] === undefined || (Number(m[7]) <= 14 && Number(m[8]) <= 59)) && !Number.isNaN(Date.parse(value));
}

function isFilled(value: unknown): value is string {
  if (typeof value !== "string") return false;
  for (const ch of value) {
    if (!SPACE.test(ch)) return true;
  }
  return false;
}

function isNum(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value);
}

function isObj(value: unknown): value is Obj {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
