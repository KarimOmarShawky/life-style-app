# Security Policy

## Reporting a vulnerability

Please report security issues privately to the repository owner
(@KarimOmarShawky) — do not open a public issue with exploit details,
credentials, or personal data. Include: affected component
(backend / mobile / CI), version or commit, reproduction steps, and impact.

We aim to acknowledge reports within 7 days.

## Supported versions

Only the latest `main` is supported. There are no maintained release
branches yet.

## Ground rules for contributors

- Never commit credentials or signing material. `.gitignore` covers
  keystores, `key.properties`, `.env*`, `*.pem`, `google-services.json`,
  service-account JSON and `.npmrc` — do not force-add them.
- Enable the pre-commit guard once per clone:
  `git config core.hooksPath .githooks`
  The hook is a local convenience only: it is opt-in per clone and
  `--no-verify` bypasses it. The real gate is CI secret scanning.
- GitHub Actions must be pinned by full commit SHA (Dependabot keeps
  them current). Workflow changes require owner review (CODEOWNERS).
- Android release signing keys live only in CI secrets / the owner's
  machine. If a key is ever exposed, treat it as compromised and rotate
  it (see the rotation runbook in
  `docs/security/dependency-and-secret-hygiene.md` §3) — deleting the
  file from git is not enough. The app has never been released, so the
  historical key in git history signed no user release: generate a
  fresh upload key before the first Play upload and keep it outside
  the repo; no history rewrite is planned.
