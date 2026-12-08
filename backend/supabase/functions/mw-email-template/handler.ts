// Modelos de e-mail (B5.3c), com banco e Storage injetados para teste. Toda ação leva ?workspace_id= e chama primeiro
// email_template_access com o JWT do usuário (P0002, depois 42501: só admin e editor), antes de ler o corpo; dali em
// diante vale só o workspace devolvido pelo banco, e o ator é sempre o usuário do JWT, nunca o corpo. Três ações pelo
// fim do caminho:
// - save ({id?, revision?, name, kind, source}): blocks compila o MJML (até 50 KB, sem mj-include); o HTML (o colado
//   até 256 KB, o gerado pelo MJML até 1 MB) passa pelo saneador; variáveis conferidas no source e no HTML saneado; parte texto; email_template_save
//   (service_role): created 201, saved 200, conflict 409 com a revisão atual, gone 404;
// - preview ({template_id} ou {kind, source}, e contact_id?): o mesmo caminho sem gravar, ou o modelo salvo pelo
//   email_template_get com o JWT; troca as variáveis com o contato, lido com o JWT e filtrado pelo workspace;
// - B26a: editaveis ({template_id}): os itens editáveis do modelo salvo (textos, botões e imagens, com ids) e os avisos
//   (editables.ts); edit ({template_id, revision, edits: [{id, texto?, link?}]}): troca texto e link pelos ids, monta de
//   novo pelo MESMO caminho do save (MJML, saneador, variáveis) e grava com a revisão (409 se outra pessoa salvou);
//   preview com marcar: true põe a classe mw-e-<id> em cada editável (só na prévia); auditoria de 15/11: o modelo em
//   blocos acima de 50 KB e o HTML aninhado acima do teto do saneador são recusados antes de marcar (422, nunca 500);
// - upload-image (corpo cru, até 5 MB desde a B34): tipo pelos bytes iniciais, sha256, email_asset_reserve, upload no bucket no
//   path <id>.<ext> da reserva (upsert: a retomada de uma reserva não subida sobe no mesmo path),
//   email_asset_mark_uploaded com o ator (B5.3b2).
// Log só com ids, ação, etapa e erro: nunca source, HTML, JWT ou dado de contato.
import { corsHeaders, errorInfo, isObj, json } from "../_shared/http.ts";
import {
  BUILD_MSG,
  buildTemplate,
  type Built,
  type BuildDeps,
  type CustomField,
  finishTemplate,
  type Refusal,
  sniffImage,
  type Warning,
} from "./build.ts";
import { type Contact, renderHtml, renderText } from "./variables.ts";
import { importImages, type Stored } from "./images.ts";
import { clearOuterBackground } from "./outer-bg.ts";
import { applyEdits, EDIT_MSG, type Kind, listEditables, markSource } from "./editables.ts";
import { MAX_MJML_BYTES } from "./mjml.ts";
import { NestingError } from "./sanitize.ts";
import type { SafeFetchResult } from "../_shared/safe-fetch.ts";

// B4: a montagem mora no build.ts (a mw-email-figma usa o mesmo caminho); estes nomes continuam exportados daqui
export { GMAIL_CLIP_BYTES, MAX_HTML_BYTES, sniffImage } from "./build.ts";
export type { CustomField } from "./build.ts";
export type DbError = { code?: string; message: string };
export type RpcResult = { data: unknown; error: DbError | null };
export type ContactRow = { first_name: string | null; name: string | null; email: string | null };
// Cliente do usuário: chave anon + JWT (auth.uid() vale nas RPCs e o RLS de membro nas leituras); leituras lançam
// em erro de banco e já filtram pelo workspace
export type UserDb = {
  userId(): Promise<string | null>;
  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult>;
  customFields(workspaceId: string, keys: string[]): Promise<CustomField[]>;
  contact(workspaceId: string, contactId: string): Promise<ContactRow | null>;
  fieldValues(workspaceId: string, contactId: string, fieldIds: string[]): Promise<{ field_id: string; value: unknown }[]>;
};
// service_role: só as RPCs de escrita e o upload no bucket mw-email-assets
export type ServiceDb = {
  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult>;
  upload(path: string, bytes: Uint8Array, contentType: string): Promise<{ error: unknown }>;
};
export type Deps = {
  forUser(jwt: string): UserDb;
  service: ServiceDb;
  // URL pública do bucket com a barra final
  assetBase: string;
  log: (entry: Record<string, unknown>) => void;
  // relógio da drenagem (o teste injeta); padrão Date.now
  now?: () => number;
  // relógio do orçamento de tempo do build (o teste injeta); padrão performance.now
  workNow?: () => number;
  // B15: imagem de fora do HTML pronto, sem SSRF (safeFetch), até 5 MB (B34)
  fetchImage(url: string, ms: number): Promise<SafeFetchResult>;
};
type Cors = Record<string, string>;
type Ctx = {
  ws: string;
  actor: string;
  db: UserDb;
  deps: Deps;
  cors: Cors;
  requestId: string;
  action: string;
  now: () => number;
  // fim do prazo para ler o corpo, no relógio de now, contado da entrada do pedido
  deadlineAt: number;
};
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ACTIONS = ["save", "preview", "upload-image", "edit", "editaveis"];
const KINDS = ["blocks", "html"];
// B5.3e5: o HTML que o MJML gera segue com 1 MB (MAX_HTML_BYTES, no build.ts); o source vai a 256 KB (abaixo)
// B34 (15/11): 5 MB (o banco: email_assets_bytes_check, email_asset_reserve e o bucket, na 20270174120000)
export const MAX_IMAGE_BYTES = 5_242_880;
// source do modelo (decodificado) e envelope JSON do save e da prévia. Pior caso de escape: 6 bytes de JSON por byte
// do source (\u0001), mais a folga dos outros campos: o envelope é 7 vezes o source (B5.3c3: com 1 MiB, 524.288 "é"
// como é davam 3.145.766 B e o teto antigo de 3 MiB recusava). B5.3e5 (Codex do d12e2b5, 4ª rodada com caminho
// lento no build): o source cai de 1 MiB para 256 KB (o Gmail corta o e-mail acima de ~100 KB; 1 MB nunca é útil e só
// amplia ataques) e o envelope, na mesma proporção, de 7 MiB para 1.835.008 B
export const MAX_SOURCE_BYTES = 262_144;
export const MAX_ENVELOPE_BYTES = 1_835_008;
export const MSG = {
  method: "Método não permitido.",
  login: "Faça login para continuar.",
  action: "Ação não encontrada.",
  invalid: "Requisição inválida.",
  tooLarge: "O modelo pode ter até 256 KB.",
  // as recusas da montagem (htmlTooLarge, mjmlTooLarge, include, compile, nesting, styles, cssErrors, styleAttrs,
  // cssDepth, complex) vêm do build.ts, com os mesmos textos
  ...BUILD_MSG,
  conflict: "O modelo foi alterado por outra pessoa. Recarregue para ver a versão atual.",
  gone: "Modelo não encontrado.",
  contact: "Contato não encontrado.",
  imageType: "Use imagem PNG, JPG ou GIF.",
  imageSize: "A imagem pode ter até 5 MB.",
  quota: "O limite de 200 MB de imagens deste workspace foi atingido.",
  noLinks: "Este e-mail não tem nenhum link. Os botões não vão levar a lugar nenhum e o relatório não vai contar cliques.",
  outerBg: "A cor de fundo de fora do e-mail foi tirada. Quem lê vê a cor do próprio programa.",
  storage: "Não foi possível enviar a imagem. Tente de novo.",
  internal: "Não foi possível concluir agora. Tente de novo.",
  slow: "A requisição demorou demais.",
  editor: "Só admin e editor podem editar modelos de e-mail.",
};

const byteLength = (s: string) => new TextEncoder().encode(s).byteLength;

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const now = deps.now ?? Date.now;
    const deadlineAt = now() + BODY_DEADLINE_MS;
    const cors: Cors = corsHeaders(req.headers.get("origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: MSG.method }, 405, cors);

    const url = new URL(req.url);
    const action = url.pathname.split("/").filter(Boolean).pop() ?? "";
    const requestId = crypto.randomUUID();
    try {
      const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      if (!jwt) return json({ error: MSG.login }, 401, cors);
      const db = deps.forUser(jwt);
      const actor = await db.userId();
      if (!actor) return json({ error: MSG.login }, 401, cors);
      if (!ACTIONS.includes(action)) return json({ error: MSG.action }, 404, cors);

      // admin ou editor do workspace antes de ler o corpo; o workspace canônico vem do banco
      const workspaceParam = url.searchParams.get("workspace_id") ?? "";
      if (!UUID_RE.test(workspaceParam)) return json({ error: MSG.invalid }, 400, cors);
      const access = await db.rpc("email_template_access", { p_workspace_id: workspaceParam });
      if (access.error) return rpcError(access.error, cors);
      if (typeof access.data !== "string" || !UUID_RE.test(access.data)) {
        throw new Error("email_template_access sem workspace");
      }

      const ctx: Ctx = { ws: access.data, actor, db, deps, cors, requestId, action, now, deadlineAt };
      if (action === "save") return await save(req, ctx);
      if (action === "preview") return await preview(req, ctx);
      if (action === "edit") return await edit(req, ctx);
      if (action === "editaveis") return await editables(req, ctx);
      return await uploadImage(req, ctx);
    } catch (err) {
      deps.log({ msg: "mw-email-template: erro", requestId, action, ...errorInfo(err) });
      return json({ error: MSG.internal }, 500, cors);
    }
  };
}

// a montagem do build.ts com o workspace e o banco deste pedido; a recusa vira 422 com o mesmo corpo de antes
const buildDeps = (ctx: Ctx): BuildDeps => ({
  assetBase: ctx.deps.assetBase,
  workNow: ctx.deps.workNow,
  customFields: (keys) => ctx.db.customFields(ctx.ws, keys),
});
const asResponse = (r: Built | Refusal, cors: Cors): Built | Response =>
  "refusal" in r ? json({ ...r.refusal }, 422, cors) : r;

// source → HTML saneado, parte texto, variáveis e avisos (build.ts); Response quando o modelo é recusado
async function build(ctx: Ctx, kind: string, source: string): Promise<Built | Response> {
  return asResponse(await buildTemplate(buildDeps(ctx), kind, source), ctx.cors);
}

// conferência de um modelo salvo (prévia por id): o HTML já saneado, sem o orçamento do build
async function finish(ctx: Ctx, html: string, source: string, warnings: Warning[], text: string | null) {
  return asResponse(await finishTemplate(buildDeps(ctx), html, source, warnings, text), ctx.cors);
}

async function save(req: Request, ctx: Ctx): Promise<Response> {
  const input = await readEnvelope(req, ctx);
  if (input instanceof Response) return input;
  if (
    !input || typeof input.name !== "string" || typeof input.kind !== "string" || !KINDS.includes(input.kind) ||
    typeof input.source !== "string" ||
    !(input.id === undefined || input.id === null || (typeof input.id === "string" && UUID_RE.test(input.id))) ||
    !(input.revision === undefined || input.revision === null ||
      (Number.isInteger(input.revision) && (input.revision as number) >= 1))
  ) {
    return json({ error: MSG.invalid }, 400, ctx.cors);
  }
  if (byteLength(input.source) > MAX_SOURCE_BYTES) return json({ error: MSG.tooLarge }, 413, ctx.cors);

  // B15: no HTML pronto, as imagens embutidas e de fora viram imagens do workspace antes da montagem; o source gravado
  // já tem os endereços nossos
  let source = input.source;
  const skipped: Warning[] = [];
  if (input.kind === "html") {
    const imported = await importImages({
      assetBase: ctx.deps.assetBase,
      fetchImage: ctx.deps.fetchImage,
      store: (bytes, contentType) => storeImported(ctx, bytes, contentType),
      now: ctx.now,
    }, source);
    source = imported.source;
    skipped.push(...imported.warnings);
    // B35: a cor de fundo de fora da peça sai do source gravado (aviso, não bloqueia)
    const outer = clearOuterBackground(source);
    if (outer !== null) {
      source = outer;
      skipped.push({ type: "outer_bg_removed", motivo: MSG.outerBg });
    }
    if (byteLength(source) > MAX_SOURCE_BYTES) return json({ error: MSG.tooLarge }, 413, ctx.cors);
  }

  const built = await build(ctx, input.kind, source);
  if (built instanceof Response) return built;
  const stored = await store(ctx, {
    id: (input.id as string | null | undefined) ?? null,
    revision: (input.revision as number | null | undefined) ?? null,
    name: input.name,
    kind: input.kind,
    source,
  }, built);
  if (stored instanceof Response) return stored;
  // B34: modelo sem nenhum link https não leva a lugar nenhum e não conta clique (aviso, não bloqueia)
  const noLinks: Warning[] = hasHttpsLink(built.html) ? [] : [{ type: "no_links", motivo: MSG.noLinks }];
  return json({ template: stored.template, warnings: [...skipped, ...built.warnings, ...noLinks] },
    stored.created ? 201 : 200, ctx.cors);
}

// email_template_save (service_role) com o modelo montado: created ou saved; conflict 409 com a revisão atual; gone 404
async function store(
  ctx: Ctx,
  t: { id: string | null; revision: number | null; name: string; kind: string; source: string },
  built: Built,
): Promise<{ template: Record<string, unknown>; created: boolean } | Response> {
  const saved = await ctx.deps.service.rpc("email_template_save", {
    p_workspace_id: ctx.ws,
    p_actor: ctx.actor,
    p_id: t.id,
    p_expected_revision: t.revision,
    p_name: t.name,
    p_kind: t.kind,
    p_source: t.source,
    p_html: built.html,
    p_text: built.text,
    p_variables: built.variables,
  });
  if (saved.error) return rpcError(saved.error, ctx.cors);
  const row = Array.isArray(saved.data) ? saved.data[0] : null;
  if (!isObj(row) || typeof row.status !== "string") throw new Error("email_template_save sem linha");
  if (row.status === "gone") return json({ error: MSG.gone }, 404, ctx.cors);
  if (row.status === "conflict") return json({ error: MSG.conflict, revision: row.revision }, 409, ctx.cors);
  if ((row.status !== "created" && row.status !== "saved") || typeof row.id !== "string") {
    throw new Error(`email_template_save com status ${row.status}`);
  }
  return {
    template: {
      id: row.id,
      revision: row.revision,
      html: built.html,
      text: built.text,
      html_bytes: byteLength(built.html),
      variables: built.variables,
    },
    created: row.status === "created",
  };
}

// B26a: o modelo salvo do workspace pelo email_template_get com o JWT (de outro workspace ou apagado: 404)
type Saved = { name: string; kind: Kind; source: string; html: string; text: string; revision: number };
async function savedTemplate(ctx: Ctx, id: string): Promise<Saved | Response> {
  const got = await ctx.db.rpc("email_template_get", { p_id: id });
  if (got.error) return rpcError(got.error, ctx.cors);
  const t = got.data;
  if (!isObj(t) || t.workspace_id !== ctx.ws) return json({ error: MSG.gone }, 404, ctx.cors);
  if (
    typeof t.name !== "string" || (t.kind !== "blocks" && t.kind !== "html") || typeof t.source !== "string" ||
    typeof t.html !== "string" || typeof t.text !== "string" || !Number.isInteger(t.revision)
  ) {
    throw new Error("email_template_get sem conteúdo");
  }
  return { name: t.name, kind: t.kind, source: t.source, html: t.html, text: t.text, revision: t.revision as number };
}

// B26a: os itens editáveis e os avisos do modelo salvo
async function editables(req: Request, ctx: Ctx): Promise<Response> {
  const input = await readEnvelope(req, ctx);
  if (input instanceof Response) return input;
  if (!input || typeof input.template_id !== "string" || !UUID_RE.test(input.template_id)) {
    return json({ error: MSG.invalid }, 400, ctx.cors);
  }
  const t = await savedTemplate(ctx, input.template_id);
  if (t instanceof Response) return t;
  return json({ revision: t.revision, ...listEditables(t.kind, t.source, ctx.deps.assetBase) }, 200, ctx.cors);
}

// B26a: troca texto e link pelos ids; a revisão lida tem de ser a de agora (senão 409); monta e grava como o save
async function edit(req: Request, ctx: Ctx): Promise<Response> {
  const input = await readEnvelope(req, ctx);
  if (input instanceof Response) return input;
  if (
    !input || typeof input.template_id !== "string" || !UUID_RE.test(input.template_id) ||
    !Number.isInteger(input.revision) || (input.revision as number) < 1
  ) {
    return json({ error: MSG.invalid }, 400, ctx.cors);
  }
  const t = await savedTemplate(ctx, input.template_id);
  if (t instanceof Response) return t;
  if (t.revision !== input.revision) return json({ error: MSG.conflict, revision: t.revision }, 409, ctx.cors);
  const applied = applyEdits(t.kind, t.source, input.edits);
  if ("error" in applied) return json({ error: EDIT_MSG[applied.error] }, 422, ctx.cors);
  if (byteLength(applied.source) > MAX_SOURCE_BYTES) return json({ error: MSG.tooLarge }, 413, ctx.cors);
  const built = await build(ctx, t.kind, applied.source);
  if (built instanceof Response) return built;
  const stored = await store(ctx, {
    id: input.template_id,
    revision: t.revision,
    name: t.name,
    kind: t.kind,
    source: applied.source,
  }, built);
  if (stored instanceof Response) return stored;
  return json({
    template: stored.template,
    editaveis: listEditables(t.kind, applied.source, ctx.deps.assetBase),
    warnings: built.warnings,
  }, 200, ctx.cors);
}

// auditoria de 15/11: o source marcado para a prévia, com os tetos do build antes (blocos até 50 KB; o aninhamento do
// saneador vem da leitura dos editáveis): a recusa é a 422 do build, com o mesmo texto
function marking(ctx: Ctx, kind: Kind, source: string): string | Response {
  if (kind === "blocks" && byteLength(source) > MAX_MJML_BYTES) {
    return json({ error: BUILD_MSG.mjmlTooLarge }, 422, ctx.cors);
  }
  // B37: acima de 256 KB não marca (o aninhamento é contado linearmente antes do parser, em editables.ts)
  if (byteLength(source) > MAX_SOURCE_BYTES) return json({ error: MSG.tooLarge }, 422, ctx.cors);
  try {
    return markSource(kind, source);
  } catch (err) {
    if (err instanceof NestingError) return json({ error: BUILD_MSG.nesting }, 422, ctx.cors);
    throw err;
  }
}

async function preview(req: Request, ctx: Ctx): Promise<Response> {
  const input = await readEnvelope(req, ctx);
  if (input instanceof Response) return input;
  const byId = typeof input?.template_id === "string" && UUID_RE.test(input.template_id);
  const bySource = typeof input?.kind === "string" && KINDS.includes(input.kind) && typeof input?.source === "string";
  const contactId = input?.contact_id ?? null;
  const mark = input?.marcar === true;
  if (
    !input || byId === bySource || input.template_id !== undefined && !byId ||
    !(contactId === null || (typeof contactId === "string" && UUID_RE.test(contactId))) ||
    !(input.marcar === undefined || typeof input.marcar === "boolean")
  ) {
    return json({ error: MSG.invalid }, 400, ctx.cors);
  }
  if (bySource && byteLength(input.source as string) > MAX_SOURCE_BYTES) {
    return json({ error: MSG.tooLarge }, 413, ctx.cors);
  }

  let built: Built | Response;
  if (byId) {
    const t = await savedTemplate(ctx, input.template_id as string);
    if (t instanceof Response) return t;
    // modelo salvo: já saneado; as variáveis são conferidas de novo (o campo pode ter sido apagado). B26a: com marcar,
    // monta de novo pelo source com a classe mw-e-<id> em cada editável (nada é gravado)
    if (mark) {
      const marked = marking(ctx, t.kind, t.source);
      built = marked instanceof Response ? marked : await build(ctx, t.kind, marked);
    } else built = await finish(ctx, t.html, t.source, [], t.text);
  } else {
    const kind = input.kind as Kind;
    const marked = mark ? marking(ctx, kind, input.source as string) : input.source as string;
    built = marked instanceof Response ? marked : await build(ctx, kind, marked);
  }
  if (built instanceof Response) return built;

  let contact: Contact | null = null;
  if (typeof contactId === "string") {
    const row = await ctx.db.contact(ctx.ws, contactId);
    if (!row) return json({ error: MSG.contact }, 404, ctx.cors);
    const values = built.fields.length
      ? await ctx.db.fieldValues(ctx.ws, contactId, built.fields.map((f) => f.id))
      : [];
    const custom: Contact["custom"] = {};
    for (const f of built.fields) {
      custom[f.key] = { type: f.field_type, value: values.find((v) => v.field_id === f.id)?.value ?? null };
    }
    contact = { first_name: row.first_name, name: row.name, email: row.email, custom };
  }
  return json({
    html: renderHtml(built.html, contact),
    text: renderText(built.text, contact),
    warnings: built.warnings,
  }, 200, ctx.cors);
}

// prazo ABSOLUTO para ler o corpo inteiro, desde a entrada do pedido (B5.3c3; a regra do readJson do _shared, af40407)
export const BODY_DEADLINE_MS = 60_000;

// Corpo cru até `max` bytes (pelo Content-Length e pelo tamanho lido), com prazo ABSOLUTO (ctx.deadlineAt, desde a
// entrada do pedido) para a leitura inteira. Acima do teto, lê até o fim descartando os bytes (nada fica em memória),
// sem teto de bytes, antes do 413: no ar (diagnóstico de 09/10, prova-b5-3c.ts --diagnostico), responder antes de ler
// o corpo inteiro, mesmo cancelando, deixava a resposta presa até ~160 s e o cliente recebia 504 (com e sem
// Content-Length), e o teto antigo de 10 MB cancelava acima disso e travava do mesmo jeito (B5.3c2). Prazo estourado
// (corpo lento ou que não termina, de qualquer tamanho): responde na hora, 413 se já passou do teto, senão 408, e
// dispara o cancel sem esperar por ele, que pode nunca resolver (B5.3c3). Sem Promise.race por leitura (achado da
// pasta do Instagram: a corrida contra um prazo que vive o pedido inteiro segura cada pedaço lido na memória até o
// fim; 200 MB drenados = 206 MB de memória): o timer só marca expirou e cancela, o cancel solta a leitura parada, e o
// laço confere o prazo depois de cada leitura; pedaço acima do teto não é guardado
async function readBytes(req: Request, max: number, ctx: Ctx): Promise<Uint8Array<ArrayBuffer> | 400 | 408 | 413> {
  let over = Number(req.headers.get("content-length") ?? 0) > max;
  if (!req.body) return over ? 413 : 400;
  const reader = req.body.getReader();
  const chunks: Uint8Array<ArrayBuffer>[] = [];
  let size = 0;
  let expired = false;
  const expire = () => {
    expired = true;
    reader.cancel().catch(() => {});
  };
  const timer = setTimeout(expire, Math.max(0, ctx.deadlineAt - ctx.now()));
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (!expired && ctx.now() >= ctx.deadlineAt) expire();
      if (expired) return over ? 413 : 408;
      if (done) break;
      size += value.byteLength;
      if (size > max) over = true;
      // acima do teto só conta e descarta
      if (!over) chunks.push(value);
    }
  } catch {
    // corpo quebrado no meio da leitura
    return over ? 413 : 400;
  } finally {
    clearTimeout(timer);
  }
  if (over) return 413;
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return bytes;
}

// corpo JSON do save e da prévia pelo leitor limitado (com a drenagem) em vez do readJson do _shared: o envelope de um
// source no teto passa do teto por causa dos escapes do JSON (B5.3c2, BUG do Codex); o source é conferido depois
async function readEnvelope(req: Request, ctx: Ctx): Promise<Record<string, unknown> | null | Response> {
  const bytes = await readBytes(req, MAX_ENVELOPE_BYTES, ctx);
  if (bytes === 413) return json({ error: MSG.tooLarge }, 413, ctx.cors);
  if (bytes === 408) return json({ error: MSG.slow }, 408, ctx.cors);
  if (bytes === 400) return null;
  try {
    const value = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
    return isObj(value) ? value : null;
  } catch {
    return null;
  }
}

async function uploadImage(req: Request, ctx: Ctx): Promise<Response> {
  const bytes = await readBytes(req, MAX_IMAGE_BYTES, ctx);
  if (bytes === 413) return json({ error: MSG.imageSize }, 413, ctx.cors);
  if (bytes === 408) return json({ error: MSG.slow }, 408, ctx.cors);
  if (bytes === 400 || bytes.byteLength === 0) return json({ error: MSG.invalid }, 400, ctx.cors);
  const contentType = sniffImage(bytes);
  if (!contentType) return json({ error: MSG.imageType }, 400, ctx.cors);
  const r = await reserveUploadMark(ctx, bytes, contentType);
  if (r.status === "done") {
    return json({ id: r.id, url: r.url, content_type: contentType, bytes: bytes.byteLength }, 200, ctx.cors);
  }
  if (r.status === "quota") return json({ error: MSG.quota }, 409, ctx.cors);
  if (r.status === "storage") return json({ error: MSG.storage }, 502, ctx.cors);
  // B5.3c2 (BUG do Codex): o papel mudou entre a reserva e a marca: 403 sem marcar, não 500
  if (r.status === "role") return json({ error: MSG.editor }, 403, ctx.cors);
  return rpcError(r.error, ctx.cors);
}

type StoreResult =
  | { status: "done"; id: string; url: string }
  | { status: "quota" }
  | { status: "storage" }
  | { status: "role" }
  | { status: "db"; error: DbError };

// sha256, email_asset_reserve, upload no path da reserva e email_asset_mark_uploaded com o ator (B5.3b2); o
// upload-image e a importação do HTML pronto (B15) passam por aqui. Defeito (linha sem formato) sobe
async function reserveUploadMark(ctx: Ctx, bytes: Uint8Array, contentType: string): Promise<StoreResult> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new Uint8Array(bytes)));
  const sha256 = [...digest].map((b) => b.toString(16).padStart(2, "0")).join("");
  const reserved = await ctx.deps.service.rpc("email_asset_reserve", {
    p_workspace_id: ctx.ws,
    p_actor: ctx.actor,
    p_sha256: sha256,
    p_content_type: contentType,
    p_bytes: bytes.byteLength,
  });
  if (reserved.error) return { status: "db", error: reserved.error };
  const row = Array.isArray(reserved.data) ? reserved.data[0] : null;
  if (!isObj(row) || typeof row.status !== "string") throw new Error("email_asset_reserve sem linha");
  if (row.status === "quota") return { status: "quota" };
  if ((row.status !== "new" && row.status !== "existing") || typeof row.id !== "string" || typeof row.path !== "string") {
    throw new Error(`email_asset_reserve com status ${row.status}`);
  }
  const done = { status: "done" as const, id: row.id, url: ctx.deps.assetBase + row.path };
  if (row.status === "existing" && row.uploaded === true) return done;

  const up = await ctx.deps.service.upload(row.path, bytes, contentType);
  if (up.error) {
    ctx.deps.log({
      msg: "mw-email-template: upload falhou",
      requestId: ctx.requestId,
      operacao: "storage.upload",
      assetId: row.id,
      ...errorInfo(up.error),
    });
    return { status: "storage" };
  }
  // o ator de novo (B5.3b2): só admin ou editor do workspace marca
  const marked = await ctx.deps.service.rpc("email_asset_mark_uploaded", {
    p_workspace_id: ctx.ws,
    p_actor: ctx.actor,
    p_id: row.id,
  });
  if (marked.error) return marked.error.code === "42501" ? { status: "role" } : { status: "db", error: marked.error };
  if (marked.data !== true) throw new Error("email_asset_mark_uploaded devolveu false");
  return done;
}

// B15: a gravação de uma imagem trazida do HTML pronto; qualquer falha que não seja a cota vira "storage" (o aviso
// pede para salvar de novo) e vai para o log só com o código
async function storeImported(ctx: Ctx, bytes: Uint8Array, contentType: string): Promise<Stored> {
  try {
    const r = await reserveUploadMark(ctx, bytes, contentType);
    if (r.status === "done") return { ok: true, url: r.url };
    if (r.status === "quota") return { ok: false, reason: "quota" };
    ctx.deps.log({ msg: "mw-email-template: imagem do HTML não guardada", requestId: ctx.requestId, etapa: r.status });
    return { ok: false, reason: "storage" };
  } catch (err) {
    ctx.deps.log({ msg: "mw-email-template: imagem do HTML não guardada", requestId: ctx.requestId, ...errorInfo(err) });
    return { ok: false, reason: "storage" };
  }
}

// B5.3c3b (revisão do bd3bd7d): do erro do banco só chega ao usuário texto nosso, de uma lista fechada por código (os
// raise das RPCs desta Edge: email_template_access, email_template_save, email_template_get, email_asset_reserve e
// email_asset_mark_uploaded, migrations 20261018120000 e 20261020120000); qualquer outro texto (ex.: "permission denied
// for table manywolf.x" do PostgREST) vira o texto fixo do código
export const DB_TEXTS: Record<string, string[]> = {
  P0002: ["Workspace não encontrado.", "Modelo não encontrado."],
  "42501": ["Só admin e editor podem editar modelos de e-mail.", "Só admin e editor podem enviar imagens."],
  "22023": [
    "O nome do modelo deve ter de 1 a 120 caracteres, numa linha só.", "Tipo de modelo inválido.",
    "O modelo pode ter até 1 MB.", "Variáveis do modelo inválidas.", "Revisão obrigatória ao salvar um modelo existente.",
    "O tipo do modelo não muda depois de criado.", "Imagem inválida.", "Use imagem PNG, JPG ou GIF.",
    "A imagem pode ter até 5 MB.",
  ],
};

function rpcError(error: DbError, cors: Cors): Response {
  const code = error.code;
  const message = error.message;
  const ours = (fixed: string) => (code && DB_TEXTS[code]?.includes(message) ? message : fixed);
  if (code === "P0002") return json({ error: ours("Não encontrado.") }, 404, cors);
  if (code === "42501") return json({ error: ours(MSG.editor) }, 403, cors);
  if (code === "22023") return json({ error: ours(MSG.invalid) }, 400, cors);
  throw error;
}

// B34: há ao menos um <a href> com https (o HTML já saneado, o que vai no envio)
export function hasHttpsLink(html: string): boolean {
  return /<a\b[^>]*\shref\s*=\s*["']?\s*https:\/\//i.test(html);
}
