import { assert, assertEquals } from "jsr:@std/assert@1";
import { sendMessage, sendPrivateReply, sendPublicReply } from "../_shared/ig-send.ts";
import { type EngineDeps, type ResumeInput, runFlow } from "./engine.ts";
import type { HandlerResult } from "./handlers.ts";
import type { Rpc } from "./worker.ts";

const NOW = new Date("2026-09-25T12:00:00.000Z");
const ACCOUNT = "0f0f0f0f-0000-4000-8000-000000000001";
const RUN = "run-1";
// B24b: criação da mensagem do run que ficou em sending (antes da resposta da pessoa)
const CREATED_AT = "2026-09-25T11:59:00.000Z";
// last_error do run encerrado pela pausa da conversa (manywolf.end_paused_run, B3.4)
const PAUSED_REASON = "Automação pausada na conversa; o fluxo foi encerrado.";

type Node = { id: string; type: string; data: Record<string, unknown> };
type Edge = { id: string; source: string; target: string; sourceHandle?: string };
type Message = { node: string; status: string; body: string; error?: string };

// tags e campos do workspace do run no banco falso (B2.8)
const WORKSPACE_TAGS = ["tag-vip", "tag-lead"];
const FIELD_TYPES: Record<string, string | undefined> = { idade: "number", apelido: "text" };

function trigger(kind = "ig_comment"): Node {
  return { id: "t1", type: "trigger", data: { kind, ig_account_id: ACCOUNT, keywords: ["quero"], match_mode: "contains" } };
}

function graph(nodes: Node[], edges: Edge[]) {
  return { schema_version: 1, nodes, edges };
}

// marca do botão e da quick reply (B2.7b), calculada aqui à parte: "p" + 20 hexadecimais de sha256(run:nó:id)
async function mark(runId: string, nodeId: string, choiceId: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${runId}:${nodeId}:${choiceId}`));
  return "p" + [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("").slice(0, 20);
}

// banco falso com a mesma regra das RPCs do B2.5a, B2.6 e B2.5b
function world(opts: {
  graph: unknown;
  triggerKind?: string;
  lastInboundAt?: string | null;
  privateReplySentAt?: string | null;
  contact?: { name: string | null; first_name: string | null; username: string | null };
  messages?: Message[];
  responses?: (() => Response)[];
  advanceResult?: boolean;
  commentedAt?: string;
  pausedUntil?: string;
  applyError?: string;
  applyErrorTimes?: number;
  applyNotApplied?: boolean;
  noToken?: boolean;
  slotsFull?: boolean;
  // as primeiras N reservas sem vaga (B10b: a hora está cheia, a seguinte tem vaga)
  slotsFullTimes?: number;
  // B10c: o relógio pula para `at` depois da chamada (nome da RPC ou "signedUrls")
  nowAfter?: { call: string; at: string };
  runStatus?: string;
  currentNode?: string;
  flowActive?: boolean;
  contactTags?: string[];
  publicReplies?: Message[];
  // conversa com a automação pausada (B3.4)
  paused?: boolean;
  // arquivos de fluxo (B3.20d), como manywolf.flow_assets; signedUrls null = dependência ausente
  assets?: { id: string; workspace_id: string; kind: string; path: string; uploaded: boolean }[];
  signedUrls?: EngineDeps["signedUrls"] | null;
  // B3.28c: prazo da espera e toques gravados pela ingest (payload do botão e horário da Meta), como
  // manywolf.advance_message_wait lê; noArbiter = banco antes da 20261129120000 (a função não existe: PGRST202)
  waitingUntil?: string | null;
  taps?: { payload: string; at: string }[];
  noArbiter?: boolean;
  // B24b: mensagens do contato gravadas depois da mensagem do run (payload do botão ou da quick reply; null = texto),
  // como manywolf.confirm_send_by_reply lê; noConfirm = banco antes da 20270158120000 (PGRST202)
  inbound?: { payload: string | null }[];
  noConfirm?: boolean;
}) {
  let applyErrors = opts.applyErrorTimes ?? Number.POSITIVE_INFINITY;
  let slotsFullLeft = opts.slotsFullTimes ?? 0;
  const run = {
    status: opts.runStatus ?? "running",
    current_node_id: (opts.currentNode ?? "t1") as string | null,
    private_reply_sent_at: opts.privateReplySentAt ?? null,
    next_run_at: null as string | null,
    waiting_until: (opts.waitingUntil ?? null) as string | null,
    last_error: null as string | null,
  };
  const messages: Message[] = opts.messages ?? [];
  const steps: { node: string; status: string }[] = [];
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const requests: { url: string; body: Record<string, unknown> }[] = [];
  const logs: { level: string; entry: Record<string, unknown> }[] = [];
  const responses = [...(opts.responses ?? [])];
  const byId = (id: unknown) => messages[Number(id)];
  const tags = new Set(opts.contactTags ?? []);
  const fields: Record<string, unknown> = {};
  const notifications: { kind: string; body: string }[] = [];
  // B24: a última mensagem da pessoa pode chegar entre uma rodada e outra (conversation.last_inbound_at)
  const conversation = { automation_paused: opts.paused ?? false, last_inbound_at: opts.lastInboundAt ?? null };
  const replies: Message[] = opts.publicReplies ?? [];
  const inbound = opts.inbound ?? [];
  // o retry com pausa da resposta pública grava aqui, como o pause_ig_account_sends
  const account = { sends_paused_until: opts.pausedUntil ?? null };
  // dono do run (B2.8b): claim atual de cada job, como manywolf.jobs; o job de INFO começa com o claim dele
  const claims = new Map<unknown, unknown>([[INFO.jobId, INFO.claimToken]]);
  // kind, workspace e run do payload de cada job (B2.8c); sem entrada, o job é run_flow deste run no workspace w1
  const jobs = new Map<unknown, { kind: string; workspace_id: string; run_id: string }>();
  const owner = { job: null as unknown, token: null as unknown };
  const alive = (job: unknown, token: unknown) => job !== null && claims.get(job) === token;
  // mesma regra de manywolf.is_run_owner
  const owns = (args: Record<string, unknown>) =>
    owner.job === args.p_job_id && owner.token === args.p_claim_token && alive(owner.job, owner.token);

  // B10c: o relógio pula para `at` quando a chamada `call` acontece (a janela vence no meio do envio)
  let clock = NOW;
  const tick = (call: string) => {
    if (opts.nowAfter?.call === call) clock = new Date(opts.nowAfter.at);
  };
  const rpc: Rpc = (fn, args, sig) => {
    calls.push({ fn, args });
    tick(fn);
    const ok = (data: unknown) => Promise.resolve({ data, error: null });
    switch (fn) {
      case "acquire_run": {
        // mesma regra de manywolf.acquire_run: claim atual do chamador, job run_flow do workspace do run com o run no
        // payload (B2.8c); com o run em running, outro dono vivo recusa
        const job = jobs.get(args.p_job_id) ?? { kind: "run_flow", workspace_id: "w1", run_id: RUN };
        if (!alive(args.p_job_id, args.p_claim_token)) return ok(false);
        if (job.kind !== "run_flow" || job.workspace_id !== "w1" || job.run_id !== args.p_run_id) return ok(false);
        if (run.status === "running" && owner.job !== null && owner.job !== args.p_job_id && alive(owner.job, owner.token)) {
          return ok(false);
        }
        owner.job = args.p_job_id;
        owner.token = args.p_claim_token;
        return ok(true);
      }
      case "get_run_context":
        return ok({
          workspace_id: "w1",
          status: run.status,
          current_node_id: run.current_node_id,
          graph: opts.graph,
          source_ref: "comment123",
          trigger_kind: opts.triggerKind ?? "ig_comment",
          ig_account_id: ACCOUNT,
          contact: { ...(opts.contact ?? { name: null, first_name: null, username: "ana" }), id: "c1", igsid: "igsid123" },
          conversation: { last_inbound_at: conversation.last_inbound_at, automation_paused: conversation.automation_paused },
          private_reply_sent_at: run.private_reply_sent_at,
          // comentário de 1 h atrás: private reply dentro dos 7 dias
          commented_at: opts.commentedAt ?? "2026-09-25T11:00:00.000Z",
          sends_paused_until: account.sends_paused_until,
          flow_active: opts.flowActive ?? true,
          // B24: espera implícita: o run espera no nó com a mensagem dele ainda pendente (manywolf.get_run_context)
          waiting_reply: run.status === "waiting_input" &&
            messages.some((m) => m.node === run.current_node_id && m.status === "pending"),
        });
      case "advance_run": {
        if (!owns(args) || opts.advanceResult === false) return ok(false);
        // mesma regra do advance_run: nó esperado e run ainda ativo
        if (args.p_expected_node_id !== run.current_node_id || !["running", "waiting_input", "waiting_delay"].includes(run.status)) {
          return ok(false);
        }
        steps.push({ node: String(args.p_expected_node_id), status: String(args.p_step_status) });
        run.current_node_id = args.p_next_node_id as string | null;
        run.status = String(args.p_run_status);
        run.next_run_at = args.p_next_run_at as string | null;
        run.waiting_until = args.p_waiting_until as string | null;
        run.last_error = args.p_error as string | null;
        return ok(true);
      }
      case "advance_message_wait": {
        // mesma regra de manywolf.advance_message_wait (B3.28c): o 1º toque numa escolha do nó até o prazo (inclusive)
        // ganha; com o prazo vencido sem toque a tempo, o prazo; antes do prazo, com toque gravado depois dele, aguarda
        // (B3.28d), e sem toque gravado vale o toque do próprio job. Quem chama move o run para o destino de quem ganha
        // (p_targets); o avanço é o da advance_run (dono e nó esperado)
        if (opts.noArbiter) {
          return Promise.resolve({ data: null, error: { code: "PGRST202", message: "Could not find the function" } });
        }
        const targets = args.p_targets as Record<string, string> | null;
        if ((args.p_input !== "reply" && args.p_input !== "timeout") || typeof targets !== "object" || targets === null) {
          return Promise.resolve({ data: null, error: { code: "22023", message: "Retomada inválida." } });
        }
        if (!owns(args) || run.status !== "waiting_input" || run.current_node_id !== args.p_node_id || !run.waiting_until) {
          return ok({ moved: false });
        }
        const first = (opts.taps ?? []).filter((t) => /^p[0-9a-f]{20}$/.test(t.payload) && t.payload in targets)
          .sort((x, y) => Date.parse(x.at) - Date.parse(y.at))[0];
        const until = Date.parse(run.waiting_until);
        let decided = "";
        let target: string | undefined;
        if (first && Date.parse(first.at) <= until) [decided, target] = ["reply", targets[first.payload]];
        else if (until <= NOW.getTime()) [decided, target] = ["timeout", targets.timeout];
        else if (first) return ok({ moved: false, aguardar: true });
        else if (args.p_input === "reply" && typeof args.p_mark === "string") [decided, target] = ["reply", targets[args.p_mark]];
        if (!target) return ok({ moved: false });
        steps.push({ node: String(args.p_node_id), status: "completed" });
        run.current_node_id = target;
        run.status = "running";
        run.next_run_at = null;
        run.waiting_until = null;
        run.last_error = null;
        return ok({ moved: true, decided, next_node_id: target });
      }
      case "confirm_send_by_reply": {
        // mesma regra de manywolf.confirm_send_by_reply (B24b): dono, run em running no nó e a mensagem do nó em
        // sending; sem mensagem do contato depois dela, nada muda; com resposta, a mensagem vira sent e o run anda pelo
        // 1º toque numa escolha (p_targets) ou pelo p_on_reply
        if (opts.noConfirm) {
          return Promise.resolve({ data: null, error: { code: "PGRST202", message: "Could not find the function" } });
        }
        const m = byId(args.p_message_id);
        if (
          !owns(args) || run.status !== "running" || run.current_node_id !== args.p_node_id || m.status !== "sending" ||
          m.node !== args.p_node_id || inbound.length === 0
        ) {
          return ok({ confirmed: false });
        }
        const targets = args.p_targets as Record<string, string>;
        const o = args.p_on_reply as Record<string, unknown>;
        const tap = inbound.find((r) => typeof r.payload === "string" && /^p[0-9a-f]{20}$/.test(r.payload) && r.payload in targets);
        const [decided, step, next, status, until] = tap
          ? ["click", "completed", targets[tap.payload as string], "running", null]
          : ["reply", String(o.step_status), o.next_node_id as string | null, String(o.run_status), o.waiting_until as string | null];
        m.status = "sent";
        // a resposta privada com o horário da criação da mensagem (antes da resposta da pessoa), não o de agora
        if (args.p_via_private_reply === true) run.private_reply_sent_at ??= CREATED_AT;
        steps.push({ node: String(args.p_node_id), status: String(step) });
        run.current_node_id = next;
        run.status = String(status);
        run.waiting_until = until;
        run.last_error = null;
        return ok({ confirmed: true, decided, run_status: status, next_node_id: next });
      }
      case "create_outbound_message": {
        if (!owns(args)) return ok({ applied: false });
        const i = messages.findIndex((m) => m.node === args.p_node_id);
        if (i >= 0) return ok({ message_id: String(i), status: messages[i].status, existed: true });
        messages.push({ node: String(args.p_node_id), status: "pending", body: String(args.p_body) });
        return ok({ message_id: String(messages.length - 1), status: "pending", existed: false });
      }
      case "claim_outbound_send": {
        const m = byId(args.p_message_id);
        if (!owns(args) || m.status !== "pending") return ok(false);
        m.status = "sending";
        return ok(true);
      }
      case "claim_outbound_send_until": {
        // mesma regra de manywolf.claim_outbound_send_until (B10c2): prazo, vaga e claim juntos; recusa não muda nada
        const none = { slot_window_start: null };
        if (clock.getTime() >= Date.parse(String(args.p_not_after))) return ok({ claimed: false, reason: "deadline", ...none });
        const claimArgs = { p_message_id: args.p_message_id, p_job_id: args.p_job_id, p_claim_token: args.p_claim_token };
        const claimOnly = (slot: unknown) =>
          rpc("claim_outbound_send", claimArgs, sig).then(({ data }) =>
            data === true
              ? ok({ claimed: true, reason: null, slot_window_start: slot })
              : ok({ claimed: false, reason: "not_claimed", ...none })
          );
        if (!args.p_slot_ig_account_id) return claimOnly(null);
        return rpc("reserve_private_reply_slot", { p_ig_account_id: args.p_slot_ig_account_id }, sig).then(({ data }) =>
          data === null ? ok({ claimed: false, reason: "slots_full", ...none }) : claimOnly(data)
        );
      }
      case "release_outbound_send": {
        const m = byId(args.p_message_id);
        if (m.status !== "sending") return ok(false);
        m.status = "pending";
        return ok(true);
      }
      case "mark_message_sent":
        byId(args.p_message_id).status = "sent";
        return ok("sent");
      case "mark_message_failed":
        byId(args.p_message_id).status = "failed";
        return ok(null);
      case "mark_private_reply_sent":
        if (!owns(args)) return ok(false);
        run.private_reply_sent_at ??= NOW.toISOString();
        return ok(true);
      case "get_ig_token":
        return ok(opts.noToken ? null : "token-teste");
      case "flow_asset_paths":
        // mesma regra de manywolf.flow_asset_paths: só os enviados do workspace dado; o que faltar não volta
        return ok((opts.assets ?? []).filter((a) =>
          a.workspace_id === args.p_workspace_id && a.uploaded && (args.p_asset_ids as string[]).includes(a.id)
        ).map((a) => ({ id: a.id, kind: a.kind, mime: "application/octet-stream", path: a.path })));
      case "reserve_private_reply_slot":
        if (slotsFullLeft > 0) {
          slotsFullLeft--;
          return ok(null);
        }
        return ok(opts.slotsFull ? null : "2026-09-25T12:00:00+00:00");
      case "release_private_reply_slot":
      case "pause_ig_account_sends":
      case "mark_ig_account_needs_reconnect":
      case "mark_contact_unreachable":
        return ok(null);
      case "notify_workspace":
        return ok(true);
      case "apply_send_outcome": {
        // mesma regra de manywolf.apply_send_outcome: tudo ou nada, applied false se já aplicado
        if (opts.applyError && applyErrors-- > 0) return Promise.resolve({ data: null, error: { message: opts.applyError } });
        const m = byId(args.p_message_id);
        const o = args.p_outcome as Record<string, unknown>;
        const expected = o.kind === "final" && o.before_send === true ? "pending" : "sending";
        if (
          !owns(args) || opts.applyNotApplied || run.status !== "running" || run.current_node_id !== args.p_expected_node_id ||
          m.status !== expected
        ) {
          return ok({ applied: false, job_action: "done" });
        }
        if (o.kind === "sent") {
          m.status = "sent";
          if (o.via_private_reply) run.private_reply_sent_at ??= NOW.toISOString();
          steps.push({ node: String(args.p_expected_node_id), status: String(o.step_status) });
          run.current_node_id = o.next_node_id as string | null;
          run.status = String(o.run_status);
          run.waiting_until = o.waiting_until as string | null;
          run.next_run_at = o.next_run_at as string | null;
          return ok({ applied: true, job_action: "done" });
        }
        if (o.kind === "retry") {
          m.status = "pending";
          if (o.pause_until) return ok({ applied: true, job_action: "reschedule", run_at: o.pause_until });
          return ok({ applied: true, job_action: "retry" });
        }
        m.status = "failed";
        steps.push({ node: String(args.p_expected_node_id), status: "failed" });
        run.status = String(o.run_status);
        run.last_error = o.last_error as string;
        return ok({ applied: true, job_action: "done" });
      }
      case "get_run_contact_tags":
        return ok((args.p_tag_ids as string[]).filter((t) => tags.has(t)));
      case "apply_flow_action": {
        // mesma regra de manywolf.apply_flow_action: run no nó esperado, efeito e avanço juntos
        const a = args.p_action as Record<string, unknown>;
        const node = String(args.p_expected_node_id);
        if (!owns(args) || run.status !== "running" || run.current_node_id !== node) {
          return ok({ applied: false, run_status: run.status, next_node_id: run.current_node_id });
        }
        let next = args.p_next_node_id as string | null;
        let status = next === null ? "completed" : "running";
        let error: string | null = null;
        if (a.kind === "add_tag" || a.kind === "remove_tag") {
          if (!WORKSPACE_TAGS.includes(String(a.tag_id))) error = "A tag usada no fluxo não existe neste workspace.";
          else if (a.kind === "add_tag") tags.add(String(a.tag_id));
          else tags.delete(String(a.tag_id));
        } else if (a.kind === "set_field") {
          const type = FIELD_TYPES[String(a.field_key)];
          if (type === undefined) error = "O campo usado no fluxo não existe neste workspace.";
          else if (typeof a.value !== (type === "number" ? "number" : "string")) {
            error = `O valor da ação não é válido para o campo "${a.field_key}".`;
          } else fields[String(a.field_key)] = a.value;
        } else if (a.kind === "notify") {
          notifications.push({ kind: "flow_notify", body: String(a.message).trim().slice(0, 500) });
        } else {
          conversation.automation_paused = true;
          if (a.kind === "handoff") notifications.push({ kind: "flow_handoff", body: "Um contato pediu atendimento humano." });
          next = node;
          status = "completed";
        }
        if (error !== null) {
          next = node;
          status = "failed";
        }
        steps.push({ node, status: error === null ? "completed" : "failed" });
        run.current_node_id = next;
        run.status = status;
        run.last_error = error;
        return ok({ applied: true, run_status: status, next_node_id: next });
      }
      case "create_public_reply": {
        if (!owns(args)) return ok({ applied: false });
        const i = replies.findIndex((p) => p.node === args.p_node_id);
        if (i >= 0) return ok({ public_reply_id: String(i), status: replies[i].status, body: replies[i].body, existed: true });
        replies.push({ node: String(args.p_node_id), status: "pending", body: String(args.p_body) });
        return ok({ public_reply_id: String(replies.length - 1), status: "pending", body: String(args.p_body), existed: false });
      }
      case "claim_public_reply": {
        const p = replies[Number(args.p_public_reply_id)];
        if (!owns(args) || run.status !== "running" || p.status !== "pending") return ok(false);
        p.status = "sending";
        return ok(true);
      }
      case "apply_public_reply_outcome": {
        // mesma regra de manywolf.apply_public_reply_outcome: tudo ou nada, applied false se já aplicado
        const p = replies[Number(args.p_public_reply_id)];
        const o = args.p_outcome as Record<string, unknown>;
        const expected = o.kind === "final" && o.before_send === true ? "pending" : "sending";
        if (!owns(args) || run.status !== "running" || run.current_node_id !== args.p_expected_node_id || p.status !== expected) {
          return ok({ applied: false, job_action: "done" });
        }
        if (o.kind === "retry") {
          p.status = "pending";
          account.sends_paused_until = String(o.pause_until);
          return ok({ applied: true, job_action: "reschedule", run_at: o.pause_until });
        }
        p.status = o.kind === "sent" ? "sent" : "failed";
        steps.push({ node: String(args.p_expected_node_id), status: o.kind === "sent" ? "completed" : "failed" });
        run.current_node_id = o.next_node_id as string | null;
        run.status = String(o.run_status);
        run.last_error = o.kind === "sent" ? null : String(o.last_error);
        return ok({ applied: true, job_action: "done" });
      }
      case "end_flow_off_wait": {
        // mesma regra de manywolf.end_flow_off_wait (B24): dono, nó esperado e espera; o fluxo relido sob o lock; o
        // pending do nó vira failed e o run termina completed no mesmo passo
        const node = args.p_expected_node_id as string | null;
        if (!owns(args) || run.current_node_id !== node || run.status !== "waiting_input") {
          return ok({ applied: false, run_status: run.status, next_node_id: run.current_node_id });
        }
        if (opts.flowActive !== false) return ok({ ended: false, reason: "flow_active" });
        for (const m of messages) {
          if (m.node === node && m.status === "pending") {
            m.status = "failed";
            m.error = FLOW_OFF_NOT_SENT;
          }
        }
        steps.push({ node: String(node), status: "skipped" });
        run.status = "completed";
        run.waiting_until = null;
        run.last_error = "fluxo desligado antes da resposta";
        return ok({ applied: true, run_status: "completed", next_node_id: node });
      }
      case "end_paused_run": {
        // mesma regra de manywolf.end_paused_run (B3.4): dono, nó esperado e run ativo; o pending do nó vira failed
        const node = args.p_expected_node_id as string | null;
        if (!owns(args) || run.current_node_id !== node || !["running", "waiting_input", "waiting_delay"].includes(run.status)) {
          return ok({ applied: false, run_status: run.status, next_node_id: run.current_node_id });
        }
        // B3.4b: a pausa relida sob o lock da conversa
        if (!conversation.automation_paused) return ok({ ended: false, reason: "not_paused" });
        for (const m of [...messages, ...replies]) if (m.node === node && m.status === "pending") m.status = "failed";
        steps.push({ node: String(node), status: "skipped" });
        run.status = "completed";
        run.next_run_at = null;
        run.waiting_until = null;
        run.last_error = PAUSED_REASON;
        return ok({ applied: true, run_status: "completed", next_node_id: node });
      }
    }
    return Promise.resolve({ data: null, error: { message: `rpc inesperada ${fn}` } });
  };

  const fakeFetch: typeof fetch = (input, init) => {
    requests.push({ url: String(input), body: init?.body === undefined ? null : JSON.parse(String(init.body)) });
    const next = responses.shift();
    if (!next) return Promise.reject(new TypeError("fetch failed"));
    return Promise.resolve(next());
  };

  // URL assinada falsa com isca no token (B3.20d): nunca pode aparecer em log, rpc ou mensagem gravada
  const signed: { paths: string[]; seconds: number }[] = [];
  const signedUrls: EngineDeps["signedUrls"] = opts.signedUrls === null ? undefined : (paths, seconds) => {
    signed.push({ paths, seconds });
    tick("signedUrls");
    if (opts.signedUrls) return opts.signedUrls(paths, seconds);
    return Promise.resolve(paths.map((path) => ({ path, url: signedUrl(path) })));
  };
  const deps: EngineDeps = {
    rpc,
    send: { sendPrivateReply, sendMessage, sendPublicReply },
    fetch: fakeFetch,
    now: () => clock,
    enqueueJob: () => Promise.resolve({ error: null }),
    log: (level, entry) => logs.push({ level, entry }),
    signedUrls,
  };
  return {
    deps, run, messages, steps, calls, requests, logs, tags, fields, notifications, conversation, replies, claims, jobs,
    owner, signed, inbound,
  };
}

const sent = (mid: string) => () => Response.json({ recipient_id: "x", message_id: mid });
// p_outcome de cada chamada de apply_send_outcome
const outcomes = (w: { calls: { fn: string; args: Record<string, unknown> }[] }) =>
  w.calls.filter((c) => c.fn === "apply_send_outcome").map((c) => c.args.p_outcome);
const signal = new AbortController().signal;
const INFO = { requestId: "req-1", workspaceId: null, lastAttempt: false, jobId: 1, claimToken: "claim-1" };

Deno.test("private reply com botão: envia no comment_id e fica waiting_input no nó", async () => {
  const w = world({
    graph: graph(
      [
        trigger(),
        { id: "m1", type: "send_message", data: { text: "Oi {{first_name}}!", buttons: [{ id: "b1", title: "Quero" }] } },
        { id: "w1", type: "wait_reply", data: { timeout_minutes: 60 } },
        { id: "m2", type: "send_message", data: { text: "a" } },
        { id: "m3", type: "send_message", data: { text: "b" } },
      ],
      [
        { id: "e1", source: "t1", target: "m1" },
        { id: "e2", source: "m1", target: "w1", sourceHandle: "b1" },
        { id: "e3", source: "w1", target: "m2", sourceHandle: "reply" },
        { id: "e4", source: "w1", target: "m3", sourceHandle: "timeout" },
      ],
    ),
    responses: [sent("mid-1")],
  });

  const result = await runFlow(RUN, signal, w.deps, INFO);

  assertEquals(result, { ok: true });
  assertEquals(w.run.status, "waiting_input");
  assertEquals(w.run.current_node_id, "m1");
  // espera o clique por 24 h (B2.7)
  assertEquals(w.run.waiting_until, "2026-09-26T12:00:00.000Z");
  assertEquals(w.steps, [{ node: "t1", status: "completed" }, { node: "m1", status: "entered" }]);
  assertEquals(w.requests.length, 1);
  assertEquals(w.requests[0].body.recipient, { comment_id: "comment123" });
  const message = w.requests[0].body.message as { attachment: { payload: { buttons: unknown[] } } };
  // o botão vai com a marca do run e do nó, não com o id do grafo (B2.7b)
  assertEquals(message.attachment.payload.buttons, [{ type: "postback", title: "Quero", payload: await mark(RUN, "m1", "b1") }]);
  assertEquals(w.messages[0].status, "sent");
  assertEquals(w.run.private_reply_sent_at, NOW.toISOString());
  assertEquals(w.calls.filter((c) => c.fn === "reserve_private_reply_slot").length, 1);
  assertEquals(w.calls.filter((c) => c.fn === "release_private_reply_slot").length, 0);
});

// B3.13: botão de link
const LINK = { id: "l1", title: "Ver site", type: "url", url: "https://exemplo.com/produto?id=1" };
const WEB_URL = { type: "web_url", title: "Ver site", url: "https://exemplo.com/produto?id=1" };
const templateButtons = (w: ReturnType<typeof world>, i = 0) =>
  (w.requests[i].body.message as { attachment: { payload: { buttons: unknown[] } } }).attachment.payload.buttons;

Deno.test("private reply só com link: web_url no comment_id e termina sem aresta", async () => {
  const w = world({
    graph: graph(
      [trigger(), { id: "m1", type: "send_message", data: { text: "Aqui", buttons: [LINK] } }],
      [{ id: "e1", source: "t1", target: "m1" }],
    ),
    responses: [sent("mid-1")],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.requests.length, 1);
  assertEquals(w.requests[0].body.recipient, { comment_id: "comment123" });
  assertEquals(templateButtons(w), [WEB_URL]);
  assertEquals(w.run.status, "completed");
  assertEquals(w.steps, [{ node: "t1", status: "completed" }, { node: "m1", status: "completed" }]);
});

Deno.test("só com link: segue a saída padrão; depois da private reply sem inbound, espera a resposta (B24)", async () => {
  const w = world({
    graph: graph(
      [
        trigger(),
        { id: "m1", type: "send_message", data: { text: "Aqui", buttons: [LINK] } },
        { id: "m2", type: "send_message", data: { text: "dois" } },
      ],
      [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "m2" }],
    ),
    responses: [sent("mid-1")],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.requests.length, 1);
  assertEquals(w.run.status, "waiting_input");
  assertEquals(w.run.current_node_id, "m2");

  // janela aberta: o next envia
  const open = waiting(
    graph(
      [
        trigger("ig_dm_keyword"),
        { id: "m1", type: "send_message", data: { text: "Aqui", buttons: [LINK] } },
        { id: "m2", type: "send_message", data: { text: "dois" } },
      ],
      [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "m2" }],
    ),
    "t1",
    { runStatus: "running", responses: [sent("mid-1"), sent("mid-2")] },
  );
  assertEquals(await runFlow(RUN, signal, open.deps, INFO), { ok: true });
  assertEquals(open.requests[0].body.recipient, { id: "igsid123" });
  assertEquals(templateButtons(open), [WEB_URL]);
  assertEquals(texts(open), [undefined, "dois"]);
  assertEquals(open.run.status, "completed");
});

Deno.test("link e postback: envia os dois, espera o clique e o postback avança", async () => {
  const mixed = () =>
    graph(
      [
        trigger("ig_dm_keyword"),
        { id: "m1", type: "send_message", data: { text: "Escolha", buttons: [LINK, { id: "b1", title: "Sim", type: "postback" }] } },
        { id: "m2", type: "send_message", data: { text: "sim" } },
      ],
      [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "m2", sourceHandle: "b1" }],
    );
  const w = waiting(mixed(), "t1", { runStatus: "running", responses: [sent("mid-1")] });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(templateButtons(w), [WEB_URL, { type: "postback", title: "Sim", payload: await mark(RUN, "m1", "b1") }]);
  assertEquals([w.run.status, w.run.current_node_id], ["waiting_input", "m1"]);

  const r = waiting(mixed(), "m1");
  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b1"), is_echo: false, node_id: "m1" };
  assertEquals(await runFlow(RUN, signal, r.deps, INFO, click), { ok: true });
  assertEquals(texts(r), ["sim"]);
  assertEquals(r.run.status, "completed");

  // a marca do link nunca vale como escolha
  const l = waiting(mixed(), "m1");
  const fake: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "l1"), is_echo: false, node_id: "m1" };
  assertEquals(await runFlow(RUN, signal, l.deps, INFO, fake), { ok: true });
  assertEquals([l.run.status, l.run.current_node_id, l.requests.length], ["waiting_input", "m1", 0]);
});

Deno.test("segundo send depois da private reply sem inbound novo: espera a resposta com a mensagem pendente (B24)", async () => {
  const w = world({
    graph: graph(
      [trigger(), { id: "m1", type: "send_message", data: { text: "um" } }, {
        id: "m2",
        type: "send_message",
        data: { text: "dois" },
      }],
      [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "m2" }],
    ),
    // inbound de 1 h atrás: janela de 24 h aberta, mas anterior à private reply
    lastInboundAt: "2026-09-25T11:00:00.000Z",
    responses: [sent("mid-1")],
  });

  const result = await runFlow(RUN, signal, w.deps, INFO);

  assertEquals(result, { ok: true });
  assertEquals(w.requests.length, 1);
  assertEquals(w.run.status, "waiting_input");
  assertEquals(w.run.current_node_id, "m2");
  assertEquals(w.messages.map((m) => m.status), ["sent", "pending"]);
});

Deno.test("janela aberta: sendMessage no igsid e run completed sem aresta", async () => {
  const w = world({
    graph: graph(
      [trigger("ig_dm_keyword"), { id: "m1", type: "send_message", data: { text: "oi" } }],
      [{ id: "e1", source: "t1", target: "m1" }],
    ),
    triggerKind: "ig_dm_keyword",
    lastInboundAt: "2026-09-25T11:00:00.000Z",
    responses: [sent("mid-1")],
  });

  const result = await runFlow(RUN, signal, w.deps, INFO);

  assertEquals(result, { ok: true });
  assertEquals(w.requests[0].body.recipient, { id: "igsid123" });
  assertEquals(w.run.status, "completed");
  assertEquals(w.run.current_node_id, null);
  assertEquals(w.calls.filter((c) => c.fn === "reserve_private_reply_slot").length, 0);
});

const oneSend = () =>
  graph([trigger(), { id: "m1", type: "send_message", data: { text: "oi" } }], [{
    id: "e1",
    source: "t1",
    target: "m1",
  }]);

Deno.test("mensagem já em sending: não chama o envio e falha o run", async () => {
  const w = world({ graph: oneSend(), messages: [{ node: "m1", status: "sending", body: "oi" }] });

  const result = await runFlow(RUN, signal, w.deps, INFO);

  assertEquals(result, { ok: true });
  assertEquals(w.requests.length, 0);
  assertEquals(w.run.status, "failed");
  assertEquals(w.run.last_error, "envio sem confirmação da Meta; confira a conversa");
  assertEquals(w.messages[0].status, "sending");
});

Deno.test("erro 5xx sem código: mensagem volta pending, vaga devolvida e job com retry", async () => {
  const w = world({ graph: oneSend(), responses: [() => Response.json({}, { status: 503 })] });

  const result = await runFlow(RUN, signal, w.deps, INFO);

  assertEquals(result.ok, false);
  assertEquals(!result.ok && result.retry, true);
  assertEquals(w.messages[0].status, "pending");
  assertEquals(w.run.status, "running");
  assertEquals(w.run.current_node_id, "m1");
  assertEquals(outcomes(w), [{ kind: "retry", slot_window_start: "2026-09-25T12:00:00+00:00" }]);
});

Deno.test("timeout ou rede: fica em sending, job com retry, e a próxima tentativa falha sem reenviar", async () => {
  const w = world({ graph: oneSend(), responses: [] });

  const first = await runFlow(RUN, signal, w.deps, INFO);
  assertEquals(!first.ok && first.retry, true);
  assertEquals(w.messages[0].status, "sending");
  assertEquals(w.calls.filter((c) => c.fn === "release_private_reply_slot").length, 0);
  assertEquals(outcomes(w).length, 0);

  const second = await runFlow(RUN, signal, w.deps, INFO);
  assertEquals(second, { ok: true });
  assertEquals(w.requests.length, 1);
  assertEquals(w.run.status, "failed");
});

Deno.test("erro definitivo: mensagem failed, run failed e job concluído", async () => {
  const w = world({
    graph: oneSend(),
    responses: [() => Response.json({ error: { code: 100, message: "Invalid parameter" } }, { status: 400 })],
  });

  const result = await runFlow(RUN, signal, w.deps, INFO);

  assertEquals(result, { ok: true });
  assertEquals(w.messages[0].status, "failed");
  assertEquals(w.run.status, "failed");
  assertEquals(w.run.last_error, "O Instagram recusou o conteúdo da mensagem.");
  assertEquals(outcomes(w), [{
    kind: "final",
    category: "invalid_param",
    run_status: "failed",
    last_error: "O Instagram recusou o conteúdo da mensagem.",
    error_code: "100",
    reconnect: false,
    unreachable: false,
    notify_kind: null,
    slot_window_start: "2026-09-25T12:00:00+00:00",
  }]);
  // o resultado só entra pela transação: nenhuma RPC de estado avulsa depois do HTTP
  for (const fn of ["mark_message_sent", "mark_message_failed", "release_outbound_send", "release_private_reply_slot"]) {
    assertEquals(w.calls.filter((c) => c.fn === fn).length, 0);
  }
});

Deno.test("wait_reply grava waiting_until e delay grava next_run_at", async () => {
  const wait = world({
    graph: graph(
      [
        trigger(),
        { id: "w1", type: "wait_reply", data: { timeout_minutes: 30 } },
        { id: "a", type: "send_message", data: { text: "a" } },
        { id: "b", type: "send_message", data: { text: "b" } },
      ],
      [
        { id: "e1", source: "t1", target: "w1" },
        { id: "e2", source: "w1", target: "a", sourceHandle: "reply" },
        { id: "e3", source: "w1", target: "b", sourceHandle: "timeout" },
      ],
    ),
  });
  assertEquals(await runFlow(RUN, signal, wait.deps, INFO), { ok: true });
  assertEquals(wait.run.status, "waiting_input");
  assertEquals(wait.run.current_node_id, "w1");
  assertEquals(wait.run.waiting_until, "2026-09-25T12:30:00.000Z");
  assertEquals(wait.run.next_run_at, null);

  const delay = world({
    graph: graph(
      [trigger(), { id: "d1", type: "delay", data: { minutes: 5 } }],
      [{ id: "e1", source: "t1", target: "d1" }],
    ),
  });
  assertEquals(await runFlow(RUN, signal, delay.deps, INFO), { ok: true });
  assertEquals(delay.run.status, "waiting_delay");
  assertEquals(delay.run.current_node_id, "d1");
  assertEquals(delay.run.next_run_at, "2026-09-25T12:05:00.000Z");
  assertEquals(delay.run.waiting_until, null);
});

Deno.test("nó não suportado (imagem no send_message): run failed", async () => {
  const w = world({
    graph: graph(
      [trigger(), { id: "x1", type: "send_message", data: { text: "oi", image_url: "https://exemplo.com/a.png" } }],
      [{ id: "e1", source: "t1", target: "x1" }],
    ),
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.run.status, "failed");
  assertEquals(w.run.current_node_id, "x1");
  assertEquals(w.run.last_error, "nó ainda não suportado");
});

Deno.test("advance_run false: para o loop sem outra leitura", async () => {
  const w = world({ graph: oneSend(), advanceResult: false, responses: [sent("mid-1")] });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.calls.map((c) => c.fn), ["get_run_context", "acquire_run", "advance_run"]);
  assertEquals(w.requests.length, 0);
});

Deno.test("variáveis: first_name cai para a primeira palavra do name e username é renderizado", async () => {
  const w = world({
    graph: graph(
      [trigger(), { id: "m1", type: "send_message", data: { text: "Oi {{first_name}} (@{{username}})" } }],
      [{ id: "e1", source: "t1", target: "m1" }],
    ),
    contact: { name: "  Maria Clara Souza", first_name: null, username: "mclara" },
    responses: [sent("mid-1")],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.messages[0].body, "Oi Maria (@mclara)");
  assertEquals((w.requests[0].body.message as { text: string }).text, "Oi Maria (@mclara)");

  const empty = world({
    graph: graph(
      [trigger(), { id: "m1", type: "send_message", data: { text: "Oi {{first_name}}!" } }],
      [{ id: "e1", source: "t1", target: "m1" }],
    ),
    contact: { name: null, first_name: null, username: null },
    responses: [sent("mid-1")],
  });
  await runFlow(RUN, signal, empty.deps, INFO);
  assertEquals(empty.messages[0].body, "Oi!");
});

Deno.test("variáveis: vazia não deixa espaço antes de pontuação nem espaço duplo", async () => {
  const cases: { text: string; contact: { name: string | null; first_name: string | null; username: string | null }; body: string }[] = [
    {
      text: "Oi {{first_name}}! Toque no botão.",
      contact: { name: null, first_name: null, username: "ana" },
      body: "Oi! Toque no botão.",
    },
    {
      text: "Oi {{first_name}}! Toque no botão.",
      contact: { name: null, first_name: "Ana", username: "ana" },
      body: "Oi Ana! Toque no botão.",
    },
    {
      text: "Oi {{first_name}} {{username}}, tudo bem? Veja : {{first_name}} .",
      contact: { name: null, first_name: null, username: "ana" },
      body: "Oi ana, tudo bem? Veja:.",
    },
    {
      text: "Oi {{username}}, tudo bem?",
      contact: { name: null, first_name: null, username: null },
      body: "Oi, tudo bem?",
    },
    // B2.8c: a vírgula logo antes sai com a variável vazia; a logo depois, só com a variável no começo do texto
    ...[
      ["Olá, {{first_name}}, tudo bem?", "Olá, tudo bem?", "Olá, Ana, tudo bem?"],
      ["{{first_name}}, obrigado", "obrigado", "Ana, obrigado"],
      ["Recebido, {{first_name}}!", "Recebido!", "Recebido, Ana!"],
      ["Oi {{first_name}}!", "Oi!", "Oi Ana!"],
    ].flatMap(([text, empty, filled]) => [
      { text, contact: { name: null, first_name: null, username: "ana" }, body: empty },
      { text, contact: { name: null, first_name: "Ana", username: "ana" }, body: filled },
    ]),
  ];
  for (const c of cases) {
    const w = world({
      graph: graph([trigger(), { id: "m1", type: "send_message", data: { text: c.text } }], [{ id: "e1", source: "t1", target: "m1" }]),
      contact: c.contact,
      responses: [sent("mid-1")],
    });
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
    assertEquals(w.messages[0].body, c.body);
    assertEquals((w.requests[0].body.message as { text: string }).text, c.body);
  }
});

const metaError = (error: Record<string, unknown>, status = 400) => () => Response.json({ error }, { status });
const fns = <T extends { fn: string }>(calls: T[], fn: string) => calls.filter((c) => c.fn === fn);

Deno.test("private reply: 7 dias exatos e 7 dias e 1 minuto expiram sem HTTP; 6 dias envia", async () => {
  for (const commentedAt of ["2026-09-18T12:00:00.000Z", "2026-09-18T11:59:00.000Z"]) {
    const w = world({ graph: oneSend(), commentedAt, responses: [sent("mid-1")] });

    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
    assertEquals(w.requests.length, 0);
    assertEquals(w.run.status, "expired");
    assertEquals(w.run.last_error, "comentário com mais de 7 dias; a Meta não permite responder");
    assertEquals(w.messages[0].status, "failed");
    assertEquals(fns(w.calls, "reserve_private_reply_slot").length, 0);
  }

  const w = world({ graph: oneSend(), commentedAt: "2026-09-19T12:00:00.000Z", responses: [sent("mid-1")] });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.requests.length, 1);
  assertEquals(w.run.status, "completed");
});

Deno.test("cinco 503 seguidos: retry até a 4ª; na 5ª mensagem failed, run failed com last_error e job dead", async () => {
  const w = world({ graph: oneSend(), responses: Array.from({ length: 5 }, () => () => Response.json({}, { status: 503 })) });

  for (let attempt = 1; attempt <= 4; attempt++) {
    const r = await runFlow(RUN, signal, w.deps, { ...INFO, lastAttempt: false });
    assertEquals(!r.ok && r.retry, true);
    assertEquals(w.messages[0].status, "pending");
    assertEquals(w.run.status, "running");
  }
  const last = await runFlow(RUN, signal, w.deps, { ...INFO, lastAttempt: true });

  const userMessage = "O Instagram ficou instável e não conseguimos enviar depois de 5 tentativas.";
  // retry false: finish_job grava dead com este motivo
  assertEquals(last, { ok: false, retry: false, error: userMessage });
  assertEquals(w.requests.length, 5);
  assertEquals(w.messages[0].status, "failed");
  assertEquals(w.run.status, "failed");
  assertEquals(w.run.last_error, userMessage);
  assertEquals(w.run.current_node_id, "m1");
  // uma chamada de apply por tentativa: 4 retry e o final
  const all = outcomes(w) as Record<string, unknown>[];
  assertEquals(all.map((o) => o.kind), ["retry", "retry", "retry", "retry", "final"]);
  assertEquals(all[4].last_error, userMessage);
  assertEquals(all[4].slot_window_start, "2026-09-25T12:00:00+00:00");
  // o texto original da Meta fica só no log
  assertEquals(w.logs.some((l) => l.entry.mensagem_usuario === "Instabilidade na conexão com o Instagram. Vamos tentar de novo."), true);
});

// rpc que falha nas funções pedidas; o resto segue o banco falso
function failing(w: ReturnType<typeof world>, broken: string[]): EngineDeps {
  return {
    ...w.deps,
    rpc: (fn, args, s) =>
      broken.includes(fn) ? Promise.resolve({ data: null, error: { message: `falha em ${fn}` } }) : w.deps.rpc(fn, args, s),
  };
}

Deno.test("erro de banco na última tentativa: advance_run para failed com falha interna antes do job morrer", async () => {
  const w = world({ graph: oneSend(), responses: [sent("mid-1")] });

  const r = await runFlow(RUN, signal, failing(w, ["create_outbound_message"]), { ...INFO, lastAttempt: true });

  assertEquals(r, { ok: false, retry: true, error: "falha: desconhecido" });
  const closing = fns(w.calls, "advance_run").at(-1);
  assertEquals(closing?.args.p_expected_node_id, "m1");
  assertEquals(closing?.args.p_run_status, "failed");
  assertEquals(closing?.args.p_step_status, "failed");
  assertEquals(w.run.status, "failed");
  assertEquals(w.run.last_error, "Falha interna ao processar o fluxo.");

  // fora da última tentativa não encerra
  const early = world({ graph: oneSend(), responses: [sent("mid-1")] });
  await runFlow(RUN, signal, failing(early, ["create_outbound_message"]), INFO);
  assertEquals(early.run.status, "running");
});

Deno.test("erro de banco na última tentativa com advance_run também falhando: não lança e loga", async () => {
  const w = world({ graph: oneSend(), responses: [sent("mid-1")] });

  const r = await runFlow(RUN, signal, failing(w, ["create_outbound_message", "advance_run"]), {
    ...INFO,
    lastAttempt: true,
  });

  assertEquals(r, { ok: false, retry: true, error: "falha: desconhecido" });
  const errors = w.logs.filter((l) => l.level === "error");
  assertEquals(errors.map((l) => l.entry.msg), ["mw-job-worker: run_flow falhou", "mw-job-worker: run_flow não encerrou o run"]);
  for (const l of errors) {
    assertEquals(l.entry.requestId, "req-1");
    assertEquals(l.entry.workspace_id, "w1");
  }
});

Deno.test("190: conta needs_reconnect, aviso ao workspace e run failed", async () => {
  const w = world({ graph: oneSend(), responses: [metaError({ code: 190, message: "Invalid OAuth access token" }, 401)] });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.run.status, "failed");
  assertEquals(w.messages[0].status, "failed");
  const [o] = outcomes(w) as Record<string, unknown>[];
  assertEquals(outcomes(w).length, 1);
  assertEquals([o.kind, o.category, o.reconnect, o.unreachable, o.notify_kind], [
    "final",
    "auth",
    true,
    false,
    "ig_account_needs_reconnect",
  ]);
  assertEquals(fns(w.calls, "mark_ig_account_needs_reconnect").length + fns(w.calls, "notify_workspace").length, 0);
});

Deno.test("368: pausa a conta, avisa, mensagem volta pending e job reagendado para o fim da pausa", async () => {
  const w = world({ graph: oneSend(), responses: [metaError({ code: 368, message: "Temporarily blocked" })] });

  const r = await runFlow(RUN, signal, w.deps, INFO);

  const until = new Date("2026-09-25T13:00:00.000Z");
  assertEquals(r, { ok: false, retry: true, error: "meta:policy_block:368:-:http_400", rescheduleAt: until });
  assertEquals(w.messages[0].status, "pending");
  assertEquals(w.run.status, "running");
  assertEquals(outcomes(w), [{
    kind: "retry",
    pause_until: until.toISOString(),
    slot_window_start: "2026-09-25T12:00:00+00:00",
  }]);
  assertEquals(fns(w.calls, "pause_ig_account_sends").length + fns(w.calls, "notify_workspace").length, 0);
});

Deno.test("368 na última tentativa: reagenda do mesmo jeito, sem terminar o run", async () => {
  const w = world({ graph: oneSend(), responses: [metaError({ code: 368, message: "Temporarily blocked" })] });

  const r = await runFlow(RUN, signal, w.deps, { ...INFO, lastAttempt: true });

  assertEquals(!r.ok && r.rescheduleAt?.toISOString(), "2026-09-25T13:00:00.000Z");
  assertEquals(w.run.status, "running");
  assertEquals(w.messages[0].status, "pending");
});

Deno.test("conta já pausada antes do envio: sem HTTP, sem vaga, mensagem pending e job reagendado", async () => {
  const w = world({ graph: oneSend(), pausedUntil: "2026-09-25T12:30:00.000Z", responses: [sent("mid-1")] });

  const r = await runFlow(RUN, signal, w.deps, INFO);

  assertEquals(!r.ok && r.rescheduleAt?.toISOString(), "2026-09-25T12:30:00.000Z");
  assertEquals(w.requests.length, 0);
  assertEquals(w.messages[0].status, "pending");
  assertEquals(w.run.status, "running");
  assertEquals(fns(w.calls, "reserve_private_reply_slot").length, 0);
  assertEquals(fns(w.calls, "get_ig_token").length, 0);

  // pausa já vencida: envia normalmente
  const done = world({ graph: oneSend(), pausedUntil: "2026-09-25T11:59:00.000Z", responses: [sent("mid-1")] });
  assertEquals(await runFlow(RUN, signal, done.deps, INFO), { ok: true });
  assertEquals(done.requests.length, 1);
});

Deno.test("551 e 1545041: contato unreachable e run failed", async () => {
  for (const error of [{ code: 551, message: "This person isn't available" }, { code: 10, error_subcode: 1545041, message: "x" }]) {
    const w = world({ graph: oneSend(), responses: [metaError(error)] });

    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
    assertEquals(w.run.status, "failed");
    assertEquals(w.messages[0].status, "failed");
    const [o] = outcomes(w) as Record<string, unknown>[];
    assertEquals(outcomes(w).length, 1);
    assertEquals([o.kind, o.category, o.reconnect, o.unreachable, o.notify_kind], ["final", "blocked", false, true, null]);
  }
});

Deno.test("erro de permissão: aviso ig_permission_error e run failed", async () => {
  for (const code of [10, 200, 3]) {
    const w = world({ graph: oneSend(), responses: [metaError({ code, message: "Permission" }, 403)] });

    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
    assertEquals(w.run.status, "failed");
    assertEquals(w.run.last_error, "O app não tem permissão para este envio no Instagram.");
    const [o] = outcomes(w) as Record<string, unknown>[];
    assertEquals(outcomes(w).length, 1);
    assertEquals([o.kind, o.category, o.reconnect, o.unreachable, o.notify_kind], [
      "final",
      "permission",
      false,
      false,
      "ig_permission_error",
    ]);
  }
});

Deno.test("envio ok: uma chamada de apply com sent, mid e o próximo passo do run", async () => {
  const w = world({ graph: oneSend(), responses: [sent("mid-1")] });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(outcomes(w), [{
    kind: "sent",
    mid: "mid-1",
    via_private_reply: true,
    step_status: "completed",
    next_node_id: null,
    run_status: "completed",
    waiting_until: null,
    next_run_at: null,
  }]);
  assertEquals(fns(w.calls, "mark_message_sent").length + fns(w.calls, "mark_private_reply_sent").length, 0);
});

Deno.test("apply_send_outcome falhando: job com retry, mensagem em sending e mid no log", async () => {
  const w = world({ graph: oneSend(), responses: [sent("mid-9")], applyError: "deadlock detected" });

  const r = await runFlow(RUN, signal, w.deps, INFO);

  assertEquals(r, { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(w.messages[0].status, "sending");
  assertEquals(w.run.status, "running");
  const failed = w.logs.find((l) => l.entry.msg === "mw-job-worker: apply_send_outcome falhou");
  assertEquals([failed?.entry.mid, failed?.entry.requestId, failed?.entry.workspace_id], ["mid-9", "req-1", "w1"]);
});

Deno.test("applied false: conclui o job sem repetir nada", async () => {
  const w = world({ graph: oneSend(), responses: [sent("mid-1")], applyNotApplied: true });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(outcomes(w).length, 1);
  assertEquals(w.requests.length, 1);
  // só o advance do gatilho; nada depois do apply
  assertEquals(fns(w.calls, "advance_run").length, 1);
  assertEquals(w.calls.at(-1)?.fn, "apply_send_outcome");
});

Deno.test("logs de sucesso, retry e falha levam requestId e workspace_id", async () => {
  const cases = [
    { responses: [sent("mid-1")], level: "log" },
    { responses: [() => Response.json({}, { status: 503 })], level: "warn" },
    { responses: [metaError({ code: 100, message: "Invalid parameter" })], level: "warn" },
  ];
  for (const c of cases) {
    const w = world({ graph: oneSend(), responses: c.responses });

    await runFlow(RUN, signal, w.deps, INFO);

    assertEquals(w.logs.length > 0, true);
    assertEquals(w.logs.some((l) => l.level === c.level), true);
    for (const l of w.logs) {
      assertEquals(l.entry.requestId, "req-1");
      assertEquals(l.entry.workspace_id, "w1");
      assertEquals(l.entry.run_id, RUN);
    }
  }

  // falha de banco antes de ler o run: workspace do job
  const w = world({ graph: oneSend() });
  const broken: EngineDeps = { ...w.deps, rpc: () => Promise.resolve({ data: null, error: { message: "timeout" } }) };
  await runFlow(RUN, signal, broken, { ...INFO, workspaceId: "w-job" });
  assertEquals(w.logs.map((l) => [l.level, l.entry.requestId, l.entry.workspace_id]), [["error", "req-1", "w-job"]]);
});

// caminhos terminais antes do HTTP, com a mensagem já criada
const beforeSend: {
  name: string;
  opts: Parameters<typeof world>[0];
  lastAttempt: boolean;
  run: string;
  error: string;
  result: HandlerResult;
}[] = [
  {
    name: "janela fechada",
    opts: { graph: graph([trigger("ig_dm_keyword"), { id: "m1", type: "send_message", data: { text: "oi" } }], [{ id: "e1", source: "t1", target: "m1" }]), triggerKind: "ig_dm_keyword" },
    lastAttempt: false,
    run: "ended_window_closed",
    error: "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.",
    result: { ok: true },
  },
  {
    name: "comentário expirado",
    opts: { graph: oneSend(), commentedAt: "2026-09-10T12:00:00.000Z" },
    lastAttempt: false,
    run: "expired",
    error: "comentário com mais de 7 dias; a Meta não permite responder",
    result: { ok: true },
  },
  {
    name: "sem token",
    opts: { graph: oneSend(), noToken: true },
    lastAttempt: false,
    run: "failed",
    error: "A conta do Instagram não está conectada.",
    result: { ok: true },
  },
];

Deno.test("B10b 750/h: sem vaga, reagenda para o início da hora seguinte, também na última tentativa; com vaga, envia uma vez", async () => {
  for (const lastAttempt of [false, true]) {
    const w = world({ graph: oneSend(), slotsFullTimes: 1 });
    const info = { ...INFO, lastAttempt };

    assertEquals(await runFlow(RUN, signal, w.deps, info), {
      ok: false,
      retry: true,
      error: "limite de 750 private replies por hora atingido",
      rescheduleAt: new Date("2026-09-25T13:00:00.000Z"),
    }, `última: ${lastAttempt}`);
    // nada aplicado nem enviado: a mensagem e o run esperam a hora seguinte
    assertEquals([outcomes(w).length, w.requests.length, w.messages[0].status, w.run.status], [0, 0, "pending", "running"]);
    assertEquals(fns(w.calls, "claim_outbound_send").length, 0);

    // hora seguinte, com vaga: envia; rodar de novo não envia 2 vezes
    await runFlow(RUN, signal, w.deps, info);
    await runFlow(RUN, signal, w.deps, info);
    assertEquals([w.requests.length, w.messages.length, fns(w.calls, "reserve_private_reply_slot").length], [1, 1, 2]);
  }
});

Deno.test("terminais antes do HTTP: uma chamada de apply final com o motivo original e sem mark_message_failed", async () => {
  for (const c of beforeSend) {
    const w = world(c.opts);

    assertEquals(await runFlow(RUN, signal, w.deps, { ...INFO, lastAttempt: c.lastAttempt }), c.result, c.name);
    const all = outcomes(w) as Record<string, unknown>[];
    assertEquals(all.length, 1, c.name);
    assertEquals([all[0].kind, all[0].before_send, all[0].run_status, all[0].last_error], ["final", true, c.run, c.error], c.name);
    assertEquals(fns(w.calls, "mark_message_failed").length, 0, c.name);
    assertEquals(fns(w.calls, "claim_outbound_send").length, 0, c.name);
    assertEquals(w.requests.length, 0, c.name);
    assertEquals([w.messages[0].status, w.run.status, w.run.last_error], ["failed", c.run, c.error], c.name);
  }
});

Deno.test("terminais antes do HTTP com apply falhando: job com retry e o retry grava o motivo original", async () => {
  for (const c of beforeSend) {
    const w = world({ ...c.opts, applyError: "deadlock detected", applyErrorTimes: 1 });
    const info = { ...INFO, lastAttempt: c.lastAttempt };

    assertEquals(await runFlow(RUN, signal, w.deps, info), { ok: false, retry: true, error: "falha: desconhecido" }, c.name);
    if (c.lastAttempt) {
      // última tentativa não tem retry: o best effort do B2.5c fecha o run como falha interna
      assertEquals([w.messages[0].status, w.run.status, w.run.last_error], ["pending", "failed", "Falha interna ao processar o fluxo."], c.name);
      continue;
    }
    // nada aplicado: a mensagem continua pending, sem claim nem devolução
    assertEquals([w.messages[0].status, w.run.status], ["pending", "running"], c.name);

    assertEquals(await runFlow(RUN, signal, w.deps, info), c.result, c.name);
    assertEquals([w.messages[0].status, w.run.status, w.run.last_error], ["failed", c.run, c.error], c.name);
    assertEquals(fns(w.calls, "mark_message_failed").length, 0, c.name);
    assertEquals(fns(w.calls, "claim_outbound_send").length + fns(w.calls, "release_outbound_send").length, 0, c.name);
  }
});

// retomada (B2.7): run parado na espera, com a janela aberta por inbound recente
const buttonsFlow = () =>
  graph(
    [
      trigger("ig_dm_keyword"),
      { id: "m1", type: "send_message", data: { text: "Escolha", buttons: [{ id: "b1", title: "Sim" }, { id: "b2", title: "Não" }] } },
      { id: "m2", type: "send_message", data: { text: "sim" } },
      { id: "m3", type: "send_message", data: { text: "não" } },
    ],
    [
      { id: "e1", source: "t1", target: "m1" },
      { id: "e2", source: "m1", target: "m2", sourceHandle: "b1" },
      { id: "e3", source: "m1", target: "m3", sourceHandle: "b2" },
    ],
  );
const waitFlow = () =>
  graph(
    [
      trigger("ig_dm_keyword"),
      { id: "w1", type: "wait_reply", data: { timeout_minutes: 2 } },
      { id: "a", type: "send_message", data: { text: "Recebido!" } },
      { id: "b", type: "send_message", data: { text: "Ainda por aí?" } },
    ],
    [
      { id: "e1", source: "t1", target: "w1" },
      { id: "e2", source: "w1", target: "a", sourceHandle: "reply" },
      { id: "e3", source: "w1", target: "b", sourceHandle: "timeout" },
    ],
  );
const waiting = (g: unknown, node: string, opts: Partial<Parameters<typeof world>[0]> = {}) =>
  world({
    graph: g,
    triggerKind: "ig_dm_keyword",
    lastInboundAt: "2026-09-25T11:59:00.000Z",
    runStatus: "waiting_input",
    currentNode: node,
    responses: [sent("mid-2")],
    // prazo vencido agora (a varredura só cria o job do prazo depois dele)
    waitingUntil: NOW.toISOString(),
    ...opts,
  });
const texts = (w: ReturnType<typeof world>) => w.requests.map((r) => (r.body.message as { text?: string }).text);

Deno.test("retomada: clique no botão e quick reply seguem a aresta da escolha", async () => {
  const w = waiting(buttonsFlow(), "m1");

  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b2"), is_echo: false, node_id: "m1" };
  const r = await runFlow(RUN, signal, w.deps, INFO, click);

  assertEquals(r, { ok: true });
  assertEquals(w.steps, [{ node: "m1", status: "completed" }, { node: "m3", status: "completed" }]);
  assertEquals(texts(w), ["não"]);
  assertEquals(w.requests[0].body.recipient, { id: "igsid123" });
  assertEquals(w.run.status, "completed");

  const qr = waiting(
    graph(
      [
        trigger("ig_dm_keyword"),
        { id: "m1", type: "send_message", data: { text: "Escolha", quick_replies: [{ id: "q1", title: "Sim" }] } },
        { id: "m2", type: "send_message", data: { text: "sim" } },
      ],
      [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "m2", sourceHandle: "q1" }],
    ),
    "m1",
  );
  const input: ResumeInput = { type: "quick_reply", payload: await mark(RUN, "m1", "q1"), is_echo: false, node_id: "m1" };
  assertEquals(await runFlow(RUN, signal, qr.deps, INFO, input), { ok: true });
  assertEquals(texts(qr), ["sim"]);
});

Deno.test("retomada: texto livre, escolha que não é do nó ou id cru do grafo, no nó de botões, não avança", async () => {
  const inputs: ResumeInput[] = [
    { type: "text", payload: null, is_echo: false, node_id: "m1" },
    { type: "postback", payload: "x9", is_echo: false, node_id: "m1" },
    // payload antigo, de antes da marca (B2.7b)
    { type: "postback", payload: "b1", is_echo: false, node_id: "m1" },
  ];
  for (const input of inputs) {
    const w = waiting(buttonsFlow(), "m1");

    assertEquals(await runFlow(RUN, signal, w.deps, INFO, input), { ok: true }, input.type);
    assertEquals(fns(w.calls, "advance_run").length, 0, input.type);
    assertEquals([w.run.status, w.run.current_node_id, w.requests.length], ["waiting_input", "m1", 0], input.type);
  }
});

Deno.test("retomada: no wait_reply, texto, postback e quick reply seguem reply", async () => {
  for (const type of ["text", "postback", "quick_reply"] as const) {
    const w = waiting(waitFlow(), "w1");
    const input: ResumeInput = { type, payload: type === "text" ? null : "b1", is_echo: false, node_id: "w1" };

    assertEquals(await runFlow(RUN, signal, w.deps, INFO, input), { ok: true }, type);
    assertEquals(w.steps, [{ node: "w1", status: "completed" }, { node: "a", status: "completed" }], type);
    assertEquals(texts(w), ["Recebido!"], type);
  }
});

Deno.test("retomada: timeout no wait_reply segue timeout", async () => {
  const w = waiting(waitFlow(), "w1");

  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "timeout", node_id: "w1" }), { ok: true });
  assertEquals(w.steps, [{ node: "w1", status: "completed" }, { node: "b", status: "completed" }]);
  assertEquals(texts(w), ["Ainda por aí?"]);
  assertEquals(w.run.status, "completed");
});

Deno.test("retomada: timeout no nó de botões termina ended_window_closed sem envio", async () => {
  const w = waiting(buttonsFlow(), "m1");

  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "timeout", node_id: "m1" }), { ok: true });
  assertEquals(w.steps, [{ node: "m1", status: "failed" }]);
  assertEquals([w.run.status, w.run.current_node_id, w.run.last_error], [
    "ended_window_closed",
    "m1",
    "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.",
  ]);
  assertEquals(w.requests.length, 0);
});

Deno.test("retomada: delay_done segue a aresta padrão", async () => {
  const w = waiting(
    graph(
      [
        trigger("ig_dm_keyword"),
        { id: "d1", type: "delay", data: { minutes: 5 } },
        { id: "m2", type: "send_message", data: { text: "depois" } },
      ],
      [{ id: "e1", source: "t1", target: "d1" }, { id: "e2", source: "d1", target: "m2" }],
    ),
    "d1",
    { runStatus: "waiting_delay" },
  );

  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "delay_done", node_id: "d1" }), { ok: true });
  assertEquals(w.steps, [{ node: "d1", status: "completed" }, { node: "m2", status: "completed" }]);
  assertEquals(texts(w), ["depois"]);
});

// B3.21: atraso em segundos e espera antes da 1ª resposta
const delayFirst = (kind: string, delay: Record<string, unknown>) =>
  graph(
    [trigger(kind), { id: "d1", type: "delay", data: delay }, { id: "m1", type: "send_message", data: { text: "depois" } }],
    [{ id: "e1", source: "t1", target: "d1" }, { id: "e2", source: "d1", target: "m1" }],
  );

Deno.test("B3.21: delay em seconds agenda em segundos; minutes legado de versão publicada ainda vale até 10080", async () => {
  const s = world({ graph: delayFirst("ig_comment", { seconds: 10 }) });
  assertEquals(await runFlow(RUN, signal, s.deps, INFO), { ok: true });
  assertEquals([s.run.status, s.run.current_node_id, s.run.next_run_at], ["waiting_delay", "d1", "2026-09-25T12:00:10.000Z"]);
  assertEquals(s.requests.length, 0);

  const m = world({ graph: delayFirst("ig_comment", { minutes: 10080 }) });
  assertEquals(await runFlow(RUN, signal, m.deps, INFO), { ok: true });
  assertEquals([m.run.status, m.run.next_run_at], ["waiting_delay", "2026-10-02T12:00:00.000Z"]);
});

Deno.test("B3.21: comentário → espera de 10 s → private reply com o comment_id do source_ref", async () => {
  const w = waiting(delayFirst("ig_comment", { seconds: 10 }), "d1", {
    runStatus: "waiting_delay",
    triggerKind: "ig_comment",
    lastInboundAt: null,
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "delay_done", node_id: "d1" }), { ok: true });
  assertEquals(w.requests.length, 1);
  assertEquals(w.requests[0].body.recipient, { comment_id: "comment123" });
  assertEquals(texts(w), ["depois"]);
  // apply_send_outcome com via_private_reply marca a private reply do run
  assertEquals([w.run.private_reply_sent_at, w.run.status], [NOW.toISOString(), "completed"]);
});

Deno.test("B3.21: DM → espera → DM sai com a janela aberta; com a janela fechada termina ended_window_closed", async () => {
  const open = waiting(delayFirst("ig_dm_keyword", { seconds: 10 }), "d1", { runStatus: "waiting_delay" });
  assertEquals(await runFlow(RUN, signal, open.deps, INFO, { type: "delay_done", node_id: "d1" }), { ok: true });
  assertEquals(open.requests[0].body.recipient, { id: "igsid123" });
  assertEquals([texts(open), open.run.status], [["depois"], "completed"]);

  const closed = waiting(delayFirst("ig_dm_keyword", { seconds: 10 }), "d1", {
    runStatus: "waiting_delay",
    lastInboundAt: "2026-09-24T11:00:00.000Z",
  });
  assertEquals(await runFlow(RUN, signal, closed.deps, INFO, { type: "delay_done", node_id: "d1" }), { ok: true });
  assertEquals([closed.requests.length, closed.run.status], [0, "ended_window_closed"]);
});

Deno.test("retomada: eco não retoma", async () => {
  const w = waiting(waitFlow(), "w1");

  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "text", payload: null, is_echo: true, node_id: "w1" }), { ok: true });
  assertEquals(fns(w.calls, "advance_run").length, 0);
  assertEquals([w.run.status, w.run.current_node_id, w.requests.length], ["waiting_input", "w1", 0]);
});

Deno.test("retomada: input de um nó ou status que o run já deixou não muda o run", async () => {
  // clique atrasado de m1 com o run no wait_reply (não vira resposta); delay_done fora de waiting_delay;
  // clique depois do timeout do nó de botões
  const cases: [unknown, string, string, ResumeInput][] = [
    [waitFlow(), "w1", "waiting_input", { type: "postback", payload: "b1", is_echo: false, node_id: "m1" }],
    [waitFlow(), "w1", "waiting_input", { type: "delay_done", node_id: "w1" }],
    [buttonsFlow(), "m1", "ended_window_closed", { type: "postback", payload: "b1", is_echo: false, node_id: "m1" }],
  ];
  for (const [g, node, status, input] of cases) {
    const w = waiting(g, node, { runStatus: status });
    const name = `${status} ${input.type}`;

    assertEquals(await runFlow(RUN, signal, w.deps, INFO, input), { ok: true }, name);
    assertEquals(fns(w.calls, "advance_run").length, 0, name);
    assertEquals([w.run.status, w.run.current_node_id, w.requests.length], [status, node, 0], name);
  }
});

Deno.test("retomada: fluxo pausado ou arquivado termina completed sem envio", async () => {
  const w = waiting(buttonsFlow(), "m1", { flowActive: false });

  const r = await runFlow(RUN, signal, w.deps, INFO, { type: "postback", payload: "b1", is_echo: false, node_id: "m1" });

  assertEquals(r, { ok: true });
  assertEquals(w.steps, [{ node: "m1", status: "skipped" }]);
  assertEquals([w.run.status, w.run.last_error], ["completed", "fluxo desligado antes da resposta"]);
  assertEquals(w.requests.length + fns(w.calls, "create_outbound_message").length, 0);
});

Deno.test("retomada: duas concorrentes no mesmo nó, uma avança e a outra conclui sem efeito", async () => {
  const w = waiting(buttonsFlow(), "m1");
  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b1"), is_echo: false, node_id: "m1" };

  const results = await Promise.all([runFlow(RUN, signal, w.deps, INFO, click), runFlow(RUN, signal, w.deps, INFO, click)]);

  assertEquals(results, [{ ok: true }, { ok: true }]);
  assertEquals(w.steps.filter((s) => s.node === "m1"), [{ node: "m1", status: "completed" }]);
  assertEquals(texts(w), ["sim"]);
  assertEquals(w.run.status, "completed");
});

Deno.test("retomada na última tentativa sem contexto lido: encerra só no nó do input, não no nó atual", async () => {
  // o job era do nó x0; o run já está esperando em w1
  const w = waiting(waitFlow(), "w1");
  let reads = 0;
  const flaky: EngineDeps = {
    ...w.deps,
    rpc: (fn, args, s) =>
      fn === "get_run_context" && reads++ === 0
        ? Promise.resolve({ data: null, error: { message: "timeout" } })
        : w.deps.rpc(fn, args, s),
  };

  const r = await runFlow(RUN, signal, flaky, { ...INFO, lastAttempt: true }, { type: "timeout", node_id: "x0" });

  assertEquals(r, { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(fns(w.calls, "advance_run").map((c) => c.args.p_expected_node_id), ["x0"]);
  assertEquals([w.run.status, w.run.current_node_id], ["waiting_input", "w1"]);
});

Deno.test("retomada: com dois nós de botão de id b1, o clique antigo do 1º nó não avança o 2º; o do 2º avança", async () => {
  const twoButtons = () =>
    graph(
      [
        trigger("ig_dm_keyword"),
        { id: "m1", type: "send_message", data: { text: "Primeiro", buttons: [{ id: "b1", title: "Sim" }] } },
        { id: "m2", type: "send_message", data: { text: "Segundo", buttons: [{ id: "b1", title: "Sim" }] } },
        { id: "m3", type: "send_message", data: { text: "fim" } },
      ],
      [
        { id: "e1", source: "t1", target: "m1" },
        { id: "e2", source: "m1", target: "m2", sourceHandle: "b1" },
        { id: "e3", source: "m2", target: "m3", sourceHandle: "b1" },
      ],
    );
  const old = waiting(twoButtons(), "m2");
  const stale: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b1"), is_echo: false, node_id: "m2" };

  assertEquals(await runFlow(RUN, signal, old.deps, INFO, stale), { ok: true });
  assertEquals(fns(old.calls, "advance_run").length, 0);
  assertEquals([old.run.status, old.run.current_node_id, old.requests.length], ["waiting_input", "m2", 0]);

  const current = waiting(twoButtons(), "m2");
  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m2", "b1"), is_echo: false, node_id: "m2" };
  assertEquals(await runFlow(RUN, signal, current.deps, INFO, click), { ok: true });
  assertEquals(current.steps, [{ node: "m2", status: "completed" }, { node: "m3", status: "completed" }]);
  assertEquals(texts(current), ["fim"]);
});

Deno.test("retomada: clique de botão de outro run, no mesmo nó e com o mesmo id, não avança", async () => {
  const w = waiting(buttonsFlow(), "m1");
  const other: ResumeInput = { type: "postback", payload: await mark("run-2", "m1", "b1"), is_echo: false, node_id: "m1" };

  assertEquals(await runFlow(RUN, signal, w.deps, INFO, other), { ok: true });
  assertEquals(fns(w.calls, "advance_run").length, 0);
  assertEquals([w.run.status, w.run.current_node_id, w.requests.length], ["waiting_input", "m1", 0]);
});

Deno.test("retomada: resposta e timeout concorrentes no wait_reply, com barreira entre a leitura e o advance_run", async () => {
  // duas respostas da Meta disponíveis: se os dois avançassem, sairiam dois envios
  const w = waiting(waitFlow(), "w1", { responses: [sent("mid-2"), sent("mid-3")] });
  let reads = 0;
  let release = () => {};
  const bothRead = new Promise<void>((resolve) => (release = resolve));
  // nenhum advance_run antes de as duas retomadas lerem o run parado em w1
  const racing: EngineDeps = {
    ...w.deps,
    rpc: async (fn, args, s) => {
      if (fn === "advance_run") await bothRead;
      const res = await w.deps.rpc(fn, args, s);
      if (fn === "get_run_context" && ++reads === 2) release();
      return res;
    },
  };

  const results = await Promise.all([
    runFlow(RUN, signal, racing, INFO, { type: "text", payload: null, is_echo: false, node_id: "w1" }),
    runFlow(RUN, signal, racing, INFO, { type: "timeout", node_id: "w1" }),
  ]);

  assertEquals(results, [{ ok: true }, { ok: true }]);
  assertEquals(fns(w.calls, "advance_run").length, 2);
  assertEquals(w.steps.filter((s) => s.node === "w1"), [{ node: "w1", status: "completed" }]);
  assertEquals(w.requests.length, 1);
  assertEquals(w.run.status, "completed");
});

Deno.test("envio com quick replies: o payload de cada uma é a marca do run e do nó", async () => {
  const w = world({
    graph: graph(
      [
        trigger("ig_dm_keyword"),
        {
          id: "m1",
          type: "send_message",
          data: { text: "Escolha", quick_replies: [{ id: "q1", title: "Sim" }, { id: "q2", title: "Não" }] },
        },
        { id: "m2", type: "send_message", data: { text: "sim" } },
        { id: "m3", type: "send_message", data: { text: "não" } },
      ],
      [
        { id: "e1", source: "t1", target: "m1" },
        { id: "e2", source: "m1", target: "m2", sourceHandle: "q1" },
        { id: "e3", source: "m1", target: "m3", sourceHandle: "q2" },
      ],
    ),
    triggerKind: "ig_dm_keyword",
    lastInboundAt: "2026-09-25T11:59:00.000Z",
    responses: [sent("mid-1")],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  const message = w.requests[0].body.message as { quick_replies: unknown[] };
  assertEquals(message.quick_replies, [
    { content_type: "text", title: "Sim", payload: await mark(RUN, "m1", "q1") },
    { content_type: "text", title: "Não", payload: await mark(RUN, "m1", "q2") },
  ]);
  assertEquals([w.run.status, w.run.current_node_id], ["waiting_input", "m1"]);
});

// B2.8: condição, ação, humano e resposta pública
const conditionFlow = () =>
  graph(
    [
      trigger(),
      {
        id: "c1",
        type: "condition",
        data: { rules: [{ field: "tag", op: "has", value: "tag-vip" }, { field: "tag", op: "not_has", value: "tag-lead" }] },
      },
      { id: "sim", type: "action", data: { kind: "notify", message: "sim" } },
      { id: "nao", type: "action", data: { kind: "notify", message: "não" } },
    ],
    [
      { id: "e1", source: "t1", target: "c1" },
      { id: "e2", source: "c1", target: "sim", sourceHandle: "true" },
      { id: "e3", source: "c1", target: "nao", sourceHandle: "false" },
    ],
  );

Deno.test("condition: todas as regras batem e segue a saída true", async () => {
  const w = world({ graph: conditionFlow(), contactTags: ["tag-vip"] });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(fns(w.calls, "get_run_contact_tags")[0].args.p_tag_ids, ["tag-vip", "tag-lead"]);
  assertEquals(w.steps, [{ node: "t1", status: "completed" }, { node: "c1", status: "completed" }, {
    node: "sim",
    status: "completed",
  }]);
  assertEquals(w.notifications, [{ kind: "flow_notify", body: "sim" }]);
});

Deno.test("condition: uma regra falha (tem a tag do not_has ou não tem a do has) e segue a saída false", async () => {
  for (const contactTags of [["tag-vip", "tag-lead"], []]) {
    const w = world({ graph: conditionFlow(), contactTags });

    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
    assertEquals(w.notifications, [{ kind: "flow_notify", body: "não" }]);
    assertEquals(w.run.status, "completed");
  }
});

// B45: condição "segue a conta"
const followFlow = (op: "is" | "is_not", extra: unknown[] = []) =>
  graph(
    [
      trigger(),
      { id: "c1", type: "condition", data: { rules: [{ field: "follows_account", op }, ...extra] } },
      { id: "sim", type: "action", data: { kind: "notify", message: "sim" } },
      { id: "nao", type: "action", data: { kind: "notify", message: "não" } },
    ],
    [
      { id: "e1", source: "t1", target: "c1" },
      { id: "e2", source: "c1", target: "sim", sourceHandle: "true" },
      { id: "e3", source: "c1", target: "nao", sourceHandle: "false" },
    ],
  );
const follows = (v: unknown) => () => new Response(JSON.stringify({ is_user_follow_business: v, id: "igsid123" }), { status: 200 });

Deno.test("condition follows_account: segue vai por true, não segue por false; GET com token no header", async () => {
  for (const [v, body] of [[true, "sim"], [false, "não"]] as const) {
    const w = world({ graph: followFlow("is"), responses: [follows(v)] });
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
    assertEquals(w.notifications, [{ kind: "flow_notify", body }]);
    assertEquals(w.requests.length, 1);
    assertEquals(w.requests[0].url, "https://graph.instagram.com/v26.0/igsid123?fields=is_user_follow_business");
    assertEquals(fns(w.calls, "get_run_contact_tags").length, 0);
  }
});

Deno.test("condition follows_account is_not: inverte", async () => {
  const w = world({ graph: followFlow("is_not"), responses: [follows(false)] });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.notifications, [{ kind: "flow_notify", body: "sim" }]);
});

Deno.test("condition follows_account: null, erro HTTP, falha de rede, sem token e resposta torta valem 'segue'", async () => {
  const cases: { name: string; opts: Record<string, unknown> }[] = [
    { name: "null", opts: { responses: [follows(null)] } },
    { name: "http 400", opts: { responses: [() => new Response("{}", { status: 400 })] } },
    { name: "rede", opts: { responses: [] } },
    { name: "sem token", opts: { noToken: true, responses: [follows(false)] } },
    { name: "texto", opts: { responses: [follows("false")] } },
  ];
  for (const c of cases) {
    const w = world({ graph: followFlow("is"), ...c.opts });
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true }, c.name);
    assertEquals(w.notifications, [{ kind: "flow_notify", body: "sim" }], c.name);
  }
});

Deno.test("condition follows_account junto com tag: as duas regras em E", async () => {
  const rules = [{ field: "tag", op: "has", value: "tag-vip" }];
  const w = world({ graph: followFlow("is", rules), contactTags: ["tag-vip"], responses: [follows(true)] });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.notifications, [{ kind: "flow_notify", body: "sim" }]);
  const w2 = world({ graph: followFlow("is", rules), contactTags: [], responses: [follows(true)] });
  assertEquals(await runFlow(RUN, signal, w2.deps, INFO), { ok: true });
  assertEquals(w2.notifications, [{ kind: "flow_notify", body: "não" }]);
});

Deno.test("action: add_tag, remove_tag, set_field e notify aplicam o efeito e seguem a aresta padrão", async () => {
  const w = world({
    graph: graph(
      [
        trigger(),
        { id: "a1", type: "action", data: { kind: "add_tag", tag_id: "tag-vip" } },
        { id: "a2", type: "action", data: { kind: "remove_tag", tag_id: "tag-lead" } },
        { id: "a3", type: "action", data: { kind: "set_field", field_key: "idade", value: 42 } },
        { id: "a4", type: "action", data: { kind: "notify", message: "Novo lead" } },
      ],
      [
        { id: "e1", source: "t1", target: "a1" },
        { id: "e2", source: "a1", target: "a2" },
        { id: "e3", source: "a2", target: "a3" },
        { id: "e4", source: "a3", target: "a4" },
      ],
    ),
    contactTags: ["tag-lead"],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals([...w.tags], ["tag-vip"]);
  assertEquals(w.fields, { idade: 42 });
  assertEquals(w.notifications, [{ kind: "flow_notify", body: "Novo lead" }]);
  // cada nó leva a sua aresta padrão; o último, sem aresta, termina o run
  assertEquals(
    fns(w.calls, "apply_flow_action").map((c) => [c.args.p_expected_node_id, c.args.p_next_node_id]),
    [["a1", "a2"], ["a2", "a3"], ["a3", "a4"], ["a4", null]],
  );
  assertEquals([w.run.status, w.run.current_node_id], ["completed", null]);
  assertEquals(w.steps.map((s) => s.status), ["completed", "completed", "completed", "completed", "completed"]);
  assertEquals(w.requests.length, 0);
});

Deno.test("action: set_field com valor inválido termina o run failed com o motivo e não segue", async () => {
  const w = world({
    graph: graph(
      [
        trigger(),
        { id: "a1", type: "action", data: { kind: "set_field", field_key: "idade", value: "abc" } },
        { id: "a2", type: "action", data: { kind: "notify", message: "não chega" } },
      ],
      [{ id: "e1", source: "t1", target: "a1" }, { id: "e2", source: "a1", target: "a2" }],
    ),
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals([w.run.status, w.run.current_node_id], ["failed", "a1"]);
  assertEquals(w.run.last_error, 'O valor da ação não é válido para o campo "idade".');
  assertEquals(w.fields, {});
  assertEquals(w.notifications, []);
});

Deno.test("action: pause_automation pausa a conversa e termina o run completed sem seguir", async () => {
  const w = world({
    graph: graph(
      [
        trigger(),
        { id: "a1", type: "action", data: { kind: "pause_automation" } },
        { id: "a2", type: "action", data: { kind: "notify", message: "não chega" } },
      ],
      [{ id: "e1", source: "t1", target: "a1" }, { id: "e2", source: "a1", target: "a2" }],
    ),
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.conversation.automation_paused, true);
  assertEquals([w.run.status, w.run.current_node_id], ["completed", "a1"]);
  assertEquals(fns(w.calls, "apply_flow_action").length, 1);
  assertEquals(w.notifications, []);
});

Deno.test("handoff: pausa a conversa, avisa com o texto do banco e termina completed", async () => {
  const w = world({
    graph: graph([trigger(), { id: "h1", type: "handoff", data: {} }], [{ id: "e1", source: "t1", target: "h1" }]),
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  const [call] = fns(w.calls, "apply_flow_action");
  assertEquals([call.args.p_action, call.args.p_next_node_id], [{ kind: "handoff" }, null]);
  assertEquals(w.conversation.automation_paused, true);
  assertEquals(w.notifications, [{ kind: "flow_handoff", body: "Um contato pediu atendimento humano." }]);
  assertEquals([w.run.status, w.run.current_node_id], ["completed", "h1"]);
});

Deno.test("action: dois workers no mesmo nó, com barreira entre a leitura e a ação; um aplica e o outro conclui sem efeito", async () => {
  const w = world({
    graph: graph(
      [
        trigger(),
        { id: "a1", type: "action", data: { kind: "add_tag", tag_id: "tag-vip" } },
        { id: "a2", type: "action", data: { kind: "notify", message: "Novo lead" } },
      ],
      [{ id: "e1", source: "t1", target: "a1" }, { id: "e2", source: "a1", target: "a2" }],
    ),
    currentNode: "a1",
  });
  let reads = 0;
  let release = () => {};
  const bothRead = new Promise<void>((resolve) => (release = resolve));
  // nenhuma ação antes de os dois workers lerem o run parado em a1
  const racing: EngineDeps = {
    ...w.deps,
    rpc: async (fn, args, s) => {
      if (fn === "apply_flow_action") await bothRead;
      const res = await w.deps.rpc(fn, args, s);
      if (fn === "get_run_context" && ++reads === 2) release();
      return res;
    },
  };

  const results = await Promise.all([runFlow(RUN, signal, racing, INFO), runFlow(RUN, signal, racing, INFO)]);

  assertEquals(results, [{ ok: true }, { ok: true }]);
  assertEquals(fns(w.calls, "apply_flow_action").filter((c) => c.args.p_expected_node_id === "a1").length, 2);
  assertEquals(w.steps.filter((s) => s.node === "a1"), [{ node: "a1", status: "completed" }]);
  assertEquals([...w.tags], ["tag-vip"]);
  assertEquals(w.notifications, [{ kind: "flow_notify", body: "Novo lead" }]);
  assertEquals(w.run.status, "completed");
});

const VARIANTS = ["Te chamei no direct, {{first_name}}!", "Olha o direct, @{{username}}"];
const CONTACT = { name: null, first_name: "Bia", username: "ana" };
const replied = (id: string) => () => Response.json({ id });
const netFail = (): Response => {
  throw new TypeError("fetch failed");
};
const publicFlow = () =>
  graph(
    [
      trigger(),
      { id: "p1", type: "public_reply", data: { variants: VARIANTS } },
      { id: "m1", type: "send_message", data: { text: "Oi" } },
    ],
    [{ id: "e1", source: "t1", target: "p1" }, { id: "e2", source: "p1", target: "m1" }],
  );
const toReplies = (r: { url: string }) => r.url.endsWith("/comment123/replies");
// p_outcome de cada chamada de apply_public_reply_outcome
const publicOutcomes = (w: { calls: { fn: string; args: Record<string, unknown> }[] }) =>
  fns(w.calls, "apply_public_reply_outcome").map((c) => c.args.p_outcome as Record<string, unknown>);

// variação esperada, calculada aqui à parte: 4 primeiros bytes de sha256(run:nó) como inteiro, mod quantidade
async function variant(runId: string, nodeId: string): Promise<string> {
  const b = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${runId}:${nodeId}`)));
  const text = VARIANTS[(b[0] * 2 ** 24 + b[1] * 2 ** 16 + b[2] * 2 ** 8 + b[3]) % VARIANTS.length];
  return text.replace("{{first_name}}", CONTACT.first_name).replace("{{username}}", CONTACT.username);
}

Deno.test("public_reply em run de comentário: responde no comentário com a variação do run e segue para a DM", async () => {
  const w = world({ graph: publicFlow(), contact: CONTACT, responses: [replied("r1"), sent("mid-1")] });
  const expected = await variant(RUN, "p1");

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.requests.length, 2);
  assertEquals(toReplies(w.requests[0]), true);
  // /replies só aceita message: sem metadata
  assertEquals(w.requests[0].body, { message: expected });
  assertEquals(w.requests[1].body.recipient, { comment_id: "comment123" });
  assertEquals(w.replies, [{ node: "p1", status: "sent", body: expected }]);
  assertEquals(publicOutcomes(w), [{ kind: "sent", reply_id: "r1", next_node_id: "m1", run_status: "running" }]);
  assertEquals(w.steps, [{ node: "t1", status: "completed" }, { node: "p1", status: "completed" }, {
    node: "m1",
    status: "completed",
  }]);
  assertEquals(w.run.status, "completed");
  // o texto da resposta pública nunca vai para o log
  assertEquals(JSON.stringify(w.logs).includes(expected), false);
});

Deno.test("variáveis: vazia não deixa vírgula pendurada na resposta pública nem na DM", async () => {
  const flow = (dm: string) =>
    graph(
      [
        trigger(),
        { id: "p1", type: "public_reply", data: { variants: ["Te mandei no direct, {{first_name}}!"] } },
        { id: "m1", type: "send_message", data: { text: dm } },
      ],
      [{ id: "e1", source: "t1", target: "p1" }, { id: "e2", source: "p1", target: "m1" }],
    );
  const cases = [
    { dm: "Recebido, {{first_name}}!", first_name: null, reply: "Te mandei no direct!", body: "Recebido!" },
    { dm: "Recebido, {{first_name}}!", first_name: "Ana", reply: "Te mandei no direct, Ana!", body: "Recebido, Ana!" },
    { dm: "Oi, {{first_name}}.", first_name: null, reply: "Te mandei no direct!", body: "Oi." },
  ];
  for (const c of cases) {
    const w = world({
      graph: flow(c.dm),
      contact: { name: null, first_name: c.first_name, username: "ana" },
      responses: [replied("r1"), sent("mid-1")],
    });
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
    assertEquals(w.replies[0].body, c.reply);
    assertEquals(w.requests[0].body, { message: c.reply });
    assertEquals(w.messages[0].body, c.body);
    assertEquals((w.requests[1].body.message as { text: string }).text, c.body);
  }
});

Deno.test("public_reply em run de DM: step skipped e segue sem resposta pública", async () => {
  const w = world({
    graph: graph(
      [
        trigger("ig_dm_keyword"),
        { id: "p1", type: "public_reply", data: { variants: VARIANTS } },
        { id: "m1", type: "send_message", data: { text: "Oi" } },
      ],
      [{ id: "e1", source: "t1", target: "p1" }, { id: "e2", source: "p1", target: "m1" }],
    ),
    triggerKind: "ig_dm_keyword",
    lastInboundAt: "2026-09-25T11:59:00.000Z",
    responses: [sent("mid-1")],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(fns(w.calls, "create_public_reply").length, 0);
  assertEquals(w.requests.filter(toReplies).length, 0);
  assertEquals(w.steps, [{ node: "t1", status: "completed" }, { node: "p1", status: "skipped" }, {
    node: "m1",
    status: "completed",
  }]);
  assertEquals(w.run.status, "completed");
});

Deno.test("public_reply com 368: reagenda; com a conta ainda pausada, nenhum HTTP; no fim da pausa, a mesma variação", async () => {
  const w = world({
    graph: publicFlow(),
    contact: CONTACT,
    responses: [metaError({ code: 368, message: "bloqueado" }), replied("r1"), sent("mid-1")],
  });
  const expected = await variant(RUN, "p1");
  const pauseEnd = new Date(NOW.getTime() + 60 * 60_000);

  // o worker que recebeu o 368 grava a pausa e reagenda para o fim dela
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: false, retry: true, error: "meta:policy_block:368:-:http_400", rescheduleAt: pauseEnd });
  assertEquals(publicOutcomes(w)[0], {
    kind: "retry",
    pause_until: pauseEnd.toISOString(),
    next_node_id: "m1",
    run_status: "running",
  });
  assertEquals([w.replies[0].status, w.run.status, w.run.current_node_id], ["pending", "running", "p1"]);

  // próxima execução antes do fim da pausa: lê a pausa gravada e reagenda sem HTTP
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), {
    ok: false,
    retry: true,
    error: "envios da conta pausados",
    rescheduleAt: pauseEnd,
  });
  assertEquals(w.requests.length, 1);
  assertEquals(fns(w.calls, "claim_public_reply").length, 1);
  assertEquals(w.replies[0].status, "pending");

  // depois da pausa: um envio só, com a mesma variação
  const later: EngineDeps = { ...w.deps, now: () => new Date(pauseEnd.getTime() + 60_000) };
  assertEquals(await runFlow(RUN, signal, later, INFO), { ok: true });
  const bodies = fns(w.calls, "create_public_reply").map((c) => c.args.p_body);
  assertEquals(bodies, [expected, expected, expected]);
  assertEquals(w.requests.filter(toReplies).map((r) => r.body.message), [expected, expected]);
  assertEquals(w.replies[0].status, "sent");
  assertEquals(w.run.status, "completed");
});

Deno.test("um executor por run: duas retomadas do botão concorrentes, uma chega ao public_reply e só um HTTP", async () => {
  // duas respostas da Meta disponíveis: se os dois executassem o public_reply, sairiam dois envios
  const w = world({
    graph: graph(
      [
        trigger(),
        { id: "m1", type: "send_message", data: { text: "Oi", buttons: [{ id: "b1", title: "Quero" }] } },
        { id: "p1", type: "public_reply", data: { variants: VARIANTS } },
      ],
      [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "p1", sourceHandle: "b1" }],
    ),
    contact: CONTACT,
    runStatus: "waiting_input",
    currentNode: "m1",
    privateReplySentAt: "2026-09-25T11:00:00.000Z",
    responses: [replied("r1"), replied("r2")],
  });
  let reads = 0;
  let release = () => {};
  const bothRead = new Promise<void>((resolve) => (release = resolve));
  // nenhum advance_run antes de as duas retomadas lerem o run parado em m1
  const racing: EngineDeps = {
    ...w.deps,
    rpc: async (fn, args, s) => {
      if (fn === "advance_run") await bothRead;
      const res = await w.deps.rpc(fn, args, s);
      if (fn === "get_run_context" && ++reads === 2) release();
      return res;
    },
  };
  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b1"), is_echo: false, node_id: "m1" };

  const results = await Promise.all([runFlow(RUN, signal, racing, INFO, click), runFlow(RUN, signal, racing, INFO, click)]);

  assertEquals(results, [{ ok: true }, { ok: true }]);
  assertEquals(fns(w.calls, "advance_run").filter((c) => c.args.p_expected_node_id === "m1").length, 2);
  assertEquals(w.steps.filter((s) => s.node === "m1"), [{ node: "m1", status: "completed" }]);
  assertEquals(fns(w.calls, "create_public_reply").length, 1);
  assertEquals(fns(w.calls, "claim_public_reply").length, 1);
  assertEquals(w.requests.filter(toReplies).length, 1);
  assertEquals(w.steps.filter((s) => s.node === "p1"), [{ node: "p1", status: "completed" }]);
  assertEquals(w.replies.map((r) => r.status), ["sent"]);
  assertEquals(w.run.status, "completed");
});

Deno.test("recuperação: run parado no public_reply com a resposta em sending (worker anterior morto) segue sem HTTP", async () => {
  const w = world({
    graph: graph(
      [
        trigger(),
        { id: "p1", type: "public_reply", data: { variants: VARIANTS } },
        { id: "a1", type: "action", data: { kind: "notify", message: "Novo lead" } },
      ],
      [{ id: "e1", source: "t1", target: "p1" }, { id: "e2", source: "p1", target: "a1" }],
    ),
    contact: CONTACT,
    currentNode: "p1",
    publicReplies: [{ node: "p1", status: "sending", body: "x" }],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.requests.length, 0);
  assertEquals(fns(w.calls, "get_ig_token").length, 0);
  assertEquals(fns(w.calls, "claim_public_reply").length, 0);
  const [step] = fns(w.calls, "advance_run").filter((c) => c.args.p_expected_node_id === "p1");
  assertEquals(
    [step.args.p_step_status, step.args.p_next_node_id, step.args.p_error],
    ["failed", "a1", "resposta pública sem confirmação da Meta"],
  );
  assertEquals(w.replies[0].status, "sending");
  assertEquals(w.steps, [{ node: "p1", status: "failed" }, { node: "a1", status: "completed" }]);
  assertEquals(w.notifications, [{ kind: "flow_notify", body: "Novo lead" }]);
  assertEquals(w.run.status, "completed");
});

Deno.test("public_reply com timeout: fica em sending, segue para a DM na hora e o retry não reenvia", async () => {
  const w = world({ graph: publicFlow(), contact: CONTACT, responses: [netFail, sent("mid-1")] });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.replies[0].status, "sending");
  assertEquals(publicOutcomes(w), []);
  const [step] = fns(w.calls, "advance_run").filter((c) => c.args.p_expected_node_id === "p1");
  assertEquals(
    [step.args.p_step_status, step.args.p_next_node_id, step.args.p_run_status, step.args.p_error],
    ["failed", "m1", "running", "resposta pública sem confirmação da Meta"],
  );
  assertEquals(w.requests.filter(toReplies).length, 1);
  assertEquals(w.run.status, "completed");

  // retry com a resposta ainda em sending: sem HTTP de resposta pública, step failed e segue
  const retry = world({
    graph: publicFlow(),
    contact: CONTACT,
    currentNode: "p1",
    publicReplies: [{ node: "p1", status: "sending", body: "x" }],
    responses: [sent("mid-2")],
  });
  assertEquals(await runFlow(RUN, signal, retry.deps, INFO), { ok: true });
  assertEquals(retry.requests.filter(toReplies).length, 0);
  assertEquals(fns(retry.calls, "claim_public_reply").length, 0);
  assertEquals(retry.steps, [{ node: "p1", status: "failed" }, { node: "m1", status: "completed" }]);
  assertEquals(retry.run.status, "completed");
});

Deno.test("public_reply com 5xx: sem retry do job, motivo gravado e segue para a DM na hora", async () => {
  const w = world({
    graph: publicFlow(),
    contact: CONTACT,
    responses: [metaError({ message: "instável" }, 503), sent("mid-1")],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(publicOutcomes(w), [{
    kind: "final",
    error_code: "transient",
    last_error: "O Instagram ficou instável e a resposta pública não foi enviada.",
    next_node_id: "m1",
    run_status: "running",
  }]);
  assertEquals(w.replies[0].status, "failed");
  assertEquals(w.requests.filter(toReplies).length, 1);
  assertEquals(w.steps.map((s) => [s.node, s.status]), [["t1", "completed"], ["p1", "failed"], ["m1", "completed"]]);
  assertEquals(w.run.status, "completed");
});

Deno.test("public_reply com erro definitivo da Meta: motivo gravado e o fluxo segue para a DM", async () => {
  const w = world({
    graph: publicFlow(),
    contact: CONTACT,
    responses: [metaError({ code: 100, message: "Invalid parameter" }), sent("mid-1")],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(publicOutcomes(w), [{
    kind: "final",
    error_code: "100",
    last_error: "O Instagram recusou o conteúdo da mensagem.",
    next_node_id: "m1",
    run_status: "running",
  }]);
  assertEquals(w.replies[0].status, "failed");
  assertEquals(w.requests[1].body.recipient, { comment_id: "comment123" });
  assertEquals(w.steps.map((s) => [s.node, s.status]), [["t1", "completed"], ["p1", "failed"], ["m1", "completed"]]);
  assertEquals(w.run.status, "completed");
});

// B2.8b: dono do run (job + claim_token)
Deno.test("dono do run: com outro job vivo dono do run em running, conclui sem criar, enviar nem avançar", async () => {
  const w = world({ graph: oneSend(), currentNode: "m1", responses: [sent("mid-1")] });
  w.claims.set(2, "claim-2");
  Object.assign(w.owner, { job: 2, token: "claim-2" });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.calls.map((c) => c.fn), ["get_run_context", "acquire_run"]);
  assertEquals(w.calls[1].args, { p_run_id: RUN, p_job_id: 1, p_claim_token: "claim-1" });
  assertEquals([w.requests.length, w.messages.length, w.run.status, w.run.current_node_id], [0, 0, "running", "m1"]);
  assertEquals(w.owner, { job: 2, token: "claim-2" });
  assertEquals(w.logs.some((l) => l.entry.msg === "mw-job-worker: run_flow outro job é o dono"), true);

  // claim antigo do próprio job (o job foi recuperado e pego de novo): também recusado
  const stale = world({ graph: oneSend(), currentNode: "m1", responses: [sent("mid-1")] });
  stale.claims.set(INFO.jobId, "claim-1b");
  assertEquals(await runFlow(RUN, signal, stale.deps, INFO), { ok: true });
  assertEquals([stale.requests.length, stale.messages.length, stale.owner.job], [0, 0, null]);
});

Deno.test("job que não é do run (outro workspace, outro run, outro kind): conclui sem pegar o run nem enviar", async () => {
  for (
    const job of [
      { kind: "run_flow", workspace_id: "w2", run_id: RUN },
      { kind: "run_flow", workspace_id: "w1", run_id: "run-2" },
      { kind: "process_event", workspace_id: "w1", run_id: RUN },
    ]
  ) {
    const w = world({ graph: oneSend(), currentNode: "m1", responses: [sent("mid-1")] });
    w.jobs.set(INFO.jobId, job);
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
    assertEquals(w.calls.map((c) => c.fn), ["get_run_context", "acquire_run"]);
    assertEquals([w.requests.length, w.messages.length, w.owner.job, w.run.status], [0, 0, null, "running"]);
  }
});

Deno.test("20 nós: o próprio job volta para a fila agora, sem job novo, e o próximo claim segue do nó atual", async () => {
  const actions = Array.from({ length: 21 }, (_, i) => ({ id: `a${i + 1}`, type: "action", data: { kind: "notify", message: `n${i + 1}` } }));
  const w = world({
    graph: graph([trigger(), ...actions], actions.map((a, i) => ({ id: `e${i + 1}`, source: i === 0 ? "t1" : `a${i}`, target: a.id }))),
  });
  const enqueued: unknown[] = [];
  const deps: EngineDeps = {
    ...w.deps,
    enqueueJob: (row) => {
      enqueued.push(row);
      return Promise.resolve({ error: null });
    },
  };

  assertEquals(await runFlow(RUN, signal, deps, INFO), { ok: false, retry: true, error: "continua depois de 20 nós", rescheduleAt: NOW });
  assertEquals([w.run.status, w.run.current_node_id, enqueued.length], ["running", "a20", 0]);

  // reschedule_job zera o claim; o próximo claim do mesmo job vem com outro token
  w.claims.set(INFO.jobId, "claim-1b");
  assertEquals(await runFlow(RUN, signal, deps, { ...INFO, claimToken: "claim-1b" }), { ok: true });
  assertEquals(w.steps.map((s) => s.node), ["t1", ...actions.map((a) => a.id)]);
  assertEquals(w.notifications.length, 21);
  assertEquals([w.run.status, enqueued.length], ["completed", 0]);
});

Deno.test("retomada com 368 depois de avançar: na volta, com o run em running, segue do nó atual e envia uma vez", async () => {
  const w = waiting(buttonsFlow(), "m1", { responses: [metaError({ code: 368, message: "Temporarily blocked" }), sent("mid-3")] });
  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b1"), is_echo: false, node_id: "m1" };

  const first = await runFlow(RUN, signal, w.deps, INFO, click);
  assertEquals(!first.ok && first.rescheduleAt?.toISOString(), "2026-09-25T13:00:00.000Z");
  assertEquals([w.run.status, w.run.current_node_id, w.messages[0].status], ["running", "m2", "pending"]);

  // mesmo job e mesmo input, claim novo: o input já foi usado e o job segue de m2
  w.claims.set(INFO.jobId, "claim-1b");
  assertEquals(await runFlow(RUN, signal, w.deps, { ...INFO, claimToken: "claim-1b" }, click), { ok: true });
  assertEquals(texts(w), ["sim", "sim"]);
  assertEquals(w.messages.map((m) => m.status), ["sent"]);
  assertEquals(w.steps, [{ node: "m1", status: "completed" }, { node: "m2", status: "completed" }]);
  assertEquals(w.run.status, "completed");
});

Deno.test("caminho 1 do Codex: a continuação antiga B com A vivo não executa; recuperados, só um responde no public_reply", async () => {
  const w = world({
    graph: publicFlow(),
    contact: CONTACT,
    currentNode: "p1",
    responses: [replied("r1"), sent("mid-1"), replied("r2"), sent("mid-2")],
  });
  // A levou o run a p1, criou B e o finish_job dele falhou: A segue com o claim gravado no run
  const A = INFO;
  const B = { ...INFO, jobId: 2, claimToken: "claim-2" };
  w.claims.set(B.jobId, B.claimToken);
  Object.assign(w.owner, { job: A.jobId, token: A.claimToken });

  assertEquals(await runFlow(RUN, signal, w.deps, B), { ok: true });
  assertEquals([w.requests.length, w.replies.length], [0, 0]);

  // 10 min depois A é recuperado e pego de novo (claim novo); A e B rodam juntos
  w.claims.set(A.jobId, "claim-1b");
  const results = await Promise.all([runFlow(RUN, signal, w.deps, B), runFlow(RUN, signal, w.deps, { ...A, claimToken: "claim-1b" })]);

  assertEquals(results, [{ ok: true }, { ok: true }]);
  assertEquals(w.requests.filter(toReplies).length, 1);
  assertEquals(w.replies.map((r) => r.status), ["sent"]);
  assertEquals(w.steps.filter((s) => s.node === "p1"), [{ node: "p1", status: "completed" }]);
  assertEquals(w.run.status, "completed");
});

// caminho 2 do Codex: o clique em m1 leva ao public_reply
const clickThenPublic = () =>
  graph(
    [
      trigger(),
      { id: "m1", type: "send_message", data: { text: "Oi", buttons: [{ id: "b1", title: "Quero" }] } },
      { id: "p1", type: "public_reply", data: { variants: VARIANTS } },
    ],
    [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "p1", sourceHandle: "b1" }],
  );

Deno.test("caminho 2 do Codex: com a retomada R no public_reply, o start S recuperado conclui sem efeito", async () => {
  const w = world({
    graph: clickThenPublic(),
    contact: CONTACT,
    runStatus: "waiting_input",
    currentNode: "m1",
    privateReplySentAt: "2026-09-25T11:00:00.000Z",
    responses: [replied("r1"), replied("r2")],
  });
  // S deixou o run esperando em m1 e o finish_job dele falhou: S segue vivo com o claim gravado no run
  const R = INFO;
  const S = { ...INFO, jobId: 2, claimToken: "claim-2" };
  w.claims.set(S.jobId, S.claimToken);
  Object.assign(w.owner, { job: S.jobId, token: S.claimToken });
  // R para no public_reply até S tentar pegar o run
  let atP1 = () => {};
  const rAtP1 = new Promise<void>((resolve) => (atP1 = resolve));
  let sTried = () => {};
  const sDone = new Promise<void>((resolve) => (sTried = resolve));
  const racing: EngineDeps = {
    ...w.deps,
    rpc: async (fn, args, s) => {
      if (fn === "create_public_reply" && args.p_job_id === R.jobId) {
        atP1();
        await sDone;
      }
      const res = await w.deps.rpc(fn, args, s);
      if (fn === "acquire_run" && args.p_job_id === S.jobId) sTried();
      return res;
    },
  };
  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b1"), is_echo: false, node_id: "m1" };

  // R retoma com S ainda vivo: run esperando não tem dono a proteger
  const resumed = runFlow(RUN, signal, racing, R, click);
  await rAtP1;
  // 10 min depois S é recuperado (claim novo) e roda com R no public_reply
  w.claims.set(S.jobId, "claim-2b");
  assertEquals(await runFlow(RUN, signal, racing, { ...S, claimToken: "claim-2b" }), { ok: true });
  assertEquals(await resumed, { ok: true });

  assertEquals(w.calls.filter((c) => c.args.p_job_id === S.jobId).map((c) => c.fn), ["acquire_run"]);
  assertEquals(w.requests.filter(toReplies).length, 1);
  assertEquals(w.replies.map((r) => r.status), ["sent"]);
  assertEquals(w.owner, { job: R.jobId, token: R.claimToken });
  assertEquals(w.run.status, "completed");
});

Deno.test("caminho 2 na ordem S→R: S recuperado com o run esperando conclui sem pegar o run; R retoma e responde uma vez", async () => {
  const w = world({
    graph: clickThenPublic(),
    contact: CONTACT,
    runStatus: "waiting_input",
    currentNode: "m1",
    privateReplySentAt: "2026-09-25T11:00:00.000Z",
    responses: [replied("r1"), replied("r2")],
  });
  // S deixou o run esperando em m1, o finish_job dele falhou e 10 min depois S é recuperado (claim novo) antes de R
  const R = INFO;
  const S = { ...INFO, jobId: 2, claimToken: "claim-2" };
  w.claims.set(S.jobId, "claim-2b");
  Object.assign(w.owner, { job: S.jobId, token: S.claimToken });
  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b1"), is_echo: false, node_id: "m1" };

  // sem input de retomada e com o run esperando, S só conclui, sem pegar o run
  assertEquals(await runFlow(RUN, signal, w.deps, { ...S, claimToken: "claim-2b" }), { ok: true });
  assertEquals(w.calls.map((c) => c.fn), ["get_run_context"]);
  assertEquals([w.run.status, w.run.current_node_id, w.replies.length], ["waiting_input", "m1", 0]);

  // R retoma e responde no comentário
  assertEquals(await runFlow(RUN, signal, w.deps, R, click), { ok: true });
  // R recuperado (retomada reprocessada, claim novo): o run já saiu da espera e nada mais se aplica
  w.claims.set(R.jobId, "claim-1b");
  assertEquals(await runFlow(RUN, signal, w.deps, { ...R, claimToken: "claim-1b" }, click), { ok: true });

  assertEquals(fns(w.calls, "acquire_run").map((c) => c.args.p_job_id), [R.jobId]);
  assertEquals(w.requests.filter(toReplies).length, 1);
  assertEquals(w.replies.map((r) => r.status), ["sent"]);
  assertEquals(w.owner, { job: R.jobId, token: R.claimToken });
  assertEquals(w.run.status, "completed");
});

Deno.test("última tentativa com outro job dono do run: não fecha o run", async () => {
  const w = world({ graph: oneSend(), currentNode: "m1" });
  w.claims.set(2, "claim-2");
  Object.assign(w.owner, { job: 2, token: "claim-2" });
  let reads = 0;
  const flaky: EngineDeps = {
    ...w.deps,
    rpc: (fn, args, s) =>
      fn === "get_run_context" && reads++ === 0 ? Promise.resolve({ data: null, error: { message: "timeout" } }) : w.deps.rpc(fn, args, s),
  };

  assertEquals(await runFlow(RUN, signal, flaky, { ...INFO, lastAttempt: true }), { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(fns(w.calls, "acquire_run").length, 1);
  assertEquals(fns(w.calls, "advance_run").length, 0);
  assertEquals([w.run.status, w.run.current_node_id], ["running", "m1"]);
});

// B3.4: conversa pausada. O passo seguinte do run encerra sem enviar: completed, passo skipped e o motivo
const endedByPause = (w: ReturnType<typeof world>, node: string, name = "") => {
  assertEquals(w.steps.at(-1), { node, status: "skipped" }, name);
  assertEquals([w.run.status, w.run.current_node_id, w.run.last_error], ["completed", node, PAUSED_REASON], name);
  assertEquals(w.requests.length + fns(w.calls, "create_outbound_message").length, 0, name);
  assertEquals(fns(w.calls, "end_paused_run").map((c) => c.args), [
    { p_run_id: RUN, p_expected_node_id: node, p_job_id: INFO.jobId, p_claim_token: INFO.claimToken },
  ], name);
};

Deno.test("conversa pausada: o início do run encerra no gatilho sem criar mensagem nem enviar", async () => {
  const w = world({ graph: oneSend(), paused: true, responses: [sent("mid-1")] });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.calls.map((c) => c.fn), ["get_run_context", "acquire_run", "end_paused_run"]);
  assertEquals(w.steps, [{ node: "t1", status: "skipped" }]);
  endedByPause(w, "t1");
  assertEquals(w.logs.some((l) => l.entry.msg === "mw-job-worker: end_paused_run" && l.entry.applied === true), true);
});

Deno.test("pausa no meio do mesmo job: o nó seguinte encerra sem enviar", async () => {
  const w = world({
    graph: graph(
      [
        trigger(),
        { id: "a1", type: "action", data: { kind: "notify", message: "oi" } },
        { id: "m1", type: "send_message", data: { text: "não sai" } },
      ],
      [{ id: "e1", source: "t1", target: "a1" }, { id: "e2", source: "a1", target: "m1" }],
    ),
    responses: [sent("mid-1")],
  });
  // o atendente pausa enquanto o job roda a ação
  const deps: EngineDeps = {
    ...w.deps,
    rpc: async (fn, args, s) => {
      const res = await w.deps.rpc(fn, args, s);
      if (fn === "apply_flow_action") w.conversation.automation_paused = true;
      return res;
    },
  };

  assertEquals(await runFlow(RUN, signal, deps, INFO), { ok: true });
  assertEquals(w.steps, [
    { node: "t1", status: "completed" },
    { node: "a1", status: "completed" },
    { node: "m1", status: "skipped" },
  ]);
  assertEquals(w.notifications.length, 1);
  endedByPause(w, "m1");
});

Deno.test("20 nós e pausa antes do próximo claim: o claim seguinte encerra no nó atual", async () => {
  const actions = Array.from({ length: 21 }, (_, i) => ({ id: `a${i + 1}`, type: "action", data: { kind: "notify", message: `n${i + 1}` } }));
  const w = world({
    graph: graph([trigger(), ...actions], actions.map((a, i) => ({ id: `e${i + 1}`, source: i === 0 ? "t1" : `a${i}`, target: a.id }))),
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: false, retry: true, error: "continua depois de 20 nós", rescheduleAt: NOW });
  w.conversation.automation_paused = true;
  w.claims.set(INFO.jobId, "claim-1b");

  assertEquals(await runFlow(RUN, signal, w.deps, { ...INFO, claimToken: "claim-1b" }), { ok: true });
  assertEquals(w.steps.at(-1), { node: "a20", status: "skipped" });
  assertEquals([w.run.status, w.run.last_error, w.notifications.length], ["completed", PAUSED_REASON, 19]);
  assertEquals(fns(w.calls, "end_paused_run").map((c) => c.args.p_claim_token), ["claim-1b"]);
});

Deno.test("368 e pausa antes da volta: a volta encerra o run e o pending do nó vira failed sem outro HTTP", async () => {
  const w = world({ graph: oneSend(), currentNode: "m1", responses: [metaError({ code: 368, message: "Temporarily blocked" })] });
  const first = await runFlow(RUN, signal, w.deps, INFO);
  assertEquals(!first.ok && first.rescheduleAt?.toISOString(), "2026-09-25T13:00:00.000Z");
  assertEquals([w.messages[0].status, w.requests.length], ["pending", 1]);

  w.conversation.automation_paused = true;
  w.claims.set(INFO.jobId, "claim-1b");
  assertEquals(await runFlow(RUN, signal, w.deps, { ...INFO, claimToken: "claim-1b" }), { ok: true });
  assertEquals([w.messages[0].status, w.requests.length, fns(w.calls, "create_outbound_message").length], ["failed", 1, 1]);
  assertEquals([w.run.status, w.run.last_error, w.steps.at(-1)], ["completed", PAUSED_REASON, { node: "m1", status: "skipped" }]);

  // resposta pública pending pelo 368: o mesmo
  const p = world({ graph: publicFlow(), currentNode: "p1", responses: [metaError({ code: 368, message: "Temporarily blocked" })] });
  assertEquals((await runFlow(RUN, signal, p.deps, INFO)).ok, false);
  assertEquals(p.replies.map((r) => r.status), ["pending"]);
  p.conversation.automation_paused = true;
  p.claims.set(INFO.jobId, "claim-1b");
  assertEquals(await runFlow(RUN, signal, p.deps, { ...INFO, claimToken: "claim-1b" }), { ok: true });
  assertEquals([p.replies.map((r) => r.status), p.requests.length, p.run.status], [["failed"], 1, "completed"]);
});

Deno.test("retomadas na conversa pausada: clique, quick reply, texto, escolha sem aresta, eco, timeout e delay encerram sem enviar", async () => {
  const delayFlow = graph(
    [
      trigger("ig_dm_keyword"),
      { id: "d1", type: "delay", data: { minutes: 5 } },
      { id: "m2", type: "send_message", data: { text: "depois" } },
    ],
    [{ id: "e1", source: "t1", target: "d1" }, { id: "e2", source: "d1", target: "m2" }],
  );
  const click = await mark(RUN, "m1", "b1");
  const quick = await mark(RUN, "m1", "b2");
  const cases: [string, unknown, string, string, ResumeInput][] = [
    ["clique", buttonsFlow(), "m1", "waiting_input", { type: "postback", payload: click, is_echo: false, node_id: "m1" }],
    ["quick reply", buttonsFlow(), "m1", "waiting_input", { type: "quick_reply", payload: quick, is_echo: false, node_id: "m1" }],
    ["texto no nó de botões", buttonsFlow(), "m1", "waiting_input", { type: "text", payload: null, is_echo: false, node_id: "m1" }],
    ["escolha sem aresta", buttonsFlow(), "m1", "waiting_input", { type: "postback", payload: "x9", is_echo: false, node_id: "m1" }],
    ["timeout no nó de botões", buttonsFlow(), "m1", "waiting_input", { type: "timeout", node_id: "m1" }],
    ["resposta no wait_reply", waitFlow(), "w1", "waiting_input", { type: "text", payload: null, is_echo: false, node_id: "w1" }],
    ["eco", waitFlow(), "w1", "waiting_input", { type: "text", payload: null, is_echo: true, node_id: "w1" }],
    ["timeout no wait_reply", waitFlow(), "w1", "waiting_input", { type: "timeout", node_id: "w1" }],
    ["delay", delayFlow, "d1", "waiting_delay", { type: "delay_done", node_id: "d1" }],
  ];
  for (const [name, g, node, status, input] of cases) {
    const w = waiting(g, node, { runStatus: status, paused: true });

    assertEquals(await runFlow(RUN, signal, w.deps, INFO, input), { ok: true }, name);
    assertEquals(w.steps, [{ node, status: "skipped" }], name);
    endedByPause(w, node, name);
  }
});

Deno.test("conversa pausada: input de uma espera que o run já deixou não encerra o run", async () => {
  const cases: [unknown, string, string, ResumeInput][] = [
    [waitFlow(), "w1", "waiting_input", { type: "postback", payload: "b1", is_echo: false, node_id: "m1" }],
    [waitFlow(), "w1", "waiting_input", { type: "delay_done", node_id: "w1" }],
    [buttonsFlow(), "m1", "ended_window_closed", { type: "postback", payload: "b1", is_echo: false, node_id: "m1" }],
  ];
  for (const [g, node, status, input] of cases) {
    const w = waiting(g, node, { runStatus: status, paused: true });
    const name = `${status} ${input.type}`;

    assertEquals(await runFlow(RUN, signal, w.deps, INFO, input), { ok: true }, name);
    assertEquals(fns(w.calls, "end_paused_run").length + fns(w.calls, "advance_run").length, 0, name);
    assertEquals([w.run.status, w.run.current_node_id, w.requests.length], [status, node, 0], name);
  }
});

Deno.test("conversa pausada com outro job vivo dono do run em running: conclui sem encerrar", async () => {
  const w = world({ graph: oneSend(), currentNode: "m1", paused: true });
  w.claims.set(2, "claim-2");
  Object.assign(w.owner, { job: 2, token: "claim-2" });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.calls.map((c) => c.fn), ["get_run_context", "acquire_run"]);
  assertEquals([w.run.status, w.run.current_node_id, w.steps.length], ["running", "m1", 0]);
});

Deno.test("conversa pausada: duas retomadas concorrentes no mesmo nó, uma encerra e a outra conclui sem efeito", async () => {
  const w = waiting(buttonsFlow(), "m1", { paused: true });
  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b1"), is_echo: false, node_id: "m1" };

  const results = await Promise.all([runFlow(RUN, signal, w.deps, INFO, click), runFlow(RUN, signal, w.deps, INFO, click)]);

  assertEquals(results, [{ ok: true }, { ok: true }]);
  assertEquals(w.steps, [{ node: "m1", status: "skipped" }]);
  assertEquals(fns(w.calls, "end_paused_run").length, 2);
  assertEquals([w.run.status, w.requests.length], ["completed", 0]);
});

// B3.4b: pausa relida sob o lock da conversa e fechamento da última tentativa pela pausa
const UNDONE = "pausa desfeita antes do encerramento";
// retomada entre o get_run_context e o end_paused_run: o atendente retoma logo depois do acquire_run
const resumeAfterAcquire = (w: ReturnType<typeof world>): EngineDeps => ({
  ...w.deps,
  rpc: async (fn, args, s) => {
    const res = await w.deps.rpc(fn, args, s);
    if (fn === "acquire_run") w.conversation.automation_paused = false;
    return res;
  },
});

Deno.test("pausa desfeita antes do lock (ended false): sem avanço nem erro, o job volta agora e o próximo claim segue", async () => {
  const w = world({ graph: oneSend(), paused: true, responses: [sent("mid-1")] });

  assertEquals(await runFlow(RUN, signal, resumeAfterAcquire(w), INFO), {
    ok: false,
    retry: true,
    error: UNDONE,
    rescheduleAt: NOW,
  });
  assertEquals(fns(w.calls, "advance_run").length + w.steps.length + w.requests.length + w.messages.length, 0);
  assertEquals([w.run.status, w.run.current_node_id, w.run.last_error], ["running", "t1", null]);
  const undone = w.logs.find((l) => l.entry.msg === `mw-job-worker: run_flow ${UNDONE}`);
  assertEquals([undone?.entry.requestId, undone?.entry.workspace_id, undone?.entry.run_id], ["req-1", "w1", RUN]);

  // próximo claim do mesmo job, com a conversa ativa: segue do nó atual e envia
  w.claims.set(INFO.jobId, "claim-1b");
  assertEquals(await runFlow(RUN, signal, w.deps, { ...INFO, claimToken: "claim-1b" }), { ok: true });
  assertEquals([w.run.status, w.requests.length, w.messages[0].status], ["completed", 1, "sent"]);
});

Deno.test("pausa desfeita antes do lock num run esperando: o clique fica no job e o próximo claim o aplica", async () => {
  const w = waiting(buttonsFlow(), "m1", { paused: true });
  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b1"), is_echo: false, node_id: "m1" };

  const first = await runFlow(RUN, signal, resumeAfterAcquire(w), INFO, click);
  assertEquals(!first.ok && [first.error, first.rescheduleAt], [UNDONE, NOW]);
  assertEquals([w.run.status, w.run.current_node_id, w.steps.length, fns(w.calls, "advance_run").length], [
    "waiting_input",
    "m1",
    0,
    0,
  ]);

  w.claims.set(INFO.jobId, "claim-1b");
  assertEquals(await runFlow(RUN, signal, w.deps, { ...INFO, claimToken: "claim-1b" }, click), { ok: true });
  assertEquals(texts(w), ["sim"]);
  assertEquals(w.run.status, "completed");
});

Deno.test("última tentativa com a 1ª leitura do contexto falhando e a 2ª pausada: end_paused_run, não advance failed", async () => {
  const w = world({ graph: oneSend(), paused: true });
  let reads = 0;
  const flaky: EngineDeps = {
    ...w.deps,
    rpc: (fn, args, s) =>
      fn === "get_run_context" && reads++ === 0 ? Promise.resolve({ data: null, error: { message: "timeout" } }) : w.deps.rpc(fn, args, s),
  };

  assertEquals(await runFlow(RUN, signal, flaky, { ...INFO, lastAttempt: true }), { ok: false, retry: true, error: "falha: desconhecido" });
  // a 1ª leitura, que falhou, não chega ao banco falso
  assertEquals(w.calls.map((c) => c.fn), ["get_run_context", "acquire_run", "end_paused_run"]);
  assertEquals(w.steps, [{ node: "t1", status: "skipped" }]);
  assertEquals([w.run.status, w.run.last_error], ["completed", PAUSED_REASON]);
});

Deno.test("última tentativa com o contexto pausado já lido e o end_paused_run falhando: fecha pela pausa", async () => {
  const w = world({ graph: oneSend(), paused: true });
  let ends = 0;
  const flaky: EngineDeps = {
    ...w.deps,
    rpc: (fn, args, s) =>
      fn === "end_paused_run" && ends++ === 0 ? Promise.resolve({ data: null, error: { message: "timeout" } }) : w.deps.rpc(fn, args, s),
  };

  assertEquals(await runFlow(RUN, signal, flaky, { ...INFO, lastAttempt: true }), { ok: false, retry: true, error: "falha: desconhecido" });
  // a 1ª chamada, que falhou, não chega ao banco falso: 2 chamadas, 1 registrada
  assertEquals([ends, fns(w.calls, "end_paused_run").length, fns(w.calls, "advance_run").length], [2, 1, 0]);
  assertEquals([w.run.status, w.run.last_error, w.steps], ["completed", PAUSED_REASON, [{ node: "t1", status: "skipped" }]]);
});

Deno.test("última tentativa com a pausa desfeita sob o lock: fecha como falha interna, como antes", async () => {
  const w = world({ graph: oneSend(), paused: true });
  let reads = 0;
  const flaky: EngineDeps = {
    ...w.deps,
    rpc: async (fn, args, s) => {
      if (fn === "get_run_context" && reads++ === 0) return { data: null, error: { message: "timeout" } };
      const res = await w.deps.rpc(fn, args, s);
      if (fn === "acquire_run") w.conversation.automation_paused = false;
      return res;
    },
  };

  assertEquals(await runFlow(RUN, signal, flaky, { ...INFO, lastAttempt: true }), { ok: false, retry: true, error: "falha: desconhecido" });
  assertEquals(fns(w.calls, "end_paused_run").length, 1);
  assertEquals([w.run.status, w.run.last_error], ["failed", "Falha interna ao processar o fluxo."]);
});

// ---------- B3.20d: nó com anexo ----------

const ISCA = "assinatura-isca";
function signedUrl(path: string): string {
  return `https://proj.supabase.co/storage/v1/object/sign/mw-flow-assets/${path}?token=${ISCA}-${path.length}`;
}
const AS1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const AS2 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2";
const AS3 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3";
const ASSET_UNAVAILABLE = "O anexo da mensagem não existe neste workspace, não terminou de enviar ou é de outro tipo.";
const asset = (id: string, kind: string, o: { workspace_id?: string; uploaded?: boolean } = {}) => ({
  id,
  workspace_id: o.workspace_id ?? "w1",
  kind,
  path: `w1/${id}.bin`,
  uploaded: o.uploaded ?? true,
});
// DM com a janela aberta: o canal é mensagem (recipient.id), não private reply
function mediaWorld(attachments: { type: string; asset_id: string }[], o: Partial<Parameters<typeof world>[0]> = {}) {
  return world({
    graph: graph(
      [trigger("ig_dm_keyword"), { id: "m1", type: "send_message", data: { attachments } }],
      [{ id: "e1", source: "t1", target: "m1" }],
    ),
    triggerKind: "ig_dm_keyword",
    lastInboundAt: "2026-09-25T11:00:00.000Z",
    responses: [sent("mid-1")],
    ...o,
  });
}
// nada da URL assinada em log, rpc (mensagem gravada, outcome, last_error) nem no estado do run
function assertNoSignedUrl(w: ReturnType<typeof world>) {
  const text = JSON.stringify([w.logs, w.calls, w.run, w.messages]);
  for (const bad of [ISCA, "supabase.co", "/object/sign/"]) assertEquals(text.includes(bad), false, bad);
}

Deno.test("B3.20d: um anexo de cada tipo vai no formato da Meta com a URL assinada de 1 h; a mensagem grava só o asset_id", async () => {
  for (const type of ["image", "video", "audio", "file"]) {
    const w = mediaWorld([{ type, asset_id: AS1 }], { assets: [asset(AS1, type)] });
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true }, type);
    assertEquals(w.requests.map((r) => r.body), [{
      recipient: { id: "igsid123" },
      message: { attachment: { type, payload: { url: signedUrl(`w1/${AS1}.bin`) } }, metadata: "SENT_BY_AUTOMACOES" },
    }], type);
    const created = w.calls.find((c) => c.fn === "create_outbound_message")?.args;
    assertEquals([created?.p_body, created?.p_attachments], [null, [{ type, asset_id: AS1 }]], type);
    const found = w.calls.find((c) => c.fn === "flow_asset_paths")?.args;
    assertEquals(found, { p_workspace_id: "w1", p_asset_ids: [AS1] }, type);
    assertEquals(w.signed, [{ paths: [`w1/${AS1}.bin`], seconds: 3600 }], type);
    assertEquals([w.run.status, w.messages.map((m) => m.status)], ["completed", ["sent"]], type);
    // a URL assinada é gerada antes do claim (nada de Storage com a mensagem em sending)
    const order = w.calls.map((c) => c.fn);
    assertEquals(order.indexOf("flow_asset_paths") < order.indexOf("claim_outbound_send"), true, type);
    assertNoSignedUrl(w);
  }
});

Deno.test("B3.20d: várias imagens vão em message.attachments na ordem do nó", async () => {
  const list = [AS3, AS1, AS2].map((asset_id) => ({ type: "image", asset_id }));
  const w = mediaWorld(list, { assets: [asset(AS1, "image"), asset(AS2, "image"), asset(AS3, "image")] });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.requests[0].body.message, {
    attachments: [AS3, AS1, AS2].map((id) => ({ type: "image", payload: { url: signedUrl(`w1/${id}.bin`) } })),
    metadata: "SENT_BY_AUTOMACOES",
  });
  assertEquals(w.signed[0].paths, [AS3, AS1, AS2].map((id) => `w1/${id}.bin`));
  assertEquals(w.run.status, "completed");
  assertNoSignedUrl(w);
});

Deno.test("B3.20d: arquivo de outro workspace, não enviado, de outro tipo ou inexistente falha antes do envio, sem Meta nem Storage", async () => {
  const cases: [string, ReturnType<typeof asset>[]][] = [
    ["outro workspace", [asset(AS1, "image", { workspace_id: "w2" })]],
    ["não enviado", [asset(AS1, "image", { uploaded: false })]],
    ["outro tipo", [asset(AS1, "video")]],
    ["inexistente", []],
  ];
  for (const [label, assets] of cases) {
    const w = mediaWorld([{ type: "image", asset_id: AS1 }], { assets });
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true }, label);
    assertEquals([w.requests.length, w.signed.length], [0, 0], label);
    assertEquals([w.run.status, w.run.last_error, w.messages.map((m) => m.status)], [
      "failed",
      ASSET_UNAVAILABLE,
      ["failed"],
    ], label);
    const o = outcomes(w)[0] as Record<string, unknown>;
    assertEquals([o.kind, o.before_send, o.category, o.error_code], ["final", true, "asset_unavailable", "asset_unavailable"], label);
    assertEquals(w.calls.some((c) => c.fn === "claim_outbound_send"), false, label);
  }
  // um bom e um ruim na lista: falha do mesmo jeito, nada enviado
  const mixed = mediaWorld([{ type: "image", asset_id: AS1 }, { type: "image", asset_id: AS2 }], {
    assets: [asset(AS1, "image"), asset(AS2, "image", { workspace_id: "w2" })],
  });
  await runFlow(RUN, signal, mixed.deps, INFO);
  assertEquals([mixed.requests.length, mixed.run.last_error], [0, ASSET_UNAVAILABLE]);
});

Deno.test("B3.20d: mídia como resposta privada do comentário falha com motivo fixo, sem mensagem gravada nem Meta", async () => {
  const w = world({
    graph: graph(
      [trigger(), { id: "m1", type: "send_message", data: { attachments: [{ type: "image", asset_id: AS1 }] } }],
      [{ id: "e1", source: "t1", target: "m1" }],
    ),
    assets: [asset(AS1, "image")],
    responses: [sent("mid-1")],
  });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals([w.run.status, w.run.last_error, w.requests.length, w.messages.length, w.signed.length], [
    "failed",
    "Mídia não pode ser a resposta privada do comentário. Envie um texto antes da mídia.",
    0,
    0,
    0,
  ]);
});

Deno.test("B3.20d: mídia depois da resposta privada, com inbound novo, vai por mensagem", async () => {
  const w = world({
    graph: graph(
      [trigger(), { id: "m1", type: "send_message", data: { attachments: [{ type: "file", asset_id: AS1 }] } }],
      [{ id: "e1", source: "t1", target: "m1" }],
    ),
    privateReplySentAt: "2026-09-25T11:30:00.000Z",
    lastInboundAt: "2026-09-25T11:59:00.000Z",
    assets: [asset(AS1, "file")],
    responses: [sent("mid-1")],
  });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.requests[0].body.recipient, { id: "igsid123" });
  assertEquals((w.requests[0].body.message as { attachment: { type: string } }).attachment.type, "file");
  assertEquals(w.run.status, "completed");
});

Deno.test("B3.20d: erro do Storage na URL assinada: retry com texto fixo, sem a mensagem dele (isca) e sem Meta", async () => {
  const fails: [string, EngineDeps["signedUrls"] | null][] = [
    ["lança", () => Promise.reject(new Error(`falhou em ${signedUrl("w1/x.bin")} para pessoa@example.com`))],
    ["sem a URL do path", () => Promise.resolve([])],
    ["dependência ausente", null],
  ];
  for (const [label, signedUrls] of fails) {
    const w = mediaWorld([{ type: "image", asset_id: AS1 }], { assets: [asset(AS1, "image")], signedUrls });
    const result = await runFlow(RUN, signal, w.deps, INFO);
    assertEquals([result.ok, w.requests.length, w.messages.map((m) => m.status)], [false, 0, ["pending"]], label);
    assertEquals(w.calls.some((c) => c.fn === "claim_outbound_send"), false, label);
    const failed = w.logs.find((l) => l.entry.msg === "mw-job-worker: run_flow falhou");
    assertEquals(failed?.entry.codigo, "Error", label);
    assertEquals(JSON.stringify([w.logs, result]).includes("pessoa@example.com"), false, label);
    assertNoSignedUrl(w);
  }
});

Deno.test("B3.20d: Meta recusa a mídia ecoando a URL assinada: log, outcome e run sem a URL (isca)", async () => {
  const w = mediaWorld([{ type: "image", asset_id: AS1 }], {
    assets: [asset(AS1, "image")],
    responses: [() =>
      Response.json({
        error: { message: `(#100) Failed to fetch ${signedUrl(`w1/${AS1}.bin`)}`, type: "OAuthException", code: 100 },
      }, { status: 400 })],
  });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.requests.length, 1);
  assertEquals([w.run.status, w.run.last_error], ["failed", "O Instagram recusou o conteúdo da mensagem."]);
  const refused = w.logs.find((l) => l.entry.msg === "mw-job-worker: envio recusado");
  assertEquals(refused?.entry.erro, "meta:invalid_param:100:-:http_400");
  assertNoSignedUrl(w);
});

Deno.test("B3.20d: image_url publicado antes continua como hoje (nó ainda não suportado, sem Meta nem Storage)", async () => {
  const w = world({
    graph: graph(
      [trigger("ig_dm_keyword"), { id: "x1", type: "send_message", data: { text: "oi", image_url: "https://exemplo.com/a.png" } }],
      [{ id: "e1", source: "t1", target: "x1" }],
    ),
    triggerKind: "ig_dm_keyword",
    lastInboundAt: "2026-09-25T11:00:00.000Z",
    responses: [sent("mid-1")],
  });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals([w.run.status, w.run.last_error, w.requests.length, w.signed.length], ["failed", "nó ainda não suportado", 0, 0]);
});

Deno.test("B3.13b no motor: texto com link de 641 falha com motivo fixo sem Meta; 640 é enviado", async () => {
  const linkNode = (text: string) =>
    world({
      graph: graph(
        [trigger("ig_dm_keyword"), {
          id: "m1",
          type: "send_message",
          data: { text, buttons: [LINK] },
        }],
        [{ id: "e1", source: "t1", target: "m1" }],
      ),
      triggerKind: "ig_dm_keyword",
      lastInboundAt: "2026-09-25T11:00:00.000Z",
      responses: [sent("mid-1")],
    });
  const long = linkNode("é".repeat(641));
  assertEquals(await runFlow(RUN, signal, long.deps, INFO), { ok: true });
  assertEquals([long.run.status, long.run.last_error, long.requests.length], [
    "failed",
    "fluxo inválido ou nó atual não encontrado",
    0,
  ]);
  const limit = linkNode("é".repeat(640));
  assertEquals(await runFlow(RUN, signal, limit.deps, INFO), { ok: true });
  assertEquals([limit.run.status, limit.requests.length], ["completed", 1]);
});

// ---------- B3.28: tempo sem resposta no nó de mensagem ----------

// m1 com botão de resposta e tempo sem resposta; b1 → m2 (o toque), timeout → m3 (o lembrete)
const BAIT_TEXT = "Lembrete para Maria Souza 5581999990000";
const reminderFlow = (timeout: number | null = 30) =>
  graph(
    [
      trigger("ig_dm_keyword"),
      {
        id: "m1",
        type: "send_message",
        data: { text: "Quer o guia?", buttons: [{ id: "b1", title: "Quero o guia" }], ...(timeout ? { timeout_minutes: timeout } : {}) },
      },
      { id: "m2", type: "send_message", data: { text: "Aqui está o guia" } },
      ...(timeout ? [{ id: "m3", type: "send_message", data: { text: BAIT_TEXT } }] : []),
    ],
    [
      { id: "e1", source: "t1", target: "m1" },
      { id: "e2", source: "m1", target: "m2", sourceHandle: "b1" },
      ...(timeout ? [{ id: "e3", source: "m1", target: "m3", sourceHandle: "timeout" }] : []),
    ],
  );
const INFO2 = { ...INFO, jobId: 2, claimToken: "claim-2" };

Deno.test("B3.28: nó com timeout_minutes espera o prazo dele, não 24 h; sem o campo, 24 h", async () => {
  const w = world({
    graph: reminderFlow(30),
    triggerKind: "ig_dm_keyword",
    lastInboundAt: "2026-09-25T11:59:00.000Z",
    responses: [sent("mid-1")],
  });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals([w.run.status, w.run.current_node_id, w.run.waiting_until], ["waiting_input", "m1", "2026-09-25T12:30:00.000Z"]);
  const old = world({
    graph: reminderFlow(null),
    triggerKind: "ig_dm_keyword",
    lastInboundAt: "2026-09-25T11:59:00.000Z",
    responses: [sent("mid-1")],
  });
  await runFlow(RUN, signal, old.deps, INFO);
  assertEquals(old.run.waiting_until, "2026-09-26T12:00:00.000Z");
});

Deno.test("B3.28: prazo vencido com a saída timeout segue para o lembrete; sem o campo, termina como antes", async () => {
  const w = waiting(reminderFlow(30), "m1");
  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "timeout", node_id: "m1" }), { ok: true });
  assertEquals(w.steps, [{ node: "m1", status: "completed" }, { node: "m3", status: "completed" }]);
  assertEquals([texts(w), w.run.status], [[BAIT_TEXT], "completed"]);

  const old = waiting(reminderFlow(null), "m1");
  assertEquals(await runFlow(RUN, signal, old.deps, INFO, { type: "timeout", node_id: "m1" }), { ok: true });
  assertEquals([old.run.status, old.run.current_node_id, old.requests.length], ["ended_window_closed", "m1", 0]);
});

Deno.test("B3.28: botão de id \"timeout\" de fluxo antigo (sem timeout_minutes) não vira a saída do prazo", async () => {
  const g = graph(
    [
      trigger("ig_dm_keyword"),
      { id: "m1", type: "send_message", data: { text: "Escolha", buttons: [{ id: "timeout", title: "Depois" }] } },
      { id: "m2", type: "send_message", data: { text: "depois" } },
    ],
    [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "m2", sourceHandle: "timeout" }],
  );
  const w = waiting(g, "m1");
  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "timeout", node_id: "m1" }), { ok: true });
  assertEquals([w.run.status, w.requests.length], ["ended_window_closed", 0]);
});

Deno.test("B3.28: toque antes do prazo segue o botão e o prazo que vence depois não faz nada", async () => {
  const tap = await mark(RUN, "m1", "b1");
  const w = waiting(reminderFlow(30), "m1", { taps: [{ payload: tap, at: "2026-09-25T11:59:30.000Z" }] });
  const click: ResumeInput = { type: "postback", payload: tap, is_echo: false, node_id: "m1" };
  assertEquals(await runFlow(RUN, signal, w.deps, INFO, click), { ok: true });
  assertEquals([texts(w), w.run.status], [["Aqui está o guia"], "completed"]);
  const advancesBefore = fns(w.calls, "advance_message_wait").length;
  // o job do prazo, criado pela varredura antes do toque andar, chega depois
  assertEquals(await runFlow(RUN, signal, w.deps, INFO2, { type: "timeout", node_id: "m1" }), { ok: true });
  assertEquals([texts(w), fns(w.calls, "advance_message_wait").length], [["Aqui está o guia"], advancesBefore]);

  // e o contrário (B3.28c): o toque veio depois do prazo e o prazo andou primeiro; o toque atrasado não faz nada
  const t = waiting(reminderFlow(30), "m1", { taps: [{ payload: tap, at: "2026-09-25T12:00:30.000Z" }] });
  await runFlow(RUN, signal, t.deps, INFO, { type: "timeout", node_id: "m1" });
  await runFlow(RUN, signal, t.deps, INFO2, click);
  assertEquals(texts(t), [BAIT_TEXT]);
});

Deno.test("B3.28: toque e prazo ao mesmo tempo, em dois jobs: só um caminho anda (dono do run e nó esperado)", async () => {
  for (let i = 0; i < 2; i++) {
    const w = waiting(reminderFlow(30), "m1", { responses: [sent("mid-2"), sent("mid-3")] });
    w.claims.set(2, "claim-2");
    const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b1"), is_echo: false, node_id: "m1" };
    const timeout: ResumeInput = { type: "timeout", node_id: "m1" };
    // a ordem de largada alterna; quem vence é quem pegou o run por último antes do advance_run
    const jobs = i === 0
      ? [runFlow(RUN, signal, w.deps, INFO, click), runFlow(RUN, signal, w.deps, INFO2, timeout)]
      : [runFlow(RUN, signal, w.deps, INFO2, timeout), runFlow(RUN, signal, w.deps, INFO, click)];
    await Promise.all(jobs);
    assertEquals(w.steps.filter((s) => s.node === "m1").length, 1, `rodada ${i}`);
    assertEquals(w.requests.length, 1, `rodada ${i}`);
    assert(["Aqui está o guia", BAIT_TEXT].includes(String(texts(w)[0])), `rodada ${i}`);
    assertEquals(w.run.status, "completed", `rodada ${i}`);
  }
});

Deno.test("B3.28: isca no log: o texto do lembrete (nome e telefone) nunca vai para o log", async () => {
  const w = waiting(reminderFlow(30), "m1");
  await runFlow(RUN, signal, w.deps, INFO, { type: "timeout", node_id: "m1" });
  const logged = JSON.stringify(w.logs);
  for (const bad of ["Maria Souza", "5581999990000", BAIT_TEXT]) assertEquals(logged.includes(bad), false, bad);
});

// ---------- B3.28c: arbitragem do toque com o prazo e log só com código ----------

Deno.test("B3.28c: toque antes, no prazo e depois, nas duas ordens da fila: até o prazo o toque ganha; depois, o prazo", async () => {
  const tap = await mark(RUN, "m1", "b1");
  const click: ResumeInput = { type: "postback", payload: tap, is_echo: false, node_id: "m1" };
  const timeout: ResumeInput = { type: "timeout", node_id: "m1" };
  const cases = [
    { quando: "antes", at: "2026-09-25T11:59:30.000Z", texto: "Aqui está o guia" },
    { quando: "no prazo", at: NOW.toISOString(), texto: "Aqui está o guia" },
    { quando: "depois", at: "2026-09-25T12:00:30.000Z", texto: BAIT_TEXT },
  ];
  for (const c of cases) {
    for (const ordem of ["prazo primeiro", "toque primeiro"]) {
      const w = waiting(reminderFlow(30), "m1", { taps: [{ payload: tap, at: c.at }] });
      w.claims.set(2, "claim-2");
      // atraso na fila: o 2º job roda depois do 1º terminar, cada um com o próprio claim
      if (ordem === "prazo primeiro") {
        assertEquals(await runFlow(RUN, signal, w.deps, INFO2, timeout), { ok: true });
        assertEquals(await runFlow(RUN, signal, w.deps, INFO, click), { ok: true });
      } else {
        assertEquals(await runFlow(RUN, signal, w.deps, INFO, click), { ok: true });
        assertEquals(await runFlow(RUN, signal, w.deps, INFO2, timeout), { ok: true });
      }
      const label = `${c.quando}, ${ordem}`;
      assertEquals(texts(w), [c.texto], label);
      assertEquals(w.steps.filter((s) => s.node === "m1"), [{ node: "m1", status: "completed" }], label);
      assertEquals(fns(w.calls, "advance_run").filter((x) => x.args.p_expected_node_id === "m1").length, 0, label);
    }
  }
});

Deno.test("B3.28c: toque e prazo ao mesmo tempo, em dois jobs: o horário do toque decide, não a largada", async () => {
  const tap = await mark(RUN, "m1", "b1");
  for (const [at, texto] of [["2026-09-25T11:59:30.000Z", "Aqui está o guia"], ["2026-09-25T12:00:30.000Z", BAIT_TEXT]]) {
    for (let i = 0; i < 2; i++) {
      const w = waiting(reminderFlow(30), "m1", { taps: [{ payload: tap, at }], responses: [sent("mid-2"), sent("mid-3")] });
      w.claims.set(2, "claim-2");
      const click: ResumeInput = { type: "postback", payload: tap, is_echo: false, node_id: "m1" };
      const timeout: ResumeInput = { type: "timeout", node_id: "m1" };
      await Promise.all(i === 0
        ? [runFlow(RUN, signal, w.deps, INFO, click), runFlow(RUN, signal, w.deps, INFO2, timeout)]
        : [runFlow(RUN, signal, w.deps, INFO2, timeout), runFlow(RUN, signal, w.deps, INFO, click)]);
      assertEquals(texts(w), [texto], `${at}, rodada ${i}`);
      assertEquals(w.steps.filter((s) => s.node === "m1").length, 1, `${at}, rodada ${i}`);
    }
  }
});

Deno.test("B3.28c: banco antigo (sem advance_message_wait): avança pela advance_run, como antes, sem lançar", async () => {
  const w = waiting(reminderFlow(30), "m1", { noArbiter: true });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "timeout", node_id: "m1" }), { ok: true });
  assertEquals([texts(w), w.run.status], [[BAIT_TEXT], "completed"]);
  assertEquals(fns(w.calls, "advance_run")[0]?.args.p_expected_node_id, "m1");
  assert(w.logs.some((l) => l.entry.msg === "mw-job-worker: advance_message_wait ausente; avanço sem arbitragem"));
});

const CANARIES = ["Maria Souza", "5581999990000", "https://lookaside.exemplo/abc?token=1", "EAAGcanario123",
  "https%3A%2F%2Flookaside.exemplo%2Fdef", "/v26.0/me/messages"];
const canaryText = `(#100) ${CANARIES.join(" ")}`;

Deno.test("B3.28c: isca: erro da Meta no lembrete com nome, telefone, URL e token não vai para log, run nem retorno do job", async () => {
  for (const error of [{ code: 368, message: canaryText }, { code: 1, message: canaryText }, { code: 10, message: canaryText }]) {
    for (const lastAttempt of [false, true]) {
      const w = waiting(reminderFlow(30), "m1", { responses: [metaError(error, error.code === 1 ? 500 : 400)] });
      const r = await runFlow(RUN, signal, w.deps, { ...INFO, lastAttempt }, { type: "timeout", node_id: "m1" });
      const all = JSON.stringify([w.logs, r, w.run, outcomes(w)]);
      for (const bad of CANARIES) assertEquals(all.includes(bad), false, `${error.code} ${lastAttempt}: ${bad}`);
    }
  }
});

Deno.test("B3.28c: isca: erro do banco no lembrete com nome, telefone, URL e token não vai para log nem retorno do job", async () => {
  for (const broken of ["create_outbound_message", "advance_message_wait", "get_run_context"]) {
    for (const lastAttempt of [false, true]) {
      const w = waiting(reminderFlow(30), "m1");
      const deps: EngineDeps = {
        ...w.deps,
        rpc: (fn, args, s) =>
          fn === broken ? Promise.resolve({ data: null, error: { code: "XX000", message: canaryText } }) : w.deps.rpc(fn, args, s),
      };
      const r = await runFlow(RUN, signal, deps, { ...INFO, lastAttempt }, { type: "timeout", node_id: "m1" });
      assertEquals(r, { ok: false, retry: true, error: "falha: XX000" }, broken);
      const all = JSON.stringify([w.logs, r, w.run]);
      for (const bad of CANARIES) assertEquals(all.includes(bad), false, `${broken} ${lastAttempt}: ${bad}`);
    }
  }
});

Deno.test("B3.28d: toque gravado depois do prazo com o relógio do banco antes dele: o job do toque não move; vencido o prazo, o do prazo leva ao lembrete", async () => {
  const tap = await mark(RUN, "m1", "b1");
  const w = waiting(reminderFlow(30), "m1", {
    waitingUntil: new Date(NOW.getTime() + 1_000).toISOString(),
    taps: [{ payload: tap, at: new Date(NOW.getTime() + 2_000).toISOString() }],
  });
  w.claims.set(2, "claim-2");
  const click: ResumeInput = { type: "postback", payload: tap, is_echo: false, node_id: "m1" };
  assertEquals(await runFlow(RUN, signal, w.deps, INFO, click), { ok: true });
  assertEquals([w.run.status, w.run.current_node_id, texts(w), w.steps.length], ["waiting_input", "m1", [], 0]);
  // vence o prazo (o toque continua depois dele): o job do prazo segue para o lembrete
  w.run.waiting_until = new Date(NOW.getTime() - 1_000).toISOString();
  assertEquals(await runFlow(RUN, signal, w.deps, INFO2, { type: "timeout", node_id: "m1" }), { ok: true });
  assertEquals(texts(w), [BAIT_TEXT]);
  assertEquals(w.steps.filter((s) => s.node === "m1"), [{ node: "m1", status: "completed" }]);
});

// ---- B10c: janela e 7 dias conferidos de novo logo antes do envio; 368 antes do subcódigo ----
const dmSend = () =>
  graph([trigger("ig_dm_keyword"), { id: "m1", type: "send_message", data: { text: "oi" } }], [
    { id: "e1", source: "t1", target: "m1" },
  ]);
// a janela fecha às 12:00:01 (último inbound há 23 h 59 min 59 s às 12:00:00); o relógio pula para 12:00:05
const LAST_INBOUND_CLOSING = "2026-09-24T12:00:01.000Z";
const AFTER_CLOSE = "2026-09-25T12:00:05.000Z";

Deno.test("B10c: janela vencendo durante o token ou a assinatura da mídia → nenhum envio, run ended_window_closed", async () => {
  const cases = [
    world({ graph: dmSend(), triggerKind: "ig_dm_keyword", lastInboundAt: LAST_INBOUND_CLOSING, nowAfter: { call: "get_ig_token", at: AFTER_CLOSE }, responses: [sent("mid-1")] }),
    mediaWorld([{ type: "image", asset_id: AS1 }], { assets: [asset(AS1, "image")], lastInboundAt: LAST_INBOUND_CLOSING, nowAfter: { call: "signedUrls", at: AFTER_CLOSE } }),
  ];
  for (const [i, w] of cases.entries()) {
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true }, `caso ${i}`);
    const last = outcomes(w).at(-1) as Record<string, unknown>;
    assertEquals([last.kind, last.before_send ?? false, last.run_status], ["final", true, "ended_window_closed"], `caso ${i}`);
    assertEquals([w.requests.length, w.messages[0].status, w.run.status], [0, "failed", "ended_window_closed"], `caso ${i}`);
    // rodar de novo não envia
    await runFlow(RUN, signal, w.deps, INFO);
    assertEquals(w.requests.length, 0, `caso ${i}`);
  }
});

Deno.test("B10c: 7 dias da private reply vencendo durante o token → nenhum envio, run expired e nenhuma vaga reservada (B10c2)", async () => {
  const w = world({
    graph: oneSend(),
    commentedAt: "2026-09-18T12:00:01.000Z",
    nowAfter: { call: "get_ig_token", at: AFTER_CLOSE },
    responses: [sent("mid-1")],
  });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  const last = outcomes(w).at(-1) as Record<string, unknown>;
  assertEquals([last.kind, last.before_send, last.run_status, last.slot_window_start], ["final", true, "expired", null]);
  assertEquals([fns(w.calls, "reserve_private_reply_slot").length, fns(w.calls, "release_private_reply_slot").length], [0, 0]);
  assertEquals([w.requests.length, w.messages[0].status, w.run.status], [0, "failed", "expired"]);
  await runFlow(RUN, signal, w.deps, INFO);
  assertEquals(w.requests.length, 0);
});

Deno.test("B10c: 368 com 1545041, 2018001 ou 2018028 em DM, private reply e resposta pública → pausa a conta e reenvia depois", async () => {
  const pauseEnd = new Date(NOW.getTime() + 60 * 60_000);
  for (const sub of [1545041, 2018001, 2018028]) {
    const meta = metaError({ code: 368, error_subcode: sub, message: "bloqueado" });
    const expected = { ok: false, retry: true, error: `meta:policy_block:368:${sub}:http_400`, rescheduleAt: pauseEnd };
    for (const [canal, w] of [
      ["DM", world({ graph: dmSend(), triggerKind: "ig_dm_keyword", lastInboundAt: "2026-09-25T11:00:00.000Z", responses: [meta] })],
      ["private reply", world({ graph: oneSend(), responses: [meta] })],
    ] as const) {
      assertEquals(await runFlow(RUN, signal, w.deps, INFO), expected, `${canal} ${sub}`);
      const o = outcomes(w)[0] as Record<string, unknown>;
      assertEquals([o.kind, o.pause_until, o.unreachable], ["retry", pauseEnd.toISOString(), undefined], `${canal} ${sub}`);
      assertEquals([w.messages[0].status, w.run.status], ["pending", "running"], `${canal} ${sub}`);
    }
    const pub = world({ graph: publicFlow(), contact: CONTACT, responses: [meta] });
    assertEquals(await runFlow(RUN, signal, pub.deps, INFO), expected, `resposta pública ${sub}`);
    assertEquals([publicOutcomes(pub)[0].kind, publicOutcomes(pub)[0].pause_until], ["retry", pauseEnd.toISOString()]);
  }
});

// ---- B10c2: claim com prazo; fechamento que falha não deixa sending sem POST; resposta pública com 368 até 7 dias ----
const PUBLIC_EXPIRED = "Resposta pública não enviada: passaram 7 dias desde o comentário.";

Deno.test("B10c2: prazo vence durante o token e o 1º fechamento falha → a nova execução fecha sem POST e sem vaga presa", async () => {
  const cases = [
    {
      name: "DM",
      w: world({
        graph: dmSend(),
        triggerKind: "ig_dm_keyword",
        lastInboundAt: LAST_INBOUND_CLOSING,
        nowAfter: { call: "get_ig_token", at: AFTER_CLOSE },
        applyError: "deadlock detected",
        applyErrorTimes: 1,
        responses: [sent("mid-1")],
      }),
      run: "ended_window_closed",
    },
    {
      name: "private reply",
      w: world({
        graph: oneSend(),
        commentedAt: "2026-09-18T12:00:01.000Z",
        nowAfter: { call: "get_ig_token", at: AFTER_CLOSE },
        applyError: "deadlock detected",
        applyErrorTimes: 1,
        responses: [sent("mid-1")],
      }),
      run: "expired",
    },
  ];
  for (const { name, w, run } of cases) {
    // 1ª: o claim recusa pelo prazo (nada muda) e o fechamento falha; a mensagem segue pending
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: false, retry: true, error: "falha: desconhecido" }, name);
    assertEquals([w.messages[0].status, w.run.status, w.requests.length], ["pending", "running", 0], name);
    // 2ª e 3ª: a conferência inicial fecha, sem POST e sem claim
    await runFlow(RUN, signal, w.deps, INFO);
    await runFlow(RUN, signal, w.deps, INFO);
    assertEquals([w.messages[0].status, w.run.status, w.requests.length], ["failed", run, 0], name);
    // nenhuma vaga reservada, então nenhuma presa nem devolvida 2 vezes
    assertEquals([fns(w.calls, "reserve_private_reply_slot").length, fns(w.calls, "release_private_reply_slot").length], [0, 0], name);
    assertEquals(fns(w.calls, "claim_outbound_send").length, 0, name);
  }
});

Deno.test("B10c2/B10c3: resposta pública com 368 e a pausa terminando depois dos 7 dias → fecha expired antes do token, 1 POST só", async () => {
  // o comentário completa 7 dias às 12:30; o 1º 368 vem às 12:00 e a pausa vai até 13:00
  const meta = metaError({ code: 368, message: "bloqueado" });
  const w = world({ graph: publicFlow(), contact: CONTACT, commentedAt: "2026-09-18T12:30:00.000Z", responses: [meta, meta] });
  const pauseEnd = new Date(NOW.getTime() + 60 * 60_000);
  const r1 = await runFlow(RUN, signal, w.deps, INFO);
  assertEquals(!r1.ok && r1.rescheduleAt?.toISOString(), pauseEnd.toISOString());
  // depois da pausa, já passados os 7 dias: fecha como expired antes do token e do claim, sem outro POST (B10c3)
  const later: EngineDeps = { ...w.deps, now: () => new Date(pauseEnd.getTime() + 60_000) };
  const tokensBefore = fns(w.calls, "get_ig_token").length;
  await runFlow(RUN, signal, later, INFO);
  const last = publicOutcomes(w).at(-1)!;
  assertEquals([last.kind, last.before_send, last.error_code, last.last_error], ["final", true, "expired", PUBLIC_EXPIRED]);
  assertEquals([w.replies[0].status, w.requests.filter(toReplies).length], ["failed", 1]);
  assertEquals([fns(w.calls, "get_ig_token").length, fns(w.calls, "claim_public_reply").length], [tokensBefore, 1]);
  await runFlow(RUN, signal, later, INFO);
  assertEquals(w.requests.filter(toReplies).length, 1);
});

Deno.test("B10c2: resposta pública com a conta pausada e 7 dias vencidos → fecha expired sem POST", async () => {
  const w = world({
    graph: publicFlow(),
    contact: CONTACT,
    commentedAt: "2026-09-18T11:00:00.000Z",
    pausedUntil: "2026-09-25T12:30:00.000Z",
    responses: [replied("r1")],
  });
  await runFlow(RUN, signal, w.deps, INFO);
  const first = publicOutcomes(w)[0];
  assertEquals([first.kind, first.before_send, first.error_code], ["final", true, "expired"]);
  assertEquals(w.requests.filter(toReplies).length, 0);
});

// ---- B10e: o workspace do job ----
Deno.test("B10e: get_ig_token leva o workspace do job", async () => {
  const w = world({ graph: oneSend(), responses: [sent("mid-1")] });
  assertEquals(await runFlow(RUN, signal, w.deps, { ...INFO, workspaceId: "w1" }), { ok: true });
  assertEquals(w.calls.filter((c) => c.fn === "get_ig_token").map((c) => c.args.p_workspace_id), ["w1"]);
  assertEquals(w.requests.length, 1);
});

Deno.test("B10e: run de outro workspace: sem get_ig_token, sem HTTP, job dead e log com codigo workspace", async () => {
  const w = world({ graph: oneSend(), responses: [sent("mid-1")] });
  const result = await runFlow(RUN, signal, w.deps, { ...INFO, workspaceId: "w2" });
  assertEquals(result, { ok: false, retry: false, error: "falha: workspace" });
  assertEquals(w.calls.map((c) => c.fn), ["get_run_context"]);
  assertEquals([w.requests.length, w.messages.length, w.steps.length], [0, 0, 0]);
  assertEquals(w.logs.filter((l) => l.entry.codigo === "workspace").length, 1);
});

Deno.test("B10e: mensagem do nó já sent com o run parado no nó: o motor só avança e não reenvia", async () => {
  const w = world({
    graph: oneSend(),
    currentNode: "m1",
    messages: [{ node: "m1", status: "sent", body: "oi" }],
    responses: [sent("mid-2")],
  });
  assertEquals(await runFlow(RUN, signal, w.deps, { ...INFO, workspaceId: "w1" }), { ok: true });
  assertEquals(w.requests.length, 0);
  assertEquals(w.calls.some((c) => ["get_ig_token", "claim_outbound_send_until"].includes(c.fn)), false);
  assertEquals([w.messages.length, w.messages[0].status], [1, "sent"]);
  assertEquals([w.run.status, w.run.current_node_id], ["completed", null]);
});

// ---- B10e2: o job de retomada que morreu, reprocessado pelo "tentar de novo" ----
Deno.test("B10e2: job de retomada reprocessado (delay_done, timeout e resposta) avança o run 1 vez e não reenvia", async () => {
  // atraso: o mesmo job rodado 2 vezes (o reprocessado e um 2º clique) manda "depois" 1 vez só
  const delay = waiting(
    graph(
      [
        trigger("ig_dm_keyword"),
        { id: "d1", type: "delay", data: { minutes: 5 } },
        { id: "m2", type: "send_message", data: { text: "depois" } },
      ],
      [{ id: "e1", source: "t1", target: "d1" }, { id: "e2", source: "d1", target: "m2" }],
    ),
    "d1",
    { runStatus: "waiting_delay" },
  );
  for (let i = 0; i < 2; i++) {
    assertEquals(await runFlow(RUN, signal, delay.deps, INFO, { type: "delay_done", node_id: "d1" }), { ok: true });
  }
  assertEquals([texts(delay), delay.run.status], [["depois"], "completed"]);

  // prazo da espera: segue o timeout 1 vez
  const timeout = waiting(waitFlow(), "w1");
  for (let i = 0; i < 2; i++) {
    assertEquals(await runFlow(RUN, signal, timeout.deps, INFO, { type: "timeout", node_id: "w1" }), { ok: true });
  }
  assertEquals([texts(timeout), timeout.run.status], [["Ainda por aí?"], "completed"]);

  // resposta do contato no nó de botões, cuja mensagem já saiu: segue a escolha 1 vez e não reenvia o nó
  const reply = waiting(buttonsFlow(), "m1", { messages: [{ node: "m1", status: "sent", body: "Escolha" }] });
  const click: ResumeInput = { type: "postback", payload: await mark(RUN, "m1", "b2"), is_echo: false, node_id: "m1" };
  for (let i = 0; i < 2; i++) assertEquals(await runFlow(RUN, signal, reply.deps, INFO, click), { ok: true });
  assertEquals(texts(reply), ["não"]);
  assertEquals(reply.messages.filter((m) => m.node === "m1").map((m) => m.status), ["sent"]);
  assertEquals(reply.steps, [{ node: "m1", status: "completed" }, { node: "m3", status: "completed" }]);
});

// fix-ig (05/11): depois da resposta privada a um comentário, sem nada da pessoa depois dela, a Meta só libera a próxima
// mensagem com a interação: o texto próprio nos 3 pontos de janela fechada (canal fechado, prazo do botão e prazo do
// claim); com entrada da pessoa depois da resposta (mas vencida) e na DM comum, o texto da janela de 24 h
const REPLY_NEEDED =
  "O Instagram só libera a próxima mensagem depois que a pessoa tocar num botão ou responder. Coloque um botão na mensagem anterior.";
const WINDOW = "A janela de 24 horas fechou. O contato precisa mandar mensagem antes.";
const twoMessages = (kind = "ig_comment") =>
  graph(
    [trigger(kind), { id: "m1", type: "send_message", data: { text: "oi" } }, { id: "m2", type: "send_message", data: { text: "o material" } }],
    [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "m2" }],
  );

Deno.test("fix-ig + B24: comentário, resposta privada e nada da pessoa: a 2ª mensagem espera (não termina), sem envio", async () => {
  for (const lastInboundAt of [null, "2026-09-25T11:00:00.000Z", NOW.toISOString()]) {
    const w = world({ graph: twoMessages(), lastInboundAt, responses: [sent("mid-1")] });
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
    assertEquals(w.requests.length, 1, "só a resposta privada sai");
    assertEquals([w.run.status, w.run.current_node_id, w.run.last_error], ["waiting_input", "m2", AWAITING]);
    assert(w.run.last_error !== REPLY_NEEDED);
  }
});

Deno.test("fix-ig: a pessoa respondeu depois da resposta privada, mas há mais de 24 h; e a DM comum: o texto da janela", async () => {
  const late = world({
    graph: twoMessages(),
    privateReplySentAt: "2026-09-23T10:00:00.000Z",
    lastInboundAt: "2026-09-23T11:00:00.000Z",
    currentNode: "m2",
  });
  await runFlow(RUN, signal, late.deps, INFO);
  assertEquals([late.run.status, late.run.last_error, late.requests.length], ["ended_window_closed", WINDOW, 0]);
  const dm = world({ graph: twoMessages("ig_dm_keyword"), triggerKind: "ig_dm_keyword", currentNode: "m2" });
  await runFlow(RUN, signal, dm.deps, INFO);
  assertEquals([dm.run.status, dm.run.last_error], ["ended_window_closed", WINDOW]);
});

Deno.test("fix-ig: prazo do botão depois da resposta privada sem toque nem resposta: o texto do botão; com resposta, o da janela", async () => {
  const commentButtons = () => {
    const g = buttonsFlow() as { nodes: { id: string; data: { kind?: string } }[] };
    g.nodes[0] = trigger("ig_comment") as never;
    return g;
  };
  const silent = waiting(commentButtons(), "m1", { triggerKind: "ig_comment", lastInboundAt: null,
    privateReplySentAt: "2026-09-25T10:00:00.000Z" });
  assertEquals(await runFlow(RUN, signal, silent.deps, INFO, { type: "timeout", node_id: "m1" }), { ok: true });
  assertEquals([silent.run.status, silent.run.last_error], ["ended_window_closed", REPLY_NEEDED]);
  const answered = waiting(commentButtons(), "m1", { triggerKind: "ig_comment", lastInboundAt: "2026-09-25T11:00:00.000Z",
    privateReplySentAt: "2026-09-25T10:00:00.000Z" });
  await runFlow(RUN, signal, answered.deps, INFO, { type: "timeout", node_id: "m1" });
  assertEquals([answered.run.status, answered.run.last_error], ["ended_window_closed", WINDOW]);
});

// B24 (05/11): espera automática depois da resposta privada. A mensagem que a Meta ainda não deixa mandar (resposta
// privada já enviada e nada da pessoa depois) fica pendente e o run espera no nó (waiting_input, prazo de 7 dias da
// resposta privada); a resposta da pessoa (DM ou botão) volta o run ao nó e as mensagens saem em série, uma vez cada;
// 7 dias sem resposta: termina sem enviar; DM comum com a janela fechada: como antes
const AWAITING = "Aguardando a pessoa responder para mandar as próximas mensagens.";
const NO_REPLY = "A pessoa não respondeu em 7 dias.";
const fourMessages = () =>
  graph(
    [trigger("ig_comment"), ...["m1", "m2", "m3", "m4"].map((id) => ({ id, type: "send_message", data: { text: `texto ${id}` } }))],
    [["t1", "m1"], ["m1", "m2"], ["m2", "m3"], ["m3", "m4"]].map(([source, target], i) => ({ id: `e${i}`, source, target })),
  );
const RESPONDED = "2026-09-25T12:00:30.000Z";
const msgText = (r: { body: Record<string, unknown> }) => (r.body.message as { text?: string }).text;

Deno.test("B24: comentário, resposta privada e mais 3 mensagens sem botão: o run espera no 2º nó, sem falhar", async () => {
  const w = world({ graph: fourMessages(), responses: [sent("mid-1")] });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.requests.length, 1);
  assertEquals([w.run.status, w.run.current_node_id, w.run.last_error, w.run.waiting_until],
    ["waiting_input", "m2", AWAITING, new Date(NOW.getTime() + 7 * 86_400_000).toISOString()]);
  assertEquals(w.messages.map((m) => [m.node, m.status]), [["m1", "sent"], ["m2", "pending"]]);
  assertEquals(w.steps.at(-1), { node: "m2", status: "entered" });
});

Deno.test("B24: a pessoa responde por DM: 2, 3 e 4 saem na ordem, uma vez cada, por DM; a 2ª resposta não repete", async () => {
  const w = world({ graph: fourMessages(), responses: [sent("mid-1"), sent("mid-2"), sent("mid-3"), sent("mid-4")] });
  await runFlow(RUN, signal, w.deps, INFO);
  w.conversation.last_inbound_at = RESPONDED;
  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "text", node_id: "m2" }), { ok: true });
  assertEquals(w.requests.map(msgText), ["texto m1", "texto m2", "texto m3", "texto m4"]);
  assertEquals(w.requests.slice(1).map((r) => (r.body.recipient as { id?: string }).id), Array(3).fill("igsid123"));
  assertEquals(w.messages.map((m) => [m.node, m.status]), [["m1", "sent"], ["m2", "sent"], ["m3", "sent"], ["m4", "sent"]]);
  assertEquals([w.run.status, w.run.last_error], ["completed", null]);
  // 2ª resposta (o mesmo nó do pedido de retomada, já andado): nada muda, nada sai
  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "text", node_id: "m2" }), { ok: true });
  assertEquals(w.requests.length, 4);
});

Deno.test("B24: resposta por botão (postback ou resposta rápida de outra mensagem) também retoma", async () => {
  for (const input of [{ type: "postback" as const, payload: "p0123456789abcdef0123" }, { type: "quick_reply" as const, payload: "x" }]) {
    const w = world({ graph: fourMessages(), responses: [sent("mid-1"), sent("mid-2"), sent("mid-3"), sent("mid-4")] });
    await runFlow(RUN, signal, w.deps, INFO);
    w.conversation.last_inbound_at = RESPONDED;
    await runFlow(RUN, signal, w.deps, INFO, { ...input, node_id: "m2" });
    assertEquals([w.requests.length, w.run.status], [4, "completed"], input.type);
  }
});

Deno.test("B24: retomada sem resposta da pessoa ainda (eco ou evento antigo) volta a esperar, sem enviar nem falhar", async () => {
  const w = world({ graph: fourMessages(), responses: [sent("mid-1")] });
  await runFlow(RUN, signal, w.deps, INFO);
  await runFlow(RUN, signal, w.deps, INFO, { type: "text", node_id: "m2" });
  assertEquals([w.requests.length, w.run.status, w.run.current_node_id, w.messages[1].status],
    [1, "waiting_input", "m2", "pending"]);
});

Deno.test("B24: 7 dias sem resposta: o prazo termina o run sem enviar, com o motivo; a mensagem não sai", async () => {
  const w = world({
    graph: fourMessages(),
    runStatus: "waiting_input",
    currentNode: "m2",
    privateReplySentAt: new Date(NOW.getTime() - 7 * 86_400_000 - 60_000).toISOString(),
    waitingUntil: new Date(NOW.getTime() - 60_000).toISOString(),
    messages: [{ node: "m1", status: "sent", body: "texto m1" }, { node: "m2", status: "pending", body: "texto m2" }],
    responses: [sent("nunca")],
  });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "timeout", node_id: "m2" }), { ok: true });
  assertEquals([w.requests.length, w.run.status, w.run.last_error, w.messages[1].status], [0, "expired", NO_REPLY, "failed"]);
});

Deno.test("B24: a pessoa respondeu no último instante antes do prazo: a retomada do prazo manda, não termina", async () => {
  const w = world({
    graph: fourMessages(),
    runStatus: "waiting_input",
    currentNode: "m2",
    privateReplySentAt: new Date(NOW.getTime() - 7 * 86_400_000 - 60_000).toISOString(),
    lastInboundAt: new Date(NOW.getTime() - 2 * 60_000).toISOString(),
    waitingUntil: new Date(NOW.getTime() - 60_000).toISOString(),
    messages: [{ node: "m1", status: "sent", body: "texto m1" }, { node: "m2", status: "pending", body: "texto m2" }],
    responses: [sent("mid-2"), sent("mid-3"), sent("mid-4")],
  });
  await runFlow(RUN, signal, w.deps, INFO, { type: "timeout", node_id: "m2" });
  assertEquals([w.requests.length, w.run.status], [3, "completed"]);
});

Deno.test("B24: espera de botão (mensagem já enviada) segue como antes: texto livre não avança nem reenvia", async () => {
  const w = waiting(buttonsFlow(), "m1", {
    triggerKind: "ig_comment",
    privateReplySentAt: "2026-09-25T10:00:00.000Z",
    messages: [{ node: "m1", status: "sent", body: "Escolha" }],
  });
  const until = w.run.waiting_until;
  await runFlow(RUN, signal, w.deps, INFO, { type: "text", node_id: "m1" });
  assertEquals([w.requests.length, w.run.status, w.run.current_node_id], [0, "waiting_input", "m1"]);
  // nada mudou na espera de botão: nem passo novo, nem prazo novo
  assertEquals([w.steps, w.run.waiting_until], [[], until]);
});

Deno.test("B24: DM comum com a janela fechada termina como antes (sem espera)", async () => {
  const dm = world({ graph: twoMessages("ig_dm_keyword"), triggerKind: "ig_dm_keyword", currentNode: "m2" });
  await runFlow(RUN, signal, dm.deps, INFO);
  assertEquals([dm.run.status, dm.run.last_error], ["ended_window_closed", WINDOW]);
});

// B24 (c): fluxo pausado ou arquivado durante a espera implícita: a mensagem que esperava vira failed (não enviada) com
// o motivo fixo, no mesmo passo em que o run termina (end_flow_off_wait); nada sai
const FLOW_OFF_NOT_SENT = "Não enviada: o fluxo foi pausado ou arquivado antes de a pessoa responder.";
Deno.test("B24 (c): fluxo desligado durante a espera implícita: a mensagem vira não enviada e o run termina, sem envio", async () => {
  const w = world({
    graph: fourMessages(),
    runStatus: "waiting_input",
    currentNode: "m2",
    privateReplySentAt: "2026-09-25T10:00:00.000Z",
    lastInboundAt: RESPONDED,
    flowActive: false,
    messages: [{ node: "m1", status: "sent", body: "texto m1" }, { node: "m2", status: "pending", body: "texto m2" }],
    responses: [sent("nunca")],
  });
  assertEquals(await runFlow(RUN, signal, w.deps, INFO, { type: "text", node_id: "m2" }), { ok: true });
  assertEquals([w.requests.length, w.run.status, w.run.last_error], [0, "completed", "fluxo desligado antes da resposta"]);
  assertEquals([w.messages[1].status, w.messages[1].error], ["failed", FLOW_OFF_NOT_SENT]);
  assertEquals(w.calls.filter((c) => c.fn === "end_flow_off_wait").length, 1);
  // a espera de botão (mensagem já enviada) com o fluxo desligado segue como antes, sem a função nova
  const button = waiting(buttonsFlow(), "m1", { triggerKind: "ig_comment", flowActive: false,
    messages: [{ node: "m1", status: "sent", body: "Escolha" }] });
  await runFlow(RUN, signal, button.deps, INFO, { type: "text", node_id: "m1" });
  assertEquals([button.run.status, button.calls.some((c) => c.fn === "end_flow_off_wait")], ["completed", false]);
});

// B24b: resposta do contato confirma a mensagem em sending sem confirmação da Meta (manywolf.confirm_send_by_reply)
// resposta privada com botão b1 (→ m2), botão de link e botão b2 (→ m3); m2 sai como DM depois do clique
const replyFlow = () =>
  graph(
    [
      trigger(),
      {
        id: "m1",
        type: "send_message",
        data: {
          text: "Quer o guia?",
          buttons: [
            { id: "b1", title: "Quero" },
            { id: "l1", title: "Site", type: "url", url: "https://exemplo.com" },
            { id: "b2", title: "Depois" },
          ],
        },
      },
      { id: "m2", type: "send_message", data: { text: "Aqui está" } },
      { id: "m3", type: "send_message", data: { text: "Até mais" } },
    ],
    [
      { id: "e1", source: "t1", target: "m1" },
      { id: "e2", source: "m1", target: "m2", sourceHandle: "b1" },
      { id: "e3", source: "m1", target: "m3", sourceHandle: "b2" },
    ],
  );
const networkDown = (): Response => {
  throw new TypeError("fetch failed");
};
const confirmCalls = (w: { calls: { fn: string; args: Record<string, unknown> }[] }) =>
  w.calls.filter((c) => c.fn === "confirm_send_by_reply").map((c) => c.args);

Deno.test("B24b: timeout na resposta privada e clique antes da tentativa seguinte: sent e o run segue pelo clique", async () => {
  const w = world({ graph: replyFlow(), responses: [networkDown, sent("mid-2")] });

  const first = await runFlow(RUN, signal, w.deps, INFO);
  assertEquals(!first.ok && first.retry, true);
  assertEquals(w.messages[0].status, "sending");
  assertEquals(confirmCalls(w).length, 1);

  // o clique chega com o run ainda em running (a retomada não acha espera) e abre a janela da DM
  const b1 = await mark(RUN, "m1", "b1");
  w.inbound.push({ payload: b1 });
  w.conversation.last_inbound_at = NOW.toISOString();
  const second = await runFlow(RUN, signal, w.deps, INFO);

  assertEquals(second, { ok: true });
  // m1 não é reenviada; m2 sai como DM para o contato
  assertEquals(w.requests.length, 2);
  assertEquals(w.requests[1].body.recipient, { id: "igsid123" });
  assertEquals(w.messages.map((m) => [m.node, m.status]), [["m1", "sent"], ["m2", "sent"]]);
  assertEquals([w.run.status, w.run.current_node_id, w.run.last_error], ["completed", null, null]);
  assertEquals(w.run.private_reply_sent_at, CREATED_AT);
  assertEquals(w.steps.slice(-2), [{ node: "m1", status: "completed" }, { node: "m2", status: "completed" }]);
  // os botões de escolha entram com o destino; o de link não
  const args = confirmCalls(w)[1];
  assertEquals(args.p_targets, { [b1]: "m2", [await mark(RUN, "m1", "b2")]: "m3" });
  assertEquals(args.p_on_reply, {
    step_status: "entered",
    next_node_id: "m1",
    run_status: "waiting_input",
    waiting_until: "2026-09-26T12:00:00.000Z",
  });
  assertEquals([args.p_message_id, args.p_run_id, args.p_node_id, args.p_via_private_reply], ["0", RUN, "m1", true]);
  assertEquals([args.p_job_id, args.p_claim_token], [INFO.jobId, INFO.claimToken]);
  assertEquals(
    w.logs.filter((l) => l.entry.msg === "mw-job-worker: confirm_send_by_reply").map((l) => [l.entry.confirmed, l.entry.decided]),
    [[false, null], [true, "click"]],
  );
});

Deno.test("B24b: clique já gravado quando o envio cai em timeout, na última tentativa: segue pelo clique na hora", async () => {
  const b1 = await mark(RUN, "m1", "b1");
  const w = world({
    graph: replyFlow(),
    responses: [networkDown, sent("mid-2")],
    inbound: [{ payload: b1 }],
    lastInboundAt: NOW.toISOString(),
  });

  assertEquals(await runFlow(RUN, signal, w.deps, { ...INFO, lastAttempt: true }), { ok: true });
  assertEquals(w.requests.length, 2);
  assertEquals(w.messages.map((m) => m.status), ["sent", "sent"]);
  assertEquals(w.run.status, "completed");
  assertEquals(w.steps.some((s) => s.status === "failed"), false);
});

Deno.test("B24b: texto da pessoa no nó com botão: sent e o run espera o toque, sem reenviar", async () => {
  const w = world({
    graph: replyFlow(),
    currentNode: "m1",
    messages: [{ node: "m1", status: "sending", body: "Quer o guia?" }],
    inbound: [{ payload: null }],
    lastInboundAt: NOW.toISOString(),
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(w.requests.length, 0);
  assertEquals(w.messages[0].status, "sent");
  assertEquals([w.run.status, w.run.current_node_id, w.run.waiting_until], ["waiting_input", "m1", "2026-09-26T12:00:00.000Z"]);
  assertEquals(w.run.private_reply_sent_at, CREATED_AT);
  assertEquals(w.logs.find((l) => l.entry.msg === "mw-job-worker: confirm_send_by_reply")?.entry.decided, "reply");
});

Deno.test("B24b: clique de outro run, de outro nó ou do botão de link conta como resposta, não como escolha", async () => {
  for (const payload of [await mark("run-2", "m1", "b1"), await mark(RUN, "m9", "b1"), await mark(RUN, "m1", "l1")]) {
    const w = world({
      graph: replyFlow(),
      currentNode: "m1",
      messages: [{ node: "m1", status: "sending", body: "Quer o guia?" }],
      inbound: [{ payload }],
      lastInboundAt: NOW.toISOString(),
    });
    assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
    assertEquals([w.messages[0].status, w.run.status, w.run.current_node_id], ["sent", "waiting_input", "m1"]);
  }
});

Deno.test("B24b: texto da pessoa no nó sem botão: sent e o run segue a saída padrão", async () => {
  const w = world({
    graph: graph(
      [
        trigger(),
        { id: "m1", type: "send_message", data: { text: "oi" } },
        { id: "m2", type: "send_message", data: { text: "e aí" } },
      ],
      [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "m2" }],
    ),
    currentNode: "m1",
    messages: [{ node: "m1", status: "sending", body: "oi" }],
    inbound: [{ payload: null }],
    lastInboundAt: NOW.toISOString(),
    responses: [sent("mid-2")],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(confirmCalls(w)[0].p_on_reply, {
    step_status: "completed",
    next_node_id: "m2",
    run_status: "running",
    waiting_until: null,
  });
  assertEquals(w.requests.length, 1);
  assertEquals(w.requests[0].body.recipient, { id: "igsid123" });
  assertEquals(w.messages.map((m) => m.status), ["sent", "sent"]);
  assertEquals(w.run.status, "completed");
});

Deno.test("B24b: quick reply numa DM: sent e o run segue pela resposta rápida, sem marcar resposta privada", async () => {
  const q1 = await mark(RUN, "m1", "q1");
  const w = world({
    graph: graph(
      [
        trigger("ig_dm_keyword"),
        { id: "m1", type: "send_message", data: { text: "Qual?", quick_replies: [{ id: "q1", title: "Esta" }] } },
        { id: "m2", type: "send_message", data: { text: "ok" } },
      ],
      [{ id: "e1", source: "t1", target: "m1" }, { id: "e2", source: "m1", target: "m2", sourceHandle: "q1" }],
    ),
    triggerKind: "ig_dm_keyword",
    currentNode: "m1",
    messages: [{ node: "m1", status: "sending", body: "Qual?" }],
    inbound: [{ payload: null }, { payload: q1 }],
    lastInboundAt: NOW.toISOString(),
    responses: [sent("mid-2")],
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(confirmCalls(w)[0].p_targets, { [q1]: "m2" });
  assertEquals(confirmCalls(w)[0].p_via_private_reply, false);
  assertEquals(w.run.private_reply_sent_at, null);
  assertEquals([w.run.status, w.messages.map((m) => m.status)], ["completed", ["sent", "sent"]]);
});

Deno.test("B24b: sem resposta do contato, o run falha como antes, sem reenviar", async () => {
  const w = world({ graph: replyFlow(), currentNode: "m1", messages: [{ node: "m1", status: "sending", body: "x" }] });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals(confirmCalls(w).length, 1);
  assertEquals([w.requests.length, w.messages[0].status], [0, "sending"]);
  assertEquals([w.run.status, w.run.last_error], ["failed", "envio sem confirmação da Meta; confira a conversa"]);
});

Deno.test("B24b: banco sem a confirm_send_by_reply (antes da 20270158120000): falha como antes, com aviso", async () => {
  const w = world({
    graph: replyFlow(),
    currentNode: "m1",
    messages: [{ node: "m1", status: "sending", body: "x" }],
    inbound: [{ payload: await mark(RUN, "m1", "b1") }],
    noConfirm: true,
  });

  assertEquals(await runFlow(RUN, signal, w.deps, INFO), { ok: true });
  assertEquals([w.run.status, w.run.last_error], ["failed", "envio sem confirmação da Meta; confira a conversa"]);
  assertEquals(w.messages[0].status, "sending");
  assert(w.logs.some((l) =>
    l.level === "warn" && l.entry.msg === "mw-job-worker: confirm_send_by_reply ausente; envio sem confirmação"
  ));
});

Deno.test("B24b: timeout sem resposta ainda: retry como antes; a tentativa seguinte, sem resposta, falha", async () => {
  const w = world({ graph: replyFlow(), responses: [networkDown] });

  const first = await runFlow(RUN, signal, w.deps, INFO);
  assertEquals(first, { ok: false, retry: true, error: "envio sem confirmação da Meta; confira a conversa" });
  const second = await runFlow(RUN, signal, w.deps, INFO);
  assertEquals(second, { ok: true });
  assertEquals([w.requests.length, w.run.status, w.messages[0].status], [1, "failed", "sending"]);
});
