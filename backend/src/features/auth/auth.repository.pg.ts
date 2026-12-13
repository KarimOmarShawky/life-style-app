/**
 * src/features/auth/auth.repository.pg.ts
 *
 * Implements Section 6.3 & 6.7: PostgreSQL implementation of AuthRepository.
 */

import type pg from 'pg';
import type {
  AuthRepository,
  CreateUserData,
  CreateSessionData,
  CreateRefreshTokenData,
  PreviousEmailVerificationToken,
  TokenWithSessionAndUser
} from './auth.repository.js';
import type { UserRow, AuthSession, RefreshTokenRow } from './auth.types.js';

export class PgAuthRepository implements AuthRepository {
  constructor(private readonly pool: pg.Pool) {}

  private getExecutor(client?: pg.PoolClient): pg.Pool | pg.PoolClient {
    return client ?? this.pool;
  }

  public async findUserByEmail(email: string): Promise<UserRow | null> {
    const query = `
      SELECT * FROM users 
      WHERE email = $1::citext 
      LIMIT 1
    `;
    const res = await this.pool.query<UserRow>(query, [email.trim().toLowerCase()]);
    return res.rows[0] ?? null;
  }

  public async findUserById(id: string): Promise<UserRow | null> {
    const query = `
      SELECT * FROM users 
      WHERE id = $1 
      LIMIT 1
    `;
    const res = await this.pool.query<UserRow>(query, [id]);
    return res.rows[0] ?? null;
  }

  public async createUser(data: CreateUserData, client?: pg.PoolClient): Promise<UserRow> {
    const executor = this.getExecutor(client);
    const query = `
      INSERT INTO users (
        email, password_hash, display_name, timezone, locale, default_currency
      ) VALUES ($1::citext, $2, $3, $4, $5, $6)
      RETURNING *
    `;
    const values = [
      data.email.trim().toLowerCase(),
      data.passwordHash,
      data.displayName.trim(),
      data.timezone,
      data.locale,
      data.defaultCurrency
    ];

    const res = await executor.query<UserRow>(query, values);
    return res.rows[0]!;
  }

  public async createSession(
    data: CreateSessionData,
    client?: pg.PoolClient
  ): Promise<AuthSession> {
    const executor = this.getExecutor(client);
    const query = `
      INSERT INTO auth_sessions (
        user_id, absolute_expires_at, device_platform, device_name, app_version, created_ip
      ) VALUES ($1, $2, $3, $4, $5, $6)
      RETURNING 
        id, user_id as "userId", created_at as "createdAt", last_used_at as "lastUsedAt",
        absolute_expires_at as "absoluteExpiresAt", revoked_at as "revokedAt",
        revoked_reason as "revokedReason", device_platform as "devicePlatform",
        device_name as "deviceName", app_version as "appVersion", created_ip as "createdIp"
    `;
    const values = [
      data.userId,
      data.absoluteExpiresAt,
      data.devicePlatform,
      data.deviceName ?? null,
      data.appVersion ?? null,
      data.createdIp ?? null
    ];

    const res = await executor.query<AuthSession>(query, values);
    return res.rows[0]!;
  }

  public async createRefreshToken(
    data: CreateRefreshTokenData,
    client?: pg.PoolClient
  ): Promise<RefreshTokenRow> {
    const executor = this.getExecutor(client);
    const query = `
      INSERT INTO refresh_tokens (
        session_id, user_id, token_hash, expires_at
      ) VALUES ($1, $2, $3, $4)
      RETURNING *
    `;
    const values = [data.sessionId, data.userId, data.tokenHash, data.expiresAt];

    const res = await executor.query<RefreshTokenRow>(query, values);
    return res.rows[0]!;
  }

  public async findRefreshTokenWithSession(
    tokenHash: Buffer
  ): Promise<TokenWithSessionAndUser | null> {
    const query = `
      SELECT 
        rt.id as rt_id, rt.session_id, rt.user_id, rt.token_hash, rt.issued_at,
        rt.expires_at, rt.rotated_at, rt.replaced_by, rt.revoked_at as rt_revoked_at,
        s.id as s_id, s.user_id as s_user_id, s.created_at as s_created_at,
        s.last_used_at, s.absolute_expires_at, s.revoked_at as s_revoked_at,
        s.revoked_reason, s.device_platform, s.device_name, s.app_version, s.created_ip,
        u.*
      FROM refresh_tokens rt
      JOIN auth_sessions s ON s.id = rt.session_id
      JOIN users u ON u.id = rt.user_id
      WHERE rt.token_hash = $1
      LIMIT 1
    `;

    const res = await this.pool.query(query, [tokenHash]);
    if (res.rows.length === 0) {
      return null;
    }

    const row = res.rows[0];
    return {
      token: {
        id: row.rt_id,
        session_id: row.session_id,
        user_id: row.user_id,
        token_hash: row.token_hash,
        issued_at: new Date(row.issued_at),
        expires_at: new Date(row.expires_at),
        rotated_at: row.rotated_at ? new Date(row.rotated_at) : null,
        replaced_by: row.replaced_by,
        revoked_at: row.rt_revoked_at ? new Date(row.rt_revoked_at) : null
      },
      session: {
        id: row.s_id,
        userId: row.s_user_id,
        createdAt: new Date(row.s_created_at),
        lastUsedAt: new Date(row.last_used_at),
        absoluteExpiresAt: new Date(row.absolute_expires_at),
        revokedAt: row.s_revoked_at ? new Date(row.s_revoked_at) : null,
        revokedReason: row.revoked_reason,
        devicePlatform: row.device_platform,
        deviceName: row.device_name,
        appVersion: row.app_version,
        createdIp: row.created_ip
      },
      user: {
        id: row.id,
        email: row.email,
        password_hash: row.password_hash,
        display_name: row.display_name,
        timezone: row.timezone,
        locale: row.locale,
        week_start: row.week_start,
        default_currency: row.default_currency,
        status: row.status,
        email_verified_at: row.email_verified_at ? new Date(row.email_verified_at) : null,
        password_changed_at: new Date(row.password_changed_at),
        last_login_at: row.last_login_at ? new Date(row.last_login_at) : null,
        deletion_scheduled_for: row.deletion_scheduled_for
          ? new Date(row.deletion_scheduled_for)
          : null,
        push_show_titles: row.push_show_titles,
        created_at: new Date(row.created_at),
        updated_at: new Date(row.updated_at)
      }
    };
  }

  public async rotateRefreshToken(
    oldTokenId: string,
    newToken: CreateRefreshTokenData,
    client?: pg.PoolClient
  ): Promise<boolean> {
    const executor = this.getExecutor(client);

    // Atomic update step per Section 8.2.4. The session/user/expiry checks
    // the service made before this transaction are re-checked inside the
    // same statement (refresh TOCTOU): a session revoked, an account
    // disabled, or the token expiring between the read and the rotation
    // must not mint a fresh token for a dead session.
    const updateRes = await executor.query(
      `UPDATE refresh_tokens rt
       SET rotated_at = now()
       WHERE rt.id = $1 AND rt.rotated_at IS NULL AND rt.revoked_at IS NULL
         AND rt.expires_at > now()
         AND EXISTS (
           SELECT 1 FROM auth_sessions s
           JOIN users u ON u.id = s.user_id
           WHERE s.id = rt.session_id AND s.user_id = rt.user_id
             AND s.revoked_at IS NULL AND s.absolute_expires_at > now()
             AND u.status <> 'disabled'
         )`,
      [oldTokenId]
    );

    if (updateRes.rowCount !== 1) {
      return false; // Lost race or already rotated/revoked
    }

    // Insert new refresh token
    const insertRes = await executor.query(
      `INSERT INTO refresh_tokens (
         session_id, user_id, token_hash, expires_at
       ) VALUES ($1, $2, $3, $4)
       RETURNING id`,
      [newToken.sessionId, newToken.userId, newToken.tokenHash, newToken.expiresAt]
    );

    const newTokenId = insertRes.rows[0].id;

    // Link replaced_by and update session last_used_at
    await executor.query(`UPDATE refresh_tokens SET replaced_by = $1 WHERE id = $2`, [
      newTokenId,
      oldTokenId
    ]);

    await executor.query(
      `UPDATE auth_sessions SET last_used_at = now() WHERE id = $1 AND revoked_at IS NULL`,
      [newToken.sessionId]
    );

    return true;
  }

  public async revokeSession(
    sessionId: string,
    reason: string,
    client?: pg.PoolClient
  ): Promise<void> {
    const executor = this.getExecutor(client);
    await executor.query(
      `UPDATE auth_sessions
       SET revoked_at = now(), revoked_reason = $1
       WHERE id = $2 AND revoked_at IS NULL`,
      [reason, sessionId]
    );
    // The session's refresh-token rows die with it (G7): a revoked
    // session must not leave a live-looking token behind.
    await executor.query(
      `UPDATE refresh_tokens SET revoked_at = now()
       WHERE session_id = $1 AND revoked_at IS NULL`,
      [sessionId]
    );
  }

  public async revokeAllUserSessions(
    userId: string,
    reason: string,
    exceptSessionId?: string,
    client?: pg.PoolClient
  ): Promise<void> {
    const executor = this.getExecutor(client);
    let query = `
      UPDATE auth_sessions
      SET revoked_at = now(), revoked_reason = $1
      WHERE user_id = $2 AND revoked_at IS NULL
    `;
    const values: (string | undefined)[] = [reason, userId];
    let tokenQuery = `
      UPDATE refresh_tokens SET revoked_at = now()
      WHERE user_id = $1 AND revoked_at IS NULL
    `;
    const tokenValues: (string | undefined)[] = [userId];

    if (exceptSessionId) {
      query += ` AND id != $3`;
      values.push(exceptSessionId);
      tokenQuery += ` AND session_id != $2`;
      tokenValues.push(exceptSessionId);
    }

    await executor.query(query, values);
    await executor.query(tokenQuery, tokenValues);
  }

  public async updateUserPassword(
    userId: string,
    passwordHash: string,
    client?: pg.PoolClient,
    expectedPasswordHash?: string
  ): Promise<boolean> {
    const executor = this.getExecutor(client);
    // Conditional on the hash the caller verified/read (G2): if a
    // concurrent change/reset already replaced it, this updates zero
    // rows instead of overwriting the newer password.
    const res =
      expectedPasswordHash === undefined
        ? await executor.query(
            `UPDATE users
             SET password_hash = $1, password_changed_at = now(), updated_at = now()
             WHERE id = $2`,
            [passwordHash, userId]
          )
        : await executor.query(
            `UPDATE users
             SET password_hash = $1, password_changed_at = now(), updated_at = now()
             WHERE id = $2 AND password_hash = $3`,
            [passwordHash, userId, expectedPasswordHash]
          );
    return res.rowCount === 1;
  }

  public async enforceSessionCap(
    userId: string,
    maxActiveSessions: number,
    client?: pg.PoolClient
  ): Promise<void> {
    const executor = this.getExecutor(client);
    // Serialize concurrent logins for this account inside the caller's
    // transaction, so two simultaneous logins cannot each keep a
    // different "newest 10" and leave 11+ active.
    await executor.query(`SELECT id FROM users WHERE id = $1 FOR UPDATE`, [userId]);
    await executor.query(
      `WITH ranked AS (
         SELECT id,
                ROW_NUMBER() OVER (ORDER BY created_at DESC, id DESC) AS rn
           FROM auth_sessions
          WHERE user_id = $1 AND revoked_at IS NULL AND absolute_expires_at > now()
       ),
       excess AS (SELECT id FROM ranked WHERE rn > $2),
       revoked AS (
         UPDATE auth_sessions
            SET revoked_at = now(), revoked_reason = 'session_cap'
          WHERE id IN (SELECT id FROM excess) AND revoked_at IS NULL
          RETURNING id
       ),
       tokens AS (
         UPDATE refresh_tokens SET revoked_at = now()
          WHERE session_id IN (SELECT id FROM revoked) AND revoked_at IS NULL
          RETURNING id
       )
       DELETE FROM push_devices WHERE session_id IN (SELECT id FROM revoked)`,
      [userId, maxActiveSessions]
    );
  }

  public async rotateCurrentSessionRefreshToken(
    data: { userId: string; sessionId: string; tokenHash: Buffer; refreshTtlDays: number },
    client?: pg.PoolClient
  ): Promise<Date | null> {
    const executor = this.getExecutor(client);
    // Lock the session row: rotation, revocation and the cap all
    // serialize on it inside the caller's transaction.
    const sessionRes = await executor.query<{ absolute_expires_at: Date }>(
      `SELECT absolute_expires_at FROM auth_sessions
        WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL
          AND absolute_expires_at > now()
        FOR UPDATE`,
      [data.sessionId, data.userId]
    );
    const session = sessionRes.rows[0];
    if (!session) return null;

    const oldRes = await executor.query<{ id: string }>(
      `SELECT id FROM refresh_tokens
        WHERE session_id = $1 AND user_id = $2
          AND rotated_at IS NULL AND revoked_at IS NULL AND expires_at > now()
        ORDER BY issued_at DESC, id DESC
        LIMIT 1
        FOR UPDATE`,
      [data.sessionId, data.userId]
    );
    const oldTokenId = oldRes.rows[0]?.id;

    const expiresAt = new Date(
      Math.min(
        Date.now() + data.refreshTtlDays * 24 * 60 * 60 * 1000,
        new Date(session.absolute_expires_at).getTime()
      )
    );
    // Mark the old token rotated BEFORE inserting its replacement:
    // idx_refresh_tokens_active_session allows only one active
    // (rotated_at IS NULL AND revoked_at IS NULL) token per session, so
    // inserting first violates the partial unique index (23505 -> 409)
    // whenever the session already has a live token. Same order as
    // rotateRefreshToken above; the caller's transaction rolls the
    // rotation back if the insert then fails.
    if (oldTokenId) {
      await executor.query(`UPDATE refresh_tokens SET rotated_at = now() WHERE id = $1`, [
        oldTokenId
      ]);
    }
    const insertRes = await executor.query<{ id: string }>(
      `INSERT INTO refresh_tokens (session_id, user_id, token_hash, expires_at)
       VALUES ($1, $2, $3, $4)
       RETURNING id`,
      [data.sessionId, data.userId, data.tokenHash, expiresAt]
    );
    if (oldTokenId) {
      await executor.query(`UPDATE refresh_tokens SET replaced_by = $1 WHERE id = $2`, [
        insertRes.rows[0]!.id,
        oldTokenId
      ]);
    }
    await executor.query(
      `UPDATE auth_sessions SET last_used_at = now() WHERE id = $1 AND revoked_at IS NULL`,
      [data.sessionId]
    );
    return expiresAt;
  }

  public async updateLastLogin(userId: string, client?: pg.PoolClient): Promise<void> {
    await this.getExecutor(client).query(
      `UPDATE users SET last_login_at = now(), updated_at = now() WHERE id = $1`,
      [userId]
    );
  }

  public async deleteSessionPushDevices(sessionId: string, client?: pg.PoolClient): Promise<void> {
    const executor = this.getExecutor(client);
    await executor.query(`DELETE FROM push_devices WHERE session_id = $1`, [sessionId]);
  }

  public async deleteAllUserPushDevices(
    userId: string,
    exceptSessionId?: string,
    client?: pg.PoolClient
  ): Promise<void> {
    const executor = this.getExecutor(client);
    let query = `DELETE FROM push_devices WHERE user_id = $1`;
    const values: (string | undefined)[] = [userId];

    if (exceptSessionId) {
      query += ` AND session_id != $2`;
      values.push(exceptSessionId);
    }

    await executor.query(query, values);
  }

  public async replaceEmailVerificationToken(
    userId: string,
    tokenHash: Buffer,
    expiresAt: Date
  ): Promise<PreviousEmailVerificationToken | null> {
    // One live token per account: issuing a new one invalidates the old.
    // The previous token is returned so the caller can restore it when
    // the mail send fails (the account must not be left holding a token
    // that was never delivered while the delivered one is dead).
    const res = await this.pool.query<{
      prev_token_hash: Buffer | null;
      prev_expires_at: Date | null;
    }>(
      `WITH previous AS (
         SELECT token_hash, expires_at FROM email_verification_tokens WHERE user_id = $1
       ),
       upserted AS (
         INSERT INTO email_verification_tokens (user_id, token_hash, expires_at)
         VALUES ($1, $2, $3)
         ON CONFLICT (user_id) DO UPDATE SET
           token_hash = EXCLUDED.token_hash,
           expires_at = EXCLUDED.expires_at,
           created_at = now()
         RETURNING user_id
       )
       SELECT (SELECT token_hash FROM previous) AS prev_token_hash,
              (SELECT expires_at FROM previous) AS prev_expires_at
         FROM upserted`,
      [userId, tokenHash, expiresAt]
    );
    const row = res.rows[0];
    if (!row?.prev_token_hash || !row.prev_expires_at) return null;
    return { tokenHash: row.prev_token_hash, expiresAt: new Date(row.prev_expires_at) };
  }

  public async restoreEmailVerificationToken(
    userId: string,
    previous: PreviousEmailVerificationToken | null,
    failedTokenHash: Buffer
  ): Promise<void> {
    // Conditional on the failed token still being stored: if a newer
    // token was issued meanwhile, it wins and nothing is restored.
    if (previous) {
      await this.pool.query(
        `UPDATE email_verification_tokens
            SET token_hash = $2, expires_at = $3
          WHERE user_id = $1 AND token_hash = $4`,
        [userId, previous.tokenHash, previous.expiresAt, failedTokenHash]
      );
    } else {
      await this.pool.query(
        `DELETE FROM email_verification_tokens WHERE user_id = $1 AND token_hash = $2`,
        [userId, failedTokenHash]
      );
    }
  }

  public async consumeEmailVerificationToken(
    tokenHash: Buffer,
    passwordHash?: string
  ): Promise<string | null> {
    const client = await this.pool.connect();
    try {
      await client.query('BEGIN');
      // Single-use: the row is deleted in the same transaction that marks
      // the account verified, so a token can never be replayed.
      // A disabled account cannot claim/verify itself back to life:
      // the token is left unconsumed and the caller sees the generic
      // invalid-or-expired answer.
      const consumed = await client.query<{ user_id: string }>(
        `DELETE FROM email_verification_tokens t
         USING users u
         WHERE t.token_hash = $1 AND t.expires_at > now()
           AND u.id = t.user_id AND u.status <> 'disabled'
         RETURNING t.user_id`,
        [tokenHash]
      );
      const userId = consumed.rows[0]?.user_id;
      if (!userId) {
        await client.query('ROLLBACK');
        return null;
      }
      if (passwordHash) {
        // Claim-the-account confirm (R3-M3): the email holder sets the
        // password; any session issued before verification (e.g. from
        // before the gate was enabled) is revoked in the same tx.
        await client.query(
          `UPDATE users SET email_verified_at = COALESCE(email_verified_at, now()),
             password_hash = $2, password_changed_at = now(), updated_at = now()
           WHERE id = $1`,
          [userId, passwordHash]
        );
        await client.query(
          `UPDATE auth_sessions SET revoked_at = now(),
             revoked_reason = 'email_verification'
           WHERE user_id = $1 AND revoked_at IS NULL`,
          [userId]
        );
        await client.query(
          `UPDATE refresh_tokens SET revoked_at = now()
           WHERE user_id = $1 AND revoked_at IS NULL`,
          [userId]
        );
        await client.query(`DELETE FROM push_devices WHERE user_id = $1`, [userId]);
      } else {
        await client.query(
          `UPDATE users SET email_verified_at = COALESCE(email_verified_at, now()),
             updated_at = now()
           WHERE id = $1`,
          [userId]
        );
      }
      await client.query('COMMIT');
      return userId;
    } catch (err) {
      await client.query('ROLLBACK').catch(() => undefined);
      throw err;
    } finally {
      client.release();
    }
  }
}
