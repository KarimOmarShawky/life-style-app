/**
 * src/features/goals/goals.validation.ts
 *
 * Implements Section 14.9 & AC-GOAL-01: Goals & Milestones Zod Validation Schemas.
 */

import { hasPatchField, NON_EMPTY_PATCH_MESSAGE } from '../../core/validation/non-empty-patch.js';
import { z } from 'zod';
import { calendarDaySchemaFor } from '../../core/validation/date-only.js';

const decimalRegex = /^\d{1,14}(\.\d{1,4})?$/;

export const createGoalSchema = z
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
    progressType: z.enum(['milestones', 'numeric'], {
      error: 'progressType is required'
    }),
    targetValue: z
      .string()
      .regex(
        decimalRegex,
        'targetValue must be a positive decimal string with up to 4 decimal places'
      )
      .nullable()
      .optional(),
    currentValue: z
      .string()
      .regex(
        decimalRegex,
        'currentValue must be a non-negative decimal string with up to 4 decimal places'
      )
      .nullable()
      .optional(),
    unit: z.string().trim().max(30, 'Unit cannot exceed 30 characters').nullable().optional(),
    startDate: calendarDaySchemaFor('startDate').nullable().optional(),
    targetDate: calendarDaySchemaFor('targetDate').nullable().optional()
  })
  .strict()
  .refine(
    (data) => {
      if (data.progressType === 'numeric') {
        return Boolean(data.targetValue && Number(data.targetValue) > 0);
      }
      return true;
    },
    {
      message: 'Numeric goals require targetValue to be greater than 0',
      path: ['targetValue']
    }
  )
  .refine(
    (data) => {
      if (data.progressType === 'milestones') {
        return !data.targetValue && !data.currentValue && !data.unit;
      }
      return true;
    },
    {
      message: 'Milestone goals must not specify targetValue, currentValue, or unit',
      path: ['progressType']
    }
  )
  .refine(
    (data) => {
      if (data.startDate && data.targetDate) {
        return data.startDate <= data.targetDate;
      }
      return true;
    },
    {
      message: 'targetDate must be greater than or equal to startDate',
      path: ['targetDate']
    }
  );

export const updateGoalSchema = z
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
    status: z.enum(['active', 'paused', 'achieved', 'abandoned']).optional(),
    targetValue: z
      .string()
      .regex(
        decimalRegex,
        'targetValue must be a positive decimal string with up to 4 decimal places'
      )
      .nullable()
      .optional(),
    currentValue: z
      .string()
      .regex(
        decimalRegex,
        'currentValue must be a non-negative decimal string with up to 4 decimal places'
      )
      .nullable()
      .optional(),
    unit: z.string().trim().max(30, 'Unit cannot exceed 30 characters').nullable().optional(),
    startDate: calendarDaySchemaFor('startDate').nullable().optional(),
    targetDate: calendarDaySchemaFor('targetDate').nullable().optional(),
    version: z.number().int().positive().max(2147483647).optional()
  })
  .strict()
  .refine(
    (data) => {
      if (data.startDate && data.targetDate) {
        return data.startDate <= data.targetDate;
      }
      return true;
    },
    {
      message: 'targetDate must be greater than or equal to startDate',
      path: ['targetDate']
    }
  )
  .refine(hasPatchField, { message: NON_EMPTY_PATCH_MESSAGE });

export const listGoalsQuerySchema = z.strictObject({
  status: z.enum(['active', 'paused', 'achieved', 'abandoned']).optional(),
  progressType: z.enum(['milestones', 'numeric']).optional(),
  includeDeleted: z
    .enum(['true', 'false'])
    .transform((v) => v === 'true')
    .optional()
});

export const goalIdParamSchema = z.strictObject({
  id: z.guid('Invalid goal ID format')
});

export const createMilestoneSchema = z.strictObject({
  title: z
    .string({ error: 'Title is required' })
    .trim()
    .min(1, 'Title must be at least 1 character long')
    .max(200, 'Title cannot exceed 200 characters'),
  dueDate: calendarDaySchemaFor('dueDate').nullable().optional(),
  sortOrder: z.number().int().min(-1000000).max(1000000).optional()
});

export const updateMilestoneSchema = z.strictObject({
  title: z
    .string()
    .trim()
    .min(1, 'Title must be at least 1 character long')
    .max(200, 'Title cannot exceed 200 characters')
    .optional(),
  dueDate: calendarDaySchemaFor('dueDate').nullable().optional(),
  completed: z.boolean().optional(),
  sortOrder: z.number().int().min(-1000000).max(1000000).optional(),
  version: z.number().int().positive().max(2147483647).optional()
});

export const goalMilestoneParamSchema = z
  .strictObject({
    id: z.guid('Invalid goal ID format'),
    milestoneId: z.guid('Invalid milestone ID format')
  })
  .refine(hasPatchField, { message: NON_EMPTY_PATCH_MESSAGE });
