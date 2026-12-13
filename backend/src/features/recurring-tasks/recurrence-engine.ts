/**
 * src/features/recurring-tasks/recurrence-engine.ts
 *
 * Implements Section 1.4.5 & 6.4: Recurrence Calculation Engine.
 * Pure deterministic date math for generating schedule instances.
 *
 * Availability bounds (audit B-01): computation jumps arithmetically to
 * the requested window instead of iterating from an ancient startDate,
 * byWeekday duplicates collapse to the 7 distinct weekdays, interval is
 * clamped to the DB range (1..365 — an unclamped monthly/yearly interval
 * could push dates past the JS Date range and loop forever), and a hard
 * iteration cap backstops every frequency.
 */

export interface RecurrenceRule {
  freq: 'daily' | 'weekly' | 'monthly' | 'yearly';
  interval: number;
  byWeekday?: number[] | null | undefined; // 1 (Mon) .. 7 (Sun)
  byMonthDay?: number | null | undefined; // 1 .. 31 or -1
  byMonth?: number | null | undefined; // 1 .. 12
  startDate: string; // YYYY-MM-DD
  endDate?: string | null | undefined; // YYYY-MM-DD
  occurrenceLimit?: number | null | undefined;
}

const DAY_MS = 24 * 60 * 60 * 1000;
const MAX_ITERATIONS = 20000;

function parseDateOnly(dateStr: string): Date {
  // Date.UTC maps years 0-99 to 1900-1999; build explicitly.
  const parts = dateStr.split('-').map(Number);
  const date = new Date(0);
  date.setUTCFullYear(parts[0] ?? 2026, (parts[1] ?? 1) - 1, parts[2] ?? 1);
  date.setUTCHours(0, 0, 0, 0);
  return date;
}

function formatDateOnly(dt: Date): string {
  return dt.toISOString().slice(0, 10);
}

function getIsoWeekday(dt: Date): number {
  const day = dt.getUTCDay();
  return day === 0 ? 7 : day;
}

function getLastDayOfMonth(year: number, month1Based: number): number {
  const date = new Date(0);
  date.setUTCFullYear(year, month1Based, 0);
  date.setUTCHours(0, 0, 0, 0);
  return date.getUTCDate();
}

function utcDate(year: number, month0Based: number, day: number): Date {
  const date = new Date(0);
  date.setUTCFullYear(year, month0Based, day);
  date.setUTCHours(0, 0, 0, 0);
  return date;
}

function clampInterval(interval: number): number {
  if (!Number.isFinite(interval) || interval < 1) return 1;
  return Math.min(365, Math.floor(interval));
}

function normalizeByWeekday(byWeekday: number[] | null | undefined): number[] {
  if (!byWeekday) return [];
  return [...new Set(byWeekday.filter((d) => Number.isInteger(d) && d >= 1 && d <= 7))].sort(
    (a, b) => a - b
  );
}

/**
 * Computes all occurrence dates for a recurrence rule within the given window [windowStart, windowEnd].
 * Both windowStart and windowEnd are YYYY-MM-DD strings.
 */
export function computeOccurrences(
  rule: RecurrenceRule,
  windowStart: string,
  windowEnd: string
): string[] {
  const occurrences: string[] = [];
  const startDt = parseDateOnly(rule.startDate);
  const winStartDt = parseDateOnly(windowStart);
  const winEndDt = parseDateOnly(windowEnd);

  const endDt = rule.endDate ? parseDateOnly(rule.endDate) : null;
  const limit = rule.occurrenceLimit ?? Infinity;
  const interval = clampInterval(rule.interval);

  if (startDt > winEndDt || (endDt && endDt < winStartDt) || limit <= 0) {
    return [];
  }

  let totalOccurrencesCount = 0;
  let iterations = 0;

  switch (rule.freq) {
    case 'daily': {
      // Jump straight to the first occurrence inside the window.
      const daysToWindow = Math.round((winStartDt.getTime() - startDt.getTime()) / DAY_MS);
      const skip = daysToWindow > 0 ? Math.ceil(daysToWindow / interval) : 0;
      totalOccurrencesCount = skip;
      let current = new Date(startDt.getTime() + skip * interval * DAY_MS);
      while (current <= winEndDt && iterations++ < MAX_ITERATIONS) {
        if (endDt && current > endDt) break;
        if (totalOccurrencesCount >= limit) break;
        if (current >= winStartDt) {
          occurrences.push(formatDateOnly(current));
        }
        totalOccurrencesCount++;
        current = new Date(current.getTime() + interval * DAY_MS);
      }
      break;
    }

    case 'weekly': {
      const normalized = normalizeByWeekday(rule.byWeekday);
      const weekdays = normalized.length > 0 ? normalized : [getIsoWeekday(startDt)];

      const startIsoDay = getIsoWeekday(startDt);
      const startWeekMonday = new Date(startDt.getTime() - (startIsoDay - 1) * DAY_MS);
      const winIsoDay = getIsoWeekday(winStartDt);
      const winWeekMonday = new Date(winStartDt.getTime() - (winIsoDay - 1) * DAY_MS);

      // Jump whole interval-weeks to the week containing the window,
      // counting skipped occurrences exactly for occurrenceLimit: the
      // first active week is partial (days before startDate excluded),
      // every later skipped active week contributes all weekdays.
      const weeksToWindow = Math.floor(
        (winWeekMonday.getTime() - startWeekMonday.getTime()) / (7 * DAY_MS)
      );
      const skipActiveWeeks = weeksToWindow > 0 ? Math.floor(weeksToWindow / interval) : 0;
      if (skipActiveWeeks > 0) {
        const firstWeekCount = weekdays.filter((d) => d >= startIsoDay).length;
        totalOccurrencesCount = firstWeekCount + (skipActiveWeeks - 1) * weekdays.length;
      }
      let currentWeekMonday = new Date(
        startWeekMonday.getTime() + skipActiveWeeks * interval * 7 * DAY_MS
      );

      while (currentWeekMonday <= winEndDt && iterations++ < MAX_ITERATIONS) {
        if (endDt && currentWeekMonday > endDt) break;
        if (totalOccurrencesCount >= limit) break;

        for (const targetDay of weekdays) {
          const occDate = new Date(currentWeekMonday.getTime() + (targetDay - 1) * DAY_MS);
          if (occDate < startDt) continue;
          if (endDt && occDate > endDt) break;
          if (totalOccurrencesCount >= limit) break;

          totalOccurrencesCount++;
          if (occDate >= winStartDt && occDate <= winEndDt) {
            occurrences.push(formatDateOnly(occDate));
          }
        }

        currentWeekMonday = new Date(currentWeekMonday.getTime() + interval * 7 * DAY_MS);
      }
      break;
    }

    case 'monthly': {
      const dayFor = (year: number, month0Based: number): number => {
        const lastDay = getLastDayOfMonth(year, month0Based + 1);
        if (rule.byMonthDay === -1) return lastDay;
        if (rule.byMonthDay && rule.byMonthDay > 0) return Math.min(rule.byMonthDay, lastDay);
        return Math.min(startDt.getUTCDate(), lastDay);
      };

      // Jump whole interval-months to the window's month.
      const monthsToWindow =
        (winStartDt.getUTCFullYear() - startDt.getUTCFullYear()) * 12 +
        (winStartDt.getUTCMonth() - startDt.getUTCMonth());
      const skipSteps = monthsToWindow > 0 ? Math.floor(monthsToWindow / interval) : 0;
      let year = startDt.getUTCFullYear();
      let month = startDt.getUTCMonth() + skipSteps * interval;
      year += Math.floor(month / 12);
      month %= 12;
      if (skipSteps > 0) {
        // Every skipped step is one occurrence, except a first step that
        // lands before startDate (byMonthDay earlier than the start day).
        const firstOcc = utcDate(
          startDt.getUTCFullYear(),
          startDt.getUTCMonth(),
          dayFor(startDt.getUTCFullYear(), startDt.getUTCMonth())
        );
        totalOccurrencesCount = skipSteps - (firstOcc < startDt ? 1 : 0);
      }

      while (iterations++ < MAX_ITERATIONS) {
        if (totalOccurrencesCount >= limit) break;
        const occDate = utcDate(year, month, dayFor(year, month));
        if (occDate > winEndDt) break;
        if (endDt && occDate > endDt) break;

        if (occDate >= startDt) {
          totalOccurrencesCount++;
          if (occDate >= winStartDt && occDate <= winEndDt) {
            occurrences.push(formatDateOnly(occDate));
          }
        }

        month += interval;
        year += Math.floor(month / 12);
        month %= 12;
      }
      break;
    }

    case 'yearly': {
      const month = rule.byMonth
        ? Math.min(12, Math.max(1, rule.byMonth)) - 1
        : startDt.getUTCMonth();
      const dayFor = (year: number): number => {
        const lastDay = getLastDayOfMonth(year, month + 1);
        if (rule.byMonthDay === -1) return lastDay;
        if (rule.byMonthDay && rule.byMonthDay > 0) return Math.min(rule.byMonthDay, lastDay);
        return Math.min(startDt.getUTCDate(), lastDay);
      };

      const yearsToWindow = winStartDt.getUTCFullYear() - startDt.getUTCFullYear();
      const skipSteps = yearsToWindow > 0 ? Math.floor(yearsToWindow / interval) : 0;
      let year = startDt.getUTCFullYear() + skipSteps * interval;
      if (skipSteps > 0) {
        const firstOcc = utcDate(startDt.getUTCFullYear(), month, dayFor(startDt.getUTCFullYear()));
        totalOccurrencesCount = skipSteps - (firstOcc < startDt ? 1 : 0);
      }

      while (iterations++ < MAX_ITERATIONS) {
        if (totalOccurrencesCount >= limit) break;
        const occDate = utcDate(year, month, dayFor(year));
        if (occDate > winEndDt) break;
        if (endDt && occDate > endDt) break;

        if (occDate >= startDt) {
          totalOccurrencesCount++;
          if (occDate >= winStartDt && occDate <= winEndDt) {
            occurrences.push(formatDateOnly(occDate));
          }
        }

        year += interval;
      }
      break;
    }
  }

  return [...new Set(occurrences)].sort();
}
