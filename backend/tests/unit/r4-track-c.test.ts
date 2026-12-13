/**
 * Round-4 Track C regressions: R3-M5 habit CPU/cap, R3-L1 bound
 * cursors, R3-L2 compression auth exclusion, R3-L6 CGNAT burst/sustained.
 */
import { describe, expect, it, vi } from 'vitest';
import express from 'express';
import http from 'node:http';
import {
  getScheduledDates,
  computeStreaks,
  computeStreaksForRule,
  type HabitScheduleRule
} from '../../src/features/habits/streaks-engine.js';
import { PgHabitsRepository } from '../../src/features/habits/habits.repository.pg.js';
import { MAX_HABITS_PER_USER } from '../../src/features/habits/habits.types.js';
import {
  signCursor,
  verifyCursor,
  MAX_CURSOR_LENGTH
} from '../../src/core/pagination/cursor-signing.js';
import { createCompressionMiddleware } from '../../src/core/middleware/compression.js';
import {
  GLOBAL_IP_LIMIT_PER_MINUTE,
  GLOBAL_IP_BURST_LIMIT_PER_10_SECONDS,
  GLOBAL_IP_SUSTAINED_LIMIT_PER_10_MINUTES
} from '../../src/app.js';

const TODAY = '2026-12-13';

describe('R3-M5 streak fast path equivalence', () => {
  const rules: HabitScheduleRule[] = [
    { freq: 'daily', interval: 1, startDate: '1990-01-01' },
    { freq: 'daily', interval: 3, startDate: '2020-02-29' },
    { freq: 'daily', interval: 365, startDate: '2000-01-01' },
    { freq: 'weekly', interval: 1, byWeekday: [1, 3, 5], startDate: '2015-06-15' },
    { freq: 'weekly', interval: 2, byWeekday: [7], startDate: '1999-12-31' },
    { freq: 'weekly', interval: 1, byWeekday: [2, 2, 9, 0], startDate: '2026-01-05' },
    { freq: 'weekly', interval: 1, byWeekday: null, startDate: TODAY },
    { freq: 'daily', interval: 1, startDate: '2027-01-01' }
  ];

  it('matches the string-materializing path for done/skipped/missed mixes', () => {
    for (const rule of rules) {
      const dates = getScheduledDates(rule, TODAY);
      const checkins = dates
        .filter((_, i) => i % 4 !== 0)
        .map((date, i) => ({
          date,
          status: (i % 7 === 0 ? 'skipped' : 'done') as 'done' | 'skipped'
        }));
      const map = new Map(checkins.map((c) => [c.date, c.status]));
      expect(computeStreaksForRule(rule, checkins, TODAY)).toEqual(
        computeStreaks(dates, map, TODAY)
      );
      // Unsorted input and duplicate dates (last wins) agree too.
      const shuffled = [...checkins].reverse();
      expect(computeStreaksForRule(rule, shuffled, TODAY)).toEqual(
        computeStreaks(dates, map, TODAY)
      );
      expect(computeStreaksForRule(rule, [], TODAY)).toEqual(
        computeStreaks(dates, new Map(), TODAY)
      );
    }
  });

  it('100 ancient daily habits compute in a fraction of the old cost', () => {
    const rule: HabitScheduleRule = { freq: 'daily', interval: 1, startDate: '1990-01-01' };
    // Relative bound (same process/conditions): old path measured
    // ~365ms vs ~6ms for this loop; absolute bounds flake under load.
    const oldStarted = performance.now();
    for (let i = 0; i < 100; i++) computeStreaks(getScheduledDates(rule, TODAY), new Map(), TODAY);
    const oldMs = performance.now() - oldStarted;
    const newStarted = performance.now();
    for (let i = 0; i < 100; i++) computeStreaksForRule(rule, [], TODAY);
    const newMs = performance.now() - newStarted;
    expect(newMs).toBeLessThan(oldMs / 3);
  });
});

describe('R3-M5 habit cap', () => {
  function fakeDb(count: number) {
    const insert = vi.fn();
    const chain: Record<string, unknown> = {};
    for (const method of ['select', 'where', 'values', 'returningAll']) {
      chain[method] = vi.fn(() => chain);
    }
    chain.executeTakeFirst = vi.fn(async () => ({ count }));
    chain.executeTakeFirstOrThrow = vi.fn(async () => ({ id: 'habit-1' }));
    const trx = {
      // Kysely raw SQL (advisory lock) goes through the executor.
      getExecutor: () => ({
        transformQuery: (node: unknown) => node,
        compileQuery: (query: unknown) => ({ sql: '', parameters: [], query }),
        executeQuery: vi.fn(async () => ({ rows: [] }))
      }),
      selectFrom: vi.fn(() => chain),
      insertInto: vi.fn(() => {
        insert();
        return chain;
      })
    };
    return {
      insert,
      db: {
        transaction: () => ({
          execute: (cb: (t: typeof trx) => Promise<unknown>) => cb(trx)
        })
      }
    };
  }

  const input = {
    userId: 'user-1',
    name: 'Read',
    startDate: '2026-12-01',
    recurrence: { freq: 'daily' as const }
  };

  it('rejects creation at the cap with QUOTA_EXCEEDED before inserting', async () => {
    const { db, insert } = fakeDb(MAX_HABITS_PER_USER);
    const repository = new PgHabitsRepository(db as never);
    await expect(repository.createWithRecurrence(input)).rejects.toMatchObject({
      httpStatus: 409,
      code: 'QUOTA_EXCEEDED'
    });
    expect(insert).not.toHaveBeenCalled();
  });

  it('allows creation below the cap', async () => {
    const { db, insert } = fakeDb(MAX_HABITS_PER_USER - 1);
    const repository = new PgHabitsRepository(db as never);
    await expect(repository.createWithRecurrence(input)).resolves.toBeDefined();
    expect(insert).toHaveBeenCalled();
  });
});

describe('R3-L1 bound cursors', () => {
  const binding = { userId: 'user-1', endpoint: 'habits' };

  it('rejects cross-user, cross-endpoint and legacy v1 cursors', () => {
    const signed = signCursor('aGVsbG8=', binding);
    expect(signed.startsWith('v2.')).toBe(true);
    expect(verifyCursor(signed, binding)).toBe('aGVsbG8=');
    expect(verifyCursor(signed, { userId: 'user-2', endpoint: 'habits' })).toBeNull();
    expect(verifyCursor(signed, { userId: 'user-1', endpoint: 'tasks' })).toBeNull();
    expect(verifyCursor(signed.replace('v2.', 'v1.'), binding)).toBeNull();
  });

  it('accepts legitimately long cursors up to the sane bound only', () => {
    const longPayload = 'A'.repeat(700);
    const signed = signCursor(longPayload, binding);
    expect(signed.length).toBeGreaterThan(512);
    expect(verifyCursor(signed, binding)).toBe(longPayload);
    const oversized = signCursor('A'.repeat(MAX_CURSOR_LENGTH), binding);
    expect(oversized.length).toBeGreaterThan(MAX_CURSOR_LENGTH);
    expect(verifyCursor(oversized, binding)).toBeNull();
  });
});

describe('R3-L2 compression', () => {
  it('never gzips auth responses, still gzips ordinary JSON', async () => {
    const app = express();
    app.use(createCompressionMiddleware());
    app.post('/api/v1/auth/login', (_req, res) => res.json({ token: 'x'.repeat(5000) }));
    app.get('/api/v1/tasks', (_req, res) => res.json({ data: 'x'.repeat(5000) }));
    const server = app.listen(0);
    try {
      const port = (server.address() as { port: number }).port;
      const raw = (method: string, path: string) =>
        new Promise<http.IncomingHttpHeaders>((resolve, reject) => {
          http
            .request(
              { host: '127.0.0.1', port, path, method, headers: { 'Accept-Encoding': 'gzip' } },
              (res) => {
                res.resume();
                res.on('end', () => resolve(res.headers));
              }
            )
            .on('error', reject)
            .end();
        });
      expect((await raw('POST', '/api/v1/auth/login'))['content-encoding']).toBeUndefined();
      expect((await raw('GET', '/api/v1/tasks'))['content-encoding']).toBe('gzip');
    } finally {
      server.close();
    }
  });
});

describe('R3-L6 CGNAT limiter shape', () => {
  it('keeps the CGNAT minute allowance but bounds burst and sustained rate', () => {
    expect(GLOBAL_IP_LIMIT_PER_MINUTE).toBeGreaterThanOrEqual(5000);
    // Burst: cannot spend the whole minute allowance in one second.
    expect(GLOBAL_IP_BURST_LIMIT_PER_10_SECONDS).toBeLessThan(GLOBAL_IP_LIMIT_PER_MINUTE);
    // Sustained average is well below the per-minute peak rate.
    expect(GLOBAL_IP_SUSTAINED_LIMIT_PER_10_MINUTES / 600).toBeLessThan(
      GLOBAL_IP_LIMIT_PER_MINUTE / 60
    );
  });
});
