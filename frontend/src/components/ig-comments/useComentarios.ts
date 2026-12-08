// Comentários de um post (Edge mw-ig-comments) e as ações de moderação. Depois de cada ação a lista é lida de novo.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";

import {
  createIgComment,
  deleteIgComment,
  hideIgComment,
  listIgComments,
  replyIgComment,
} from "@/lib/api";

export function useComentarios(accountId: string | null, mediaId: string | null) {
  const client = useQueryClient();
  const key = ["ig-comments", accountId, mediaId];
  const lista = useQuery({
    queryKey: key,
    queryFn: () => listIgComments(accountId!, mediaId!),
    enabled: Boolean(accountId && mediaId),
    retry: false,
    // O Instagram demora um instante para listar o que acabou de ser feito: sem cache velho entre posts.
    staleTime: 0,
  });
  const reler = () => client.invalidateQueries({ queryKey: key });
  const comentar = useMutation({
    mutationFn: (text: string) => createIgComment(accountId!, mediaId!, text),
    onSuccess: reler,
  });
  const responder = useMutation({
    mutationFn: (a: { commentId: string; text: string }) =>
      replyIgComment(accountId!, a.commentId, a.text),
    onSuccess: reler,
  });
  const ocultar = useMutation({
    mutationFn: (a: { commentId: string; hidden: boolean }) =>
      hideIgComment(accountId!, a.commentId, a.hidden),
    onSuccess: reler,
  });
  const apagar = useMutation({
    mutationFn: (commentId: string) => deleteIgComment(accountId!, commentId),
    onSuccess: reler,
  });
  return { lista, comentar, responder, ocultar, apagar, reler };
}
