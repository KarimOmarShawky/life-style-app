/**
 * src/core/middleware/compression.ts
 *
 * gzip for JSON responses (load audit: no compression meant ~45 TB/mo
 * egress at 1M DAU vs ~7 TB gzipped, plus slower mobile responses).
 * Implemented on node:zlib instead of adding a dependency.
 *
 * Safety rules:
 *  - Only single-chunk responses are compressed. Anything that streams
 *    via res.write (SSE, NDJSON export) passes through untouched.
 *  - Only JSON/text content types, only above a size threshold, only
 *    when the client advertised gzip, never with `no-transform`.
 *  - Content-Length and ETag are dropped (they describe the identity
 *    encoding), Vary: Accept-Encoding is set for caches.
 *  - Auth responses are never compressed (audit R3-L2): they carry
 *    bearer/refresh tokens and one-time-code outcomes, the one place a
 *    BREACH-style length oracle could pair a secret with reflected
 *    input. They are also small, so the egress cost is negligible.
 *    Ordinary authenticated list/detail JSON stays compressed — it
 *    contains no secret material and responses are no-store.
 */

import { gzip } from 'node:zlib';
import type { NextFunction, Request, RequestHandler, Response } from 'express';

const MIN_COMPRESS_BYTES = 1024;

/** Paths whose responses carry credentials/secrets: never gzip (R3-L2). */
const NEVER_COMPRESS = /^\/api\/v1\/auth(?:\/|$)/;
const COMPRESSIBLE = /^(application\/json|text\/plain|application\/problem\+json)\b/i;

function acceptsGzip(req: Request): boolean {
  const header = req.headers['accept-encoding'];
  if (!header) return false;
  return header.split(',').some((part) => {
    const [encoding, ...params] = part.trim().split(';');
    if (encoding !== 'gzip' && encoding !== '*') return false;
    return !params.some((param) => /q\s*=\s*0(\.0+)?$/.test(param.trim()));
  });
}

export function createCompressionMiddleware(): RequestHandler {
  return (req: Request, res: Response, next: NextFunction): void => {
    if (req.method === 'HEAD' || !acceptsGzip(req) || NEVER_COMPRESS.test(req.path)) {
      next();
      return;
    }

    const originalWrite = res.write.bind(res);
    const originalEnd = res.end.bind(res);
    let streamed = false;

    res.write = ((...args: unknown[]) => {
      streamed = true;
      return (originalWrite as (...a: unknown[]) => boolean)(...args);
    }) as typeof res.write;

    res.end = ((chunk?: unknown, encoding?: unknown, callback?: unknown) => {
      const done = typeof encoding === 'function' ? encoding : callback;
      const finish = (): void => {
        if (typeof done === 'function') (done as () => void)();
      };

      const body: Buffer | null =
        chunk === undefined || chunk === null
          ? null
          : Buffer.isBuffer(chunk)
            ? chunk
            : typeof chunk === 'string'
              ? Buffer.from(
                  chunk,
                  typeof encoding === 'string' ? (encoding as BufferEncoding) : 'utf8'
                )
              : null;

      const contentType = String(res.getHeader('Content-Type') ?? '');
      const cacheControl = String(res.getHeader('Cache-Control') ?? '');
      const eligible =
        !streamed &&
        !res.headersSent &&
        body !== null &&
        body.length >= MIN_COMPRESS_BYTES &&
        COMPRESSIBLE.test(contentType) &&
        !res.getHeader('Content-Encoding') &&
        !cacheControl.includes('no-transform') &&
        res.statusCode !== 204 &&
        res.statusCode !== 304;

      if (!eligible || body === null) {
        return (originalEnd as (...a: unknown[]) => Response)(chunk, encoding, callback);
      }

      gzip(body, (err, compressed) => {
        if (err || compressed.length >= body.length) {
          (originalEnd as (...a: unknown[]) => Response)(body, finish);
          return;
        }
        res.setHeader('Content-Encoding', 'gzip');
        res.setHeader('Content-Length', compressed.length);
        res.removeHeader('ETag');
        const vary = res.getHeader('Vary');
        res.setHeader('Vary', vary ? `${String(vary)}, Accept-Encoding` : 'Accept-Encoding');
        (originalEnd as (...a: unknown[]) => Response)(compressed, finish);
      });
      return res;
    }) as typeof res.end;

    next();
  };
}
