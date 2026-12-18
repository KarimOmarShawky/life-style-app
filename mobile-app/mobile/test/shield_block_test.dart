import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lifestyle_mobile/features/focus_shield/focus_shield_models.dart';
import 'package:lifestyle_mobile/features/focus_shield/focus_shield_platform.dart';
import 'package:lifestyle_mobile/features/focus_shield/focus_shield_provider.dart';
import 'package:lifestyle_mobile/features/focus_shield/focus_shield_screen.dart';

class _NoInstalledAppsPlatform extends FakeFocusShieldPlatform {
  @override
  Future<Map<String, dynamic>> invoke(String method,
      [Map<String, Object?> arguments = const {}]) async {
    if (method == 'getInstalledApps') {
      calls.add(method);
      return {'schemaVersion': 1, 'apps': <Object>[]};
    }
    return super.invoke(method, arguments);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('empty selection is seeded from installed default distracting apps', () {
    final seeded = seedBlockedPackages(
        const {}, ['com.whatsapp', 'com.facebook.katana', 'com.example.other']);
    expect(seeded, {'com.whatsapp', 'com.facebook.katana'});
  });

  test('non-empty user selection is respected exactly', () {
    expect(seedBlockedPackages({'com.example.mine'}, ['com.whatsapp']),
        {'com.example.mine'});
  });

  test('seeding with no defaults installed stays empty', () {
    expect(seedBlockedPackages(const {}, ['com.example.other']), isEmpty);
  });

  test('session survives reboot only while its end is in the future', () {
    expect(shieldSessionSurvivesReboot(2000, 1000), isTrue);
    expect(shieldSessionSurvivesReboot(1000, 1000), isFalse);
    expect(shieldSessionSurvivesReboot(999, 1000), isFalse);
  });

  test('wall-clock shift within a boot neither ends nor extends shield', () {
    // +3 minutes on the wall clock, 60s of monotonic time left: still 60s.
    expect(
        shieldRemainingMs(
            sameBoot: true,
            elapsedNowMs: 40000,
            elapsedEndMs: 100000,
            wallNowMs: 280000,
            wallEndMs: 100000,
            durationMs: 60000),
        60000);
    // Clock set backwards cannot extend past the monotonic end either.
    expect(
        shieldRemainingMs(
            sameBoot: true,
            elapsedNowMs: 99999,
            elapsedEndMs: 100000,
            wallNowMs: 0,
            wallEndMs: 100000,
            durationMs: 60000),
        1);
    expect(
        shieldRemainingMs(
            sameBoot: true,
            elapsedNowMs: 100000,
            elapsedEndMs: 100000,
            wallNowMs: 0,
            wallEndMs: 100000,
            durationMs: 60000),
        0);
  });

  test('after reboot wall end decides, capped at original duration', () {
    expect(
        shieldRemainingMs(
            sameBoot: false,
            elapsedNowMs: 5000,
            elapsedEndMs: 100000,
            wallNowMs: 70000,
            wallEndMs: 100000,
            durationMs: 60000),
        30000);
    expect(
        shieldRemainingMs(
            sameBoot: false,
            elapsedNowMs: 5000,
            elapsedEndMs: 100000,
            wallNowMs: 0,
            wallEndMs: 100000,
            durationMs: 60000),
        60000);
    expect(
        shieldRemainingMs(
            sameBoot: false,
            elapsedNowMs: 5000,
            elapsedEndMs: 100000,
            wallNowMs: 100000,
            wallEndMs: 100000,
            durationMs: 60000),
        0);
  });

  test('beginTimer seeds defaults and starts shield blocking them', () async {
    SharedPreferences.setMockInitialValues({});
    final fake = FakeFocusShieldPlatform();
    final container = ProviderContainer(overrides: [
      focusAccountIdProvider.overrideWithValue('seed-test'),
      focusShieldPlatformProvider.overrideWithValue(fake),
    ]);
    addTearDown(container.dispose);
    addTearDown(fake.dispose);
    await container.read(focusShieldProvider.future);
    final controller = container.read(focusShieldProvider.notifier);
    await controller.setEnabled(true);
    await controller.beginTimer(id: 's1', taskTitle: 'Study', seconds: 3600);
    final data = container.read(focusShieldProvider).requireValue;
    expect(data.shield.active, isTrue);
    expect(data.blockedPackages, containsAll(defaultBlockedPackages));
    await controller.finishTimer(completed: false);
  });

  test('beginTimer refuses a shield that would block nothing', () async {
    SharedPreferences.setMockInitialValues({});
    final fake = _NoInstalledAppsPlatform();
    final container = ProviderContainer(overrides: [
      focusAccountIdProvider.overrideWithValue('empty-test'),
      focusShieldPlatformProvider.overrideWithValue(fake),
    ]);
    addTearDown(container.dispose);
    addTearDown(fake.dispose);
    await container.read(focusShieldProvider.future);
    final controller = container.read(focusShieldProvider.notifier);
    await controller.setEnabled(true);
    await controller.beginTimer(id: 's2', taskTitle: 'Study', seconds: 3600);
    final data = container.read(focusShieldProvider).requireValue;
    expect(data.shield.active, isFalse);
    expect(fake.calls, isNot(contains('startShield')));
    expect(data.platformError, contains('No blocked apps selected'));
    await controller.finishTimer(completed: false);
  });

  testWidgets('block message has no end-session option', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final fake = FakeFocusShieldPlatform();
    final container = ProviderContainer(overrides: [
      focusAccountIdProvider.overrideWithValue('block-dialog-test'),
      focusShieldPlatformProvider.overrideWithValue(fake),
    ]);
    try {
      await container.read(focusShieldProvider.future);
      final controller = container.read(focusShieldProvider.notifier);
      await controller.setEnabled(true);
      await controller.beginTimer(
          id: 'block-session', taskTitle: 'Study', seconds: 3600);
      await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: FocusShieldScreen())));
      await tester.pumpAndSettle();
      fake.controller.add({
        'schemaVersion': 1,
        'type': 'intercept',
        'sessionId': 'block-session',
        'packageName': 'com.facebook.katana',
        'active': true,
        'blockedAttemptsCount': 1,
        'manualBypassesCount': 0,
        'endTimestampMs':
            DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
      });
      await tester.pumpAndSettle();
      expect(find.text('You are in focus time'), findsOneWidget);
      expect(find.text('Back to focus'), findsOneWidget);
      // The only dialog action is back-to-focus: no end/cancel option.
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.byType(FilledButton)),
          findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text('End shield now')),
          findsNothing);
      await tester.tap(find.text('Back to focus'));
      await tester.pumpAndSettle();
      expect(find.text('You are in focus time'), findsNothing);
      await controller.finishTimer(completed: false);
    } finally {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await fake.dispose();
    }
  });

  testWidgets('native overlay intercept does not duplicate Flutter dialog',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final fake = FakeFocusShieldPlatform();
    final container = ProviderContainer(overrides: [
      focusAccountIdProvider.overrideWithValue('overlay-dialog-test'),
      focusShieldPlatformProvider.overrideWithValue(fake),
    ]);
    try {
      await container.read(focusShieldProvider.future);
      final controller = container.read(focusShieldProvider.notifier);
      await controller.setEnabled(true);
      await controller.beginTimer(
          id: 'overlay-session', taskTitle: 'Study', seconds: 3600);
      await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: FocusShieldScreen())));
      await tester.pumpAndSettle();
      fake.controller.add({
        'schemaVersion': 1,
        'type': 'intercept',
        'sessionId': 'overlay-session',
        'packageName': 'com.facebook.katana',
        'overlayShown': true,
        'active': true,
        'blockedAttemptsCount': 1,
        'manualBypassesCount': 0,
        'endTimestampMs':
            DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
      });
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(
          container
              .read(focusShieldProvider)
              .requireValue
              .lastInterceptOverlayShown,
          isTrue);
      await controller.finishTimer(completed: false);
    } finally {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await fake.dispose();
    }
  });

  testWidgets('retained fallback intercept shows when screen is built later',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final fake = FakeFocusShieldPlatform();
    final container = ProviderContainer(overrides: [
      focusAccountIdProvider.overrideWithValue('retained-dialog-test'),
      focusShieldPlatformProvider.overrideWithValue(fake),
    ]);
    try {
      await container.read(focusShieldProvider.future);
      final controller = container.read(focusShieldProvider.notifier);
      await controller.setEnabled(true);
      await controller.beginTimer(
          id: 'retained-session', taskTitle: 'Study', seconds: 3600);
      fake.controller.add({
        'schemaVersion': 1,
        'type': 'intercept',
        'sessionId': 'retained-session',
        'packageName': 'com.facebook.katana',
        'overlayShown': false,
        'active': true,
        'blockedAttemptsCount': 1,
        'manualBypassesCount': 0,
        'endTimestampMs':
            DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
      });
      await tester.pump();
      await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: FocusShieldScreen())));
      await tester.pumpAndSettle();
      expect(find.text('You are in focus time'), findsOneWidget);
      expect(find.text('Back to focus'), findsOneWidget);
      await tester.tap(find.text('Back to focus'));
      await tester.pumpAndSettle();
      await controller.finishTimer(completed: false);
    } finally {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await fake.dispose();
    }
  });

  test('navigateFocus event is retained as a navigation request', () async {
    SharedPreferences.setMockInitialValues({});
    final fake = FakeFocusShieldPlatform();
    final container = ProviderContainer(overrides: [
      focusAccountIdProvider.overrideWithValue('navigate-focus-test'),
      focusShieldPlatformProvider.overrideWithValue(fake),
    ]);
    addTearDown(container.dispose);
    addTearDown(fake.dispose);
    await container.read(focusShieldProvider.future);
    fake.controller.add({'schemaVersion': 1, 'type': 'navigateFocus'});
    await Future<void>.delayed(Duration.zero);
    expect(
        container
            .read(focusShieldProvider)
            .requireValue
            .focusNavigationRequests,
        1);
  });
}
