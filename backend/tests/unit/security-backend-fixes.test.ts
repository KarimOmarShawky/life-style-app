/**
 * Regression tests for the Round 1+2 backend availability/validation/load
 * fixes (fix/security-backend). Each block names the audit finding it pins.
 */

import { describe, it, expect, vi } from 'vitest';
import express from 'express';
import request from 'supertest';
import { gunzipSync } from 'node:zlib';
import http from 'node:http';
import type { Redis } from 'ioredis';

import {
  RedisRateLimiter,
  MemoryRateLimiter,
  hashRateLimitKey
} from '../../src/core/middleware/rate-limiter.js';
import { rateLimiterRedisOptions } from '../../src/infrastructure/redis/redis-client.js';
import { checkPgHealth } from '../../src/infrastructure/database/postgres/pool.js';
import { createLoadSheddingMiddleware } from '../../src/core/middleware/load-shedding.js';
import { createCompressionMiddleware } from '../../src/core/middleware/compression.js';
import {
  createCorsMiddleware,
  noStoreMiddleware,
  rejectControlCharacters,
  enforceJsonContentType
} from '../../src/core/middleware/security.js';
import { createIdempotencyMiddleware } from '../../src/core/middleware/idempotency.js';
import { globalErrorHandler } from '../../src/core/middleware/error-handler.js';
import { GLOBAL_IP_LIMIT_PER_MINUTE } from '../../src/app.js';
import { validateEnv } from '../../src/config/env.js';
import {
  getScheduledDates,
  MAX_SCHEDULED_DATES
} from '../../src/features/habits/streaks-engine.js';
import { computeOccurrences } from '../../src/features/recurring-tasks/recurrence-engine.js';
import {
  createHabitSchema,
  updateHabitSchema
} from '../../src/features/habits/habits.validation.js';
import { recurrenceDefinitionSchema } from '../../src/features/recurring-tasks/recurring-tasks.validation.js';
import { createEventSchema } from '../../src/features/calendar/calendar.validation.js';
import { CalendarService } from '../../src/features/calendar/calendar.service.js';
import {
  listNotesQuerySchema,
  createNoteSchema
} from '../../src/features/notes/notes.validation.js';
import { literalContainsPattern } from '../../src/core/pagination/search-pattern.js';
import {
  createGoalSchema,
  createMilestoneSchema
} from '../../src/features/goals/goals.validation.js';
import { monetaryAmountSchema } from '../../src/features/money/money.validation.js';
import {
  updateTaskSchema,
  listTasksQuerySchema
} from '../../src/features/tasks/tasks.validation.js';
import { searchQuerySchema } from '../../src/features/search/search.validation.js';
import { signCursor, verifyCursor } from '../../src/core/pagination/cursor-signing.js';
import { decodeTaskCursor } from '../../src/features/tasks/tasks.cursor.js';
import { getDayBoundsUtc } from '../../src/core/time/date-utils.js';
import {
  processReminderDispatch,
  type DispatchableReminder,
  type PushPolicyStore,
  type ReminderDispatchStore
} from '../../src/jobs/job-processors.js';
import { DEFAULT_NOTIFICATION_PREFERENCES } from '../../src/features/notifications/notification-policy.js';
import { PgHabitReader } from '../../src/features/habits/habits.reader.js';

describe('HIGH-1 hung Redis cannot stall the API', () => {
  it('limiter client is fail-fast', () => {
    const options = rateLimiterRedisOptions();
    expect(options.commandTimeout).toBe(250);
    expect(options.enableOfflineQueue).toBe(false);
    expect(options.maxRetriesPerRequest).toBe(1);
  });

  it('deadline race returns unavailable instead of hanging', async () => {
    const hanging = { eval: vi.fn(() => new Promise(() => undefined)) } as unknown as Redis;
    const limiter = new RedisRateLimiter(hanging, 50);
    const started = Date.now();
    const result = await limiter.consume('user:1', 10, 60);
    expect(result.unavailable).toBe(true);
    expect(Date.now() - started).toBeLessThan(1000);
  });

  it('refused Redis (eval rejects) also degrades immediately', async () => {
    const refused = {
      eval: vi.fn(async () => {
        throw new Error('ECONNREFUSED');
      })
    } as unknown as Redis;
    const result = await new RedisRateLimiter(refused).consume('user:1', 10, 60);
    expect(result.unavailable).toBe(true);
  });

  it('90k-char email keys hash to a fixed-size digest (B-05)', () => {
    const huge = `login:account:${'a'.repeat(90_000)}@example.com:1.2.3.4`;
    expect(hashRateLimitKey(huge)).toHaveLength(64);
    expect(hashRateLimitKey(huge)).not.toContain('@');
  });

  it('memory limiter still enforces quota with hashed keys', async () => {
    const limiter = new MemoryRateLimiter({ maxKeys: 2 });
    expect((await limiter.consume('a', 1, 60)).allowed).toBe(true);
    expect((await limiter.consume('a', 1, 60)).allowed).toBe(false);
    expect((await limiter.consume('b', 1, 60)).allowed).toBe(true);
  });
});

describe('MED-7 /health/ready pool leak', () => {
  it('releases a client that arrives after the connect deadline', async () => {
    const release = vi.fn();
    const pool = {
      connect: () =>
        new Promise((resolve) =>
          setTimeout(() => resolve({ query: async () => ({}), release }), 80)
        )
    };
    const healthy = await checkPgHealth(20, pool as never);
    expect(healthy).toBe(false);
    await new Promise((resolve) => setTimeout(resolve, 120));
    expect(release).toHaveBeenCalledOnce();
  });

  it('releases the client when the probe query times out', async () => {
    const release = vi.fn();
    const pool = {
      connect: async () => ({ query: () => new Promise(() => undefined), release })
    };
    expect(await checkPgHealth(20, pool as never)).toBe(false);
    expect(release).toHaveBeenCalledOnce();
  });
});

describe('B-01 byWeekday / ancient startDate CPU exhaustion', () => {
  const habit = (recurrence: unknown, startDate = '2026-01-01') => ({
    name: 'Read',
    startDate,
    recurrence
  });

  it('rejects 40,000 duplicate weekdays, duplicates, and >7 entries', () => {
    expect(
      createHabitSchema.safeParse(
        habit({ freq: 'weekly', interval: 1, byWeekday: Array(40_000).fill(1) })
      ).success
    ).toBe(false);
    expect(
      createHabitSchema.safeParse(habit({ freq: 'weekly', interval: 1, byWeekday: [1, 1] })).success
    ).toBe(false);
    expect(
      createHabitSchema.safeParse(
        habit({ freq: 'weekly', interval: 1, byWeekday: [1, 2, 3, 4, 5, 6, 7, 1] })
      ).success
    ).toBe(false);
    expect(
      createHabitSchema.safeParse(habit({ freq: 'weekly', interval: 1, byWeekday: [1, 3, 5] }))
        .success
    ).toBe(true);
  });

  it('rejects ancient start dates and out-of-range intervals', () => {
    expect(
      createHabitSchema.safeParse(habit({ freq: 'daily', interval: 1 }, '0100-01-01')).success
    ).toBe(false);
    expect(createHabitSchema.safeParse(habit({ freq: 'daily', interval: 366 })).success).toBe(
      false
    );
    expect(
      recurrenceDefinitionSchema.safeParse({
        freq: 'daily',
        interval: 1,
        startDate: '0100-01-01'
      }).success
    ).toBe(false);
    expect(
      recurrenceDefinitionSchema.safeParse({
        freq: 'daily',
        interval: 1,
        startDate: '2026-01-01',
        occurrenceLimit: 999_999
      }).success
    ).toBe(false);
  });

  it('ancient daily habit materializes at most the capped window, fast', () => {
    const started = Date.now();
    const dates = getScheduledDates(
      { freq: 'daily', interval: 1, startDate: '0100-01-01' },
      '2026-12-13'
    );
    expect(dates.length).toBeLessThanOrEqual(MAX_SCHEDULED_DATES);
    expect(dates[dates.length - 1]).toBe('2026-12-13');
    expect(Date.now() - started).toBeLessThan(500);
  });

  it('40k duplicate weekdays in a legacy row collapse and stay fast', () => {
    const started = Date.now();
    const dates = getScheduledDates(
      { freq: 'weekly', interval: 1, byWeekday: Array(40_000).fill(1), startDate: '2020-01-01' },
      '2026-12-13'
    );
    expect(dates.length).toBeGreaterThan(300);
    expect(Date.now() - started).toBeLessThan(500);
  });

  it('recurrence engine jumps to the window for ancient rules', () => {
    expect(
      computeOccurrences(
        { freq: 'daily', interval: 1, startDate: '0100-01-01' },
        '2026-12-07',
        '2026-12-13'
      )
    ).toHaveLength(7);
    // occurrenceLimit counts skipped occurrences exactly across the jump.
    expect(
      computeOccurrences(
        { freq: 'daily', interval: 1, startDate: '2026-01-01', occurrenceLimit: 10 },
        '2026-06-01',
        '2026-06-30'
      )
    ).toEqual([]);
    expect(
      computeOccurrences(
        { freq: 'weekly', interval: 2, byWeekday: [1, 1, 1], startDate: '0100-01-01' },
        '2026-12-07',
        '2026-12-20'
      ).length
    ).toBeLessThanOrEqual(2);
  });

  it('huge monthly interval cannot loop forever', () => {
    const started = Date.now();
    const result = computeOccurrences(
      { freq: 'monthly', interval: 12_000_000, startDate: '2026-01-15' },
      '2026-01-01',
      '2026-12-31'
    );
    expect(result).toEqual(['2026-01-15']);
    expect(Date.now() - started).toBeLessThan(500);
  });
});

describe('B-02 email bombing / reminder caps', () => {
  const event = (reminders: unknown) => ({
    title: 'Meet',
    startAt: new Date(Date.now() + 86_400_000).toISOString(),
    endAt: new Date(Date.now() + 90_000_000).toISOString(),
    timezone: 'Africa/Cairo',
    reminders
  });

  it('rejects 3,000 reminders and non-IANA timezones', () => {
    expect(
      createEventSchema.safeParse(
        event(Array.from({ length: 3000 }, () => ({ channel: 'email', offsetMinutes: 0 })))
      ).success
    ).toBe(false);
    expect(
      createEventSchema.safeParse({ ...event([]), timezone: '../../etc/passwd' }).success
    ).toBe(false);
    expect(
      createEventSchema.safeParse(event([{ channel: 'email', offsetMinutes: 15 }])).success
    ).toBe(true);
  });

  it('service dedupes identical reminders and rejects past-due ones', async () => {
    const created: unknown[] = [];
    const repo = {
      createEvent: vi.fn(async (_userId: string, _input: unknown, reminders: unknown[]) => {
        created.push(...reminders);
        return {
          event: {
            id: 'e1',
            userId: 'u1',
            title: 'Meet',
            description: null,
            location: null,
            startAt: new Date(Date.now() + 86_400_000),
            endAt: new Date(Date.now() + 90_000_000),
            allDay: false,
            timezone: 'UTC',
            version: 1,
            createdAt: new Date(),
            updatedAt: new Date(),
            deletedAt: null
          },
          reminders: []
        };
      })
    };
    const service = new CalendarService(repo as never);
    const startAt = new Date(Date.now() + 86_400_000).toISOString();
    await service.createEvent('u1', {
      title: 'Meet',
      startAt,
      endAt: new Date(Date.now() + 90_000_000).toISOString(),
      timezone: 'UTC',
      reminders: [
        { channel: 'email', offsetMinutes: 15 },
        { channel: 'email', offsetMinutes: 15 },
        { channel: 'push', offsetMinutes: 15 }
      ]
    } as never);
    expect(created).toHaveLength(2);

    await expect(
      service.createEvent('u1', {
        title: 'Meet',
        startAt,
        endAt: new Date(Date.now() + 90_000_000).toISOString(),
        timezone: 'UTC',
        reminders: [{ channel: 'email', remindAt: '2020-01-01T00:00:00.000Z' }]
      } as never)
    ).rejects.toThrow();
  });

  function dispatchFixture(claimed: DispatchableReminder[], policy: Partial<PushPolicyStore>) {
    const sent: string[] = [];
    const deferred: string[] = [];
    const suppressed: string[] = [];
    const store: ReminderDispatchStore = {
      claimDue: vi.fn(async () => claimed),
      markSent: vi.fn(async (id: string) => void sent.push(id)),
      markRetry: vi.fn(async () => undefined),
      markFailed: vi.fn(async () => undefined),
      cancelOrphans: vi.fn(async () => 0)
    };
    const pushPolicy: PushPolicyStore = {
      loadPushSettings: vi.fn(async () => new Map()),
      countSentPushes: vi.fn(async () => 0),
      listPendingPushes: vi.fn(async () => []),
      claimForSummary: vi.fn(async () => []),
      markDeferred: vi.fn(async (id: string) => void deferred.push(id)),
      markSuppressed: vi.fn(async (id: string) => void suppressed.push(id)),
      ...policy
    };
    const emailSender = {
      sendPasswordResetEmail: vi.fn(async () => undefined),
      sendReminderEmail: vi.fn(async () => undefined)
    };
    return { store, pushPolicy, emailSender, sent, deferred, suppressed };
  }

  const emailReminder = (id: string): DispatchableReminder => ({
    id,
    userId: 'victim-account',
    entityType: 'event',
    entityId: 'e1',
    channel: 'email',
    remindAt: new Date('2026-12-13T08:00:00Z'),
    attemptCount: 1
  });

  it('worker caps emails per account per tick and defers the excess', async () => {
    const claimed = Array.from({ length: 8 }, (_, i) => emailReminder(`r${i}`));
    const fx = dispatchFixture(claimed, { countSentEmails: vi.fn(async () => 0) });
    const result = await processReminderDispatch(
      { now: () => new Date('2026-12-13T08:00:00Z') },
      fx.store,
      { findEmails: async (ids: string[]) => new Map(ids.map((id) => [id, 'v@example.com'])) },
      fx.emailSender as never,
      { isAvailable: () => true, send: vi.fn(async () => undefined) },
      fx.pushPolicy
    );
    expect(fx.emailSender.sendReminderEmail).toHaveBeenCalledTimes(5);
    expect(result.deferred).toBe(3);
  });

  it('worker enforces the per-day email cap and notifications-off', async () => {
    const fx = dispatchFixture([emailReminder('r1')], {
      countSentEmails: vi.fn(async () => 20)
    });
    const result = await processReminderDispatch(
      { now: () => new Date('2026-12-13T08:00:00Z') },
      fx.store,
      { findEmails: async () => new Map([['victim-account', 'v@example.com']]) },
      fx.emailSender as never,
      { isAvailable: () => true, send: vi.fn(async () => undefined) },
      fx.pushPolicy
    );
    expect(fx.emailSender.sendReminderEmail).not.toHaveBeenCalled();
    expect(result.deferred).toBe(1);

    const off = dispatchFixture([emailReminder('r2')], {
      loadPushSettings: vi.fn(
        async () =>
          new Map([
            [
              'victim-account',
              {
                timeZone: 'UTC',
                preferences: { ...DEFAULT_NOTIFICATION_PREFERENCES, notificationsEnabled: false }
              }
            ]
          ])
      )
    });
    const offResult = await processReminderDispatch(
      { now: () => new Date('2026-12-13T08:00:00Z') },
      off.store,
      { findEmails: async () => new Map([['victim-account', 'v@example.com']]) },
      off.emailSender as never,
      { isAvailable: () => true, send: vi.fn(async () => undefined) },
      off.pushPolicy
    );
    expect(off.emailSender.sendReminderEmail).not.toHaveBeenCalled();
    expect(offResult.suppressed).toBe(1);
  });
});

describe('MED-8/B-06 unbounded lists and validation magnitude', () => {
  it('notes list is bounded and search strings are capped', () => {
    expect(listNotesQuerySchema.parse({}).limit).toBe(200);
    expect(listNotesQuerySchema.safeParse({ limit: '5000' }).success).toBe(false);
    expect(listNotesQuerySchema.safeParse({ q: 'x'.repeat(201) }).success).toBe(false);
  });

  it('LIKE wildcards are escaped', () => {
    expect(literalContainsPattern('100%_\\')).toBe('%100\\%\\_\\\\%');
  });

  it('decimal magnitude, sortOrder, version, cursor length are capped', () => {
    expect(
      createGoalSchema.safeParse({
        title: 'G',
        progressType: 'numeric',
        targetValue: '9'.repeat(90_000)
      }).success
    ).toBe(false);
    expect(
      createMilestoneSchema.safeParse({ title: 'M', sortOrder: Number.MAX_SAFE_INTEGER }).success
    ).toBe(false);
    expect(monetaryAmountSchema.safeParse('9'.repeat(90_000)).success).toBe(false);
    expect(
      updateTaskSchema.safeParse({ title: 'T', version: Number.MAX_SAFE_INTEGER }).success
    ).toBe(false);
    expect(listTasksQuerySchema.safeParse({ cursor: 'x'.repeat(2000) }).success).toBe(false);
    expect(listTasksQuerySchema.safeParse({ limit: '25abc' }).success).toBe(false);
  });

  it('pg 22003/22001/22021 map to 400, not 500', async () => {
    const app = express();
    app.get('/boom/:code', (req, _res, next) => next({ code: req.params.code }));
    app.use(globalErrorHandler);
    for (const code of ['22003', '22001', '22021']) {
      const res = await request(app).get(`/boom/${code}`);
      expect(res.status).toBe(400);
    }
  });

  it('strict zod rejects unknown keys; empty PATCH is rejected', () => {
    expect(
      createGoalSchema.safeParse({ title: 'G', progressType: 'milestones', isAdmin: true }).success
    ).toBe(false);
    expect(createNoteSchema.safeParse({ title: 'N', userId: 'x' }).success).toBe(false);
    expect(searchQuerySchema.safeParse({ q: 'x', role: 'admin' }).success).toBe(false);
    expect(updateTaskSchema.safeParse({}).success).toBe(false);
    expect(updateTaskSchema.safeParse({ version: 3 }).success).toBe(false);
    expect(updateTaskSchema.safeParse({ title: 'T' }).success).toBe(true);
    expect(updateHabitSchema.safeParse({}).success).toBe(false);
  });
});

describe('MED-10/MED-11/MED-14 production config', () => {
  const prod = {
    NODE_ENV: 'production',
    DATABASE_URL: 'postgres://lifestyle_app:' + 'Str0ng-DB-pass-42' + '@db.example.com:5432/livora',
    DATABASE_SSL: 'true',
    REDIS_URL: 'redis://:Str0ng-Redis-pass-42@redis.example.com:6379',
    JWT_ACCESS_SECRET: 'jwt-secret-9f8e7d6c5b4a39281706f5e4d3c2b1a0987654321',
    OTP_HMAC_SECRET: 'otp-secret-1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5',
    EMAIL_HOST: 'smtp.example.com',
    EMAIL_USER: 'mailer',
    EMAIL_PASSWORD: 'smtp-pass-42'
  };

  it('accepts a hardened production config', () => {
    expect(validateEnv(prod).NODE_ENV).toBe('production');
  });

  it('rejects sslmode=disable and other DATABASE_URL query overrides', () => {
    expect(() =>
      validateEnv({ ...prod, DATABASE_URL: `${prod.DATABASE_URL}?sslmode=disable` })
    ).toThrow(/not allowed in production/);
    expect(() =>
      validateEnv({ ...prod, DATABASE_URL: `${prod.DATABASE_URL}?host=evil.example.com` })
    ).toThrow(/not allowed in production/);
    // Managed-provider URLs with TLS-strengthening params still pass.
    expect(
      validateEnv({
        ...prod,
        DATABASE_URL: `${prod.DATABASE_URL}?sslmode=require&channel_binding=require`
      }).NODE_ENV
    ).toBe('production');
  });

  it('rejects weak/reused secrets and weak numeric settings', () => {
    expect(() => validateEnv({ ...prod, JWT_ACCESS_SECRET: 'a'.repeat(64) })).toThrow(/too weak/);
    expect(() => validateEnv({ ...prod, OTP_HMAC_SECRET: prod.JWT_ACCESS_SECRET })).toThrow(
      /must differ/
    );
    expect(() => validateEnv({ ...prod, BCRYPT_COST: '4' })).toThrow(/BCRYPT_COST/);
    expect(() => validateEnv({ ...prod, ACCESS_TOKEN_TTL_SECONDS: '31536000' })).toThrow(
      /ACCESS_TOKEN_TTL_SECONDS/
    );
    expect(() => validateEnv({ ...prod, TRUST_PROXY_HOPS: '99' })).toThrow(/TRUST_PROXY_HOPS/);
  });

  it('requires Redis and SMTP authentication in production', () => {
    expect(() => validateEnv({ ...prod, REDIS_URL: 'redis://redis.example.com:6379' })).toThrow(
      /REDIS_URL must include a password/
    );
    expect(() => validateEnv({ ...prod, EMAIL_USER: '', EMAIL_PASSWORD: '' })).toThrow(
      /EMAIL_USER and EMAIL_PASSWORD are required/
    );
  });
});

describe('load shedding, compression, CORS, no-store, CGNAT', () => {
  it('global per-IP limit no longer strangles CGNAT users', () => {
    // 50 users behind one carrier IP x 10 requests = 500 < limit.
    expect(GLOBAL_IP_LIMIT_PER_MINUTE).toBeGreaterThanOrEqual(5000);
  });

  it('sheds past the in-flight cap with 503 and exempts health', async () => {
    const app = express();
    app.use(createLoadSheddingMiddleware(1));
    app.get('/health/live', (_req, res) => res.json({ status: 'ok' }));
    app.get('/slow', (_req, res) => setTimeout(() => res.json({ ok: true }), 200));
    app.use(globalErrorHandler);
    const server = app.listen(0);
    try {
      const port = (server.address() as { port: number }).port;
      const get = (path: string) =>
        new Promise<{ status: number; headers: http.IncomingHttpHeaders }>((resolve, reject) => {
          http
            .get(`http://127.0.0.1:${port}${path}`, (res) => {
              res.resume();
              res.on('end', () => resolve({ status: res.statusCode ?? 0, headers: res.headers }));
            })
            .on('error', reject);
        });
      const first = get('/slow');
      await new Promise((resolve) => setTimeout(resolve, 50));
      const shed = await get('/slow');
      expect(shed.status).toBe(503);
      expect(shed.headers['retry-after']).toBe('1');
      expect((await get('/health/live')).status).toBe(200);
      expect((await first).status).toBe(200);
    } finally {
      server.close();
    }
  });

  it('gzips large JSON, leaves small responses alone', async () => {
    const app = express();
    app.use(createCompressionMiddleware());
    app.get('/big', (_req, res) => res.json({ data: 'x'.repeat(5000) }));
    app.get('/small', (_req, res) => res.json({ ok: true }));
    const server = app.listen(0);
    try {
      const port = (server.address() as { port: number }).port;
      const getRaw = (path: string) =>
        new Promise<{ headers: http.IncomingHttpHeaders; body: Buffer }>((resolve, reject) => {
          http
            .get(
              `http://127.0.0.1:${port}${path}`,
              { headers: { 'Accept-Encoding': 'gzip' } },
              (res) => {
                const chunks: Buffer[] = [];
                res.on('data', (chunk: Buffer) => chunks.push(chunk));
                res.on('end', () => resolve({ headers: res.headers, body: Buffer.concat(chunks) }));
              }
            )
            .on('error', reject);
        });
      const big = await getRaw('/big');
      expect(big.headers['content-encoding']).toBe('gzip');
      expect(big.body.length).toBeLessThan(1000);
      expect(JSON.parse(gunzipSync(big.body).toString()).data).toHaveLength(5000);

      const small = await getRaw('/small');
      expect(small.headers['content-encoding']).toBeUndefined();
    } finally {
      server.close();
    }
  });

  it('CORS only answers allowlisted origins; no-store is set', async () => {
    const app = express();
    app.use(createCorsMiddleware(['https://app.example.com']));
    app.use(noStoreMiddleware);
    app.get('/x', (_req, res) => res.json({ ok: true }));

    const allowed = await request(app).get('/x').set('Origin', 'https://app.example.com');
    expect(allowed.headers['access-control-allow-origin']).toBe('https://app.example.com');
    expect(allowed.headers['cache-control']).toBe('no-store');

    const denied = await request(app).get('/x').set('Origin', 'https://evil.example.com');
    expect(denied.headers['access-control-allow-origin']).toBeUndefined();

    const preflight = await request(app)
      .options('/x')
      .set('Origin', 'https://app.example.com')
      .set('Access-Control-Request-Method', 'POST');
    expect(preflight.status).toBe(204);
  });

  it('rejects utf-16 charset and NUL bytes in bodies', async () => {
    const app = express();
    app.use(enforceJsonContentType);
    app.use(express.json());
    app.use(rejectControlCharacters);
    app.post('/x', (_req, res) => res.json({ ok: true }));
    app.use(globalErrorHandler);

    const charset = await request(app)
      .post('/x')
      .set('Content-Type', 'application/json; charset=utf-16')
      .send('{"a":1}');
    expect(charset.status).toBe(415);

    const nul = await request(app)
      .post('/x')
      .set('Content-Type', 'application/json')
      .send(JSON.stringify({ title: 'a\u0000b' }));
    expect(nul.status).toBe(400);
  });
});

describe('B-03 Idempotency-Key', () => {
  it('replays the first response and 409s on body mismatch', async () => {
    let calls = 0;
    const app = express();
    app.use(express.json());
    // R3-M1: replay runs after authenticate and keys on the user, so the
    // harness authenticates first (identity, not the credential value).
    app.use((req, _res, next) => {
      req.user = { id: 'user-1' } as never;
      next();
    });
    app.use(createIdempotencyMiddleware());
    app.post('/tasks', (_req, res) => {
      calls += 1;
      res.status(201).json({ id: calls });
    });
    app.use(globalErrorHandler);

    const first = await request(app)
      .post('/tasks')
      .set('Idempotency-Key', 'retry-key-1234')
      .set('Authorization', 'Bearer token-a')
      .send({ title: 'T' });
    const replay = await request(app)
      .post('/tasks')
      .set('Idempotency-Key', 'retry-key-1234')
      .set('Authorization', 'Bearer token-a')
      .send({ title: 'T' });
    expect(first.body).toEqual({ id: 1 });
    expect(replay.body).toEqual({ id: 1 });
    expect(replay.headers['idempotency-replayed']).toBe('true');
    expect(calls).toBe(1);

    const mismatch = await request(app)
      .post('/tasks')
      .set('Idempotency-Key', 'retry-key-1234')
      .set('Authorization', 'Bearer token-a')
      .send({ title: 'Different' });
    expect(mismatch.status).toBe(409);
  });
});

describe('B-04 signed cursors', () => {
  it('sign/verify round-trips and rejects tampering', () => {
    const binding = { userId: 'user-1', endpoint: 'test' };
    const signed = signCursor('aGVsbG8=', binding);
    expect(verifyCursor(signed, binding)).toBe('aGVsbG8=');
    expect(verifyCursor('aGVsbG8=', binding)).toBeNull();
    expect(verifyCursor(`${signed}x`, binding)).toBeNull();
    // R3-L1: bound to user + endpoint.
    expect(verifyCursor(signed, { userId: 'user-2', endpoint: 'test' })).toBeNull();
    expect(verifyCursor(signed, { userId: 'user-1', endpoint: 'other' })).toBeNull();
  });

  it('task cursor rejects forged out-of-range values even when signed', () => {
    const payload = Buffer.from(
      JSON.stringify({
        v: 2,
        sort: 'priority',
        order: 'asc',
        value: 9_999_999_999,
        id: 'd9b73678-75f1-432a-bc91-231362095cb7'
      })
    ).toString('base64');
    expect(() =>
      decodeTaskCursor(
        signCursor(payload, { userId: 'user-1', endpoint: 'tasks' }),
        'priority',
        'asc',
        'user-1'
      )
    ).toThrow();
    expect(() => decodeTaskCursor(payload, 'priority', 'asc', 'user-1')).toThrow();
  });
});

describe('B-09 DST day bounds', () => {
  it('spring-forward day is 23 hours, fall-back day is 25', () => {
    const spring = getDayBoundsUtc('2026-03-08', 'America/New_York');
    expect(spring.startOfDayUtc.toISOString()).toBe('2026-03-08T05:00:00.000Z');
    expect(spring.endOfDayUtc.getTime() - spring.startOfDayUtc.getTime()).toBe(
      23 * 60 * 60 * 1000 - 1
    );
    const fall = getDayBoundsUtc('2026-11-01', 'America/New_York');
    expect(fall.startOfDayUtc.toISOString()).toBe('2026-11-01T04:00:00.000Z');
    expect(fall.endOfDayUtc.getTime() - fall.startOfDayUtc.getTime()).toBe(25 * 60 * 60 * 1000 - 1);
  });
});

describe('analytics habit range reader (fan-out)', () => {
  it('answers a range with two queries', async () => {
    let queries = 0;
    const results: unknown[][] = [
      [
        {
          id: 'h1',
          freq: 'daily',
          interval: 1,
          by_weekday: null,
          by_month_day: null,
          by_month: null,
          start_date: '2026-01-01',
          end_date: null,
          occurrence_limit: null
        }
      ],
      [{ habit_id: 'h1', checkin_date: '2026-12-08' }]
    ];
    const builder: Record<string, unknown> = {};
    for (const method of ['leftJoin', 'select', 'where', 'limit']) {
      builder[method] = () => builder;
    }
    builder.execute = async () => {
      queries += 1;
      return results.shift() ?? [];
    };
    const db = { selectFrom: () => builder };
    const reader = new PgHabitReader(db as never);
    const range = await reader.listForRange('u1', '2026-12-07', '2026-12-13');
    expect(queries).toBe(2);
    expect(range[0]?.dueDates).toHaveLength(7);
    expect(range[0]?.doneDates).toEqual(['2026-12-08']);
  });
});
