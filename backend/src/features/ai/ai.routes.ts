/**
 * src/features/ai/ai.routes.ts
 *
 * Routes for the server-side AI assistant proxy:
 *   POST /api/v1/ai/chat
 *   POST /api/v1/ai/chat/stream
 *   POST /api/v1/ai/assistant/turn[/stream]
 *
 * Every request is authenticated, then checked against the AI kill switch
 * (disabled AI returns 503 before any quota is consumed). The consent +
 * 18+ egress gate (D-05) runs before quota on every route (R3-M2):
 * plain chat throws the guard's 403, assistant turns record the denial
 * and skip quota so the controller can still answer with its normal
 * `unsupported_or_denied` result shape. Bodies are validated before quota
 * is charged (D-07).
 *
 * Quotas (LLM10 sybil/cost ceilings + R3-M2 fair share):
 *  - per-IP and per-user minute caps (anti-abuse; never refunded),
 *  - per-IP and per-user daily caps,
 *  - a global daily budget. Accounts that are neither email-verified nor
 *    at least 7 days old are "untrusted": they get a tighter per-account
 *    daily cap and share a sub-budget of at most a quarter of the global
 *    ceiling, so ~100 fresh sybil accounts cannot exhaust AI for
 *    established users for a day.
 * Daily units are refunded when a later quota in the chain rejects the
 * request and when the provider call fails before producing output, so
 * neither consent denials nor provider outages burn the daily budget.
 * Quotas degrade to a bounded process-local limit when Redis is
 * unavailable so the cost control is never silently lost.
 */

import { Router, type Request, type RequestHandler } from 'express';
import { AppError } from '../../core/errors/app-error.js';
import {
  MemoryRateLimiter,
  consumeQuota,
  refundQuota,
  type RateLimiter
} from '../../core/middleware/rate-limiter.js';
import { logger } from '../../core/logger/logger.js';
import { correlationId } from '../../core/logger/log-minimization.js';
import type { AiAssistantService } from './application/ai-assistant.service.js';
import { AiAssistantController } from './ai-assistant.controller.js';
import { aiAssistantTurnSchema } from './ai-assistant.validation.js';
import { AiController } from './ai.controller.js';
import { validateAiChatBody, type AiService } from './ai.service.js';

/** Re-check used by SSE streams: session still live + consent still held. */
export type AiStreamGuard = (req: Request) => Promise<boolean>;

/** Account age at which an unverified account joins the trusted tier. */
export const AI_TRUSTED_ACCOUNT_AGE_MS = 7 * 24 * 60 * 60 * 1000;

/**
 * Trusted = email-verified or established (R3-M2). Missing signals (older
 * session fakes) mean untrusted, never trusted.
 */
export function isTrustedAiAccount(
  user: { emailVerified?: boolean | undefined; accountCreatedAt?: Date | undefined } | undefined,
  now: Date = new Date()
): boolean {
  if (!user) return false;
  if (user.emailVerified === true) return true;
  return (
    user.accountCreatedAt !== undefined &&
    now.getTime() - user.accountCreatedAt.getTime() >= AI_TRUSTED_ACCOUNT_AGE_MS
  );
}

const DAY_SECONDS = 24 * 60 * 60;

export function createAiRouter(options: {
  service: AiService;
  authenticate: RequestHandler;
  rateLimiter: RateLimiter;
  minuteLimit: number;
  dailyLimit: number;
  /**
   * Server-side consent + 18+ gate for plain-chat egress (D-05). Required:
   * omitting it must be a compile error, not a silent bypass. Assistant
   * turns run the equivalent service gate before quota (R3-M2).
   */
  egressGuard: (userId: string) => Promise<void>;
  /** Session liveness for mid-stream revocation checks (B-13). */
  sessionActive?: (userId: string, sessionId: string) => Promise<boolean>;
  ipMinuteLimit?: number;
  ipDailyLimit?: number;
  globalDailyLimit?: number;
  /** Daily sub-budget shared by untrusted accounts (capped at global/4). */
  untrustedGlobalDailyLimit?: number;
  /** Per-account daily cap for untrusted accounts. */
  untrustedUserDailyLimit?: number;
  /** Process-local fallback for the daily quota (bounded-fallback policy). */
  fallbackLimiter?: RateLimiter;
  /** Assistant turns with server-side context (AI-2b); same guard and quotas as /chat. */
  assistant?: AiAssistantService;
}): Router {
  const router = Router();
  const fallbackLimiter = options.fallbackLimiter ?? new MemoryRateLimiter();
  const globalDailyLimit = options.globalDailyLimit ?? 20000;
  const untrustedGlobalDailyLimit = Math.min(
    options.untrustedGlobalDailyLimit ?? 5000,
    Math.max(1, Math.ceil(globalDailyLimit / 4))
  );
  const untrustedUserDailyLimit = options.untrustedUserDailyLimit ?? 50;

  const streamGuard: AiStreamGuard = async (req) => {
    const userId = req.user?.id;
    if (!userId) return false;
    try {
      if (options.sessionActive) {
        if (!req.sessionId) return false;
        if (!(await options.sessionActive(userId, req.sessionId))) return false;
      }
      await options.egressGuard(userId);
      return true;
    } catch {
      return false;
    }
  };
  const controller = new AiController(options.service, streamGuard);

  const aiEnabledGuard: RequestHandler = (_req, _res, next) => {
    if (!options.service.isEnabled()) {
      return next(
        new AppError({
          httpStatus: 503,
          code: 'AI_DISABLED',
          safeMessage: 'The AI assistant is not available right now.'
        })
      );
    }
    return next();
  };

  const egressGuard: RequestHandler = async (req, _res, next) => {
    try {
      if (!req.user) {
        return next(AppError.unauthenticated('Authentication required', 'UNAUTHENTICATED'));
      }
      await options.egressGuard(req.user.id);
      return next();
    } catch (err) {
      return next(err);
    }
  };

  // Validate before charging quota (D-07). Controllers re-validate; the
  // cost is trivial next to a provider call.
  const validateChat: RequestHandler = (req, _res, next) => {
    try {
      validateAiChatBody(req.body);
      return next();
    } catch (err) {
      return next(err);
    }
  };
  const validateAssistant: RequestHandler = (req, _res, next) => {
    try {
      aiAssistantTurnSchema.parse(req.body);
      return next();
    } catch (err) {
      return next(err);
    }
  };

  interface ChargedQuota {
    key: string;
    degraded: boolean;
    daily: boolean;
  }

  /**
   * The quota chain as one handler so daily units can be rolled back
   * when a later quota rejects, and refunded after the response when the
   * provider failed before producing output (controllers set
   * `res.locals.aiProviderFailed`; a bare 502/503 also counts).
   */
  const quotas: RequestHandler = async (req, res, next) => {
    // Consent-denied assistant turn: no quota, controller answers with
    // the denial result shape (R3-M2).
    if (res.locals.aiAssistantDenied === true) return next();
    const trusted = isTrustedAiAccount(req.user);
    const userId = req.user?.id || 'anon';
    const ip = req.ip || 'unknown';
    const specs: Array<{ key: string; limit: number; windowSeconds: number; daily: boolean }> = [
      {
        key: `ai-ip-minute:${ip}`,
        limit: options.ipMinuteLimit ?? 60,
        windowSeconds: 60,
        daily: false
      },
      { key: `ai-minute:${userId}`, limit: options.minuteLimit, windowSeconds: 60, daily: false },
      {
        key: `ai-ip-day:${ip}`,
        limit: options.ipDailyLimit ?? 1000,
        windowSeconds: DAY_SECONDS,
        daily: true
      },
      {
        key: `ai-day:${userId}`,
        limit: trusted ? options.dailyLimit : Math.min(options.dailyLimit, untrustedUserDailyLimit),
        windowSeconds: DAY_SECONDS,
        daily: true
      },
      ...(trusted
        ? []
        : [
            {
              key: 'ai-global-day:untrusted',
              limit: untrustedGlobalDailyLimit,
              windowSeconds: DAY_SECONDS,
              daily: true
            }
          ]),
      // Global daily budget ceiling: the hard stop sybil accounts cannot
      // multiply past (D-07). One shared key for the whole deployment.
      { key: 'ai-global-day', limit: globalDailyLimit, windowSeconds: DAY_SECONDS, daily: true }
    ];

    const charged: ChargedQuota[] = [];
    const refundDaily = async (): Promise<void> => {
      await Promise.all(
        charged
          .filter((entry) => entry.daily)
          .map((entry) =>
            refundQuota({
              limiter: options.rateLimiter,
              fallbackLimiter,
              key: entry.key,
              degraded: entry.degraded
            })
          )
      );
    };

    try {
      for (const spec of specs) {
        const decision = await consumeQuota({
          limiter: options.rateLimiter,
          fallbackLimiter,
          limit: spec.limit,
          windowSeconds: spec.windowSeconds,
          key: spec.key,
          path: req.path
        });
        if (decision.misconfigured) {
          await refundDaily();
          return next(AppError.serviceUnavailable('Security verification temporarily unavailable'));
        }
        if (!decision.result.allowed) {
          // The rejecting unit itself was counted by the store; refund it
          // too so repeated probes do not inflate the counter past the cap
          // (daily only — minute caps stay charged as anti-abuse).
          if (spec.daily) {
            charged.push({ key: spec.key, degraded: decision.degraded, daily: true });
          }
          await refundDaily();
          res.setHeader('RateLimit-Limit', spec.limit);
          res.setHeader('RateLimit-Remaining', decision.result.remaining);
          res.setHeader('RateLimit-Reset', decision.result.resetSeconds);
          if (decision.degraded) res.setHeader('RateLimit-Degraded', '1');
          logger.warn('Rate limit exceeded', {
            path: req.path,
            policy: spec.limit,
            backend: decision.degraded ? 'memory-fallback' : 'primary',
            keyCorrelation: correlationId(spec.key),
            limit: spec.limit,
            resetSeconds: decision.result.resetSeconds
          });
          return next(AppError.rateLimited(decision.result.resetSeconds));
        }
        charged.push({ key: spec.key, degraded: decision.degraded, daily: spec.daily });
        if (spec.key.startsWith('ai-day:')) {
          res.setHeader('RateLimit-Limit', spec.limit);
          res.setHeader('RateLimit-Remaining', decision.result.remaining);
          res.setHeader('RateLimit-Reset', decision.result.resetSeconds);
          if (decision.degraded) res.setHeader('RateLimit-Degraded', '1');
        }
      }
    } catch (err) {
      await refundDaily();
      return next(err);
    }

    // Controllers await this on provider failure so the refund lands
    // before the client can retry; the finish hook is the fallback for
    // failures that bypass the controllers (bare 502/503).
    let refunded = false;
    res.locals.aiRefundDaily = async (): Promise<void> => {
      if (refunded) return;
      refunded = true;
      await refundDaily();
    };
    res.once('finish', () => {
      if (res.locals.aiProviderFailed === true || res.statusCode >= 502) {
        void (res.locals.aiRefundDaily as () => Promise<void>)();
      }
    });
    return next();
  };

  router.use(options.authenticate, aiEnabledGuard);
  router.post('/chat', egressGuard, validateChat, quotas, controller.chat);
  router.post('/chat/stream', egressGuard, validateChat, quotas, controller.chatStream);
  if (options.assistant) {
    const assistantService = options.assistant;
    const assistant = new AiAssistantController(assistantService, streamGuard);
    // Gate before quota (R3-M2), preserving the denial result shape:
    // record the denial, skip quota, let the controller re-derive and
    // return it. prepare() still re-checks before dispatch (TOCTOU).
    const assistantGate: RequestHandler = async (req, res, next) => {
      try {
        if (!req.user) {
          return next(AppError.unauthenticated('Authentication required', 'UNAUTHENTICATED'));
        }
        const scopes = (req.body as { contextScopes?: unknown[] } | undefined)?.contextScopes;
        const denial = await assistantService.checkEgress(
          req.user.id,
          Array.isArray(scopes) && scopes.length > 0
        );
        if (denial) res.locals.aiAssistantDenied = true;
        return next();
      } catch (err) {
        return next(err);
      }
    };
    router.post('/assistant/turn', validateAssistant, assistantGate, quotas, assistant.turn);
    router.post(
      '/assistant/turn/stream',
      validateAssistant,
      assistantGate,
      quotas,
      assistant.turnStream
    );
  }

  return router;
}
