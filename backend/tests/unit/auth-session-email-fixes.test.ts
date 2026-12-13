/**
 * G1/G2/G5/G6/G7 + email-gate hardening + F1/F2 (backend fixes round).
 * In-memory fakes and SQL capture only; no database or SMTP.
 */
import { readFileSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, it, expect, vi, afterEach } from 'vitest';
import express from 'express';
import request from 'supertest';
import type pg from 'pg';
import { validateEnv } from '../../src/config/env.js';
import { resolveEmailSecure } from '../../src/infrastructure/external/email-sender.js';
import { createAuthenticateMiddleware } from '../../src/core/middleware/authenticate.js';
import { AuthService, MAX_ACTIVE_SESSIONS } from '../../src/features/auth/auth.service.js';
import { PgAuthRepository } from '../../src/features/auth/auth.repository.pg.js';
import { createAuthRouter } from '../../src/features/auth/auth.routes.js';
import { MemoryRateLimiter } from '../../src/core/middleware/rate-limiter.js';
import { globalErrorHandler } from '../../src/core/middleware/error-handler.js';
import { processPurge } from '../../src/jobs/job-processors.js';
import { buildContainer } from '../../src/container.js';
import { SCHEMA_SQL } from '../../src/infrastructure/database/postgres/schema-sql.js';

const backendRoot = resolve(dirname(fileURLToPath(import.meta.url)), '../..');

function setGate(required: boolean): void {
  validateEnv({ ...process.env, REQUIRE_EMAIL_VERIFICATION: required ? 'true' : 'false' });
}
afterEach(() => setGate(false));

const baseEnv = {
  NODE_ENV: 'test',
  DATABASE_URL: 'postgresql://lifestyle_app@localhost:5432/lifestyle_test',
  REDIS_URL: 'redis://localhost:6379',
  JWT_ACCESS_SECRET: 'unit-jwt-secret-with-enough-length-0123456789',
  OTP_HMAC_SECRET: 'unit-otp-secret-with-enough-length-0123456789'
};
const prodEnv = {
  ...baseEnv,
  NODE_ENV: 'production',
  DATABASE_URL: 'postgresql://lifestyle_app@db.example.com:5432/lifestyle',
  DATABASE_SSL: 'true',
  REDIS_URL: 'redis://:Str0ng-Redis-pass-42@redis.example.com:6379',
  JWT_ACCESS_SECRET: 'Xk9$mQ2!vR7#zL4&pW8@nB3^cF6*dH1s',
  OTP_HMAC_SECRET: 'Qw7!eR4@tY9#uI2$oP5%aS8^dF3&gH6j',
  EMAIL_HOST: 'smtp.example.com',
  EMAIL_USER: 'mailer',
  EMAIL_PASSWORD: 'smtp-password'
};

describe('env: NODE_ENV fail-fast, strict boolean, SMTP guard, EMAIL_SECURE (F2 + email)', () => {
  it('refuses to start without NODE_ENV (no development default)', () => {
    const { NODE_ENV: _omit, ...withoutNodeEnv } = baseEnv;
    expect(() => validateEnv(withoutNodeEnv)).toThrow(/NODE_ENV/);
  });

  it('parses REQUIRE_EMAIL_VERIFICATION strictly', () => {
    expect(
      validateEnv({ ...baseEnv, REQUIRE_EMAIL_VERIFICATION: 'true' }).REQUIRE_EMAIL_VERIFICATION
    ).toBe(true);
    expect(
      validateEnv({ ...baseEnv, REQUIRE_EMAIL_VERIFICATION: 'false' }).REQUIRE_EMAIL_VERIFICATION
    ).toBe(false);
    expect(validateEnv(baseEnv).REQUIRE_EMAIL_VERIFICATION).toBe(false);
    for (const bad of ['yes', '1', 'TRUE', 'on', '']) {
      expect(() => validateEnv({ ...baseEnv, REQUIRE_EMAIL_VERIFICATION: bad }), bad).toThrow(
        /REQUIRE_EMAIL_VERIFICATION/
      );
    }
  });

  it('production + gate + localhost/mailpit/missing creds fails startup', () => {
    for (const patch of [
      { EMAIL_HOST: 'localhost' },
      { EMAIL_HOST: 'mailpit' },
      { EMAIL_HOST: '127.0.0.1' },
      { EMAIL_USER: '', EMAIL_PASSWORD: '' }
    ]) {
      expect(
        () => validateEnv({ ...prodEnv, REQUIRE_EMAIL_VERIFICATION: 'true', ...patch }),
        JSON.stringify(patch)
      ).toThrow(/REQUIRE_EMAIL_VERIFICATION=true requires real SMTP/);
    }
    // Real SMTP + gate passes; capture sink without the gate still passes.
    expect(
      validateEnv({ ...prodEnv, REQUIRE_EMAIL_VERIFICATION: 'true' }).REQUIRE_EMAIL_VERIFICATION
    ).toBe(true);
  });

  it('development + gate + Mailpit warns but starts', () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => undefined);
    try {
      const env = validateEnv({
        ...baseEnv,
        NODE_ENV: 'development',
        REQUIRE_EMAIL_VERIFICATION: 'true',
        EMAIL_HOST: 'mailpit'
      });
      expect(env.REQUIRE_EMAIL_VERIFICATION).toBe(true);
      expect(warn).toHaveBeenCalledWith(expect.stringContaining('REQUIRE_EMAIL_VERIFICATION=true'));
    } finally {
      warn.mockRestore();
    }
  });

  it('EMAIL_USER/EMAIL_PASSWORD are both-or-neither in every environment', () => {
    expect(() => validateEnv({ ...baseEnv, EMAIL_USER: 'mailer' })).toThrow(/both or neither/);
    expect(() => validateEnv({ ...baseEnv, EMAIL_PASSWORD: 'secret' })).toThrow(/both or neither/);
    expect(
      validateEnv({ ...baseEnv, EMAIL_USER: 'mailer', EMAIL_PASSWORD: 'secret' }).EMAIL_USER
    ).toBe('mailer');
  });

  it('EMAIL_SECURE auto|true|false resolves implicit TLS', () => {
    expect(validateEnv(baseEnv).EMAIL_SECURE).toBe('auto');
    expect(() => validateEnv({ ...baseEnv, EMAIL_SECURE: 'yes' })).toThrow(/EMAIL_SECURE/);
    expect(resolveEmailSecure('auto', 465)).toBe(true);
    expect(resolveEmailSecure('auto', 587)).toBe(false);
    expect(resolveEmailSecure('true', 587)).toBe(true);
    expect(resolveEmailSecure('false', 465)).toBe(false);
  });
});

describe('G1: email_verification / session_cap revoked reasons', () => {
  it('migration 179285 widens the CHECK following the 179277 pattern', () => {
    const migration = readFileSync(
      resolve(
        backendRoot,
        'src/infrastructure/database/postgres/migrations/1792850000000_auth_sessions_revoked_reasons.cjs'
      ),
      'utf8'
    );
    expect(migration).toContain("LIKE '%revoked_reason = ANY%'");
    expect(migration).toContain("'email_verification', 'session_cap'");
    expect(migration).toContain("'user_revoked'");
    expect(migration).toMatch(/exports\.down = \(\) => \{\n\s*throw new Error/);
    expect(SCHEMA_SQL).toContain("'email_verification', 'session_cap'");
  });
});

function fixture(overrides: Record<string, unknown> = {}) {
  const now = new Date();
  const user = {
    id: 'user-1',
    email: 'unit@example.test',
    password_hash: 'stored-hash',
    display_name: 'Unit',
    timezone: 'UTC',
    locale: 'en',
    week_start: 1,
    default_currency: 'USD',
    status: 'active',
    email_verified_at: null as Date | null,
    password_changed_at: now,
    last_login_at: null,
    deletion_scheduled_for: null,
    push_show_titles: false,
    created_at: now,
    updated_at: now
  };
  const repo = {
    findUserByEmail: vi.fn(async () => user),
    findUserById: vi.fn(async () => user),
    createUser: vi.fn(async () => user),
    createSession: vi.fn(async () => ({ id: 'session-1' })),
    createRefreshToken: vi.fn(async () => ({})),
    findRefreshTokenWithSession: vi.fn(async () => null),
    rotateRefreshToken: vi.fn(async () => true),
    revokeSession: vi.fn(async () => {}),
    revokeAllUserSessions: vi.fn(async () => {}),
    updateUserPassword: vi.fn(async () => true),
    enforceSessionCap: vi.fn(async () => {}),
    rotateCurrentSessionRefreshToken: vi.fn(async () => new Date(Date.now() + 60_000)),
    updateLastLogin: vi.fn(async () => {}),
    deleteSessionPushDevices: vi.fn(async () => {}),
    deleteAllUserPushDevices: vi.fn(async () => {}),
    replaceEmailVerificationToken: vi.fn(async () => null),
    restoreEmailVerificationToken: vi.fn(async () => {}),
    consumeEmailVerificationToken: vi.fn(async () => 'user-1'),
    ...overrides
  };
  const queries: string[] = [];
  const client = {
    query: vi.fn(async (sql: string) => {
      queries.push(sql);
      return { rows: [], rowCount: 0 };
    }),
    release: vi.fn()
  };
  const pool = { connect: vi.fn(async () => client) };
  const email = {
    sendPasswordResetEmail: vi.fn(async () => {}),
    sendReminderEmail: vi.fn(async () => {}),
    sendEmailVerificationEmail: vi.fn(async () => {})
  };
  const hasher = {
    hash: vi.fn(async () => 'new-hash'),
    verify: vi.fn(async () => true),
    dummyVerify: vi.fn(async () => false),
    needsRehash: vi.fn(() => false)
  };
  const service = new AuthService(
    repo as never,
    pool as never,
    hasher as never,
    {
      signAccessToken: vi.fn(async () => ({ token: 'access', expiresAt: new Date() })),
      verifyAccessToken: vi.fn(async () => ({ sub: 'user-1', sid: 'session-1' }))
    } as never,
    { verifyAndConsumeCode: vi.fn(async () => true) } as never,
    email as never,
    { log: vi.fn(async () => {}) } as never
  );
  return { service, repo, email, user, hasher, client, queries };
}

describe('G2: conditional password updates', () => {
  it('login rehash is conditional on the verified hash and ignores a lost race', async () => {
    setGate(false);
    const f = fixture({ updateUserPassword: vi.fn(async () => false) });
    f.hasher.needsRehash.mockReturnValue(true);
    const result = await f.service.login({ email: f.user.email, password: 'pw' } as never);
    expect(result).toHaveProperty('tokens');
    expect(f.repo.updateUserPassword).toHaveBeenCalledWith(
      'user-1',
      'new-hash',
      undefined,
      'stored-hash'
    );
  });

  it('change-password aborts the transaction when the hash moved', async () => {
    const f = fixture({ updateUserPassword: vi.fn(async () => false) });
    await expect(
      f.service.changePassword('user-1', 'session-1', {
        currentPassword: 'old',
        newPassword: 'NewPassword!123'
      } as never)
    ).rejects.toMatchObject({ httpStatus: 409, code: 'VERSION_CONFLICT' });
    expect(f.queries).toEqual(['BEGIN', 'ROLLBACK']);
    expect(f.repo.revokeAllUserSessions).not.toHaveBeenCalled();
    expect(f.repo.rotateCurrentSessionRefreshToken).not.toHaveBeenCalled();
  });

  it('reset-password aborts the transaction when the hash moved', async () => {
    const f = fixture({ updateUserPassword: vi.fn(async () => false) });
    await expect(
      f.service.resetPassword({
        email: f.user.email,
        code: '123456',
        newPassword: 'NewPassword!123'
      } as never)
    ).rejects.toMatchObject({ httpStatus: 409, code: 'VERSION_CONFLICT' });
    expect(f.queries).toEqual(['BEGIN', 'ROLLBACK']);
    expect(f.repo.revokeAllUserSessions).not.toHaveBeenCalled();
  });

  it('repository SQL is conditional on password_hash = expected', async () => {
    const query = vi.fn(async (..._args: unknown[]) => ({ rows: [], rowCount: 0 }));
    const repo = new PgAuthRepository({ query } as unknown as pg.Pool);
    await expect(repo.updateUserPassword('user-1', 'h2', undefined, 'h1')).resolves.toBe(false);
    expect(query).toHaveBeenCalledWith(expect.stringContaining('AND password_hash = $3'), [
      'h2',
      'user-1',
      'h1'
    ]);
  });
});

describe('G5: session cap 10 in login/register transactions', () => {
  it('login and register enforce the cap inside the transaction', async () => {
    setGate(false);
    const login = fixture();
    await login.service.login({ email: login.user.email, password: 'pw' } as never);
    expect(MAX_ACTIVE_SESSIONS).toBe(10);
    expect(login.repo.enforceSessionCap).toHaveBeenCalledWith('user-1', 10, login.client);
    expect(login.queries).toEqual(['BEGIN', 'COMMIT']);

    const register = fixture();
    await register.service.register({
      email: register.user.email,
      password: 'NewPassword!123',
      displayName: 'Unit',
      timezone: 'UTC',
      locale: 'en',
      defaultCurrency: 'USD'
    } as never);
    expect(register.repo.enforceSessionCap).toHaveBeenCalledWith('user-1', 10, register.client);
  });

  it('cap SQL revokes oldest beyond the limit with tokens and push devices', async () => {
    const query = vi.fn(async (..._args: unknown[]) => ({ rows: [], rowCount: 0 }));
    const repo = new PgAuthRepository({ query } as unknown as pg.Pool);
    await repo.enforceSessionCap('user-1', 10, { query } as unknown as pg.PoolClient);
    const sql = query.mock.calls.map((call) => String(call[0])).join('\n');
    expect(sql).toContain('FOR UPDATE');
    expect(sql).toContain('ROW_NUMBER() OVER (ORDER BY created_at DESC, id DESC)');
    expect(sql).toContain('rn > $2');
    expect(sql).toContain("revoked_reason = 'session_cap'");
    expect(sql).toContain('UPDATE refresh_tokens SET revoked_at = now()');
    expect(sql).toContain('DELETE FROM push_devices');
  });
});

describe('G6: change-password rotates the current refresh token', () => {
  it('returns a fresh pair, revokes other sessions only', async () => {
    const f = fixture();
    const tokens = await f.service.changePassword('user-1', 'session-1', {
      currentPassword: 'old',
      newPassword: 'NewPassword!123'
    } as never);
    expect(tokens.accessToken).toBe('access');
    expect(tokens.refreshToken).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(f.repo.revokeAllUserSessions).toHaveBeenCalledWith(
      'user-1',
      'password_change',
      'session-1',
      f.client
    );
    expect(f.repo.rotateCurrentSessionRefreshToken).toHaveBeenCalledWith(
      expect.objectContaining({ userId: 'user-1', sessionId: 'session-1' }),
      f.client
    );
    expect(f.queries).toEqual(['BEGIN', 'COMMIT']);
  });

  it('repository rotation marks the old token rotated and links replaced_by', async () => {
    const calls: string[] = [];
    const query = vi.fn(async (sql: string) => {
      calls.push(sql);
      if (sql.includes('FROM auth_sessions')) {
        return { rows: [{ absolute_expires_at: new Date(Date.now() + 86_400_000) }], rowCount: 1 };
      }
      if (sql.includes('FROM refresh_tokens')) return { rows: [{ id: 'old-token' }], rowCount: 1 };
      if (sql.includes('INSERT INTO refresh_tokens'))
        return { rows: [{ id: 'new-token' }], rowCount: 1 };
      return { rows: [], rowCount: 1 };
    });
    const repo = new PgAuthRepository({ query } as unknown as pg.Pool);
    const expiresAt = await repo.rotateCurrentSessionRefreshToken(
      { userId: 'user-1', sessionId: 'session-1', tokenHash: Buffer.alloc(32), refreshTtlDays: 30 },
      { query } as unknown as pg.PoolClient
    );
    expect(expiresAt).toBeInstanceOf(Date);
    // Order matters against real PostgreSQL: the partial unique index
    // idx_refresh_tokens_active_session permits one active token per
    // session, so the old token must be marked rotated before the new
    // one is inserted (insert-first failed CI with 23505 -> HTTP 409),
    // and replaced_by is linked afterwards.
    const rotateIdx = calls.findIndex((sql) => sql.includes('SET rotated_at = now()'));
    const insertIdx = calls.findIndex((sql) => sql.includes('INSERT INTO refresh_tokens'));
    const linkIdx = calls.findIndex((sql) => sql.includes('SET replaced_by = $1'));
    expect(rotateIdx).toBeGreaterThanOrEqual(0);
    expect(rotateIdx).toBeLessThan(insertIdx);
    expect(linkIdx).toBeGreaterThan(insertIdx);
  });
});

describe('G7: logout revokes both mismatched sessions; revoke paths kill token rows', () => {
  it('access-token session and refresh-token session both end', async () => {
    const f = fixture({
      findRefreshTokenWithSession: vi.fn(async () => ({
        session: { id: 'session-2' },
        user: { id: 'user-2' }
      }))
    });
    await f.service.logout({ accessToken: 'access', refreshToken: 'refresh' });
    expect(f.repo.revokeSession).toHaveBeenCalledWith('session-1', 'logout', f.client);
    expect(f.repo.revokeSession).toHaveBeenCalledWith('session-2', 'logout', f.client);
    expect(f.repo.deleteSessionPushDevices).toHaveBeenCalledTimes(2);
    expect(f.queries).toEqual(['BEGIN', 'COMMIT']);
  });

  it('revokeSession / revokeAllUserSessions also revoke refresh_tokens rows', async () => {
    const query = vi.fn(async (..._args: unknown[]) => ({ rows: [], rowCount: 1 }));
    const repo = new PgAuthRepository({ query } as unknown as pg.Pool);
    await repo.revokeSession('session-1', 'logout');
    await repo.revokeAllUserSessions('user-1', 'password_change', 'session-1');
    const sql = query.mock.calls.map((call) => String(call[0])).join('\n');
    expect(sql).toContain('UPDATE refresh_tokens SET revoked_at = now()');
    expect(sql).toContain('WHERE session_id = $1 AND revoked_at IS NULL');
    expect(sql).toContain('AND session_id != $2');
  });
});

describe('email: SMTP failure restore + 503, async dispatch, disabled confirm, purge', () => {
  it('authenticated request: SMTP failure restores previous token and answers 503', async () => {
    const previous = { tokenHash: Buffer.alloc(32, 1), expiresAt: new Date(Date.now() + 60_000) };
    const f = fixture({ replaceEmailVerificationToken: vi.fn(async () => previous) });
    f.email.sendEmailVerificationEmail.mockRejectedValueOnce(new Error('EMAIL_DELIVERY_FAILED'));
    await expect(f.service.requestEmailVerification('user-1')).rejects.toMatchObject({
      httpStatus: 503,
      code: 'SERVICE_UNAVAILABLE'
    });
    expect(f.repo.restoreEmailVerificationToken).toHaveBeenCalledWith(
      'user-1',
      previous,
      expect.any(Buffer)
    );
    const failedHash = (
      f.repo.restoreEmailVerificationToken.mock.calls[0] as unknown[]
    )[2] as Buffer;
    expect(failedHash.equals(previous.tokenHash)).toBe(false);
  });

  it('restore SQL only touches the row while the failed token is still stored', async () => {
    const query = vi.fn(async (..._args: unknown[]) => ({ rows: [], rowCount: 1 }));
    const repo = new PgAuthRepository({ query } as unknown as pg.Pool);
    await repo.restoreEmailVerificationToken(
      'user-1',
      { tokenHash: Buffer.alloc(32, 1), expiresAt: new Date() },
      Buffer.alloc(32, 2)
    );
    await repo.restoreEmailVerificationToken('user-1', null, Buffer.alloc(32, 2));
    const sql = query.mock.calls.map((call) => String(call[0])).join('\n');
    expect(sql).toContain('WHERE user_id = $1 AND token_hash = $4');
    expect(sql).toContain(
      'DELETE FROM email_verification_tokens WHERE user_id = $1 AND token_hash = $2'
    );
  });

  it('verification-first register does not wait on SMTP', async () => {
    setGate(true);
    const f = fixture();
    let releaseSend!: () => void;
    f.email.sendEmailVerificationEmail.mockImplementationOnce(
      () => new Promise<void>((resolveSend) => (releaseSend = resolveSend))
    );
    const result = await f.service.register({
      email: f.user.email,
      password: 'NewPassword!123',
      displayName: 'Unit',
      timezone: 'UTC',
      locale: 'en',
      defaultCurrency: 'USD'
    } as never);
    expect(result).toEqual({ verificationRequired: true });
    releaseSend();
    await f.service.waitForEmailDispatches();
    expect(f.email.sendEmailVerificationEmail).toHaveBeenCalledOnce();
  });

  it('disabled account confirm is rejected without consuming the token', async () => {
    const queries: string[] = [];
    const client = {
      query: vi.fn(async (sql: string) => {
        queries.push(sql);
        return { rows: [], rowCount: 0 };
      }),
      release: vi.fn()
    };
    const repo = new PgAuthRepository({
      connect: vi.fn(async () => client)
    } as unknown as pg.Pool);
    await expect(repo.consumeEmailVerificationToken(Buffer.alloc(32), 'hash')).resolves.toBeNull();
    expect(queries.join('\n')).toContain("u.status <> 'disabled'");
    expect(queries).toContain('ROLLBACK');
  });

  it('maintenance purge removes expired verification tokens', async () => {
    const now = new Date();
    const store = {
      purgeSoftDeleted: vi.fn(async () => 2),
      purgeExpiredAccounts: vi.fn(async () => 1),
      purgeExpiredEmailVerificationTokens: vi.fn(async () => 3)
    };
    await expect(processPurge({ now: () => now }, store)).resolves.toEqual({ purged: 6 });
    expect(store.purgeExpiredEmailVerificationTokens).toHaveBeenCalledWith(now);
  });
});

describe('email: authenticate gate + register/resend shared mail bucket', () => {
  function authenticateFixture(emailVerified: boolean) {
    return createAuthenticateMiddleware(
      { verifyAccessToken: vi.fn(async () => ({ sub: 'user-1', sid: 'session-1' })) } as never,
      {
        validateSession: vi.fn(async () => ({
          sessionId: 'session-1',
          userId: 'user-1',
          revokedAt: null,
          absoluteExpiresAt: new Date(Date.now() + 60_000),
          user: {
            id: 'user-1',
            email: 'unit@example.test',
            status: 'active',
            timezone: 'UTC',
            locale: 'en',
            weekStart: 1,
            defaultCurrency: 'USD',
            pushShowTitles: false,
            emailVerified
          }
        }))
      } as never
    );
  }

  async function runAuth(emailVerified: boolean, path: string): Promise<unknown> {
    const req = {
      headers: { authorization: 'Bearer token' },
      method: 'POST',
      baseUrl: '/api/v1/auth',
      path,
      originalUrl: `/api/v1/auth${path}`
    } as never;
    return new Promise((resolveNext) => {
      void authenticateFixture(emailVerified)(req, {} as never, (err?: unknown) =>
        resolveNext(err ?? null)
      );
    });
  }

  it('gate on: unverified blocked except logout + verification request', async () => {
    setGate(true);
    await expect(runAuth(false, '/logout-all')).resolves.toBeNull();
    await expect(runAuth(false, '/email-verification/request')).resolves.toBeNull();
    await expect(runAuth(false, '/change-password')).resolves.toMatchObject({
      httpStatus: 403,
      code: 'EMAIL_NOT_VERIFIED'
    });
    await expect(runAuth(true, '/change-password')).resolves.toBeNull();
  });

  it('gate off: unverified passes', async () => {
    setGate(false);
    await expect(runAuth(false, '/change-password')).resolves.toBeNull();
  });

  it('register and resend share one per-account mail bucket (5/hour)', async () => {
    const ok = (_req: express.Request, res: express.Response) => res.status(202).json({});
    const controller = {
      register: ok,
      login: ok,
      refresh: ok,
      logout: ok,
      logoutAll: ok,
      forgotPassword: ok,
      resetPassword: ok,
      changePassword: ok,
      requestEmailVerification: ok,
      resendEmailVerification: ok,
      confirmEmailVerification: ok
    };
    const app = express();
    app.set('trust proxy', true);
    app.use(express.json());
    app.use(
      '/api/v1/auth',
      createAuthRouter({
        controller: controller as never,
        authenticate: ok as never,
        rateLimiter: new MemoryRateLimiter()
      })
    );
    app.use(globalErrorHandler);
    // Five registrations for one address from five IPs (IP cap not hit).
    for (let i = 0; i < 5; i += 1) {
      const res = await request(app)
        .post('/api/v1/auth/register')
        .set('X-Forwarded-For', `203.0.113.${i}`)
        .send({ email: 'victim@example.com' });
      expect(res.status).toBe(202);
    }
    // The shared bucket is now empty: resend and further register both 429.
    const resend = await request(app)
      .post('/api/v1/auth/email-verification/resend')
      .set('X-Forwarded-For', '203.0.113.99')
      .send({ email: 'victim@example.com' });
    expect(resend.status).toBe(429);
    const register = await request(app)
      .post('/api/v1/auth/register')
      .set('X-Forwarded-For', '203.0.113.100')
      .send({ email: 'victim@example.com' });
    expect(register.status).toBe(429);
    // A different address is unaffected.
    const other = await request(app)
      .post('/api/v1/auth/email-verification/resend')
      .set('X-Forwarded-For', '203.0.113.101')
      .send({ email: 'other@example.com' });
    expect(other.status).toBe(202);
  });
});

describe('F1: container exposes no unbounded redis client', () => {
  it('buildContainer result has no redis property and never builds the shared client', () => {
    const source = readFileSync(resolve(backendRoot, 'src/container.ts'), 'utf8');
    expect(source).not.toContain('getRedisClient');
    setGate(false);
    const container = buildContainer({
      pgPool: {} as never,
      db: {} as never,
      rateLimiter: new MemoryRateLimiter(),
      otpStore: {} as never,
      emailSender: {} as never,
      auditLogger: {} as never,
      resetRequestStore: {} as never
    });
    expect(container).not.toHaveProperty('redis');
  });
});
