/**
 * src/infrastructure/database/postgres/pool.ts
 *
 * Implements Section 4.5 & 16.7: PostgreSQL connection pool management.
 * Connects with least-privilege runtime role (lifestyle_app).
 */

import pg from 'pg';
import { getEnv } from '../../../config/env.js';
import { logger } from '../../../core/logger/logger.js';
import { summarizeErrorForLog } from '../../../core/logger/log-minimization.js';

const { Pool } = pg;

// DATE is a civil day, not an instant. Keep it consistent with Kysely's string types.
pg.types.setTypeParser(1082, (value) => value);

let pool: pg.Pool | null = null;

export function getPgPool(): pg.Pool {
  if (pool) {
    return pool;
  }

  const env = getEnv();

  pool = new Pool({
    connectionString: env.DATABASE_URL,
    max: env.DATABASE_POOL_MAX,
    ssl: env.DATABASE_SSL ? { rejectUnauthorized: true } : false,
    idleTimeoutMillis: 30000,
    connectionTimeoutMillis: 5000,
    statement_timeout: env.DATABASE_STATEMENT_TIMEOUT_MS
  });

  pool.on('error', (err) => {
    logger.error('Unexpected error on idle PostgreSQL client pool', summarizeErrorForLog(err));
  });

  return pool;
}

export async function checkPgHealth(
  timeoutMs = 1000,
  poolOverride?: Pick<pg.Pool, 'connect'>
): Promise<boolean> {
  const currentPool = poolOverride ?? getPgPool();
  // The connect() promise must always be settled into a release: if the
  // deadline wins and the connection arrives later, releasing it then is
  // the difference between a slow probe and a permanently leaked pool
  // slot (audit MED-7: ~10 unauthenticated probes exhausted the pool).
  const connectPromise = currentPool.connect();
  let client: pg.PoolClient | undefined;
  let timer: NodeJS.Timeout | undefined;
  try {
    client = await Promise.race([
      connectPromise,
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(new Error('PostgreSQL connection timeout')), timeoutMs);
      })
    ]);
  } catch (err) {
    connectPromise.then(
      (lateClient) => lateClient.release(),
      () => undefined
    );
    logger.warn('PostgreSQL health check probe failed', { ...summarizeErrorForLog(err) });
    return false;
  } finally {
    if (timer) clearTimeout(timer);
  }

  try {
    let queryTimer: NodeJS.Timeout | undefined;
    try {
      const queryPromise = client.query('SELECT 1');
      queryPromise.catch(() => undefined);
      await Promise.race([
        queryPromise,
        new Promise<never>((_, reject) => {
          queryTimer = setTimeout(() => reject(new Error('PostgreSQL query timeout')), timeoutMs);
        })
      ]);
      return true;
    } finally {
      if (queryTimer) clearTimeout(queryTimer);
    }
  } catch (err) {
    logger.warn('PostgreSQL health check probe failed', { ...summarizeErrorForLog(err) });
    return false;
  } finally {
    client.release();
  }
}

export async function closePgPool(): Promise<void> {
  if (pool) {
    logger.info('Closing PostgreSQL connection pool...');
    await pool.end();
    pool = null;
    logger.info('PostgreSQL connection pool closed successfully.');
  }
}
