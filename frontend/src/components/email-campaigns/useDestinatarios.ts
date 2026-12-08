// Quem vai receber a campanha nova de e-mail (B31, Manywolf docs/lovable-prompts/email-8.md Parte 2): uma página da
// lista (50, pelo cursor "proximo") com a busca no nome e no e-mail, e a conferência dos tirados na troca de tags.
import { useQuery } from "@tanstack/react-query";

import { useWorkspace } from "@/hooks/useWorkspace";
import { listEmailAudienceContacts } from "@/lib/api";

/** Uma página de quem receberia pelas tags; trocar a busca ou as tags não reaproveita a página de antes. */
export function useDestinatarios(tagAny: string[], busca: string, after: string | null) {
  const { active } = useWorkspace();
  const workspaceId = active?.id ?? null;
  const tags = [...tagAny].sort();
  return useQuery({
    queryKey: ["email-destinatarios", workspaceId, tags, busca, after],
    queryFn: () => listEmailAudienceContacts(workspaceId!, tags, busca, after),
    enabled: Boolean(workspaceId) && tags.length > 0,
    retry: false,
  });
}

/** Os tirados (contact_id → e-mail) que ainda estão na audiência destas tags: cada um buscado pelo e-mail, 10 por
 *  vez. Quem saiu da audiência sai da conta (o servidor guardaria sem efeito). */
export async function tiradosNaAudiencia(
  workspaceId: string,
  tagAny: string[],
  tirados: Map<string, string>,
): Promise<Map<string, string>> {
  const ficam = new Map<string, string>();
  const lista = [...tirados];
  for (let i = 0; i < lista.length; i += 10) {
    await Promise.all(
      lista.slice(i, i + 10).map(async ([id, email]) => {
        const r = await listEmailAudienceContacts(workspaceId, tagAny, email, null, 100);
        if (r.contatos.some((c) => c.contact_id === id)) ficam.set(id, email);
      }),
    );
  }
  return ficam;
}
