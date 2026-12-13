/**
 * src/core/middleware/idempotency.ts
 *
 * Opt-in Idempotency-Key support for POST creates (audit B-03: a client
 * retry after a timeout inserted a duplicate row). When the client sends
 * `Idempotency-Key: <opaque>`, the first response for
 * (credential, method, path, key) is replayed for retries with the same
 * body; the same key with a different body is a 409
 * IDEMPOTENCY_KEY_REUSED; a concurrent duplicate while the first request
 * is still in flight is a 409 so the client retries instead of racing.
 *
 * Scope limits, deliberately:
 *  - Only POST, only when the header is present and well-formed.
 *  - /auth and /ai are excluded (auth has its own replay semantics;
 *    refresh-token replay must revoke, never replay; AI quota handling
 *    is owned by the AI module).
 *  - The store is process-local and bounded (10k entries, 24h TTL):
 *    correct for retries hitting the same replica, best-effort across
 *    replicas. A shared Redis/Postgres store is the scale-out step.
 *  - Only 2xx responses are stored; errors may be retried for real.
 *  - The credential is hashed, never stored.
 */

import { createHash } from 'node:crypto';
import type { NextFunction, Request, RequestHandler, Response } from 'express';
import { AppError } from '../errors/app-error.js';

interface StoredResponse {
  bodyHash: string;
  status: number;
  body: string;
  contentType: string;
  expiresAt: number;
}

const MAX_ENTRIES = 10_000;
const TTL_MS = 24 * 60 * 60 * 1000;
const KEY_PATTERN = /^[A-Za-z0-9._:-]{8,200}$/;

export class IdempotencyStore {
  private readonly entries = new Map<string, StoredResponse>();
  private readonly inFlight = new Set<string>();

  constructor(private readonly now: () => number = Date.now) {}

  public lookup(key: string): StoredResponse | undefined {
    const entry = this.entries.get(key);
    if (!entry) return undefined;
    if (this.now() >= entry.expiresAt) {
      this.entries.delete(key);
      return undefined;
    }
    return entry;
  }

  public begin(key: string): boolean {
    if (this.inFlight.has(key)) return false;
    this.inFlight.add(key);
    return true;
  }

  public finish(key: string, stored?: Omit<StoredResponse, 'expiresAt'>): void {
    this.inFlight.delete(key);
    if (!stored) return;
    if (this.entries.size >= MAX_ENTRIES) {
      const oldest = this.entries.keys().next();
      if (!oldest.done) this.entries.delete(oldest.value);
    }
    this.entries.set(key, { ...stored, expiresAt: this.now() + TTL_MS });
  }

  public get size(): number {
    return this.entries.size;
  }
}

function hash(value: string): string {
  return createHash('sha256').update(value, 'utf8').digest('hex');
}

export function createIdempotencyMiddleware(
  store: IdempotencyStore = new IdempotencyStore()
): RequestHandler {
  return (req: Request, res: Response, next: NextFunction): void => {
    const key = req.headers['idempotency-key'];
    if (
      req.method !== 'POST' ||
      typeof key !== 'string' ||
      !KEY_PATTERN.test(key) ||
      req.path.startsWith('/auth') ||
      req.path.startsWith('/ai')
    ) {
      next();
      return;
    }

    const credential = req.headers.authorization ?? 'anonymous';
    const storeKey = hash(`${credential}\n${req.method}\n${req.path}\n${key}`);
    const bodyHash = hash(JSON.stringify(req.body ?? null));

    const existing = store.lookup(storeKey);
    if (existing) {
      if (existing.bodyHash !== bodyHash) {
        next(
          new AppError({
            httpStatus: 409,
            code: 'IDEMPOTENCY_KEY_REUSED',
            safeMessage: 'Idempotency-Key was already used with a different request body'
          })
        );
        return;
      }
      res.setHeader('Idempotency-Replayed', 'true');
      res.status(existing.status).type(existing.contentType).send(existing.body);
      return;
    }

    if (!store.begin(storeKey)) {
      next(
        new AppError({
          httpStatus: 409,
          code: 'IDEMPOTENCY_KEY_REUSED',
          safeMessage: 'A request with this Idempotency-Key is already in progress'
        })
      );
      return;
    }

    const originalEnd = res.end.bind(res);
    let settled = false;
    const settle = (stored?: Omit<StoredResponse, 'expiresAt'>): void => {
      if (settled) return;
      settled = true;
      store.finish(storeKey, stored);
    };
    res.once('close', () => settle());

    res.end = ((chunk?: unknown, encoding?: unknown, callback?: unknown) => {
      const body =
        chunk === undefined || chunk === null
          ? ''
          : Buffer.isBuffer(chunk)
            ? chunk.toString('utf8')
            : typeof chunk === 'string'
              ? chunk
              : '';
      if (res.statusCode >= 200 && res.statusCode < 300 && body.length > 0) {
        settle({
          bodyHash,
          status: res.statusCode,
          body,
          contentType: String(res.getHeader('Content-Type') ?? 'application/json')
        });
      } else {
        settle();
      }
      return (originalEnd as (...a: unknown[]) => Response)(chunk, encoding, callback);
    }) as typeof res.end;

    next();
  };
}
