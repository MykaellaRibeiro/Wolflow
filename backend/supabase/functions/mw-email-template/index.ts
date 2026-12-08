// Modelos de e-mail (B5.3c). Lógica em handler.ts; aqui só os clientes, o Storage e o log. Deploy com
// --no-verify-jwt: o login é conferido no handler.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHandler, MAX_IMAGE_BYTES } from "./handler.ts";
import { safeFetch } from "../_shared/safe-fetch.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const options = { db: { schema: "manywolf" }, auth: { persistSession: false, autoRefreshToken: false } };
const BUCKET = "mw-email-assets";
// cache do link público: 1 dia. O objeto não muda (path é o uuid da reserva), mas imagem apagada do bucket continua
// abrindo pelo cache até esse prazo: some do link em até 1 dia (L.35/L.36)
const CACHE_SECONDS = "86400";

// service_role só para email_template_save, email_asset_reserve, email_asset_mark_uploaded e o upload no bucket
const service = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "", options);

Deno.serve(createHandler({
  forUser(jwt) {
    // chave anon + JWT do usuário: auth.uid() vale nas RPCs e o RLS de membro nas leituras
    const client = createClient(SUPABASE_URL, ANON_KEY, {
      ...options,
      global: { headers: { Authorization: `Bearer ${jwt}` } },
    });
    return {
      async userId() {
        const { data, error } = await client.auth.getUser(jwt);
        return error || !data.user ? null : data.user.id;
      },
      async rpc(fn, args) {
        const { data, error } = await client.rpc(fn, args);
        return { data, error };
      },
      async customFields(workspaceId, keys) {
        const { data, error } = await client.from("custom_fields")
          .select("id, key, field_type")
          .eq("workspace_id", workspaceId)
          .in("key", keys);
        if (error) throw error;
        return data ?? [];
      },
      async contact(workspaceId, contactId) {
        const { data, error } = await client.from("contacts")
          .select("first_name, name, email")
          .eq("workspace_id", workspaceId)
          .eq("id", contactId)
          .maybeSingle();
        if (error) throw error;
        return data;
      },
      async fieldValues(workspaceId, contactId, fieldIds) {
        const { data, error } = await client.from("contact_field_values")
          .select("field_id, value")
          .eq("workspace_id", workspaceId)
          .eq("contact_id", contactId)
          .in("field_id", fieldIds);
        if (error) throw error;
        return data ?? [];
      },
    };
  },
  service: {
    async rpc(fn, args) {
      const { data, error } = await service.rpc(fn, args);
      return { data, error };
    },
    async upload(path, bytes, contentType) {
      const { error } = await service.storage.from(BUCKET)
        .upload(path, bytes, { contentType, upsert: true, cacheControl: CACHE_SECONDS });
      return { error };
    },
  },
  assetBase: `${SUPABASE_URL}/storage/v1/object/public/${BUCKET}/`,
  // B15: imagem de fora do HTML pronto, sem SSRF, até 1 MB
  fetchImage: (url, ms) => safeFetch(url, { maxBytes: MAX_IMAGE_BYTES, deadlineMs: ms }),
  log: (entry) => console.error(JSON.stringify(entry)),
}));
