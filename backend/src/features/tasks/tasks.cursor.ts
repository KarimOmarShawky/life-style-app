/**
 * src/features/tasks/tasks.cursor.ts
 *
 * Sort-aware keyset pagination for `GET /tasks` (V-07).
 *
 * The previous cursor always carried `{id, createdAt}` and the list query
 * compared only `id` (for `dueDate`) or `created_at`/`id` (for every other
 * non-default sort), so paging by due date, priority or updated time could
 * repeat or skip tasks. The cursor is now versioned and carries the selected
 * sort field, its direction and the last row's value for that field, and the
 * predicate below matches the ORDER BY exactly, including NULL placement.
 *
 * NULL placement follows PostgreSQL's default for the ORDER BY the repository
 * emits: `ASC` puts NULLs last, `DESC` puts NULLs first. The predicate mirrors
 * that so a page boundary can never be crossed twice or missed.
 *
 * Cursors are opaque to clients but deliberately not secret: they contain only
 * a task id and a sort value the caller already received.
 */

import { AppError } from '../../core/errors/app-error.js';
import { formatDateOnly } from '../../core/time/date-utils.js';
import { signCursor, verifyCursor } from '../../core/pagination/cursor-signing.js';
import { isValidCalendarDate } from '../../core/validation/date-only.js';

export type TaskSortField = 'dueDate' | 'priority' | 'createdAt' | 'updatedAt';
export type SortDirection = 'asc' | 'desc';

export const TASK_SORT_FIELDS: readonly TaskSortField[] = [
  'dueDate',
  'priority',
  'createdAt',
  'updatedAt'
];

export const TASK_CURSOR_VERSION = 2;

/** The sort value of the last row of a page. */
export type CursorSortValue = string | number | null;

export interface TaskCursor {
  /** Cursor format version; v1 cursors are rejected, never guessed. */
  v: number;
  /** The sort field the cursor belongs to. */
  sort: TaskSortField;
  /** The direction the cursor belongs to. */
  order: SortDirection;
  /** The last returned row's value for `sort` (null when that column is NULL). */
  value: CursorSortValue;
  /** The last returned row's id, used as the deterministic tie-breaker. */
  id: string;
}

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function encodeTaskCursor(cursor: TaskCursor, userId: string): string {
  const payload: TaskCursor = {
    v: TASK_CURSOR_VERSION,
    sort: cursor.sort,
    order: cursor.order,
    value: cursor.value,
    id: cursor.id
  };
  return signCursor(Buffer.from(JSON.stringify(payload), 'utf8').toString('base64'), {
    userId,
    endpoint: 'tasks'
  });
}

function invalidCursor(reason: string): AppError {
  return AppError.validation([
    { field: 'cursor', message: `cursor is not valid for this query (${reason})` }
  ]);
}

/**
 * Decodes a cursor and rejects anything that does not describe the requested
 * ordering. A malformed or sort-mismatched cursor is a client error, never a
 * silently ignored predicate: ignoring it would replay the first page forever.
 */
export function decodeTaskCursor(
  raw: string,
  sort: TaskSortField,
  order: SortDirection,
  userId: string
): TaskCursor {
  const payload = verifyCursor(raw, { userId, endpoint: 'tasks' });
  if (payload === null) {
    throw invalidCursor('unsigned or forged cursor');
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(Buffer.from(payload, 'base64').toString('utf8'));
  } catch {
    throw invalidCursor('not a base64 JSON object');
  }
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
    throw invalidCursor('not a JSON object');
  }
  const candidate = parsed as Partial<TaskCursor> & Record<string, unknown>;

  if (candidate.v !== TASK_CURSOR_VERSION) {
    // v1 cursors do not carry the sort value, so continuing from them would
    // silently fall back to the defective ordering.
    throw invalidCursor('unsupported cursor version');
  }
  if (candidate.sort !== sort) {
    throw invalidCursor(`cursor was issued for sort "${String(candidate.sort)}"`);
  }
  if (candidate.order !== order) {
    throw invalidCursor(`cursor was issued for order "${String(candidate.order)}"`);
  }
  if (typeof candidate.id !== 'string' || !UUID_PATTERN.test(candidate.id)) {
    throw invalidCursor('missing task id');
  }

  const value = candidate.value;
  // Validate the sort value's shape/range per sort (audit B-04): a forged
  // priority of 9999999999 or dueDate "not-a-date" previously reached SQL
  // casts and surfaced as a 500.
  const valueIsAcceptable =
    value === null ||
    (sort === 'priority' &&
      typeof value === 'number' &&
      Number.isInteger(value) &&
      value >= 0 &&
      value <= 3) ||
    (sort === 'dueDate' && typeof value === 'string' && isValidCalendarDate(value)) ||
    ((sort === 'createdAt' || sort === 'updatedAt') &&
      typeof value === 'string' &&
      value.length <= 40 &&
      Number.isFinite(Date.parse(value)));
  if (!valueIsAcceptable) {
    throw invalidCursor(`missing ${sort} value`);
  }

  return {
    v: TASK_CURSOR_VERSION,
    sort,
    order,
    value: value as CursorSortValue,
    id: candidate.id
  };
}

/**
 * Builds the sort value a cursor stores for the last row of a page.
 * `row` is a raw database task row.
 */
export function cursorValueFor(
  row: {
    due_date?: unknown;
    priority?: unknown;
    created_at?: unknown;
    updated_at?: unknown;
    /**
     * Raw PostgreSQL text for `created_at`. `timestamptz` columns carry
     * microsecond precision but node-pg returns a JS `Date` at millisecond
     * resolution, so a cursor built from `toISOString()` repeats or skips rows
     * at a page boundary. Carrying the exact database value keeps pagination
     * lossless (AUD-02).
     */
    created_at_text?: unknown;
    /** Raw PostgreSQL text for `updated_at` (same rationale as above). */
    updated_at_text?: unknown;
  },
  sort: TaskSortField
): CursorSortValue {
  const toIso = (value: unknown): string | null => {
    if (value === null || value === undefined) return null;
    if (value instanceof Date) return value.toISOString();
    return String(value);
  };

  // Prefer the raw database text (full precision) over a JS Date round-trip.
  const rawText = (value: unknown): string | null => {
    if (typeof value === 'string' && value.length > 0) return value;
    return null;
  };

  switch (sort) {
    case 'dueDate': {
      const value = row.due_date;
      if (value === null || value === undefined) return null;
      // `due_date` is a date column: keep the calendar day, not a timestamp.
      // Use the local-getter formatter so the day does not shift with the
      // process timezone (AUD-06).
      return formatDateOnly(value as Date | string);
    }
    case 'priority':
      return typeof row.priority === 'number' ? row.priority : Number(row.priority ?? 0);
    case 'updatedAt': {
      const text = rawText(row.updated_at_text);
      if (text !== null) return text;
      return toIso(row.updated_at);
    }
    case 'createdAt':
    default: {
      const text = rawText(row.created_at_text);
      if (text !== null) return text;
      return toIso(row.created_at);
    }
  }
}
