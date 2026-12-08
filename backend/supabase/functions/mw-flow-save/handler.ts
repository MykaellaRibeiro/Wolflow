// Salvar rascunho do fluxo (B2.3b), com leitura e rpc injetadas para teste.
// Salva mesmo com erros de validação: o validador só barra no publish. Com a estrutura válida, os erros do editor vão
// junto: teto do canal (B3.21), image_url legado e anexos contra os arquivos do workspace do fluxo (B3.20c).
// B3.11: expected_revision (opcional, inteiro >= 0) é a draft_revision que o editor tem; o banco recusa com PT409 se
// alguém salvou depois (outra aba ou outra pessoa) e aqui vira 409 draft_conflict com a revisão atual. B3.11b: o 40001
// de antes (que o PostgREST repete sozinho) segue aceito até o apply da 20261121120000.
// B13c: com a estrutura válida, os avisos do fluxo de comentário (mensagem que só sai depois da resposta, conteúdo que
// não sai como resposta ao comentário) vão em warnings, só quando há algum; não bloqueiam.
import {
  attachmentAssetIds,
  attachmentErrors,
  checkChannelLimits,
  commentWarnings,
  type FlowGraphError,
  type FlowGraphWarning,
  validateFlowGraph,
} from "../_shared/flow-graph.ts";
import { corsHeaders, errorInfo, isObj, json, readJson } from "../_shared/http.ts";

export type DbError = { code?: string; message: string };
// Cliente do usuário: chave anon + JWT, então RLS e auth.uid() valem.
export type UserDb = {
  userId(): Promise<string | null>;
  // lança em erro de banco; null = fluxo inexistente ou de outro workspace (RLS)
  flowWorkspace(flowId: string): Promise<string | null>;
  // arquivos do workspace dado com os ids dados (RLS: só de workspace do membro); lança em erro de banco
  assets(workspaceId: string, ids: string[]): Promise<{ id: string; kind: string; uploaded_at: string | null }[]>;
  saveDraft(
    flowId: string,
    graph: Record<string, unknown>,
    expectedRevision: number | null,
  ): Promise<{ data: unknown; error: DbError | null }>;
  // draft_revision atual (para o 409); null = fluxo inexistente ou de outro workspace; lança em erro de banco
  draftRevision(flowId: string): Promise<number | null>;
};
export type Deps = { forUser(jwt: string): UserDb; log: (entry: Record<string, unknown>) => void };

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const TIMEOUT_MESSAGE = "O tempo sem resposta do nó de mensagem precisa ser um número inteiro de 1 a 1380 minutos.";
export const CONFLICT_MESSAGE =
  "O rascunho foi alterado em outra aba ou por outra pessoa. Recarregue para ver a versão mais nova antes de salvar.";

// ausente ou null: sem conferência (como antes); senão inteiro de 0 em diante; undefined = inválido
function expectedRevision(value: unknown): number | null | undefined {
  if (value === undefined || value === null) return null;
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0 ? value : undefined;
}

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const cors = corsHeaders(req.headers.get("origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: "Método não permitido." }, 405, cors);

    const requestId = crypto.randomUUID();
    try {
      const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      if (!jwt) return json({ error: "Faça login para continuar." }, 401, cors);
      const db = deps.forUser(jwt);
      if (!(await db.userId())) return json({ error: "Faça login para continuar." }, 401, cors);

      const body = await readJson(req);
      if (body.status === 413) return json({ error: "O fluxo passou do tamanho máximo de 1 MB." }, 413, cors);
      // L.43: corpo parado além do prazo absoluto de 60 s do readJson (antes caía no 400)
      if (body.status === 408) return json({ error: "A requisição demorou demais." }, 408, cors);
      const input = body.status === 200 && isObj(body.value) ? body.value : null;
      const revision = input ? expectedRevision(input.expected_revision) : undefined;
      if (
        !input || typeof input.flow_id !== "string" || !UUID_RE.test(input.flow_id) || !isObj(input.graph) ||
        revision === undefined
      ) {
        return json({ error: "Requisição inválida." }, 400, cors);
      }
      const flowId = input.flow_id;
      const graph = input.graph;

      const workspaceId = await db.flowWorkspace(flowId);
      if (!workspaceId) return json({ error: "Fluxo não encontrado." }, 404, cors);

      const result = validateFlowGraph(graph);
      // os anexos contra os arquivos do workspace do FLUXO (o membro de dois workspaces lê os dois pela RLS); antes de
      // salvar, para uma falha de banco não deixar rascunho salvo com resposta 500
      let validationErrors: FlowGraphError[] = result.ok ? [] : result.errors;
      const warnings: FlowGraphWarning[] = result.ok ? commentWarnings(result.graph) : [];
      if (result.ok) {
        const ids = attachmentAssetIds(result.graph);
        const found = ids.length === 0 ? [] : await db.assets(workspaceId, ids);
        const byId = new Map(found.map((a) => [a.id.toLowerCase(), { kind: a.kind, uploaded: a.uploaded_at !== null }]));
        validationErrors = [...checkChannelLimits(result.graph), ...attachmentErrors(result.graph, byId)];
      }
      const { data, error } = await db.saveDraft(flowId, graph, revision);
      if (error?.code === "PT409" || error?.code === "40001") {
        const current = await db.draftRevision(flowId);
        return json({ code: "draft_conflict", error: CONFLICT_MESSAGE, draft_revision: current }, 409, cors);
      }
      // B3.28c: o banco recusa o tempo sem resposta fora de 1 a 1380 (22023); com o mesmo erro no validador, o texto
      // claro e os erros por nó, sem a mensagem do banco
      if (error?.code === "22023" && validationErrors.some((e) => e.code === "timeout_minutes")) {
        return json({ error: TIMEOUT_MESSAGE, validation_errors: validationErrors }, 400, cors);
      }
      if (error?.code === "42501") return json({ error: "Sem permissão para editar este fluxo." }, 403, cors);
      if (error?.code === "22023") return json({ error: "Não foi possível salvar este fluxo." }, 400, cors);
      if (error) throw error;

      // returns table: uma linha
      const row = Array.isArray(data) && isObj(data[0]) ? data[0] : null;
      if (!row) throw new Error("save_flow_draft sem linha de retorno");
      return json({
        flow_id: flowId,
        updated_at: row.updated_at,
        draft_revision: row.draft_revision,
        validation_errors: validationErrors,
        ...(warnings.length > 0 ? { warnings } : {}),
      }, 200, cors);
    } catch (err) {
      deps.log({ msg: "mw-flow-save: erro", requestId, ...errorInfo(err) });
      return json({ error: "Não foi possível salvar agora. Tente de novo." }, 500, cors);
    }
  };
}
