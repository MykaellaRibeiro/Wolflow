begin;

-- Correção da B5.1d (B5.1d2, revisão do Codex em 8033091, rodada 2) sobre 20261004150000_mw_b5_1d_consent_truncate.sql:
-- a trilha de consentimento (consent_terms + contact_email_consents) fecha por GRANT, não por trigger de DELETE (que
-- bloquearia a cascata legítima de contato e workspace):
-- 1) consent_terms e contact_email_consents: sem INSERT, UPDATE, DELETE, TRUNCATE, TRIGGER e REFERENCES para public,
--    anon, authenticated e service_role; escrita só pelas RPCs security definer do dono (import_contacts_batch);
-- 2) contact_imports: sem DELETE, TRUNCATE, TRIGGER e REFERENCES (DELETE apagava consentimentos por cascata); INSERT e
--    UPDATE ficam;
-- TRIGGER fechado porque um trigger criado por service_role rodaria como postgres dentro do import_contacts_batch.
-- SELECT e grants de função não mudam. A ação de FK (cascata de contato e workspace) roda como dono e segue.

revoke insert, update, delete, truncate, trigger, references
  on table manywolf.consent_terms, manywolf.contact_email_consents
  from public, anon, authenticated, service_role;
revoke delete, truncate, trigger, references
  on table manywolf.contact_imports
  from public, anon, authenticated, service_role;

commit;
