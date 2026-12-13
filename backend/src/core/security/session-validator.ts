/**
 * src/core/security/session-validator.ts
 *
 * Implements Section 8.1 & 8.2.1: SessionValidator abstraction and PostgreSQL implementation.
 * Performs single-query indexed verification of session and user lifecycle state.
 */

import type pg from 'pg';

export interface AuthenticatedUserContext {
  id: string;
  email: string;
  status: 'active' | 'disabled' | 'pending_deletion';
  timezone: string;
  locale: string;
  weekStart: number;
  defaultCurrency: string;
  pushShowTitles: boolean;
  /**
   * Trust-tier signals for shared-budget fair share (R3-M2). Optional so
   * existing test fakes keep compiling; absence means "untrusted" (the
   * tighter AI budget tier), never trusted. PgSessionValidator always
   * populates both from the users row.
   */
  emailVerified?: boolean | undefined;
  accountCreatedAt?: Date | undefined;
}

export interface ValidatedSessionResult {
  sessionId: string;
  userId: string;
  revokedAt: Date | null;
  absoluteExpiresAt: Date;
  user: AuthenticatedUserContext;
}

export interface SessionValidator {
  validateSession(sid: string, sub: string): Promise<ValidatedSessionResult | null>;
}

export class PgSessionValidator implements SessionValidator {
  constructor(private readonly pool: pg.Pool) {}

  public async validateSession(sid: string, sub: string): Promise<ValidatedSessionResult | null> {
    const query = `
      SELECT 
        s.id AS session_id,
        s.user_id,
        s.revoked_at,
        s.absolute_expires_at,
        u.id AS u_id,
        u.email,
        u.status,
        u.timezone,
        u.locale,
        u.week_start,
        u.default_currency,
        u.push_show_titles,
        u.email_verified_at,
        u.created_at AS u_created_at
      FROM auth_sessions s
      JOIN users u ON u.id = s.user_id
      WHERE s.id = $1 AND s.user_id = $2
      LIMIT 1
    `;

    const res = await this.pool.query(query, [sid, sub]);
    if (res.rows.length === 0) {
      return null;
    }

    const row = res.rows[0];
    return {
      sessionId: row.session_id,
      userId: row.user_id,
      revokedAt: row.revoked_at ? new Date(row.revoked_at) : null,
      absoluteExpiresAt: new Date(row.absolute_expires_at),
      user: {
        id: row.u_id,
        email: row.email,
        status: row.status,
        timezone: row.timezone,
        locale: row.locale,
        weekStart: row.week_start,
        defaultCurrency: row.default_currency,
        pushShowTitles: row.push_show_titles,
        emailVerified: row.email_verified_at !== null && row.email_verified_at !== undefined,
        accountCreatedAt: row.u_created_at ? new Date(row.u_created_at) : undefined
      }
    };
  }
}
