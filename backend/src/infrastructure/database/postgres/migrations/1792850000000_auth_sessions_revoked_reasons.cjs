/**
 * auth_sessions.revoked_reason gains:
 *  - 'email_verification': confirming an emailed token with a new password
 *    revokes every pre-existing session (claim-the-account confirm). The
 *    code already wrote this value, but the CHECK constraint never
 *    accepted it, so that confirm path failed with a constraint
 *    violation (23514) whenever a live session existed.
 *  - 'session_cap': the per-account active-session cap (10) revokes the
 *    oldest sessions when a new login/registration exceeds it.
 *
 * Same pattern as 1792770000000: the old CHECK is found by its definition
 * (generated name does not matter), replaced by a wider one, and running
 * the body twice changes nothing. Every existing row already satisfies
 * the wider list. The pair check (revoked_at IS NULL) =
 * (revoked_reason IS NULL) is untouched.
 *
 * Forward-only. Production (owner-managed Neon, no pgmigrations ledger)
 * gets the same statements as owner-run SQL; schema.sql and
 * schema-sql.ts carry the same reason list for fresh installs.
 */

exports.up = (pgm) => {
  pgm.sql(`
    DO $drop$
    DECLARE
      old_check record;
    BEGIN
      FOR old_check IN
        SELECT conname
          FROM pg_constraint
         WHERE conrelid = 'auth_sessions'::regclass
           AND contype = 'c'
           AND pg_get_constraintdef(oid) LIKE '%revoked_reason = ANY%'
      LOOP
        EXECUTE format('ALTER TABLE auth_sessions DROP CONSTRAINT %I', old_check.conname);
      END LOOP;
    END $drop$;
    ALTER TABLE auth_sessions ADD CONSTRAINT auth_sessions_revoked_reason_check CHECK (revoked_reason IN (
      'logout', 'logout_all', 'password_change', 'password_reset',
      'reuse_detected', 'account_disabled', 'account_deletion', 'user_revoked',
      'email_verification', 'session_cap'
    ));
  `);
};

exports.down = () => {
  throw new Error('auth_sessions revoked reasons migration is forward-only');
};
