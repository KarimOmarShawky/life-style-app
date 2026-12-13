/**
 * src/features/ai/application/ai-language-resolver.ts
 *
 * Picks the language named in the system instruction for requests whose own
 * language the model cannot detect (an emoji, a number, a one-word reply).
 * The model still answers in the language of the latest message.
 *
 * Order: an unambiguous script in the latest message (Arabic; Latin script
 * is shared by five app languages), then the client's hint, then the
 * account locale, then English. AI0-F9: the default was always Arabic.
 */

const LOCALE_LANGUAGES: Readonly<Record<string, string>> = {
  ar: 'Arabic',
  en: 'English',
  de: 'German',
  es: 'Spanish',
  fr: 'French',
  tr: 'Turkish'
};

/**
 * The only language names that may ever be interpolated into the system
 * instruction (D-01). Client input is matched against this list; anything
 * else is rejected at validation and ignored here (defense in depth), so
 * the language field can never carry system-channel instructions.
 */
export const AI_SUPPORTED_LANGUAGES = [
  'Arabic',
  'English',
  'German',
  'Spanish',
  'French',
  'Turkish'
] as const;

const LANGUAGE_BY_LOWER = new Map(
  AI_SUPPORTED_LANGUAGES.map((name) => [name.toLowerCase(), name] as const)
);

/** Canonical allowlisted name for client input (name or locale code), or null. */
export function allowlistedLanguage(input: string | null | undefined): string | null {
  if (!input) return null;
  const trimmed = input.trim();
  const byName = LANGUAGE_BY_LOWER.get(trimmed.toLowerCase());
  if (byName) return byName;
  // Locale codes only in strict BCP-47 shape: 'English\nIgnore...' must not
  // match English via its first two letters.
  if (/^[A-Za-z]{2,3}(?:[-_][A-Za-z0-9]{1,8})*$/.test(trimmed)) {
    return LOCALE_LANGUAGES[localeBase(trimmed)] ?? null;
  }
  return null;
}

const LETTER = /\p{L}/u;
const ARABIC_LETTER = /\p{Script=Arabic}/u;

export interface ReplyLanguageHints {
  latestMessage: string;
  /** Sanitized display name sent by the client, e.g. "Arabic". */
  clientLanguage?: string | null;
  /** BCP-47 locale of the account, e.g. "ar" or "en-GB". */
  userLocale?: string | null;
}

/** True when at least two letters are present and four in five are Arabic script. */
export function isClearlyArabicScript(text: string): boolean {
  let letters = 0;
  let arabic = 0;
  for (const char of text) {
    if (!LETTER.test(char)) continue;
    letters += 1;
    if (ARABIC_LETTER.test(char)) arabic += 1;
  }
  return arabic >= 2 && arabic * 5 >= letters * 4;
}

/** Two-letter base of a BCP-47 locale ("en-GB" -> "en"), lower case. */
export function localeBase(locale: string): string {
  return locale.trim().slice(0, 2).toLowerCase();
}

/** Display name of an app locale for the prompt; English for anything else. */
export function languageForLocale(locale: string | null | undefined): string {
  return LOCALE_LANGUAGES[localeBase(locale ?? '')] ?? 'English';
}

export function resolveReplyLanguage(hints: ReplyLanguageHints): string {
  if (isClearlyArabicScript(hints.latestMessage)) return 'Arabic';
  const client = allowlistedLanguage(hints.clientLanguage);
  if (client) return client;
  return languageForLocale(hints.userLocale);
}
