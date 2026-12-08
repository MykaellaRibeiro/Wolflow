begin;

-- B24a (pedido do front, 10/11; decidido pelo tech lead): a caixa de entrada liga a mensagem pending ao run em
-- waiting_input (recados-front, bloco 14, da B24). messages.run_id (20260925200000:5-8, FK para flow_runs) passa a ser
-- legível por authenticated. Só o SELECT dessa coluna: as linhas continuam filtradas pela policy messages_select_member
-- (20260924182200:240, só o workspace do membro); nenhuma policy, RLS, publicação ou outra coluna muda. Com o grant, o
-- evento do Realtime da messages (20260929200000) passa a levar run_id para quem já recebe a linha. O grant é
-- idempotente: o 2º apply não muda nada.
grant select (run_id) on manywolf.messages to authenticated;

commit;
