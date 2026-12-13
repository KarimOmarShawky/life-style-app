/**
 * src/core/pagination/cursor-signing.ts
 *
 * HMAC-signed pagination cursors (audit B-04: cursors were unsigned
 * base64 JSON — own-data only thanks to user_id predicates, but a forged
 * cursor could carry out-of-range values into SQL casts and 500).
 * Format: `v1.<existing-base64-payload>.<base64url HMAC-SHA256, 16 bytes>`.
 * The payload encoding per endpoint is unchanged; signing wraps it.
 * Key is domain-separated from the JWT secret. Unsigned legacy cursors
 * are rejected as invalid — clients restart pagination from page one.
 */

import { createHmac, timingSafeEqual } from 'node:crypto';
import { getEnv } from '../../config/env.js';

function signingKey(): string {
  return `livora-cursor-signing:${getEnv().JWT_ACCESS_SECRET}`;
}

function signature(payload: string): string {
  return createHmac('sha256', signingKey())
    .update(payload, 'utf8')
    .digest()
    .subarray(0, 16)
    .toString('base64url');
}

export function signCursor(payload: string): string {
  return `v1.${payload}.${signature(payload)}`;
}

/** Returns the unsigned payload, or null when missing/forged/malformed. */
export function verifyCursor(raw: string): string | null {
  if (typeof raw !== 'string' || raw.length > 512) return null;
  const parts = raw.split('.');
  if (parts.length !== 3 || parts[0] !== 'v1') return null;
  const payload = parts[1]!;
  const presented = Buffer.from(parts[2]!, 'base64url');
  const expected = Buffer.from(signature(payload), 'base64url');
  if (presented.length !== expected.length || !timingSafeEqual(presented, expected)) {
    return null;
  }
  return payload;
}
