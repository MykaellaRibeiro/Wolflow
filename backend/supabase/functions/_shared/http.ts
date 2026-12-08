// Helpers HTTP das Edges chamadas pelo front (mw-flow-save, mw-flow-publish; mw-ig-oauth-start só o CORS):
// corpo limitado a 1 MB, CORS, resposta JSON e erro para log.

const MAX_BODY = 1_048_576;
// prazo absoluto do readJson, desde a entrada, para ler o corpo inteiro (ver readJson)
export const BODY_DEADLINE_MS = 60_000;
// Origens do front que podem chamar pelo navegador (B3.6a): dev local, preview do Lovable e as de
// MW_ALLOWED_ORIGINS (lista separada por vírgula, para o domínio publicado sem deploy).
const ALLOWED_ORIGINS = [
  "http://localhost:8080",
  "http://localhost:5173",
  "https://id-preview--SEU_PROJECT_ID.lovable.app",
];

// Só origin HTTP(S) canônica, igual à que o navegador manda: esquema, host e porta opcional, sem path, query,
// credenciais nem barra final. *, null e o resto são ignorados (nunca liberam tudo).
function isCanonicalOrigin(entry: string): boolean {
  try {
    const url = new URL(entry);
    return (url.protocol === "https:" || url.protocol === "http:") && url.origin === entry;
  } catch {
    return false;
  }
}

function allowedOrigins(): string[] {
  const extra = (Deno.env.get("MW_ALLOWED_ORIGINS") ?? "").split(",").map((o) => o.trim()).filter(isCanonicalOrigin);
  return [...ALLOWED_ORIGINS, ...extra];
}

// Lê o corpo JSON com teto de 1 MB (pelo Content-Length e pelo tamanho lido) e prazo ABSOLUTO de BODY_DEADLINE_MS desde a
// entrada, para a leitura inteira. Corpo acima de 1 MB é DRENADO até o fim, descartando os bytes, antes do 413: no ar
// (diagnóstico de 09/10), responder antes de ler o corpo inteiro trava o gateway do Supabase até ~160 s e vira 504,
// mesmo com req.body.cancel(), e cancelar acima de 10 MB trava do mesmo jeito (Codex da pasta do e-mail); por isso a
// drenagem não tem teto de bytes. Prazo estourado (corpo lento ou que não termina, de qualquer tamanho, mesmo já acima
// de 1 MB): responde 408 na hora e dispara o cancel sem esperar por ele; 413 só sai com o corpo lido até o fim, e corpo
// que quebra no meio da leitura dá 400 (Codex da B3.20b1d). deadlineMs só muda no teste.
// Sem Promise.race por leitura: cada volta penduraria uma reação na promessa do prazo segurando o pedaço lido, e o
// corpo "drenado" ficaria inteiro na memória (revisão da B3.20b1c: 200 MB drenados = 206 MB). O timer só marca o
// prazo e dispara o cancel, que resolve a leitura pendente; cada pedaço acima de 1 MB é descartado na hora.
export async function readJson(
  req: Request,
  deadlineMs = BODY_DEADLINE_MS,
): Promise<{ status: 200; value: unknown } | { status: 400 | 408 | 413 }> {
  let over = Number(req.headers.get("content-length") ?? 0) > MAX_BODY;
  if (!req.body) return { status: over ? 413 : 400 };
  const reader = req.body.getReader();
  let expired = false;
  const timer = setTimeout(() => {
    expired = true;
    cancelWithoutWaiting(reader);
  }, deadlineMs);
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (expired) return { status: 408 };
      if (done) break;
      size += value.byteLength;
      if (size > MAX_BODY) over = true;
      // acima de 1 MB só conta e descarta
      if (!over) chunks.push(value);
    }
  } catch {
    // corpo quebrado no meio da leitura (não chegou ao fim: nunca 413), ou o cancel do prazo
    return { status: expired ? 408 : 400 };
  } finally {
    clearTimeout(timer);
  }
  if (over) return { status: 413 };
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  try {
    return { status: 200, value: JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes)) };
  } catch {
    return { status: 400 };
  }
}

// o cancel pode nunca resolver: a resposta não espera por ele; falha vai para o log só com o código
function cancelWithoutWaiting(reader: ReadableStreamDefaultReader<Uint8Array>): void {
  reader.cancel().catch((err) => console.error(JSON.stringify({ msg: "readJson: cancel falhou", codigo: errorCode(err) })));
}

// Para o log de erro: só o código, NUNCA a mensagem, stack, URL, path ou corpo (a mensagem de uma dependência pode
// trazer URL com token, caminho ou e-mail).
export function errorInfo(err: unknown): Record<string, unknown> {
  return { codigo: errorCode(err) };
}

// SQLSTATE exatos que o projeto levanta ou trata (migrations e Edges), mais os de integridade, concorrência, cancelamento
// e conexão do Postgres; qualquer outro vira "desconhecido"
const SQLSTATES = [
  "P0001", "P0002", "42501", "23505", "23503", "23514", "23502", "22023", "22P02", "40001", "40P01", "57014", "53300",
  "53400", "XX000",
];
// classes do runtime, das mais específicas para a mais geral; as do supabase-js estendem Error e trazem status ou code
const ERROR_CLASSES: [new (...args: never[]) => unknown, string][] = [
  [TypeError, "TypeError"],
  [RangeError, "RangeError"],
  [SyntaxError, "SyntaxError"],
  [Error, "Error"],
];

// Código do erro por LISTA PERMITIDA, nunca refletindo texto do próprio erro: status HTTP inteiro de 100 a 599,
// SQLSTATE da lista, código do PostgREST, AbortError ou TimeoutError de DOMException, classe do runtime por
// instanceof; o resto é "desconhecido". Cada campo é lido UMA vez numa const e validado nela (getter ou Proxy não troca
// o valor entre a conferência e o uso), o retorno é montado só com valor já validado ou literal da lista, e qualquer
// exceção (getter que lança, Proxy revogado) vira "desconhecido": o errorInfo nunca lança.
export function errorCode(err: unknown): string {
  try {
    if (typeof err !== "object" || err === null) return "desconhecido";
    const e = err as Record<string, unknown>;
    const status = e.status;
    if (typeof status === "number" && Number.isInteger(status) && status >= 100 && status <= 599) return `http_${status}`;
    const statusCode = e.statusCode;
    if (typeof statusCode === "string" && /^[1-5][0-9]{2}$/.test(statusCode)) return `http_${Number(statusCode)}`;
    const code = e.code;
    if (typeof code === "string") {
      const known = SQLSTATES.find((c) => c === code);
      if (known) return known;
      const pgrst = /^PGRST([0-9]{3})$/.exec(code);
      if (pgrst) return `PGRST${pgrst[1]}`;
    }
    if (err instanceof DOMException) {
      const name = err.name;
      return name === "AbortError" ? "AbortError" : name === "TimeoutError" ? "TimeoutError" : "DOMException";
    }
    for (const [cls, label] of ERROR_CLASSES) if (err instanceof cls) return label;
    return "desconhecido";
  } catch {
    return "desconhecido";
  }
}

export function isObj(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

// Vary: Origin em toda resposta (cache não mistura origens); na origem recusada, sem os Access-Control-Allow-*.
// Nunca Allow-Credentials
export function corsHeaders(origin: string | null): Record<string, string> {
  if (!origin || !allowedOrigins().includes(origin)) return { Vary: "Origin" };
  return {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    Vary: "Origin",
  };
}

export function json(body: Record<string, unknown>, status: number, headers: Record<string, string>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...headers, "content-type": "application/json" },
  });
}

// B5.4c: o mesmo leitor do readJson (teto de 1 MB pelo Content-Length e pelo tamanho lido, drenagem até o fim sem teto
// de bytes antes do 413, prazo ABSOLUTO de deadlineMs desde a entrada, 408 na hora com o cancel sem esperar, 400 no
// corpo que quebra no meio, sem Promise.race por leitura), devolvendo os bytes em vez do JSON: para corpo que não é
// JSON (o formulário "List-Unsubscribe=One-Click" da RFC 8058). Sem corpo: 0 bytes (o readJson dá 400). Cópia do laço
// do readJson, que não muda nesta subtarefa (nenhuma outra Edge muda de comportamento).
export async function readBody(
  req: Request,
  deadlineMs = BODY_DEADLINE_MS,
): Promise<{ status: 200; bytes: Uint8Array } | { status: 400 | 408 | 413 }> {
  let over = Number(req.headers.get("content-length") ?? 0) > MAX_BODY;
  if (!req.body) return over ? { status: 413 } : { status: 200, bytes: new Uint8Array(0) };
  const reader = req.body.getReader();
  let expired = false;
  const timer = setTimeout(() => {
    expired = true;
    cancelWithoutWaiting(reader);
  }, deadlineMs);
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (expired) return { status: 408 };
      if (done) break;
      size += value.byteLength;
      if (size > MAX_BODY) over = true;
      // acima de 1 MB só conta e descarta
      if (!over) chunks.push(value);
    }
  } catch {
    // corpo quebrado no meio da leitura (não chegou ao fim: nunca 413), ou o cancel do prazo
    return { status: expired ? 408 : 400 };
  } finally {
    clearTimeout(timer);
  }
  if (over) return { status: 413 };
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { status: 200, bytes };
}
