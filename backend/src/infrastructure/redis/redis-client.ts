/**
 * src/infrastructure/redis/redis-client.ts
 *
 * Implements Section 4.1, 4.8 & 12: Redis client wrapper.
 * Connects to Redis 7 for rate limiting, OTP storage, and BullMQ queues.
 * Strictly never used for primary business data storage.
 *
 * Two clients, deliberately different failure semantics:
 *  - The shared client serves BullMQ (blocking commands require
 *    `maxRetriesPerRequest: null`) and OTP storage. It must never sit in
 *    the request path of ordinary API routes.
 *  - The rate-limiter client is fail-fast: a hung or refused Redis must
 *    reject in milliseconds so the limiter's degraded policy (fail-open
 *    for general routes, bounded local fallback for auth) actually runs.
 *    Before this split, a silent Redis stalled every /api/v1 request
 *    forever because the limiter awaited EVAL on the shared client with
 *    no command timeout and the offline queue enabled (audit HIGH-1).
 */

import { Redis, type RedisOptions } from 'ioredis';
import { getEnv } from '../../config/env.js';
import { logger } from '../../core/logger/logger.js';

let redisInstance: Redis | null = null;
let rateLimiterRedisInstance: Redis | null = null;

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
    // Request-path callers must use getRateLimiterRedisClient() instead.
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

/** Dedicated fail-fast client for the rate limiter (see header). */
export function getRateLimiterRedisClient(): Redis {
  if (rateLimiterRedisInstance) {
    return rateLimiterRedisInstance;
  }

  const env = getEnv();
  rateLimiterRedisInstance = new Redis(env.REDIS_URL, rateLimiterRedisOptions());
  attachLogging(rateLimiterRedisInstance, 'rate-limiter');

  return rateLimiterRedisInstance;
}

export async function checkRedisHealth(client?: Redis, timeoutMs = 1000): Promise<boolean> {
  const redis = client ?? getRedisClient();
  let timer: NodeJS.Timeout | undefined;
  try {
    const pingPromise = redis.ping();
    // If the deadline wins, a later ping rejection must not surface as an
    // unhandled rejection.
    pingPromise.catch(() => undefined);
    const timeoutPromise = new Promise<never>((_, reject) => {
      timer = setTimeout(() => reject(new Error('Redis ping timeout')), timeoutMs);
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
    if (client === rateLimiterRedisInstance) rateLimiterRedisInstance = null;
    return;
  }

  const clients = [redisInstance, rateLimiterRedisInstance].filter(
    (candidate): candidate is Redis => candidate !== null
  );
  redisInstance = null;
  rateLimiterRedisInstance = null;
  if (clients.length === 0) return;

  logger.info('Closing Redis connection...');
  await Promise.all(clients.map((candidate) => quitWithDeadline(candidate)));
  logger.info('Redis connection closed successfully.');
}
