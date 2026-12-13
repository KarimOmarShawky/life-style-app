/**
 * Security audit fix (auth/AI scope):
 *  - email_verification_tokens: one live, single-use, hashed token per
 *    account (24 h expiry enforced in code). email_verified_at on users
 *    existed since the identity migration but was never set.
 *  - ai_user_settings.age_confirmed_at: server-side record of the 18+
 *    confirmation for AI egress (was a client-only boolean, D-05).
 *
 * Forward-only. Production (owner-managed Neon, no pgmigrations ledger)
 * gets the same statements from
 * docs/security/sql/email-verification-and-ai-age.sql.
 */

exports.up = (pgm) => {
  pgm.sql(`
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
  `);
};

exports.down = () => {
  throw new Error('Email verification / AI age migration is forward-only');
};
