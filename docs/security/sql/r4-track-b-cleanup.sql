-- Round 4 track B cleanup (R3-L10): idempotent convergence for databases
-- that ran the email-verification / recurrence-bounds migrations in
-- their original form.
--
-- OWNER-RUN ONLY. The production database (owner-managed Neon) has no
-- node-pg-migrate ledger, so `npm run migrate:up` must NOT be run there.
-- Run this whole file once in the Neon SQL editor (single transaction).
-- Safe to re-run. Prerequisite: users and recurrences tables exist.
BEGIN;
-- BEGIN MIGRATION BODY
    CREATE TABLE IF NOT EXISTS email_verification_tokens (
      user_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
      token_hash BYTEA NOT NULL UNIQUE CHECK (octet_length(token_hash) = 32),
      expires_at TIMESTAMPTZ NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT now()
    );
    DO $grant$ BEGIN
      IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'lifestyle_app') THEN
        GRANT SELECT, INSERT, UPDATE, DELETE ON email_verification_tokens TO lifestyle_app;
      END IF;
    END $grant$;

    UPDATE recurrences
    SET by_weekday = (
      SELECT ARRAY(SELECT DISTINCT d FROM unnest(by_weekday) AS d WHERE d BETWEEN 1 AND 7 ORDER BY d)
    )
    WHERE by_weekday IS NOT NULL;

    DO $constraint$ BEGIN
      IF NOT EXISTS (
        SELECT FROM pg_constraint WHERE conname = 'recurrences_by_weekday_cardinality'
      ) THEN
        ALTER TABLE recurrences
          ADD CONSTRAINT recurrences_by_weekday_cardinality
          CHECK (by_weekday IS NULL OR cardinality(by_weekday) <= 7);
      END IF;
    END $constraint$;
-- END MIGRATION BODY
COMMIT;
