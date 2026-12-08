import { createFileRoute, Navigate } from "@tanstack/react-router";

import { RequireAuth } from "@/components/auth/RequireAuth";

export const Route = createFileRoute("/")({
  head: () => ({
    meta: [
      { title: "WolFlow" },
      {
        name: "description",
        content: "WolFlow — Em construção.",
      },
      { property: "og:title", content: "WolFlow" },
      { property: "og:description", content: "WolFlow — Em construção." },
      { property: "og:type", content: "website" },
      { name: "twitter:card", content: "summary" },
    ],
  }),
  component: Index,
});

function Index() {
  return (
    <RequireAuth>
      <Navigate to="/flows" replace />
    </RequireAuth>
  );
}
