/**
 * Round 4 track B (auth/AI/email): R3-M2 AI fair share + gate-before-quota
 * + provider-failure refund, R3-M3 verification-first registration,
 * R3-L5 bcrypt queue fairness + failure-only login cap, R3-L9 atomic
 * email-cap reservation, R3-L10 patterned weak secrets.
 */
import { describe, it, expect, vi, afterEach } from 'vitest';
import express, { type RequestHandler } from 'express';
import request from 'supertest';
import { validateEnv } from '../../src/config/env.js';
import { MemoryRateLimiter } from '../../src/core/middleware/rate-limiter.js';
import { globalErrorHandler } from '../../src/core/middleware/error-handler.js';
import { successEnvelopeMiddleware } from '../../src/core/middleware/success-envelope.js';
import { BcryptPasswordHasher } from '../../src/core/security/password-hasher.js';
import { createAiRouter, isTrustedAiAccount } from '../../src/features/ai/ai.routes.js';
import { AiService } from '../../src/features/ai/ai.service.js';
import { AiAssistantService } from '../../src/features/ai/application/ai-assistant.service.js';
import {
  AI_EGRESS_CONSENT_VERSION,
  DEFAULT_AI_SETTINGS
} from '../../src/features/ai-settings/ai-settings.types.js';
import { AuthService } from '../../src/features/auth/auth.service.js';
import { createAuthRouter } from '../../src/features/auth/auth.routes.js';
import {
  processReminderDispatch,
  type DispatchableReminder,
  type PushPolicyStore,
  type ReminderDispatchStore
} from '../../src/jobs/job-processors.js';
import { PgReminderDispatchStore } from '../../src/jobs/job-stores.pg.js';
import { Kysely, PostgresAdapter, PostgresIntrospector, PostgresQueryCompiler } from 'kysely';

afterEach(() => {
  // AuthService reads the cached env; always hand the process env back.
  validateEnv({ ...process.env, REQUIRE_EMAIL_VERIFICATION: 'false' });
});

// ---------------------------------------------------------------- AI (R3-M2)

function aiApp(options: {
  dailyLimit?: number;
  globalDailyLimit?: number;
  untrustedUserDailyLimit?: number;
  generate?: ReturnType<typeof vi.fn>;
  assistant?: AiAssistantService;
}) {
  const provider = {
    generate: options.generate ?? vi.fn(async () => ({ text: 'ok' })),
    stream: vi.fn(async function* () {
      yield 'ok';
    })
  };
  const authenticate: RequestHandler = (req, _res, next) => {
    const id = req.header('x-test-user');
    if (id) {
      req.user = {
        id,
        locale: 'en',
        timezone: 'UTC',
        accountCreatedAt:
          req.header('x-test-trust') === 'untrusted'
            ? new Date()
            : new Date(Date.now() - 30 * 24 * 60 * 60 * 1000)
      } as never;
    }
    next();
  };
  const app = express();
  app.set('trust proxy', true);
  app.use(express.json());
  app.use(
    '/api/v1/ai',
    successEnvelopeMiddleware,
    createAiRouter({
      service: new AiService(provider as never, true),
      authenticate,
      rateLimiter: new MemoryRateLimiter(),
      minuteLimit: 100,
      dailyLimit: options.dailyLimit ?? 100,
      ipDailyLimit: 1000,
      globalDailyLimit: options.globalDailyLimit ?? 20000,
      untrustedUserDailyLimit: options.untrustedUserDailyLimit ?? 50,
      egressGuard: async () => undefined,
      ...(options.assistant ? { assistant: options.assistant } : {})
    })
  );
  app.use(globalErrorHandler);
  return { app, provider };
}

const CHAT = { messages: [{ role: 'user', text: 'Hi' }] };
const chatAs = (app: express.Express, user: string, ip: string, trust?: string) => {
  let req = request(app)
    .post('/api/v1/ai/chat')
    .set('x-test-user', user)
    .set('X-Forwarded-For', ip);
  if (trust) req = req.set('x-test-trust', trust);
  return req.send(CHAT);
};

describe('R3-M2 AI fair share', () => {
  it('classifies trusted accounts by verification or age', () => {
    expect(isTrustedAiAccount({ emailVerified: true })).toBe(true);
    expect(isTrustedAiAccount({ accountCreatedAt: new Date(Date.now() - 8 * 86400_000) })).toBe(
      true
    );
    expect(isTrustedAiAccount({ accountCreatedAt: new Date() })).toBe(false);
    expect(isTrustedAiAccount({})).toBe(false);
    expect(isTrustedAiAccount(undefined)).toBe(false);
  });

  it('fresh sybils share a quarter of the global budget; trusted users keep the rest', async () => {
    // Global 8/day -> untrusted sub-budget is 2/day.
    const { app } = aiApp({ globalDailyLimit: 8 });
    expect((await chatAs(app, 'sybil-1', '203.0.113.1', 'untrusted')).status).toBe(200);
    expect((await chatAs(app, 'sybil-2', '203.0.113.2', 'untrusted')).status).toBe(200);
    expect((await chatAs(app, 'sybil-3', '203.0.113.3', 'untrusted')).status).toBe(429);
    // The global budget is not exhausted for established accounts.
    expect((await chatAs(app, 'established', '203.0.113.4')).status).toBe(200);
  });

  it('caps a fresh account below the trusted per-account daily limit', async () => {
    const { app } = aiApp({ dailyLimit: 100, untrustedUserDailyLimit: 1 });
    expect((await chatAs(app, 'fresh', '203.0.113.1', 'untrusted')).status).toBe(200);
    expect((await chatAs(app, 'fresh', '203.0.113.1', 'untrusted')).status).toBe(429);
    expect((await chatAs(app, 'established', '203.0.113.2')).status).toBe(200);
  });

  it('refunds the daily quota when the provider fails before output', async () => {
    const generate = vi
      .fn()
      .mockRejectedValueOnce(new Error('provider down'))
      .mockResolvedValue({ text: 'ok' });
    const { app } = aiApp({ dailyLimit: 1, generate });
    expect((await chatAs(app, 'u1', '203.0.113.1')).status).toBeGreaterThanOrEqual(502);
    // The failed attempt did not burn the single daily unit.
    expect((await chatAs(app, 'u1', '203.0.113.1')).status).toBe(200);
    expect((await chatAs(app, 'u1', '203.0.113.1')).status).toBe(429);
  });

  it('consent-denied assistant turns burn no quota (gate before quota)', async () => {
    let consented = false;
    const settings = {
      get: vi.fn(async () => ({
        settings: {
          ...DEFAULT_AI_SETTINGS,
          ...(consented
            ? {
                egressConsentVersion: AI_EGRESS_CONSENT_VERSION,
                egressConsentAt: new Date().toISOString(),
                ageConfirmedAt: new Date().toISOString()
              }
            : {})
        },
        currentConsentVersion: AI_EGRESS_CONSENT_VERSION,
        available: true
      }))
    };
    const assistant = new AiAssistantService(
      { chat: vi.fn(async () => ({ reply: 'ok' })), chatStream: vi.fn() } as never,
      settings as never,
      { build: vi.fn(async () => ({})) } as never
    );
    const { app } = aiApp({ dailyLimit: 1, assistant });
    const denied = await request(app)
      .post('/api/v1/ai/assistant/turn')
      .set('x-test-user', 'u1')
      .send({ message: 'Hi' });
    expect(denied.status).toBe(200);
    expect(denied.body.data).toEqual({
      type: 'unsupported_or_denied',
      reason: 'consent_required'
    });
    consented = true;
    const allowed = await request(app)
      .post('/api/v1/ai/assistant/turn')
      .set('x-test-user', 'u1')
      .send({ message: 'Hi' });
    expect(allowed.status).toBe(200);
    expect(allowed.body.data.type).toBe('answer');
    const over = await request(app)
      .post('/api/v1/ai/assistant/turn')
      .set('x-test-user', 'u1')
      .send({ message: 'Hi' });
    expect(over.status).toBe(429);
  });
});

// ------------------------------------------------------- Auth (R3-M3, R3-L5)

function authFixture(overrides: Record<string, unknown> = {}) {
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
    replaceEmailVerificationToken: vi.fn(async () => {}),
    consumeEmailVerificationToken: vi.fn(async () => 'user-1'),
    ...overrides
  };
  const client = { query: vi.fn(async () => ({ rows: [], rowCount: 0 })), release: vi.fn() };
  const pool = { connect: vi.fn(async () => client) };
  const email = {
    sendPasswordResetEmail: vi.fn(async () => {}),
    sendReminderEmail: vi.fn(async () => {}),
    sendEmailVerificationEmail: vi.fn(async () => {})
  };
  const hasher = {
    hash: vi.fn(async (password: string) => `hash-of:${password}`),
    verify: vi.fn(async () => true),
    dummyVerify: vi.fn(async () => false)
  };
  const service = new AuthService(
    repo as never,
    pool as never,
    hasher as never,
    {
      signAccessToken: vi.fn(async () => ({ token: 't', expiresAt: new Date() })),
      verifyAccessToken: vi.fn(async () => ({ sub: 'user-1', sid: 'session-1' }))
    } as never,
    { verifyAndConsumeCode: vi.fn(async () => true) } as never,
    email as never,
    { log: vi.fn(async () => {}) } as never
  );
  return { service, repo, email, user, hasher };
}

const REGISTER = {
  email: 'unit@example.test',
  password: 'AttackerChosen123!',
  displayName: 'Unit',
  timezone: 'UTC',
  locale: 'en',
  defaultCurrency: 'USD'
} as never;

function setVerification(required: boolean): void {
  validateEnv({
    ...process.env,
    REQUIRE_EMAIL_VERIFICATION: required ? 'true' : 'false'
  });
}

describe('R3-M3 verification-first registration', () => {
  it('default off: register still returns a full session', async () => {
    setVerification(false);
    const { service, repo } = authFixture();
    const result = await service.register(REGISTER);
    expect(result).toHaveProperty('tokens');
    expect(repo.createSession).toHaveBeenCalledOnce();
  });

  it('on: no session/tokens, supplied password discarded, mail issued', async () => {
    setVerification(true);
    const { service, repo, email, hasher } = authFixture();
    const result = await service.register(REGISTER);
    expect(result).toEqual({ verificationRequired: true });
    expect(repo.createSession).not.toHaveBeenCalled();
    expect(repo.createRefreshToken).not.toHaveBeenCalled();
    await service.waitForEmailDispatches();
    expect(email.sendEmailVerificationEmail).toHaveBeenCalledOnce();
    // The stored hash is of a random secret, never the supplied password.
    const hashed = (hasher.hash.mock.calls[0] as unknown[])[0];
    expect(hashed).not.toBe('AttackerChosen123!');
    const created = (repo.createUser.mock.calls[0] as unknown[])[0] as {
      passwordHash: string;
    };
    expect(created.passwordHash).not.toContain('AttackerChosen123!');
  });

  it('on: duplicate pending and duplicate verified answer identically', async () => {
    setVerification(true);
    const duplicate = {
      createUser: vi.fn(async () => {
        throw Object.assign(new Error('duplicate'), { code: '23505' });
      })
    };
    const pending = authFixture(duplicate);
    await expect(pending.service.register(REGISTER)).resolves.toEqual({
      verificationRequired: true
    });
    // Pending account: token re-issued to the address holder (async dispatch).
    await pending.service.waitForEmailDispatches();
    expect(pending.email.sendEmailVerificationEmail).toHaveBeenCalledOnce();

    const verified = authFixture(duplicate);
    verified.user.email_verified_at = new Date();
    await expect(verified.service.register(REGISTER)).resolves.toEqual({
      verificationRequired: true
    });
    await verified.service.waitForEmailDispatches();
    expect(verified.email.sendEmailVerificationEmail).not.toHaveBeenCalled();
    expect(verified.repo.createSession).not.toHaveBeenCalled();
  });

  it('on: login and refresh stay blocked until verified', async () => {
    setVerification(true);
    const { service } = authFixture({
      findRefreshTokenWithSession: vi.fn(async () => ({
        token: {
          id: 'tok-1',
          revoked_at: null,
          rotated_at: null,
          expires_at: new Date(Date.now() + 60_000)
        },
        session: {
          id: 'session-1',
          revokedAt: null,
          absoluteExpiresAt: new Date(Date.now() + 60_000)
        },
        user: {
          id: 'user-1',
          status: 'active',
          email_verified_at: null
        }
      }))
    });
    await expect(
      service.login({ email: 'unit@example.test', password: 'whatever12345' } as never)
    ).rejects.toMatchObject({ httpStatus: 403, code: 'EMAIL_NOT_VERIFIED' });
    await expect(service.refresh('A'.repeat(43))).rejects.toMatchObject({
      code: 'INVALID_REFRESH_TOKEN'
    });
  });

  it('on: confirm requires and sets the claim password; token not consumed without it', async () => {
    setVerification(true);
    const { service, repo } = authFixture();
    await expect(service.confirmEmailVerification('A'.repeat(43))).rejects.toMatchObject({
      httpStatus: 400
    });
    expect(repo.consumeEmailVerificationToken).not.toHaveBeenCalled();
    await service.confirmEmailVerification('A'.repeat(43), undefined, 'VictimChosen123!');
    const [tokenHash, passwordHash] = repo.consumeEmailVerificationToken.mock.calls[0] as unknown[];
    expect(Buffer.isBuffer(tokenHash)).toBe(true);
    expect(passwordHash).toBe('hash-of:VictimChosen123!');
  });

  it('off: confirm without a password keeps the existing flow', async () => {
    setVerification(false);
    const { service, repo } = authFixture();
    await service.confirmEmailVerification('A'.repeat(43));
    expect(repo.consumeEmailVerificationToken).toHaveBeenCalledWith(expect.any(Buffer), undefined);
  });

  it('resend mails only pending accounts and never reveals existence', async () => {
    setVerification(true);
    const pending = authFixture();
    await pending.service.resendEmailVerification('unit@example.test');
    await pending.service.waitForEmailDispatches();
    expect(pending.email.sendEmailVerificationEmail).toHaveBeenCalledOnce();

    const verified = authFixture();
    verified.user.email_verified_at = new Date();
    await verified.service.resendEmailVerification('unit@example.test');
    await verified.service.waitForEmailDispatches();
    expect(verified.email.sendEmailVerificationEmail).not.toHaveBeenCalled();

    const unknown = authFixture({ findUserByEmail: vi.fn(async () => null) });
    await expect(
      unknown.service.resendEmailVerification('nobody@example.test')
    ).resolves.toBeUndefined();
    await unknown.service.waitForEmailDispatches();
    expect(unknown.email.sendEmailVerificationEmail).not.toHaveBeenCalled();
  });
});

describe('R3-L5 login cap counts failures only', () => {
  it('successful logins never consume the account budget', async () => {
    const ok: RequestHandler = (_req, res) => {
      res.status(200).json({});
    };
    const controller = {
      register: ok,
      login: (req: express.Request, res: express.Response) => {
        res.status(req.body?.password === 'guess' ? 401 : 200).json({});
      },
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
        authenticate: ok,
        rateLimiter: new MemoryRateLimiter()
      })
    );
    app.use(globalErrorHandler);
    for (let i = 0; i < 25; i += 1) {
      const res = await request(app)
        .post('/api/v1/auth/login')
        .set('X-Forwarded-For', `203.0.113.${i}`)
        .send({ email: 'victim@example.com', password: 'correct-horse' });
      expect(res.status).toBe(200);
    }
    // Failures still cap at 20/hour for the account.
    for (let i = 0; i < 20; i += 1) {
      const res = await request(app)
        .post('/api/v1/auth/login')
        .set('X-Forwarded-For', `198.51.100.${i}`)
        .send({ email: 'victim@example.com', password: 'guess' });
      expect(res.status).toBe(401);
    }
    const blocked = await request(app)
      .post('/api/v1/auth/login')
      .set('X-Forwarded-For', '198.51.100.99')
      .send({ email: 'victim@example.com', password: 'correct-horse' });
    expect(blocked.status).toBe(429);
  });
});

describe('R3-L5 bcrypt queue fairness', () => {
  it('one key cannot fill the queue; a fresh key is admitted into the reserve', async () => {
    const hasher = new BcryptPasswordHasher(4, { maxConcurrent: 1, maxQueue: 8 });
    // 1 active + per-key queue cap ceil(8/8)=1 for the storm key.
    const storm = Array.from({ length: 6 }, () =>
      hasher.hash('LongEnough123!', 'storm').then(
        () => 'done',
        () => 'busy'
      )
    );
    const fresh = hasher.hash('LongEnough123!', 'fresh').then(
      () => 'done',
      () => 'busy'
    );
    const results = await Promise.all([...storm, fresh]);
    expect(results.filter((r) => r === 'done')).toHaveLength(3); // storm active+queued, fresh
    expect(results[6]).toBe('done');
  });

  it('freed slots go to the key with fewest active jobs, not strict FIFO', async () => {
    const hasher = new BcryptPasswordHasher(4, { maxConcurrent: 1, maxQueue: 32 });
    const order: string[] = [];
    const track = (label: string, key: string) =>
      hasher.hash('LongEnough123!', key).then(() => {
        order.push(label);
      });
    await Promise.all([track('a1', 'a'), track('a2', 'a'), track('a3', 'a'), track('b1', 'b')]);
    // a1 runs first; then b1 (0 active for its key) jumps ahead of a2/a3
    // only if it queued before a slot freed — all four are submitted
    // synchronously, so b1 must not finish last.
    expect(order[0]).toBe('a1');
    expect(order.indexOf('b1')).toBeLessThan(order.indexOf('a3'));
  });
});

// ------------------------------------------------------------- Email (R3-L9)

const NOW = new Date('2026-12-13T12:00:00.000Z');

function emailReminder(id: string): DispatchableReminder {
  return {
    id,
    userId: 'user-1',
    entityType: 'task',
    entityId: 'task-1',
    channel: 'email',
    remindAt: NOW,
    attemptCount: 1
  };
}

function dispatchStore(claimed: DispatchableReminder[]): ReminderDispatchStore {
  return {
    claimDue: vi.fn(async () => claimed),
    markSent: vi.fn(async () => undefined),
    markRetry: vi.fn(async () => undefined),
    markFailed: vi.fn(async () => undefined),
    cancelOrphans: vi.fn(async () => 0)
  };
}

function policyStore(reserve: NonNullable<PushPolicyStore['reserveEmailSend']>): PushPolicyStore {
  return {
    loadPushSettings: vi.fn(async () => new Map()),
    countSentPushes: vi.fn(async () => 0),
    listPendingPushes: vi.fn(async () => []),
    claimForSummary: vi.fn(async () => []),
    markDeferred: vi.fn(async () => undefined),
    markSuppressed: vi.fn(async () => undefined),
    reserveEmailSend: reserve
  };
}

describe('R3-L9 atomic email-cap reservation', () => {
  it('defers without sending when the reservation is refused', async () => {
    const sender = {
      sendPasswordResetEmail: vi.fn(async () => undefined),
      sendReminderEmail: vi.fn(async () => undefined)
    };
    const policy = policyStore(vi.fn(async () => false));
    const result = await processReminderDispatch(
      { now: () => NOW },
      dispatchStore([emailReminder('rem-1')]),
      { findEmails: vi.fn(async () => new Map([['user-1', 'user-1@example.com']])) },
      sender as never,
      { isAvailable: () => true, send: vi.fn(async () => undefined) },
      policy
    );
    expect(result).toMatchObject({ sent: 0, deferred: 1 });
    expect(sender.sendReminderEmail).not.toHaveBeenCalled();
    expect(policy.markDeferred).toHaveBeenCalledOnce();
  });

  it('parallel workers cannot overshoot the cap', async () => {
    // Shared atomic counter standing in for the advisory-locked store:
    // one slot left today, two workers race for it.
    let reserved = 19;
    const reserve = vi.fn(async () => {
      if (reserved >= 20) return false;
      reserved += 1;
      return true;
    });
    const sender = {
      sendPasswordResetEmail: vi.fn(async () => undefined),
      sendReminderEmail: vi.fn(async () => undefined)
    };
    const emails = {
      findEmails: vi.fn(async () => new Map([['user-1', 'user-1@example.com']]))
    };
    const push = { isAvailable: () => true, send: vi.fn(async () => undefined) };
    const [first, second] = await Promise.all([
      processReminderDispatch(
        { now: () => NOW },
        dispatchStore([emailReminder('rem-1')]),
        emails,
        sender as never,
        push,
        policyStore(reserve)
      ),
      processReminderDispatch(
        { now: () => NOW },
        dispatchStore([emailReminder('rem-2')]),
        emails,
        sender as never,
        push,
        policyStore(reserve)
      )
    ]);
    expect(first.sent + second.sent).toBe(1);
    expect(first.deferred + second.deferred).toBe(1);
    expect(sender.sendReminderEmail).toHaveBeenCalledOnce();
  });

  it('PG reservation serializes on an advisory lock and counts live reservations', async () => {
    const queries: string[] = [];
    let count = 20;
    const connection = {
      executeQuery: vi.fn(async (compiled: { sql: string }) => {
        queries.push(compiled.sql);
        if (compiled.sql.includes('count(*)')) return { rows: [{ n: count }] };
        if (compiled.sql.includes('UPDATE reminders')) return { rows: [{ id: 'rem-1' }] };
        return { rows: [] };
      }),
      streamQuery: async function* () {}
    };
    const driver = {
      init: async () => undefined,
      acquireConnection: async () => connection,
      beginTransaction: async () => undefined,
      commitTransaction: async () => undefined,
      rollbackTransaction: async () => undefined,
      releaseConnection: async () => undefined,
      destroy: async () => undefined
    };
    const db = new Kysely({
      dialect: {
        createAdapter: () => new PostgresAdapter(),
        createDriver: () => driver as never,
        createIntrospector: (kyselyDb) => new PostgresIntrospector(kyselyDb),
        createQueryCompiler: () => new PostgresQueryCompiler()
      }
    });
    const store = new PgReminderDispatchStore(db as never);
    const dayStart = new Date('2026-12-13T00:00:00.000Z');
    const dayEnd = new Date('2026-12-14T00:00:00.000Z');
    await expect(
      store.reserveEmailSend('rem-1', 'user-1', dayStart, dayEnd, 20, NOW)
    ).resolves.toBe(false);
    expect(queries[0]).toContain('pg_advisory_xact_lock');
    expect(queries[1]).toContain("status = 'processing'");
    count = 19;
    await expect(
      store.reserveEmailSend('rem-1', 'user-1', dayStart, dayEnd, 20, NOW)
    ).resolves.toBe(true);
  });
});

// ------------------------------------------------------- Weak secrets (R3-L10)

describe('R3-L10 patterned weak secrets', () => {
  const production = {
    NODE_ENV: 'production',
    DATABASE_URL:
      'postgresql://lifestyle_app:externally-provisioned-unit-value@db.example.test:5432/livora',
    DATABASE_SSL: 'true',
    REDIS_URL: 'redis://:unit-redis-password@redis.example.test:6379',
    EMAIL_HOST: 'localhost',
    JWT_ACCESS_SECRET: 'kX9$mQ2!vR7#zL4&pW8@nB5%tY3^hJ6*',
    OTP_HMAC_SECRET: 'Q7!wZ3#eR9$tY2&uI5*oP8(sD4)fG6+hJ'
  };

  it('accepts random-looking production secrets', () => {
    expect(validateEnv(production).NODE_ENV).toBe('production');
  });

  it.each([
    ['repeated block', 'abcdefghij0123456789'.repeat(3)],
    ['sequential alphabet', 'abcdefghijklmnopqrstuvwxyz0123456789abcd'],
    ['keyboard walk', 'qwertyuiopasdfghjklzxcvbnmqwertyuiop'],
    ['low entropy pattern', 'abc123abc123abc123abc123abc123ab']
  ])('rejects a %s secret in production', (_label, secret) => {
    expect(() => validateEnv({ ...production, JWT_ACCESS_SECRET: secret })).toThrow(/too weak/);
  });
});
