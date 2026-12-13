/**
 * Empty PATCH bodies previously bumped `version` and `updated_at`,
 * invalidating other clients' optimistic locks for a no-op write
 * (audit B-07). Update schemas refine with this: at least one field
 * other than the optimistic-lock `version` must be present.
 */
export function hasPatchField(data: Record<string, unknown>): boolean {
  return Object.entries(data).some(([key, value]) => key !== 'version' && value !== undefined);
}

export const NON_EMPTY_PATCH_MESSAGE = 'At least one field to update is required';
