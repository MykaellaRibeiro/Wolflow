// URL e chave pública (anon) do Supabase, lidas do .env do Lovable.
// A chave é pública; quem protege os dados é a RLS do backend. Nunca usar service_role aqui.
export const SUPABASE_URL: string =
  import.meta.env["VITE_SUPABASE_URL"] || "https://SEU_PROJECT_REF.supabase.co";

export const SUPABASE_ANON_KEY: string = import.meta.env["VITE_SUPABASE_PUBLISHABLE_KEY"] ?? "";

if (!SUPABASE_ANON_KEY) {
  throw new Error("VITE_SUPABASE_PUBLISHABLE_KEY ausente no .env.");
}
