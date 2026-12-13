/**
 * src/features/ai/ai.controller.ts
 *
 * HTTP adapter for the AI assistant proxy:
 *   POST /api/v1/ai/chat        -> { reply }
 *   POST /api/v1/ai/chat/stream -> text/event-stream, one { text } JSON
 *                                  payload per event, terminated by [DONE]
 */

import type { Request, Response, NextFunction } from 'express';
import { AppError } from '../../core/errors/app-error.js';
import type { AuthenticatedUserContext } from '../../core/security/session-validator.js';
import { AiService, mapAiProviderError, validateAiChatBody } from './ai.service.js';
import type { AiStreamGuard } from './ai.routes.js';
import { SseStream } from './sse.js';

export class AiController {
  constructor(
    private readonly aiService: AiService,
    private readonly streamGuard?: AiStreamGuard
  ) {}

  public chat = async (req: Request, res: Response, next: NextFunction): Promise<void> => {
    try {
      const user = this.requireUser(req);
      const input = validateAiChatBody(req.body);
      const result = await this.aiService.chat(input, { userLocale: user.locale });
      res.status(200).json(result);
    } catch (err) {
      // Provider failure before any output: daily quota is refunded (R3-M2).
      if (!(err instanceof AppError)) {
        res.locals.aiProviderFailed = true;
        await res.locals.aiRefundDaily?.();
      }
      next(err instanceof AppError ? err : mapAiProviderError(err));
    }
  };

  public chatStream = async (req: Request, res: Response, next: NextFunction): Promise<void> => {
    const abort = new AbortController();
    const sse = new SseStream(req, res, this.streamGuard);
    let sentText = false;
    try {
      const user = this.requireUser(req);
      const input = validateAiChatBody(req.body);

      // Abort the upstream provider call as soon as the client goes away.
      req.on('close', () => abort.abort());

      sse.start();
      for await (const chunk of this.aiService.chatStream(input, {
        signal: abort.signal,
        userLocale: user.locale
      })) {
        // Session revoked / consent withdrawn mid-stream: stop sending.
        if (!(await sse.stillAllowed(abort.signal))) {
          abort.abort();
          break;
        }
        sentText = true;
        await sse.writeJson({ text: chunk });
      }
      if (!abort.signal.aborted) {
        await sse.writeDone();
      }
      sse.end();
    } catch (err) {
      if (abort.signal.aborted) {
        sse.end();
        return;
      }
      if (!sentText && !(err instanceof AppError)) {
        res.locals.aiProviderFailed = true;
        await res.locals.aiRefundDaily?.();
      }
      if (res.headersSent) {
        mapAiProviderError(err); // logs the failure kind only, never content
        await sse.writeJson({ error: 'stream_failed' });
        sse.end();
        return;
      }
      next(err instanceof AppError ? err : mapAiProviderError(err));
    }
  };

  private requireUser(req: Request): AuthenticatedUserContext {
    if (!req.user) {
      throw AppError.unauthenticated('Authentication required', 'UNAUTHENTICATED');
    }
    return req.user;
  }
}
