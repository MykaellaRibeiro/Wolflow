-- wa_participant_is_admin nunca NULL (B4.2b2, 20261016130000): texto, objeto sem marca, admin null, isAdmin false,
-- isSuperAdmin false, nulo e não objeto dão false; admin 'admin' ou 'superadmin', isAdmin true e isSuperAdmin true dão
-- true. O groups.upsert com membro comum fica em tests/b4_2b_wa_group_sync.sql (seção 2).
do $$
declare
  v_item jsonb;
begin
  foreach v_item in array array[
    to_jsonb('5599999999999@s.whatsapp.net'::text),
    jsonb_build_object('id', '123@lid'),
    jsonb_build_object('id', '123@lid', 'admin', null),
    jsonb_build_object('id', '123@lid', 'admin', 'member'),
    jsonb_build_object('id', '123@lid', 'isAdmin', false, 'isSuperAdmin', false),
    jsonb_build_object('id', '123@lid', 'isAdmin', 'true'),
    'null'::jsonb,
    '[]'::jsonb]
  loop
    if manywolf.wa_participant_is_admin(v_item) is distinct from false then
      raise exception 'FALHOU: % deu % (esperado false)', v_item, coalesce(manywolf.wa_participant_is_admin(v_item)::text, 'NULL');
    end if;
  end loop;
  if manywolf.wa_participant_is_admin(null) is distinct from false then
    raise exception 'FALHOU: SQL NULL deu NULL';
  end if;
  foreach v_item in array array[
    jsonb_build_object('id', '123@lid', 'admin', 'admin'),
    jsonb_build_object('id', '123@lid', 'admin', 'superadmin'),
    jsonb_build_object('id', '123@lid', 'isAdmin', true),
    jsonb_build_object('id', '123@lid', 'isAdmin', false, 'isSuperAdmin', true)]
  loop
    if manywolf.wa_participant_is_admin(v_item) is distinct from true then
      raise exception 'FALHOU: % deu % (esperado true)', v_item, coalesce(manywolf.wa_participant_is_admin(v_item)::text, 'NULL');
    end if;
  end loop;

  raise exception 'OK: wa_participant_is_admin com texto, objeto sem marca, admin null, admin member, isAdmin e isSuperAdmin false, isAdmin em texto, null, lista e SQL NULL dão false; admin admin e superadmin, isAdmin true e isSuperAdmin true dão true (rollback proposital)';
end
$$;
