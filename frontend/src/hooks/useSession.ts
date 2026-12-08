import { useEffect, useState } from "react";
import type { Session, User } from "@supabase/supabase-js";

import { getSession, onAuthChange } from "@/lib/api";

type SessionState = { session: Session | null; user: User | null; loading: boolean };

// A sessão só existe no navegador: no servidor (e até o efeito rodar) o estado é "carregando".
export function useSession(): SessionState {
  const [session, setSession] = useState<Session | null>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    let active = true;
    const update = (next: Session | null) => {
      if (!active) return;
      setSession(next);
      setLoading(false);
    };

    getSession().then(update, () => update(null));
    const unsubscribe = onAuthChange(update);

    return () => {
      active = false;
      unsubscribe();
    };
  }, []);

  return { session, user: session?.user ?? null, loading };
}
