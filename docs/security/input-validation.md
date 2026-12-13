# Input Validation & Injection Prevention

> **Specification Reference:** Section 16.4 & ADR-007

## 1. Zod as Single Source of Validation Truth

Every API endpoint defines strict Zod schemas for:
* `params`: URL path parameters (e.g. UUID verification)
* `query`: URL query string parameters (filtering, pagination cursor, limit)
* `body`: Request payload

### Validation Rules
* **Strict Objects:** All schemas invoke `.strict()` to reject mass-assignment of unknown fields (such as client-supplied `userId`, `role`, or `createdAt`).
* **Trimming:** String inputs are automatically trimmed.
* **Length Bounds:** Explicit minimum and maximum lengths on text fields prevent application-layer memory exhaustion.
* **Money String Formatting:** Monetary values are validated using regex strings (`/^-?\d+(\.\d{1,4})?$/`) and rejected if non-numeric or exceeding four decimal places.

---

## 2. SQL Injection Prevention

* **Typed Query Building:** All SQL queries are constructed using Kysely. Kysely parameterizes all dynamic inputs into PostgreSQL positional placeholders (`$1`, `$2`).
* **Ban on Unsanitized Raw SQL:** Use of `sql.raw` with direct variable interpolation is strictly prohibited by coding standards and ESLint rules.
* **Sort & Filter Whitelisting:** Column names for sorting and filtering map through explicit internal TypeScript enums and never use user-supplied strings directly.

---

## 3. Strict vs strip-unknown decision (R3-L10, 2026-12-13)

**Decision: keep `.strict()` (reject unknown fields with 400). Do not
switch to stripping unknown fields.**

Reasoning:

* The app has never been released, so there are no old clients in the
  wild sending extra fields; the version-skew breakage the audit flagged
  does not exist yet, and client and server ship from the same repo.
* Rejecting surfaces client bugs (typos, stale payload shapes) during
  development instead of silently ignoring them, and keeps the
  mass-assignment guarantee explicit: a client-supplied `userId`,
  `role`, or `emailVerified` is an error, never quietly dropped while
  the rest of the request succeeds.
* Stripping would only be the safer choice once a released client must
  keep working against a newer server. Revisit before the first public
  release: either (a) keep strict and version the API for breaking
  payload changes, or (b) move read-mostly endpoints to strip-unknown
  while keeping strict on auth/money/account endpoints. Until that
  decision, new fields must be added to the schema in the same change
  that starts sending them.
