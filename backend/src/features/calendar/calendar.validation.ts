/**
 * src/features/calendar/calendar.validation.ts
 *
 * Implements Section 14.14–14.15 & AC-CAL-01: Calendar Events & Reminders Zod Validation Schemas.
 */

import { hasPatchField, NON_EMPTY_PATCH_MESSAGE } from '../../core/validation/non-empty-patch.js';
import { z } from 'zod';
import { calendarDaySchemaFor } from '../../core/validation/date-only.js';
import { timezoneSchema } from '../../core/security/profile-validation.js';

/** Per-event reminder cap (audit B-02: 20,000 reminders were accepted). */
export const MAX_REMINDERS_PER_EVENT = 10;

const MAX_EVENT_DURATION_MS = 366 * 24 * 60 * 60 * 1000;

function boundedInstant(field: string) {
  return z
    .string({ error: `${field} is required` })
    .datetime({ message: `${field} must be a valid ISO 8601 datetime` })
    .refine(
      (value) => {
        const year = new Date(value).getUTCFullYear();
        const currentYear = new Date().getUTCFullYear();
        return year >= currentYear - 10 && year <= currentYear + 10;
      },
      { message: `${field} must be within 10 years of today` }
    );
}

export const createReminderSchema = z
  .object({
    channel: z.enum(['push', 'in_app', 'email']).default('push'),
    offsetMinutes: z.number().int().min(0).max(43200).nullable().optional(),
    remindAt: z.string().datetime().optional()
  })
  .strict();

export const createEventSchema = z
  .object({
    title: z
      .string({ error: 'Title is required' })
      .trim()
      .min(1, 'Title must be at least 1 character long')
      .max(200, 'Title cannot exceed 200 characters'),
    description: z
      .string()
      .max(5000, 'Description cannot exceed 5000 characters')
      .nullable()
      .optional(),
    location: z.string().max(300, 'Location cannot exceed 300 characters').nullable().optional(),
    startAt: boundedInstant('startAt'),
    endAt: boundedInstant('endAt'),
    allDay: z.boolean().optional().default(false),
    timezone: timezoneSchema,
    reminders: z
      .array(createReminderSchema)
      .max(MAX_REMINDERS_PER_EVENT, `At most ${MAX_REMINDERS_PER_EVENT} reminders per event`)
      .optional()
  })
  .strict()
  .refine((data) => new Date(data.endAt) >= new Date(data.startAt), {
    message: 'endAt must be greater than or equal to startAt',
    path: ['endAt']
  })
  .refine(
    (data) =>
      new Date(data.endAt).getTime() - new Date(data.startAt).getTime() <= MAX_EVENT_DURATION_MS,
    { message: 'Event duration must not exceed 366 days', path: ['endAt'] }
  );

export const updateEventSchema = z
  .object({
    title: z
      .string()
      .trim()
      .min(1, 'Title must be at least 1 character long')
      .max(200, 'Title cannot exceed 200 characters')
      .optional(),
    description: z
      .string()
      .max(5000, 'Description cannot exceed 5000 characters')
      .nullable()
      .optional(),
    location: z.string().max(300, 'Location cannot exceed 300 characters').nullable().optional(),
    startAt: z
      .string()
      .datetime({ message: 'startAt must be a valid ISO 8601 datetime' })
      .optional(),
    endAt: z.string().datetime({ message: 'endAt must be a valid ISO 8601 datetime' }).optional(),
    allDay: z.boolean().optional(),
    timezone: timezoneSchema.optional(),
    version: z.number().int().positive().max(2147483647).optional()
  })
  .strict()
  .refine(
    (data) => {
      if (data.startAt && data.endAt) {
        return new Date(data.endAt) >= new Date(data.startAt);
      }
      return true;
    },
    {
      message: 'endAt must be greater than or equal to startAt',
      path: ['endAt']
    }
  )
  .refine(hasPatchField, { message: NON_EMPTY_PATCH_MESSAGE });

export const listEventsQuerySchema = z
  .object({
    from: z.string().datetime().optional(),
    to: z.string().datetime().optional(),
    limit: z.coerce.number().int().min(1).max(500).default(200),
    includeDeleted: z
      .enum(['true', 'false'])
      .transform((v) => v === 'true')
      .optional()
  })
  .strict();

export const conflictQuerySchema = z
  .object({
    startAt: z.string({ error: 'startAt is required' }).datetime({
      message: 'startAt must be a valid ISO 8601 datetime'
    }),
    endAt: z.string({ error: 'endAt is required' }).datetime({
      message: 'endAt must be a valid ISO 8601 datetime'
    }),
    excludeEventId: z.guid('Invalid excludeEventId format').optional()
  })
  .strict()
  .refine((data) => new Date(data.endAt) >= new Date(data.startAt), {
    message: 'endAt must be greater than or equal to startAt',
    path: ['endAt']
  });

export const agendaQuerySchema = z
  .object({
    date: calendarDaySchemaFor('date').optional()
  })
  .strict();

export const eventIdParamSchema = z
  .object({
    id: z.guid('Invalid event ID format')
  })
  .strict();

export const eventReminderParamSchema = z
  .object({
    id: z.guid('Invalid event ID format'),
    reminderId: z.guid('Invalid reminder ID format')
  })
  .strict();
