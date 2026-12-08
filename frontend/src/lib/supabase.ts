import { createClient } from "@supabase/supabase-js";

import { SUPABASE_ANON_KEY, SUPABASE_URL } from "./config";
import type { Database } from "./types";

// Cliente único do front. Só src/lib/api.ts importa este arquivo.
export const supabase = createClient<Database, "manywolf">(SUPABASE_URL, SUPABASE_ANON_KEY, {
  db: { schema: "manywolf" },
});
