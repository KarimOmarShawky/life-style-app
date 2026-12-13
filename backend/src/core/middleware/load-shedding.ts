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

export function createLoadSheddingMiddleware(
  maxInFlight: number = DEFAULT_MAX_IN_FLIGHT
): RequestHandler & { inFlight: () => number } {
  if (!Number.isInteger(maxInFlight) || maxInFlight < 1) {
    throw new Error('Invalid in-flight concurrency bound');
  }
  let current = 0;

  const middleware = ((req: Request, res: Response, next: NextFunction): void => {
    // Health probes must answer even when saturated; they are how the
    // load balancer learns to stop sending traffic.
    if (req.path.startsWith('/health')) {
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
