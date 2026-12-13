/**
 * src/core/middleware/rate-limiter.ts
 *
 * Implements Section 16.3 & ADR-016: Rate Limiting Architecture.
 * Provides Redis-backed sliding/fixed window rate limiting with fallback.
 *
 * Degraded-mode policy (F-03):
 *  - The general availability policy stays fail-open (`allow`) for ordinary
 *    routes: a cache outage must not take the whole product down.
 *  - Security-sensitive routes (authentication) must NOT lose brute-force
 *    protection when Redis is unavailable. They opt into either
 *    `fail-closed` (reject with 503) or `bounded-fallback` (fall back to a
 *    tightly bounded process-local quota, default one third of the Redis
 *    quota). `bounded-fallback` keeps abuse protection without making a
 *    Redis outage a full authentication outage.
 */

import { createHash } from 'node:crypto';
import type { Request, Response, NextFunction } from 'express';
import type { Redis } from 'ioredis';
import { AppError } from '../errors/app-error.js';
import { logger } from '../logger/logger.js';
import { correlationId } from '../logger/log-minimization.js';

export interface RateLimitResult {
  allowed: boolean;
  remaining: number;
  resetSeconds: number;
  /** Backing store failed; the degraded policy decided what happened next. */
  unavailable?: boolean;
}

export interface RateLimiter {
  consume(key: string, limit: number, windowSeconds: number): Promise<RateLimitResult>;
  /**
   * Optional (R3-M2): give back one previously consumed unit, e.g. when a
   * later quota in a chain rejects or the downstream provider call fails
   * before producing output, so the attempt does not burn the daily
   * budget. Best effort and floored at zero; a window that already rolled
   * over simply absorbs the decrement (bounded by the number of refunds).
   */
  refund?(key: string): Promise<void>;
  /**
   * Optional (R3-L5): read the current count without consuming, for
   * failure-only caps that record a unit only after a failed attempt.
   * `unavailable: true` mirrors consume's degraded signal.
   */
  peek?(
    key: string,
    limit: number,
    windowSeconds: number
  ): Promise<{ count: number; resetSeconds: number; unavailable?: boolean }>;
}

/**
 * Limiter keys are hashed before they reach any store: callers embed
 * emails/IPs in keys, and an uncapped 90k-char email previously became a
 * 90k-char Redis key (and plaintext PII in the keyspace). A fixed-size
 * SHA-256 digest bounds key size and keeps identifiers out of Redis.
 */
export function hashRateLimitKey(key: string): string {
  return createHash('sha256').update(key, 'utf8').digest('hex');
}

/** Hard deadline for one limiter decision, independent of client config. */
export const RATE_LIMIT_DEADLINE_MS = 300;

export class RedisRateLimiter implements RateLimiter {
  constructor(
    private readonly redis: Redis,
    private readonly deadlineMs: number = RATE_LIMIT_DEADLINE_MS
  ) {}

  public async consume(
    key: string,
    limit: number,
    windowSeconds: number
  ): Promise<RateLimitResult> {
    const redisKey = `ratelimit:${hashRateLimitKey(key)}`;
    let timer: NodeJS.Timeout | undefined;
    try {
      // One atomic operation: concurrent first hits cannot extend the fixed window,
      // and a failed second network round-trip cannot leave an immortal counter.
      // Deadline race (audit HIGH-1): even if the client is misconfigured
      // or Redis hangs silently, the degraded policy runs within
      // deadlineMs instead of stalling the request. The dedicated
      // fail-fast client (redis-client.ts) is the first line; this is
      // the guarantee that does not depend on client options.
      const evalPromise = this.redis.eval(
        `local count = redis.call('INCR', KEYS[1])
         local ttl = redis.call('TTL', KEYS[1])
         if ttl < 0 then
           redis.call('EXPIRE', KEYS[1], ARGV[1])
           ttl = tonumber(ARGV[1])
         end
         return {count, ttl}`,
        1,
        redisKey,
        windowSeconds
      );
      evalPromise.catch(() => undefined);
      const result: unknown = await Promise.race([
        evalPromise,
        new Promise<never>((_, reject) => {
          timer = setTimeout(() => reject(new Error('Rate limiter deadline')), this.deadlineMs);
        })
      ]);
      if (!Array.isArray(result) || result.length !== 2) {
        throw new Error('Invalid rate limit response');
      }
      const count = Number(result[0]);
      const ttl = Number(result[1]);
      if (!Number.isSafeInteger(count) || count < 1 || !Number.isSafeInteger(ttl) || ttl < 0) {
        throw new Error('Invalid rate limit counters');
      }

      const allowed = count <= limit;
      const remaining = Math.max(0, limit - count);

      return {
        allowed,
        remaining,
        resetSeconds: Math.max(1, ttl)
      };
    } catch {
      // Provider error strings may contain connection URLs/passwords: do not log them.
      // The caller (middleware) applies the route's documented degraded policy.
      logger.warn('Redis rate limiter unavailable', { backend: 'redis' });
      return {
        allowed: true,
        remaining: 1,
        unavailable: true,
        resetSeconds: windowSeconds
      };
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  public async refund(key: string): Promise<void> {
    try {
      const evalPromise = this.redis.eval(
        `local count = tonumber(redis.call('GET', KEYS[1]) or '0')
         if count > 0 then return redis.call('DECR', KEYS[1]) end
         return 0`,
        1,
        `ratelimit:${hashRateLimitKey(key)}`
      );
      evalPromise.catch(() => undefined);
      await Promise.race([
        evalPromise,
        new Promise<never>((_, reject) => {
          setTimeout(() => reject(new Error('Rate limiter deadline')), this.deadlineMs).unref?.();
        })
      ]);
    } catch {
      // Best effort: a lost refund only over-counts one unit until expiry.
      logger.warn('Redis rate limiter refund unavailable', { backend: 'redis' });
    }
  }

  public async peek(
    key: string,
    _limit: number,
    windowSeconds: number
  ): Promise<{ count: number; resetSeconds: number; unavailable?: boolean }> {
    try {
      const evalPromise = this.redis.eval(
        `return {tonumber(redis.call('GET', KEYS[1]) or '0'), redis.call('TTL', KEYS[1])}`,
        1,
        `ratelimit:${hashRateLimitKey(key)}`
      );
      evalPromise.catch(() => undefined);
      const result: unknown = await Promise.race([
        evalPromise,
        new Promise<never>((_, reject) => {
          setTimeout(() => reject(new Error('Rate limiter deadline')), this.deadlineMs).unref?.();
        })
      ]);
      if (!Array.isArray(result) || result.length !== 2) throw new Error('Invalid peek response');
      const count = Number(result[0]);
      const ttl = Number(result[1]);
      if (!Number.isSafeInteger(count) || count < 0) throw new Error('Invalid peek counters');
      return { count, resetSeconds: ttl > 0 ? ttl : windowSeconds };
    } catch {
      logger.warn('Redis rate limiter unavailable', { backend: 'redis' });
      return { count: 0, resetSeconds: windowSeconds, unavailable: true };
    }
  }
}

/** Bounded process-local limiter. Used as the degraded-mode fallback and in tests. */
export class MemoryRateLimiter implements RateLimiter {
  private readonly store = new Map<string, { count: number; expiresAt: number }>();
  private readonly maxKeys: number;
  private lastSweepAt = 0;

  constructor(options: { maxKeys?: number } = {}) {
    this.maxKeys = options.maxKeys ?? 10_000;
    if (!Number.isInteger(this.maxKeys) || this.maxKeys < 1) {
      throw new Error('Invalid memory rate limiter bound');
    }
  }

  public async consume(
    key: string,
    limit: number,
    windowSeconds: number
  ): Promise<RateLimitResult> {
    const now = Date.now();
    // Amortized expiry sweep: scanning the whole map on every consume is
    // O(n) per request (125us at 10k keys and growing). Expired entries
    // are harmless between sweeps: the per-key expiry check below treats
    // them as absent, and the size bound evicts oldest-first when full.
    if (now - this.lastSweepAt >= 1000) {
      this.lastSweepAt = now;
      this.evictExpired(now);
    }
    key = hashRateLimitKey(key);
    const entry = this.store.get(key);

    if (!entry || now >= entry.expiresAt) {
      const expiresAt = now + windowSeconds * 1000;
      // Bound the map: key space is attacker-controlled (IP / email / account).
      // Never evict an unexpired counter to make room: eviction resets the
      // victim's quota, so flooding keys would refund an attacker's own
      // degraded-mode budget (D-07). Fail closed for new keys instead.
      if (!entry && this.store.size >= this.maxKeys) {
        return { allowed: false, remaining: 0, resetSeconds: windowSeconds };
      }
      this.store.set(key, { count: 1, expiresAt });
      return {
        allowed: true,
        remaining: limit - 1,
        resetSeconds: windowSeconds
      };
    }

    entry.count += 1;
    const remaining = Math.max(0, limit - entry.count);
    const resetSeconds = Math.ceil((entry.expiresAt - now) / 1000);

    return {
      allowed: entry.count <= limit,
      remaining,
      resetSeconds
    };
  }

  public async refund(key: string): Promise<void> {
    const entry = this.store.get(hashRateLimitKey(key));
    if (entry && Date.now() < entry.expiresAt && entry.count > 0) entry.count -= 1;
  }

  public async peek(
    key: string,
    _limit: number,
    windowSeconds: number
  ): Promise<{ count: number; resetSeconds: number; unavailable?: boolean }> {
    const now = Date.now();
    const entry = this.store.get(hashRateLimitKey(key));
    if (!entry || now >= entry.expiresAt) return { count: 0, resetSeconds: windowSeconds };
    return {
      count: entry.count,
      resetSeconds: Math.max(1, Math.ceil((entry.expiresAt - now) / 1000))
    };
  }

  public clear(): void {
    this.store.clear();
  }

  private evictExpired(now: number): void {
    for (const [key, entry] of this.store) {
      if (now >= entry.expiresAt) this.store.delete(key);
    }
  }
}

/**
 * Degraded-mode limiter: uses Redis while it answers, and falls back to a
 * bounded process-local quota when it does not. The result keeps
 * `unavailable: true` so the middleware can report and alert on degradation.
 */
export class BoundedFallbackRateLimiter implements RateLimiter {
  constructor(
    private readonly primary: RateLimiter,
    private readonly fallback: RateLimiter,
    private readonly fallbackLimitFor: (limit: number) => number = defaultFallbackLimit
  ) {}

  public async consume(
    key: string,
    limit: number,
    windowSeconds: number
  ): Promise<RateLimitResult> {
    const primaryResult = await this.primary.consume(key, limit, windowSeconds);
    if (!primaryResult.unavailable) return primaryResult;

    const fallbackLimit = this.fallbackLimitFor(limit);
    const fallbackResult = await this.fallback.consume(key, fallbackLimit, windowSeconds);
    return {
      ...fallbackResult,
      // Still flagged: monitoring must see that the shared quota was not used.
      unavailable: true
    };
  }

  public async refund(key: string): Promise<void> {
    // Floored at zero in both stores; refunding both is safe because only
    // one of them counted the unit.
    await this.primary.refund?.(key);
    await this.fallback.refund?.(key);
  }

  public async peek(
    key: string,
    limit: number,
    windowSeconds: number
  ): Promise<{ count: number; resetSeconds: number; unavailable?: boolean }> {
    const primary = await this.primary.peek?.(key, limit, windowSeconds);
    if (primary && !primary.unavailable) return primary;
    const fallback = await this.fallback.peek?.(key, this.fallbackLimitFor(limit), windowSeconds);
    return {
      count: fallback?.count ?? 0,
      resetSeconds: fallback?.resetSeconds ?? windowSeconds,
      unavailable: true
    };
  }
}

/**
 * Per-process degraded quota. Deliberately tighter than the Redis quota:
 * with N replicas the worst case is N x this value, so the degraded mode
 * bounds abuse without pretending to be a cluster-wide counter.
 */
export function defaultFallbackLimit(limit: number): number {
  if (!Number.isSafeInteger(limit) || limit < 1) return 1;
  return Math.max(1, Math.ceil(limit / 3));
}

/**
 * - `allow`: general availability policy (Section 12.2 / A-17); a degraded
 *   limiter lets the request through.
 * - `fail-closed`: reject with 503 while the limiter is degraded.
 * - `bounded-fallback`: enforce a tighter process-local quota instead.
 */
export type RateLimitDegradedPolicy = 'allow' | 'fail-closed' | 'bounded-fallback';

export interface RateLimitOptions {
  limiter: RateLimiter;
  limit: number;
  windowSeconds: number;
  keyGenerator: (req: Request) => string;
  /**
   * What to do when the limiter reports `unavailable`. Defaults to `allow`
   * unless `failClosed` is set (kept for existing call sites).
   */
  degradedPolicy?: RateLimitDegradedPolicy | undefined;
  /** @deprecated Prefer `degradedPolicy: 'fail-closed'`. */
  failClosed?: boolean | undefined;
  /** Required by `bounded-fallback`: the process-local limiter to degrade to. */
  fallbackLimiter?: RateLimiter | undefined;
  /** Optional override for the degraded quota (defaults to one third). */
  fallbackLimit?: number | undefined;
}

/**
 * One quota decision under the bounded-fallback policy, for callers that
 * chain several quotas and must roll earlier ones back when a later one
 * rejects (R3-M2) or record failures only (R3-L5). `degraded` says which
 * store counted the unit so refunds/recordings go to the same store.
 */
export interface QuotaDecision {
  result: RateLimitResult;
  degraded: boolean;
  /** Bounded-fallback was requested without a fallback limiter. */
  misconfigured?: boolean;
}

export async function consumeQuota(options: {
  limiter: RateLimiter;
  fallbackLimiter?: RateLimiter | undefined;
  limit: number;
  windowSeconds: number;
  key: string;
  path?: string;
}): Promise<QuotaDecision> {
  const primary = await options.limiter.consume(options.key, options.limit, options.windowSeconds);
  if (!primary.unavailable) return { result: primary, degraded: false };
  if (!options.fallbackLimiter) return { result: primary, degraded: false, misconfigured: true };
  const fallbackLimit = defaultFallbackLimit(options.limit);
  const result = await options.fallbackLimiter.consume(
    options.key,
    fallbackLimit,
    options.windowSeconds
  );
  logger.warn('Rate limit degraded to bounded local fallback', {
    path: options.path,
    backend: 'memory',
    fallbackLimit
  });
  return { result, degraded: true };
}

export async function refundQuota(options: {
  limiter: RateLimiter;
  fallbackLimiter?: RateLimiter | undefined;
  key: string;
  degraded: boolean;
}): Promise<void> {
  const store = options.degraded ? options.fallbackLimiter : options.limiter;
  await store?.refund?.(options.key).catch(() => undefined);
}

/** Current count under bounded-fallback; `limit` is the effective cap. */
export async function peekQuota(options: {
  limiter: RateLimiter;
  fallbackLimiter?: RateLimiter | undefined;
  limit: number;
  windowSeconds: number;
  key: string;
}): Promise<{ count: number; resetSeconds: number; degraded: boolean; limit: number }> {
  const primary = await options.limiter.peek?.(options.key, options.limit, options.windowSeconds);
  if (primary && !primary.unavailable) {
    return {
      count: primary.count,
      resetSeconds: primary.resetSeconds,
      degraded: false,
      limit: options.limit
    };
  }
  if (!options.fallbackLimiter) {
    // No peek capability and no fallback: report the cap as reached so
    // failure-only callers fail closed rather than silently uncapped.
    return {
      count: options.limit,
      resetSeconds: options.windowSeconds,
      degraded: true,
      limit: options.limit
    };
  }
  const fallbackLimit = defaultFallbackLimit(options.limit);
  const fallback = await options.fallbackLimiter.peek?.(
    options.key,
    fallbackLimit,
    options.windowSeconds
  );
  return {
    count: fallback?.count ?? fallbackLimit,
    resetSeconds: fallback?.resetSeconds ?? options.windowSeconds,
    degraded: true,
    limit: fallbackLimit
  };
}

export function createRateLimitMiddleware(options: RateLimitOptions) {
  return async (req: Request, res: Response, next: NextFunction): Promise<void> => {
    try {
      const key = options.keyGenerator(req);
      const policy: RateLimitDegradedPolicy =
        options.degradedPolicy ?? (options.failClosed ? 'fail-closed' : 'allow');
      const primary = await options.limiter.consume(key, options.limit, options.windowSeconds);

      let result = primary;
      let degraded = false;

      if (primary.unavailable) {
        if (policy === 'fail-closed') {
          return next(AppError.serviceUnavailable('Security verification temporarily unavailable'));
        }
        if (policy === 'bounded-fallback') {
          const fallbackLimit = options.fallbackLimit ?? defaultFallbackLimit(options.limit);
          if (!options.fallbackLimiter) {
            // Misconfiguration must not silently disable the control.
            logger.error('Rate limit degraded policy without a fallback limiter', {
              path: req.path
            });
            return next(
              AppError.serviceUnavailable('Security verification temporarily unavailable')
            );
          }
          result = await options.fallbackLimiter.consume(key, fallbackLimit, options.windowSeconds);
          degraded = true;
          // Alertable signal: the shared quota was not enforced for this request.
          logger.warn('Rate limit degraded to bounded local fallback', {
            path: req.path,
            backend: 'memory',
            fallbackLimit
          });
        }
      }

      res.setHeader('RateLimit-Limit', options.limit);
      res.setHeader('RateLimit-Remaining', result.remaining);
      res.setHeader('RateLimit-Reset', result.resetSeconds);
      if (degraded) {
        res.setHeader('RateLimit-Degraded', '1');
      }

      if (!result.allowed) {
        // Never log the raw key: login keys embed the normalized email/IP (V-10).
        // A keyed correlation id still lets one throttled client be followed.
        logger.warn('Rate limit exceeded', {
          path: req.path,
          policy: options.limit,
          backend: degraded ? 'memory-fallback' : 'primary',
          keyCorrelation: correlationId(key),
          limit: options.limit,
          resetSeconds: result.resetSeconds
        });
        return next(AppError.rateLimited(result.resetSeconds));
      }

      return next();
    } catch (err) {
      return next(err);
    }
  };
}
