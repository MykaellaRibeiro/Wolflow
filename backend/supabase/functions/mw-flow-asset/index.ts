// Anexos do fluxo do Instagram (B3.20b1). Lógica em handler.ts; aqui só os clientes, o bucket e o log. Deploy com
// --no-verify-jwt: o login e o papel são conferidos no handler.
import { createClient } from "npm:@supabase/supabase-js@2";
import { safeFetch } from "../_shared/safe-fetch.ts";
import { createHandler } from "./handler.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const options = { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } };

// service_role só nas RPCs internas (reserve, mark_uploaded, paths), na leitura da linha do anexo e no bucket privado
// (sem policy em storage.objects), sempre depois do has_role pelo JWT
const service = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", options);
const bucket = service.storage.from("mw-flow-assets");

Deno.serve(createHandler({
  forUser(jwt) {
    // chave anon + JWT do usuário: auth.uid() vale no has_role
    const client = createClient(SUPABASE_URL, ANON_KEY, {
      ...options,
      global: { headers: { Authorization: `Bearer ${jwt}` } },
    });
    return {
      async userId() {
        const { data, error } = await client.auth.getUser(jwt);
        return error || !data.user ? null : data.user.id;
      },
      async hasRole(workspaceId, roles) {
        const { data, error } = await client.rpc("has_role", { p_workspace_id: workspaceId, p_roles: roles });
        if (error) throw error;
        return data === true;
      },
    };
  },
  service: {
    async rpc(fn, args) {
      const { data, error } = await service.rpc(fn, args);
      return { data, error };
    },
    async asset(workspaceId, assetId) {
      const { data, error } = await service.from("flow_assets")
        .select("id, kind, mime, size_bytes, sha256, original_name, path, uploaded_at")
        .eq("workspace_id", workspaceId)
        .eq("id", assetId)
        .maybeSingle();
      if (error) throw error;
      return data;
    },
  },
  storage: {
    async signedUploadUrl(path) {
      // sem upsert: depois do confirm, a mesma URL não sobrescreve o arquivo
      const { data, error } = await bucket.createSignedUploadUrl(path, { upsert: false });
      if (error || !data) throw error ?? new Error("createSignedUploadUrl sem token");
      return { token: data.token };
    },
    async download(path) {
      const { data, error } = await bucket.download(path);
      if (error) {
        const status = (error as { status?: number; statusCode?: string }).status ??
          Number((error as { statusCode?: string }).statusCode);
        if (status === 400 || status === 404 || /not found/i.test(error.message)) return null;
        throw error;
      }
      return new Uint8Array(await data.arrayBuffer());
    },
    async remove(path) {
      const { error } = await bucket.remove([path]);
      if (error) throw error;
    },
    async signedUrls(paths, seconds) {
      const { data, error } = await bucket.createSignedUrls(paths, seconds);
      if (error) throw error;
      return (data ?? []).flatMap((s) => (s.path && s.signedUrl ? [{ path: s.path, url: s.signedUrl }] : []));
    },
    async upload(path, bytes, contentType) {
      // import-url: só chega aqui com a reserva não confirmada e os bytes com o sha256 e o tamanho dela (o dedupe da
      // flow_asset_reserve é por sha256 e kind); sobrescrever um objeto deixado por um envio que não foi confirmado
      // grava o mesmo conteúdo. Arquivo confirmado nunca passa por aqui (uploaded volta antes)
      const { error } = await bucket.upload(path, bytes, { contentType, upsert: true });
      if (error) throw error;
    },
  },
  fetchUrl: (url, maxBytes) => safeFetch(url, { maxBytes }),
  now: () => Date.now(),
  log: (entry) => console.error(JSON.stringify(entry)),
}));
