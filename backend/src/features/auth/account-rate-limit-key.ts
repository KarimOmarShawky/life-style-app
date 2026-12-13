/**
 * Rate-limit keys for account-keyed auth limiters.
 *
 * The raw email must never become a Redis/memory limiter key: it is PII in
 * the keyspace and, uncapped, a 90 KB key-amplification vector (B-05).
 * Keys are SHA-256 of the normalized email; the input is truncated before
 * hashing so hashing cost is bounded whatever the caller sends. Emails over
 * the 254-char cap are invalid anyway, so sharing a bucket past the
 * truncation point cannot throttle a legitimate account.
 */
import { createHash } from 'node:crypto';

export function accountRateLimitKey(prefix: string, rawEmail: unknown): string {
  const email = typeof rawEmail === 'string' ? rawEmail.trim().toLowerCase().slice(0, 512) : '';
  if (!email) return `${prefix}:unknown`;
  const digest = createHash('sha256').update(email).digest('hex');
  return `${prefix}:${digest}`;
}
