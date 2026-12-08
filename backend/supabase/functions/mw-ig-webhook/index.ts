// Webhook do Instagram (B1.7): só liga o handler ao banco, ao worker e ao runtime.
// A lógica fica em handler.ts.
import { createClient } from "npm:@supabase/supabase-js@2";
import { createWebhookHandler } from "./handler.ts";

// global do Supabase Edge Runtime
declare const EdgeRuntime: { waitUntil(promise: Promise<unknown>): void };

// service_role: a Edge não resolve workspace (B1.9) e só escreve em webhook_events e jobs. B42c: lê ig_accounts só para
// saber se o entry_id ainda tem conta fora de disconnected (descarta o evento da conta que não existe mais).
const supabase = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  { db: { schema: "manywolf" }, auth: { persistSession: false } },
);

Deno.serve(createWebhookHandler({
  appSecret: Deno.env.get("MW_INSTAGRAM_APP_SECRET") ?? "",
  verifyToken: Deno.env.get("MW_META_WEBHOOK_VERIFY_TOKEN"),
  // B10g: o signal do orçamento de 10 s do handler corta a chamada
  insertEvents: async (rows, signal) => {
    const { data, error } = await supabase
      .from("webhook_events")
      .upsert(rows, { onConflict: "provider,event_id", ignoreDuplicates: true })
      .select("id")
      .abortSignal(signal);
    return { data: data as { id: number }[] | null, error };
  },
  liveEntries: async (entryIds, signal) => {
    const { data, error } = await supabase
      .from("ig_accounts")
      .select("ig_user_id")
      .in("ig_user_id", entryIds)
      .neq("status", "disconnected")
      .abortSignal(signal);
    return { data: data ? (data as { ig_user_id: string }[]).map((r) => r.ig_user_id) : null, error };
  },
  selectEventIds: async (eventIds, signal) => {
    const { data, error } = await supabase
      .from("webhook_events")
      .select("id")
      .eq("provider", "instagram")
      .in("event_id", eventIds)
      .abortSignal(signal);
    return { data: data as { id: number }[] | null, error };
  },
  insertJobs: async (rows, signal) => {
    const { data, error } = await supabase
      .from("jobs")
      .upsert(rows, { onConflict: "dedupe_key", ignoreDuplicates: true })
      .select("id")
      .abortSignal(signal);
    return { data: data as { id: number }[] | null, error };
  },
  wake: () =>
    fetch(`${Deno.env.get("SUPABASE_URL") ?? ""}/functions/v1/mw-job-worker`, {
      method: "POST",
      headers: { "x-mw-cron-secret": Deno.env.get("MW_CRON_SECRET") ?? "" },
    }),
  waitUntil: (promise) => EdgeRuntime.waitUntil(promise),
}));
