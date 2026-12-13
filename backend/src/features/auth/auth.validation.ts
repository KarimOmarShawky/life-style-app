import { currencySchema, timezoneSchema } from '../../core/security/profile-validation.js';
/**
 * src/features/auth/auth.validation.ts
 *
 * Implements Section 8.4 & 14.2: Zod validation schemas for Authentication.
 * Enforces strict object parsing, 10-72 byte password policy, and common password denylist.
 */

import { z } from 'zod';

const COMMON_PASSWORDS = new Set([
  'password123',
  '1234567890',
  'qwertyuiop',
  'lifestyle123',
  'admin12345',
  'welcome123',
  'password1234',
  'changeme123'
]);

// Reusable password schema conforming to Section 8.4:
// Minimum 10 characters, maximum 72 bytes (UTF-8), non-blank, common password check.
export const passwordSchema = z
  .string()
  .refine((value) => value.trim().length > 0, 'Password must not be blank')
  .pipe(z.string().min(10, { message: 'Password must be at least 10 characters long' }))
  .refine((val) => Buffer.byteLength(val, 'utf8') <= 72, {
    message: 'Password must not exceed 72 bytes'
  })
  .refine((val) => !COMMON_PASSWORDS.has(val.toLowerCase()), {
    message: 'Password is too common; please select a stronger password'
  });

// Every email field is capped at the RFC 5321 maximum (254). Uncapped login /
// forgot / reset emails became 90 KB rate-limit keys and Redis entries (B-05).
export const emailSchema = z
  .string()
  .max(254, { message: 'Email must not exceed 254 characters' })
  .email({ message: 'A valid email address is required' })
  .transform((val) => val.trim().toLowerCase());

// A login / current-password candidate can never legitimately exceed the
// 72-byte cap enforced when the password was set; longer candidates are
// rejected instead of letting bcrypt compare only the first 72 bytes.
export const candidatePasswordSchema = z
  .string()
  .min(1, { message: 'Password is required' })
  .refine((val) => Buffer.byteLength(val, 'utf8') <= 72, {
    message: 'Password must not exceed 72 bytes'
  });

export const deviceSchema = z
  .object({
    platform: z.enum(['ios', 'android', 'unknown']),
    name: z.string().max(100).optional(),
    deviceName: z.string().max(100).optional(),
    appVersion: z.string().max(32).optional()
  })
  .transform((val) => ({
    platform: val.platform,
    name: val.name ?? val.deviceName,
    appVersion: val.appVersion
  }));

export const registerSchema = z
  .object({
    email: emailSchema,
    password: passwordSchema,
    displayName: z
      .string()
      .trim()
      .min(1, { message: 'Display name cannot be blank' })
      .max(100, { message: 'Display name must not exceed 100 characters' }),
    timezone: timezoneSchema.default('UTC'),
    defaultCurrency: currencySchema.default('USD'),
    locale: z.string().max(16).default('en'),
    device: deviceSchema.optional()
  })
  .strict()
  .refine((data) => data.password !== data.email, {
    path: ['password'],
    message: 'Password must not match email address'
  });

export type RegisterInput = z.infer<typeof registerSchema>;

export const loginSchema = z
  .object({
    email: emailSchema,
    password: candidatePasswordSchema,
    device: deviceSchema.optional()
  })
  .strict();

export type LoginInput = z.infer<typeof loginSchema>;

export const refreshSchema = z
  .object({
    refreshToken: z.string().regex(/^[A-Za-z0-9_-]{43}$/, {
      message: 'Refresh token must be a 43-character base64url string'
    })
  })
  .strict();

export type RefreshInput = z.infer<typeof refreshSchema>;

export const logoutSchema = z
  .object({
    refreshToken: z.string().max(512).optional()
  })
  .strict();

export type LogoutInput = z.infer<typeof logoutSchema>;

export const forgotPasswordSchema = z
  .object({
    email: emailSchema
  })
  .strict();

export type ForgotPasswordInput = z.infer<typeof forgotPasswordSchema>;

export const resetPasswordSchema = z
  .object({
    email: emailSchema,
    code: z.string().regex(/^\d{6}$/, { message: 'Reset code must be exactly 6 digits' }),
    newPassword: passwordSchema
  })
  .strict()
  .refine((data) => data.newPassword !== data.email, {
    path: ['newPassword'],
    message: 'New password must not match email address'
  });

export type ResetPasswordInput = z.infer<typeof resetPasswordSchema>;

export const changePasswordSchema = z
  .object({
    currentPassword: candidatePasswordSchema,
    newPassword: passwordSchema
  })
  .strict()
  .refine((data) => data.currentPassword !== data.newPassword, {
    path: ['newPassword'],
    message: 'New password must be different from current password'
  });

export type ChangePasswordInput = z.infer<typeof changePasswordSchema>;

// Email verification confirm: the token is 32 random bytes, base64url (43
// chars, same shape as a refresh token). Anything else is rejected before
// any lookup, and the error is the same for unknown/expired tokens.
// `newPassword` is how the email holder claims the account (R3-M3): in
// verification-first mode the password supplied at registration is
// discarded, so confirming sets the real password. Required by the
// service when REQUIRE_EMAIL_VERIFICATION is on; optional (but honoured,
// with session revocation) when it is off.
export const emailVerificationConfirmSchema = z
  .object({
    token: z.string().regex(/^[A-Za-z0-9_-]{43}$/, {
      message: 'Verification token is invalid or expired'
    }),
    newPassword: passwordSchema.optional()
  })
  .strict();

export type EmailVerificationConfirmInput = z.infer<typeof emailVerificationConfirmSchema>;

// Unauthenticated resend (R3-M3): verification-first accounts have no
// session, so the authenticated request endpoint cannot serve them. The
// response is identical whether or not the address has a pending
// account; rate limits bound mail bombing.
export const emailVerificationResendSchema = z
  .object({
    email: emailSchema
  })
  .strict();

export type EmailVerificationResendInput = z.infer<typeof emailVerificationResendSchema>;
