/**
 * Shared Server-Sent Events plumbing for the AI stream endpoints (B-13):
 *  - `Cache-Control: no-store, private` (streams carry personal replies);
 *  - drain-aware writes so a slow consumer cannot buffer unboundedly;
 *  - heartbeat comments so proxies do not cut idle streams;
 *  - periodic session/consent re-checks: revoking the session or
 *    withdrawing AI consent mid-stream stops further chunks instead of
 *    streaming to completion on the start-of-request check alone.
 */
import type { Request, Response } from 'express';
import type { AiStreamGuard } from './ai.routes.js';

export const SSE_RECHECK_INTERVAL_MS = 2000;
export const SSE_HEARTBEAT_MS = 15000;

export class SseStream {
  private lastCheckAt = 0;
  private heartbeat: ReturnType<typeof setInterval> | null = null;

  constructor(
    private readonly req: Request,
    private readonly res: Response,
    private readonly guard?: AiStreamGuard
  ) {}

  public start(): void {
    this.res.status(200);
    this.res.setHeader('Content-Type', 'text/event-stream');
    this.res.setHeader('Cache-Control', 'no-store, private');
    this.res.setHeader('Connection', 'keep-alive');
    this.res.flushHeaders();
    this.lastCheckAt = Date.now();
    this.heartbeat = setInterval(() => {
      if (!this.res.writableEnded) this.res.write(': heartbeat\n\n');
    }, SSE_HEARTBEAT_MS);
    this.heartbeat.unref?.();
  }

  /**
   * True while the stream may continue. The guard (session liveness +
   * consent/age) is re-run at most every SSE_RECHECK_INTERVAL_MS.
   */
  public async stillAllowed(signal: AbortSignal): Promise<boolean> {
    if (signal.aborted || this.res.writableEnded) return false;
    if (!this.guard) return true;
    const now = Date.now();
    if (now - this.lastCheckAt < SSE_RECHECK_INTERVAL_MS) return true;
    this.lastCheckAt = now;
    return this.guard(this.req);
  }

  /** Write one JSON event, waiting for drain when the socket is full. */
  public async writeJson(payload: unknown): Promise<void> {
    if (this.res.writableEnded) return;
    const flushed = this.res.write(`data: ${JSON.stringify(payload)}\n\n`);
    if (!flushed) {
      await new Promise<void>((resolve) => {
        const done = (): void => {
          this.res.off('drain', done);
          this.res.off('close', done);
          resolve();
        };
        this.res.on('drain', done);
        this.res.on('close', done);
      });
    }
  }

  public async writeDone(): Promise<void> {
    if (!this.res.writableEnded) this.res.write('data: [DONE]\n\n');
  }

  public end(): void {
    if (this.heartbeat) clearInterval(this.heartbeat);
    this.heartbeat = null;
    if (!this.res.writableEnded) this.res.end();
  }
}
