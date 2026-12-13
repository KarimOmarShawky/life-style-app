/**
 * src/features/health/health.routes.ts
 *
 * Implements Section 4.8 & 14.18: Health check endpoints.
 * Unversioned, unauthenticated, and excluded from envelope wrapping and rate limiting.
 * Returns raw JSON without leaking hostnames, software versions, or internal error messages.
 */

import { Router, type Request, type Response } from 'express';
import { checkPgHealth } from '../../infrastructure/database/postgres/pool.js';
import { checkRedisHealth } from '../../infrastructure/redis/redis-client.js';

export const healthRouter = Router();

// Liveness flag indicating if process is undergoing graceful shutdown
let isDraining = false;

export function setDrainingStatus(draining: boolean): void {
  isDraining = draining;
}

export function getDrainingStatus(): boolean {
  return isDraining;
}

/**
 * GET /health/live
 * Process liveness probe. Always returns 200 if Node.js event loop is responding.
 */
healthRouter.get('/live', (_req: Request, res: Response) => {
  res.status(200).json({ status: 'ok' });
});

// NOTE: There is intentionally no GET /health/migrate. Schema changes run
// exclusively through `npm run migrate:up` with the dedicated lifestyle_migrator
// role as a separate deployment step (spec §6.12) — never from the API process
// and never with the application's runtime database role. An unauthenticated
// DDL endpoint here was a P0 finding (audit 2026-10) and must not return.

/**
 * GET /health/ready
 * Readiness probe. Checks connectivity to PostgreSQL and Redis with 1s timeout.
 * Returns 200 {"status": "ok"} when healthy.
 * Returns 503 {"status": "degraded"} if any dependency fails or during process drain.
 */
// Readiness is unauthenticated: coalesce concurrent probes and cache the
// verdict briefly so probe traffic cannot amplify into pool/Redis load
// (audit MED-7). 2s staleness is well inside load-balancer probe periods.
const READY_CACHE_MS = 2000;
let readyCache: { healthy: boolean; expiresAt: number } | null = null;
let readyInFlight: Promise<boolean> | null = null;

async function probeReadiness(): Promise<boolean> {
  const [pgHealthy, redisHealthy] = await Promise.all([
    checkPgHealth(1000),
    checkRedisHealth(undefined, 1000)
  ]);
  return pgHealthy && redisHealthy;
}

export async function getReadiness(): Promise<boolean> {
  const now = Date.now();
  if (readyCache && now < readyCache.expiresAt) return readyCache.healthy;
  readyInFlight ??= probeReadiness()
    .then((healthy) => {
      readyCache = { healthy, expiresAt: Date.now() + READY_CACHE_MS };
      return healthy;
    })
    .finally(() => {
      readyInFlight = null;
    });
  return readyInFlight;
}

healthRouter.get('/ready', async (_req: Request, res: Response) => {
  res.setHeader('Cache-Control', 'no-store');
  if (isDraining) {
    res.status(503).json({ status: 'degraded' });
    return;
  }

  if (await getReadiness()) {
    res.status(200).json({ status: 'ok' });
  } else {
    res.status(503).json({ status: 'degraded' });
  }
});
