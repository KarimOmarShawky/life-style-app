/**
 * src/app.ts
 *
 * Implements Section 4.6: Express Application Builder.
 * Assembles middleware in strict sequence:
 * Request ID -> Security Headers -> Body Limit -> Content-Type -> Health / API Routes -> Error Handler.
 */

import express, { type Express, Router } from 'express';
import { getEnv } from './config/env.js';
import { requestIdMiddleware } from './core/middleware/request-id.js';
import {
  helmetSecurityMiddleware,
  enforceJsonContentType,
  createCorsMiddleware,
  noStoreMiddleware,
  rejectControlCharacters
} from './core/middleware/security.js';
import {
  createBodyReadDeadlineMiddleware,
  createLoadSheddingMiddleware
} from './core/middleware/load-shedding.js';
import { createCompressionMiddleware } from './core/middleware/compression.js';
import {
  createIdempotencyMiddleware,
  isIdempotencyApplicable
} from './core/middleware/idempotency.js';
import { globalErrorHandler } from './core/middleware/error-handler.js';
import { createRateLimitMiddleware } from './core/middleware/rate-limiter.js';
import { successEnvelopeMiddleware } from './core/middleware/success-envelope.js';
import { AppError } from './core/errors/app-error.js';
import { LIVE_PREVIEW_HTML } from './demo/live-preview-page.js';
import { healthRouter } from './features/health/health.routes.js';
import { createAuthRouter } from './features/auth/auth.routes.js';
import { createUsersRouter } from './features/users/users.routes.js';
import { createTasksRouter } from './features/tasks/tasks.routes.js';
import { createProjectsRouter } from './features/projects/projects.routes.js';
import { createRecurringTasksRouter } from './features/recurring-tasks/recurring-tasks.routes.js';
import { createTimerSessionsRouter } from './features/timer-sessions/timer-sessions.routes.js';
import { createHabitsRouter } from './features/habits/habits.routes.js';
import { createCalendarRouter } from './features/calendar/calendar.routes.js';
import { createGoalsRouter } from './features/goals/goals.routes.js';
import { createNotesRouter } from './features/notes/notes.routes.js';
import { createSubscriptionRouter } from './features/money/subscription.routes.js';
import { createRetiredIngestRouter } from './features/ingest/retired-ingest.routes.js';
import { retiredIngestGuard, retiredMoneyGuard } from './core/middleware/retired-money-features.js';
import {
  createEntityRemindersRouter,
  createUnifiedRemindersRouter
} from './features/reminders/reminders.routes.js';
import { createDaysRouter } from './features/days/days.routes.js';
import { createDashboardRouter } from './features/dashboard/dashboard.routes.js';
import { createAnalyticsRouter } from './features/analytics/analytics.routes.js';
import { createAiRouter } from './features/ai/ai.routes.js';
import { createAiReportsRouter } from './features/ai-reports/ai-reports.routes.js';
import { createAiSettingsRouter } from './features/ai-settings/ai-settings.routes.js';
import { createAiMemoriesRouter } from './features/ai-memories/ai-memories.routes.js';
import { createSearchRouter } from './features/search/search.routes.js';
import { createProductEventsRouter } from './features/product-events/product-events.routes.js';
import { createNotificationPreferencesRouter } from './features/notifications/notification-preferences.routes.js';
import { createSessionsRouter } from './features/sessions/sessions.routes.js';
import { buildContainer, type ContainerOverrides } from './container.js';

/** Per-IP flood guard; per-account limits are the primary control (CGNAT). */
export const GLOBAL_IP_LIMIT_PER_MINUTE = 6000;
/**
 * Burst/sustained companions to the per-minute guard (audit R3-L6).
 * The fixed 6000/min window alone lets one source fire all 6000 in the
 * first second and sustain 100 req/s forever. The 10s burst cap bounds
 * instantaneous rate; the 10-minute sustained cap bounds the average a
 * single source (or one abusive CGNAT neighbour) can hold, while the
 * per-minute allowance that legitimate CGNAT aggregates need is kept.
 */
export const GLOBAL_IP_BURST_LIMIT_PER_10_SECONDS = 1200;
export const GLOBAL_IP_SUSTAINED_LIMIT_PER_10_MINUTES = 18000;

export function createApp(containerOverrides?: ContainerOverrides): Express {
  const env = getEnv();
  // Ensure container is initialized
  const container = buildContainer(containerOverrides);

  const app: Express = express();

  // Trust proxy hops per Section 16.2
  app.set('trust proxy', env.TRUST_PROXY_HOPS);
  // Authenticated JSON must not carry weak ETags (content-confirmation
  // oracle, audit B-08); responses are no-store below.
  app.set('etag', false);

  // 1. Request ID and AsyncLocalStorage logger context (Section 4.6, 16.5)
  app.use(requestIdMiddleware);

  // 2. HTTP Hardening headers with Helmet (Section 16.2)
  app.use(helmetSecurityMiddleware);

  // 2b. Bounded in-flight concurrency: shed fast with 503 past the cap
  // instead of queueing into collapse (load audit). Health is exempt.
  app.use(createLoadSheddingMiddleware(env.MAX_IN_FLIGHT_REQUESTS));

  // 2c. gzip JSON responses; CORS only for explicitly allowlisted
  // browser origins (empty by default: native client needs none).
  app.use(createCompressionMiddleware());
  app.use(createCorsMiddleware(env.CORS_ALLOWED_ORIGINS));

  // 3. Health check endpoints (Section 4.8) — Unauthenticated, unversioned, excluded from body parser & rate limits
  app.use('/health', healthRouter);

  // 4. Content-Type/charset validation BEFORE the body parser, so a
  // charset=utf-16 body is rejected as 415 instead of being decoded by
  // body-parser under a different interpretation than proxies assume.
  app.use(enforceJsonContentType);

  // 5. Request body limit: 100 KB JSON ceiling (Section 15.4, 16.2).
  // The body-read deadline (R3-L3) bounds how long a trickling body can
  // hold its load-shedding slot, well under the 60s requestTimeout.
  app.use(createBodyReadDeadlineMiddleware());
  app.use(express.json({ limit: '100kb' }));
  app.use(rejectControlCharacters);

  // 6. Root status endpoint
  // 6. Root status endpoint. The interactive demo page lives in
  // demo/live-preview-page.ts and is served only outside production (audit
  // P2-03, 2026-10): it registered throwaway accounts and mixed demo scope
  // into the composition root.
  app.get('/', (req, res) => {
    if (env.NODE_ENV !== 'production' && req.accepts('html') && !req.is('json')) {
      res.setHeader('Content-Type', 'text/html; charset=utf-8');
      return res.status(200).send(LIVE_PREVIEW_HTML);
    }

    res.status(200).json({
      name: 'LifeStyle API',
      version: '1.0.1',
      status: 'healthy'
    });
    return;
  });

  // 7. API v1 Routers
  const v1Router = Router();

  // Global per-IP flood guard. This is NOT the primary abuse control:
  // per-account limits (300/min/user in every feature router) and the
  // strict auth limiters are. The old 120/min/IP rejected 76% of
  // requests for 50 users behind one carrier-grade NAT address (load
  // audit) — mobile users in Egypt are exactly that population. 6000/min
  // (100/s per IP) still bounds a single-source flood while letting
  // ~1000 CGNAT users share an address at peak.
  const globalIpLimiter = createRateLimitMiddleware({
    limiter: container.rateLimiter,
    limit: GLOBAL_IP_LIMIT_PER_MINUTE,
    windowSeconds: 60,
    keyGenerator: (req) => `global:ip:${req.ip || 'unknown'}`
  });
  const globalIpBurstLimiter = createRateLimitMiddleware({
    limiter: container.rateLimiter,
    limit: GLOBAL_IP_BURST_LIMIT_PER_10_SECONDS,
    windowSeconds: 10,
    keyGenerator: (req) => `global:ip:burst:${req.ip || 'unknown'}`
  });
  const globalIpSustainedLimiter = createRateLimitMiddleware({
    limiter: container.rateLimiter,
    limit: GLOBAL_IP_SUSTAINED_LIMIT_PER_10_MINUTES,
    windowSeconds: 600,
    keyGenerator: (req) => `global:ip:sustained:${req.ip || 'unknown'}`
  });
  v1Router.use(noStoreMiddleware);
  v1Router.use(globalIpBurstLimiter);
  v1Router.use(globalIpLimiter);
  v1Router.use(globalIpSustainedLimiter);
  // Opt-in Idempotency-Key replay for POST creates (excludes /auth, /ai).
  // Replay runs AFTER authenticate (R3-M1): keyed by userId, so a revoked
  // credential cannot replay and token rotation cannot duplicate. Only
  // in-scope requests pay the early auth pass; the feature router's own
  // authenticate then no-ops for the already-authenticated request.
  const idempotencyMiddleware = createIdempotencyMiddleware();
  v1Router.use((req, res, next) => {
    if (!isIdempotencyApplicable(req)) {
      next();
      return;
    }
    let forwarded = false;
    const forward = (err?: unknown): void => {
      if (forwarded) return;
      forwarded = true;
      if (err) {
        next(err);
        return;
      }
      idempotencyMiddleware(req, res, next);
    };
    try {
      const pending = container.authenticate(req, res, forward);
      if (pending instanceof Promise) pending.catch(forward);
    } catch (err) {
      forward(err);
    }
  });

  // Mount Auth routes
  v1Router.use(
    '/auth',
    createAuthRouter({
      controller: container.authController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Mount Users routes
  v1Router.use(
    '/users',
    createUsersRouter({
      controller: container.usersController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Mount Tasks routes
  // Mount Unified Reminders routes (Section 14.13, FR-REM-01..06): reminders on
  // tasks, habits, and subscriptions (events keep the calendar routes), plus the
  // unified listing across all parent types.
  v1Router.use(
    '/reminders',
    createUnifiedRemindersRouter({
      service: container.remindersService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );
  v1Router.use(
    '/tasks/:id/reminders',
    createEntityRemindersRouter({
      parentKind: 'task',
      service: container.remindersService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );
  v1Router.use(
    '/habits/:id/reminders',
    createEntityRemindersRouter({
      parentKind: 'habit',
      service: container.remindersService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );
  v1Router.use(
    '/subscriptions/:id/reminders',
    createEntityRemindersRouter({
      parentKind: 'subscription',
      service: container.remindersService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  v1Router.use(
    '/tasks',
    createTasksRouter({
      controller: container.tasksController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Mount Projects routes
  v1Router.use(
    '/projects',
    createProjectsRouter({
      controller: container.projectsController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Mount Recurring Tasks routes
  v1Router.use(
    '/recurring-tasks',
    createRecurringTasksRouter({
      controller: container.recurringTasksController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Mount Timer Sessions routes
  v1Router.use(
    '/timer-sessions',
    createTimerSessionsRouter({
      controller: container.timerSessionsController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Mount Habits routes
  v1Router.use(
    '/habits',
    createHabitsRouter({
      controller: container.habitsController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Mount Calendar Events routes
  v1Router.use(
    '/events',
    createCalendarRouter({
      controller: container.calendarController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Mount Goals routes
  v1Router.use(
    '/goals',
    createGoalsRouter({
      controller: container.goalsController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Mount Notes routes
  v1Router.use(
    '/notes',
    createNotesRouter({
      controller: container.notesController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Retain subscriptions; retire wallet, budgeting and transaction HTTP routes.
  v1Router.use(
    '/money',
    retiredMoneyGuard,
    createSubscriptionRouter({
      controller: container.subscriptionController,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Retain only token revocation for old clients; retire SMS ingestion.
  v1Router.use(
    '/ingest',
    retiredIngestGuard,
    createRetiredIngestRouter({
      pool: container.pgPool,
      authenticate: container.authenticate
    })
  );

  // Query surface (P1-05): Daily Plan, Dashboard overview, Global Search
  const daysRouterOptions = {
    service: container.daysService,
    authenticate: container.authenticate,
    rateLimiter: container.rateLimiter
  };
  // The locked specification uses singular /day paths; clients now target
  // these canonical routes rather than carrying plural aliases.
  v1Router.use('/day', createDaysRouter(daysRouterOptions));
  v1Router.use(
    '/dashboard',
    createDashboardRouter({
      service: container.dashboardService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );
  v1Router.use(
    '/analytics',
    createAnalyticsRouter({
      service: container.analyticsService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );
  // In-app reports of AI output (AI-P, Google Play AI-Generated Content
  // policy): auth + strict Zod + 10 / hour and 30 / day per user. Mounted
  // before the AI router so reporting works while the AI kill switch is off.
  v1Router.use(
    '/ai/reports',
    createAiReportsRouter({
      service: container.aiReportsService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );
  // AI settings and the durable AI consent (Hybrid AI AI-2): auth + strict
  // Zod + 30 / 60 s per user. Mounted before the AI router so the settings
  // work while the AI kill switch is off and never use the chat quotas.
  v1Router.use(
    '/ai/settings',
    createAiSettingsRouter({
      service: container.aiSettingsService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );
  // Explicit AI memory (Hybrid AI AI-3): auth + strict Zod + 30 / 60 s per
  // user. Mounted before the AI router so memories can be reviewed and
  // deleted while the AI kill switch is off; never uses the chat quotas.
  v1Router.use(
    '/ai/memories',
    createAiMemoriesRouter({
      service: container.aiMemoriesService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );
  v1Router.use(
    '/ai',
    createAiRouter({
      service: container.aiService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter,
      minuteLimit: env.AI_USER_MINUTE_LIMIT,
      dailyLimit: env.AI_USER_DAILY_LIMIT,
      ipMinuteLimit: env.AI_IP_MINUTE_LIMIT,
      ipDailyLimit: env.AI_IP_DAILY_LIMIT,
      globalDailyLimit: env.AI_GLOBAL_DAILY_LIMIT,
      untrustedGlobalDailyLimit: env.AI_UNTRUSTED_GLOBAL_DAILY_LIMIT,
      untrustedUserDailyLimit: env.AI_UNTRUSTED_USER_DAILY_LIMIT,
      // Server-side consent + 18+ gate on every AI egress (D-05).
      egressGuard: (userId) => container.aiSettingsService.assertAiEgressAllowed(userId),
      // Mid-stream revocation check (B-13).
      sessionActive: async (userId, sessionId) => {
        const session = await container.sessionValidator.validateSession(sessionId, userId);
        return (
          session !== null &&
          session.revokedAt === null &&
          session.absoluteExpiresAt > new Date() &&
          session.user.status !== 'disabled'
        );
      },
      assistant: container.aiAssistantService
    })
  );
  v1Router.use(
    '/search',
    createSearchRouter({
      service: container.searchService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );
  // Content-free product events (feature guide G5): auth + strict Zod +
  // 60 / 60 s per user; no content, no client timestamps.
  v1Router.use(
    '/product-events',
    createProductEventsRouter({
      service: container.productEventsService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Notification settings for the shared policy (feature guide G2, ADR-046):
  // auth + strict Zod + 30 / 60 s per user.
  v1Router.use(
    '/notification-preferences',
    createNotificationPreferencesRouter({
      service: container.notificationPreferencesService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  // Signed-in devices (feature guide G6, ADR-047): auth + strict Zod +
  // 30 / 60 s per user; revoking also needs the current password.
  v1Router.use(
    '/sessions',
    createSessionsRouter({
      service: container.sessionsService,
      authenticate: container.authenticate,
      rateLimiter: container.rateLimiter
    })
  );

  app.use('/api/v1', successEnvelopeMiddleware, v1Router);

  // 8. Catch-all 404 handler for unknown routes
  app.use((_req, _res, next) => {
    next(AppError.notFound('Endpoint not found'));
  });

  // 9. Centralized global error handler (Section 15.3)
  app.use(globalErrorHandler);

  return app;
}
