/**
 * src/core/security/password-hasher.ts
 *
 * Implements Section 8.4: Password policy and secure bcrypt hashing.
 * Includes dummy comparison for timing attack mitigation on unknown user logins.
 *
 * Hardening (security audit, auth scope):
 *  - bcrypt silently truncates inputs past 72 bytes, so a password of
 *    "<victim's 72 bytes><anything>" would verify. Hashing rejects >72-byte
 *    passwords and verification refuses them outright instead of comparing
 *    the truncated prefix. (Registration/change/reset already cap at 72
 *    bytes, so no legitimately set password is affected.)
 *  - The dummy hash is generated at the configured cost, not a fixed cost
 *    12, so unknown-email vs wrong-password timing stays equal when
 *    BCRYPT_COST is not the default (enumeration oracle, B-10).
 *  - Bounded concurrency + bounded queue (login backpressure): bcrypt runs
 *    on the libuv thread pool; an unbounded login storm queues without
 *    limit and stalls unrelated work. Excess attempts fail fast with
 *    503 AUTH_BUSY so load is shed, not absorbed.
 */

import { randomBytes } from 'node:crypto';
import bcrypt from 'bcrypt';
import { getEnv } from '../../config/env.js';
import { AppError } from '../errors/app-error.js';

export interface PasswordHasher {
  hash(password: string): Promise<string>;
  verify(password: string, hash: string): Promise<boolean>;
  dummyVerify(): Promise<boolean>;
  /** Optional: true when a stored hash was made below the configured cost. */
  needsRehash?(hash: string): boolean;
}

export const BCRYPT_MAX_PASSWORD_BYTES = 72;

export interface BcryptHasherOptions {
  maxConcurrent?: number;
  maxQueue?: number;
}

export class BcryptPasswordHasher implements PasswordHasher {
  private readonly rounds: number;
  private readonly maxConcurrent: number;
  private readonly maxQueue: number;
  private active = 0;
  private readonly waiters: Array<() => void> = [];
  private dummyHashPromise: Promise<string> | null = null;

  constructor(rounds?: number, options: BcryptHasherOptions = {}) {
    const env = rounds === undefined ? getEnv() : null;
    this.rounds = rounds ?? env!.BCRYPT_COST;
    this.maxConcurrent = options.maxConcurrent ?? env?.BCRYPT_MAX_CONCURRENT ?? 4;
    this.maxQueue = options.maxQueue ?? env?.BCRYPT_MAX_QUEUE ?? 32;
    if (!Number.isInteger(this.maxConcurrent) || this.maxConcurrent < 1) {
      throw new Error('Invalid bcrypt concurrency bound');
    }
    if (!Number.isInteger(this.maxQueue) || this.maxQueue < 0) {
      throw new Error('Invalid bcrypt queue bound');
    }
  }

  public async hash(password: string): Promise<string> {
    if (Buffer.byteLength(password, 'utf8') > BCRYPT_MAX_PASSWORD_BYTES) {
      throw AppError.validation([
        { field: 'password', message: 'Password must not exceed 72 bytes' }
      ]);
    }
    return this.run(() => bcrypt.hash(password, this.rounds));
  }

  public async verify(password: string, hash: string): Promise<boolean> {
    // Never let bcrypt compare a truncated prefix: an over-long candidate
    // cannot be the password that was set (see header). Spend the same
    // bounded work as a normal verify so length is not a timing oracle.
    if (Buffer.byteLength(password, 'utf8') > BCRYPT_MAX_PASSWORD_BYTES) {
      await this.dummyVerify();
      return false;
    }
    try {
      return await this.run(() => bcrypt.compare(password, hash));
    } catch (err) {
      if (err instanceof AppError) throw err; // AUTH_BUSY backpressure
      return false;
    }
  }

  public async dummyVerify(): Promise<boolean> {
    try {
      const dummyHash = await this.dummyHash();
      await this.run(() => bcrypt.compare('dummy-password-for-timing-similarity', dummyHash));
    } catch (err) {
      if (err instanceof AppError) throw err;
      // Ignored: a failed dummy compare must look like a failed login.
    }
    return false;
  }

  public needsRehash(hash: string): boolean {
    const match = /^\$2[aby]\$(\d{2})\$/.exec(hash);
    if (!match) return false;
    return Number(match[1]) < this.rounds;
  }

  /** Dummy hash at the configured cost, generated once (B-10). */
  private dummyHash(): Promise<string> {
    this.dummyHashPromise ??= this.run(() =>
      bcrypt.hash(randomBytes(32).toString('base64url'), this.rounds)
    );
    return this.dummyHashPromise;
  }

  /**
   * Semaphore with a bounded waiting queue. Admission is decided
   * synchronously so a burst cannot slip past the bound between awaits;
   * a finishing job hands its slot directly to the oldest waiter.
   */
  private async run<T>(work: () => Promise<T>): Promise<T> {
    if (this.active >= this.maxConcurrent) {
      if (this.waiters.length >= this.maxQueue) {
        throw new AppError({
          httpStatus: 503,
          code: 'AUTH_BUSY',
          safeMessage: 'Authentication is busy right now. Please try again shortly.'
        });
      }
      // Slot is transferred by the finishing job; do not increment again.
      await new Promise<void>((resolve) => this.waiters.push(resolve));
    } else {
      this.active += 1;
    }
    try {
      return await work();
    } finally {
      const next = this.waiters.shift();
      if (next) {
        next(); // hand the slot over; `active` stays the same
      } else {
        this.active -= 1;
      }
    }
  }
}
