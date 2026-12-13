/**
 * src/features/notes/notes.validation.ts
 *
 * Implements Section 14.10, Section 6.6 & AC-NOTE-01: Notes & Note Links Zod Validation Schemas.
 */

import { hasPatchField, NON_EMPTY_PATCH_MESSAGE } from '../../core/validation/non-empty-patch.js';
import { z } from 'zod';

export const createNoteLinkSchema = z
  .object({
    entityType: z.enum(['task', 'project', 'goal', 'habit', 'event']).optional(),
    entityId: z.guid('Invalid entityId format').optional(),
    taskId: z.guid('Invalid taskId format').nullable().optional(),
    projectId: z.guid('Invalid projectId format').nullable().optional(),
    goalId: z.guid('Invalid goalId format').nullable().optional(),
    habitId: z.guid('Invalid habitId format').nullable().optional(),
    eventId: z.guid('Invalid eventId format').nullable().optional()
  })
  .strict()
  .refine(
    (data) => {
      if (data.entityType && data.entityId) {
        return true;
      }
      const nonNullCount = [
        data.taskId,
        data.projectId,
        data.goalId,
        data.habitId,
        data.eventId
      ].filter((val) => typeof val === 'string' && val.length > 0).length;
      return nonNullCount === 1;
    },
    {
      message:
        'Either (entityType, entityId) or exactly one of (taskId, projectId, goalId, habitId, eventId) must be provided'
    }
  )
  .transform((data) => {
    if (data.entityType && data.entityId) {
      return {
        taskId: data.entityType === 'task' ? data.entityId : null,
        projectId: data.entityType === 'project' ? data.entityId : null,
        goalId: data.entityType === 'goal' ? data.entityId : null,
        habitId: data.entityType === 'habit' ? data.entityId : null,
        eventId: data.entityType === 'event' ? data.entityId : null
      };
    }
    return {
      taskId: data.taskId ?? null,
      projectId: data.projectId ?? null,
      goalId: data.goalId ?? null,
      habitId: data.habitId ?? null,
      eventId: data.eventId ?? null
    };
  });

export const createNoteSchema = z
  .object({
    title: z.string().trim().max(200, 'Title cannot exceed 200 characters').nullable().optional(),
    body: z.string().max(100000, 'Body cannot exceed 100,000 characters').optional().default(''),
    tags: z
      .array(
        z.string().trim().min(1, 'Tag cannot be empty').max(40, 'Tag cannot exceed 40 characters')
      )
      .max(20, 'Maximum 20 tags allowed')
      .optional()
      .default([])
      .transform((tags) => {
        if (!tags) return [];
        const normalized = tags.map((t) => t.toLowerCase().trim()).filter((t) => t.length > 0);
        return Array.from(new Set(normalized));
      }),
    isPinned: z.boolean().optional().default(false),
    links: z.array(createNoteLinkSchema).max(20, 'Maximum 20 links allowed').optional()
  })
  .strict()
  .refine(
    (data) => {
      const hasTitle = typeof data.title === 'string' && data.title.trim().length > 0;
      const hasBody = typeof data.body === 'string' && data.body.trim().length > 0;
      return hasTitle || hasBody;
    },
    {
      message: 'Either title or non-empty body must be provided',
      path: ['body']
    }
  );

export const updateNoteSchema = z
  .strictObject({
    title: z.string().trim().max(200, 'Title cannot exceed 200 characters').nullable().optional(),
    body: z.string().max(100000, 'Body cannot exceed 100,000 characters').optional(),
    tags: z
      .array(
        z.string().trim().min(1, 'Tag cannot be empty').max(40, 'Tag cannot exceed 40 characters')
      )
      .max(20, 'Maximum 20 tags allowed')
      .optional()
      .transform((tags) => {
        if (!tags) return undefined;
        const normalized = tags.map((t) => t.toLowerCase().trim()).filter((t) => t.length > 0);
        return Array.from(new Set(normalized));
      }),
    isPinned: z.boolean().optional(),
    links: z.array(createNoteLinkSchema).max(20, 'Maximum 20 links allowed').optional(),
    version: z.number().int().positive().max(2147483647).optional()
  })
  .refine(hasPatchField, { message: NON_EMPTY_PATCH_MESSAGE });

export const listNotesQuerySchema = z
  .object({
    q: z.string().trim().max(200).optional(),
    tag: z.string().trim().toLowerCase().max(40).optional(),
    limit: z.coerce.number().int().min(1).max(500).default(200),
    isPinned: z
      .enum(['true', 'false'])
      .transform((v) => v === 'true')
      .optional(),
    pinned: z
      .enum(['true', 'false'])
      .transform((v) => v === 'true')
      .optional(),
    linkedEntityType: z.enum(['task', 'project', 'goal', 'habit', 'event']).optional(),
    linkedEntityId: z.guid('Invalid linkedEntityId format').optional(),
    taskId: z.guid('Invalid taskId format').optional(),
    projectId: z.guid('Invalid projectId format').optional(),
    goalId: z.guid('Invalid goalId format').optional(),
    habitId: z.guid('Invalid habitId format').optional(),
    eventId: z.guid('Invalid eventId format').optional(),
    includeDeleted: z
      .enum(['true', 'false'])
      .transform((v) => v === 'true')
      .optional()
  })
  .strict()
  .transform((data) => {
    const isPinned = data.isPinned !== undefined ? data.isPinned : data.pinned;
    let taskId = data.taskId;
    let projectId = data.projectId;
    let goalId = data.goalId;
    let habitId = data.habitId;
    let eventId = data.eventId;

    if (data.linkedEntityType && data.linkedEntityId) {
      if (data.linkedEntityType === 'task') taskId = data.linkedEntityId;
      if (data.linkedEntityType === 'project') projectId = data.linkedEntityId;
      if (data.linkedEntityType === 'goal') goalId = data.linkedEntityId;
      if (data.linkedEntityType === 'habit') habitId = data.linkedEntityId;
      if (data.linkedEntityType === 'event') eventId = data.linkedEntityId;
    }

    return {
      q: data.q,
      tag: data.tag,
      isPinned,
      taskId,
      projectId,
      goalId,
      habitId,
      eventId,
      includeDeleted: data.includeDeleted,
      limit: data.limit
    };
  });

export const noteIdParamSchema = z.strictObject({
  id: z.guid('Invalid note ID format')
});

export const noteLinkIdParamSchema = z.strictObject({
  id: z.guid('Invalid note ID format'),
  linkId: z.guid('Invalid link ID format')
});
