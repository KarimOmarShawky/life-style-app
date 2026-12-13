/**
 * src/core/middleware/security.ts
 *
 * Implements Section 16.2: HTTP hardening and media-type validation.
 * Configures Helmet headers strictly for a stateless JSON API.
 * Validates Content-Type on mutating requests.
 */

import helmet from 'helmet';
import type { Request, Response, NextFunction } from 'express';
import { AppError } from '../errors/app-error.js';

const isDev = process.env.NODE_ENV === 'development';

export const helmetSecurityMiddleware = helmet({
  contentSecurityPolicy: isDev
    ? false
    : {
        useDefaults: false,
        directives: {
          defaultSrc: ["'none'"],
          frameAncestors: ["'none'"]
        }
      },
  xContentTypeOptions: true,
  referrerPolicy: { policy: 'no-referrer' },
  frameguard: isDev ? false : { action: 'deny' },
  crossOriginResourcePolicy: { policy: isDev ? 'cross-origin' : 'same-site' },
  hidePoweredBy: true,
  hsts:
    process.env.NODE_ENV === 'production' ? { maxAge: 31536000, includeSubDomains: true } : false
});

/**
 * Validates that mutating requests sending a payload declare application/json Content-Type.
 */
export function enforceJsonContentType(req: Request, _res: Response, next: NextFunction): void {
  const method = req.method.toUpperCase();
  if (['POST', 'PUT', 'PATCH'].includes(method)) {
    const contentLength = req.headers['content-length'];
    const transferEncoding = req.headers['transfer-encoding'];
    const hasBody = (contentLength && parseInt(contentLength, 10) > 0) || Boolean(transferEncoding);

    if (hasBody && !req.is('application/json')) {
      return next(AppError.unsupportedMediaType('Content-Type must be application/json'));
    }
    // Parser-differential guard (audit B-11): body-parser happily decodes
    // charset=utf-16, which a proxy/WAF assuming UTF-8 reads differently.
    const contentType = req.headers['content-type'] ?? '';
    const charset = /charset\s*=\s*"?([^";]+)"?/i.exec(contentType)?.[1]?.trim().toLowerCase();
    if (hasBody && charset && charset !== 'utf-8' && charset !== 'utf8') {
      return next(AppError.unsupportedMediaType('Content-Type charset must be utf-8'));
    }
  }
  return next();
}

/**
 * CORS (audit: CORS_ALLOWED_ORIGINS existed in .env.example/docs but no
 * middleware consumed it — dead config that looked like a control).
 * The native mobile client needs no CORS; browser origins are allowed
 * only when explicitly listed in CORS_ALLOWED_ORIGINS. Empty list means
 * no Access-Control-* headers at all, and preflights are not answered
 * with a wildcard. Credentials are never enabled: auth is a Bearer
 * header, not cookies.
 */
export function createCorsMiddleware(allowedOrigins: readonly string[]) {
  const allowed = new Set(allowedOrigins);
  return (req: Request, res: Response, next: NextFunction): void => {
    const origin = req.headers.origin;
    if (origin && allowed.has(origin)) {
      res.setHeader('Access-Control-Allow-Origin', origin);
      res.setHeader('Vary', 'Origin');
      if (req.method === 'OPTIONS' && req.headers['access-control-request-method']) {
        res.setHeader('Access-Control-Allow-Methods', 'GET, POST, PUT, PATCH, DELETE, OPTIONS');
        res.setHeader(
          'Access-Control-Allow-Headers',
          'Authorization, Content-Type, Idempotency-Key, X-Request-Id'
        );
        res.setHeader('Access-Control-Max-Age', '600');
        res.status(204).end();
        return;
      }
    }
    next();
  };
}

/**
 * Authenticated API responses must not be stored by browsers or shared
 * caches (audit B-08: most authed GETs had no Cache-Control and weak
 * ETags). Applied to /api/v1 as a whole; a handler may still set a
 * stricter value, never a weaker one, by overwriting after this runs.
 */
export function noStoreMiddleware(_req: Request, res: Response, next: NextFunction): void {
  res.setHeader('Cache-Control', 'no-store');
  const vary = res.getHeader('Vary');
  res.setHeader('Vary', vary ? `${String(vary)}, Authorization` : 'Authorization');
  next();
}

/**
 * Reject NUL and other C0/C1 control characters (except tab/newline/CR)
 * anywhere in a JSON body. PostgreSQL text rejects NUL with SQLSTATE
 * 22021, which surfaced as a 500 (audit B-06); rejecting at the boundary
 * makes it a uniform 400 and keeps control bytes out of stored titles.
 * Bounded traversal: the 100 KB body cap already limits total work.
 */
const FORBIDDEN_CONTROL = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F]/;

function containsForbiddenControl(value: unknown, depth: number): boolean {
  if (typeof value === 'string') return FORBIDDEN_CONTROL.test(value);
  if (depth > 32 || value === null || typeof value !== 'object') return false;
  if (Array.isArray(value)) return value.some((item) => containsForbiddenControl(item, depth + 1));
  return Object.entries(value as Record<string, unknown>).some(
    ([key, item]) => FORBIDDEN_CONTROL.test(key) || containsForbiddenControl(item, depth + 1)
  );
}

export function rejectControlCharacters(req: Request, _res: Response, next: NextFunction): void {
  if (req.body !== undefined && containsForbiddenControl(req.body, 0)) {
    next(
      AppError.validation([
        { field: 'body', message: 'Request body must not contain control characters' }
      ])
    );
    return;
  }
  next();
}
