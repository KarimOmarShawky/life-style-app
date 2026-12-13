/**
 * src/core/middleware/idempotency.ts
 *
 * Opt-in Idempotency-Key support for POST creates (audit B-03: a client
 * retry after a timeout inserted a duplicate row). When the client sends
 * `Idempotency-Key: <opaque>`, the first response for
 * (userId, method, full path+query, key) is replayed for retries with the
 * same body; the same key with a different body is a 409
 * IDEMPOTENCY_KEY_REUSED; a concurrent duplicate while the first request
 * is still in flight is a 409 so the client retries instead of racing.
 *
 * Scope limits, deliberately:
 *  - Only POST, only when the header is present and well-formed.
 *  - /auth and /ai are excluded (auth has its own replay semantics;
 *    refresh-token replay must revoke, never replay; AI quota handling
 *    is owned by the AI module).
 *  - MUST run after authenticate (audit R3-M1): replay is keyed by the
 *    authenticated userId, never by the credential, so an expired or
 *    revoked token cannot replay a stored response, token rotation does
 *    not lose the entry (no duplicate create), and one account can never
 *    replay another's. A request that reaches this middleware without an
 *    authenticated user fails closed with 401 instead of replaying.
 *  - The store is process-local and byte-bounded (see caps below, 24h
 *    TTL): correct for retries hitting the same replica, best-effort
 *    across replicas. A shared Redis/Postgres store is the scale-out
 *    step. Responses larger than the per-entry cap are not stored; a
 *    retry of one re-executes (same best-effort contract as eviction).
 *  - Only 2xx responses are stored; errors may be retried for real.
 */

import { createHash } from 'node:crypto';
import type { NextFunction, Request, RequestHandler, Response } from 'express';
import { AppError } from '../errors/app-error.js';

interface StoredResponse {
  userId: string;
  bodyHash: string;
  status: number;
  body: string;
  contentType: string;
  bytes: number;
  expiresAt: number;
}

/** Hard bounds on retained replay state (R3-M1: count-only was ~1GB). */
export const IDEMPOTENCY_MAX_ENTRIES = 10_000;
export const IDEMPOTENCY_MAX_TOTAL_BYTES = 16 * 1024 * 1024;
export const IDEMPOTENCY_MAX_ENTRY_BYTES = 512 * 1024;
/** One account cannot flush everyone else's entries to force duplicates. */
export const IDEMPOTENCY_MAX_ENTRIES_PER_USER = 200;
export const IDEMPOTENCY_MAX_BYTES_PER_USER = 2 * 1024 * 1024;

const TTL_MS = 24 * 60 * 60 * 1000;
const KEY_PATTERN = /^[A-Za-z0-9._:-]{8,200}$/;
/** Fixed per-entry overhead estimate (key digest, hashes, headers, object). */
const ENTRY_OVERHEAD_BYTES = 256;

export interface IdempotencyStoreOptions {
  now?: () => number;
  maxEntries?: number;
  maxTotalBytes?: number;
  maxEntryBytes?: number;
  maxEntriesPerUser?: number;
  maxBytesPerUser?: number;
}

export class IdempotencyStore {
  private readonly entries = new Map<string, StoredResponse>();
  private readonly inFlight = new Set<string>();
  private totalBytes = 0;
  private readonly now: () => number;
  private readonly maxEntries: number;
  private readonly maxTotalBytes: number;
  private readonly maxEntryBytes: number;
  private readonly maxEntriesPerUser: number;
  private readonly maxBytesPerUser: number;

  constructor(options: IdempotencyStoreOptions = {}) {
    this.now = options.now ?? Date.now;
    this.maxEntries = options.maxEntries ?? IDEMPOTENCY_MAX_ENTRIES;
    this.maxTotalBytes = options.maxTotalBytes ?? IDEMPOTENCY_MAX_TOTAL_BYTES;
    this.maxEntryBytes = options.maxEntryBytes ?? IDEMPOTENCY_MAX_ENTRY_BYTES;
    this.maxEntriesPerUser = options.maxEntriesPerUser ?? IDEMPOTENCY_MAX_ENTRIES_PER_USER;
    this.maxBytesPerUser = options.maxBytesPerUser ?? IDEMPOTENCY_MAX_BYTES_PER_USER;
  }

  public lookup(key: string): StoredResponse | undefined {
    const entry = this.entries.get(key);
    if (!entry) return undefined;
    if (this.now() >= entry.expiresAt) {
      this.delete(key);
      return undefined;
    }
    // LRU: a replayed entry is demonstrably still needed; refreshing its
    // recency keeps a flood of new keys from evicting it first.
    this.entries.delete(key);
    this.entries.set(key, entry);
    return entry;
  }

  public begin(key: string): boolean {
    if (this.inFlight.has(key) || this.inFlight.size >= this.maxEntries) return false;
    this.inFlight.add(key);
    return true;
  }

  public finish(key: string, stored?: Omit<StoredResponse, 'expiresAt' | 'bytes'>): void {
    this.inFlight.delete(key);
    if (!stored) return;
    const bytes = Buffer.byteLength(stored.body, 'utf8') + ENTRY_OVERHEAD_BYTES;
    if (bytes > this.maxEntryBytes || bytes > this.maxTotalBytes || bytes > this.maxBytesPerUser) {
      return;
    }

    // Replacing an existing key (expired-then-recreated races) must not
    // double-count bytes.
    this.delete(key);
    this.pruneExpired();
    this.evictForUser(stored.userId, bytes);
    while (this.entries.size >= this.maxEntries || this.totalBytes + bytes > this.maxTotalBytes) {
      const oldest = this.entries.keys().next();
      if (oldest.done) break;
      this.delete(oldest.value);
    }
    this.entries.set(key, { ...stored, bytes, expiresAt: this.now() + TTL_MS });
    this.totalBytes += bytes;
  }

  public get size(): number {
    return this.entries.size;
  }

  /** Retained bytes, for tests/monitoring of the memory bound. */
  public get retainedBytes(): number {
    return this.totalBytes;
  }

  private delete(key: string): void {
    const entry = this.entries.get(key);
    if (!entry) return;
    this.entries.delete(key);
    this.totalBytes -= entry.bytes;
  }

  private pruneExpired(): void {
    const now = this.now();
    for (const [key, entry] of this.entries) {
      if (now >= entry.expiresAt) this.delete(key);
    }
  }

  /** Evict this user's oldest entries until the new one fits their quota. */
  private evictForUser(userId: string, incomingBytes: number): void {
    let userEntries = 0;
    let userBytes = 0;
    for (const entry of this.entries.values()) {
      if (entry.userId !== userId) continue;
      userEntries += 1;
      userBytes += entry.bytes;
    }
    for (const [key, entry] of this.entries) {
      if (
        userEntries < this.maxEntriesPerUser &&
        userBytes + incomingBytes <= this.maxBytesPerUser
      ) {
        break;
      }
      if (entry.userId !== userId) continue;
      this.delete(key);
      userEntries -= 1;
      userBytes -= entry.bytes;
    }
  }
}

function hash(value: string): string {
  return createHash('sha256').update(value, 'utf8').digest('hex');
}

/**
 * Whether this request is in idempotency scope. app.ts uses this to run
 * authenticate before the middleware only for in-scope requests, so public
 * routes and ordinary traffic pay no extra auth pass.
 */
export function isIdempotencyApplicable(req: Request): boolean {
  const key = req.headers['idempotency-key'];
  if (req.method !== 'POST' || typeof key !== 'string' || !KEY_PATTERN.test(key)) {
    return false;
  }
  // Segment-exact exclusion: /auth and /ai subtrees only, not /authors
  // etc. Case-insensitive because Express routing is: /AUTH/login is the
  // public login route and must neither pre-authenticate nor replay.
  const segments = req.path.split('/').filter(Boolean);
  const first = segments[0]?.toLowerCase();
  return first !== 'auth' && first !== 'ai';
}

export function createIdempotencyMiddleware(
  store: IdempotencyStore = new IdempotencyStore()
): RequestHandler {
  return (req: Request, res: Response, next: NextFunction): void => {
    if (!isIdempotencyApplicable(req)) {
      next();
      return;
    }
    const userId = req.user?.id;
    if (!userId) {
      // Fail closed: without an authenticated identity there is nothing
      // safe to key a replay on (R3-M1). Correct wiring authenticates
      // first, so this only fires on misconfiguration.
      next(AppError.unauthenticated('Authentication required', 'UNAUTHENTICATED'));
      return;
    }
    const key = req.headers['idempotency-key'] as string;
    // Full path + query (originalUrl): the same key under a different
    // ?projectId= is a different operation and must not replay (R3-M1).
    const storeKey = hash(JSON.stringify([userId, req.method, req.originalUrl, key]));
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
    const originalWrite = res.write.bind(res);
    let settled = false;
    let wroteChunk = false;
    const settle = (stored?: Omit<StoredResponse, 'expiresAt' | 'bytes'>): void => {
      if (settled) return;
      settled = true;
      store.finish(storeKey, stored);
    };
    res.once('close', () => settle());

    // A multi-chunk (streamed) response cannot be reconstructed from the
    // final chunk alone; replaying a truncated body would be worse than
    // re-executing, so such responses are not stored.
    res.write = ((...args: unknown[]) => {
      wroteChunk = true;
      return (originalWrite as (...a: unknown[]) => boolean)(...args);
    }) as typeof res.write;

    res.end = ((chunk?: unknown, encoding?: unknown, callback?: unknown) => {
      const body =
        chunk === undefined || chunk === null
          ? ''
          : Buffer.isBuffer(chunk)
            ? chunk.toString('utf8')
            : typeof chunk === 'string'
              ? chunk
              : '';
      if (!wroteChunk && res.statusCode >= 200 && res.statusCode < 300 && body.length > 0) {
        settle({
          userId,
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
