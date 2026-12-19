/** Email delivery acknowledges only an accepted recipient; secrets stay in memory. */
import nodemailer, { type Transporter } from 'nodemailer';
import { getEnv } from '../../config/env.js';

export interface EmailSender {
  sendPasswordResetEmail(to: string, code: string): Promise<void>;
  /** Optional capability: email-verification token delivery. */
  sendEmailVerificationEmail?(to: string, token: string): Promise<void>;
  sendReminderEmail(to: string, subject: string, body: string): Promise<void>;
}

interface EmailMessage {
  subject: string;
  text: string;
}

function buildPasswordResetMessage(code: string): EmailMessage {
  return {
    subject: 'Your Dayshield App Password Reset Code',
    text: `Your 6-digit password reset code is: ${code}\n\nThis code expires 15 minutes after it was first generated; a resent code does not extend that window.\nIf you did not request this reset, please ignore this email.`
  };
}

function buildEmailVerificationMessage(token: string): EmailMessage {
  // The token is the proof of mailbox ownership. No link is built here:
  // the deep-link/landing UX is a product decision; the app accepts the
  // token directly until then.
  return {
    subject: 'Verify your Dayshield email address',
    text: `Your Dayshield email verification token is: ${token}\n\nThis token expires in 24 hours and can be used once. If you did not create a Dayshield account, please ignore this email.`
  };
}

/** EMAIL_SECURE resolution: 'auto' keeps implicit TLS on port 465 only. */
export function resolveEmailSecure(setting: 'auto' | 'true' | 'false', port: number): boolean {
  if (setting === 'true') return true;
  if (setting === 'false') return false;
  return port === 465;
}

export class SmtpEmailSender implements EmailSender {
  private readonly transport: Transporter;
  private readonly from: string;

  constructor(transport?: Transporter) {
    const env = getEnv();
    this.from = env.EMAIL_FROM;
    this.transport =
      transport ??
      nodemailer.createTransport({
        host: env.EMAIL_HOST,
        port: env.EMAIL_PORT,
        secure: resolveEmailSecure(env.EMAIL_SECURE, env.EMAIL_PORT),
        // STARTTLS upgrade is required in production when implicit TLS
        // is off; with secure on the connection is already TLS.
        requireTLS:
          env.NODE_ENV === 'production' && !resolveEmailSecure(env.EMAIL_SECURE, env.EMAIL_PORT),
        auth: env.EMAIL_USER ? { user: env.EMAIL_USER, pass: env.EMAIL_PASSWORD } : undefined,
        tls: { rejectUnauthorized: true, minVersion: 'TLSv1.2' },
        connectionTimeout: 5000,
        greetingTimeout: 5000,
        socketTimeout: 10000,
        logger: false,
        debug: false
      });
  }

  public async sendPasswordResetEmail(to: string, code: string): Promise<void> {
    const message = buildPasswordResetMessage(code);
    await this.sendRaw(to, message.subject, message.text);
  }

  public async sendEmailVerificationEmail(to: string, token: string): Promise<void> {
    const message = buildEmailVerificationMessage(token);
    await this.sendRaw(to, message.subject, message.text);
  }

  public async sendReminderEmail(to: string, subject: string, body: string): Promise<void> {
    await this.sendRaw(to, subject, body);
  }

  private async sendRaw(to: string, subject: string, text: string): Promise<void> {
    try {
      const result = await this.transport.sendMail({ from: this.from, to, subject, text });
      if (!result.accepted?.length || result.rejected?.length) throw new Error('Rejected');
    } catch {
      // Provider exceptions can contain SMTP commands/addresses. Never propagate them.
      throw new Error('EMAIL_DELIVERY_FAILED');
    }
  }
}

export interface GmailApiConfig {
  from: string;
  clientId: string;
  clientSecret: string;
  refreshToken: string;
}

const GMAIL_TOKEN_URL = 'https://oauth2.googleapis.com/token';
const GMAIL_SEND_URL = 'https://gmail.googleapis.com/gmail/v1/users/me/messages/send';
const GMAIL_REQUEST_TIMEOUT_MS = 10_000;
const TOKEN_REFRESH_MARGIN_SECONDS = 60;
const HEADER_CONTROL_CHARS = /[\r\n\0]/;
const PRINTABLE_ASCII = /^[\x20-\x7E]*$/;

function assertSafeHeaderValue(value: string): string {
  if (!value || HEADER_CONTROL_CHARS.test(value)) {
    throw new Error('Invalid header');
  }
  return value;
}

function encodeSubjectHeader(subject: string): string {
  if (HEADER_CONTROL_CHARS.test(subject)) {
    throw new Error('Invalid subject');
  }
  if (PRINTABLE_ASCII.test(subject)) {
    return subject;
  }
  return `=?UTF-8?B?${Buffer.from(subject, 'utf8').toString('base64')}?=`;
}

function encodeBase64Lines(input: string): string {
  const encoded = Buffer.from(input, 'utf8').toString('base64');
  return encoded.replace(/.{1,76}/g, '$&\r\n').replace(/\r\n$/, '');
}

function encodeGmailRawMessage(from: string, to: string, subject: string, text: string): string {
  const safeFrom = assertSafeHeaderValue(from);
  const safeTo = assertSafeHeaderValue(to);
  const safeSubject = encodeSubjectHeader(subject);
  const mime = [
    `From: ${safeFrom}`,
    `To: ${safeTo}`,
    `Subject: ${safeSubject}`,
    'MIME-Version: 1.0',
    'Content-Type: text/plain; charset="UTF-8"',
    'Content-Transfer-Encoding: base64',
    '',
    encodeBase64Lines(text)
  ].join('\r\n');
  return Buffer.from(mime, 'utf8').toString('base64url');
}

/**
 * Sends transactional email over the Gmail REST API (HTTPS port 443) using an
 * OAuth2 refresh token. Intended for hosts that block outbound SMTP ports.
 */
export class GmailApiEmailSender implements EmailSender {
  private readonly config: GmailApiConfig;
  private readonly fetchImpl: typeof fetch;
  private readonly now: () => number;
  private cachedToken: { token: string; expiresAtMs: number } | null = null;
  private pendingToken: Promise<string> | null = null;

  constructor(
    config?: GmailApiConfig,
    fetchImpl: typeof fetch = fetch,
    now: () => number = () => Date.now()
  ) {
    if (config) {
      this.config = config;
    } else {
      const env = getEnv();
      this.config = {
        from: env.EMAIL_FROM,
        clientId: env.GMAIL_CLIENT_ID,
        clientSecret: env.GMAIL_CLIENT_SECRET,
        refreshToken: env.GMAIL_REFRESH_TOKEN
      };
    }
    this.fetchImpl = fetchImpl;
    this.now = now;
  }

  public async sendPasswordResetEmail(to: string, code: string): Promise<void> {
    const message = buildPasswordResetMessage(code);
    await this.sendRaw(to, message.subject, message.text);
  }

  public async sendEmailVerificationEmail(to: string, token: string): Promise<void> {
    const message = buildEmailVerificationMessage(token);
    await this.sendRaw(to, message.subject, message.text);
  }

  public async sendReminderEmail(to: string, subject: string, body: string): Promise<void> {
    await this.sendRaw(to, subject, body);
  }

  private async getAccessToken(forceRefresh = false): Promise<string> {
    if (!forceRefresh && this.cachedToken && this.now() < this.cachedToken.expiresAtMs) {
      return this.cachedToken.token;
    }
    if (forceRefresh) {
      this.cachedToken = null;
    }
    this.pendingToken ??= this.exchangeRefreshToken().finally(() => {
      this.pendingToken = null;
    });
    return this.pendingToken;
  }

  private async exchangeRefreshToken(): Promise<string> {
    const body = new URLSearchParams({
      client_id: this.config.clientId,
      client_secret: this.config.clientSecret,
      refresh_token: this.config.refreshToken,
      grant_type: 'refresh_token'
    });
    const response = await this.fetchImpl(GMAIL_TOKEN_URL, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: body.toString(),
      redirect: 'error',
      signal: AbortSignal.timeout(GMAIL_REQUEST_TIMEOUT_MS)
    });
    if (!response.ok) {
      throw new Error('Token refresh failed');
    }
    const payload = (await response.json()) as {
      access_token?: unknown;
      expires_in?: unknown;
    };
    if (typeof payload.access_token !== 'string' || !payload.access_token) {
      throw new Error('Missing access token');
    }
    const expiresInSeconds =
      typeof payload.expires_in === 'number' && Number.isFinite(payload.expires_in)
        ? payload.expires_in
        : 3600;
    const ttlMs = Math.max(0, expiresInSeconds - TOKEN_REFRESH_MARGIN_SECONDS) * 1000;
    this.cachedToken = {
      token: payload.access_token,
      expiresAtMs: this.now() + ttlMs
    };
    return payload.access_token;
  }

  private async postMessage(accessToken: string, raw: string): Promise<Response> {
    return this.fetchImpl(GMAIL_SEND_URL, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${accessToken}`,
        'Content-Type': 'application/json'
      },
      body: JSON.stringify({ raw }),
      redirect: 'error',
      signal: AbortSignal.timeout(GMAIL_REQUEST_TIMEOUT_MS)
    });
  }

  private async sendRaw(to: string, subject: string, text: string): Promise<void> {
    try {
      const raw = encodeGmailRawMessage(this.config.from, to, subject, text);
      let accessToken = await this.getAccessToken();
      let response = await this.postMessage(accessToken, raw);
      if (response.status === 401) {
        accessToken = await this.getAccessToken(true);
        response = await this.postMessage(accessToken, raw);
      }
      if (!response.ok) {
        throw new Error('Send failed');
      }
    } catch {
      // Provider exceptions can contain OAuth tokens or addresses. Never propagate them.
      throw new Error('EMAIL_DELIVERY_FAILED');
    }
  }
}

export function createEmailSender(): EmailSender {
  if (getEnv().EMAIL_PROVIDER === 'gmail') {
    return new GmailApiEmailSender();
  }
  return new SmtpEmailSender();
}
