// Importação de contatos por CSV (B5.1, B5.1b, B5.1c), com banco e Storage injetados para teste. Toda ação leva
// ?workspace_id= e chama primeiro contact_import_access (membro admin ou editor) antes de ler o corpo; dali em diante
// vale só o workspace canônico devolvido pelo banco, no caminho do bucket e nas RPCs. Três ações pelo fim do caminho:
// - preview (multipart: file, mapping e encoding opcionais): arquivo que não é UTF-8, sem encoding, devolve 422
//   ambiguous_encoding com cabeçalho e 5 linhas lidos como utf-8 e como windows-1252, para quem importa escolher; sem
//   mapping devolve cabeçalhos e 5 linhas, sem gravar; com mapping grava a importação (com a codificação usada, que vale
//   no commit e nos erros) e o arquivo e devolve a prévia com a mesma resolução do lote (contact_import_preview e o
//   limite de 50 tags novas): válidas, ignoradas e avisos por motivo e as 10 primeiras linhas;
// - commit (JSON: import_id, consent_source, consent_confirmed, consent_terms_version, consent_terms_sha256): grava o
//   consentimento e as linhas em lotes de até 1.000 linhas e 1 MB, até o fim ou até o tempo do commit; chamar de novo
//   continua;
// - errors (JSON: import_id): CSV das linhas ignoradas ou com aviso, com o motivo.
// Regras de gravação nas RPCs. Log só com ids e códigos, nunca e-mail, nome ou telefone.
import { corsHeaders, errorInfo, isObj, json, readJson } from "../_shared/http.ts";
import {
  classify,
  decode,
  detectEncoding,
  type Encoding,
  ENCODINGS,
  errorsCsv,
  type FieldType,
  type ImportRow,
  isEncoding,
  isReservedEmail,
  MAX_FILE_BYTES,
  parseMapping,
  readSheet,
  sha256Hex,
  type Sheet,
  type Warning,
} from "./csv.ts";

export type DbError = { code?: string; message: string };
// Cliente do usuário: chave anon + JWT, então RLS e auth.uid() valem.
export type UserDb = {
  userId(): Promise<string | null>;
  // campos do workspace pela RLS (só membro); lança em erro de banco
  customFields(workspaceId: string): Promise<{ key: string; field_type: string }[]>;
  rpc(fn: string, args: Record<string, unknown>): Promise<{ data: unknown; error: DbError | null }>;
};
// Bucket privado, pelo service_role
export type Storage = {
  upload(path: string, bytes: Uint8Array<ArrayBuffer>, contentType: string): Promise<void>;
  // null = arquivo ausente
  download(path: string): Promise<Uint8Array<ArrayBuffer> | null>;
};
export type Deps = {
  forUser(jwt: string): UserDb;
  storage: Storage;
  commitBudgetMs: number;
  now(): number;
  log: (entry: Record<string, unknown>) => void;
};
type Report = Record<string, unknown> & {
  workspace_id: string;
  status: string;
  file_sha256: string;
  total_rows: number;
  processed_rows: number;
  mapping: unknown;
  encoding: Encoding;
};
type Cors = Record<string, string>;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// tipo gravado no bucket, definido aqui e nunca o do navegador
export const CSV_CONTENT_TYPE = "text/csv";
export const BATCH_SIZE = 1000;
// abaixo do teto de 2 MB do import_contacts_batch (migration 20261003130000)
export const BATCH_BYTES = 1_000_000;
// tags novas por importação que o import_contacts_batch cria (contact_imports.new_tags até 50)
export const MAX_NEW_TAGS = 50;
const PREVIEW_CHUNK = 5000;
const SAMPLE_SIZE = 10;
// arquivo + campos do formulário
export const MAX_FORM_BYTES = MAX_FILE_BYTES + 64 * 1024;
// prazo ABSOLUTO para ler o corpo inteiro, desde a entrada do pedido (B5.3c3; a regra do readJson do _shared, af40407)
export const BODY_DEADLINE_MS = 60_000;
const SLOW = "A requisição demorou demais.";
const TOO_LARGE = "A requisição passa de 1 MB.";
export const FIXED_TAG_EXISTS = "Já existe uma lista com esse nome.";
const ACTIONS = ["preview", "commit", "errors"];
const utf8 = new TextEncoder();

export function sourcePath(workspaceId: string, importId: string): string {
  return `${workspaceId}/${importId}/source.csv`;
}

export function createHandler(deps: Deps): (req: Request) => Promise<Response> {
  return async (req) => {
    const deadlineAt = deps.now() + BODY_DEADLINE_MS;
    const cors = corsHeaders(req.headers.get("origin"));
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    if (req.method !== "POST") return json({ error: "Método não permitido." }, 405, cors);

    const url = new URL(req.url);
    const action = url.pathname.split("/").filter(Boolean).pop() ?? "";
    const requestId = crypto.randomUUID();
    try {
      const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
      if (!jwt) return json({ error: "Faça login para continuar." }, 401, cors);
      const db = deps.forUser(jwt);
      if (!(await db.userId())) return json({ error: "Faça login para continuar." }, 401, cors);
      if (!ACTIONS.includes(action)) return json({ error: "Ação não encontrada." }, 404, cors);

      // membro admin ou editor antes de qualquer leitura do corpo; o workspace canônico vem do banco
      const workspaceParam = url.searchParams.get("workspace_id") ?? "";
      if (!UUID_RE.test(workspaceParam)) return json({ error: "Requisição inválida." }, 400, cors);
      const access = await db.rpc("contact_import_access", { p_workspace_id: workspaceParam });
      if (access.error) return rpcError(access.error, cors);
      if (typeof access.data !== "string" || !UUID_RE.test(access.data)) {
        throw new Error("contact_import_access sem workspace");
      }
      const ws = access.data;

      if (action === "preview") return await preview(req, ws, db, deps, cors, deadlineAt);
      if (action === "commit") return await commit(req, ws, db, deps, cors, deadlineAt);
      return await errors(req, ws, db, deps, cors, deadlineAt);
    } catch (err) {
      deps.log({ msg: "mw-contact-import: erro", requestId, action, ...errorInfo(err) });
      return json({ error: "Não foi possível concluir a importação agora. Tente de novo." }, 500, cors);
    }
  };
}

async function preview(req: Request, ws: string, db: UserDb, deps: Deps, cors: Cors, deadlineAt: number): Promise<Response> {
  const form = await readForm(req, deadlineAt, deps.now);
  if (form === 413) return json({ error: "O arquivo passa de 10 MB." }, 413, cors);
  if (form === 408) return json({ error: SLOW }, 408, cors);
  const file = form?.get("file");
  const mappingText = form?.get("mapping") ?? null;
  const encodingText = form?.get("encoding") ?? null;
  if (
    !(file instanceof File) || (mappingText !== null && typeof mappingText !== "string") ||
    (encodingText !== null && !isEncoding(encodingText))
  ) {
    return json({ error: "Requisição inválida." }, 400, cors);
  }
  const bytes = new Uint8Array(await file.arrayBuffer());
  if (bytes.length > MAX_FILE_BYTES) return json({ error: "O arquivo passa de 10 MB." }, 413, cors);
  const encoding = isEncoding(encodingText) ? encodingText : detectEncoding(bytes);
  if (encoding === null) {
    return json(
      { error: "Não foi possível ler a codificação do arquivo. Salve como CSV UTF-8 e tente de novo." },
      400,
      cors,
    );
  }
  if (encoding === "ambiguous") return await ambiguous(bytes, cors);
  const sheet = checkSheet(await readSheet(decode(bytes, encoding)), cors);
  if (sheet instanceof Response) return sheet;
  if (mappingText === null) {
    return json({ headers: sheet.headers, total_rows: sheet.rows.length, sample: sheet.rows.slice(0, 5) }, 200, cors);
  }

  let mappingValue: unknown;
  try {
    mappingValue = JSON.parse(mappingText);
  } catch {
    mappingValue = null;
  }
  const mapping = parseMapping(mappingValue, sheet.headers.length);
  if (!mapping) return json({ error: "Escolha a coluna do e-mail e confira as outras colunas." }, 400, cors);
  const fieldTypes = await readFieldTypes(db, ws);
  if (mapping.fields.some((f) => !fieldTypes.has(f.key))) {
    return json({ error: "Campo personalizado não encontrado neste workspace." }, 400, cors);
  }
  // auditoria 15/11: a tag fixa da lista CSV da campanha é sempre nova; a que já existe (sem caixa, a comparação do
  // lote) recusa antes de gravar a importação
  if (mapping.fixed_tag) {
    const res = await db.rpc("contact_import_new_tags", { p_workspace_id: ws, p_tags: [mapping.fixed_tag] });
    if (res.error) return rpcError(res.error, cors);
    if (!Array.isArray(res.data)) throw new Error("contact_import_new_tags fora do formato");
    if (res.data.length === 0) return json({ error: FIXED_TAG_EXISTS }, 409, cors);
  }
  const rows = classify(sheet, mapping, fieldTypes);

  const created = await db.rpc("create_contact_import", {
    p_workspace_id: ws,
    p_file_name: file.name.trim().slice(0, 255) || "contatos.csv",
    p_file_sha256: await sha256Hex(bytes),
    p_file_size: bytes.length,
    p_total_rows: sheet.rows.length,
    p_mapping: mapping,
    p_encoding: encoding,
  });
  if (created.error) return rpcError(created.error, cors);
  if (typeof created.data !== "string" || !UUID_RE.test(created.data)) throw new Error("create_contact_import sem id");
  const importId = created.data;
  await deps.storage.upload(sourcePath(ws, importId), bytes, CSV_CONTENT_TYPE);

  const reasons = await resolveRows(db, ws, rows, cors);
  if (reasons instanceof Response) return reasons;
  const limited = await newTagsLimit(db, ws, rows, reasons, cors);
  if (limited instanceof Response) return limited;
  const rowWarnings = (r: ImportRow & { warnings: Warning[] }, i: number): Warning[] =>
    limited.has(i) && !r.warnings.includes("tags_limit") ? [...r.warnings, "tags_limit"] : r.warnings;
  const invalid = { email_invalid: 0, duplicate_in_file: 0, too_many_columns: 0, blocked: 0, phone_conflict: 0 };
  const warnings = { phone_invalid: 0, field_invalid: 0, name_invalid: 0, tag_invalid: 0, tags_limit: 0 };
  rows.forEach((r, i) => {
    const reason = reasons[i];
    if (reason) invalid[reason]++;
    else if ("warnings" in r) for (const w of rowWarnings(r, i)) warnings[w]++;
  });
  const sample = rows.slice(0, SAMPLE_SIZE).map((r, i) =>
    "issue" in r
      ? { line: i + 1, ignored: r.issue, email: sheet.rows[i][mapping.email] ?? "" }
      : {
        line: i + 1,
        ignored: reasons[i],
        email: r.email,
        name: r.name,
        phone: r.phone,
        tags: r.tags,
        fields: r.fields,
        warnings: rowWarnings(r, i),
      }
  );
  const ignored = Object.values(invalid).reduce((a, b) => a + b, 0);
  // B30: válidas com domínio reservado entram, mas a campanha pula: o total e as 10 primeiras (linha e e-mail)
  const reserved = rows.flatMap((r, i) =>
    "issue" in r || reasons[i] || !isReservedEmail(r.email) ? [] : [{ line: i + 1, email: r.email }]
  );
  return json({
    import_id: importId,
    headers: sheet.headers,
    total_rows: rows.length,
    valid: rows.length - ignored,
    invalid,
    warnings,
    sample,
    reserved_emails: { total: reserved.length, sample: reserved.slice(0, SAMPLE_SIZE) },
  }, 200, cors);
}

// planilha com linhas de contato, ou a resposta com o motivo
function checkSheet(sheet: Sheet | "too_many_rows" | null, cors: Cors): Sheet | Response {
  if (sheet === "too_many_rows") {
    return json({ error: "O arquivo passa de 50 mil linhas. Divida em arquivos menores." }, 413, cors);
  }
  if (!sheet) {
    return json({ error: "Não foi possível ler o arquivo. Salve a planilha como CSV e tente de novo." }, 400, cors);
  }
  if (sheet.rows.length === 0) return json({ error: "O arquivo não tem linhas de contato." }, 400, cors);
  return sheet;
}

// arquivo que não é UTF-8 e cabe no windows-1252: cabeçalho e 5 linhas lidos dos dois jeitos, sem gravar; a escolha
// volta no campo encoding
async function ambiguous(bytes: Uint8Array, cors: Cors): Promise<Response> {
  const samples: Record<string, { headers: string[]; sample: string[][] }> = {};
  for (const encoding of ENCODINGS) {
    const sheet = checkSheet(await readSheet(decode(bytes, encoding)), cors);
    if (sheet instanceof Response) return sheet;
    samples[encoding] = { headers: sheet.headers, sample: sheet.rows.slice(0, 5) };
  }
  return json({
    error: "Não deu para saber a codificação do arquivo. Escolha a amostra em que os acentos aparecem certos.",
    code: "ambiguous_encoding",
    samples,
  }, 422, cors);
}

type IgnoredReason = "email_invalid" | "duplicate_in_file" | "too_many_columns" | "blocked" | "phone_conflict";

// motivo de cada linha pela mesma resolução do lote, sem gravar: bloqueado e telefone de outro contato pelo banco
// (contact_import_preview); telefone que uma linha anterior do arquivo deixa num contato vira phone_conflict, como
// acontece no lote, que grava na ordem
async function resolveRows(
  db: UserDb,
  ws: string,
  rows: ImportRow[],
  cors: Cors,
): Promise<(IgnoredReason | null)[] | Response> {
  const reasons: (IgnoredReason | null)[] = rows.map((r) => "issue" in r ? r.issue : null);
  const valid = rows.flatMap((r, i) => "issue" in r ? [] : [{ i, email: r.email, phone: r.phone }]);
  const claimed = new Set<string>();
  for (let start = 0; start < valid.length; start += PREVIEW_CHUNK) {
    const chunk = valid.slice(start, start + PREVIEW_CHUNK);
    const res = await db.rpc("contact_import_preview", {
      p_workspace_id: ws,
      p_rows: chunk.map(({ email, phone }) => ({ email, phone })),
    });
    if (res.error) return rpcError(res.error, cors);
    const out = res.data;
    if (!Array.isArray(out) || out.length !== chunk.length) throw new Error("contact_import_preview fora do formato");
    chunk.forEach((row, k) => {
      const r: Record<string, unknown> = isObj(out[k]) ? out[k] : {};
      if (r.outcome === "blocked" || r.outcome === "phone_conflict") reasons[row.i] = r.outcome;
      else if (typeof r.key === "string" && claimed.has(r.key)) reasons[row.i] = "phone_conflict";
      else if (typeof r.claim === "string") claimed.add(r.claim);
    });
  }
  return reasons;
}

// linhas que ganham tags_limit pelo teto de tags novas da importação, como o lote, que grava na ordem: só linha não
// ignorada cria tag; tag que não existe no workspace (contact_import_new_tags, a comparação do lote) e que nenhuma linha
// anterior criou conta como nova; passado o teto, a linha fica sem ela e com o aviso
async function newTagsLimit(
  db: UserDb,
  ws: string,
  rows: ImportRow[],
  reasons: (IgnoredReason | null)[],
  cors: Cors,
): Promise<Set<number> | Response> {
  const applied = rows.flatMap((r, i) => "issue" in r || reasons[i] ? [] : [{ i, tags: r.tags }]);
  const distinct = [...new Set(applied.flatMap((r) => r.tags))];
  const fresh = new Set<string>();
  for (let start = 0; start < distinct.length; start += PREVIEW_CHUNK) {
    const res = await db.rpc("contact_import_new_tags", {
      p_workspace_id: ws,
      p_tags: distinct.slice(start, start + PREVIEW_CHUNK),
    });
    if (res.error) return rpcError(res.error, cors);
    if (!Array.isArray(res.data)) throw new Error("contact_import_new_tags fora do formato");
    for (const tag of res.data) if (typeof tag === "string") fresh.add(tag);
  }
  const created = new Set<string>();
  const limited = new Set<number>();
  for (const { i, tags } of applied) {
    for (const tag of tags) {
      const key = tag.toLowerCase();
      if (!fresh.has(tag) || created.has(key)) continue;
      if (created.size >= MAX_NEW_TAGS) limited.add(i);
      else created.add(key);
    }
  }
  return limited;
}

async function commit(req: Request, ws: string, db: UserDb, deps: Deps, cors: Cors, deadlineAt: number): Promise<Response> {
  const input = await readImportInput(req, deadlineAt, deps.now);
  if (input === 408) return json({ error: SLOW }, 408, cors);
  if (input === 413) return json({ error: TOO_LARGE }, 413, cors);
  if (!input) return json({ error: "Requisição inválida." }, 400, cors);
  const importId = input.import_id;

  let report = await readReport(db, ws, importId, cors);
  if (report instanceof Response) return report;
  if (report.status === "previewed") {
    const started = await db.rpc("start_contact_import", {
      p_import_id: importId,
      p_consent_source: typeof input.consent_source === "string" ? input.consent_source : null,
      p_consent_confirmed: input.consent_confirmed === true,
      p_terms_version: typeof input.consent_terms_version === "string" ? input.consent_terms_version : null,
      p_terms_sha256: typeof input.consent_terms_sha256 === "string" ? input.consent_terms_sha256 : null,
    });
    if (started.error) return rpcError(started.error, cors);
  }

  if (report.status !== "done") {
    const rows = await loadRows(db, deps, importId, report);
    const started = deps.now();
    let next = report.processed_rows + 1;
    while (next <= rows.length && deps.now() - started < deps.commitBudgetMs) {
      const res = await db.rpc("import_contacts_batch", {
        p_import_id: importId,
        p_first_line: next,
        p_rows: takeBatch(rows, next - 1),
      });
      if (res.error) return rpcError(res.error, cors);
      const done = isObj(res.data) ? res.data : null;
      const through = typeof done?.processed_through === "number" ? done.processed_through : null;
      if (through === null) throw new Error("import_contacts_batch sem processed_through");
      // outra chamada do mesmo commit andou na frente: segue dela; sem avanço, para aqui
      if (done?.applied !== true && through + 1 <= next) break;
      next = through + 1;
    }
    report = await readReport(db, ws, importId, cors);
    if (report instanceof Response) return report;
  }
  return json(publicReport(report), 200, cors);
}

// até 1.000 linhas e 1 MB de JSON a partir de from; a 1ª linha entra sempre
export function takeBatch(rows: ImportRow[], from: number): ImportRow[] {
  const batch: ImportRow[] = [];
  let bytes = 0;
  for (let i = from; i < rows.length && batch.length < BATCH_SIZE; i++) {
    const size = utf8.encode(JSON.stringify(rows[i])).length;
    if (batch.length > 0 && bytes + size > BATCH_BYTES) break;
    batch.push(rows[i]);
    bytes += size;
  }
  return batch;
}

async function errors(req: Request, ws: string, db: UserDb, deps: Deps, cors: Cors, deadlineAt: number): Promise<Response> {
  const input = await readImportInput(req, deadlineAt, deps.now);
  if (input === 408) return json({ error: SLOW }, 408, cors);
  if (input === 413) return json({ error: TOO_LARGE }, 413, cors);
  if (!input) return json({ error: "Requisição inválida." }, 400, cors);
  const report = await readReport(db, ws, input.import_id, cors);
  if (report instanceof Response) return report;

  const res = await db.rpc("contact_import_issue_lines", { p_import_id: input.import_id });
  if (res.error) return rpcError(res.error, cors);
  if (!Array.isArray(res.data)) throw new Error("contact_import_issue_lines sem lista");
  const issues = new Map<number, string[]>();
  for (const item of res.data) {
    if (!Array.isArray(item) || typeof item[0] !== "number" || typeof item[1] !== "string") continue;
    issues.set(item[0], [...(issues.get(item[0]) ?? []), item[1]]);
  }
  const sheet = await loadSheet(deps, ws, input.import_id, report);
  return new Response(errorsCsv(sheet, issues), {
    status: 200,
    headers: {
      ...cors,
      "content-type": "text/csv; charset=utf-8",
      "content-disposition": 'attachment; filename="erros-importacao.csv"',
    },
  });
}

// arquivo da importação no caminho do workspace canônico, conferido pelo sha256 gravado na prévia e lido na
// codificação gravada nela
async function loadSheet(deps: Deps, ws: string, importId: string, report: Report): Promise<Sheet> {
  const bytes = await deps.storage.download(sourcePath(ws, importId));
  if (!bytes || await sha256Hex(bytes) !== report.file_sha256) {
    throw new Error("arquivo da importação ausente ou diferente");
  }
  const sheet = await readSheet(decode(bytes, report.encoding));
  if (typeof sheet !== "object" || sheet === null || sheet.rows.length !== report.total_rows) {
    throw new Error("arquivo da importação ilegível");
  }
  return sheet;
}

async function loadRows(db: UserDb, deps: Deps, importId: string, report: Report): Promise<ImportRow[]> {
  const sheet = await loadSheet(deps, report.workspace_id, importId, report);
  const mapping = parseMapping(report.mapping, sheet.headers.length);
  if (!mapping) throw new Error("mapeamento da importação inválido");
  return classify(sheet, mapping, await readFieldTypes(db, report.workspace_id));
}

async function readFieldTypes(db: UserDb, workspaceId: string): Promise<Map<string, FieldType>> {
  const types = new Map<string, FieldType>();
  for (const f of await db.customFields(workspaceId)) {
    if (["text", "number", "date", "boolean"].includes(f.field_type)) types.set(f.key, f.field_type as FieldType);
  }
  return types;
}

// relatório da importação; de outro workspace que não o da chamada é "não encontrada"
async function readReport(db: UserDb, ws: string, importId: string, cors: Cors): Promise<Report | Response> {
  const res = await db.rpc("contact_import_report", { p_import_id: importId });
  if (res.error) return rpcError(res.error, cors);
  const r = isObj(res.data) ? res.data : null;
  if (
    !r || typeof r.workspace_id !== "string" || typeof r.status !== "string" || typeof r.file_sha256 !== "string" ||
    typeof r.total_rows !== "number" || typeof r.processed_rows !== "number" || !isEncoding(r.encoding)
  ) {
    throw new Error("contact_import_report fora do formato");
  }
  if (r.workspace_id !== ws) return json({ error: "Importação não encontrada." }, 404, cors);
  return r as Report;
}

// o que o front recebe: sem o mapeamento nem o sha256 do arquivo
function publicReport(report: Report): Record<string, unknown> {
  const { mapping: _mapping, file_sha256: _sha, ...rest } = report;
  return rest;
}

// o prazo do readJson conta desde a entrada do pedido; 408 e 413 dele não viram 400 (B5.3c3b)
async function readImportInput(
  req: Request,
  deadlineAt: number,
  now: () => number,
): Promise<(Record<string, unknown> & { import_id: string }) | null | 408 | 413> {
  const body = await readJson(req, Math.max(0, deadlineAt - now()));
  if (body.status === 408 || body.status === 413) return body.status;
  const input = body.status === 200 && isObj(body.value) ? body.value : null;
  if (!input || typeof input.import_id !== "string" || !UUID_RE.test(input.import_id)) return null;
  return { ...input, import_id: input.import_id };
}

// erros com texto para o usuário escrito nas RPCs; o resto vira 500 sem detalhe

// B5.3c3b (revisão do bd3bd7d): do erro do banco só chega ao usuário texto nosso, de uma lista fechada por código (os
// raise das RPCs desta Edge: contact_import_access, create_contact_import, contact_import_preview,
// contact_import_new_tags, start_contact_import com contact_import_workspace e import_contacts_batch, migrations
// 20261003120000 a 20261004210000); qualquer outro texto (ex.: "permission denied for table manywolf.x" do PostgREST)
// vira o texto fixo do código
export const DB_TEXTS: Record<string, string[]> = {
  P0002: ["Workspace não encontrado.", "Importação não encontrada."],
  "42501": ["Seu papel neste workspace não permite importar contatos."],
  "22023": [
    "O arquivo precisa ser um CSV de até 10 MB.", "O arquivo precisa ter de 1 a 50 mil linhas de contato.",
    "Escolha a coluna do e-mail.", "Escolha a codificação do arquivo.", "Não foi possível conferir a prévia.",
    "Informe de onde vieram os contatos (de 3 a 200 caracteres).",
    "Confirme que os contatos autorizaram receber seus e-mails.",
    "O texto de consentimento mudou. Recarregue a página e confirme de novo.",
    "Não foi possível ler o lote da importação.", "Confirme a origem dos contatos antes de importar.",
  ],
};

function rpcError(error: DbError, cors: Cors): Response {
  const code = error.code;
  const message = error.message;
  const ours = (fixed: string) => (code && DB_TEXTS[code]?.includes(message) ? message : fixed);
  if (code === "P0002") return json({ error: ours("Não encontrado.") }, 404, cors);
  if (code === "42501") return json({ error: ours("Você não tem permissão para isso.") }, 403, cors);
  if (code === "22023") return json({ error: ours("Dados inválidos.") }, 400, cors);
  throw error;
}

// Corpo do formulário até MAX_FORM_BYTES (pelo Content-Length e pelo tamanho lido), com prazo ABSOLUTO (deadlineAt,
// desde a entrada do pedido) para a leitura inteira. Acima do teto, lê até o fim descartando os bytes (nada fica em
// memória), sem teto de bytes, antes do 413 (L.41): no ar (diagnóstico de 09/10, prova-b5-3c.ts --diagnostico),
// responder antes de ler o corpo inteiro, mesmo cancelando, deixava a resposta presa até ~160 s e o cliente recebia
// 504, e um teto de bytes cancela acima dele e trava do mesmo jeito (B5.3c2). Prazo estourado (corpo lento ou que não
// termina, de qualquer tamanho): responde na hora, 413 se já passou do teto, senão 408, e dispara o cancel sem esperar
// por ele, que pode nunca resolver (B5.3c3; a regra do readJson do _shared, af40407). Sem Promise.race por leitura
// (achado da pasta do Instagram: a corrida contra um prazo que vive o pedido inteiro segura cada pedaço lido na memória
// até o fim): o timer só marca expirou e cancela, o cancel solta a leitura parada, e o laço confere o prazo depois de
// cada leitura; pedaço acima do teto não é guardado
async function readForm(req: Request, deadlineAt: number, now: () => number): Promise<FormData | 408 | 413 | null> {
  let over = Number(req.headers.get("content-length") ?? 0) > MAX_FORM_BYTES;
  if (!req.body) return over ? 413 : null;
  const reader = req.body.getReader();
  const chunks: Uint8Array<ArrayBuffer>[] = [];
  let size = 0;
  let expired = false;
  const expire = () => {
    expired = true;
    reader.cancel().catch(() => {});
  };
  const timer = setTimeout(expire, Math.max(0, deadlineAt - now()));
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (!expired && now() >= deadlineAt) expire();
      if (expired) return over ? 413 : 408;
      if (done) break;
      size += value.byteLength;
      if (size > MAX_FORM_BYTES) over = true;
      // acima do teto só conta e descarta
      if (!over) chunks.push(value);
    }
  } catch {
    // corpo quebrado no meio da leitura
    return over ? 413 : null;
  } finally {
    clearTimeout(timer);
  }
  if (over) return 413;
  try {
    return await new Response(new Blob(chunks), {
      headers: { "content-type": req.headers.get("content-type") ?? "" },
    }).formData();
  } catch {
    return null;
  }
}
