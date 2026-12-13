/**
 * src/features/auth/auth.repository.ts
 *
 * Implements Section 4.3 & 6.3: AuthRepository Interface.
 */

import type pg from 'pg';
import type { UserRow, AuthSession, RefreshTokenRow } from './auth.types.js';

export interface CreateUserData {
  email: string;
  passwordHash: string;
  displayName: string;
  timezone: string;
  locale: string;
  defaultCurrency: string;
}

export interface CreateSessionData {
  userId: string;
  absoluteExpiresAt: Date;
  devicePlatform: 'ios' | 'android' | 'unknown';
  deviceName?: string | undefined;
  appVersion?: string | undefined;
  createdIp?: string | undefined;
}

export interface CreateRefreshTokenData {
  sessionId: string;
  userId: string;
  tokenHash: Buffer;
  expiresAt: Date;
}

export interface PreviousEmailVerificationToken {
  tokenHash: Buffer;
  expiresAt: Date;
}

export interface TokenWithSessionAndUser {
  token: RefreshTokenRow;
  session: AuthSession;
  user: UserRow;
}

export interface AuthRepository {
  findUserByEmail(email: string): Promise<UserRow | null>;
  findUserById(id: string): Promise<UserRow | null>;
  createUser(data: CreateUserData, client?: pg.PoolClient): Promise<UserRow>;
  createSession(data: CreateSessionData, client?: pg.PoolClient): Promise<AuthSession>;
  createRefreshToken(
    data: CreateRefreshTokenData,
    client?: pg.PoolClient
  ): Promise<RefreshTokenRow>;
  findRefreshTokenWithSession(tokenHash: Buffer): Promise<TokenWithSessionAndUser | null>;
  rotateRefreshToken(
    oldTokenId: string,
    newToken: CreateRefreshTokenData,
    client?: pg.PoolClient
  ): Promise<boolean>;
  /** Revokes the session and its refresh-token rows. */
  revokeSession(sessionId: string, reason: string, client?: pg.PoolClient): Promise<void>;
  /** Revokes the account's sessions (except one, if given) and their refresh-token rows. */
  revokeAllUserSessions(
    userId: string,
    reason: string,
    exceptSessionId?: string,
    client?: pg.PoolClient
  ): Promise<void>;
  /**
   * Conditional password update (G2): when `expectedPasswordHash` is
   * given the row only changes if it still holds that hash, so a
   * concurrent password change/reset is never silently overwritten by
   * a stale read (rehash-on-login, change, reset). Returns whether a
   * row was updated; false means the password changed underneath.
   */
  updateUserPassword(
    userId: string,
    passwordHash: string,
    client?: pg.PoolClient,
    expectedPasswordHash?: string
  ): Promise<boolean>;
  /**
   * Session cap (G5): revokes the oldest active sessions (and their
   * refresh tokens / push devices) beyond `maxActiveSessions`, keeping
   * the newest ones. Runs inside the login/register transaction.
   */
  enforceSessionCap(
    userId: string,
    maxActiveSessions: number,
    client?: pg.PoolClient
  ): Promise<void>;
  /**
   * Rotates the current session's live refresh token (G6, password
   * change): the old token is marked rotated, the new one inserted and
   * linked, all in the caller's transaction. Returns the new token's
   * expiry (capped at the session's absolute expiry), or null when the
   * session is not an active session of the account.
   */
  rotateCurrentSessionRefreshToken(
    data: { userId: string; sessionId: string; tokenHash: Buffer; refreshTtlDays: number },
    client?: pg.PoolClient
  ): Promise<Date | null>;
  updateLastLogin(userId: string, client?: pg.PoolClient): Promise<void>;
  deleteSessionPushDevices(sessionId: string, client?: pg.PoolClient): Promise<void>;
  /**
   * Optional capability (email verification): present on the PostgreSQL
   * repository; absent in older test fakes. The service fails closed with
   * 503 when the capability or its table is unavailable.
   */
  /**
   * Replaces the account's live verification token, returning the
   * previous one (or null) so a failed mail send can restore it
   * instead of leaving the account with a token nobody received.
   */
  replaceEmailVerificationToken?(
    userId: string,
    tokenHash: Buffer,
    expiresAt: Date
  ): Promise<PreviousEmailVerificationToken | null>;
  /**
   * Undoes a replace whose mail send failed: restores `previous` (or
   * deletes the row when there was none), but only while the stored
   * token is still the failed one — a newer token is never clobbered.
   */
  restoreEmailVerificationToken?(
    userId: string,
    previous: PreviousEmailVerificationToken | null,
    failedTokenHash: Buffer
  ): Promise<void>;
  /**
   * Atomically consume a token and mark the account verified. When
   * `passwordHash` is given (R3-M3 claim-the-account confirm), it becomes
   * the account password and every existing session is revoked in the
   * same transaction, so a pre-registered attacker's credentials/session
   * never survive the email holder's confirmation.
   */
  consumeEmailVerificationToken?(tokenHash: Buffer, passwordHash?: string): Promise<string | null>;
  deleteAllUserPushDevices(
    userId: string,
    exceptSessionId?: string,
    client?: pg.PoolClient
  ): Promise<void>;
}
