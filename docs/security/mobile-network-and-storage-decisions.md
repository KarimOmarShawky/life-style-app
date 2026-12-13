# Mobile network & storage security decisions (2026-12 audit fixes)

## Network Security Config / cleartext (C-06)
`android:usesCleartextTraffic="false"` plus
`res/xml/network_security_config.xml` (cleartext off, system trust anchors
only, no user-installed CAs). This governs native/plugin traffic. Dart's
`HttpClient` uses its own bundled Mozilla roots and ignores NSC; release
builds already refuse non-HTTPS API bases and all API calls refuse
redirects.

## Certificate pinning — decision: not yet (C-06, MASVS NETWORK-2)
Pinning is **deferred**, not forgotten:
- NSC pin-sets would not affect Dart traffic at all (common trap); real
  pinning must be Dart-level SPKI pinning with a backup pin.
- There is no stable production API hostname/certificate rotation process
  yet; pinning now risks bricking every install on the first cert rotation.
- Residual risk accepted meanwhile: a publicly-trusted CA mis-issuance or
  domain-validation attack against the API host. User-installed-CA MITM
  already fails (Dart bundled roots + NSC system-only).
- Trigger to revisit: production domain + documented cert rotation; then
  ship SPKI pins (primary + backup) with an expiry/rotation plan and
  fail-closed error copy.

## Token storage (C-07)
`AndroidOptions(resetOnError: true)` is now explicit: keystore corruption
or restore-to-new-device wipes entries and forces re-login instead of
bricking the app. Keys are deliberately **not** user-authentication-bound:
session restore and token refresh must work without a biometric prompt,
including background refresh. Accepted residual: an attacker with the
unlocked device (or root) who can invoke the app's Keystore keys can
decrypt the refresh token. Revisit if a biometric app-lock feature ships —
then bind the refresh-token key to it.

## Focus Shield honesty (C-01/C-02/C-14)
The shield is friction, not OS enforcement: accessibility access can be
revoked, the app can be force-stopped/cleared/uninstalled, and split-screen
/PiP/shade/recents/work-profile surfaces need the device matrix before any
stronger claim. Copy must stay honest ("Access can be revoked; this is not
OS package suspension"); the accessibility description now matches the
no-end-action notification. Within one boot, session expiry is monotonic
(elapsedRealtime) so clock shifts cannot end or extend a session; across a
reboot the persisted wall-clock end decides, capped at the original
duration. Residual: clock set past the end *and then rebooted* expires the
session (indistinguishable from the phone being off past the end).

## Plaintext PII residuals (C-05)
- AI chat history: moved to Keystore-backed secure storage, legacy
  plaintext migrated once and scrubbed, cleared on sign-out.
- Reminder plan / calendar registry / flutter_local_notifications' own
  store still hold reminder titles+bodies in MODE_PRIVATE preferences
  (backup-excluded). The plugin store cannot be encrypted by the app, so
  encrypting only our copy would not remove the plaintext; titles are
  needed to re-arm alarms after reboot. Accepted until a plugin/fork
  supports encrypted storage. Cleared on sign-out.
- Home-screen widget shows top task titles by design (user-visible
  feature); cleared on sign-out. Generic titles are a product decision.

## Permissions (C-12)
Removed: `FOREGROUND_SERVICE` (no foreground service exists),
`ACCESS_NETWORK_STATE` (no connectivity code). Kept pending merged-manifest
verification on a real build: `WAKE_LOCK` (scheduled-notification wakeups),
`MODIFY_AUDIO_SETTINGS` (audioplayers session handling), `VIBRATE`
(notifications; also declared by the notifications plugin). Dead
`AlarmReceiver` removed.

## Root / Play Integrity (C-11)
Not added. Server-side authorization never trusts the client; brittle
root/emulator checks would break legitimate users. Add Play Integrity only
on abuse evidence.

## Deep links (C-08)
Custom scheme `lifestyle://` with a 6-route allowlist, auth-gated, no
query/fragment forwarding, 2048-char cap. Verified https App Links need a
production domain — decision pending that domain.
