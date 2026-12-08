// B22: link de resultados para o cliente. Lógica em handler.ts; aqui só o cliente service_role (wa_results_link_open)
// e o log. Deploy com --no-verify-jwt: a página pública abre sem login.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler, parseOpen } from "./handler.ts";

// prazo da chamada ao banco: a página espera no máximo isto antes do 503
const DB_CALL_MS = 8_000;
// B22d: as fotos dos grupos (bucket privado) por URL assinada de 15 min
const PICTURE_BUCKET = "mw-group-pictures";
const PICTURE_URL_SECONDS = 900;

const service = createClient(Deno.env.get("SUPABASE_URL") ?? "", Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  db: { schema: "manywolf" },
  auth: { persistSession: false, autoRefreshToken: false },
  // B22d: a assinatura das fotos (Storage) não aceita signal: o prazo vem do fetch do cliente
  global: { fetch: (input, init) => fetch(input, { ...init, signal: init?.signal ?? AbortSignal.timeout(DB_CALL_MS) }) },
});

Deno.serve(createHandler({
  async open(tokenHash) {
    const { data, error } = await service.rpc("wa_results_link_open", { p_token_hash: tokenHash })
      .abortSignal(AbortSignal.timeout(DB_CALL_MS));
    if (error) throw error;
    return parseOpen(data);
  },
  // B39: o link público /r/<slug>/<nome>-<código>
  async openNamed(slug, name, tokenHash) {
    const { data, error } = await service.rpc("wa_results_link_open_named", {
      p_slug: slug,
      p_name: name,
      p_token_hash: tokenHash,
    }).abortSignal(AbortSignal.timeout(DB_CALL_MS));
    if (error) throw error;
    return parseOpen(data);
  },
  async sign(paths) {
    const { data, error } = await service.storage.from(PICTURE_BUCKET).createSignedUrls(paths, PICTURE_URL_SECONDS);
    if (error) throw error;
    const out: Record<string, string> = {};
    for (const d of data ?? []) if (d.path && d.signedUrl && !d.error) out[d.path] = d.signedUrl;
    return out;
  },
  log: (entry) => console.error(JSON.stringify(entry)),
}));
