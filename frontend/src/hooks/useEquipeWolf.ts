// Equipe Wolf (B38, Manywolf docs/recados-front.md:850-854): só o login @wolfgestao.com pode ser equipe, e só depois
// de confirmar o código do WolFlow. Outro domínio nem pergunta ao banco: entra como membro comum.
import { useQuery } from "@tanstack/react-query";

import { isWolfStaff } from "@/lib/api";

export const ehEmailWolf = (email: string | null | undefined) =>
  /@wolfgestao\.com$/i.test((email ?? "").trim());

export function useEquipeWolf(userId: string | null, email: string | null | undefined) {
  const wolf = ehEmailWolf(email);
  const query = useQuery({
    queryKey: ["equipe-wolf", userId],
    queryFn: isWolfStaff,
    enabled: Boolean(userId) && wolf,
    retry: false,
    staleTime: Infinity,
  });
  return {
    /** O login é @wolfgestao.com (pode ser equipe). */
    wolf,
    /** Equipe verificada (false para outro domínio). */
    equipe: wolf && query.data === true,
    carregando: wolf && query.isPending,
    erro: wolf ? query.error : null,
    reler: () => query.refetch(),
  };
}
