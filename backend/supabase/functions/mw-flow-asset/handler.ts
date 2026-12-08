// Anexos do fluxo do Instagram (B3.20b1), com banco e Storage injetados para teste. Toda ação leva ?workspace_id= e
// confere o papel pelo JWT (manywolf.has_role) antes de ler o corpo e antes de qualquer service_role: não membro 404;
// viewer e agent 403 em reserve e confirm; read-urls para todo membro. O ator das RPCs é sempre o usuário do JWT.
// - reserve {kind, mime, size_bytes, sha256, original_name}: flow_asset_reserve; new ou existing ainda não enviado
//   devolve a URL de upload assinada (sem upsert: arquivo confirmado nunca é sobrescrito); existing enviado, sem upload;
// - confirm {asset_id}: baixa o objeto e confere tamanho, família pelos bytes iniciais e sha256 contra a reserva; não
//   bateu, apaga o objeto e 422; bateu, flow_asset_mark_uploaded (reserva vencida que não cabe mais: 409 da cota, com
//   o objeto mantido). Já enviado: 200 sem baixar;
// - read-urls {asset_ids}: URL de leitura assinada de 10 min só dos enviados do workspace (flow_asset_paths);
// - import-url {url, kind} (B3.20b2): baixa o link pelo _shared/safe-fetch.ts com o teto do kind, confere o tipo pelo
//   conteúdo real (sniff.ts), calcula o sha256 e segue o caminho do upload: flow_asset_reserve (dedupe e cota), grava no
//   bucket e flow_asset_mark_uploaded (cota e lock da B3.20b1e). Resposta igual à do reserve, com upload null e o
//   arquivo já enviado. A URL e o host nunca vão para o log: só o código do safe-fetch.
// Log de erro só com requestId, ação, operação, código (status HTTP, SQLSTATE ou nome da classe) e ids; nunca a mensagem
// da dependência, caminho, URL, token, nome de arquivo ou corpo (a mensagem do Storage pode trazer a URL com o token).
import { corsHeaders, errorCode, isObj, json, readJson } from "../_shared/http.ts";
import type { SafeFetchCode, SafeFetchResult } from "../_shared/safe-fetch.ts";
import { accepted, contentMime, extensionOf, isKind, matches, MAX_BYTES, normalizeMime } from "./sniff.ts";

export type DbError = { code?: string; message: string };
// Cliente do usuário: chave anon + JWT, então auth.uid() vale no has_role
export type UserDb = {
  userId(): Promise<string | null>;
  // lança em erro de banco
  hasRole(workspaceId: string, roles: string[]): Promise<boolean>;
};
export type AssetRow = {
  id: string;
  kind: string;
  mime: string;
  size_bytes: number;
  sha256: string;
  original_name: string;
  path: string;
  uploaded_at: string | null;
};
// service_role: RPCs internas e leitura da linha, sempre com o workspace já conferido
export type ServiceDb = {
  rpc(fn: string, args: Record<string, unknown>): Promise<{ data: unknown; error: DbError | null }>;
  // null = inexistente ou de outro workspace; lança em erro de banco
  asset(workspaceId: string, assetId: string): Promise<AssetRow | null>;
};
// Bucket privado mw-flow-assets, pelo service_role
export type Storage = {
  signedUploadUrl(path: string): Promise<{ token: string }>;
  // null = objeto ausente
  download(path: string): Promise<Uint8Array<ArrayBuffer> | null>;
  remove(path: string): Promise<void>;
  signedUrls(paths: string[], seconds: number): Promise<{ path: string; url: string }[]>;
  // grava o arquivo baixado pela import-url no path da reserva (ainda não confirmada)
  upload(path: string, bytes: Uint8Array<ArrayBuffer>, contentType: string): Promise<void>;
};
export type Deps = {
  forUser(jwt: string): UserDb;
  service: ServiceDb;
  storage: Storage;
  // _shared/safe-fetch.ts com o teto de bytes do kind
  fetchUrl(url: string, maxBytes: number): Promise<SafeFetchResult>;
  now(): number;
  log: (entry: Record<string, unknown>) => void;
};
type Cors = Record<string, string>;
type Ctx = { ws: string; userId: string; deps: Deps; cors: Cors; requestId: string };

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const SHA256_RE = /^[0-9a-f]{64}$/i;
const ACTIONS = ["reserve", "confirm", "read-urls", "import-url"];
const ALL_ROLES = ["admin", "editor", "agent", "viewer"];
const WRITE_ROLES = ["admin", "editor"];
export const READ_URL_SECONDS = 600;
export const MAX_READ_IDS = 50;
const NAME_MAX = 200;

// falha de uma dependência, já reduzida a operação e código: é o que vai para o log
class DepError extends Error {
  constructor(readonly op: string, readonly code: string) {
    super(op);
  }
}

const MSG = {
  login: "Faça login para continuar.",
  action: "Ação não encontrada.",
  invalid: "Requisição inválida.",
  workspace: "Workspace não encontrado.",
  role: "Só admin e editor podem enviar arquivos.",
  body: "A requisição passa de 1 MB.",
  slow: "A requisição demorou demais.",
  type: "Use imagem PNG ou JPG, PDF, vídeo (MP4, OGG, AVI, MOV, WEBM) ou áudio (AAC, M4A, WAV, MP4).",
  size: "A imagem pode ter até 8 MB; PDF, vídeo e áudio, até 25 MB.",
  quota: "Este workspace chegou ao limite de 1 GB em arquivos.",
  notFound: "Arquivo não encontrado.",
  notArrived: "O arquivo ainda não chegou. Envie de novo.",
  mismatch: "O arquivo enviado não confere com o reservado. Envie de novo.",
  generic: "Não foi possível concluir agora. Tente de novo.",
  linkBlocked: "Esse link não pode ser usado. Use um link https público.",
  linkFailed: "Não foi possível baixar o arquivo desse link.",
  linkSlow: "O link demorou demais para responder.",
};
// código do safe-fetch → status e texto da import-url
const LINK_ERRORS: Record<SafeFetchCode, [number, string]> = {
  invalid_url: [422, MSG.linkBlocked],
  blocked_host: [422, MSG.linkBlocked],
  dns_failed: [422, MSG.linkFailed],
  too_many_redirects: [422, MSG.linkFailed],
  http_error: [422, MSG.linkFailed],
  network_error: [422, MSG.linkFailed],
  timeout: [408, MSG.linkSlow],
  too_large: [413, MSG.size],
};
const URL_MAX = 2048;

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const cors = corsHeaders(req.headers.get("origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: "Método não permitido." }, 405, cors);

    const url = new URL(req.url);
    const action = url.pathname.split("/").filter(Boolean).pop() ?? "";
    const requestId = crypto.randomUUID();
    try {
      const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      if (!jwt) return json({ error: MSG.login }, 401, cors);
      const db = deps.forUser(jwt);
      const userId = await dep("auth.get_user", () => db.userId());
      if (!userId) return json({ error: MSG.login }, 401, cors);
      if (!ACTIONS.includes(action)) return json({ error: MSG.action }, 404, cors);

      // papel pelo JWT antes do corpo e de qualquer service_role
      const workspaceParam = url.searchParams.get("workspace_id") ?? "";
      if (!UUID_RE.test(workspaceParam)) return json({ error: MSG.invalid }, 400, cors);
      const ws = workspaceParam.toLowerCase();
      if (!(await dep("rpc.has_role", () => db.hasRole(ws, ALL_ROLES)))) return json({ error: MSG.workspace }, 404, cors);
      if (action !== "read-urls" && !(await dep("rpc.has_role", () => db.hasRole(ws, WRITE_ROLES)))) {
        return json({ error: MSG.role }, 403, cors);
      }

      const body = await readJson(req);
      if (body.status === 413) return json({ error: MSG.body }, 413, cors);
      if (body.status === 408) return json({ error: MSG.slow }, 408, cors);
      const input = body.status === 200 && isObj(body.value) ? body.value : null;
      if (!input) return json({ error: MSG.invalid }, 400, cors);

      const ctx: Ctx = { ws, userId, deps, cors, requestId };
      if (action === "reserve") return await reserve(input, ctx);
      if (action === "confirm") return await confirm(input, ctx);
      if (action === "import-url") return await importUrl(input, ctx);
      return await readUrls(input, ctx);
    } catch (err) {
      // a ação vem da URL: só entra no log se for uma das conhecidas
      deps.log({
        msg: "mw-flow-asset: erro",
        requestId,
        action: ACTIONS.includes(action) ? action : "desconhecida",
        op: err instanceof DepError ? err.op : "handler",
        code: err instanceof DepError ? err.code : errorCode(err),
      });
      return json({ error: MSG.generic }, 500, cors);
    }
  };
}

async function reserve(input: Record<string, unknown>, ctx: Ctx): Promise<Response> {
  const { kind, mime, size_bytes: size, sha256, original_name: name } = input;
  if (
    !isKind(kind) || typeof mime !== "string" || typeof size !== "number" || !Number.isInteger(size) ||
    typeof sha256 !== "string" || !SHA256_RE.test(sha256) || typeof name !== "string"
  ) {
    return json({ error: MSG.invalid }, 400, ctx.cors);
  }
  const type = normalizeMime(mime);
  if (!accepted(kind, type)) return json({ error: MSG.type }, 415, ctx.cors);
  if (size < 1 || size > MAX_BYTES[kind]) return json({ error: MSG.size }, 413, ctx.cors);

  const { data, error } = await dep("rpc.flow_asset_reserve", () => ctx.deps.service.rpc("flow_asset_reserve", {
    p_workspace_id: ctx.ws,
    p_actor: ctx.userId,
    p_kind: kind,
    p_mime: type,
    p_size_bytes: size,
    p_sha256: sha256.toLowerCase(),
    p_original_name: safeName(name, type),
  }));
  if (error) return rpcError("rpc.flow_asset_reserve", error, ctx.cors);
  // returns table: uma linha
  const row = Array.isArray(data) && isObj(data[0]) ? data[0] : null;
  if (!row || typeof row.status !== "string") throw new DepError("rpc.flow_asset_reserve", "sem_linha");
  if (row.status === "quota") return json({ error: MSG.quota }, 409, ctx.cors);
  if ((row.status !== "new" && row.status !== "existing") || typeof row.path !== "string") {
    throw new DepError("rpc.flow_asset_reserve", "retorno_inesperado");
  }

  const uploaded = row.uploaded === true;
  let upload: Record<string, unknown> | null = null;
  if (!uploaded) {
    const path = row.path;
    const { token } = await dep("storage.signed_upload_url", () => ctx.deps.storage.signedUploadUrl(path));
    upload = { path: row.path, token, content_type: row.mime };
  }
  return json({
    status: row.status,
    asset: { id: row.id, kind: row.kind, mime: row.mime, original_name: row.original_name, uploaded },
    upload,
  }, 200, ctx.cors);
}

async function confirm(input: Record<string, unknown>, ctx: Ctx): Promise<Response> {
  const assetId = input.asset_id;
  if (typeof assetId !== "string" || !UUID_RE.test(assetId)) return json({ error: MSG.invalid }, 400, ctx.cors);

  const row = await dep("db.flow_assets", () => ctx.deps.service.asset(ctx.ws, assetId.toLowerCase()));
  if (!row) return json({ error: MSG.notFound }, 404, ctx.cors);
  if (row.uploaded_at !== null) return json({ asset: assetOut(row, true) }, 200, ctx.cors);

  const bytes = await dep("storage.download", () => ctx.deps.storage.download(row.path));
  if (bytes === null) return json({ error: MSG.notArrived }, 409, ctx.cors);
  const reason = bytes.byteLength !== row.size_bytes
    ? "tamanho"
    : !matches(row.mime, bytes)
    ? "tipo"
    : await sha256Hex(bytes) !== row.sha256
    ? "sha256"
    : null;
  if (reason) {
    // o objeto errado sai do bucket; a reserva fica para o front subir de novo
    await dep("storage.remove", () => ctx.deps.storage.remove(row.path));
    ctx.deps.log({ msg: "mw-flow-asset: confirm recusado", requestId: ctx.requestId, asset_id: row.id, reason });
    return json({ error: MSG.mismatch }, 422, ctx.cors);
  }

  const { data, error } = await dep("rpc.flow_asset_mark_uploaded", () =>
    ctx.deps.service.rpc("flow_asset_mark_uploaded", {
      p_workspace_id: ctx.ws,
      p_actor: ctx.userId,
      p_asset_id: row.id,
    }));
  if (error) return rpcError("rpc.flow_asset_mark_uploaded", error, ctx.cors);
  if (data !== true) return json({ error: MSG.notFound }, 404, ctx.cors);
  return json({ asset: assetOut(row, true) }, 200, ctx.cors);
}

// o mesmo caminho do upload, com o arquivo baixado aqui: reserva (dedupe e cota), bucket e mark_uploaded
async function importUrl(input: Record<string, unknown>, ctx: Ctx): Promise<Response> {
  const { url, kind } = input;
  if (typeof url !== "string" || url.length < 1 || url.length > URL_MAX || !isKind(kind)) {
    return json({ error: MSG.invalid }, 400, ctx.cors);
  }
  const fetched = await dep("safe_fetch", () => ctx.deps.fetchUrl(url, MAX_BYTES[kind]));
  if (!fetched.ok) {
    const [status, text] = LINK_ERRORS[fetched.codigo] ?? [422, MSG.linkFailed];
    ctx.deps.log({ msg: "mw-flow-asset: import-url recusado", requestId: ctx.requestId, codigo: fetched.codigo });
    return json({ error: text }, status, ctx.cors);
  }
  const bytes = fetched.bytes;
  // o tipo pelo conteúdo real; o content-type do servidor sozinho não basta
  const mime = contentMime(kind, bytes, fetched.contentType);
  if (bytes.byteLength < 1 || mime === null) return json({ error: MSG.type }, 422, ctx.cors);
  const sha256 = await sha256Hex(bytes);

  const { data, error } = await dep("rpc.flow_asset_reserve", () => ctx.deps.service.rpc("flow_asset_reserve", {
    p_workspace_id: ctx.ws,
    p_actor: ctx.userId,
    p_kind: kind,
    p_mime: mime,
    p_size_bytes: bytes.byteLength,
    p_sha256: sha256,
    p_original_name: safeName(nameFromUrl(url), mime),
  }));
  if (error) return rpcError("rpc.flow_asset_reserve", error, ctx.cors);
  const row = Array.isArray(data) && isObj(data[0]) ? data[0] : null;
  if (!row || typeof row.status !== "string") throw new DepError("rpc.flow_asset_reserve", "sem_linha");
  if (row.status === "quota") return json({ error: MSG.quota }, 409, ctx.cors);
  if (
    (row.status !== "new" && row.status !== "existing") || typeof row.path !== "string" || typeof row.mime !== "string"
  ) {
    throw new DepError("rpc.flow_asset_reserve", "retorno_inesperado");
  }
  const asset = { id: row.id, kind: row.kind, mime: row.mime, original_name: row.original_name, uploaded: true };
  if (row.uploaded === true) return json({ status: row.status, asset, upload: null }, 200, ctx.cors);

  // reserva existente ainda não enviada (mesmo sha256 e kind): o mime gravado nela tem de ser da família dos bytes
  if (!matches(row.mime, bytes)) return json({ error: MSG.type }, 422, ctx.cors);
  const path = row.path;
  const type = row.mime;
  await dep("storage.upload", () => ctx.deps.storage.upload(path, bytes, type));
  const marked = await dep("rpc.flow_asset_mark_uploaded", () =>
    ctx.deps.service.rpc("flow_asset_mark_uploaded", { p_workspace_id: ctx.ws, p_actor: ctx.userId, p_asset_id: row.id }));
  if (marked.error) return rpcError("rpc.flow_asset_mark_uploaded", marked.error, ctx.cors);
  if (marked.data !== true) return json({ error: MSG.notFound }, 404, ctx.cors);
  return json({ status: row.status, asset, upload: null }, 200, ctx.cors);
}

// o fim do caminho do link, decodificado; vazio ou mal codificado vira "" (o safeName põe arquivo.<ext>)
function nameFromUrl(raw: string): string {
  try {
    const last = new URL(raw).pathname.split("/").pop() ?? "";
    return decodeURIComponent(last);
  } catch {
    return "";
  }
}

async function readUrls(input: Record<string, unknown>, ctx: Ctx): Promise<Response> {
  const ids = input.asset_ids;
  if (
    !Array.isArray(ids) || ids.length < 1 || ids.length > MAX_READ_IDS ||
    !ids.every((id) => typeof id === "string" && UUID_RE.test(id))
  ) {
    return json({ error: MSG.invalid }, 400, ctx.cors);
  }
  const unique = [...new Set(ids.map((id) => (id as string).toLowerCase()))];
  const { data, error } = await dep("rpc.flow_asset_paths", () =>
    ctx.deps.service.rpc("flow_asset_paths", { p_workspace_id: ctx.ws, p_asset_ids: unique }));
  if (error) return rpcError("rpc.flow_asset_paths", error, ctx.cors);
  const found = Array.isArray(data) ? data.filter(isObj) : [];
  if (found.length === 0) return json({ items: [] }, 200, ctx.cors);

  const signed = await dep("storage.signed_urls", () =>
    ctx.deps.storage.signedUrls(found.map((r) => String(r.path)), READ_URL_SECONDS));
  const byPath = new Map(signed.map((s) => [s.path, s.url]));
  const expiresAt = new Date(ctx.deps.now() + READ_URL_SECONDS * 1000).toISOString();
  const items = found.flatMap((r) => {
    const url = byPath.get(String(r.path));
    return url ? [{ asset_id: r.id, url, expires_at: expiresAt }] : [];
  });
  return json({ items }, 200, ctx.cors);
}

function assetOut(row: AssetRow, uploaded: boolean): Record<string, unknown> {
  return { id: row.id, kind: row.kind, mime: row.mime, original_name: row.original_name, uploaded };
}

// erro de RPC no padrão P0002 → 42501 → 22023; 53400 é a cota na confirmação de uma reserva vencida
// (flow_asset_mark_uploaded, B3.20b1e), com o mesmo 409 e o mesmo texto da cota na reserva; o resto é 500, com a
// operação e o SQLSTATE no log
function rpcError(op: string, error: DbError, cors: Cors): Response {
  if (error.code === "P0002") return json({ error: MSG.workspace }, 404, cors);
  if (error.code === "42501") return json({ error: MSG.role }, 403, cors);
  if (error.code === "22023") return json({ error: MSG.invalid }, 400, cors);
  if (error.code === "53400") return json({ error: MSG.quota }, 409, cors);
  throw new DepError(op, errorCode(error));
}

// roda a chamada à dependência; se lançar, vira DepError com a operação e o código (nunca a mensagem)
async function dep<T>(op: string, call: () => Promise<T>): Promise<T> {
  try {
    return await call();
  } catch (err) {
    throw err instanceof DepError ? err : new DepError(op, errorCode(err));
  }
}


// nome que o front mostra: só o fim do caminho, sem controle, NFC, até 200 caracteres com a extensão preservada;
// vazio vira arquivo.<ext>. A flow_asset_reserve recusa / \ CR LF, que nunca chegam até lá
export function safeName(raw: string, mime: string): string {
  const base = raw.split(/[/\\]/).pop() ?? "";
  // deno-lint-ignore no-control-regex
  const clean = base.replace(/[\u0000-\u001f\u007f-\u009f]/g, "").normalize("NFC").trim();
  const chars = Array.from(clean);
  if (chars.length === 0) return `arquivo.${extensionOf(mime)}`;
  if (chars.length <= NAME_MAX) return clean;
  const dot = clean.lastIndexOf(".");
  const ext = dot > 0 ? Array.from(clean.slice(dot)) : [];
  if (ext.length > 1 && ext.length <= 10) return chars.slice(0, NAME_MAX - ext.length).join("") + ext.join("");
  return chars.slice(0, NAME_MAX).join("");
}

async function sha256Hex(bytes: Uint8Array<ArrayBuffer>): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  return [...digest].map((b) => b.toString(16).padStart(2, "0")).join("");
}

