begin;

-- Correção da B5.1c (B5.1d, revisão do Codex em f5c3d51) sobre 20261004120000_mw_b5_1c_contact_import_fixes.sql:
-- TRUNCATE manywolf.consent_terms CASCADE passava como service_role e levava junto os consentimentos dos contatos.
-- 1) TRUNCATE revogado de public, anon, authenticated e service_role em consent_terms e contact_email_consents;
-- 2) trigger BEFORE TRUNCATE FOR EACH STATEMENT nas duas, com a função (e o P0001) do trigger de UPDATE e DELETE;
--    TRUNCATE contact_imports CASCADE chega em contact_email_consents e cai nele também;
-- 3) os 3 triggers ENABLE ALWAYS, para dispararem também com session_replication_role = replica.
-- consent_terms_immutable não é recriada; DELETE em contact_email_consents segue como antes.

-- a) sem TRUNCATE para os papéis da API; postgres segue dono e cai no trigger
revoke truncate on table manywolf.consent_terms, manywolf.contact_email_consents
  from public, anon, authenticated, service_role;

-- b) TRUNCATE recusado para qualquer papel, com ou sem CASCADE
create trigger consent_terms_no_truncate before truncate on manywolf.consent_terms
  for each statement execute function manywolf.consent_terms_immutable();
create trigger contact_email_consents_no_truncate before truncate on manywolf.contact_email_consents
  for each statement execute function manywolf.consent_terms_immutable();

-- c) disparam também em session_replication_role = replica
alter table manywolf.consent_terms enable always trigger consent_terms_immutable;
alter table manywolf.consent_terms enable always trigger consent_terms_no_truncate;
alter table manywolf.contact_email_consents enable always trigger contact_email_consents_no_truncate;

commit;
