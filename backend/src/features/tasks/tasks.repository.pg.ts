/**
 * src/features/tasks/tasks.repository.pg.ts
 *
 * Implements Section 4.3 & 6.4: PostgreSQL Tasks Repository with Kysely.
 */

import { sql, type Kysely } from 'kysely';
import type { DatabaseSchema } from '../../infrastructure/database/postgres/kysely.js';
import type { TasksRepository, CreateTaskDbInput, UpdateTaskDbInput } from './tasks.repository.js';
import type { TaskRow, ListTasksFilter } from './tasks.types.js';
import {
  cursorValueFor,
  decodeTaskCursor,
  encodeTaskCursor,
  type SortDirection,
  type TaskSortField
} from './tasks.cursor.js';

/**
 * Column backing each supported sort. The cursor predicate and the ORDER BY
 * must always agree on this mapping (V-07).
 */
const SORT_COLUMNS: Record<TaskSortField, 'due_date' | 'priority' | 'created_at' | 'updated_at'> = {
  dueDate: 'due_date',
  priority: 'priority',
  createdAt: 'created_at',
  updatedAt: 'updated_at'
};

/**
 * Lexicographic keyset predicate for the selected sort column plus `id`.
 *
 * NULL placement mirrors PostgreSQL's ORDER BY default, which is exactly what
 * the repository emits: `ASC` puts NULLs last, `DESC` puts NULLs first. The
 * predicate therefore depends on the direction *and* on whether the cursor row
 * itself had a value (V-07):
 *
 *  - `ASC`, cursor on a non-NULL row: the remaining rows are every NULL row
 *    (they sort last) plus larger values.
 *  - `ASC`, cursor on a NULL row: only the rest of the NULL block remains.
 *  - `DESC`, cursor on a non-NULL row: the NULL block already came back first,
 *    so only smaller values remain — re-selecting NULLs here would repeat rows.
 *  - `DESC`, cursor on a NULL row: the rest of the NULL block plus every
 *    non-NULL row.
 */
export function keysetPredicate(
  sort: TaskSortField,
  order: SortDirection,
  value: string | number | null,
  id: string
) {
  const column = sql.ref(`tasks.${SORT_COLUMNS[sort]}`);
  const idRef = sql.ref('tasks.id');
  const idOperator = order === 'asc' ? '>' : '<';
  const valueOperator = order === 'asc' ? '>' : '<';

  if (value === null) {
    if (order === 'asc') {
      // NULLs sort last: only the remainder of the NULL block follows.
      return sql<boolean>`(${column} IS NULL AND ${idRef} ${sql.raw(idOperator)} ${id}::uuid)`;
    }
    // NULLs sort first: the rest of the NULL block, then every non-NULL row.
    return sql<boolean>`(
      (${column} IS NULL AND ${idRef} ${sql.raw(idOperator)} ${id}::uuid)
      OR ${column} IS NOT NULL
    )`;
  }

  const bound =
    sort === 'priority'
      ? sql`${value}::int`
      : sort === 'dueDate'
        ? sql`${value}::date`
        : sql`${value}::timestamptz`;

  if (order === 'asc') {
    return sql<boolean>`(
      ${column} IS NULL
      OR ${column} ${sql.raw(valueOperator)} ${bound}
      OR ((${column} = ${bound}) AND ${idRef} ${sql.raw(idOperator)} ${id}::uuid)
    )`;
  }

  return sql<boolean>`(
    (${column} ${sql.raw(valueOperator)} ${bound})
    OR ((${column} = ${bound}) AND ${idRef} ${sql.raw(idOperator)} ${id}::uuid)
  )`;
}

export class PgTasksRepository implements TasksRepository {
  constructor(private readonly db: Kysely<DatabaseSchema>) {}

  async create(input: CreateTaskDbInput): Promise<TaskRow> {
    const result = await this.db
      .insertInto('tasks')
      .values({
        user_id: input.userId,
        title: input.title,
        description: input.description ?? null,
        status: input.status ?? 'todo',
        priority: input.priority ?? 0,
        due_date: input.dueDate ?? null,
        due_time: input.dueTime ?? null,
        planned_date: input.plannedDate ?? null,
        is_focus: input.isFocus ?? false,
        estimate_minutes: input.estimateMinutes ?? null,
        project_id: input.projectId ?? null,
        recurring_task_id: input.recurringTaskId ?? null,
        occurrence_date: input.occurrenceDate ?? null,
        is_customized: input.isCustomized ?? false,
        completed_at: input.completedAt ?? null
      })
      .returningAll()
      .executeTakeFirstOrThrow();

    return result as unknown as TaskRow;
  }

  async findById(userId: string, id: string): Promise<TaskRow | null> {
    const result = await this.db
      .selectFrom('tasks')
      .selectAll()
      .where('id', '=', id)
      .where('user_id', '=', userId)
      .executeTakeFirst();

    return (result as unknown as TaskRow) ?? null;
  }

  async findActiveById(userId: string, id: string): Promise<TaskRow | null> {
    const result = await this.db
      .selectFrom('tasks')
      .selectAll()
      .where('id', '=', id)
      .where('user_id', '=', userId)
      .where('deleted_at', 'is', null)
      .executeTakeFirst();

    return (result as unknown as TaskRow) ?? null;
  }

  async update(
    userId: string,
    id: string,
    input: UpdateTaskDbInput,
    expectedVersion?: number
  ): Promise<TaskRow | null> {
    let query = this.db
      .updateTable('tasks')
      .set({
        ...(input.title !== undefined ? { title: input.title } : {}),
        ...(input.description !== undefined ? { description: input.description } : {}),
        ...(input.status !== undefined ? { status: input.status } : {}),
        ...(input.priority !== undefined ? { priority: input.priority } : {}),
        ...(input.dueDate !== undefined ? { due_date: input.dueDate } : {}),
        ...(input.dueTime !== undefined ? { due_time: input.dueTime } : {}),
        ...(input.plannedDate !== undefined ? { planned_date: input.plannedDate } : {}),
        ...(input.isFocus !== undefined ? { is_focus: input.isFocus } : {}),
        ...(input.estimateMinutes !== undefined ? { estimate_minutes: input.estimateMinutes } : {}),
        ...(input.projectId !== undefined ? { project_id: input.projectId } : {}),
        ...(input.isCustomized !== undefined ? { is_customized: input.isCustomized } : {}),
        ...(input.completedAt !== undefined ? { completed_at: input.completedAt } : {}),
        updated_at: new Date(),
        version: sql<number>`version + 1`
      })
      .where('id', '=', id)
      .where('user_id', '=', userId)
      .where('deleted_at', 'is', null);

    if (expectedVersion !== undefined) {
      query = query.where('version', '=', expectedVersion);
    }

    const result = await query.returningAll().executeTakeFirst();
    return (result as unknown as TaskRow) ?? null;
  }

  async softDelete(userId: string, id: string): Promise<boolean> {
    const result = await this.db
      .updateTable('tasks')
      .set({
        deleted_at: new Date(),
        updated_at: new Date()
      })
      .where('id', '=', id)
      .where('user_id', '=', userId)
      .where('deleted_at', 'is', null)
      .executeTakeFirst();

    if (Number(result.numUpdatedRows ?? 0) > 0) {
      await this.cancelRemindersForTask(userId, id);
      return true;
    }
    return false;
  }

  async restore(userId: string, id: string, maxAgeDays = 30): Promise<TaskRow | null> {
    const cutoff = new Date(Date.now() - maxAgeDays * 24 * 60 * 60 * 1000);

    const result = await this.db
      .updateTable('tasks')
      .set({
        deleted_at: null,
        updated_at: new Date(),
        version: sql<number>`version + 1`
      })
      .where('id', '=', id)
      .where('user_id', '=', userId)
      .where('deleted_at', 'is not', null)
      .where('deleted_at', '>=', cutoff)
      .returningAll()
      .executeTakeFirst();

    return (result as unknown as TaskRow) ?? null;
  }

  async list(
    userId: string,
    filter: ListTasksFilter,
    userToday: string,
    userTimezone = 'UTC'
  ): Promise<{ tasks: TaskRow[]; nextCursor: string | null }> {
    const limit = filter.limit ?? 25;
    let query = this.db
      .selectFrom('tasks')
      .selectAll()
      // Raw text of the cursor columns preserves microsecond precision that the
      // Date round-trip drops (AUD-02); used only to build the next cursor.
      .select(sql`tasks.created_at::text`.as('created_at_text'))
      .select(sql`tasks.updated_at::text`.as('updated_at_text'))
      .where('user_id', '=', userId)
      .where('deleted_at', 'is', null);

    if (filter.status && filter.status.length > 0) {
      query = query.where('status', 'in', filter.status);
    }

    if (filter.priority && filter.priority.length > 0) {
      query = query.where('priority', 'in', filter.priority);
    }

    if (filter.projectId !== undefined) {
      if (filter.projectId === 'none') {
        query = query.where('project_id', 'is', null);
      } else {
        query = query.where('project_id', '=', filter.projectId);
      }
    }

    if (filter.dueFrom) {
      query = query.where('due_date', '>=', filter.dueFrom);
    }
    if (filter.dueTo) {
      query = query.where('due_date', '<=', filter.dueTo);
    }

    if (filter.plannedDate) {
      query = query.where('planned_date', '=', filter.plannedDate);
    }

    if (filter.isFocus !== undefined) {
      query = query.where('is_focus', '=', filter.isFocus);
    }

    if (filter.overdue) {
      // AC-TASK-03: due_date < user_today AND status NOT IN ('done', 'cancelled')
      query = query
        .where('due_date', '<', userToday)
        .where('status', 'not in', ['done', 'cancelled']);
    }

    if (filter.completedFrom || filter.completedTo) {
      // Fail closed on invalid legacy zones. Normalize numeric ISO offsets so
      // PostgreSQL treats their sign as an interval, not a POSIX zone name.
      const timezone = new Intl.DateTimeFormat('en', { timeZone: userTimezone }).resolvedOptions()
        .timeZone;
      const localCompletedAt = /^[+-]/.test(timezone)
        ? sql`timezone(${timezone}::interval, tasks.completed_at)`
        : sql`timezone(${timezone}::text, tasks.completed_at)`;

      // Conservative UTC bounds preserve index use; the civil-date predicate
      // is exact, including repeated or skipped local midnights. A single
      // local-midnight AT TIME ZONE conversion chooses the *later* instant
      // for overlaps (e.g. Havana), which would lose valid completions.
      if (filter.completedFrom) {
        query = query
          .where(
            sql<boolean>`tasks.completed_at >= (timezone('UTC', ${filter.completedFrom}::date::timestamp) - interval '24 hours')`
          )
          .where(sql<boolean>`${localCompletedAt}::date >= ${filter.completedFrom}::date`);
      }
      if (filter.completedTo) {
        query = query
          .where(
            sql<boolean>`tasks.completed_at < (timezone('UTC', (${filter.completedTo}::date + 1)::timestamp) + interval '24 hours')`
          )
          .where(sql<boolean>`${localCompletedAt}::date <= ${filter.completedTo}::date`);
      }
    }

    // Sort order
    const orderDirection: SortDirection = filter.order === 'desc' ? 'desc' : 'asc';
    const sortField: TaskSortField = filter.sort ?? 'createdAt';
    switch (filter.sort) {
      case 'dueDate':
        query = query.orderBy('due_date', orderDirection).orderBy('id', orderDirection);
        break;
      case 'priority':
        query = query.orderBy('priority', orderDirection).orderBy('id', orderDirection);
        break;
      case 'updatedAt':
        query = query.orderBy('updated_at', orderDirection).orderBy('id', orderDirection);
        break;
      case 'createdAt':
      default:
        query = query.orderBy('created_at', orderDirection).orderBy('id', orderDirection);
        break;
    }

    // Cursor pagination: the cursor is versioned and carries the sort it was
    // issued for. A malformed or sort-mismatched cursor is rejected (400) rather
    // than ignored, because ignoring it silently replays the first page.
    if (filter.cursor) {
      const cursor = decodeTaskCursor(filter.cursor, sortField, orderDirection, userId);
      query = query.where(keysetPredicate(sortField, orderDirection, cursor.value, cursor.id));
    }

    const rows = await query.limit(limit + 1).execute();
    const hasMore = rows.length > limit;
    const items = hasMore ? rows.slice(0, limit) : rows;

    let nextCursor: string | null = null;
    // Use the raw row (with the microsecond-precision text columns) to build the
    // cursor, then cast the returned tasks to the domain row type.
    const lastRaw = items.length > 0 ? items[items.length - 1] : undefined;
    if (hasMore && lastRaw) {
      nextCursor = encodeTaskCursor(
        {
          v: 2,
          sort: sortField,
          order: orderDirection,
          value: cursorValueFor(lastRaw, sortField),
          id: lastRaw.id
        },
        userId
      );
    }

    return {
      tasks: items as unknown as TaskRow[],
      nextCursor
    };
  }

  async unfocusAllForDate(
    userId: string,
    plannedDate: string,
    excludeTaskId?: string
  ): Promise<void> {
    let query = this.db
      .updateTable('tasks')
      .set({
        is_focus: false,
        updated_at: new Date()
      })
      .where('user_id', '=', userId)
      .where('planned_date', '=', plannedDate)
      .where('is_focus', '=', true)
      .where('deleted_at', 'is', null);

    if (excludeTaskId) {
      query = query.where('id', '!=', excludeTaskId);
    }

    await query.execute();
  }

  async cancelRemindersForTask(userId: string, taskId: string): Promise<void> {
    await this.db
      .updateTable('reminders')
      .set({
        status: 'cancelled',
        next_attempt_at: null,
        updated_at: new Date()
      })
      .where('user_id', '=', userId)
      .where('task_id', '=', taskId)
      .where('status', '=', 'pending')
      .execute();
  }

  async getTrackedSecondsForTask(userId: string, taskId: string): Promise<number> {
    // 1. Completed sessions
    const completedResult = await sql<{ total_seconds: string | null }>`
      SELECT COALESCE(SUM(EXTRACT(EPOCH FROM (ended_at - started_at))::int), 0) AS total_seconds
      FROM timer_sessions
      WHERE user_id = ${userId}
        AND task_id = ${taskId}
        AND ended_at IS NOT NULL
    `.execute(this.db);

    const completedSeconds = parseInt(completedResult.rows[0]?.total_seconds ?? '0', 10) || 0;

    // 2. Running session if any
    const running = await this.db
      .selectFrom('timer_sessions')
      .select(['started_at'])
      .where('user_id', '=', userId)
      .where('task_id', '=', taskId)
      .where('ended_at', 'is', null)
      .executeTakeFirst();

    let runningSeconds = 0;
    if (running && running.started_at) {
      const started = new Date(running.started_at).getTime();
      runningSeconds = Math.max(0, Math.floor((Date.now() - started) / 1000));
    }

    return completedSeconds + runningSeconds;
  }

  async batchInsert(tasks: CreateTaskDbInput[]): Promise<TaskRow[]> {
    if (tasks.length === 0) return [];

    const values = tasks.map((t) => ({
      user_id: t.userId,
      title: t.title,
      description: t.description ?? null,
      status: t.status ?? 'todo',
      priority: t.priority ?? 0,
      due_date: t.dueDate ?? null,
      due_time: t.dueTime ?? null,
      planned_date: t.plannedDate ?? null,
      is_focus: t.isFocus ?? false,
      estimate_minutes: t.estimateMinutes ?? null,
      project_id: t.projectId ?? null,
      recurring_task_id: t.recurringTaskId ?? null,
      occurrence_date: t.occurrenceDate ?? null,
      is_customized: t.isCustomized ?? false,
      completed_at: t.completedAt ?? null
    }));

    const results = await this.db.insertInto('tasks').values(values).returningAll().execute();
    return results as unknown as TaskRow[];
  }

  async updateFutureInstances(
    recurringTaskId: string,
    userId: string,
    fromDate: string,
    updates: {
      title?: string | undefined;
      description?: string | null | undefined;
      priority?: number | undefined;
      estimateMinutes?: number | null | undefined;
      dueTime?: string | null | undefined;
      projectId?: string | null | undefined;
    }
  ): Promise<number> {
    const result = await this.db
      .updateTable('tasks')
      .set({
        ...(updates.title !== undefined ? { title: updates.title } : {}),
        ...(updates.description !== undefined ? { description: updates.description } : {}),
        ...(updates.priority !== undefined ? { priority: updates.priority } : {}),
        ...(updates.estimateMinutes !== undefined
          ? { estimate_minutes: updates.estimateMinutes }
          : {}),
        ...(updates.dueTime !== undefined ? { due_time: updates.dueTime } : {}),
        ...(updates.projectId !== undefined ? { project_id: updates.projectId } : {}),
        updated_at: new Date()
      })
      .where('recurring_task_id', '=', recurringTaskId)
      .where('user_id', '=', userId)
      .where('is_customized', '=', false)
      .where('status', 'in', ['todo', 'in_progress'])
      .where('occurrence_date', '>', fromDate)
      .where('deleted_at', 'is', null)
      .executeTakeFirst();

    return Number(result.numUpdatedRows ?? 0);
  }
}
