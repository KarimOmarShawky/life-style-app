-- Security audit fix: email verification tokens + server-side AI 18+
-- confirmation column.
--
-- OWNER-RUN ONLY. The production database (owner-managed Neon) has no
-- node-pg-migrate ledger, so `npm run migrate:up` must NOT be run there.
-- Run this whole file once in the Neon SQL editor (single transaction).
-- It can run before or after the backend deploy: until it is applied,
-- email-verification endpoints answer 503 and AI egress stays denied
-- (no recorded age confirmation), while AI settings still read/write.
-- Prerequisite: docs/ai/sql/ai-user-settings.sql (ai_user_settings table).
BEGIN;
-- BEGIN MIGRATION BODY
    CREATE TABLE IF NOT EXISTS email_verification_tokens (
      user_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
      token_hash BYTEA NOT NULL UNIQUE CHECK (octet_length(token_hash) = 32),
      expires_at TIMESTAMPTZ NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    ALTER TABLE ai_user_settings ADD COLUMN IF NOT EXISTS age_confirmed_at TIMESTAMPTZ;
    DO $grant$ BEGIN
      IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'lifestyle_app') THEN
        GRANT SELECT, INSERT, UPDATE, DELETE ON email_verification_tokens TO lifestyle_app;
      END IF;
    END $grant$;
-- END MIGRATION BODY
COMMIT;
