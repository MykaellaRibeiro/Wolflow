// Retenção da importação de contatos (L.17 + L.18), com banco e Storage injetados para teste. Chamada só pelo cron
// diário mw-contact-retention (net.http_post com x-mw-cron-secret); deploy com --no-verify-jwt.
// - contact_import_retention_due(200): o banco tira as prévias vencidas (linha fora, importação na fila) e devolve o
//   que sai do Storage: kind 'preview' (da fila) e 'csv' (concluídas de mais de 30 dias sem a marca);
// - para cada uma, o objeto <workspace>/<importação>/source.csv sai pela API do Storage (objeto que já não existe não é
//   erro) e só depois contact_import_retention_done grava a marca ('csv') ou tira a fila ('preview'); falha do Storage
//   não grava nada (a execução seguinte tenta de novo);
// - rodadas de até 200; a resposta e o log só têm contagens e códigos (nunca o caminho, o nome do arquivo nem a
//   mensagem do erro).
// L.17b (Codex na 3c1058c): prazo absoluto de 50 s desde a entrada (o cron desiste em 55 s). Cada chamada ao banco e ao
// Storage leva um AbortSignal com o que sobra (teto de 15 s) e nenhuma começa com menos de 2 s; o Storage deixa 2 s
// para a marca. Chamada cortada não grava nada falso: o item fica para a execução seguinte. Marca que falhou com o
// objeto já apagado é tentada de novo no fim da rodada, sem novo DELETE.
import { errorInfo } from "../_shared/http.ts";

export type RpcResult = { data: unknown; error: unknown };
export type Deps = {
  cronSecret: string;
  // signal: prazo da chamada; quem implementa repassa ao fetch (abortado vira error ou rejeição)
  rpc(fn: string, args: Record<string, unknown>, signal: AbortSignal): Promise<RpcResult>;
  // apaga o objeto do bucket mw-contact-imports; lança em erro (objeto que não existe não é erro)
  removeObject(path: string, signal: AbortSignal): Promise<void>;
  log: (level: "log" | "error", entry: Record<string, unknown>) => void;
  now: () => number;
};
export type Summary = {
  requestId: string;
  rodadas: number;
  csv: number;
  previas: number;
  falhas: number;
  invalidos: number;
  duracao_ms: number;
};

export const BATCH = 200;
// prazo absoluto da execução, abaixo dos 55 s do cron
export const DEADLINE_MS = 50_000;
// teto de cada chamada e o mínimo para começar uma
export const CALL_MAX_MS = 15_000;
export const CALL_MIN_MS = 2_000;
// no máximo 10 rodadas por execução (2.000 objetos); o resto fica para o dia seguinte
export const MAX_ROUNDS = 10;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

type Item = { kind: "csv" | "preview"; workspaceId: string; importId: string };
// ms que sobram até o prazo da execução
type Left = () => number;

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
    if (!deps.cronSecret || !(await secretMatches(req.headers.get("x-mw-cron-secret") ?? "", deps.cronSecret))) {
      return new Response("unauthorized", { status: 401 });
    }
    const requestId = crypto.randomUUID();
    const started = deps.now();
    const left: Left = () => started + DEADLINE_MS - deps.now();
    const s: Summary = { requestId, rodadas: 0, csv: 0, previas: 0, falhas: 0, invalidos: 0, duracao_ms: 0 };
    const count = (item: Item) => item.kind === "csv" ? s.csv++ : s.previas++;
    try {
      // a due só começa com tempo para ela, um DELETE e uma marca
      while (s.rodadas < MAX_ROUNDS && left() >= 3 * CALL_MIN_MS) {
        const due = await within(
          left() - 2 * CALL_MIN_MS,
          (signal) => deps.rpc("contact_import_retention_due", { p_limit: BATCH }, signal),
        );
        if (due.error) throw due.error;
        if (!Array.isArray(due.data)) throw new Error("contact_import_retention_due fora do formato");
        s.rodadas++;
        let progress = 0;
        const unmarked: Item[] = [];
        for (const raw of due.data) {
          if (left() < 2 * CALL_MIN_MS) break;
          const item = parseItem(raw);
          if (!item) {
            s.invalidos++;
            continue;
          }
          const r = await purge(deps, item, requestId, left);
          if (r === "ok") {
            progress++;
            count(item);
          } else if (r === "unmarked") {
            unmarked.push(item);
          } else {
            s.falhas++;
          }
        }
        // objeto já apagado e marca que falhou: só a marca, de novo, se der tempo
        for (const item of unmarked) {
          if (left() >= CALL_MIN_MS && await mark(deps, item, requestId, left)) {
            progress++;
            count(item);
          } else {
            s.falhas++;
          }
        }
        // rodada sem nada apagado (vazia ou só falhas): para, a próxima execução tenta de novo
        if (progress === 0 || due.data.length < BATCH) break;
      }
      s.duracao_ms = deps.now() - started;
      deps.log("log", { msg: "mw-contact-retention: resumo", ...s });
      return Response.json(s);
    } catch (err) {
      s.duracao_ms = deps.now() - started;
      deps.log("error", { msg: "mw-contact-retention: erro", ...s, ...errorInfo(err) });
      return Response.json({ ...s, erro: "failed" }, { status: 500 });
    }
  };
}

// objeto primeiro (com 2 s reservados para a marca), marca depois. ok: os dois feitos; storage: nada feito; unmarked:
// objeto apagado, marca não gravada
async function purge(deps: Deps, item: Item, requestId: string, left: Left): Promise<"ok" | "storage" | "unmarked"> {
  try {
    await within(
      left() - CALL_MIN_MS,
      (signal) => deps.removeObject(`${item.workspaceId}/${item.importId}/source.csv`, signal),
    );
  } catch (err) {
    deps.log("error", { msg: "mw-contact-retention: storage", requestId, etapa: "storage_remove", ...errorInfo(err) });
    return "storage";
  }
  return await mark(deps, item, requestId, left) ? "ok" : "unmarked";
}

async function mark(deps: Deps, item: Item, requestId: string, left: Left): Promise<boolean> {
  let done: RpcResult;
  try {
    done = await within(left(), (signal) =>
      deps.rpc("contact_import_retention_done", {
        p_kind: item.kind,
        p_workspace_id: item.workspaceId,
        p_import_id: item.importId,
      }, signal));
  } catch (err) {
    done = { data: null, error: err };
  }
  if (done.error) {
    deps.log("error", { msg: "mw-contact-retention: marca", requestId, etapa: "retention_done", ...errorInfo(done.error) });
    return false;
  }
  return true;
}

// a chamada recebe um sinal que aborta em min(ms, CALL_MAX_MS) (setTimeout, sem corrida de promessas); o timer sai
// quando ela termina
async function within<T>(ms: number, fn: (signal: AbortSignal) => Promise<T>): Promise<T> {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(new DOMException("prazo da chamada", "TimeoutError")),
    Math.max(0, Math.min(ms, CALL_MAX_MS)));
  try {
    return await fn(ctl.signal);
  } finally {
    clearTimeout(timer);
  }
}

function parseItem(raw: unknown): Item | null {
  if (typeof raw !== "object" || raw === null) return null;
  const r = raw as Record<string, unknown>;
  if ((r.kind !== "csv" && r.kind !== "preview") || typeof r.workspace_id !== "string" || typeof r.import_id !== "string") {
    return null;
  }
  if (!UUID_RE.test(r.workspace_id) || !UUID_RE.test(r.import_id)) return null;
  return { kind: r.kind, workspaceId: r.workspace_id, importId: r.import_id };
}

// comparação em tempo constante pelo sha256 dos dois lados
export async function secretMatches(given: string, expected: string): Promise<boolean> {
  const enc = new TextEncoder();
  const [a, b] = await Promise.all(
    [given, expected].map(async (x) => new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(x)))),
  );
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}
