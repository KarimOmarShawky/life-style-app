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
 *  - Queue fairness (R3-L5): callers pass a fairness key (IP+account for
 *    login, IP for register/reset, user id for change-password). One key
 *    may hold only a slice of the queue, a reserve slice stays available
 *    to keys with nothing in flight, and freed slots go to the waiter
 *    whose key has the fewest active jobs — so one source's storm sheds
 *    itself instead of locking everyone else out. Keys are hashed before
 *    use; raw emails/IPs are not retained.
 */

import { createHash, randomBytes } from 'node:crypto';
import bcrypt from 'bcrypt';
import { getEnv } from '../../config/env.js';
import { AppError } from '../errors/app-error.js';

export interface PasswordHasher {
  /** `fairnessKey` groups queue admission (R3-L5); omit for shared bucket. */
  hash(password: string, fairnessKey?: string): Promise<string>;
  verify(password: string, hash: string, fairnessKey?: string): Promise<boolean>;
  dummyVerify(fairnessKey?: string): Promise<boolean>;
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
  private readonly waiters: Array<{ key: string; resolve: () => void }> = [];
  private readonly activeByKey = new Map<string, number>();
  private readonly queuedByKey = new Map<string, number>();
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

  public async hash(password: string, fairnessKey?: string): Promise<string> {
    if (Buffer.byteLength(password, 'utf8') > BCRYPT_MAX_PASSWORD_BYTES) {
      throw AppError.validation([
        { field: 'password', message: 'Password must not exceed 72 bytes' }
      ]);
    }
    return this.run(() => bcrypt.hash(password, this.rounds), fairnessKey);
  }

  public async verify(password: string, hash: string, fairnessKey?: string): Promise<boolean> {
    // Never let bcrypt compare a truncated prefix: an over-long candidate
    // cannot be the password that was set (see header). Spend the same
    // bounded work as a normal verify so length is not a timing oracle.
    if (Buffer.byteLength(password, 'utf8') > BCRYPT_MAX_PASSWORD_BYTES) {
      await this.dummyVerify(fairnessKey);
      return false;
    }
    try {
      return await this.run(() => bcrypt.compare(password, hash), fairnessKey);
    } catch (err) {
      if (err instanceof AppError) throw err; // AUTH_BUSY backpressure
      return false;
    }
  }

  public async dummyVerify(fairnessKey?: string): Promise<boolean> {
    try {
      const dummyHash = await this.dummyHash();
      await this.run(
        () => bcrypt.compare('dummy-password-for-timing-similarity', dummyHash),
        fairnessKey
      );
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
    this.dummyHashPromise ??= this.run(
      () => bcrypt.hash(randomBytes(32).toString('base64url'), this.rounds),
      'dummy-hash-generation'
    );
    return this.dummyHashPromise;
  }

  private static fairnessBucket(fairnessKey?: string): string {
    if (!fairnessKey) return 'shared';
    return createHash('sha256').update(fairnessKey, 'utf8').digest('hex').slice(0, 16);
  }

  private bump(map: Map<string, number>, key: string, delta: number): void {
    const next = (map.get(key) ?? 0) + delta;
    if (next <= 0) map.delete(key);
    else map.set(key, next);
  }

  /**
   * Semaphore with a bounded, fair waiting queue (R3-L5). Admission is
   * decided synchronously so a burst cannot slip past the bound between
   * awaits. When all slots are busy:
   *  - one fairness key may queue at most ceil(maxQueue/8) jobs (min 1),
   *  - the last quarter of the queue is reserved for keys with nothing
   *    active or queued, so a storm from keys already in flight sheds
   *    itself before it can lock out a fresh legitimate login,
   *  - a freed slot goes to the waiter whose key has the fewest active
   *    jobs (oldest first on ties), not strictly FIFO.
   */
  private async run<T>(work: () => Promise<T>, fairnessKey?: string): Promise<T> {
    const key = BcryptPasswordHasher.fairnessBucket(fairnessKey);
    if (this.active >= this.maxConcurrent) {
      const queuedForKey = this.queuedByKey.get(key) ?? 0;
      const activeForKey = this.activeByKey.get(key) ?? 0;
      const perKeyQueueCap = Math.max(1, Math.ceil(this.maxQueue / 8));
      // No reserve on tiny queues: it would shed the only waiter slot.
      const reserve = this.maxQueue >= 8 ? Math.ceil(this.maxQueue / 4) : 0;
      const busy = (): AppError =>
        new AppError({
          httpStatus: 503,
          code: 'AUTH_BUSY',
          safeMessage: 'Authentication is busy right now. Please try again shortly.'
        });
      if (this.waiters.length >= this.maxQueue) throw busy();
      if (queuedForKey >= perKeyQueueCap) throw busy();
      if (this.waiters.length >= this.maxQueue - reserve && activeForKey + queuedForKey > 0) {
        throw busy();
      }
      this.bump(this.queuedByKey, key, 1);
      try {
        // Slot is transferred by the finishing job; `active` is unchanged
        // and the finishing job accounts the active-by-key transfer.
        await new Promise<void>((resolve) => this.waiters.push({ key, resolve }));
      } finally {
        this.bump(this.queuedByKey, key, -1);
      }
    } else {
      this.active += 1;
      this.bump(this.activeByKey, key, 1);
    }
    try {
      return await work();
    } finally {
      this.bump(this.activeByKey, key, -1);
      if (this.waiters.length > 0) {
        // Score by jobs in flight for the key (active + queued): the
        // finishing job already left `active`, so active alone would tie
        // its own key's next waiter with a fresh key's waiter.
        const score = (key: string): number =>
          (this.activeByKey.get(key) ?? 0) + (this.queuedByKey.get(key) ?? 0);
        let best = 0;
        for (let i = 1; i < this.waiters.length; i += 1) {
          if (score(this.waiters[i]!.key) < score(this.waiters[best]!.key)) best = i;
        }
        const [next] = this.waiters.splice(best, 1);
        this.bump(this.activeByKey, next!.key, 1);
        next!.resolve(); // hand the slot over; `active` stays the same
      } else {
        this.active -= 1;
      }
    }
  }
}
