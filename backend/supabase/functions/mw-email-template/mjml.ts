// MJML → HTML com o mjml-browser 4.18.0 vendorizado (decisão 012; origem e sha256 em vendor/README.md). Nada de shim
// de window nem import do esm.sh: só o arquivo do repositório. A saída ainda passa pelo saneador (sanitize.ts).
import mjml2htmlUntyped from "./vendor/mjml-browser-4.18.0.mjs";

type MjmlError = { line?: number; message?: string };
type Mjml2Html = (source: string, options: Record<string, unknown>) => { html: string; errors?: MjmlError[] };
const mjml2html = mjml2htmlUntyped as unknown as Mjml2Html;

// as mesmas opções no teste de igualdade e no scripts/gerar-fixtures-mjml.ts
export const MJML_OPTIONS = { validationLevel: "soft" };
// teto antes de compilar (B5.3c, D4: 50 KB; 300 KB deu p95 local de 4,2 s): a compilação é síncrona e não para
// por timer; ver o teste de medição
export const MAX_MJML_BYTES = 51_200;

export type MjmlWarning = { type: "mjml"; line: number | null; message: string };
export type Compiled = { ok: true; html: string; warnings: MjmlWarning[] } | { ok: false };

export function hasInclude(source: string): boolean {
  return /<mj-include\b/i.test(source);
}

// erro de MJML do modo soft vira aviso; exceção do compilador vira { ok: false } (422 no handler)
export function compileMjml(source: string): Compiled {
  try {
    const result = mjml2html(source, MJML_OPTIONS);
    if (typeof result?.html !== "string") return { ok: false };
    const warnings = (result.errors ?? []).map((e): MjmlWarning => ({
      type: "mjml",
      line: typeof e.line === "number" ? e.line : null,
      message: String(e.message ?? ""),
    }));
    return { ok: true, html: result.html, warnings };
  } catch {
    return { ok: false };
  }
}
