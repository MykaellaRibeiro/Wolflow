// Ícone, cor, largura e título de cada tipo de nó (EditorFluxo.tsx), usados pelo nó e pela paleta.
import {
  Clock,
  GitFork,
  Hourglass,
  MessageCircle,
  Reply,
  Send,
  Tag,
  UserRound,
  type LucideIcon,
} from "lucide-react";

import type { FlowNodeType } from "@/lib/api";
import type { NodeData } from "./flowGraph";

export const NODE_ICON: Record<FlowNodeType, LucideIcon> = {
  trigger: MessageCircle,
  send_message: Send,
  public_reply: Reply,
  wait_reply: Clock,
  delay: Hourglass,
  condition: GitFork,
  action: Tag,
  handoff: UserRound,
};

export const NODE_TONE: Partial<Record<FlowNodeType, string>> = {
  trigger: "bg-flame-soft text-flame-foreground",
  send_message: "bg-lavender text-primary",
  handoff: "bg-flame-soft text-flame-foreground",
};

// Blocos do Instagram: o cabeçalho leva o glifo da marca (public/brand/instagram-glifo.svg) no lugar do lucide.
export const NODE_INSTAGRAM: FlowNodeType[] = ["trigger", "send_message", "public_reply"];

// Cabeçalho colorido: a lógica (condição) e o tempo (esperar) se destacam dos blocos de mensagem. Sem tom de
// aviso (flame e warning ficam para erro e aviso) e visível nos dois temas: primary a 15% e muted.
export const NODE_HEADER: Partial<Record<FlowNodeType, string>> = {
  condition: "bg-primary/15 text-primary",
  delay: "bg-muted text-foreground",
};

// Saídas da condição: "Passou" em success e "Não passou" em destructive (porta, rótulo e ligação).
export const CONDITION_TONE: Record<string, "success" | "destructive"> = {
  true: "success",
  false: "destructive",
};

export const nodeWidth = (type: FlowNodeType) =>
  type === "trigger" || type === "action" ? 240 : 260;

const ACTION_TITLE: Record<string, string> = {
  add_tag: "Adicionar tag",
  remove_tag: "Remover tag",
  set_field: "Preencher campo",
  pause_automation: "Pausar automação",
  notify: "Avisar a equipe",
};

export function nodeTitle(type: FlowNodeType, data: NodeData): string {
  switch (type) {
    case "trigger":
      return data["kind"] === "ig_dm_keyword" ? "Palavra no direct" : "Comentário no post";
    case "send_message":
      return "Mensagem";
    case "public_reply":
      return "Resposta pública";
    case "wait_reply":
      return "Aguardar resposta";
    case "delay":
      return "Esperar";
    case "condition":
      return "Condição";
    case "action":
      return ACTION_TITLE[String(data["kind"])] ?? "Ação";
    case "handoff":
      return "Passar para a equipe";
  }
}
