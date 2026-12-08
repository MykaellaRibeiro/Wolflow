import type { ReactNode } from "react";
import { Navigate } from "@tanstack/react-router";

import { Skeleton } from "@/components/ui/skeleton";
import { useSession } from "@/hooks/useSession";

export function RequireAuth({ children }: { children: ReactNode }) {
  const { session, loading } = useSession();

  if (loading) {
    return (
      <div
        className="flex min-h-screen flex-col items-center justify-center gap-4 bg-background px-4"
        aria-busy="true"
        aria-label="Carregando sua sessão"
      >
        <Skeleton className="h-12 w-56" />
        <Skeleton className="h-5 w-40" />
      </div>
    );
  }

  if (!session) return <Navigate to="/login" replace />;

  return <>{children}</>;
}
