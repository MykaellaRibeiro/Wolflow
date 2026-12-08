// Regras comuns dos painéis: limites do contrato (docs/flow-graph-contract.md), exemplo das variáveis
// e leitura do grafo que o painel precisa (gatilho do fluxo, primeira mensagem depois do comentário).
import { createContext, type KeyboardEvent } from "react";
import type { Edge } from "@xyflow/react";

import type { BuilderNode, NodeData } from "../flowGraph";

export type PanelProps = {
  node: BuilderNode;
  nodes: BuilderNode[];
  edges: Edge[];
  readOnly: boolean;
  onChange: (data: NodeData) => void;
  /** Muda os dados de outro bloco (o gatilho edita a resposta pública ligada nele). */
  onChangeNode: (id: string, data: NodeData) => void;
  /** Troca blocos e ligações de uma vez (uma entrada só no Desfazer). */
  onGraph: (g: { nodes: BuilderNode[]; edges: Edge[] }) => void;
};

/** Fluxo aberto no builder (FlowBuilder.tsx): o painel do gatilho lê o estado da versão em vigor. */
export const FluxoAtualContext = createContext<{
  id: string;
  status: string;
  activeVersionId: string | null;
} | null>(null);

/** Texto conta code points (contrato), não unidades UTF-16. */
export const tamanho = (s: string) => Array.from(s).length;
export const texto = (v: unknown) => (typeof v === "string" ? v : "");
export const lista = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);

/** Mensagem de limite de texto do contrato; null quando o texto está certo. */
export function erroTexto(valor: string, max: number, rotulo = "O texto"): string | null {
  if (!valor.trim() || tamanho(valor) > max)
    return `${rotulo} precisa ter de 1 a ${max} caracteres.`;
  return null;
}

/** Variáveis trocadas por um exemplo, só para a prévia. */
export const exemplo = (s: string) =>
  s.replace(/\{\{first_name\}\}/g, "Marina").replace(/@?\{\{username\}\}/g, "@marina.costa");

/** Palavra-chave comparada como o validador: sem espaço nas pontas, sem acento, minúscula. */
export const chavePalavra = (s: string) =>
  s.trim().normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();

/** Id novo de botão ou quick reply: 1 a 64 de A-Z a-z 0-9 _ -, único entre as opções do bloco. */
export function novoIdOpcao(usados: string[]): string {
  let id = "";
  do id = `opcao-${crypto.randomUUID().slice(0, 8)}`;
  while (usados.includes(id));
  return id;
}

export const gatilhoDo = (nodes: BuilderNode[]) => nodes.find((n) => n.type === "trigger");

/** Mensagens que saem logo depois do comentário: as primeiras send_message a partir do gatilho. */
export function primeirasMensagens(nodes: BuilderNode[], edges: Edge[]): Set<string> {
  const gatilho = gatilhoDo(nodes);
  const achadas = new Set<string>();
  if (!gatilho || gatilho.data["kind"] === "ig_dm_keyword") return achadas;
  const tipo = new Map(nodes.map((n) => [n.id, n.type]));
  const vistos = new Set<string>();
  const fila = [gatilho.id];
  while (fila.length) {
    const id = fila.shift()!;
    if (vistos.has(id)) continue;
    vistos.add(id);
    if (id !== gatilho.id && tipo.get(id) === "send_message") {
      achadas.add(id);
      continue;
    }
    for (const e of edges) if (e.source === id) fila.push(e.target);
  }
  return achadas;
}

/** Remove chaves undefined: o grafo guarda só o que o contrato tem. */
export function limpar(data: NodeData): NodeData {
  return Object.fromEntries(Object.entries(data).filter(([, v]) => v !== undefined));
}

/** O TagPicker escolhe várias; aqui vale uma: fica a mais nova, e tirar a atual deixa sem tag. */
export const umaTag = (atual: string, ids: string[]) =>
  ids.find((i) => i !== atual) ?? ids[0] ?? "";

/** Setas num grupo (um só ponto de Tab): movem o foco entre os itens [data-item]; em escolha única,
 *  escolhem também (padrão de radio). */
export function navegarSetas(e: KeyboardEvent<HTMLElement>, escolher: boolean) {
  const passo =
    e.key === "ArrowRight" || e.key === "ArrowDown"
      ? 1
      : e.key === "ArrowLeft" || e.key === "ArrowUp"
        ? -1
        : 0;
  if (!passo) return;
  const itens = [...e.currentTarget.querySelectorAll<HTMLElement>("[data-item]")];
  const atual = itens.indexOf(document.activeElement as HTMLElement);
  const prox = itens[(atual + passo + itens.length) % itens.length];
  if (!prox) return;
  e.preventDefault();
  prox.focus();
  if (escolher && prox.getAttribute("aria-disabled") !== "true") prox.click();
}
