import { afterEach, describe, expect, it, vi } from 'vitest';
import { validateEnv } from '../../src/config/env.js';
import {
  GmailApiEmailSender,
  SmtpEmailSender,
  createEmailSender,
  type GmailApiConfig
} from '../../src/infrastructure/external/email-sender.js';

const baseTestEnv: NodeJS.ProcessEnv = {
  NODE_ENV: 'test',
  DATABASE_URL: 'postgresql://lifestyle_app@localhost:5432/lifestyle_test',
  REDIS_URL: 'redis://localhost:6379',
  JWT_ACCESS_SECRET: 'Xk9$mQ2!vR7#zL4&pW8@nB3^cF6*dH1s',
  OTP_HMAC_SECRET: 'Qw7!eR4@tY9#uI2$oP5%aS8^dF3&gH6j'
};

const baseProdEnv: NodeJS.ProcessEnv = {
  ...baseTestEnv,
  NODE_ENV: 'production',
  DATABASE_URL: 'postgresql://lifestyle_app@db.example.com:5432/lifestyle',
  DATABASE_SSL: 'true',
  REDIS_URL: 'redis://:Str0ng-Redis-pass-42@redis.example.com:6379'
};

const gmailEnvCreds: NodeJS.ProcessEnv = {
  EMAIL_PROVIDER: 'gmail',
  EMAIL_FROM: 'sender@example.com',
  GMAIL_CLIENT_ID: 'example-oauth-client-id',
  GMAIL_CLIENT_SECRET: 'example-oauth-client-secret',
  GMAIL_REFRESH_TOKEN: 'example-oauth-refresh-token'
};

const gmailConfig: GmailApiConfig = {
  from: 'sender@example.com',
  clientId: 'example-oauth-client-id',
  clientSecret: 'example-oauth-client-secret',
  refreshToken: 'example-oauth-refresh-token'
};

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' }
  });
}

function decodeRawMime(requestBody: string): { headers: Record<string, string>; body: string } {
  const parsed = JSON.parse(requestBody) as { raw: string };
  const mime = Buffer.from(parsed.raw, 'base64url').toString('utf8');
  const [headerBlock, encodedBody = ''] = mime.split('\r\n\r\n');
  const headers: Record<string, string> = {};
  for (const line of (headerBlock ?? '').split('\r\n')) {
    const idx = line.indexOf(': ');
    if (idx > 0) headers[line.slice(0, idx)] = line.slice(idx + 2);
  }
  const body = Buffer.from(encodedBody.replace(/\r\n/g, ''), 'base64').toString('utf8');
  return { headers, body };
}

afterEach(() => {
  validateEnv(baseTestEnv);
});

describe('env: EMAIL_PROVIDER=gmail validation and factory', () => {
  it('defaults to smtp and rejects unknown providers', () => {
    expect(validateEnv(baseTestEnv).EMAIL_PROVIDER).toBe('smtp');
    expect(() => validateEnv({ ...baseTestEnv, EMAIL_PROVIDER: 'resend' })).toThrow(
      /EMAIL_PROVIDER/
    );
  });

  it('requires all three Gmail OAuth variables when EMAIL_PROVIDER=gmail', () => {
    for (const missing of ['GMAIL_CLIENT_ID', 'GMAIL_CLIENT_SECRET', 'GMAIL_REFRESH_TOKEN']) {
      const env = { ...baseTestEnv, ...gmailEnvCreds, [missing]: '' };
      expect(() => validateEnv(env), missing).toThrow(/required when EMAIL_PROVIDER=gmail/);
    }
  });

  it('accepts production REQUIRE_EMAIL_VERIFICATION=true with gmail and default localhost SMTP', () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => undefined);
    try {
      const env = validateEnv({
        ...baseProdEnv,
        ...gmailEnvCreds,
        REQUIRE_EMAIL_VERIFICATION: 'true',
        TRUST_PROXY_HOPS: '1'
      });
      expect(env.EMAIL_PROVIDER).toBe('gmail');
      expect(env.REQUIRE_EMAIL_VERIFICATION).toBe(true);
      expect(warn).not.toHaveBeenCalled();
    } finally {
      warn.mockRestore();
    }
  });

  it('does not require SMTP credentials for a leftover EMAIL_HOST when EMAIL_PROVIDER=gmail', () => {
    const env = validateEnv({
      ...baseProdEnv,
      ...gmailEnvCreds,
      EMAIL_HOST: 'smtp.old.example.com',
      EMAIL_USER: '',
      EMAIL_PASSWORD: ''
    });
    expect(env.EMAIL_PROVIDER).toBe('gmail');
  });

  it('selects the matching EmailSender implementation in createEmailSender()', () => {
    validateEnv(baseTestEnv);
    expect(createEmailSender()).toBeInstanceOf(SmtpEmailSender);
    validateEnv({ ...baseTestEnv, ...gmailEnvCreds });
    expect(createEmailSender()).toBeInstanceOf(GmailApiEmailSender);
  });
});

describe('GmailApiEmailSender', () => {
  it('exchanges the refresh token, caches it until the margin, and encodes verification/reset/UTF-8 mail', async () => {
    let clockMs = 1_000_000;
    const fetchMock = vi.fn<typeof fetch>();
    fetchMock
      .mockResolvedValueOnce(jsonResponse(200, { access_token: 'tok-1', expires_in: 3600 }))
      .mockResolvedValueOnce(jsonResponse(200, { id: 'msg-1' }))
      .mockResolvedValueOnce(jsonResponse(200, { id: 'msg-2' }))
      .mockResolvedValueOnce(jsonResponse(200, { access_token: 'tok-2', expires_in: 3600 }))
      .mockResolvedValueOnce(jsonResponse(200, { id: 'msg-3' }));

    const sender = new GmailApiEmailSender(gmailConfig, fetchMock, () => clockMs);

    await sender.sendEmailVerificationEmail('user@example.com', 'verify-code-123');
    await sender.sendPasswordResetEmail('user@example.com', '654321');

    // Still inside TTL (3600 - 60 = 3540s), so only 1 token call + 2 send calls.
    expect(fetchMock).toHaveBeenCalledTimes(3);
    const tokenInit = fetchMock.mock.calls[0]?.[1];
    expect(fetchMock.mock.calls[0]?.[0]).toBe('https://oauth2.googleapis.com/token');
    expect(tokenInit?.redirect).toBe('error');

    const firstSendBody = String(fetchMock.mock.calls[1]?.[1]?.body ?? '');
    const verifyMsg = decodeRawMime(firstSendBody);
    expect(verifyMsg.headers.From).toBe('sender@example.com');
    expect(verifyMsg.headers.To).toBe('user@example.com');
    expect(verifyMsg.headers.Subject).toBe('Verify your Dayshield email address');
    expect(verifyMsg.body).toContain('verify-code-123');

    const secondSendBody = String(fetchMock.mock.calls[2]?.[1]?.body ?? '');
    const resetMsg = decodeRawMime(secondSendBody);
    expect(resetMsg.headers.Subject).toBe('Your Dayshield App Password Reset Code');
    expect(resetMsg.body).toContain('654321');

    // Advance past the 60s refresh margin and send a UTF-8 reminder.
    clockMs += 3_540_000;
    await sender.sendReminderEmail('user@example.com', 'تذكير مهم', 'مرحبا بك في التطبيق');
    expect(fetchMock).toHaveBeenCalledTimes(5);
    const thirdSendInit = fetchMock.mock.calls[4]?.[1];
    expect(thirdSendInit?.headers).toMatchObject({ Authorization: 'Bearer tok-2' });
    const reminderMsg = decodeRawMime(String(thirdSendInit?.body ?? ''));
    expect(reminderMsg.headers.Subject).toMatch(/^=\?UTF-8\?B\?.*\?=$/);
    expect(reminderMsg.body).toBe('مرحبا بك في التطبيق');
  });

  it('retries once with a fresh access token on HTTP 401', async () => {
    const fetchMock = vi.fn<typeof fetch>();
    fetchMock
      .mockResolvedValueOnce(jsonResponse(200, { access_token: 'stale-tok', expires_in: 3600 }))
      .mockResolvedValueOnce(jsonResponse(401, { error: 'invalid_token' }))
      .mockResolvedValueOnce(jsonResponse(200, { access_token: 'fresh-tok', expires_in: 3600 }))
      .mockResolvedValueOnce(jsonResponse(200, { id: 'msg-ok' }));

    const sender = new GmailApiEmailSender(gmailConfig, fetchMock);
    await sender.sendPasswordResetEmail('user@example.com', '111222');

    expect(fetchMock).toHaveBeenCalledTimes(4);
    expect(fetchMock.mock.calls[3]?.[1]?.headers).toMatchObject({
      Authorization: 'Bearer fresh-tok'
    });
  });

  it('rejects CRLF/NUL header injection without calling fetch', async () => {
    const fetchMock = vi.fn<typeof fetch>();
    const sender = new GmailApiEmailSender(gmailConfig, fetchMock);

    await expect(
      sender.sendReminderEmail('user@example.com\r\nBcc: evil@example.com', 'hi', 'body')
    ).rejects.toThrow('EMAIL_DELIVERY_FAILED');
    await expect(
      sender.sendReminderEmail('user@example.com', 'hi\nBcc: evil@example.com', 'body')
    ).rejects.toThrow('EMAIL_DELIVERY_FAILED');
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('masks provider errors and secrets behind EMAIL_DELIVERY_FAILED', async () => {
    const tokenFail = vi
      .fn<typeof fetch>()
      .mockResolvedValueOnce(jsonResponse(400, { error_description: 'secret-leak-detail' }));
    await expect(
      new GmailApiEmailSender(gmailConfig, tokenFail).sendPasswordResetEmail('u@example.com', '1')
    ).rejects.toThrow(/^EMAIL_DELIVERY_FAILED$/);

    const sendFail = vi
      .fn<typeof fetch>()
      .mockResolvedValueOnce(jsonResponse(200, { access_token: 'tok', expires_in: 3600 }))
      .mockResolvedValueOnce(jsonResponse(500, { error: 'upstream-secret-detail' }));
    await expect(
      new GmailApiEmailSender(gmailConfig, sendFail).sendPasswordResetEmail('u@example.com', '1')
    ).rejects.toThrow(/^EMAIL_DELIVERY_FAILED$/);
  });
});
