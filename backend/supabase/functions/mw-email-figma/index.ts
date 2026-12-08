// Importação de modelo de e-mail pelo Figma (B4). Lógica em handler.ts, figma.ts e convert.ts; aqui só os clientes
// (service_role em db.ts e o do usuário), o token do Figma (secret MW_FIGMA_TOKEN, só no header da API), o download sem
// SSRF, o segredo do cron e o log. Deploy com --no-verify-jwt: o cron mw-email-figma chama com x-mw-cron-secret; a
// chamada direta do front traz o JWT, conferido no handler. Toda chamada ao banco e ao Storage tem prazo de DB_CALL_MS.
import { createClient } from "npm:@supabase/supabase-js@2";
import { safeFetch } from "../_shared/safe-fetch.ts";
import { assetBaseFor, createServiceDb } from "./db.ts";
import { createFigma, imageHostnameAllowed } from "./figma.ts";
import { createHandler, MAX_IMAGE_BYTES } from "./handler.ts";

const DB_CALL_MS = 10_000;
const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const FIGMA_TOKEN = Deno.env.get("MW_FIGMA_TOKEN") ?? "";
const withTimeout: typeof fetch = (input, init) =>
  fetch(input, { ...init, signal: init?.signal ?? AbortSignal.timeout(DB_CALL_MS) });
const options = { db: { schema: "manywolf" as const }, auth: { persistSession: false, autoRefreshToken: false } };

const service = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", {
  ...options,
  global: { fetch: withTimeout },
});

Deno.serve(createHandler({
  cronSecret: Deno.env.get("MW_CRON_SECRET") ?? "",
  hasFigmaToken: FIGMA_TOKEN !== "",
  assetBase: assetBaseFor(SUPABASE_URL),
  service: createServiceDb(service),
  forUser(jwt) {
    // chave anon + JWT do usuário: RLS e auth.uid() valem, nada de service_role aqui
    const client = createClient(SUPABASE_URL, ANON_KEY, {
      ...options,
      global: { headers: { Authorization: `Bearer ${jwt}` }, fetch: withTimeout },
    });
    return {
      async userId() {
        const { data, error } = await client.auth.getUser(jwt);
        return error || !data.user ? null : data.user.id;
      },
      async importWorkspace(importId) {
        const { data, error } = await client.from("email_template_imports").select("workspace_id").eq("id", importId)
          .maybeSingle();
        if (error) throw error;
        return data ? String(data.workspace_id) : null;
      },
      async canEdit(workspaceId) {
        const { data, error } = await client.rpc("has_role", {
          p_workspace_id: workspaceId,
          p_roles: ["admin", "editor"],
        });
        if (error) throw error;
        return data === true;
      },
    };
  },
  figma: createFigma({ token: FIGMA_TOKEN, fetch }),
  // auditoria 15/11: a lista de hosts do Figma vale também nos redirecionamentos
  download: (url, ms) => safeFetch(url, { maxBytes: MAX_IMAGE_BYTES, deadlineMs: ms, allowHost: imageHostnameAllowed }),
  log: (entry) => console.error(JSON.stringify(entry)),
  now: Date.now,
}));
