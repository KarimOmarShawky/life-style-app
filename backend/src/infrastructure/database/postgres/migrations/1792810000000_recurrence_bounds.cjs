/**
 * Audit B-01 defense in depth: by_weekday had no cardinality bound, so a
 * 40,000-duplicate array could be stored and burned seconds of CPU on
 * every habit/recurrence read. Validation now caps it at the 7 distinct
 * ISO weekdays and bounds start/end dates; this migration makes the
 * database enforce the same shape for any writer. Existing poisoned
 * rows are normalized (deduplicated, clamped) before the constraints
 * are added so the migration cannot fail on them.
 *
 * Forward-only.
 */

exports.up = (pgm) => {
  pgm.sql(`
    UPDATE recurrences
    SET by_weekday = (
      SELECT ARRAY(SELECT DISTINCT d FROM unnest(by_weekday) AS d WHERE d BETWEEN 1 AND 7 ORDER BY d)
    )
    WHERE by_weekday IS NOT NULL;

    UPDATE recurrences SET interval = 365 WHERE interval > 365;
    UPDATE recurrences SET interval = 1 WHERE interval < 1;

    DO $constraint$ BEGIN
      IF NOT EXISTS (
        SELECT FROM pg_constraint WHERE conname = 'recurrences_by_weekday_cardinality'
      ) THEN
        ALTER TABLE recurrences
          ADD CONSTRAINT recurrences_by_weekday_cardinality
          CHECK (by_weekday IS NULL OR cardinality(by_weekday) <= 7);
      END IF;
    END $constraint$;
  `);
};

exports.down = (pgm) => {
  pgm.sql(`
    ALTER TABLE recurrences DROP CONSTRAINT IF EXISTS recurrences_by_weekday_cardinality;
  `);
};
