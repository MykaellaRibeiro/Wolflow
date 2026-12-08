// Publicar fluxo (B2.3b), com leitura e rpc injetadas para teste.
// Lê o rascunho salvo e a revisão com o cliente do usuário (RLS), valida e publica o grafo normalizado
// pela rpc publish_flow_version, que só o service_role executa e recusa se a revisão mudou no meio.
// Teto do canal (B3.21) barra como os outros erros; os avisos de janela e de resposta privada não barram.
// B3.20c: image_url legado e anexos contra os arquivos do workspace do fluxo barram também; a publish_flow_version
// repete a regra dos arquivos no banco. B3.20d: com o motor enviando a mídia, o nó com anexo válido é publicado.
// B13c: os avisos do fluxo de comentário entram nos warnings, depois dos de janela; não bloqueiam.
import {
  attachmentAssetIds,
  attachmentErrors,
  checkChannelLimits,
  commentWarnings,
  validateFlowGraph,
  windowWarnings,
} from "../_shared/flow-graph.ts";
import { corsHeaders, errorInfo, isObj, json, readJson } from "../_shared/http.ts";

export type DbError = { code?: string; message: string };
// Cliente do usuário: chave anon + JWT, então RLS e auth.uid() valem.
export type UserDb = {
  userId(): Promise<string | null>;
  // lança em erro de banco; null = fluxo inexistente ou de outro workspace (RLS)
  readDraft(flowId: string): Promise<{ draft_graph: unknown; draft_revision: number; workspace_id: string } | null>;
  // arquivos do workspace dado com os ids dados (RLS: só de workspace do membro); lança em erro de banco
  assets(workspaceId: string, ids: string[]): Promise<{ id: string; kind: string; uploaded_at: string | null }[]>;
};
export type PublishArgs = { p_flow_id: string; p_user_id: string; p_graph: unknown; p_expected_revision: number };
export type Deps = {
  forUser(jwt: string): UserDb;
  // rpc com service_role
  publish(args: PublishArgs): Promise<{ data: unknown; error: DbError | null }>;
  log: (entry: Record<string, unknown>) => void;
};

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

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
      const userId = await db.userId();
      if (!userId) return json({ error: "Faça login para continuar." }, 401, cors);

      const body = await readJson(req);
      if (body.status === 413) return json({ error: "A requisição passou do tamanho máximo de 1 MB." }, 413, cors);
      // L.43: corpo parado além do prazo absoluto de 60 s do readJson (antes caía no 400)
      if (body.status === 408) return json({ error: "A requisição demorou demais." }, 408, cors);
      const input = body.status === 200 && isObj(body.value) ? body.value : null;
      if (!input || typeof input.flow_id !== "string" || !UUID_RE.test(input.flow_id)) {
        return json({ error: "Requisição inválida." }, 400, cors);
      }
      const flowId = input.flow_id;

      const flow = await db.readDraft(flowId);
      if (!flow) return json({ error: "Fluxo não encontrado." }, 404, cors);

      const result = validateFlowGraph(flow.draft_graph);
      if (!result.ok) return json({ validation_errors: result.errors }, 422, cors);
      // anexos contra os arquivos do workspace do FLUXO (o membro de dois workspaces lê os dois pela RLS)
      const ids = attachmentAssetIds(result.graph);
      const found = ids.length === 0 ? [] : await db.assets(flow.workspace_id, ids);
      const byId = new Map(found.map((a) => [a.id.toLowerCase(), { kind: a.kind, uploaded: a.uploaded_at !== null }]));
      const editorErrors = [...checkChannelLimits(result.graph), ...attachmentErrors(result.graph, byId)];
      if (editorErrors.length > 0) return json({ validation_errors: editorErrors }, 422, cors);

      const { data, error } = await deps.publish({
        p_flow_id: flowId,
        p_user_id: userId,
        p_graph: result.graph,
        p_expected_revision: flow.draft_revision,
      });
      if (error?.code === "42501") return json({ error: "Sem permissão para publicar este fluxo." }, 403, cors);
      if (error?.code === "22023") return json({ error: "Não foi possível publicar este fluxo." }, 400, cors);
      // PT409: outro save entre a leitura e o lock da rpc; nada foi publicado. B3.11b: o 40001 de antes (que o
      // PostgREST repete sozinho) segue aceito até o apply da 20261121120000
      if (error?.code === "PT409" || error?.code === "40001") {
        return json({ error: "O rascunho foi alterado por outra pessoa. Revise e publique de novo." }, 409, cors);
      }
      // 23503: a FK (ig_account_id, workspace_id) recusou conta inexistente ou de outro workspace
      if (error?.code === "23503") {
        const trigger = result.graph.nodes.find((n) => n.type === "trigger");
        return json({
          validation_errors: [{
            code: "trigger_account",
            message: "A conta do Instagram do gatilho não foi encontrada neste workspace.",
            node_id: trigger?.id,
          }],
        }, 422, cors);
      }
      if (error) throw error;

      // returns table: uma linha
      const row = Array.isArray(data) && isObj(data[0]) ? data[0] : null;
      if (!row) throw new Error("publish_flow_version sem linha de retorno");
      // armed_from no passado (B3.14): publicado mesmo assim, a rpc arma na hora da publicação; só avisa
      const trigger = result.graph.nodes.find((n) => n.type === "trigger");
      const armedFrom = trigger?.type === "trigger" && trigger.data.post_mode === "next" ? trigger.data.armed_from : undefined;
      const warnings: { code: string; node_id?: string; message: string }[] = [];
      if (armedFrom !== undefined && Date.parse(armedFrom) <= Date.now()) {
        warnings.push({
          code: "armed_from_past",
          node_id: trigger?.id,
          message: "O horário de início já passou. O gatilho vale para o próximo post publicado a partir de agora.",
        });
      }
      warnings.push(...windowWarnings(result.graph), ...commentWarnings(result.graph));
      if (warnings.length > 0) return json({ version_id: row.version_id, version: row.version, warnings }, 200, cors);
      return json({ version_id: row.version_id, version: row.version }, 200, cors);
    } catch (err) {
      deps.log({ msg: "mw-flow-publish: erro", requestId, ...errorInfo(err) });
      return json({ error: "Não foi possível publicar agora. Tente de novo." }, 500, cors);
    }
  };
}
