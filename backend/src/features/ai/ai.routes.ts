/**
 * src/features/ai/ai.routes.ts
 *
 * Routes for the server-side AI assistant proxy:
 *   POST /api/v1/ai/chat
 *   POST /api/v1/ai/chat/stream
 *   POST /api/v1/ai/assistant/turn[/stream]
 *
 * Every request is authenticated, then checked against the AI kill switch
 * (disabled AI returns 503 before any quota is consumed). Plain chat then
 * passes the server-side consent + 18+ egress guard (D-05); assistant turns
 * enforce the same gate in the service so denials keep their result shape.
 * Bodies are validated before quota is charged (D-07: invalid bodies must
 * not burn the daily budget), then per-user, per-IP and global daily quotas
 * apply (LLM10 sybil/cost ceilings). Quotas degrade to a bounded
 * process-local limit when Redis is unavailable so the cost control is
 * never silently lost.
 */

import { Router, type Request, type RequestHandler } from 'express';
import { AppError } from '../../core/errors/app-error.js';
import {
  MemoryRateLimiter,
  createRateLimitMiddleware,
  type RateLimiter
} from '../../core/middleware/rate-limiter.js';
import type { AiAssistantService } from './application/ai-assistant.service.js';
import { AiAssistantController } from './ai-assistant.controller.js';
import { aiAssistantTurnSchema } from './ai-assistant.validation.js';
import { AiController } from './ai.controller.js';
import { validateAiChatBody, type AiService } from './ai.service.js';

/** Re-check used by SSE streams: session still live + consent still held. */
export type AiStreamGuard = (req: Request) => Promise<boolean>;

export function createAiRouter(options: {
  service: AiService;
  authenticate: RequestHandler;
  rateLimiter: RateLimiter;
  minuteLimit: number;
  dailyLimit: number;
  /**
   * Server-side consent + 18+ gate for plain-chat egress (D-05). Required:
   * omitting it must be a compile error, not a silent bypass. Assistant
   * turns enforce the same gate in AiAssistantService.
   */
  egressGuard: (userId: string) => Promise<void>;
  /** Session liveness for mid-stream revocation checks (B-13). */
  sessionActive?: (userId: string, sessionId: string) => Promise<boolean>;
  ipMinuteLimit?: number;
  ipDailyLimit?: number;
  globalDailyLimit?: number;
  /** Process-local fallback for the daily quota (bounded-fallback policy). */
  fallbackLimiter?: RateLimiter;
  /** Assistant turns with server-side context (AI-2b); same guard and quotas as /chat. */
  assistant?: AiAssistantService;
}): Router {
  const router = Router();
  const fallbackLimiter = options.fallbackLimiter ?? new MemoryRateLimiter();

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

  const quota = (limit: number, windowSeconds: number, key: (req: Request) => string) =>
    createRateLimitMiddleware({
      limiter: options.rateLimiter,
      limit,
      windowSeconds,
      keyGenerator: key,
      degradedPolicy: 'bounded-fallback',
      fallbackLimiter
    });

  const quotas: RequestHandler[] = [
    quota(options.ipMinuteLimit ?? 60, 60, (req) => `ai-ip-minute:${req.ip || 'unknown'}`),
    quota(options.minuteLimit, 60, (req) => `ai-minute:${req.user?.id || 'anon'}`),
    quota(options.ipDailyLimit ?? 1000, 24 * 60 * 60, (req) => `ai-ip-day:${req.ip || 'unknown'}`),
    quota(options.dailyLimit, 24 * 60 * 60, (req) => `ai-day:${req.user?.id || 'anon'}`),
    // Global daily budget ceiling: the hard stop sybil accounts cannot
    // multiply past (D-07). One shared key for the whole deployment.
    quota(options.globalDailyLimit ?? 20000, 24 * 60 * 60, () => 'ai-global-day')
  ];

  router.use(options.authenticate, aiEnabledGuard);
  router.post('/chat', egressGuard, validateChat, ...quotas, controller.chat);
  router.post('/chat/stream', egressGuard, validateChat, ...quotas, controller.chatStream);
  if (options.assistant) {
    const assistant = new AiAssistantController(options.assistant, streamGuard);
    router.post('/assistant/turn', validateAssistant, ...quotas, assistant.turn);
    router.post('/assistant/turn/stream', validateAssistant, ...quotas, assistant.turnStream);
  }

  return router;
}
