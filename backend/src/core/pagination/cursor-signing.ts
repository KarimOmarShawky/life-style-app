/**
 * src/core/pagination/cursor-signing.ts
 *
 * HMAC-signed pagination cursors (audit B-04), bound to the issuing
 * user and endpoint (audit R3-L1): a cursor minted for one account or
 * list cannot be replayed against another, even though the underlying
 * queries already carry user_id predicates. Format:
 * `v2.<existing-base64-payload>.<base64url HMAC-SHA256, 16 bytes>`.
 * The payload encoding per endpoint is unchanged; signing wraps it.
 *
 * Key derivation is HKDF-SHA256 from the JWT secret with a dedicated
 * salt/info (domain separation), not string concatenation. Rotating
 * JWT_ACCESS_SECRET — or deploying this v2 format over v1 — invalidates
 * outstanding cursors; clients restart pagination from page one, which
 * the mobile client already handles as an invalid-cursor response.
 */

import { createHmac, hkdfSync, timingSafeEqual } from 'node:crypto';
import { getEnv } from '../../config/env.js';

/** Who a cursor was issued to and for which list endpoint. */
export interface CursorBinding {
  userId: string;
  /** Stable endpoint identifier, e.g. 'habits', 'tasks', 'subscriptions'. */
  endpoint: string;
}

/**
 * Generous bound: real payloads are an id plus a sort value (~150 chars
 * signed). 1024 leaves headroom for future sort values while still
 * rejecting abuse-sized input before any decoding work (R3-L1).
 */
export const MAX_CURSOR_LENGTH = 1024;

let cachedKey: { secret: string; key: Buffer } | null = null;

function signingKey(): Buffer {
  const secret = getEnv().JWT_ACCESS_SECRET;
  if (cachedKey?.secret !== secret) {
    cachedKey = {
      secret,
      key: Buffer.from(
        hkdfSync('sha256', secret, 'livora-cursor-signing-v2', 'livora/pagination-cursor-hmac', 32)
      )
    };
  }
  return cachedKey.key;
}

function signature(payload: string, binding: CursorBinding): string {
  return createHmac('sha256', signingKey())
    .update(binding.endpoint, 'utf8')
    .update('\0')
    .update(binding.userId, 'utf8')
    .update('\0')
    .update(payload, 'utf8')
    .digest()
    .subarray(0, 16)
    .toString('base64url');
}

export function signCursor(payload: string, binding: CursorBinding): string {
  return `v2.${payload}.${signature(payload, binding)}`;
}

/**
 * Returns the unsigned payload, or null when missing/forged/malformed
 * or when the cursor was issued for a different user or endpoint.
 */
export function verifyCursor(raw: string, binding: CursorBinding): string | null {
  if (typeof raw !== 'string' || raw.length > MAX_CURSOR_LENGTH) return null;
  const parts = raw.split('.');
  if (parts.length !== 3 || parts[0] !== 'v2') return null;
  const payload = parts[1]!;
  const presented = Buffer.from(parts[2]!, 'base64url');
  const expected = Buffer.from(signature(payload, binding), 'base64url');
  if (presented.length !== expected.length || !timingSafeEqual(presented, expected)) {
    return null;
  }
  return payload;
}
