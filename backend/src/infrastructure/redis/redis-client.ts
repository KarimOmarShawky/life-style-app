/**
 * src/infrastructure/redis/redis-client.ts
 *
 * Implements Section 4.1, 4.8 & 12: Redis client wrapper.
 * Connects to Redis 7 for rate limiting, OTP storage, and BullMQ queues.
 * Strictly never used for primary business data storage.
 *
 * Two clients, deliberately different failure semantics:
 *  - The shared client serves BullMQ-style blocking work
 *    (`maxRetriesPerRequest: null`, offline queue on). It must never sit
 *    in the request path: a command issued while Redis is hung/refused
 *    queues offline and may not settle until a future reconnect.
 *  - The fail-fast client serves every request-path caller — rate
 *    limiter, OTP store, health probe (audit HIGH-1, R3-H1, R3-L4): a
 *    hung or refused Redis rejects in milliseconds so the caller can
 *    apply its degraded policy (limiter fallback, OTP fail-closed 503,
 *    readiness 503) instead of holding a load-shedding slot until the
 *    60s request timeout. Before this split, a silent Redis stalled
 *    every /api/v1 request forever because the limiter awaited EVAL on
 *    the shared client with no command timeout.
 */

import { Redis, type RedisOptions } from 'ioredis';
import { getEnv } from '../../config/env.js';
import { logger } from '../../core/logger/logger.js';

let redisInstance: Redis | null = null;
let failFastRedisInstance: Redis | null = null;
let otpRedisInstance: Redis | null = null;

/** Fail-fast options for any Redis command issued while serving a request. */
export function rateLimiterRedisOptions(): RedisOptions {
  return {
    // A command that cannot complete almost immediately is abandoned;
    // the caller applies its degraded policy instead of queueing.
    commandTimeout: 250,
    connectTimeout: 1000,
    // While disconnected, reject immediately instead of buffering the
    // command until some future reconnect.
    enableOfflineQueue: false,
    // Do not spend the request's latency budget waiting through retries.
    maxRetriesPerRequest: 1,
    enableReadyCheck: true,
    lazyConnect: false,
    retryStrategy(times) {
      return Math.min(times * 200, 2000);
    }
  };
}

/**
 * Bounded options for password-reset OTP commands (R3-H1).
 * Still strictly bounded (never hangs until the 60s HTTP timeout and keeps the
 * offline queue off), while allowing higher private-network RTT and serverless
 * Redis wake-up latency than the 250ms rate-limiter budget.
 */
export function otpRedisOptions(): RedisOptions {
  return {
    commandTimeout: 3000,
    connectTimeout: 5000,
    enableOfflineQueue: false,
    maxRetriesPerRequest: 1,
    enableReadyCheck: true,
    keepAlive: 30000,
    lazyConnect: true,
    retryStrategy(times) {
      return Math.min(times * 200, 2000);
    }
  };
}

function attachLogging(client: Redis, label: string): void {
  client.on('error', () => {
    logger.warn('Redis connection event error', { client: label });
  });
  client.on('connect', () => {
    logger.info('Connected to Redis server.', { client: label });
  });
}

export function getRedisClient(): Redis {
  if (redisInstance) {
    return redisInstance;
  }

  const env = getEnv();

  redisInstance = new Redis(env.REDIS_URL, {
    // BullMQ blocking commands require unbounded retries per request.
    // Request-path callers must use getFailFastRedisClient() instead.
    maxRetriesPerRequest: null,
    enableReadyCheck: true,
    connectTimeout: 5000,
    lazyConnect: false,
    retryStrategy(times) {
      const delay = Math.min(times * 200, 2000);
      return delay;
    }
  });
  attachLogging(redisInstance, 'shared');

  return redisInstance;
}

/** Dedicated fail-fast client for request-path callers (see header). */
export function getFailFastRedisClient(): Redis {
  if (failFastRedisInstance) {
    return failFastRedisInstance;
  }

  const env = getEnv();
  failFastRedisInstance = new Redis(env.REDIS_URL, rateLimiterRedisOptions());
  attachLogging(failFastRedisInstance, 'fail-fast');

  return failFastRedisInstance;
}

/** Backwards-compatible alias: the limiter was the first fail-fast caller. */
export function getRateLimiterRedisClient(): Redis {
  return getFailFastRedisClient();
}

/** Dedicated bounded client for password-reset OTP operations (see otpRedisOptions). */
export function getOtpRedisClient(): Redis {
  if (otpRedisInstance) {
    return otpRedisInstance;
  }

  const env = getEnv();
  otpRedisInstance = new Redis(env.REDIS_URL, otpRedisOptions());
  attachLogging(otpRedisInstance, 'otp');

  return otpRedisInstance;
}

/**
 * Waits for a Redis client with offline queueing disabled to reach 'ready'
 * within [timeoutMs]. Returns immediately for ready clients and test doubles
 * that do not expose EventEmitter/status semantics.
 */
export async function waitForRedisReady(redis: Redis, timeoutMs: number): Promise<boolean> {
  const status = (redis as { status?: unknown }).status;
  if (typeof status !== 'string' || status === 'ready' || typeof redis.once !== 'function') {
    return true;
  }
  if (status === 'end' || timeoutMs <= 0) {
    return false;
  }
  let timer: NodeJS.Timeout | undefined;
  return new Promise<boolean>((resolve) => {
    const finish = (ready: boolean) => {
      clearTimeout(timer);
      redis.removeListener('ready', onReady);
      redis.removeListener('end', onEnd);
      resolve(ready);
    };
    const onReady = () => finish(true);
    const onEnd = () => finish(false);
    timer = setTimeout(() => finish(false), timeoutMs);
    redis.once('ready', onReady);
    redis.once('end', onEnd);
    if (status === 'wait' && typeof redis.connect === 'function') {
      redis.connect().catch(() => undefined);
    }
    // The client may have transitioned between the status read and subscribing.
    if (redis.status === 'ready') finish(true);
    else if (redis.status === 'end') finish(false);
  });
}

// Concurrent probes share one in-flight ping per client (R3-L4): readiness
// is unauthenticated and exempt from load shedding, so probe traffic must
// not enqueue unbounded pings. The default client is fail-fast, so a ping
// issued while Redis is down rejects immediately instead of sitting in the
// shared client's offline queue growing memory until reconnect.
const inFlightPings = new WeakMap<Redis, Promise<boolean>>();

export function checkRedisHealth(client?: Redis, timeoutMs = 1000): Promise<boolean> {
  const redis = client ?? getFailFastRedisClient();
  const pending = inFlightPings.get(redis);
  if (pending) return pending;
  const probe = probeRedisHealth(redis, timeoutMs).finally(() => {
    if (inFlightPings.get(redis) === probe) inFlightPings.delete(redis);
  });
  inFlightPings.set(redis, probe);
  return probe;
}

async function probeRedisHealth(redis: Redis, timeoutMs: number): Promise<boolean> {
  let timer: NodeJS.Timeout | undefined;
  const deadline = Date.now() + timeoutMs;
  try {
    // Cold start: the fail-fast client has the offline queue off, so a
    // ping issued while it is still connecting rejects instantly even
    // though Redis is up — readiness reported 503 (and cached it) on
    // the first probe after boot. Wait for 'ready' within the same
    // deadline budget instead; a genuinely down Redis still settles
    // false at the deadline, never later.
    if (!(await waitForRedisReady(redis, timeoutMs))) {
      logger.warn('Redis health check probe failed');
      return false;
    }
    const pingPromise = redis.ping();
    // If the deadline wins, a later rejection must not surface as an
    // unhandled rejection.
    pingPromise.catch(() => undefined);
    const timeoutPromise = new Promise<never>((_, reject) => {
      timer = setTimeout(
        () => reject(new Error('Redis ping timeout')),
        Math.max(0, deadline - Date.now())
      );
    });

    const result = await Promise.race([pingPromise, timeoutPromise]);
    return result === 'PONG';
  } catch {
    logger.warn('Redis health check probe failed');
    return false;
  } finally {
    if (timer) clearTimeout(timer);
  }
}

async function quitWithDeadline(redis: Redis): Promise<void> {
  if (redis.status === 'wait' || redis.status === 'end') {
    redis.disconnect();
    return;
  }
  let timer: NodeJS.Timeout | undefined;
  try {
    await Promise.race([
      redis.quit(),
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(new Error('Redis quit timeout')), 2000);
      })
    ]);
  } catch {
    // A hung Redis must not hang shutdown either.
    redis.disconnect();
  } finally {
    if (timer) clearTimeout(timer);
  }
}

export async function closeRedisClient(client?: Redis): Promise<void> {
  if (client) {
    await quitWithDeadline(client);
    if (client === redisInstance) redisInstance = null;
    if (client === failFastRedisInstance) failFastRedisInstance = null;
    if (client === otpRedisInstance) otpRedisInstance = null;
    return;
  }

  const clients = [redisInstance, failFastRedisInstance, otpRedisInstance].filter(
    (candidate): candidate is Redis => candidate !== null
  );
  redisInstance = null;
  failFastRedisInstance = null;
  otpRedisInstance = null;
  if (clients.length === 0) return;

  logger.info('Closing Redis connection...');
  await Promise.all(clients.map((candidate) => quitWithDeadline(candidate)));
  logger.info('Redis connection closed successfully.');
}
