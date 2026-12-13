/**
 * src/features/analytics/analytics.routes.ts
 *
 * Routes for range-based real analytics:
 *   GET /api/v1/analytics?days=7|30|90|365
 */

import { Router, type RequestHandler } from 'express';
import { type RateLimiter, createRateLimitMiddleware } from '../../core/middleware/rate-limiter.js';
import type { AnalyticsService } from './analytics.service.js';
import { AnalyticsController } from './analytics.controller.js';

export function createAnalyticsRouter(options: {
  service: AnalyticsService;
  authenticate: RequestHandler;
  rateLimiter: RateLimiter;
}): Router {
  const router = Router();
  const controller = new AnalyticsController(options.service);

  // Namespaced key (R3-M4): analytics previously shared the generic
  // `user:<id>` counter capped at 300/min by other routers while capping
  // it at 120/min here, so task traffic could 429 analytics (and vice
  // versa). Analytics keeps its own 120/min budget, like ai-settings and
  // the other namespaced feature limiters.
  const userRateLimiter = createRateLimitMiddleware({
    limiter: options.rateLimiter,
    limit: 120,
    windowSeconds: 60,
    keyGenerator: (req) => `analytics:user:${req.user?.id || 'anon'}`
  });

  router.use(options.authenticate, userRateLimiter);
  router.get('/', controller.getSummary);

  return router;
}
