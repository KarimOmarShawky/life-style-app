/**
 * Round 4 track B cleanup (R3-L10) for databases that already ran the
 * earlier migrations in their original form:
 *  - email_verification_tokens may already exist from manual SQL; the
 *    original migration's plain table creation would fail there. The
 *    original file now uses IF NOT EXISTS for fresh installs; this
 *    migration makes already-migrated databases converge too.
 *  - The recurrence bounds migration only normalized by_weekday rows
 *    with cardinality > 7, leaving duplicates / out-of-range values in
 *    smaller arrays. Normalize every row (dedupe, clamp to ISO 1..7,
 *    sort) and ensure the cardinality constraint exists.
 *
 * Idempotent and forward-only. Production (owner-managed Neon, no
 * pgmigrations ledger) gets the same statements from
 * docs/security/sql/r4-track-b-cleanup.sql.
 */

exports.up = (pgm) => {
  pgm.sql(`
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
  `);
};

exports.down = () => {
  throw new Error('R4 track B cleanup migration is forward-only');
};
