// Banco e Storage da mw-email-figma com o cliente service_role (B4): sempre filtrado pelo workspace do job. O prazo de
// cada chamada vai pelo fetch do cliente (index.ts).
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import type { ImportRow, ServiceDb } from "./handler.ts";

const BUCKET = "mw-email-assets";
// cache do link público: 1 dia, o mesmo da mw-email-template (o path é o uuid da reserva e o objeto não muda)
const CACHE_SECONDS = "86400";

// deno-lint-ignore no-explicit-any
export function createServiceDb(client: SupabaseClient<any, "public", "manywolf">): ServiceDb {
  return {
    async rpc(fn, args) {
      const { data, error } = await client.rpc(fn, args);
      return { data, error };
    },
    async importToRunning(importId, workspaceId) {
      const { data, error } = await client.from("email_template_imports")
        .update({ status: "running" })
        .eq("id", importId)
        .eq("workspace_id", workspaceId)
        .in("status", ["pending", "running"])
        .select("id, workspace_id, file_key, node_id, status, created_by")
        .maybeSingle();
      if (error) throw error;
      return data as ImportRow | null;
    },
    async importFailed(importId, workspaceId, message) {
      const { error } = await client.from("email_template_imports")
        .update({ status: "failed", error_message: message, finished_at: new Date().toISOString() })
        .eq("id", importId)
        .eq("workspace_id", workspaceId)
        .in("status", ["pending", "running"])
        .select("id");
      if (error) throw error;
    },
    // auditoria 15/11: o texto da espera no pedido que continua running (o finish_figma_import apaga no done)
    async importWaiting(importId, workspaceId, message) {
      const { error } = await client.from("email_template_imports")
        .update({ error_message: message })
        .eq("id", importId)
        .eq("workspace_id", workspaceId)
        .eq("status", "running")
        .select("id");
      if (error) throw error;
    },
    async customFields(workspaceId, keys) {
      const { data, error } = await client.from("custom_fields")
        .select("id, key, field_type")
        .eq("workspace_id", workspaceId)
        .in("key", keys);
      if (error) throw error;
      return data ?? [];
    },
    // B4f3: só o job deste workspace, já done e sem last_error (o que o finish_job acabou de fechar)
    async keepJobError(jobId, workspaceId, lastError) {
      const { error } = await client.from("jobs")
        .update({ last_error: lastError })
        .eq("id", jobId)
        .eq("workspace_id", workspaceId)
        .eq("status", "done")
        .is("last_error", null)
        .select("id");
      if (error) throw error;
    },
    async upload(path, bytes, contentType) {
      const { error } = await client.storage.from(BUCKET)
        .upload(path, bytes, { contentType, upsert: true, cacheControl: CACHE_SECONDS });
      return { error };
    },
  };
}

export const assetBaseFor = (supabaseUrl: string) => `${supabaseUrl}/storage/v1/object/public/${BUCKET}/`;
