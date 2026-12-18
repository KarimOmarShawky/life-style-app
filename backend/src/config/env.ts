/**
 * src/config/env.ts
 *
 * Implements Section 16.6: Configuration and secrets management.
 * Validates all required environment variables at process startup using Zod.
 * The process fails fast if any required variable is missing or malformed.
 */

import { z } from 'zod';
import dotenv from 'dotenv';

// Load .env file if present
dotenv.config();

const baseEnvSchema = z.object({
  // No default (F2): a deployment that forgets NODE_ENV must fail fast
  // instead of silently running with development semantics (example
  // secrets accepted, no DATABASE_SSL floor, dev mail defaults).
  NODE_ENV: z.enum(['development', 'test', 'production']),
  PORT: z.coerce.number().int().positive().default(3000),
  LOG_LEVEL: z.enum(['debug', 'info', 'warn', 'error', 'silent']).default('info'),
  TRUST_PROXY_HOPS: z.coerce.number().int().nonnegative().default(0),
  // AUD-17: auxiliary listeners (Railway workaround) are opt-in. Set to a
  // comma-separated port list (e.g. "3000,8080") to bind them in addition to
  // the primary PORT. Default empty = only the primary port is bound.
  AUXILIARY_PORTS: z
    .string()
    .default('')
    .transform((val) =>
      val
        ? val
            .split(',')
            .map((s) => Number(s.trim()))
            .filter((n) => Number.isInteger(n) && n > 0 && n <= 65535)
        : []
    ),

  // Database (PostgreSQL 16) — least-privilege runtime role: lifestyle_app
  DATABASE_URL: z
    .string()
    .url({ message: 'DATABASE_URL must be a valid PostgreSQL connection URL' }),
  DATABASE_MIGRATION_URL: z.string().url().optional(),
  DATABASE_MAINTENANCE_URL: z.string().url().optional(),
  // Production always requires the erasure marker. This flag also enables the
  // fail-closed startup guard in non-production restore rehearsals.
  REQUIRE_FINANCIAL_RETIREMENT: z.enum(['true', 'false']).default('false'),
  DATABASE_POOL_MAX: z.coerce.number().int().positive().default(10),
  // Per-statement safety ceiling for every pooled connection (ms).
  // 15s default; raise for deployments with legitimately long
  // statements (large exports, heavy analytics) or lower to fail fast.
  DATABASE_STATEMENT_TIMEOUT_MS: z.coerce.number().int().positive().default(15000),
  DATABASE_SSL: z
    .string()
    .transform((val) => val === 'true' || val === '1')
    .default(false),

  // Temporary / Infrastructure Store (Redis 7)
  REDIS_URL: z.string().url({ message: 'REDIS_URL must be a valid Redis connection URL' }),

  // Access Token (JWT HS256) — Secret must be >= 32 characters (256-bit minimum)
  JWT_ACCESS_SECRET: z
    .string()
    .min(32, { message: 'JWT_ACCESS_SECRET must be at least 32 characters long' }),
  JWT_ACCESS_SECRET_PREVIOUS: z.string().min(32).optional(),
  JWT_ISSUER: z.string().default('lifestyle-api'),
  JWT_AUDIENCE: z.string().default('lifestyle-client'),
  ACCESS_TOKEN_TTL_SECONDS: z.coerce.number().int().positive().default(900), // 15 minutes
  REFRESH_TOKEN_TTL_DAYS: z.coerce.number().int().positive().default(30),
  SESSION_ABSOLUTE_TTL_DAYS: z.coerce.number().int().positive().default(90),
  BCRYPT_COST: z.coerce.number().int().min(4).max(16).default(12),
  // Login backpressure: bcrypt runs on the libuv thread pool, so unbounded
  // concurrent logins queue without limit and collapse mixed traffic (load
  // audit). Bound concurrent hash/verify work and the waiting queue; excess
  // authentication attempts fail fast with 503 AUTH_BUSY instead of queueing.
  BCRYPT_MAX_CONCURRENT: z.coerce.number().int().min(1).max(64).default(4),
  BCRYPT_MAX_QUEUE: z.coerce.number().int().min(0).max(1024).default(32),
  // Email verification gate (R3-M3). Default OFF (app unreleased, no SMTP
  // yet): registration returns a session immediately, as before. When ON,
  // registration is verification-first — no session/tokens, the supplied
  // password is discarded, confirming the emailed token sets the real
  // password, and login/refresh stay blocked until verified. Enable only
  // with working SMTP and a client that handles the
  // { verificationRequired: true } register response and the
  // confirm-with-newPassword step; existing unverified accounts would
  // otherwise be locked out at their next login.
  // Strict boolean: only the literals 'true'/'false' parse. A typo such
  // as 'yes', 'TRUE' or '1' must fail startup, never silently mean off
  // (or on) for a gate that locks accounts out.
  REQUIRE_EMAIL_VERIFICATION: z
    .enum(['true', 'false'])
    .default('false')
    .transform((val) => val === 'true'),

  // Password Reset OTP Security (HMAC key >= 32 characters)
  OTP_HMAC_SECRET: z
    .string()
    .min(32, { message: 'OTP_HMAC_SECRET must be at least 32 characters long' }),

  // Email Infrastructure (Development default: Mailpit SMTP port 1025)
  EMAIL_PROVIDER: z.enum(['smtp', 'gmail']).default('smtp'),
  EMAIL_HOST: z.string().trim().min(1).default('localhost'),
  EMAIL_PORT: z.coerce.number().int().positive().default(1025),
  // Implicit TLS (SMTPS) selection: 'auto' = on iff EMAIL_PORT is 465
  // (the historical behaviour); 'true'/'false' force it for relays on
  // non-standard ports. STARTTLS upgrade in production is separate
  // (requireTLS in the sender) and applies when secure is off.
  EMAIL_SECURE: z.enum(['auto', 'true', 'false']).default('auto'),
  EMAIL_USER: z
    .string()
    .optional()
    .default('')
    .transform((val) => val.trim()),
  // Not trimmed: a password may legitimately contain spaces. Only its
  // emptiness (after trim) is checked in the refinements below.
  EMAIL_PASSWORD: z.string().optional().default(''),
  EMAIL_FROM: z.string().email().default('no-reply@lifestyle.app'),
  // Gmail REST API OAuth2 credentials (required only when EMAIL_PROVIDER=gmail).
  GMAIL_CLIENT_ID: z
    .string()
    .optional()
    .default('')
    .transform((val) => val.trim()),
  GMAIL_CLIENT_SECRET: z
    .string()
    .optional()
    .default('')
    .transform((val) => val.trim()),
  GMAIL_REFRESH_TOKEN: z
    .string()
    .optional()
    .default('')
    .transform((val) => val.trim()),

  // Push Notifications (FCM credentials JSON, optional in Phase P1)
  FCM_CREDENTIALS: z.string().optional(),

  // AI assistant proxy (server-side Gemini). The central key lives only in
  // the deployment environment (e.g. Railway), never in the mobile app.
  // AI stays off unless AI_ENABLED is explicitly 'true' AND a key is set;
  // the /ai endpoints then fail closed with 503 instead of calling out.
  // Exactly one AI provider; only 'gemini' exists (Hybrid AI AI-1). Any other
  // value fails startup. There is no fallback to another provider.
  AI_PROVIDER: z.enum(['gemini']).default('gemini'),
  GEMINI_API_KEY: z.string().optional().default(''),
  GEMINI_MODEL: z.string().default('gemini-3.5-flash-lite'),
  AI_ENABLED: z
    .string()
    .transform((val) => val === 'true' || val === '1')
    .default(false),
  // Per-user chat quotas enforced through the shared rate limiter.
  AI_USER_MINUTE_LIMIT: z.coerce.number().int().positive().default(10),
  AI_USER_DAILY_LIMIT: z.coerce.number().int().positive().default(200),
  // Sybil/cost ceilings (LLM10): per-account quotas multiply with fake
  // accounts, so cap AI egress per source IP and globally per day as well.
  AI_IP_MINUTE_LIMIT: z.coerce.number().int().positive().default(60),
  AI_IP_DAILY_LIMIT: z.coerce.number().int().positive().default(1000),
  AI_GLOBAL_DAILY_LIMIT: z.coerce.number().int().positive().default(20000),
  // Fair share of the global budget (R3-M2): accounts that are neither
  // email-verified nor at least 7 days old share a sub-budget (default
  // 25% of the global ceiling) and a tighter per-account daily cap, so a
  // burst of fresh sybil accounts cannot exhaust AI for established
  // users. The sub-budget never exceeds a quarter of the configured
  // global limit (enforced in ai.routes).
  AI_UNTRUSTED_GLOBAL_DAILY_LIMIT: z.coerce.number().int().positive().default(5000),
  AI_UNTRUSTED_USER_DAILY_LIMIT: z.coerce.number().int().positive().default(50),
  AI_UPSTREAM_TIMEOUT_MS: z.coerce.number().int().positive().default(20000),

  // Content-free product events (feature guide G5). On by default; set to
  // false/0/off/no to stop recording instantly without a deploy of new code.
  // POST /product-events then answers 202 { recorded: false } so clients
  // never retry or surface an error.
  // Browser origins allowed by CORS. Empty (default) = no CORS headers;
  // the native mobile client does not need CORS. Comma-separated exact
  // origins, e.g. "https://app.example.com".
  CORS_ALLOWED_ORIGINS: z
    .string()
    .default('')
    .transform((val) =>
      val
        .split(',')
        .map((origin) => origin.trim())
        .filter((origin) => origin.length > 0)
    ),
  // In-flight request cap for load shedding (503 past the cap).
  MAX_IN_FLIGHT_REQUESTS: z.coerce.number().int().min(16).max(10000).default(256),
  PRODUCT_EVENTS_ENABLED: z
    .string()
    .transform((val) => !['false', '0', 'off', 'no'].includes(val.trim().toLowerCase()))
    .default(true)
});

/** Hosts that only ever deliver to a local capture sink (Mailpit etc.). */
export function isLocalMailHost(host: string): boolean {
  const normalized = host
    .trim()
    .toLowerCase()
    .replace(/^\[|\]$/g, '')
    .replace(/\.$/, '');
  return (
    ['localhost', '127.0.0.1', '::1', 'mailpit'].includes(normalized) ||
    normalized.endsWith('.localhost')
  );
}

/**
 * Why the configured SMTP cannot serve REQUIRE_EMAIL_VERIFICATION, or
 * null when it can. Verification-first registration makes mail delivery
 * load-bearing: with a capture sink (localhost/Mailpit) or no
 * credentials, every new account would be permanently locked out, so
 * production refuses to start and development warns loudly.
 */
export function emailVerificationSmtpProblem(env: {
  REQUIRE_EMAIL_VERIFICATION: boolean;
  EMAIL_PROVIDER?: 'smtp' | 'gmail';
  EMAIL_HOST: string;
  EMAIL_USER: string;
  EMAIL_PASSWORD: string;
}): string | null {
  if (!env.REQUIRE_EMAIL_VERIFICATION || env.EMAIL_PROVIDER === 'gmail') return null;
  if (isLocalMailHost(env.EMAIL_HOST)) {
    return `EMAIL_HOST "${env.EMAIL_HOST}" is a local capture sink (localhost/Mailpit); verification mail would never reach users`;
  }
  if (!env.EMAIL_USER || !env.EMAIL_PASSWORD.trim()) {
    return 'EMAIL_USER and EMAIL_PASSWORD are required when REQUIRE_EMAIL_VERIFICATION=true';
  }
  return null;
}

const envSchema = baseEnvSchema.superRefine((env, context) => {
  if (
    env.EMAIL_PROVIDER === 'gmail' &&
    (!env.GMAIL_CLIENT_ID || !env.GMAIL_CLIENT_SECRET || !env.GMAIL_REFRESH_TOKEN)
  ) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['EMAIL_PROVIDER'],
      message:
        'GMAIL_CLIENT_ID, GMAIL_CLIENT_SECRET, and GMAIL_REFRESH_TOKEN are required when EMAIL_PROVIDER=gmail'
    });
  }

  // Both-or-neither SMTP credentials, in every environment: exactly one
  // set is always a misconfiguration (the sender would try AUTH with an
  // empty half, or silently send unauthenticated).
  if (Boolean(env.EMAIL_USER) !== Boolean(env.EMAIL_PASSWORD.trim())) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['EMAIL_USER'],
      message: 'EMAIL_USER and EMAIL_PASSWORD must be set together (both or neither)'
    });
  }

  if (env.NODE_ENV !== 'production') return;

  const smtpProblem = emailVerificationSmtpProblem(env);
  if (smtpProblem) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['REQUIRE_EMAIL_VERIFICATION'],
      message: `REQUIRE_EMAIL_VERIFICATION=true requires real SMTP in production: ${smtpProblem}`
    });
  }

  if (!env.DATABASE_SSL) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['DATABASE_SSL'],
      message: 'DATABASE_SSL must be enabled in production'
    });
  }

  // Weak-secret floors: length alone accepts "aaaa...a" (64 chars, zero
  // entropy). Require some character diversity and forbid reuse across
  // purposes (OTP HMAC key must not equal the JWT signing key).
  const weakSecret = (value: string): boolean => {
    const counts = new Map<string, number>();
    for (const ch of value) counts.set(ch, (counts.get(ch) ?? 0) + 1);
    const mostCommon = Math.max(...counts.values());
    if (counts.size < 10 || mostCommon / value.length > 0.4) return true;
    // Patterned secrets (R3-L10): diversity alone accepts
    // "abcdefghij0123456789" repeated. Reject low per-character entropy,
    // near-periodic strings, and secrets mostly made of sequential or
    // keyboard-walk runs. Random hex/base64 and passphrases pass easily.
    let entropy = 0;
    for (const count of counts.values()) {
      const p = count / value.length;
      entropy -= p * Math.log2(p);
    }
    if (entropy < 3) return true;
    for (let period = 1; period <= value.length / 2; period += 1) {
      let matches = 0;
      for (let i = period; i < value.length; i += 1) {
        if (value[i] === value[i - period]) matches += 1;
      }
      if (matches / (value.length - period) >= 0.9) return true;
    }
    const walks = [
      'abcdefghijklmnopqrstuvwxyz',
      '0123456789',
      'qwertyuiop',
      'asdfghjkl',
      'zxcvbnm'
    ];
    const lower = value.toLowerCase();
    let covered = 0;
    for (let i = 0; i < lower.length;) {
      let run = 1;
      for (const walk of walks) {
        for (const seq of [walk, [...walk].reverse().join('')]) {
          const start = seq.indexOf(lower[i]!);
          if (start < 0) continue;
          let length = 1;
          while (
            i + length < lower.length &&
            start + length < seq.length &&
            lower[i + length] === seq[start + length]
          ) {
            length += 1;
          }
          run = Math.max(run, length);
        }
      }
      if (run >= 8) covered += run;
      i += Math.max(1, run);
    }
    return covered / value.length > 0.6;
  };
  for (const name of [
    'JWT_ACCESS_SECRET',
    'JWT_ACCESS_SECRET_PREVIOUS',
    'OTP_HMAC_SECRET'
  ] as const) {
    const value = env[name];
    if (value && weakSecret(value)) {
      context.addIssue({
        code: z.ZodIssueCode.custom,
        path: [name],
        message: `${name} is too weak for production (repeated/low-diversity characters)`
      });
    }
  }
  if (env.JWT_ACCESS_SECRET === env.OTP_HMAC_SECRET) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['OTP_HMAC_SECRET'],
      message: 'OTP_HMAC_SECRET must differ from JWT_ACCESS_SECRET in production'
    });
  }
  if (env.JWT_ACCESS_SECRET_PREVIOUS && env.JWT_ACCESS_SECRET_PREVIOUS === env.JWT_ACCESS_SECRET) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['JWT_ACCESS_SECRET_PREVIOUS'],
      message: 'JWT_ACCESS_SECRET_PREVIOUS must differ from JWT_ACCESS_SECRET'
    });
  }

  // Numeric floors/caps: values that silently weaken security or
  // availability in production (audit MED-10).
  const prodBounds: Array<[string, number, number, number]> = [
    ['BCRYPT_COST', env.BCRYPT_COST, 10, 16],
    ['ACCESS_TOKEN_TTL_SECONDS', env.ACCESS_TOKEN_TTL_SECONDS, 60, 3600],
    ['REFRESH_TOKEN_TTL_DAYS', env.REFRESH_TOKEN_TTL_DAYS, 1, 90],
    ['SESSION_ABSOLUTE_TTL_DAYS', env.SESSION_ABSOLUTE_TTL_DAYS, 1, 365],
    ['TRUST_PROXY_HOPS', env.TRUST_PROXY_HOPS, 0, 10],
    ['DATABASE_POOL_MAX', env.DATABASE_POOL_MAX, 1, 100],
    ['DATABASE_STATEMENT_TIMEOUT_MS', env.DATABASE_STATEMENT_TIMEOUT_MS, 1000, 60000]
  ];
  for (const [name, value, min, max] of prodBounds) {
    if (value < min || value > max) {
      context.addIssue({
        code: z.ZodIssueCode.custom,
        path: [name],
        message: `${name} must be between ${min} and ${max} in production`
      });
    }
  }

  // Redis/SMTP authentication in production (audit MED-14): an
  // unauthenticated Redis reachable from the API network means OTP
  // access and BullMQ job injection for anyone who can reach it.
  // Localhost (same-host sidecar) is exempt.
  try {
    const redisUrl = new URL(env.REDIS_URL);
    const redisHost = redisUrl.hostname;
    const redisLocal = ['localhost', '127.0.0.1', '::1'].includes(redisHost);
    if (!redisLocal && !redisUrl.password) {
      context.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['REDIS_URL'],
        message: 'REDIS_URL must include a password in production (or use a localhost sidecar)'
      });
    }
  } catch {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['REDIS_URL'],
      message: 'REDIS_URL must be a valid Redis connection URL'
    });
  }
  const emailLocal = ['localhost', '127.0.0.1', '::1'].includes(env.EMAIL_HOST);
  if (
    env.EMAIL_PROVIDER === 'smtp' &&
    !emailLocal &&
    (!env.EMAIL_USER || !env.EMAIL_PASSWORD.trim())
  ) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['EMAIL_USER'],
      message: 'EMAIL_USER and EMAIL_PASSWORD are required in production for a non-local SMTP host'
    });
  }

  const knownJwtExamples = new Set([
    'local-dev-jwt-access-secret-at-least-32-chars-long',
    'test-secret-at-least-32-characters-long-for-hs256'
  ]);
  if (knownJwtExamples.has(env.JWT_ACCESS_SECRET)) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['JWT_ACCESS_SECRET'],
      message: 'JWT_ACCESS_SECRET must not use a known example value in production'
    });
  }
  if (env.JWT_ACCESS_SECRET_PREVIOUS && knownJwtExamples.has(env.JWT_ACCESS_SECRET_PREVIOUS)) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['JWT_ACCESS_SECRET_PREVIOUS'],
      message: 'JWT_ACCESS_SECRET_PREVIOUS must not use a known example value in production'
    });
  }

  const knownOtpExamples = new Set([
    'local-dev-otp-hmac-secret-at-least-32-chars-long',
    'test-otp-secret-at-least-32-characters-long'
  ]);
  if (knownOtpExamples.has(env.OTP_HMAC_SECRET)) {
    context.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['OTP_HMAC_SECRET'],
      message: 'OTP_HMAC_SECRET must not use a known example value in production'
    });
  }

  // These public repository defaults must not be used as production credentials. Check all
  // configured connections, including optional maintenance/migration URLs.
  const knownDatabaseExamples = new Set(
    ['app', 'migrator', 'maintenance', 'postgres'].map((role) => `${role}_local_pass`)
  );
  for (const name of [
    'DATABASE_URL',
    'DATABASE_MIGRATION_URL',
    'DATABASE_MAINTENANCE_URL'
  ] as const) {
    const value = env[name];
    if (!value) continue;
    let url: URL;
    let password: string;
    let username: string;
    try {
      url = new URL(value);
      password = decodeURIComponent(url.password);
      username = decodeURIComponent(url.username);
    } catch {
      context.addIssue({
        code: z.ZodIssueCode.custom,
        path: [name],
        message: 'Invalid PostgreSQL connection configuration'
      });
      continue;
    }
    if (!['postgres:', 'postgresql:'].includes(url.protocol)) {
      context.addIssue({
        code: z.ZodIssueCode.custom,
        path: [name],
        message: 'A PostgreSQL connection URL is required'
      });
    }
    if (
      [password, ...url.searchParams.getAll('password')].some((candidate) =>
        knownDatabaseExamples.has(candidate)
      )
    ) {
      context.addIssue({
        code: z.ZodIssueCode.custom,
        path: [name],
        message: 'Known development database passwords must not be used in production'
      });
    }
    // node-postgres query parameters can override URI userinfo (last value wins).
    const effectiveUser = url.searchParams.getAll('user').at(-1) || username;
    if (name === 'DATABASE_URL' && effectiveUser !== 'lifestyle_app') {
      context.addIssue({
        code: z.ZodIssueCode.custom,
        path: [name],
        message: 'DATABASE_URL must use lifestyle_app in production'
      });
    }
    // Query parameters override the ssl/user/host configuration above in
    // node-postgres (?sslmode=disable silently turns TLS off even with
    // DATABASE_SSL=true; ?host= redirects the connection). In production
    // only application_name and TLS-strengthening sslmode values may
    // ride in the query string (managed providers such as Neon append
    // ?sslmode=require&channel_binding=require by default).
    for (const [param, value] of url.searchParams.entries()) {
      const allowed =
        param === 'application_name' ||
        param === 'channel_binding' ||
        (param === 'sslmode' && ['require', 'verify-ca', 'verify-full'].includes(value));
      if (!allowed) {
        context.addIssue({
          code: z.ZodIssueCode.custom,
          path: [name],
          message: `Database URL query parameter "${param}" is not allowed in production`
        });
        break;
      }
    }
  }
});

export type Env = z.infer<typeof envSchema>;

let parsedEnv: Env | null = null;

/**
 * Validates environment variables and returns typed configuration object.
 * Fails fast with process exit if configuration is invalid.
 */
export function validateEnv(customSource?: Record<string, string | undefined>): Env {
  const source = customSource ?? process.env;
  const result = envSchema.safeParse(source);

  if (!result.success) {
    const issues = result.error.issues
      .map((issue) => `  - ${issue.path.join('.')}: ${issue.message}`)
      .join('\n');
    const errorMessage = `🚨 Fatal: Environment configuration validation failed:\n${issues}`;

    if (source.NODE_ENV === 'test' || customSource !== undefined) {
      throw new Error(errorMessage);
    } else {
      console.error(errorMessage);
      process.exit(1);
    }
  }

  parsedEnv = result.data;

  // Verification gate without real SMTP: production already failed
  // validation above; development/test keep running (Mailpit capture is
  // the local workflow) but say plainly that no mail reaches users.
  const smtpProblem = emailVerificationSmtpProblem(parsedEnv);
  if (smtpProblem && parsedEnv.NODE_ENV !== 'production') {
    console.warn(
      `⚠️  REQUIRE_EMAIL_VERIFICATION=true but ${smtpProblem}. ` +
        'This is only acceptable for local development; production startup will refuse this configuration.'
    );
  }

  // AUD-16: behind a reverse proxy every IP-keyed rate limit collapses to the
  // proxy address unless the proxy hop count is trusted. Warn (not fail) in
  // production so operators notice before rate limits become useless.
  if (parsedEnv.NODE_ENV === 'production' && parsedEnv.TRUST_PROXY_HOPS === 0) {
    console.warn(
      '⚠️  AUD-16: TRUST_PROXY_HOPS is 0 in production. If the API runs behind ' +
        'a reverse proxy, every IP-keyed rate limit will use the proxy address. ' +
        'Set TRUST_PROXY_HOPS to the number of proxy hops (e.g. 1 for a single proxy).'
    );
  }

  return parsedEnv;
}

export function getEnv(): Env {
  if (!parsedEnv) {
    return validateEnv();
  }
  return parsedEnv;
}
