/**
 * src/core/time/date-utils.ts
 *
 * Implements Section 7.2: Timezone-aware date calculations and pure date manipulations.
 */

import { instantsForWallClock, resolveTimeZone } from './wall-clock.js';

export function getUserTodayDate(timezone = 'UTC', date: Date = new Date()): string {
  try {
    const formatter = new Intl.DateTimeFormat('en-CA', {
      timeZone: timezone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit'
    });
    return formatter.format(date);
  } catch {
    return date.toISOString().slice(0, 10);
  }
}

export function addDaysToDateString(dateStr: string, days: number): string {
  const parts = dateStr.split('-').map(Number);
  const y = parts[0] ?? 2026;
  const m = parts[1] ?? 1;
  const d = parts[2] ?? 1;
  const dt = new Date(Date.UTC(y, m - 1, d));
  dt.setUTCDate(dt.getUTCDate() + days);
  return dt.toISOString().slice(0, 10);
}

export function compareDateStrings(a: string, b: string): number {
  return a.localeCompare(b);
}

export function getDayBoundsUtc(
  dateStr: string,
  timeZone = 'UTC'
): { startOfDayUtc: Date; endOfDayUtc: Date } {
  // Actual local midnights (audit B-09): the previous noon-offset
  // approximation returned a 24h window shifted by an hour on DST
  // transition days, including/excluding the wrong events.
  const parts = dateStr.split('-').map(Number);
  const year = parts[0] ?? 2026;
  const month = parts[1] ?? 1;
  const day = parts[2] ?? 1;
  const zone = resolveTimeZone(timeZone);
  const startMs = instantsForWallClock(year, month, day, 0, zone)[0]!;
  const nextDay = new Date(Date.UTC(year, month - 1, day + 1));
  const endMs =
    instantsForWallClock(
      nextDay.getUTCFullYear(),
      nextDay.getUTCMonth() + 1,
      nextDay.getUTCDate(),
      0,
      zone
    )[0]! - 1;
  return { startOfDayUtc: new Date(startMs), endOfDayUtc: new Date(endMs) };
}

/**
 * Formats a PostgreSQL DATE value (returned by node-postgres as a local-midnight
 * Date) or a date string as YYYY-MM-DD.
 */
export function formatDateOnly(val: Date | string | null | undefined): string | null {
  if (!val) return null;
  if (val instanceof Date) {
    const y = val.getFullYear();
    const m = String(val.getMonth() + 1).padStart(2, '0');
    const d = String(val.getDate()).padStart(2, '0');
    return `${y}-${m}-${d}`;
  }
  return String(val).slice(0, 10);
}

/**
 * Converts a civil date and local wall-clock time in an IANA timezone into a
 * UTC instant. Used when relative reminders are anchored to a task's local
 * due date/time (specification §9.2 and §14.13).
 *
 * The offset is the one in force at the resulting instant (G2-F1), with the
 * notification policy's rules: a time inside a daylight-saving gap moves
 * forward by the gap, a repeated time resolves to its first occurrence, and an
 * unknown zone is treated as UTC. Malformed input yields an invalid Date, as
 * before.
 */
export function zonedDateTimeToUtc(dateStr: string, timeStr = '00:00', timeZone = 'UTC'): Date {
  const parts = dateStr.split('-').map(Number);
  const clock = timeStr.split(':').map(Number);
  const year = parts[0] ?? 1970;
  const month = parts[1] ?? 1;
  const day = parts[2] ?? 1;
  const hour = clock[0] ?? 0;
  const minute = clock[1] ?? 0;
  const wallClockAsUtc = Date.UTC(year, month - 1, day, hour, minute, 0);
  if (!Number.isFinite(wallClockAsUtc)) return new Date(Number.NaN);
  const zone = resolveTimeZone(timeZone);
  const [first] = instantsForWallClock(year, month, day, hour * 60 + minute, zone);
  return new Date(first ?? wallClockAsUtc);
}
