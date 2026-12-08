// Grafo do contrato (docs/flow-graph-contract.md) <-> nós e ligações do @xyflow/react.
import { createContext } from "react";
import type { Connection, Edge, Node } from "@xyflow/react";

import type { FlowGraph, FlowNodeType, FlowValidationError } from "@/lib/api";

export type NodeData = Record<string, unknown>;
export type BuilderNode = Node<NodeData, FlowNodeType>;
// kind separa botão e quick reply (saídas próprias da mensagem) das saídas de lógica. "link" é botão de
// link: aparece no bloco, mas não é saída (rowsOf); outputsOf nunca o devolve.
export type Output = {
  id: string | null;
  label?: string;
  tone: "primary" | "flame";
  kind?: "button" | "quick_reply" | "link";
};

export const NODE_TYPES: FlowNodeType[] = [
  "trigger",
  "send_message",
  "wait_reply",
  "delay",
  "condition",
  "action",
  "public_reply",
  "handoff",
];
// Tipo do arrastar da paleta para o canvas.
export const DND_TYPE = "application/x-wolflow-node";

export const isNodeType = (t: unknown): t is FlowNodeType => NODE_TYPES.includes(t as FlowNodeType);

const isObj = (v: unknown): v is Record<string, unknown> =>
  typeof v === "object" && v !== null && !Array.isArray(v);

// Dados de um nó recém-criado: o formato de cada tipo, com o que o contrato deixa sem valor fixo
// (conta, tag, texto) para os painéis; até lá o save devolve validation_errors.
export function defaultData(type: FlowNodeType): NodeData {
  switch (type) {
    case "trigger":
      return { kind: "ig_comment", keywords: [], match_mode: "contains" };
    case "send_message":
      return { text: "" };
    case "wait_reply":
      return { timeout_minutes: 60 };
    case "delay":
      return { seconds: 3600 };
    case "condition":
      return { rules: [] };
    case "action":
      return { kind: "add_tag" };
    case "public_reply":
      return { variants: [] };
    case "handoff":
      return {};
  }
}

const list = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);
const text = (v: unknown) => (typeof v === "string" ? v.trim() : "");
const between = (v: unknown, min: number, max: number) =>
  Number.isInteger(v) && (v as number) >= min && (v as number) <= max;
const options = (data: NodeData) =>
  (["buttons", "quick_replies"] as const).flatMap((key) =>
    list(data[key])
      .filter(isObj)
      .filter((o) => typeof o["id"] === "string")
      .map((o) => ({
        id: o["id"] as string,
        title: o["title"],
        kind:
          key === "quick_replies"
            ? ("quick_reply" as const)
            : o["type"] === "url"
              ? ("link" as const)
              : ("button" as const),
      })),
  );
/** Mensagem com botão de link vai no modelo de botões do Instagram: texto até 640 (contrato). */
export const temLink = (data: NodeData) => options(data).some((o) => o.kind === "link");
const rotulo = (title: unknown) =>
  typeof title === "string" && title.trim() ? title : "Sem texto";

/** Post do gatilho de comentário (B3.14). Fluxo antigo sem post_mode: "specific" com media_id, senão "any". */
export type PostMode = "any" | "specific" | "next";
export function postModeOf(data: NodeData): PostMode {
  const m = data["post_mode"];
  if (m === "any" || m === "specific" || m === "next") return m;
  return typeof data["media_id"] === "string" && data["media_id"] ? "specific" : "any";
}

/** Data e hora curtas no fuso do navegador: "08/10 às 18:00". null quando não é data. */
export function dataHora(iso: unknown): string | null {
  if (typeof iso !== "string") return null;
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return null;
  const dia = new Intl.DateTimeFormat("pt-BR", { day: "2-digit", month: "2-digit" }).format(d);
  const hora = new Intl.DateTimeFormat("pt-BR", { hour: "2-digit", minute: "2-digit" }).format(d);
  return `${dia} às ${hora}`;
}

// Atraso (B3.21): o grafo guarda seconds, inteiro de 10 a 82800 (23 h, teto do Instagram). Fluxo salvo antes
// tem minutes (legado): fromGraph converte para seconds ao abrir, e o save manda só seconds.
export const DELAY_MIN = 10;
export const DELAY_MAX = 82_800;
export const DELAY_INVALIDO = "Use um número inteiro, de 10 segundos a 23 horas.";
export const DELAY_JANELA =
  "O valor passa de 23 horas. Use até 23 horas: no Instagram, a mensagem só sai até 24 horas depois da última mensagem do contato.";

/** Segundos do atraso (seconds, ou o legado minutes × 60); null sem número. */
export function delaySegundos(data: NodeData): number | null {
  const s = data["seconds"];
  if (typeof s === "number") return s;
  const m = data["minutes"];
  return typeof m === "number" ? m * 60 : null;
}

/** Caso do erro do atraso, com os reasons do backend (delay_seconds); null quando está certo. */
export function delayReason(s: number | null): "invalid" | "over_window_limit" | null {
  if (s === null || !Number.isInteger(s) || s < DELAY_MIN) return "invalid";
  return s > DELAY_MAX ? "over_window_limit" : null;
}

/** Nome da unidade do atraso para o número: 1 no singular, o resto no plural (canvas e painel). */
export type UnidadeTempo = "s" | "min" | "h";
const NOMES_UNIDADE: Record<UnidadeTempo, [string, string]> = {
  s: ["segundo", "segundos"],
  min: ["minuto", "minutos"],
  h: ["hora", "horas"],
};
export const nomeUnidade = (u: UnidadeTempo, n: number) => NOMES_UNIDADE[u][n === 1 ? 0 : 1];

/** Na maior unidade que dá número inteiro: 3600 → "1 hora"; 5400 → "90 minutos"; 45 → "45 segundos". */
export function segundosLabel(value: unknown): string {
  const s = typeof value === "number" && value > 0 ? value : 0;
  const [n, u]: [number, UnidadeTempo] =
    s && s % 3600 === 0 ? [s / 3600, "h"] : s && s % 60 === 0 ? [s / 60, "min"] : [s, "s"];
  return `${String(n).replace(".", ",")} ${nomeUnidade(u, n)}`;
}

/** Formato do contrato: com seconds, vale seconds; só com minutes, vira seconds (× 60); minutes nunca fica.
 *  Sem nenhum dos dois, o bloco fica sem valor (e com o erro local), sem valor inventado. */
export function normalizarAtraso(data: NodeData): NodeData {
  const { minutes, ...resto } = data;
  if (resto["seconds"] === undefined && typeof minutes === "number") {
    return { ...resto, seconds: minutes * 60 };
  }
  return resto;
}

// Marca do painel do atraso: o texto que não é inteiro, como foi digitado (volta no desfazer, no refazer e ao
// reabrir o painel). Vive só na tela (o bloco mostra o erro e o publicar para); semMarcas tira antes do save.
export const DELAY_CAMPO_INVALIDO = "_campoInvalido";
export const textoInvalido = (data: NodeData): string | null =>
  typeof data[DELAY_CAMPO_INVALIDO] === "string" ? (data[DELAY_CAMPO_INVALIDO] as string) : null;

export function semMarcas(graph: FlowGraph): FlowGraph {
  return {
    ...graph,
    nodes: graph.nodes.map((n) => {
      if (n.type !== "delay" || !(DELAY_CAMPO_INVALIDO in n.data)) return n;
      const { [DELAY_CAMPO_INVALIDO]: _marca, ...data } = n.data;
      return { ...n, data };
    }),
  };
}

/** Caso do erro do atraso de um bloco: campo com texto inválido conta como invalid. */
export function delayIssueReason(data: NodeData): "invalid" | "over_window_limit" | null {
  return textoInvalido(data) !== null ? "invalid" : delayReason(delaySegundos(data));
}

// Checagem local do atraso, no formato do validation_error do backend: o bloco já abre marcado (legado
// acima de 23 h) e o erro some assim que o valor fica certo, sem esperar o save.
export function delayIssues(
  nodes: { id: string; type?: string; data: NodeData }[],
): FlowValidationError[] {
  return nodes.flatMap((n) => {
    const reason = n.type === "delay" ? delayIssueReason(n.data) : null;
    return reason ? [{ code: "delay_seconds", message: "", node_id: n.id, reason }] : [];
  });
}

// Erros do servidor e locais juntos, sem repetir o mesmo problema no mesmo bloco.
const chaveErro = (e: FlowValidationError) =>
  `${e.node_id ?? ""}|${e.edge_id ?? ""}|${e.code}|${e.reason ?? ""}`;
export function juntarErros(
  servidor: FlowValidationError[],
  locais: FlowValidationError[],
): FlowValidationError[] {
  const vistos = new Set(locais.map(chaveErro));
  return [...servidor.filter((e) => !vistos.has(chaveErro(e))), ...locais];
}

export function minutesLabel(value: unknown): string {
  const m = typeof value === "number" && value > 0 ? value : 0;
  if (m > 0 && m % 1440 === 0) return m === 1440 ? "1 dia" : `${m / 1440} dias`;
  if (m < 60) return `${m} min`;
  const h = Math.floor(m / 60);
  return m % 60 ? `${h} h ${m % 60} min` : `${h} h`;
}

// Saídas do contrato. id null = saída padrão; botão e quick reply têm saída própria (flame).
export function outputsOf(type: FlowNodeType, data: NodeData): Output[] {
  switch (type) {
    case "send_message": {
      // Botão de link não é saída. Só com links, a mensagem tem a saída padrão opcional ("Próximo passo").
      const opts = options(data);
      const saidas = opts.filter((o) => o.kind !== "link");
      if (!saidas.length) {
        return [
          opts.length
            ? { id: null, label: "Próximo passo", tone: "primary" }
            : { id: null, tone: "primary" },
        ];
      }
      return saidas.map((o) => ({ id: o.id, label: rotulo(o.title), tone: "flame", kind: o.kind }));
    }
    case "wait_reply":
      return [
        { id: "reply", label: "Respondeu", tone: "primary" },
        {
          id: "timeout",
          label: "Sem resposta",
          tone: "primary",
        },
      ];
    case "condition":
      return [
        { id: "true", label: "Passou", tone: "primary" },
        { id: "false", label: "Não passou", tone: "primary" },
      ];
    case "handoff":
      return [];
    default:
      return [{ id: null, tone: "primary" }];
  }
}

/** Linhas do bloco abaixo da prévia: saídas com rótulo e, na mensagem, os botões de link na ordem
 *  dos botões (sem porta). A saída padrão sem rótulo fica na porta do cabeçalho. */
export function rowsOf(type: FlowNodeType, data: NodeData): Output[] {
  const outs = outputsOf(type, data).filter((o) => o.id !== null || o.label);
  if (type !== "send_message") return outs;
  const links = options(data).flatMap((o, i) =>
    o.kind === "link"
      ? [{ i, out: { id: o.id, label: rotulo(o.title), tone: "flame", kind: "link" } as Output }]
      : [],
  );
  const linhas = outs.filter((o) => o.id !== null);
  for (const { i, out } of links) linhas.splice(i, 0, out);
  return [...linhas, ...outs.filter((o) => o.id === null)];
}

// Campo obrigatório do contrato sem conteúdo: o bloco mostra "Configure este bloco" no lugar da prévia.
export function isIncomplete(type: FlowNodeType, data: NodeData): boolean {
  switch (type) {
    case "trigger":
      return (
        !text(data["ig_account_id"]) ||
        (data["match_mode"] !== "any" && !list(data["keywords"]).some((k) => text(k)))
      );
    case "send_message":
      return !text(data["text"]);
    case "wait_reply":
      return !between(data["timeout_minutes"], 1, 1440);
    case "delay":
      return delaySegundos(data) === null;
    case "condition": {
      const rules = list(data["rules"]).filter(isObj);
      return (
        !rules.length || rules.some((r) => r["field"] !== "follows_account" && !text(r["value"]))
      );
    }
    case "action": {
      const kind = data["kind"];
      if (kind === "add_tag" || kind === "remove_tag") return !text(data["tag_id"]);
      if (kind === "set_field") return !text(data["field_key"]);
      if (kind === "notify") return !text(data["message"]);
      return kind !== "pause_automation";
    }
    case "public_reply": {
      const variants = list(data["variants"]);
      return !variants.length || variants.some((v) => !text(v));
    }
    case "handoff":
      return false;
  }
}

const cut = (s: string, n = 80) => (s.length > n ? `${s.slice(0, n - 1)}…` : s);
export type TagName = (id: unknown) => string;

// Resumo em texto corrido para o leitor de tela (o nome acessível do bloco é título + resumo).
export function nodeSummary(type: FlowNodeType, data: NodeData, tagName: TagName): string {
  if (isIncomplete(type, data)) return "Configure este bloco";
  switch (type) {
    case "trigger": {
      const modoPost = postModeOf(data);
      const desde = dataHora(data["armed_from"]);
      const onde =
        data["kind"] === "ig_dm_keyword"
          ? "mensagem no direct"
          : modoPost === "next"
            ? desde
              ? `próximo post a partir de ${desde}`
              : "próximo post"
            : modoPost === "specific"
              ? "post específico"
              : "qualquer post";
      if (data["match_mode"] === "any") return `${onde}, qualquer texto`;
      const modo = data["match_mode"] === "exact" ? "texto exato" : "contém";
      return `${onde}, ${modo}: ${list(data["keywords"]).map(text).filter(Boolean).join(", ")}`;
    }
    case "send_message": {
      const n = options(data).length;
      return n
        ? `${cut(text(data["text"]))} (${n} ${n === 1 ? "opção" : "opções"})`
        : cut(text(data["text"]));
    }
    case "wait_reply":
      return `espera a resposta por até ${minutesLabel(data["timeout_minutes"])}`;
    case "delay":
      return `esperar ${segundosLabel(delaySegundos(data))}`;
    case "condition":
      return list(data["rules"])
        .filter(isObj)
        .map((r) =>
          r["field"] === "follows_account"
            ? r["op"] === "is_not"
              ? "não segue a conta"
              : "segue a conta"
            : `${r["op"] === "not_has" ? "não tem" : "tem"} a tag ${tagName(r["value"])}`,
        )
        .join(" e ");
    case "action": {
      const kind = data["kind"];
      if (kind === "add_tag" || kind === "remove_tag") return `tag ${tagName(data["tag_id"])}`;
      if (kind === "set_field")
        return `${text(data["field_key"])} recebe ${String(data["value"] ?? "")}`;
      if (kind === "notify") return cut(text(data["message"]));
      return "pausa as automações para este contato";
    }
    case "public_reply": {
      const variants = list(data["variants"]);
      return `${variants.length} ${variants.length === 1 ? "variação" : "variações"}: ${cut(text(variants[0]))}`;
    }
    case "handoff":
      return "a conversa passa para a equipe e o fluxo termina";
  }
}

// Texto de produto de cada validation_error (mw-flow-save e mw-flow-publish): sem id de bloco, sem
// nome técnico. O mesmo texto aparece no bloco do canvas e na lista "Corrija antes de publicar".
const FORMATO = "Este bloco tem um problema de formato. Apague e crie de novo.";
const GATILHO_INCOMPLETO =
  "Escolha a conta, as palavras-chave e o modo de correspondência do gatilho.";
const ISSUE_TEXT: Record<string, string> = {
  trigger_count: "O fluxo precisa de um gatilho, e só um.",
  trigger_account: "Escolha uma conta do Instagram deste workspace no gatilho.",
  text_length: "Escreva a mensagem (até 1000 caracteres).",
  button_title: "Escreva o texto de cada botão (até 20 caracteres).",
  quick_reply_title: "Escreva o texto de cada botão (até 20 caracteres).",
  buttons_limit: "Use até 3 botões nesta mensagem.",
  button_url: "O link do botão precisa começar com https://, sem espaço, com até 2.000 caracteres.",
  quick_reply_url: "Resposta rápida não pode ter link. Use um botão.",
  link_text_length: "Com botão de link, o texto pode ter até 640 caracteres.",
  quick_replies_limit: "Use até 13 respostas rápidas nesta mensagem.",
  buttons_and_quick_replies: "Use botões ou respostas rápidas, não os dois.",
  unreachable: "Este bloco não está ligado ao gatilho.",
  cycle: "Este caminho volta para um bloco anterior. Tire a ligação que fecha a volta.",
  duplicate_edge: "Cada saída liga a um bloco só.",
  edge_handle: "Refaça a ligação que sai deste bloco.",
  edge_dangling: "Refaça a ligação que sai deste bloco.",
  terminal_edge: "Passar para a equipe termina o fluxo: tire a ligação que sai dele.",
  delay_minutes: DELAY_INVALIDO,
  timeout_minutes: "Escolha um prazo de resposta entre 1 minuto e 24 horas.",
  condition_rules: 'Adicione pelo menos uma regra na condição: uma tag ou "segue a conta".',
  public_reply_variants:
    "Escreva pelo menos uma variação da resposta pública (até 1000 caracteres).",
  invalid_shape: FORMATO,
  invalid_id: FORMATO,
  schema_version: FORMATO,
  node_type: FORMATO,
  duplicate_id: FORMATO,
};
const ACTION_TEXT: Record<string, string> = {
  add_tag: "Escolha a tag deste bloco.",
  remove_tag: "Escolha a tag deste bloco.",
  set_field: "Escolha o campo e o valor deste bloco.",
  notify: "Escreva o aviso para a equipe.",
};

// trigger_data pelo reason (B3.14b, tabela do contrato). A message do backend cita o id do bloco e nunca
// aparece; reason desconhecido ou ausente cai em "Revise o gatilho.".
const TRIGGER_REASON: Record<string, string> = {
  unknown_kind: "Escolha onde o fluxo começa: comentário ou direct.",
  invalid_account: "Escolha uma conta do Instagram no gatilho.",
  dm_media_id: "Gatilho de mensagem direta não usa post.",
  invalid_media_id: "Esse post não está mais disponível. Escolha outro.",
  unknown_post_mode: "Escolha em qual post o gatilho vale.",
  dm_post_mode: "Gatilho de mensagem direta não usa post.",
  missing_media_id: "Escolha o post do gatilho.",
  media_id_not_specific: "Tire o post escolhido ou mude para Post específico.",
  armed_from_not_next: "O horário de início só vale em No próximo post.",
  invalid_armed_from: "Use data e hora com fuso.",
  unknown_match_mode: "Escolha como a palavra-chave é comparada.",
  any_with_keywords: "Tire as palavras-chave: o gatilho já vale para qualquer texto.",
  missing_keywords: "Adicione pelo menos uma palavra-chave.",
  too_many_keywords: "Use até 20 palavras-chave.",
  keyword_length: "Cada palavra-chave tem de 1 a 50 caracteres.",
  duplicate_keyword: "Tire a palavra-chave repetida.",
};

const juntar = (itens: string[]) =>
  itens.length > 1 ? `${itens.slice(0, -1).join(", ")} e ${itens.at(-1)}` : (itens[0] ?? "");

const CODIGOS_FORMATO = new Set([
  "invalid_shape",
  "invalid_id",
  "schema_version",
  "node_type",
  "duplicate_id",
]);

export function issueText(
  issue: FlowValidationError,
  node: BuilderNode | undefined,
  _nodes: BuilderNode[],
  edges: Edge[],
): string {
  if (issue.code === "trigger_data") {
    return (issue.reason && TRIGGER_REASON[issue.reason]) || "Revise o gatilho.";
  }
  // delay_seconds pelo reason (B3.21); a message cita o id do bloco e nunca aparece.
  if (issue.code === "delay_seconds") {
    return issue.reason === "over_window_limit" ? DELAY_JANELA : DELAY_INVALIDO;
  }
  if (issue.code === "buttons_limit" && node && temLink(node.data)) {
    return "Com botão de link, a mensagem pode ter até 3 botões.";
  }
  if (issue.code === "action_data") {
    return ACTION_TEXT[String(node?.data["kind"])] ?? "Escolha o que este bloco faz.";
  }
  // Gatilho sem conta escolhida chega como invalid_shape (falta ig_account_id), e o gatilho não se apaga.
  if (issue.code === "invalid_shape" && node?.type === "trigger") return GATILHO_INCOMPLETO;
  // Atraso sem seconds chega como invalid_shape: a mesma frase do erro local, que conta uma vez só.
  if (issue.code === "invalid_shape" && node?.type === "delay") return DELAY_INVALIDO;
  // Erro de formato sem bloco é do fluxo inteiro (rascunho novo, ainda sem nada salvo).
  if (!node && CODIGOS_FORMATO.has(issue.code))
    return "Monte o fluxo antes de publicar: comece pelo gatilho.";
  if (issue.code === "missing_edge") {
    // O validador manda um erro por saída sem ligação; o texto cita as saídas que seguem sem ligação.
    const soltas = node
      ? outputsOf(node.type!, node.data).filter(
          (o) => !edges.some((e) => e.source === node.id && (e.sourceHandle ?? null) === o.id),
        )
      : [];
    const rotulos = soltas.flatMap((o) => (o.label ? [`"${o.label}"`] : []));
    if (!rotulos.length) return "Ligue a saída deste bloco a outro bloco.";
    return rotulos.length === 1
      ? `Ligue a saída ${rotulos[0]} a outro bloco.`
      : `Ligue as saídas ${juntar(rotulos)} a outros blocos.`;
  }
  return ISSUE_TEXT[issue.code] ?? "Revise este bloco antes de publicar.";
}

export type IssueItem = { nodeId: string | null; text: string };

// Erro com node_id fica no bloco; só com edge_id, no bloco de onde sai a ligação. Bloco que não existe
// mais (apagado depois da validação) leva o erro junto. Texto repetido no mesmo bloco aparece uma vez.
export function issueItems(
  issues: FlowValidationError[],
  nodes: BuilderNode[],
  edges: Edge[],
): IssueItem[] {
  const byId = new Map(nodes.map((n) => [n.id, n]));
  const seen = new Set<string>();
  const items: IssueItem[] = [];
  for (const issue of issues) {
    const ref = issue.node_id ?? edges.find((e) => e.id === issue.edge_id)?.source ?? null;
    const node = ref ? byId.get(ref) : undefined;
    if (ref && !node) continue;
    const text = issueText(issue, node, nodes, edges);
    const key = `${ref ?? ""}\n${text}`;
    if (seen.has(key)) continue;
    seen.add(key);
    items.push({ nodeId: ref, text });
  }
  return items;
}

// Avisos do salvar e do publicar (200, não barram), pelo code; a message do backend nunca aparece.
const WARNING_TEXT: Record<string, string> = {
  // fix-ig e B24 (Manywolf docs/recados-front.md:605-608).
  reply_needed:
    "As próximas mensagens só saem quando a pessoa responder. Para ir mais rápido, coloque um botão na mensagem anterior.",
  private_reply_content:
    "Arquivo, imagem ou resposta rápida não sai como resposta ao comentário. Comece com uma mensagem de texto (pode ter botão) e mande o arquivo depois que a pessoa responder.",
  delay_window:
    "Esta mensagem pode chegar mais de 24 horas depois da última mensagem do contato. O Instagram só deixa enviar se ele responder antes.",
  private_reply_expiry:
    "Esta mensagem pode sair mais de 7 dias depois do comentário. O Instagram só aceita resposta privada até 7 dias.",
  armed_from_past:
    "O horário de início já passou. O gatilho vale para o próximo post publicado a partir de agora.",
};
export const warningText = (w: { code: string }) =>
  WARNING_TEXT[w.code] ?? "Este bloco tem um aviso. Confira antes de publicar.";

// Erros da última validação, já em texto de produto, por bloco: os blocos leem daqui o estado de erro.
export const NodeIssuesContext = createContext<ReadonlyMap<string, string[]>>(new Map());
// Avisos do último salvar ou publicar (não barram), já em texto de produto, por bloco; separados dos erros.
export const NodeWarningsContext = createContext<ReadonlyMap<string, string[]>>(new Map());

export function newId(prefix: string): string {
  return `${prefix}-${crypto.randomUUID()}`;
}

export function makeNode(type: FlowNodeType, position: { x: number; y: number }): BuilderNode {
  return {
    id: newId(type.replace("_", "-")),
    type,
    position: { x: Math.round(position.x), y: Math.round(position.y) },
    data: defaultData(type),
    deletable: type !== "trigger",
  };
}

// Leitura tolerante: rascunho novo vem { nodes: [], edges: [] }; sem gatilho, entra um (o contrato exige 1).
export function fromGraph(raw: unknown): { nodes: BuilderNode[]; edges: Edge[] } {
  const g = isObj(raw) ? raw : {};
  const rawNodes = Array.isArray(g["nodes"]) ? (g["nodes"] as unknown[]) : [];
  const nodes: BuilderNode[] = rawNodes
    .filter(isObj)
    .filter((n) => typeof n["id"] === "string")
    .map((n, i) => {
      const p = isObj(n["position"]) ? n["position"] : null;
      const x = p?.["x"];
      const y = p?.["y"];
      const bruto = isObj(n["data"]) ? n["data"] : {};
      // Atraso: a tela e o save usam só seconds (legado em minutes vira seconds).
      const data = n["type"] === "delay" ? normalizarAtraso(bruto) : bruto;
      return {
        id: n["id"] as string,
        type: n["type"] as FlowNodeType,
        position: typeof x === "number" && typeof y === "number" ? { x, y } : { x: 0, y: i * 160 },
        data,
        deletable: n["type"] !== "trigger",
      };
    });
  if (!nodes.some((n) => n.type === "trigger")) nodes.unshift(makeNode("trigger", { x: 0, y: 0 }));
  const ids = new Set(nodes.map((n) => n.id));
  const rawEdges = Array.isArray(g["edges"]) ? (g["edges"] as unknown[]) : [];
  const edges: Edge[] = [];
  for (const e of rawEdges.filter(isObj)) {
    const { id, source, target, sourceHandle } = e;
    if (typeof id !== "string" || typeof source !== "string" || typeof target !== "string")
      continue;
    // Ligação para nó que não existe não tem como aparecer no canvas; o validador já a recusa.
    if (!ids.has(source) || !ids.has(target)) continue;
    edges.push({
      id,
      source,
      target,
      sourceHandle: typeof sourceHandle === "string" ? sourceHandle : null,
    });
  }
  return { nodes, edges };
}

export function toGraph(nodes: BuilderNode[], edges: Edge[]): FlowGraph {
  return {
    schema_version: 1,
    nodes: nodes.map((n) => ({
      id: n.id,
      type: n.type as FlowNodeType,
      position: { x: n.position.x, y: n.position.y },
      data: n.type === "delay" ? normalizarAtraso(n.data) : n.data,
    })),
    edges: edges.map((e) => ({
      id: e.id,
      source: e.source,
      target: e.target,
      sourceHandle: e.sourceHandle ?? null,
    })),
  };
}

// Regras de ligação do contrato: saída existente no nó de origem, uma ligação por saída,
// gatilho sem entrada e nada de ciclo.
export function canConnect(c: Connection | Edge, nodes: BuilderNode[], edges: Edge[]): boolean {
  if (c.source === c.target) return false;
  const source = nodes.find((n) => n.id === c.source);
  const target = nodes.find((n) => n.id === c.target);
  if (!source || !target || target.type === "trigger") return false;
  const handle = c.sourceHandle ?? null;
  if (!outputsOf(source.type as FlowNodeType, source.data).some((o) => o.id === handle)) {
    return false;
  }
  if (edges.some((e) => e.source === c.source && (e.sourceHandle ?? null) === handle)) {
    return false;
  }
  // Ciclo: a origem já é alcançável a partir do destino.
  const seen = new Set<string>();
  const stack = [c.target];
  while (stack.length) {
    const id = stack.pop()!;
    if (id === c.source) return false;
    if (seen.has(id)) continue;
    seen.add(id);
    for (const e of edges) if (e.source === id) stack.push(e.target);
  }
  return true;
}

// Resposta no comentário pelo painel do gatilho. O contrato não tem resposta pública no gatilho: ela é o
// bloco public_reply ligado direto na saída do gatilho (gatilho -> resposta pública -> o que vinha depois).
type Grafo = { nodes: BuilderNode[]; edges: Edge[] };
const saidaDoGatilho = ({ nodes, edges }: Grafo) => {
  const gatilho = nodes.find((n) => n.type === "trigger");
  const saida = gatilho && edges.find((e) => e.source === gatilho.id && !e.sourceHandle);
  return { gatilho, saida, proximo: saida && nodes.find((n) => n.id === saida.target) };
};

export function respostaDoGatilho(g: Grafo): BuilderNode | undefined {
  const { proximo } = saidaDoGatilho(g);
  return proximo?.type === "public_reply" ? proximo : undefined;
}

// Ligar: o bloco entra no lugar do próximo, e o próximo com tudo o que vem depois anda um passo na mesma
// direção (para baixo ou para a direita), para nada ficar por cima.
export function ligarResposta(g: Grafo): Grafo {
  const { gatilho, saida, proximo } = saidaDoGatilho(g);
  if (!gatilho || proximo?.type === "public_reply") return g;
  if (!saida || !proximo) {
    const altura = gatilho.measured?.height ?? 100;
    const resposta = makeNode("public_reply", {
      x: gatilho.position.x,
      y: gatilho.position.y + altura + 82,
    });
    const ligacao = {
      id: newId("ligacao"),
      source: gatilho.id,
      target: resposta.id,
      sourceHandle: null,
    };
    return { nodes: [...g.nodes, resposta], edges: [...g.edges, ligacao] };
  }
  const resposta = makeNode("public_reply", proximo.position);
  const deLado =
    Math.abs(proximo.position.x - gatilho.position.x) >
    Math.abs(proximo.position.y - gatilho.position.y);
  const [dx, dy] = deLado ? [340, 0] : [0, 180];
  const depois = new Set<string>();
  const pilha = [proximo.id];
  while (pilha.length) {
    const id = pilha.pop()!;
    if (depois.has(id)) continue;
    depois.add(id);
    for (const e of g.edges) if (e.source === id) pilha.push(e.target);
  }
  return {
    nodes: [
      ...g.nodes.map((n) =>
        depois.has(n.id) ? { ...n, position: { x: n.position.x + dx, y: n.position.y + dy } } : n,
      ),
      resposta,
    ],
    edges: [
      ...g.edges.map((e) => (e.id === saida.id ? { ...e, target: resposta.id } : e)),
      { id: newId("ligacao"), source: resposta.id, target: proximo.id, sourceHandle: null },
    ],
  };
}

// Desligar: o bloco sai, e o que chegava nele passa a chegar no bloco que vinha depois dele.
export function desligarResposta(g: Grafo): Grafo {
  const resposta = respostaDoGatilho(g);
  if (!resposta) return g;
  const depois = g.edges.find((e) => e.source === resposta.id)?.target;
  return {
    nodes: g.nodes.filter((n) => n.id !== resposta.id),
    edges: g.edges.flatMap((e) => {
      if (e.source === resposta.id) return [];
      if (e.target !== resposta.id) return [e];
      return depois ? [{ ...e, target: depois }] : [];
    }),
  };
}
