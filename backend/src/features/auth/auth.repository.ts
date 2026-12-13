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
  revokeSession(sessionId: string, reason: string, client?: pg.PoolClient): Promise<void>;
  revokeAllUserSessions(
    userId: string,
    reason: string,
    exceptSessionId?: string,
    client?: pg.PoolClient
  ): Promise<void>;
  updateUserPassword(userId: string, passwordHash: string, client?: pg.PoolClient): Promise<void>;
  updateLastLogin(userId: string, client?: pg.PoolClient): Promise<void>;
  deleteSessionPushDevices(sessionId: string, client?: pg.PoolClient): Promise<void>;
  /**
   * Optional capability (email verification): present on the PostgreSQL
   * repository; absent in older test fakes. The service fails closed with
   * 503 when the capability or its table is unavailable.
   */
  replaceEmailVerificationToken?(userId: string, tokenHash: Buffer, expiresAt: Date): Promise<void>;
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
