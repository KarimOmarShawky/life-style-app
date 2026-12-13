/**
 * src/features/auth/auth.routes.ts
 *
 * Implements Section 14.2 & Section 8.3: Auth Routes with Route-Specific Rate Limiters.
 */

import { Router, type NextFunction, type RequestHandler } from 'express';
import type { AuthController } from './auth.controller.js';
import {
  type RateLimiter,
  MemoryRateLimiter,
  createRateLimitMiddleware
} from '../../core/middleware/rate-limiter.js';
import { createReauthenticationLimiter } from '../../core/middleware/reauthentication.js';
import { changePasswordSchema } from './auth.validation.js';
import { accountRateLimitKey } from './account-rate-limit-key.js';

export interface AuthRouterOptions {
  controller: AuthController;
  authenticate: RequestHandler;
  rateLimiter: RateLimiter;
  /**
   * Process-local limiter used when the shared Redis limiter is unavailable.
   * Authentication must keep a brute-force bound in that state instead of
   * failing open (F-03).
   */
  degradedRateLimiter?: RateLimiter;
}

export function createAuthRouter(options: {
  controller: AuthController;
  authenticate: RequestHandler;
  rateLimiter: RateLimiter;
  degradedRateLimiter?: RateLimiter;
}): Router {
  const router = Router();
  const { controller, authenticate, rateLimiter } = options;
  // One shared fallback instance: every auth limiter degrades into the same
  // per-process quota for the same key namespace.
  const degradedRateLimiter = options.degradedRateLimiter ?? new MemoryRateLimiter();
  // Authentication routes never fail open on a Redis outage.
  const degraded = {
    degradedPolicy: 'bounded-fallback' as const,
    fallbackLimiter: degradedRateLimiter
  };

  // Rate Limiting per Section 8.3:
  // Register: 5 requests / 60 min by IP
  const registerLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 5,
    windowSeconds: 3600,
    keyGenerator: (req) => `register:ip:${req.ip || 'unknown'}`,
    ...degraded
  });

  // Login: 60 requests / 15 min by IP. Deliberately loose: carrier-grade NAT
  // puts many legitimate users behind one address, and the account-keyed
  // caps below are the brute-force bound (OWASP Authentication Cheat Sheet:
  // throttle by account, not only by IP).
  const loginIpLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 60,
    windowSeconds: 900,
    keyGenerator: (req) => `login:ip:${req.ip || 'unknown'}`,
    ...degraded
  });

  // Login: 5 requests / 15 min by Email + IP
  const loginAccountLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 5,
    windowSeconds: 900,
    keyGenerator: (req) =>
      `${accountRateLimitKey('login:account', req.body?.email)}:${req.ip || 'unknown'}`,
    ...degraded
  });

  // Login: 20 requests / 60 min by account alone (MED-1). The account+IP cap
  // above is bypassed by rotating IPs (audit PoC: 40 IPs, 40/40 allowed), so
  // the account itself needs a ceiling. 20/hour bounds targeted guessing to
  // ~480/day while staying far above legitimate retry behaviour, and the
  // fixed window always expires: this is a throttle, not a lockout, so an
  // attacker cannot permanently lock the victim out (the classic account-
  // lockout DoS). Exceeding it logs a warn with a keyed correlation id via
  // the rate-limit middleware, which is the alerting signal.
  const loginAccountOnlyLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 20,
    windowSeconds: 3600,
    keyGenerator: (req) => accountRateLimitKey('login:account-only', req.body?.email),
    ...degraded
  });

  // Logout: 30 requests / 60s by IP (was: global limit only). Logout revokes
  // sessions, so it must not be an unthrottled session-killing oracle for
  // anyone holding a leaked token fragment.
  const logoutLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 30,
    windowSeconds: 60,
    keyGenerator: (req) => `logout:ip:${req.ip || 'unknown'}`,
    ...degraded
  });

  // Logout-all (authenticated): 10 requests / 60s by user.
  const logoutAllLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 10,
    windowSeconds: 60,
    keyGenerator: (req) => `logout-all:user:${req.user?.id || 'anon'}`,
    ...degraded
  });

  // Email verification: requesting a mail is an email-sending flow, so cap it
  // per user and per IP; confirming is a token guess, cap it per IP.
  const emailVerificationRequestLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 5,
    windowSeconds: 3600,
    keyGenerator: (req) => `email-verify-request:user:${req.user?.id || 'anon'}`,
    ...degraded
  });
  const emailVerificationConfirmLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 20,
    windowSeconds: 3600,
    keyGenerator: (req) => `email-verify-confirm:ip:${req.ip || 'unknown'}`,
    ...degraded
  });

  // Refresh: 60 requests / 60s by IP
  const refreshLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 60,
    windowSeconds: 60,
    keyGenerator: (req) => `refresh:ip:${req.ip || 'unknown'}`,
    ...degraded
  });

  // Forgot password: 5 requests / 60 min by IP
  const forgotPasswordLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 5,
    windowSeconds: 3600,
    keyGenerator: (req) => `pwforgot:ip:${req.ip || 'unknown'}`,
    ...degraded
  });

  // Forgot password: per-account issuance cap (AUD-03). The per-code OTP
  // counter is reset whenever a new code is issued, so without this an attacker
  // burning reset codes from rotating IPs could guess indefinitely for one
  // account. This bounds how many codes an account can have issued per hour.
  // The key is the email string the caller supplied (not whether the account
  // exists), so unknown and existing emails are treated alike and the cap does
  // not enable account enumeration.
  const forgotPasswordAccountLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 10,
    windowSeconds: 3600,
    keyGenerator: (req) => accountRateLimitKey('pwforgot:account', req.body?.email),
    ...degraded
  });

  // Reset password: 10 requests / 60 min by IP
  const resetPasswordLimiter = createRateLimitMiddleware({
    limiter: rateLimiter,
    limit: 10,
    windowSeconds: 3600,
    keyGenerator: (req) => `pwreset:ip:${req.ip || 'unknown'}`,
    ...degraded
  });

  // Change password: shares the authenticated re-authentication budget with
  // delete-account re-authentication (same factory, key namespace
  // `reauth:user:<id>`, and fail-closed policy, AUD-04). Validation runs BEFORE
  // the rate-limit window so a malformed body never consumes the authenticated
  // user's budget, while well-formed attempts still share the per-account limit.
  const changePasswordLimiter = createReauthenticationLimiter({
    limiter: rateLimiter
  });

  const changePasswordHandler: RequestHandler = (req, res, next) => {
    try {
      changePasswordSchema.parse(req.body);
    } catch (err) {
      next(err);
      return;
    }
    const limiterCallback: NextFunction = (err) => {
      if (err) {
        next(err);
        return;
      }
      controller.changePassword(req, res, next);
    };
    changePasswordLimiter(req, res, limiterCallback);
  };

  // Route declarations
  router.post('/register', registerLimiter, controller.register);
  router.post(
    '/login',
    loginIpLimiter,
    loginAccountLimiter,
    loginAccountOnlyLimiter,
    controller.login
  );
  router.post('/refresh', refreshLimiter, controller.refresh);
  router.post('/logout', logoutLimiter, controller.logout);
  router.post('/logout-all', authenticate, logoutAllLimiter, controller.logoutAll);
  router.post(
    '/forgot-password',
    forgotPasswordLimiter,
    forgotPasswordAccountLimiter,
    controller.forgotPassword
  );
  router.post('/reset-password', resetPasswordLimiter, controller.resetPassword);
  router.post('/change-password', authenticate, changePasswordHandler);
  router.post(
    '/email-verification/request',
    authenticate,
    emailVerificationRequestLimiter,
    controller.requestEmailVerification
  );
  router.post(
    '/email-verification/confirm',
    emailVerificationConfirmLimiter,
    controller.confirmEmailVerification
  );

  return router;
}
