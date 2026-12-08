import { createFileRoute, Outlet } from "@tanstack/react-router";

import { RequireAuth } from "@/components/auth/RequireAuth";
import { AppShell } from "@/components/layout/AppShell";

// Layout sem caminho próprio: toda rota em src/routes/_app/ fica dentro do login e da casca.
export const Route = createFileRoute("/_app")({
  component: () => (
    <RequireAuth>
      <AppShell>
        <Outlet />
      </AppShell>
    </RequireAuth>
  ),
});
