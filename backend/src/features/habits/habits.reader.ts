import { literalContainsPattern } from '../../core/pagination/search-pattern.js';
/**
 * src/features/habits/habits.reader.ts
 *
 * Read-only cross-feature interface for the habits domain (feature-architecture
 * rule 2).
 */

import { type Kysely } from 'kysely';
import type { DatabaseSchema } from '../../infrastructure/database/postgres/kysely.js';
import { computeOccurrences, type RecurrenceRule } from '../recurring-tasks/recurrence-engine.js';
import { formatDateOnly } from '../../core/time/date-utils.js';

export interface HabitReaderItem {
  id: string;
  name: string;
  color: string | null;
  reminderTime: string | null;
  status: string;
  completedOn: boolean;
  dueOn: boolean;
}

export interface HabitRangeItem {
  habitId: string;
  /** Scheduled dates inside the range (bounded by the range length). */
  dueDates: string[];
  /** Dates inside the range with a 'done' checkin. */
  doneDates: string[];
}

export interface HabitReader {
  listForDay(userId: string, date: string, limit?: number): Promise<HabitReaderItem[]>;
  search(userId: string, q: string, limit: number): Promise<HabitReaderItem[]>;
  /**
   * Range variant for analytics consistency: two queries total instead
   * of two per day (load audit: 60 sequential round trips for 30 days).
   * Optional so existing fakes keep working; analytics falls back to
   * per-day calls when absent.
   */
  listForRange?(userId: string, from: string, to: string): Promise<HabitRangeItem[]>;
}

export class PgHabitReader implements HabitReader {
  constructor(private readonly db: Kysely<DatabaseSchema>) {}

  public async listForDay(
    userId: string,
    date: string,
    limit?: number
  ): Promise<HabitReaderItem[]> {
    let habitsQuery = this.db
      .selectFrom('habits')
      .leftJoin('recurrences', 'recurrences.habit_id', 'habits.id')
      .select([
        'habits.id as id',
        'habits.name as name',
        'habits.color as color',
        'habits.reminder_time as reminder_time',
        'habits.status as status',
        'recurrences.freq as freq',
        'recurrences.interval as interval',
        'recurrences.by_weekday as by_weekday',
        'recurrences.by_month_day as by_month_day',
        'recurrences.by_month as by_month',
        'recurrences.start_date as start_date',
        'recurrences.end_date as end_date',
        'recurrences.occurrence_limit as occurrence_limit'
      ])
      .where('habits.user_id', '=', userId)
      .where('habits.status', '=', 'active')
      .where('habits.deleted_at', 'is', null)
      .limit(Math.min(limit ?? 500, 500));
    const habits = await habitsQuery.execute();

    const checkins = await this.db
      .selectFrom('habit_checkins')
      .select(['habit_id'])
      .where('user_id', '=', userId)
      .where('checkin_date', '=', date as never)
      .where('status', '=', 'done')
      .execute();
    const completedIds = new Set(checkins.map((c) => c.habit_id));

    return habits.map((row) => {
      let dueOn = true;
      if (row.freq && row.start_date) {
        const rule: RecurrenceRule = {
          freq: row.freq,
          interval: row.interval ?? 1,
          byWeekday: row.by_weekday,
          byMonthDay: row.by_month_day,
          byMonth: row.by_month,
          startDate: formatDateOnly(row.start_date)!,
          endDate: formatDateOnly(row.end_date),
          occurrenceLimit: row.occurrence_limit
        };
        dueOn = computeOccurrences(rule, date, date).length > 0;
      }
      return {
        id: row.id,
        name: row.name,
        color: row.color,
        reminderTime: row.reminder_time,
        status: row.status,
        completedOn: completedIds.has(row.id),
        dueOn
      };
    });
  }

  public async listForRange(userId: string, from: string, to: string): Promise<HabitRangeItem[]> {
    const habits = await this.db
      .selectFrom('habits')
      .leftJoin('recurrences', 'recurrences.habit_id', 'habits.id')
      .select([
        'habits.id as id',
        'recurrences.freq as freq',
        'recurrences.interval as interval',
        'recurrences.by_weekday as by_weekday',
        'recurrences.by_month_day as by_month_day',
        'recurrences.by_month as by_month',
        'recurrences.start_date as start_date',
        'recurrences.end_date as end_date',
        'recurrences.occurrence_limit as occurrence_limit'
      ])
      .where('habits.user_id', '=', userId)
      .where('habits.status', '=', 'active')
      .where('habits.deleted_at', 'is', null)
      .limit(500)
      .execute();

    const checkins = await this.db
      .selectFrom('habit_checkins')
      .select(['habit_id', 'checkin_date'])
      .where('user_id', '=', userId)
      .where('checkin_date', '>=', from as never)
      .where('checkin_date', '<=', to as never)
      .where('status', '=', 'done')
      .execute();

    const doneByHabit = new Map<string, string[]>();
    for (const checkin of checkins) {
      const date = formatDateOnly(checkin.checkin_date as unknown as Date | string);
      if (!date) continue;
      const list = doneByHabit.get(checkin.habit_id) ?? [];
      list.push(date);
      doneByHabit.set(checkin.habit_id, list);
    }

    return habits.map((row) => {
      let dueDates: string[] = [];
      if (row.freq && row.start_date) {
        dueDates = computeOccurrences(
          {
            freq: row.freq,
            interval: row.interval ?? 1,
            byWeekday: row.by_weekday,
            byMonthDay: row.by_month_day,
            byMonth: row.by_month,
            startDate: formatDateOnly(row.start_date)!,
            endDate: formatDateOnly(row.end_date),
            occurrenceLimit: row.occurrence_limit
          },
          from,
          to
        );
      }
      return { habitId: row.id, dueDates, doneDates: doneByHabit.get(row.id) ?? [] };
    });
  }

  public async search(userId: string, q: string, limit: number): Promise<HabitReaderItem[]> {
    const rows = await this.db
      .selectFrom('habits')
      .select(['id', 'name', 'color', 'reminder_time', 'status'])
      .where('user_id', '=', userId)
      .where('deleted_at', 'is', null)
      .where('name', 'ilike', literalContainsPattern(q))
      .orderBy('updated_at', 'desc')
      .limit(limit)
      .execute();
    return rows.map((row) => ({
      id: row.id,
      name: row.name,
      color: row.color,
      reminderTime: row.reminder_time,
      status: row.status,
      completedOn: false,
      dueOn: true
    }));
  }
}
