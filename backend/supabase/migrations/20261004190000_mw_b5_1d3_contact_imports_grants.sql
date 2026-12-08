begin;

-- Correção da B5.1d2 (B5.1d3, revisão do Codex em 789d6f8, rodada 3) sobre
-- 20261004170000_mw_b5_1d2_consent_trail_grants.sql: contact_imports alimenta a trilha de consentimento.
-- import_contacts_batch copia de contact_imports (consent_source, consented_by, consented_at, terms_version,
-- terms_sha256) para contact_email_consents, e status, total_rows, processed_through e workspace_id decidem se e onde
-- grava. Com INSERT/UPDATE, service_role forjava origem, quem consentiu e hash entre o start e o lote.
-- contact_imports: sem INSERT e UPDATE para public, anon, authenticated e service_role; escrita só pelas RPCs security
-- definer do dono (create_contact_import, start_contact_import, import_contacts_batch). SELECT e grants de função não
-- mudam. contacts, email_suppressions e memberships também decidem quais contatos recebem consentimento, mas são
-- compartilhadas com outros módulos e ficam fora.

revoke insert, update on table manywolf.contact_imports from public, anon, authenticated, service_role;

commit;
