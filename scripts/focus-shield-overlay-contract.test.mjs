import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const kotlinBase =
  'mobile-app/mobile/android/app/src/main/kotlin/com/example/lifestyle_mobile/';
const service = readFileSync(
  kotlinBase + 'FocusShieldAccessibilityService.kt',
  'utf8',
);
const manifest = readFileSync(
  'mobile-app/mobile/android/app/src/main/AndroidManifest.xml',
  'utf8',
);
const provider = readFileSync(
  'mobile-app/mobile/lib/features/focus_shield/focus_shield_provider.dart',
  'utf8',
);
const screen = readFileSync(
  'mobile-app/mobile/lib/features/focus_shield/focus_shield_screen.dart',
  'utf8',
);
const app = readFileSync('mobile-app/mobile/lib/app.dart', 'utf8');

test('block message uses Accessibility overlay without SYSTEM_ALERT_WINDOW', () => {
  assert.match(service, /TYPE_ACCESSIBILITY_OVERLAY/);
  assert.match(service, /showBlockOverlay\(packageName, currentId, state\)/);
  assert.doesNotMatch(manifest, /SYSTEM_ALERT_WINDOW/);
});

test('overlay has one Back to focus action and no end-session action', () => {
  assert.match(service, /returnToFocusFromOverlay\(\)/);
  assert.match(service, /"Back to focus"/);
  assert.doesNotMatch(service, /End shield|End session|stop\("manual"\)/);
});

test('overlay is single, dismissed on safe surfaces and session loss', () => {
  assert.match(service, /if \(blockOverlay != null\)/);
  assert.match(service, /safePackagesForOverlay\(\)/);
  assert.match(service, /isKeyguardLocked\(\)/);
  assert.match(service, /override fun onUnbind[\s\S]*dismissBlockOverlay\(\)/);
  assert.match(service, /override fun onDestroy\(\) \{\s*dismissBlockOverlay\(\)/);
});

test('Flutter fallback is retained and suppressed after native overlay', () => {
  assert.match(provider, /lastInterceptOverlayShown/);
  assert.match(provider, /event\['overlayShown'\] == true/);
  assert.match(screen, /_maybeShowBlockDialog\(retainedData\)/);
  assert.match(screen, /data\.lastInterceptOverlayShown/);
});

test('navigateFocus is consumed by the app navigator', () => {
  assert.match(provider, /event\['type'\] == 'navigateFocus'/);
  assert.match(provider, /focusNavigationRequests/);
  assert.match(app, /navigatorKey: _navigatorKey/);
  assert.match(app, /pushNamed\('\/focus'\)/);
});
