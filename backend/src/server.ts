/**
 * src/server.ts
 *
 * Implements Section 4.7: API Server Process Entry Point & Graceful Shutdown.
 * Manages HTTP listener lifecycle, handles OS termination signals (SIGTERM/SIGINT),
 * drains in-flight connections with a 30s timeout, closes Redis and PostgreSQL pools,
 * and exits cleanly with code 0.
 */

import http from 'node:http';
import { drainApiWork } from './core/lifecycle/drain-api.js';
import { getContainer } from './container.js';
import { createApp } from './app.js';
import { getEnv, validateEnv } from './config/env.js';
import { logger, logProcessFailure } from './core/logger/logger.js';
import { setDrainingStatus } from './features/health/health.routes.js';
import { closePgPool, getPgPool } from './infrastructure/database/postgres/pool.js';
import { assertFinancialRetirement } from './infrastructure/database/postgres/financial-retirement-guard.js';
import { closeRedisClient } from './infrastructure/redis/redis-client.js';

// Validate environment variables fail-fast
validateEnv();
const env = getEnv();

// Refuse to serve from a pre-erasure production backup. No migration is run
// here: the separately reviewed erasure must commit before production startup.
await assertFinancialRetirement(
  getPgPool(),
  env.NODE_ENV === 'production' || env.REQUIRE_FINANCIAL_RETIREMENT === 'true'
);

// NOTE: The schema is NOT bootstrapped here. Migrations run as a separate
// deployment step (`npm run migrate:up`) with the dedicated lifestyle_migrator
// role (spec §6.12) — never at API start and never with the application's
// runtime role. An earlier auto-migrate bootstrap ran DDL with the app pool on
// every cold boot and was removed as an audit finding (P1-01, 2026-10).

const app = createApp();
const server = http.createServer(app);

// Auxiliary listeners (Railway compatibility: probes reach both the standard
// port 8080 and a custom 3000). Tracked so they are closed on shutdown too.
const auxiliaryServers: http.Server[] = [];

// Keep-alive timeouts tuned per Section 16.2. requestTimeout bounds the
// whole request (slow-loris body / hung handler) instead of Node's 300s
// default; 60s leaves room for the 20s AI upstream timeout and exports.
function configureServer(candidate: http.Server): void {
  candidate.keepAliveTimeout = 65000;
  candidate.headersTimeout = 66000;
  candidate.requestTimeout = 60000;
}
configureServer(server);

let isShuttingDown = false;

async function handleShutdown(signal: string): Promise<void> {
  if (isShuttingDown) {
    return;
  }
  isShuttingDown = true;

  logger.info(`Received ${signal}. Starting graceful shutdown...`);

  // 1. Immediately flip readiness health probe to failing (503 degraded) so LB drains traffic
  setDrainingStatus(true);
  const auth = getContainer().authService;
  // 5. Force termination if in-flight requests exceed 30 seconds cap (Section 4.7)
  const shutdownTimer = setTimeout(() => {
    logger.error(
      'Graceful shutdown timed out after 30s. Forcing exit; accepted volatile work may be lost.',
      { resetRequests: auth.resetRequestCounts() }
    );
    process.exit(1);
  }, 30000);

  shutdownTimer.unref();
  try {
    // Includes auxiliary listeners: the primary alone cannot prove HTTP has drained.
    await drainApiWork([server, ...auxiliaryServers], auth);
    await closeRedisClient();
    await closePgPool();
    clearTimeout(shutdownTimer);
    logger.info('HTTP, accepted reset work and infrastructure drained. Exiting.');
    process.exit(0);
  } catch {
    // Do not serialize infrastructure/provider exception values into shutdown logs.
    logger.error('Graceful shutdown failed; infrastructure may not have drained.');
    process.exit(1);
  }
}

process.on('SIGTERM', () => void handleShutdown('SIGTERM'));
process.on('SIGINT', () => void handleShutdown('SIGINT'));

process.on('uncaughtException', (err) => {
  logProcessFailure('uncaughtException', err);
  void handleShutdown('uncaughtException');
});

process.on('unhandledRejection', (reason) => {
  logProcessFailure('unhandledRejection', reason);
  void handleShutdown('unhandledRejection');
});

server.listen(env.PORT, '0.0.0.0', () => {
  logger.info(`LifeStyle API server listening on port ${env.PORT} [NODE_ENV=${env.NODE_ENV}]`);
});

// AUD-17: auxiliary listeners are opt-in. They were previously always bound
// (Railway workaround), which exposed extra ports on 0.0.0.0 unconditionally.
// Set AUXILIARY_PORTS="3000,8080" to restore the old behaviour. Closed on
// graceful shutdown via auxiliaryServers.
const secondaryPorts = env.AUXILIARY_PORTS.filter((p) => p !== env.PORT);
for (const p of secondaryPorts) {
  try {
    const fallbackServer = http.createServer(app);
    configureServer(fallbackServer);
    fallbackServer
      .listen(p, '0.0.0.0', () => {
        logger.info(`LifeStyle API auxiliary listener active on port ${p}`);
      })
      .on('error', () => {
        // Ignore if port already in use
      });
    auxiliaryServers.push(fallbackServer);
  } catch {
    // Continue with primary server
  }
}
