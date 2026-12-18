/**
 * Regression tests for Round 3 Track A findings (fix/r4-track-a):
 * R3-H1 OTP on unbounded Redis, R3-M1 idempotency before auth,
 * R3-M4 analytics stampede + limiter interference, R3-L3 load-shedding
 * health prefix + slow-body slots, R3-L4 health probe queue growth.
 */

import { describe, it, expect, vi } from 'vitest';
import express, { type NextFunction, type Request, type Response } from 'express';
import request from 'supertest';
import http from 'node:http';
import type { Redis } from 'ioredis';

import { RedisOtpStore } from '../../src/core/security/otp-service.js';
import { AppError } from '../../src/core/errors/app-error.js';
import { checkRedisHealth, otpRedisOptions } from '../../src/infrastructure/redis/redis-client.js';
import {
  createIdempotencyMiddleware,
  isIdempotencyApplicable,
  IdempotencyStore
} from '../../src/core/middleware/idempotency.js';
import {
  createBodyReadDeadlineMiddleware,
  createLoadSheddingMiddleware
} from '../../src/core/middleware/load-shedding.js';
import { globalErrorHandler } from '../../src/core/middleware/error-handler.js';
import { AnalyticsService } from '../../src/features/analytics/analytics.service.js';
import { createAnalyticsRouter } from '../../src/features/analytics/analytics.routes.js';
import { FakeClock } from '../../src/core/time/clock.js';

describe('R3-H1 OTP commands settle fast and fail closed when Redis is hung/refused', () => {
  const hanging = {
    set: vi.fn(() => new Promise(() => undefined)),
    eval: vi.fn(() => new Promise(() => undefined)),
    mget: vi.fn(() => new Promise(() => undefined))
  } as unknown as Redis;

  it('hung Redis: every OTP operation rejects 503 within the deadline', async () => {
    const store = new RedisOtpStore(hanging, 50);
    const operations = [
      () => store.checkCooldown('u1'),
      () => store.acquireCooldown('u1'),
      () => store.releaseCooldown('u1', 'tok'),
      () => store.generateAndStoreCode('u1'),
      () => store.verifyAndConsumeCode('u1', '123456'),
      () => store.prepareDurableCode('u1', 'req-1', 'tok', false),
      () => store.releasePreDelivery('u1', 'req-1', 'tok')
    ];
    for (const operation of operations) {
      const started = Date.now();
      const error = await operation().catch((err: unknown) => err);
      expect(error).toBeInstanceOf(AppError);
      expect((error as AppError).httpStatus).toBe(503);
      expect(Date.now() - started).toBeLessThan(1000);
    }
  });

  it('refused Redis: rejects 503 immediately, never verifies a code', async () => {
    const refused = {
      set: vi.fn(async () => {
        throw new Error('connect ECONNREFUSED redis://:secret@host:6379');
      }),
      eval: vi.fn(async () => {
        throw new Error('connect ECONNREFUSED');
      }),
      mget: vi.fn(async () => {
        throw new Error('connect ECONNREFUSED');
      })
    } as unknown as Redis;
    const store = new RedisOtpStore(refused, 50);
    const error = await store.verifyAndConsumeCode('u1', '123456').catch((err: unknown) => err);
    expect(error).toBeInstanceOf(AppError);
    expect((error as AppError).httpStatus).toBe(503);
    expect((error as AppError).safeMessage).not.toContain('secret');
    await expect(store.acquireCooldown('u1')).rejects.toMatchObject({ httpStatus: 503 });
  });

  it('OTP Redis options stay strictly bounded with offline queue disabled', () => {
    const options = otpRedisOptions();
    expect(options.commandTimeout).toBe(3000);
    expect(options.connectTimeout).toBe(5000);
    expect(options.enableOfflineQueue).toBe(false);
    expect(options.maxRetriesPerRequest).toBe(1);
    expect(options.lazyConnect).toBe(true);
  });

  it('cold start: waits for a lazy/waking Redis client within the deadline, then fails closed if never ready', async () => {
    const { EventEmitter } = await import('node:events');
    const waking = new EventEmitter() as InstanceType<typeof EventEmitter> & {
      status: string;
      connect: () => Promise<void>;
      set: () => Promise<string>;
    };
    waking.status = 'wait';
    waking.connect = vi.fn(async () => {
      waking.status = 'connecting';
      setTimeout(() => {
        waking.status = 'ready';
        waking.emit('ready');
      }, 25);
    });
    waking.set = vi.fn(async () => {
      if (waking.status !== 'ready') throw new Error("Stream isn't writeable");
      return 'OK';
    });

    const token = await new RedisOtpStore(waking as unknown as Redis, 500).acquireCooldown('u1');
    expect(token).toEqual(expect.any(String));
    expect(waking.connect).toHaveBeenCalledTimes(1);
    expect(waking.listenerCount('ready')).toBe(0);

    const dead = new EventEmitter() as InstanceType<typeof EventEmitter> & {
      status: string;
      set: () => Promise<string>;
    };
    dead.status = 'reconnecting';
    dead.set = vi.fn(async () => 'OK');
    await expect(
      new RedisOtpStore(dead as unknown as Redis, 40).acquireCooldown('u1')
    ).rejects.toMatchObject({ httpStatus: 503 });
    expect(dead.set).not.toHaveBeenCalled();
    expect(dead.listenerCount('ready')).toBe(0);
    expect(dead.listenerCount('end')).toBe(0);
  });
});

describe('R3-L4 health probe coalescing', () => {
  it('concurrent probes share one ping; a later probe pings again', async () => {
    let pings = 0;
    const client = {
      ping: async () => {
        pings += 1;
        await new Promise((resolve) => setTimeout(resolve, 50));
        return 'PONG';
      }
    } as unknown as Redis;
    const results = await Promise.all(
      Array.from({ length: 5 }, () => checkRedisHealth(client, 1000))
    );
    expect(results).toEqual([true, true, true, true, true]);
    expect(pings).toBe(1);
    expect(await checkRedisHealth(client, 1000)).toBe(true);
    expect(pings).toBe(2);
  });

  it('cold start: waits for ready within the deadline instead of instant 503', async () => {
    // Fail-fast client (offline queue off): ping before 'ready' rejects
    // immediately, which made the first /health/ready after boot 503.
    const { EventEmitter } = await import('node:events');
    const client = new EventEmitter() as InstanceType<typeof EventEmitter> & {
      status: string;
      ping: () => Promise<string>;
    };
    client.status = 'connecting';
    client.ping = async () => {
      if (client.status !== 'ready') throw new Error("Stream isn't writeable");
      return 'PONG';
    };
    const probe = checkRedisHealth(client as unknown as Redis, 1000);
    setTimeout(() => {
      client.status = 'ready';
      client.emit('ready');
    }, 30);
    await expect(probe).resolves.toBe(true);
  });

  it('never-ready client settles false at the deadline', async () => {
    const { EventEmitter } = await import('node:events');
    const client = new EventEmitter() as InstanceType<typeof EventEmitter> & {
      status: string;
      ping: () => Promise<string>;
    };
    client.status = 'reconnecting';
    client.ping = async () => 'PONG';
    const started = Date.now();
    await expect(checkRedisHealth(client as unknown as Redis, 40)).resolves.toBe(false);
    expect(Date.now() - started).toBeLessThan(1000);
    expect(client.listenerCount('ready')).toBe(0);
  });

  it('hung ping settles false at the deadline instead of queueing', async () => {
    let pings = 0;
    const client = {
      ping: () => {
        pings += 1;
        return new Promise(() => undefined);
      }
    } as unknown as Redis;
    const started = Date.now();
    const results = await Promise.all(
      Array.from({ length: 3 }, () => checkRedisHealth(client, 30))
    );
    expect(results).toEqual([false, false, false]);
    expect(pings).toBe(1);
    expect(Date.now() - started).toBeLessThan(1000);
  });
});

describe('R3-M1 idempotency after auth, keyed by user + full URL, byte-bounded', () => {
  function buildApp() {
    let calls = 0;
    const app = express();
    app.use(express.json());
    // Stands in for authenticate: identity comes from the session, the
    // Authorization value itself is irrelevant (rotation-safe).
    app.use((req: Request, _res: Response, next: NextFunction) => {
      const userId = req.headers['x-test-user'];
      if (typeof userId === 'string') req.user = { id: userId } as never;
      next();
    });
    app.use(createIdempotencyMiddleware());
    app.post('/tasks', (_req, res) => {
      calls += 1;
      res.status(201).json({ id: calls });
    });
    app.use(globalErrorHandler);
    return { app, calls: () => calls };
  }

  const post = (app: express.Express, path: string) =>
    request(app).post(path).set('Idempotency-Key', 'retry-key-1234').send({ title: 'T' });

  it('replays for the same user across token rotation, not across users or query', async () => {
    const { app, calls } = buildApp();
    const first = await post(app, '/tasks?projectId=1')
      .set('x-test-user', 'user-1')
      .set('Authorization', 'Bearer token-old');
    const rotated = await post(app, '/tasks?projectId=1')
      .set('x-test-user', 'user-1')
      .set('Authorization', 'Bearer token-new');
    expect(first.body).toEqual({ id: 1 });
    expect(rotated.body).toEqual({ id: 1 });
    expect(rotated.headers['idempotency-replayed']).toBe('true');
    expect(calls()).toBe(1);

    const otherQuery = await post(app, '/tasks?projectId=2').set('x-test-user', 'user-1');
    expect(otherQuery.body).toEqual({ id: 2 });

    const otherUser = await post(app, '/tasks?projectId=1').set('x-test-user', 'user-2');
    expect(otherUser.body).toEqual({ id: 3 });
    expect(calls()).toBe(3);
  });

  it('never replays without an authenticated user (revoked/expired credential)', async () => {
    const { app, calls } = buildApp();
    await post(app, '/tasks').set('x-test-user', 'user-1');
    expect(calls()).toBe(1);
    // Same key/body/credential shape, but authenticate produced no user:
    // the stored response must not leak.
    const unauthenticated = await post(app, '/tasks').set('Authorization', 'Bearer revoked-token');
    expect(unauthenticated.status).toBe(401);
    expect(unauthenticated.headers['idempotency-replayed']).toBeUndefined();
    expect(calls()).toBe(1);
  });

  it('scope exclusion is segment-exact and case-insensitive', () => {
    const req = (path: string) =>
      ({ method: 'POST', path, headers: { 'idempotency-key': 'retry-key-1234' } }) as never;
    expect(isIdempotencyApplicable(req('/auth/login'))).toBe(false);
    expect(isIdempotencyApplicable(req('/AUTH/login'))).toBe(false);
    expect(isIdempotencyApplicable(req('/ai/chat'))).toBe(false);
    expect(isIdempotencyApplicable(req('/authors'))).toBe(true);
    expect(isIdempotencyApplicable(req('/tasks'))).toBe(true);
  });

  it('store caps total bytes, per-entry bytes, and per-user share', () => {
    const store = new IdempotencyStore({
      maxEntries: 100,
      maxTotalBytes: 4096,
      maxEntryBytes: 1024,
      maxEntriesPerUser: 3,
      maxBytesPerUser: 2048
    });
    const entry = (userId: string, size: number) => ({
      userId,
      bodyHash: 'h',
      status: 201,
      body: 'x'.repeat(size),
      contentType: 'application/json'
    });

    // Per-entry cap: oversized response is not retained at all.
    store.finish('big', entry('user-1', 5000));
    expect(store.lookup('big')).toBeUndefined();

    // Per-user cap: user-1 flooding evicts only their own oldest.
    store.finish('victim', entry('user-2', 100));
    for (let i = 0; i < 10; i += 1) store.finish(`flood-${i}`, entry('user-1', 100));
    expect(store.lookup('victim')).toBeDefined();
    expect(store.size).toBeLessThanOrEqual(4);

    // Total byte cap holds under many distinct users.
    for (let i = 0; i < 50; i += 1) store.finish(`u${i}`, entry(`user-${i}`, 500));
    expect(store.retainedBytes).toBeLessThanOrEqual(4096);
  });
});

describe('R3-M4 analytics coalescing and namespaced limiter', () => {
  function buildService() {
    let selectFromCalls = 0;
    let failing = false;
    const builder: Record<string, unknown> = {};
    for (const method of ['select', 'where', 'groupBy', 'leftJoin', 'limit']) {
      builder[method] = () => builder;
    }
    builder.executeTakeFirst = async () => {
      await new Promise((resolve) => setTimeout(resolve, 30));
      if (failing) throw new Error('db down');
      return { count: 0 };
    };
    builder.execute = async () => {
      await new Promise((resolve) => setTimeout(resolve, 30));
      if (failing) throw new Error('db down');
      return [];
    };
    const db = {
      selectFrom: () => {
        selectFromCalls += 1;
        return builder;
      }
    };
    const service = new AnalyticsService(
      db as never,
      { countOverdue: async () => 0 } as never,
      { listForRange: async () => [] } as never,
      {
        countActiveSubscriptions: async () => 0,
        listSubscriptionsDueBetween: async () => []
      } as never,
      new FakeClock()
    );
    return {
      service,
      selectFromCalls: () => selectFromCalls,
      setFailing: (value: boolean) => {
        failing = value;
      }
    };
  }

  it('concurrent cold requests share one compute; warm cache computes zero', async () => {
    const { service, selectFromCalls } = buildService();
    const results = await Promise.all(
      Array.from({ length: 5 }, () => service.getSummary('user-1', 'UTC', 7))
    );
    const oneCompute = selectFromCalls();
    expect(oneCompute).toBeGreaterThan(0);
    for (const result of results) expect(result).toEqual(results[0]);

    await service.getSummary('user-1', 'UTC', 7);
    expect(selectFromCalls()).toBe(oneCompute);

    // A different user is a different key and computes separately.
    await service.getSummary('user-2', 'UTC', 7);
    expect(selectFromCalls()).toBe(oneCompute * 2);
  });

  it('a failed compute is not cached and does not poison the key', async () => {
    const { service, setFailing } = buildService();
    setFailing(true);
    await expect(service.getSummary('user-1', 'UTC', 7)).rejects.toThrow('db down');
    setFailing(false);
    const summary = await service.getSummary('user-1', 'UTC', 7);
    expect(summary.rangeDays).toBe(7);
  });

  it('analytics limiter uses its own namespaced key at 120/min', async () => {
    const consumed: Array<{ key: string; limit: number }> = [];
    const app = express();
    app.use(
      '/analytics',
      createAnalyticsRouter({
        service: { getSummary: async () => ({ ok: true }) } as never,
        authenticate: (req: Request, _res: Response, next: NextFunction) => {
          req.user = { id: 'user-9', timezone: 'UTC' } as never;
          next();
        },
        rateLimiter: {
          consume: async (key: string, limit: number) => {
            consumed.push({ key, limit });
            return { allowed: true, remaining: limit - 1, resetSeconds: 60 };
          }
        }
      })
    );
    app.use(globalErrorHandler);
    const response = await request(app).get('/analytics?days=7');
    expect(response.status).toBe(200);
    expect(consumed).toEqual([{ key: 'analytics:user:user-9', limit: 120 }]);
  });
});

describe('R3-L3 load shedding exact health paths and slow-body deadline', () => {
  it('only exact probe paths bypass the cap', async () => {
    const app = express();
    app.use(createLoadSheddingMiddleware(1));
    app.get('/health/live', (_req, res) => res.json({ status: 'ok' }));
    app.get('/health/ready', (_req, res) => res.json({ status: 'ok' }));
    app.get('/healthXYZ', (_req, res) => res.json({ status: 'ok' }));
    app.get('/slow', (_req, res) => setTimeout(() => res.json({ ok: true }), 250));
    app.use(globalErrorHandler);
    const server = app.listen(0);
    try {
      const port = (server.address() as { port: number }).port;
      const get = (path: string) =>
        new Promise<number>((resolve, reject) => {
          http
            .get(`http://127.0.0.1:${port}${path}`, (res) => {
              res.resume();
              res.on('end', () => resolve(res.statusCode ?? 0));
            })
            .on('error', reject);
        });
      const first = get('/slow');
      await new Promise((resolve) => setTimeout(resolve, 50));
      expect(await get('/health/live')).toBe(200);
      expect(await get('/health/ready')).toBe(200);
      expect(await get('/healthXYZ')).toBe(503);
      expect(await get('/health')).toBe(503);
      expect(await first).toBe(200);
    } finally {
      server.close();
    }
  });

  it('trickling body is cut at the deadline and frees its slot', async () => {
    const shedding = createLoadSheddingMiddleware(1);
    const app = express();
    app.use(shedding);
    app.use(createBodyReadDeadlineMiddleware(100));
    app.use(express.json());
    app.post('/x', (_req, res) => res.json({ ok: true }));
    app.get('/ok', (_req, res) => res.json({ ok: true }));
    app.use(globalErrorHandler);
    const server = app.listen(0);
    try {
      const port = (server.address() as { port: number }).port;

      const trickleStatus = await new Promise<number>((resolve) => {
        let status = 0;
        const req = http.request(
          {
            host: '127.0.0.1',
            port,
            path: '/x',
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'Content-Length': '100' }
          },
          (res) => {
            status = res.statusCode ?? 0;
            res.resume();
            res.on('end', () => resolve(status));
          }
        );
        req.on('error', () => resolve(status));
        req.write('{"title":"partial');
        // Never finish the body: the deadline must cut this request.
      });
      expect(trickleStatus).toBe(408);

      // Slot freed: the next request is admitted instead of shed.
      await vi.waitFor(() => expect(shedding.inFlight()).toBe(0));
      const after = await request(app).get('/ok');
      expect(after.status).toBe(200);

      // A normal fast body is unaffected.
      const fast = await request(app).post('/x').send({ title: 'T' });
      expect(fast.status).toBe(200);
    } finally {
      server.close();
    }
  });
});
