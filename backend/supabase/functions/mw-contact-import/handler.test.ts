import { assertEquals } from "jsr:@std/assert@1";
import {
  BATCH_BYTES,
  BATCH_SIZE,
  createHandler,
  CSV_CONTENT_TYPE,
  DB_TEXTS,
  type DbError,
  BODY_DEADLINE_MS,
  MAX_FORM_BYTES,
  takeBatch,
  type UserDb,
} from "./handler.ts";
import { type ImportRow, sha256Hex } from "./csv.ts";

const WS = "11111111-1111-4111-8111-11111111abcd";
const IMPORT = "22222222-2222-4222-8222-222222222222";

type Call = { fn: string; args: Record<string, unknown> };
type Upload = { path: string; bytes: Uint8Array; contentType: string };

const enc = (s: string) => new TextEncoder().encode(s);
// windows-1252 só com os caracteres usados aqui (ç, ã, é, Â, ©)
function cp1252(s: string): Uint8Array<ArrayBuffer> {
  const map: Record<string, number> = { "ç": 0xe7, "ã": 0xe3, "é": 0xe9, "Â": 0xc2, "©": 0xa9 };
  return new Uint8Array([...s].map((c) => map[c] ?? c.charCodeAt(0)));
}
const CSV = "email;nome;fone\n" +
  "Ana@X.com;Ana;(81) 8765-4321\n" +
  "nao-e-email;Bia;\n" +
  "ana@x.com;Ana 2;\n" +
  "bloq@x.com;Bloq;\n" +
  "caio@x.com;=1+1;123\n";
const MAPPING = { email: 0, name: 1, phone: 2 };
const emails = (n: number) => "email\n" + Array.from({ length: n }, (_, i) => `c${i}@x.com`).join("\n") + "\n";
const ROLE_ERROR = { code: "42501", message: "Seu papel neste workspace não permite importar contatos." };
const NOT_MEMBER = { code: "P0002", message: "Workspace não encontrado." };

// chave do telefone como manywolf.phone_match_key
const phoneKey = (p: string) => /^\+55[1-9][1-9]9[6-9][0-9]{7}$/.test(p) ? p.slice(0, 5) + p.slice(6) : p;

// banco em memória com uma importação; o arquivo guardado (stored) define o total e o sha256 como a prévia gravou, e a
// codificação é a que a prévia mandou (utf-8 sem prévia); o lote confere a linha inicial como a RPC; a prévia devolve
// blocked para bloq@x.com e conflito para os telefones de dbConflicts, create para o resto; tag nova é a que não está
// em existingTags, sem caixa
async function setup(opts: {
  errors?: Record<string, DbError>;
  stored?: string | Uint8Array<ArrayBuffer>;
  file?: string;
  status?: string;
  budgetMs?: number;
  issues?: [number, string][];
  mapping?: Record<string, unknown>;
  reportWorkspace?: string;
  dbConflicts?: string[];
  existingTags?: string[];
  // relógio da drenagem (o padrão só anda nos lotes do commit)
  now?: () => number;
} = {}) {
  const calls: Call[] = [];
  const uploads: Upload[] = [];
  const downloads: string[] = [];
  const logs: Record<string, unknown>[] = [];
  const stored = opts.stored instanceof Uint8Array ? opts.stored : enc(opts.stored ?? CSV);
  const state = {
    status: opts.status ?? "previewed",
    processed: 0,
    total: new TextDecoder("windows-1252").decode(stored).trim().split("\n").length - 1,
    sha: await sha256Hex(stored),
    encoding: "utf-8",
  };
  let clock = 0;
  let fieldReads = 0;
  const db: UserDb = {
    userId: () => Promise.resolve("user-1"),
    customFields: () => {
      fieldReads++;
      return Promise.resolve([]);
    },
    rpc(fn, args) {
      calls.push({ fn, args });
      const error = opts.errors?.[fn];
      if (error) return Promise.resolve({ data: null, error });
      // o banco devolve o uuid canônico (minúsculas)
      if (fn === "contact_import_access") {
        return Promise.resolve({ data: String(args.p_workspace_id).toLowerCase(), error: null });
      }
      if (fn === "create_contact_import") {
        state.encoding = String(args.p_encoding);
        return Promise.resolve({ data: IMPORT, error: null });
      }
      if (fn === "contact_import_new_tags") {
        const existing = (opts.existingTags ?? []).map((t) => t.toLowerCase());
        const tags = args.p_tags as string[];
        return Promise.resolve({ data: tags.filter((t) => !existing.includes(t.toLowerCase())), error: null });
      }
      if (fn === "contact_import_preview") {
        const rows = args.p_rows as { email: string; phone: string | null }[];
        return Promise.resolve({
          data: rows.map((r) => {
            const key = r.phone ? phoneKey(r.phone) : null;
            if (r.email === "bloq@x.com") return { outcome: "blocked", key, claim: null };
            if (key && opts.dbConflicts?.includes(key)) return { outcome: "phone_conflict", key, claim: null };
            return { outcome: "create", key, claim: key };
          }),
          error: null,
        });
      }
      if (fn === "contact_import_report") {
        return Promise.resolve({
          data: {
            id: IMPORT,
            workspace_id: opts.reportWorkspace ?? WS,
            status: state.status,
            file_sha256: state.sha,
            total_rows: state.total,
            processed_rows: state.processed,
            created: 1,
            mapping: opts.mapping ?? MAPPING,
            encoding: state.encoding,
          },
          error: null,
        });
      }
      if (fn === "start_contact_import") {
        state.status = "running";
        return Promise.resolve({ data: "running", error: null });
      }
      if (fn === "import_contacts_batch") {
        clock += 10;
        if (args.p_first_line !== state.processed + 1) {
          return Promise.resolve({ data: { applied: false, processed_through: state.processed }, error: null });
        }
        state.processed += (args.p_rows as unknown[]).length;
        if (state.processed === state.total) state.status = "done";
        return Promise.resolve({ data: { applied: true, processed_through: state.processed }, error: null });
      }
      if (fn === "contact_import_issue_lines") return Promise.resolve({ data: opts.issues ?? [], error: null });
      return Promise.resolve({ data: null, error: { code: "XX000", message: "rpc desconhecida" } });
    },
  };
  const handler = createHandler({
    forUser: () => db,
    storage: {
      upload(path, bytes, contentType) {
        uploads.push({ path, bytes, contentType });
        return Promise.resolve();
      },
      download(path) {
        downloads.push(path);
        return Promise.resolve(opts.file === undefined ? stored : enc(opts.file));
      },
    },
    commitBudgetMs: opts.budgetMs ?? 60_000,
    now: opts.now ?? (() => clock),
    log: (entry) => logs.push(entry),
  });
  return { handler, calls, uploads, downloads, logs, fieldReads: () => fieldReads };
}

const url = (action: string, ws: string | null = WS) =>
  `http://local/mw-contact-import/${action}${ws === null ? "" : `?workspace_id=${ws}`}`;

function form(fields: Record<string, string | Blob>, ws: string | null = WS): Request {
  const fd = new FormData();
  for (const [k, v] of Object.entries(fields)) fd.append(k, v);
  return new Request(url("preview", ws), { method: "POST", headers: { authorization: "Bearer jwt" }, body: fd });
}

function post(action: string, body: unknown, ws: string | null = WS): Request {
  return new Request(url(action, ws), {
    method: "POST",
    headers: { authorization: "Bearer jwt", "content-type": "application/json" },
    body: JSON.stringify(body),
  });
}

const csvFile = (text: string | Uint8Array<ArrayBuffer> = CSV) =>
  new File([text], "lista.csv", { type: "application/vnd.ms-excel" });
const TERMS_SHA = "a".repeat(64);
const consent = {
  import_id: IMPORT,
  consent_source: "Loja",
  consent_confirmed: true,
  consent_terms_version: "v1",
  consent_terms_sha256: TERMS_SHA,
};

Deno.test("sem Authorization: 401; ação desconhecida: 404; GET: 405; sem workspace_id: 400 sem RPC", async () => {
  const { handler, calls } = await setup();
  assertEquals((await handler(new Request(url("preview"), { method: "POST" }))).status, 401);
  assertEquals((await handler(post("outra", {}))).status, 404);
  assertEquals((await handler(new Request(url("preview")))).status, 405);
  assertEquals((await handler(post("commit", { import_id: IMPORT }, null))).status, 400);
  assertEquals((await handler(post("commit", { import_id: IMPORT }, "x"))).status, 400);
  assertEquals(calls.length, 0);
});

Deno.test("agent, viewer e não-membro sem mapping: recusa antes de ler o corpo, sem parser e sem amostra", async () => {
  for (const [error, status] of [[ROLE_ERROR, 403], [ROLE_ERROR, 403], [NOT_MEMBER, 404]] as const) {
    const { handler, calls, uploads, fieldReads } = await setup({ errors: { contact_import_access: error } });
    // highWaterMark 0: o fluxo só é puxado quando alguém lê o corpo
    let pulled = false;
    const body = new ReadableStream<Uint8Array>({
      pull(controller) {
        pulled = true;
        controller.enqueue(enc(CSV));
        controller.close();
      },
    }, { highWaterMark: 0 });
    const res = await handler(
      new Request(url("preview"), { method: "POST", headers: { authorization: "Bearer jwt" }, body }),
    );
    const out = await res.json();
    assertEquals(res.status, status);
    assertEquals(out, { error: error.message });
    assertEquals(pulled, false);
    assertEquals(calls.map((c) => c.fn), ["contact_import_access"]);
    assertEquals(uploads.length + fieldReads(), 0);
  }
});

Deno.test("preview sem mapeamento (editor): cabeçalhos e 5 linhas, sem gravar nada", async () => {
  const { handler, calls, uploads } = await setup();
  const res = await handler(form({ file: csvFile() }));
  const body = await res.json();
  assertEquals(res.status, 200);
  assertEquals(body.headers, ["email", "nome", "fone"]);
  assertEquals(body.total_rows, 5);
  assertEquals(body.sample.length, 5);
  assertEquals(calls.map((c) => c.fn), ["contact_import_access"]);
  assertEquals(uploads.length, 0);
});

Deno.test("preview com mapeamento: importação criada, arquivo original como text/csv, contagem por motivo", async () => {
  const { handler, calls, uploads } = await setup();
  const res = await handler(form({ file: csvFile(), mapping: JSON.stringify(MAPPING) }));
  const body = await res.json();
  assertEquals(res.status, 200);
  assertEquals(body.import_id, IMPORT);
  assertEquals(body.total_rows, 5);
  assertEquals(body.valid, 2);
  assertEquals(body.invalid, {
    email_invalid: 1,
    duplicate_in_file: 1,
    too_many_columns: 0,
    blocked: 1,
    phone_conflict: 0,
  });
  assertEquals(body.warnings, { phone_invalid: 1, field_invalid: 0, name_invalid: 0, tag_invalid: 0, tags_limit: 0 });
  assertEquals(body.sample[0], {
    line: 1,
    ignored: null,
    email: "ana@x.com",
    name: "Ana",
    phone: "+5581987654321",
    tags: [],
    fields: {},
    warnings: [],
  });
  assertEquals(body.sample[1], { line: 2, ignored: "email_invalid", email: "nao-e-email" });
  assertEquals(body.sample[3].ignored, "blocked");

  const create = calls.find((c) => c.fn === "create_contact_import")!;
  assertEquals(create.args, {
    p_workspace_id: WS,
    p_file_name: "lista.csv",
    p_file_sha256: await sha256Hex(enc(CSV)),
    p_file_size: enc(CSV).length,
    p_total_rows: 5,
    p_mapping: { email: 0, name: 1, phone: 2, tags: [], fields: [] },
    p_encoding: "utf-8",
  });
  // o tipo do navegador (application/vnd.ms-excel) não chega ao bucket
  assertEquals(uploads.length, 1);
  assertEquals(uploads[0].path, `${WS}/${IMPORT}/source.csv`);
  assertEquals(uploads[0].contentType, CSV_CONTENT_TYPE);
  assertEquals(CSV_CONTENT_TYPE, "text/csv");
  assertEquals(uploads[0].bytes, enc(CSV));
  assertEquals(calls.find((c) => c.fn === "contact_import_preview")!.args, {
    p_workspace_id: WS,
    p_rows: [
      { email: "ana@x.com", phone: "+5581987654321" },
      { email: "bloq@x.com", phone: null },
      { email: "caio@x.com", phone: null },
    ],
  });
});

Deno.test("B28 preview com a tag fixa: guardada no mapeamento da importação, em toda linha válida e conferida como nova", async () => {
  const { handler, calls } = await setup();
  const res = await handler(form({ file: csvFile(), mapping: JSON.stringify({ ...MAPPING, fixed_tag: "lista-bf-2026-11-14" }) }));
  const body = await res.json();
  assertEquals(res.status, 200);
  assertEquals((calls.find((c) => c.fn === "create_contact_import")!.args.p_mapping as Record<string, unknown>).fixed_tag,
    "lista-bf-2026-11-14");
  assertEquals(body.sample[0].tags, ["lista-bf-2026-11-14"]);
  const sent = calls.filter((c) => c.fn === "contact_import_new_tags").flatMap((c) => c.args.p_tags as string[]);
  assertEquals(sent.includes("lista-bf-2026-11-14"), true);
  // tag fixa inválida: o mapeamento é recusado, nada é gravado
  const bad = await setup();
  const r2 = await bad.handler(form({ file: csvFile(), mapping: JSON.stringify({ ...MAPPING, fixed_tag: "a,b" }) }));
  assertEquals(r2.status, 400);
  assertEquals(bad.calls.some((c) => c.fn === "create_contact_import"), false);
});

Deno.test("auditoria 15/11: tag fixa que já existe (sem caixa) recusa com 409 antes de gravar; nova segue", async () => {
  const { handler, calls, uploads } = await setup({ existingTags: ["Lista-BF-2026-11-14-10-30"] });
  const res = await handler(form({ file: csvFile(), mapping: JSON.stringify({ ...MAPPING, fixed_tag: "lista-bf-2026-11-14-10-30" }) }));
  assertEquals(res.status, 409);
  assertEquals((await res.json()).error, "Já existe uma lista com esse nome.");
  assertEquals(calls.some((c) => c.fn === "create_contact_import"), false);
  assertEquals(uploads.length, 0);
  const ok = await setup({ existingTags: ["Lista-BF-2026-11-14-10-30"] });
  const r2 = await ok.handler(form({ file: csvFile(), mapping: JSON.stringify({ ...MAPPING, fixed_tag: "lista-bf-2026-11-14-10-31" }) }));
  assertEquals(r2.status, 200);
  // sem tag fixa, a tag que já existe não muda nada
  const plain = await setup({ existingTags: ["lista-bf-2026-11-14-10-30"] });
  assertEquals((await plain.handler(form({ file: csvFile(), mapping: JSON.stringify(MAPPING) }))).status, 200);
});

Deno.test("B30 preview: e-mail de domínio reservado entra, mas é avisado (total e as linhas); ignorado e bloqueado não contam", async () => {
  const { handler } = await setup({ dbConflicts: ["+558134567890"] });
  const text = "email;nome;fone\n" +
    "ok@x.com;Ok;\n" +
    "teste1@example.com;T1;\n" +
    "bloq@x.com;Bloq;\n" +
    "nao-e-email;N;\n" +
    "T2@Sub.Example.ORG;T2;\n" +
    "t3@loja.test;T3;\n" +
    "conflito@example.net;C;(81) 3456-7890\n";
  const res = await handler(form({ file: csvFile(text), mapping: JSON.stringify({ email: 0, name: 1, phone: 2 }) }));
  const body = await res.json();
  assertEquals(res.status, 200);
  assertEquals([body.valid, body.invalid.phone_conflict], [4, 1]);
  assertEquals(body.reserved_emails, {
    total: 3,
    sample: [
      { line: 2, email: "teste1@example.com" },
      { line: 5, email: "t2@sub.example.org" },
      { line: 6, email: "t3@loja.test" },
    ],
  });
  const plain = await (await (await setup()).handler(form({ file: csvFile(), mapping: JSON.stringify(MAPPING) }))).json();
  assertEquals(plain.reserved_emails, { total: 0, sample: [] });
});

Deno.test("preview: telefone de outro contato pelo banco e o mesmo telefone mais adiante no arquivo viram conflito", async () => {
  const text = "email;fone\n" +
    "a@x.com;(81) 3456-7890\n" + // conflito no banco (contato com outro e-mail)
    "b@x.com;(81) 97777-1111\n" + // cria e deixa o telefone
    "c@x.com;81 7777-1111\n" + // mesmo celular sem o 9: conflito pela linha anterior
    "d@x.com;(81) 98888-2222\n" +
    "e@x.com;x;sobrando\n"; // mais colunas que o cabeçalho
  const { handler } = await setup({ dbConflicts: ["+558134567890"] });
  const res = await handler(form({ file: csvFile(text), mapping: JSON.stringify({ email: 0, phone: 1 }) }));
  const body = await res.json();
  assertEquals(body.valid, 2);
  assertEquals(body.invalid.phone_conflict, 2);
  assertEquals(body.invalid.too_many_columns, 1);
  assertEquals(body.sample.map((s: { ignored: string | null }) => s.ignored), [
    "phone_conflict",
    null,
    "phone_conflict",
    null,
    "too_many_columns",
  ]);
});

Deno.test("preview sem encoding de arquivo que não é UTF-8 (caso do Codex): 422 com 5 linhas dos dois jeitos, sem gravar", async () => {
  const text = "email;nome\n" + Array.from({ length: 7 }, (_, i) => `c${i}@x.com;Â© é ${i}`).join("\n") + "\n";
  for (const mapping of [null, JSON.stringify({ email: 0, name: 1 })]) {
    const { handler, calls, uploads } = await setup();
    const file = csvFile(cp1252(text));
    const res = await handler(form(mapping === null ? { file } : { file, mapping }));
    const body = await res.json();
    assertEquals(res.status, 422);
    assertEquals(body.code, "ambiguous_encoding");
    assertEquals(body.samples["windows-1252"].headers, ["email", "nome"]);
    assertEquals(body.samples["windows-1252"].sample.length, 5);
    assertEquals(body.samples["windows-1252"].sample[0], ["c0@x.com", "Â© é 0"]);
    assertEquals(body.samples["utf-8"].sample.length, 5);
    assertEquals(body.samples["utf-8"].sample[0], ["c0@x.com", "© � 0"]);
    assertEquals(calls.map((c) => c.fn), ["contact_import_access"]);
    assertEquals(uploads.length, 0);
  }
});

Deno.test("preview: UTF-8 puro sem escolha; windows-1252 puro lido certo com a escolha; encoding fora da lista 400", async () => {
  const { handler, calls } = await setup();
  const utf = await handler(form({ file: csvFile("email;nome\na@x.com;Conceição\n"), mapping: '{"email":0,"name":1}' }));
  assertEquals(utf.status, 200);
  assertEquals((await utf.json()).sample[0].name, "Conceição");
  assertEquals(calls.find((c) => c.fn === "create_contact_import")!.args.p_encoding, "utf-8");
  const pure = cp1252("email;nome\na@x.com;Conceição\n");
  assertEquals((await handler(form({ file: csvFile(pure) }))).status, 422);
  const chosen = await handler(form({ file: csvFile(pure), encoding: "windows-1252" }));
  assertEquals(chosen.status, 200);
  assertEquals((await chosen.json()).sample, [["a@x.com", "Conceição"]]);
  assertEquals((await handler(form({ file: csvFile(pure), encoding: "latin1" }))).status, 400);
});

Deno.test("escolha explícita respeitada no commit e no CSV de erros, gravada na importação", async () => {
  for (const [encoding, name] of [["windows-1252", "Â© é"], ["utf-8", "© �"]] as const) {
    const stored = cp1252("email;nome\na@x.com;Â© é\nnao-e-email;Â© é\n");
    const { handler, calls } = await setup({ stored, mapping: { email: 0, name: 1 }, issues: [[2, "email_invalid"]] });
    const pre = await handler(form({ file: csvFile(stored), mapping: '{"email":0,"name":1}', encoding }));
    assertEquals(pre.status, 200);
    assertEquals(calls.find((c) => c.fn === "create_contact_import")!.args.p_encoding, encoding);
    assertEquals((await handler(post("commit", consent))).status, 200);
    const batch = calls.find((c) => c.fn === "import_contacts_batch")!;
    assertEquals((batch.args.p_rows as { name?: string }[])[0].name, name, encoding);
    const errs = await handler(post("errors", { import_id: IMPORT }));
    assertEquals(await errs.text(), `﻿motivo;email;nome\r\nE-mail inválido;nao-e-email;${name}\r\n`, encoding);
  }
});

Deno.test("preview: limite de 50 tags novas por importação na ordem, como o lote; linha ignorada não cria tag", async () => {
  const tags = (from: number, to: number) =>
    Array.from({ length: to - from + 1 }, (_, k) => `n${String(from + k).padStart(2, "0")}`).join(",");
  const text = "email;tags\n" +
    `a@x.com;${tags(1, 30)},VIP\n` + // 30 novas
    "bloq@x.com;n90\n" + // bloqueado: não cria
    `b@x.com;${tags(31, 55)},Clientes\n` + // 20 cabem (50); n51 a n55 passam do teto
    "c@x.com;N10,n56\n" + // N10 a 1ª linha já criou; n56 passa do teto
    "d@x.com;vip,n01\n"; // existente e já criada: sem aviso
  const { handler, calls } = await setup({ existingTags: ["VIP", "Clientes"] });
  const res = await handler(form({ file: csvFile(text), mapping: JSON.stringify({ email: 0, tags: [1] }) }));
  const body = await res.json();
  assertEquals(res.status, 200);
  assertEquals(body.warnings.tags_limit, 2);
  assertEquals(body.sample.map((s: { warnings: string[] }) => s.warnings), [[], [], ["tags_limit"], ["tags_limit"], []]);
  const sent = calls.filter((c) => c.fn === "contact_import_new_tags").flatMap((c) => c.args.p_tags as string[]);
  assertEquals(sent.includes("n90"), false);
  assertEquals(sent.length, new Set(sent).size);
});

Deno.test("preview: byte fora do windows-1252 400; 60 mil linhas 413; papel recusado na criação 403 sem arquivo", async () => {
  const s1 = await setup();
  const r1 = await s1.handler(form({ file: csvFile(new Uint8Array([...enc("email\na@x.com;Jos"), 0x81, 0x0a])) }));
  assertEquals(r1.status, 400);
  assertEquals(
    (await r1.json()).error,
    "Não foi possível ler a codificação do arquivo. Salve como CSV UTF-8 e tente de novo.",
  );
  const r2 = await s1.handler(form({ file: csvFile("e\n" + "a\n".repeat(60_000)) }));
  assertEquals(r2.status, 413);

  const s2 = await setup({ errors: { create_contact_import: ROLE_ERROR } });
  const r3 = await s2.handler(form({ file: csvFile(), mapping: JSON.stringify(MAPPING) }));
  assertEquals(r3.status, 403);
  assertEquals(s2.uploads.length, 0);
});

// corpo em stream de `total` bytes (Infinity: nunca acaba), em pedaços de 64 KiB, contando o que foi lido
function streamBody(total: number) {
  const stats = { read: 0, ended: false, canceled: false };
  const body = new ReadableStream<Uint8Array>({
    pull(controller) {
      if (stats.read >= total) {
        stats.ended = true;
        return controller.close();
      }
      const size = Math.min(65_536, total - stats.read);
      stats.read += size;
      controller.enqueue(new Uint8Array(size));
    },
    cancel() {
      stats.canceled = true;
    },
  });
  return { body, stats };
}

function previewStream(body: ReadableStream<Uint8Array>, contentLength: string | null): Request {
  const headers: Record<string, string> = { authorization: "Bearer jwt", "content-type": "multipart/form-data; boundary=x" };
  if (contentLength !== null) headers["content-length"] = contentLength;
  return new Request(url("preview"), { method: "POST", headers, body });
}

// L.41, diagnóstico de 09/10: responder antes de ler o corpo até o fim deixava o cliente em 504 por ~160 s, mesmo com
// cancel; o corpo recusado é drenado até o fim (com e sem Content-Length) e só então sai o 413
Deno.test("preview: limite + 1 recusado lido até o fim (com e sem Content-Length), 413, sem arquivo nem importação", async () => {
  for (const contentLength of [String(MAX_FORM_BYTES + 1), null]) {
    const { handler, calls, uploads } = await setup();
    const { body, stats } = streamBody(MAX_FORM_BYTES + 1);
    const res = await handler(previewStream(body, contentLength));
    assertEquals([res.status, await res.json()], [413, { error: "O arquivo passa de 10 MB." }], `Content-Length ${contentLength}`);
    assertEquals([stats.read, stats.ended, stats.canceled], [MAX_FORM_BYTES + 1, true, false], `Content-Length ${contentLength}`);
    assertEquals(calls.map((c) => c.fn).filter((fn) => fn !== "contact_import_access"), []);
    assertEquals(uploads.length, 0);
  }
});

// B5.3c2 (BUG do Codex): sem teto de bytes (o limite + 10 MB é lido até o fim, sem cancel); o teto é de 60 s, com o
// relógio injetado: corpo que não acaba e leitura parada são cancelados
Deno.test("preview: limite + 10 MB lido até o fim, sem cancel; teto de 60 s cancela corpo sem fim e leitura parada", async () => {
  for (const contentLength of [String(MAX_FORM_BYTES + 10_485_760), null]) {
    const { handler, calls, uploads } = await setup();
    const { body, stats } = streamBody(MAX_FORM_BYTES + 10_485_760);
    const res = await handler(previewStream(body, contentLength));
    assertEquals([res.status, await res.json()], [413, { error: "O arquivo passa de 10 MB." }], `Content-Length ${contentLength}`);
    assertEquals([stats.read, stats.ended, stats.canceled], [MAX_FORM_BYTES + 10_485_760, true, false]);
    assertEquals(calls.map((c) => c.fn).filter((fn) => fn !== "contact_import_access"), []);
    assertEquals(uploads.length, 0);
  }
  // B5.3c3: com Content-Length acima do teto, o prazo estourado é 413; sem ele, os ~60 pedaços lidos não passam do
  // teto e é 408
  for (const [contentLength, status] of [["1000000000", 413], [null, 408]] as const) {
    // relógio que anda 1 s a cada consulta: passa dos 60 s depois de umas 60 leituras
    let clock = 0;
    const { handler } = await setup({ now: () => (clock += 1_000) });
    const { body, stats } = streamBody(Infinity);
    const res = await handler(previewStream(body, contentLength));
    assertEquals(res.status, status, `Content-Length ${contentLength}`);
    assertEquals(stats.canceled, true, `Content-Length ${contentLength}: corpo sem fim não foi cancelado`);
    assertEquals(stats.read <= MAX_FORM_BYTES + (BODY_DEADLINE_MS / 1_000 + 3) * 65_536, true, `lidos ${stats.read} B`);
  }
  // leitura que não volta: o relógio já está a 10 ms do teto e o timer de verdade corta a leitura
  let first = true;
  const { handler } = await setup({ now: () => (first ? (first = false, 0) : BODY_DEADLINE_MS - 10) });
  let canceled = false;
  const stalled = new ReadableStream<Uint8Array>({
    pull: () => new Promise<void>(() => {}),
    cancel() {
      canceled = true;
    },
  });
  assertEquals((await handler(previewStream(stalled, "20000000"))).status, 413);
  assertEquals(canceled, true, "leitura parada não foi cancelada");
});

// B5.3c3 (achado da pasta do Instagram: Promise.race por leitura contra o prazo segurava cada pedaço até o fim, 200 MB
// drenados = 206 MB): 100 MB recusados, em pedaços de 64 KB, drenados com a memória viva (heap + external) crescendo
// menos de 20 MB. Roda num processo com --expose-gc, que coleta antes de cada medida: sem isso o lixo ainda não
// coletado aparece como memória
Deno.test("preview: 100 MB recusados drenados em pedaços de 64 KB com a memória viva crescendo menos de 20 MB", async () => {
  const code = `
    const { createHandler } = await import(${JSON.stringify(new URL("./handler.ts", import.meta.url).href)});
    const WS = ${JSON.stringify(WS)};
    const TOTAL = 100 * 1024 * 1024;
    const live = () => { const m = Deno.memoryUsage(); return m.heapUsed + m.external; };
    gc();
    const base = live();
    let peak = 0;
    let read = 0;
    const body = new ReadableStream({
      pull(c) {
        if (read >= TOTAL) return c.close();
        read += 65536;
        if (read % (65536 * 32) === 0) { gc(); peak = Math.max(peak, live() - base); }
        c.enqueue(new Uint8Array(65536));
      },
    });
    const handler = createHandler({
      forUser: () => ({ userId: async () => "u", customFields: async () => [], rpc: async () => ({ data: WS, error: null }) }),
      storage: { upload: async () => { throw new Error("upload"); }, download: async () => null },
      commitBudgetMs: 1000,
      now: () => Date.now(),
      log: () => {},
    });
    const res = await handler(new Request("http://local/mw-contact-import/preview?workspace_id=" + WS, {
      method: "POST", headers: { authorization: "Bearer j", "content-type": "multipart/form-data; boundary=x" }, body,
    }));
    console.log(JSON.stringify({ status: res.status, read, peakMb: peak / 1048576 }));
  `;
  const out = await new Deno.Command(Deno.execPath(), { args: ["eval", "--v8-flags=--expose-gc", code], stdout: "piped", stderr: "piped" })
    .output();
  assertEquals(out.success, true, new TextDecoder().decode(out.stderr));
  const r = JSON.parse(new TextDecoder().decode(out.stdout).trim().split("\n").pop()!);
  assertEquals([r.status, r.read], [413, 100 * 1024 * 1024]);
  assertEquals(r.peakMb < 20, true, `memória viva cresceu ${r.peakMb.toFixed(1)} MB`);
});

// B5.3c3: prazo ABSOLUTO desde a entrada; abaixo do teto, prazo estourado é 408 "A requisição demorou demais.", sem
// esperar o cancel; no commit e no errors, o 408 do readJson do _shared não vira 400
Deno.test("preview, commit e errors: leitura parada vira 408 sem esperar o cancel; o prazo conta desde a entrada", async () => {
  const stalledBody = () => {
    const state = { canceled: false };
    const body = new ReadableStream<Uint8Array>({
      pull: () => new Promise<void>(() => {}),
      // cancel que nunca resolve: a resposta não pode esperar por ele
      cancel() {
        state.canceled = true;
        return new Promise<void>(() => {});
      },
    });
    return { body, state };
  };
  for (const action of ["preview", "commit", "errors"]) {
    // a 1ª consulta ao relógio é a entrada; as seguintes já estão no fim do prazo
    let first = true;
    const { handler, calls, uploads } = await setup({ now: () => (first ? (first = false, 0) : BODY_DEADLINE_MS) });
    const { body, state } = stalledBody();
    const type = action === "preview" ? "multipart/form-data; boundary=x" : "application/json";
    const res = await handler(new Request(url(action), { method: "POST", headers: { authorization: "Bearer jwt", "content-type": type }, body }));
    assertEquals([res.status, await res.json()], [408, { error: "A requisição demorou demais." }], action);
    assertEquals(state.canceled, true, `${action}: leitura parada não foi cancelada`);
    assertEquals(calls.map((c) => c.fn).filter((fn) => fn !== "contact_import_access"), [], action);
    assertEquals(uploads.length, 0, action);
  }
});

Deno.test("preview: tamanho, linhas, arquivo ilegível, mapeamento e campo inexistente", async () => {
  const { handler, calls, uploads } = await setup();
  const big = new Request(url("preview"), {
    method: "POST",
    headers: { authorization: "Bearer jwt", "content-length": String(11 * 1024 * 1024) },
    body: "x",
  });
  assertEquals((await handler(big)).status, 413);
  assertEquals((await handler(form({ file: csvFile(emails(50_001)) }))).status, 413);
  assertEquals((await handler(form({ file: csvFile("email\n") }))).status, 400);
  assertEquals((await handler(form({ file: csvFile("") }))).status, 400);
  assertEquals((await handler(form({ arquivo: csvFile() }))).status, 400);
  const outside = JSON.stringify({ email: 9 });
  assertEquals((await handler(form({ file: csvFile(), mapping: outside }))).status, 400);
  const field = JSON.stringify({ ...MAPPING, fields: [{ column: 1, key: "nao_existe" }] });
  assertEquals((await handler(form({ file: csvFile(), mapping: field }))).status, 400);
  assertEquals(calls.every((c) => c.fn === "contact_import_access"), true);
  assertEquals(uploads.length, 0);
});

Deno.test("UUID do workspace em maiúsculas: prévia, commit e erros no caminho canônico do bucket", async () => {
  const upper = WS.toUpperCase();
  const { handler, calls, uploads, downloads } = await setup({ issues: [[2, "email_invalid"]] });
  assertEquals((await handler(form({ file: csvFile(), mapping: JSON.stringify(MAPPING) }, upper))).status, 200);
  assertEquals((await handler(post("commit", consent, upper))).status, 200);
  assertEquals((await handler(post("errors", { import_id: IMPORT }, upper))).status, 200);
  const canonical = `${WS}/${IMPORT}/source.csv`;
  assertEquals(uploads.map((u) => u.path), [canonical]);
  assertEquals(downloads, [canonical, canonical]);
  assertEquals(calls.find((c) => c.fn === "create_contact_import")!.args.p_workspace_id, WS);
  assertEquals(calls.find((c) => c.fn === "contact_import_preview")!.args.p_workspace_id, WS);
});

Deno.test("commit: consentimento com a versão do texto e lotes de 1.000 na ordem até o fim", async () => {
  const { handler, calls } = await setup({ stored: emails(2500), mapping: { email: 0 } });
  const res = await handler(post("commit", consent));
  const body = await res.json();
  assertEquals(res.status, 200);
  assertEquals(calls.find((c) => c.fn === "start_contact_import")!.args, {
    p_import_id: IMPORT,
    p_consent_source: "Loja",
    p_consent_confirmed: true,
    p_terms_version: "v1",
    p_terms_sha256: TERMS_SHA,
  });
  const batches = calls.filter((c) => c.fn === "import_contacts_batch");
  assertEquals(batches.map((b) => b.args.p_first_line), [1, 1 + BATCH_SIZE, 1 + 2 * BATCH_SIZE]);
  assertEquals(batches.map((b) => (b.args.p_rows as unknown[]).length), [1000, 1000, 500]);
  assertEquals((batches[0].args.p_rows as unknown[])[0], {
    email: "c0@x.com",
    name: null,
    phone: null,
    tags: [],
    fields: {},
    warnings: [],
  });
  assertEquals(body.status, "done");
  assertEquals(body.processed_rows, 2500);
  assertEquals("mapping" in body || "file_sha256" in body, false);
});

Deno.test("takeBatch: até 1.000 linhas e 1 MB; linha sozinha maior que o teto vai sozinha", () => {
  const row = (size: number): ImportRow => ({
    email: "a@x.com",
    name: "n".repeat(size),
    phone: null,
    tags: [],
    fields: {},
    warnings: [],
  });
  const small = Array.from({ length: 1500 }, () => row(10));
  assertEquals(takeBatch(small, 0).length, BATCH_SIZE);
  assertEquals(takeBatch(small, 1000).length, 500);
  const big = Array.from({ length: 40 }, () => row(60_000));
  const first = takeBatch(big, 0);
  assertEquals(first.length, Math.floor(BATCH_BYTES / JSON.stringify(big[0]).length));
  assertEquals(takeBatch([row(1_200_000)], 0).length, 1);
});

Deno.test("commit: sem tempo para outro lote devolve running; chamar de novo continua sem repetir lote", async () => {
  const { handler, calls } = await setup({ stored: emails(1500), mapping: { email: 0 }, budgetMs: 5 });
  const first = await (await handler(post("commit", consent))).json();
  assertEquals(first.status, "running");
  assertEquals(first.processed_rows, 1000);
  const second = await (await handler(post("commit", { import_id: IMPORT }))).json();
  assertEquals(second.status, "done");
  assertEquals(second.processed_rows, 1500);
  assertEquals(calls.filter((c) => c.fn === "start_contact_import").length, 1);
  assertEquals(calls.filter((c) => c.fn === "import_contacts_batch").map((c) => c.args.p_first_line), [1, 1001]);
});

Deno.test("commit: importação concluída devolve o relatório sem lote; consentimento recusado vira 400", async () => {
  const done = await setup({ status: "done" });
  assertEquals((await done.handler(post("commit", { import_id: IMPORT }))).status, 200);
  assertEquals(done.calls.map((c) => c.fn), ["contact_import_access", "contact_import_report"]);

  const refused = await setup({
    errors: {
      start_contact_import: { code: "22023", message: "Confirme que os contatos autorizaram receber seus e-mails." },
    },
  });
  const res = await refused.handler(post("commit", { import_id: IMPORT, consent_source: "Loja" }));
  assertEquals(res.status, 400);
  assertEquals((await res.json()).error, "Confirme que os contatos autorizaram receber seus e-mails.");
  const start = refused.calls.find((c) => c.fn === "start_contact_import")!;
  assertEquals([start.args.p_consent_confirmed, start.args.p_terms_version, start.args.p_terms_sha256], [false, null, null]);
  assertEquals(refused.calls.some((c) => c.fn === "import_contacts_batch"), false);
});

Deno.test("commit: arquivo diferente do da prévia é recusado sem lote, sem detalhe e sem dado pessoal no log", async () => {
  const { handler, calls, logs } = await setup({ file: CSV.replace("Ana", "Eva") });
  const res = await handler(post("commit", consent));
  assertEquals(res.status, 500);
  assertEquals((await res.text()).includes("arquivo"), false);
  assertEquals(calls.some((c) => c.fn === "import_contacts_batch"), false);
  assertEquals(logs.length, 1);
  assertEquals(JSON.stringify(logs).includes("@x.com"), false);
});

Deno.test("commit e erros: importação de outro workspace 404 sem lote; import_id inválido 400", async () => {
  const other = await setup({ reportWorkspace: "33333333-3333-4333-8333-333333333333" });
  assertEquals((await other.handler(post("commit", consent))).status, 404);
  assertEquals((await other.handler(post("errors", { import_id: IMPORT }))).status, 404);
  assertEquals(other.calls.some((c) => c.fn === "start_contact_import" || c.fn === "import_contacts_batch"), false);
  const missing = await setup({
    errors: { contact_import_report: { code: "P0002", message: "Importação não encontrada." } },
  });
  assertEquals((await missing.handler(post("commit", { import_id: IMPORT }))).status, 404);
  assertEquals((await missing.handler(post("commit", { import_id: "x" }))).status, 400);
});

Deno.test("errors: CSV das linhas com motivo, células protegidas contra fórmula", async () => {
  const { handler } = await setup({ issues: [[2, "email_invalid"], [5, "phone_invalid"], [5, "field_invalid"]] });
  const res = await handler(post("errors", { import_id: IMPORT }));
  assertEquals(res.status, 200);
  assertEquals(res.headers.get("content-type"), "text/csv; charset=utf-8");
  assertEquals(
    await res.text(),
    "﻿motivo;email;nome;fone\r\n" +
      "E-mail inválido;nao-e-email;Bia;\r\n" +
      "\"Telefone inválido, importado sem o telefone; Campo com valor inválido, importado sem o campo\";" +
      "caio@x.com;'=1+1;123\r\n",
  );
});

// a mensagem do erro de dependência nunca vai para a resposta nem para o log: o errorInfo do _shared/http.ts
// devolve só o código (correção da pasta do Instagram); este teste só passa com essa versão
Deno.test("erro inesperado da RPC: 500 sem detalhe, log sem a mensagem e sem dado pessoal", async () => {
  const leak = {
    code: "XX000",
    message: "detalhe interno em https://x.supabase.co/storage/v1/object/mw-contact-imports/x/source.csv?token=segredo " +
      "para dono@example.com",
  };
  const { handler, logs } = await setup({ errors: { create_contact_import: leak } });
  const res = await handler(form({ file: csvFile(), mapping: JSON.stringify(MAPPING) }));
  assertEquals(res.status, 500);
  assertEquals((await res.text()).includes("detalhe interno"), false);
  // o JSON inteiro do log: nada de path, URL, token nem e-mail (B5.3c2)
  assertEquals(/detalhe interno|token=|https?:\/\/|mw-contact-imports\/|source\.csv|@example\.com/.test(JSON.stringify(logs)), false);
  assertEquals(logs[0].codigo, "XX000");
  assertEquals(JSON.stringify(logs).includes("@x.com"), false);
});

// B5.3c3b (revisão do bd3bd7d): do erro do banco só chega ao usuário texto da lista fechada; o resto vira o texto fixo
// do código (ex.: o "permission denied for table manywolf.x" do PostgREST)
Deno.test("erro do banco: texto fora da lista vira o texto fixo do código; cada texto da lista passa intacto", async () => {
  const access = async (error: DbError) => {
    const { handler } = await setup({ errors: { contact_import_access: error } });
    const res = await handler(new Request(url("commit"), { method: "POST", headers: { authorization: "Bearer jwt" }, body: "{}" }));
    return { status: res.status, body: await res.json() };
  };
  for (
    const [code, status, fixed] of [
      ["P0002", 404, "Não encontrado."],
      ["42501", 403, "Você não tem permissão para isso."],
      ["22023", 400, "Dados inválidos."],
    ] as const
  ) {
    const leak = await access({ code, message: "permission denied for table manywolf.x" });
    assertEquals([leak.status, leak.body], [status, { error: fixed }], code);
    assertEquals(/permission|manywolf/.test(JSON.stringify(leak.body)), false, code);
    for (const text of DB_TEXTS[code]) {
      const ours = await access({ code, message: text });
      assertEquals([ours.status, ours.body], [status, { error: text }], text);
    }
  }
});

// B5.3c3b: commit e errors respondem 413 e 408 como o readJson (antes, corpo acima de 1 MB virava 400); o 408 está no
// teste da leitura parada acima
Deno.test("commit e errors: corpo de 1 MB + 1 (com e sem Content-Length) é 413 com o texto próprio, sem RPC", async () => {
  for (const action of ["commit", "errors"]) {
    for (const withLength of [true, false]) {
      const { handler, calls } = await setup();
      const body = `{"import_id":"${IMPORT}","x":"${"a".repeat(1_048_577)}"}`;
      const headers: Record<string, string> = { authorization: "Bearer jwt", "content-type": "application/json" };
      if (withLength) headers["content-length"] = String(new TextEncoder().encode(body).byteLength);
      const res = await handler(new Request(url(action), { method: "POST", headers, body }));
      assertEquals([res.status, await res.json()], [413, { error: "A requisição passa de 1 MB." }], `${action} ${withLength}`);
      assertEquals(calls.map((c) => c.fn).filter((fn) => fn !== "contact_import_access"), [], action);
    }
  }
});
