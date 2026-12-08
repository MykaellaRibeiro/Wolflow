// Banco da mw-flow-ai com o cliente service_role (B6): sempre filtrado pelo workspace do job ou do draft. Cada chamada
// leva o prazo que o handler passa (ms), cortado pelo abortSignal.
// B18c: o PDF do pedido (flow_assets do workspace) e os bytes dele no bucket privado mw-flow-assets.
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import type { AssetRow, DraftRow, ServiceDb } from "./handler.ts";

const ASSET_BUCKET = "mw-flow-assets";

// deno-lint-ignore no-explicit-any
export function createServiceDb(client: SupabaseClient<any, "public", "manywolf">): ServiceDb {
  const signal = (ms: number) => AbortSignal.timeout(ms);
  return {
    async rpc(fn, args, ms) {
      const { data, error } = await client.rpc(fn, args).abortSignal(signal(ms));
      return { data, error };
    },
    async draftToRunning(draftId, workspaceId, ms) {
      const { data, error } = await client.from("ai_flow_drafts")
        .update({ status: "running" })
        .eq("id", draftId)
        .eq("workspace_id", workspaceId)
        .in("status", ["pending", "running"])
        .select("id, workspace_id, source_type, media_id, source_text, input, status, ai_plan, tokens_in, tokens_out")
        .abortSignal(signal(ms))
        .maybeSingle();
      if (error) throw error;
      return data as DraftRow | null;
    },
    async savePlan(draftId, workspaceId, plan, tokensIn, tokensOut, ms) {
      const { error } = await client.from("ai_flow_drafts")
        .update({ ai_plan: plan, tokens_in: tokensIn, tokens_out: tokensOut })
        .eq("id", draftId)
        .eq("workspace_id", workspaceId)
        .eq("status", "running")
        .select("id")
        .abortSignal(signal(ms));
      if (error) throw error;
    },
    async draftFailed(draftId, workspaceId, message, tokensIn, tokensOut, ms) {
      const { error } = await client.from("ai_flow_drafts")
        .update({
          status: "failed",
          error_message: message,
          tokens_in: tokensIn,
          tokens_out: tokensOut,
          finished_at: new Date().toISOString(),
        })
        .eq("id", draftId)
        .eq("workspace_id", workspaceId)
        .eq("status", "running")
        .select("id")
        .abortSignal(signal(ms));
      if (error) throw error;
    },
    async draftState(draftId, workspaceId, ms) {
      const { data, error } = await client.from("ai_flow_drafts")
        .select("status, flow_id, wa_campaign_id")
        .eq("id", draftId)
        .eq("workspace_id", workspaceId)
        .abortSignal(signal(ms))
        .maybeSingle();
      if (error) throw error;
      return data as { status: string; flow_id: string | null; wa_campaign_id: string | null } | null;
    },
    async media(workspaceId, mediaId, ms) {
      const { data, error } = await client.from("ig_media")
        .select("caption, media_type, ig_account_id")
        .eq("workspace_id", workspaceId)
        .eq("media_id", mediaId)
        .abortSignal(signal(ms))
        .maybeSingle();
      if (error) throw error;
      return data;
    },
    async firstAccount(workspaceId, ms) {
      // a connected mais antiga; sem connected, a needs_reconnect mais antiga; nunca disconnected
      const { data, error } = await client.from("ig_accounts")
        .select("id, status")
        .eq("workspace_id", workspaceId)
        .in("status", ["connected", "needs_reconnect"])
        .order("connected_at", { ascending: true })
        .order("id", { ascending: true })
        .abortSignal(signal(ms));
      if (error) throw error;
      const rows = (data ?? []) as { id: string; status: string }[];
      const pick = rows.find((a) => a.status === "connected") ?? rows.find((a) => a.status === "needs_reconnect");
      return pick ? String(pick.id) : null;
    },
    async asset(workspaceId, assetId, ms) {
      const { data, error } = await client.from("flow_assets")
        .select("path, kind, mime, size_bytes, uploaded_at")
        .eq("workspace_id", workspaceId)
        .eq("id", assetId)
        .abortSignal(signal(ms))
        .maybeSingle();
      if (error) throw error;
      return data as AssetRow | null;
    },
    async download(path, ms) {
      // o download do storage não recebe signal: o prazo corta pela corrida (o fetch do cliente tem o teto dele)
      let timer: ReturnType<typeof setTimeout> | undefined;
      const expired = new Promise<never>((_resolve, reject) => {
        timer = setTimeout(() => reject(Object.assign(new Error("prazo"), { name: "TimeoutError" })), ms);
      });
      try {
        const call = client.storage.from(ASSET_BUCKET).download(path);
        call.catch(() => {});
        const { data, error } = await Promise.race([call, expired]);
        if (error) {
          const status = (error as { status?: number; statusCode?: string }).status ??
            Number((error as { statusCode?: string }).statusCode);
          if (status === 400 || status === 404 || /not found/i.test(error.message)) return null;
          throw error;
        }
        return new Uint8Array(await data.arrayBuffer());
      } finally {
        clearTimeout(timer);
      }
    },
  };
}
