/**
 * src/core/middleware/load-shedding.ts
 *
 * Bounded in-flight concurrency (load audit: past the knee the API had no
 * shedding at all — latency exploded by queueing, RSS climbed holding
 * queued work, and clients saw socket errors). Past the cap, excess
 * requests fail fast with 503 + Retry-After so admitted requests keep
 * bounded latency and the load balancer can route elsewhere.
 */

import type { NextFunction, Request, RequestHandler, Response } from 'express';
import { AppError } from '../errors/app-error.js';

export const DEFAULT_MAX_IN_FLIGHT = 256;

/**
 * Exact probe paths exempt from shedding (R3-L3). The old prefix check
 * exempted anything starting with /health (e.g. /healthXYZ), letting
 * unbounded-concurrency traffic bypass the cap. Trailing-slash forms are
 * included because Express non-strict routing serves them from the same
 * health routes; query strings are already excluded from req.path.
 */
const HEALTH_PROBE_PATHS = new Set([
  '/health/live',
  '/health/live/',
  '/health/ready',
  '/health/ready/'
]);

export function createLoadSheddingMiddleware(
  maxInFlight: number = DEFAULT_MAX_IN_FLIGHT
): RequestHandler & { inFlight: () => number } {
  if (!Number.isInteger(maxInFlight) || maxInFlight < 1) {
    throw new Error('Invalid in-flight concurrency bound');
  }
  let current = 0;

  const middleware = ((req: Request, res: Response, next: NextFunction): void => {
    // Health probes must answer even when saturated; they are how the
    // load balancer learns to stop sending traffic. Readiness work itself
    // is coalesced/cached in health.routes, so exempting it is bounded.
    if (HEALTH_PROBE_PATHS.has(req.path)) {
      next();
      return;
    }
    if (current >= maxInFlight) {
      res.setHeader('Retry-After', '1');
      next(AppError.serviceUnavailable('Server is at capacity; please retry shortly'));
      return;
    }
    current += 1;
    let released = false;
    const release = (): void => {
      if (released) return;
      released = true;
      current -= 1;
    };
    res.once('finish', release);
    res.once('close', release);
    next();
  }) as RequestHandler & { inFlight: () => number };

  middleware.inFlight = () => current;
  return middleware;
}

/**
 * Deadline for receiving a complete request body (R3-L3). Shedding runs
 * before the body parser, so a trickling body held its in-flight slot for
 * the full 60s requestTimeout; 256 slow bodies shed the whole API. Bodies
 * are capped at 100KB, so 20s is generous even on a poor mobile link
 * (~40kbps sustained) while cutting slot-holding 3x. Mount immediately
 * before express.json(). On expiry the socket is destroyed, which frees
 * the shedding slot via res close; a well-behaved client retries.
 */
export const BODY_READ_DEADLINE_MS = 20_000;

export function createBodyReadDeadlineMiddleware(
  deadlineMs: number = BODY_READ_DEADLINE_MS
): RequestHandler {
  if (!Number.isInteger(deadlineMs) || deadlineMs < 1) {
    throw new Error('Invalid body read deadline');
  }
  return (req: Request, res: Response, next: NextFunction): void => {
    const contentLength = Number(req.headers['content-length'] ?? 0);
    const hasBody = contentLength > 0 || Boolean(req.headers['transfer-encoding']);
    if (!hasBody || req.readableEnded) {
      next();
      return;
    }
    const timer = setTimeout(() => {
      // Headers may already be sent only if a handler responded without
      // reading the body; then the response lifecycle owns the socket.
      if (!res.headersSent && !res.writableEnded) {
        res.statusCode = 408;
        res.setHeader('Content-Type', 'application/json');
        res.setHeader('Connection', 'close');
        res.end(
          JSON.stringify({
            error: { code: 'REQUEST_TIMEOUT', message: 'Request body received too slowly' }
          }),
          () => req.socket.destroy()
        );
      } else {
        req.socket.destroy();
      }
    }, deadlineMs);
    timer.unref();
    const clear = (): void => clearTimeout(timer);
    req.once('end', clear);
    req.once('close', clear);
    res.once('finish', clear);
    res.once('close', clear);
    next();
  };
}
