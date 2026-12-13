import { AppError } from '../errors/app-error.js';
import { verifyCursor, type CursorBinding } from '../pagination/cursor-signing.js';

/** Decode the opaque cursors emitted by created-at ordered list endpoints. */
export function decodeCreatedAtCursor(
  raw: string,
  binding: CursorBinding
): { id: string; createdAt: string } {
  try {
    const payload = verifyCursor(raw, binding);
    if (payload === null) throw new Error();
    if (!/^[A-Za-z0-9+/]+={0,2}$/.test(payload) || payload.length % 4 !== 0) throw new Error();
    const value: unknown = JSON.parse(Buffer.from(payload, 'base64').toString('utf8'));
    if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error();
    const { id, createdAt } = value as Record<string, unknown>;
    if (
      typeof id !== 'string' ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id) ||
      typeof createdAt !== 'string' ||
      !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}(?:\d{3})?Z$/.test(createdAt)
    )
      throw new Error();
    const date = new Date(createdAt);
    if (!Number.isFinite(date.getTime()) || date.toISOString() !== `${createdAt.slice(0, 23)}Z`)
      throw new Error();
    // Keep all six fractional digits for PostgreSQL; JS Date truncates them.
    return { id, createdAt };
  } catch {
    throw AppError.validation([{ field: 'cursor', message: 'Invalid cursor' }]);
  }
}
