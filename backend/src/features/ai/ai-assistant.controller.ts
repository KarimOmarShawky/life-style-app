/**
 * src/features/ai/ai-assistant.controller.ts
 *
 * HTTP adapter for the assistant turn (Hybrid AI AI-2b):
 *   POST /api/v1/ai/assistant/turn        -> { type: 'answer', text, language }
 *                                          | { type: 'unsupported_or_denied', reason }
 *   POST /api/v1/ai/assistant/turn/stream -> text/event-stream: { text } events
 *                                            and [DONE], or one
 *                                            unsupported_or_denied event and [DONE]
 * Never logs the message, the conversation, the context or the reply.
 */
import type { NextFunction, Request, Response } from 'express';
import { ZodError } from 'zod';
import { AppError } from '../../core/errors/app-error.js';
import type { AuthenticatedUserContext } from '../../core/security/session-validator.js';
import {
  isSafetyBlock,
  unsupportedDenial,
  type AiAssistantService
} from './application/ai-assistant.service.js';
import { aiAssistantTurnSchema } from './ai-assistant.validation.js';
import { mapAiProviderError } from './ai.service.js';
import type { AiStreamGuard } from './ai.routes.js';
import { SseStream } from './sse.js';

/** Validation and app errors pass through; provider failures become safe 502/503s. */
function toClientError(err: unknown): unknown {
  return err instanceof AppError || err instanceof ZodError ? err : mapAiProviderError(err);
}

export class AiAssistantController {
  constructor(
    private readonly assistant: AiAssistantService,
    private readonly streamGuard?: AiStreamGuard
  ) {}

  public turn = async (req: Request, res: Response, next: NextFunction): Promise<void> => {
    try {
      const user = this.requireUser(req);
      const body = aiAssistantTurnSchema.parse(req.body);
      res.status(200).json(await this.assistant.turn(user, body));
    } catch (err) {
      // Provider failure before any output (safety blocks return a denial
      // instead and stay charged — the provider call happened): refund
      // the daily quota (R3-M2).
      if (!(err instanceof AppError) && !(err instanceof ZodError)) {
        res.locals.aiProviderFailed = true;
        await res.locals.aiRefundDaily?.();
      }
      next(toClientError(err));
    }
  };

  public turnStream = async (req: Request, res: Response, next: NextFunction): Promise<void> => {
    const abort = new AbortController();
    const sse = new SseStream(req, res, this.streamGuard);
    let sentText = false;
    try {
      const user = this.requireUser(req);
      const body = aiAssistantTurnSchema.parse(req.body);
      req.on('close', () => abort.abort());
      const outcome = await this.assistant.prepare(user, body, abort.signal);

      sse.start();
      if ('denied' in outcome) {
        await sse.writeJson(outcome.denied);
        await sse.writeDone();
        sse.end();
        return;
      }
      for await (const chunk of this.assistant.stream(outcome.prepared)) {
        if (!(await sse.stillAllowed(abort.signal))) {
          abort.abort();
          break;
        }
        sentText = true;
        await sse.writeJson({ text: chunk });
      }
      if (!abort.signal.aborted) await sse.writeDone();
      sse.end();
    } catch (err) {
      if (abort.signal.aborted) {
        sse.end();
        return;
      }
      if (res.headersSent) {
        mapAiProviderError(err); // logs the failure kind only, never content
        if (!sentText && isSafetyBlock(err)) {
          await sse.writeJson(unsupportedDenial);
          await sse.writeDone();
          sse.end();
          return;
        }
        if (!sentText) {
          res.locals.aiProviderFailed = true;
          await res.locals.aiRefundDaily?.();
        }
        await sse.writeJson({ error: 'stream_failed' });
        sse.end();
        return;
      }
      if (!(err instanceof AppError) && !(err instanceof ZodError)) {
        res.locals.aiProviderFailed = true;
        await res.locals.aiRefundDaily?.();
      }
      next(toClientError(err));
    }
  };

  private requireUser(req: Request): AuthenticatedUserContext {
    if (!req.user) {
      throw AppError.unauthenticated('Authentication required', 'UNAUTHENTICATED');
    }
    return req.user;
  }
}
