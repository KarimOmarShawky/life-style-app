import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/notification_owner_guard.dart';
import 'package:lifestyle_mobile/data/notification_policy.dart';
import 'package:lifestyle_mobile/data/notification_scheduler.dart';
import 'package:lifestyle_mobile/data/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

class _FakeSink implements NotificationSink {
  final Map<int, String> scheduled = {};

  @override
  Future<void> showReminderAt({
    required int id,
    required ReminderKind kind,
    required String title,
    required String body,
    required DateTime at,
  }) async {
    scheduled[id] = title;
  }

  @override
  Future<void> showAlarmAt({
    required int id,
    required String title,
    required String body,
    required DateTime at,
  }) async {
    scheduled[id] = title;
  }

  @override
  Future<void> showSummaryAt({
    required int id,
    required int count,
    required DateTime at,
  }) async {
    scheduled[id] = 'summary:$count';
  }

  @override
  Future<void> cancelNotification(int id) async {
    scheduled.remove(id);
  }
}

/// Integration tests: account switching on one phone.
///
/// These prove the Dart-side isolation logic (owner tags, plan store,
/// generations). They do not prove Android OS behaviour: a scheduled
/// alarm already handed to the OS/plugin can only be removed by
/// cancellation (cancelAll on sign-out), which needs a real device
/// to verify end to end.
void main() {
  setUpAll(tzdata.initializeTimeZones);

  final now = DateTime.utc(2026, 11, 11, 6);
  late _FakeSink sink;
  late NotificationScheduler scheduler;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await NotificationService.setCurrentOwner(null);
    sink = _FakeSink();
    scheduler = NotificationScheduler(sink: sink, clock: () => now);
  });

  tearDown(() async {
    await NotificationService.setCurrentOwner(null);
  });

  Future<void> remind(int id, String title) {
    return scheduler.schedule(
      id: id,
      kind: ReminderKind.task,
      tier: NotificationTier.normal,
      title: title,
      body: 'body',
      at: now.add(const Duration(hours: 2)),
    );
  }

  test('A -> B: B never re-plans or sees A reminders', () async {
    await NotificationService.setCurrentOwner('a');
    await remind(1, 'A reminder');
    expect(sink.scheduled.values, contains('A reminder'));

    // Sign out A (plan cleared by auth), sign in B.
    await scheduler.clear();
    sink.scheduled.clear();
    await NotificationService.setCurrentOwner(null);
    await NotificationService.setCurrentOwner('b');

    await remind(1, 'B reminder');
    expect(sink.scheduled.values, contains('B reminder'));
    expect(sink.scheduled.values, isNot(contains('A reminder')));
  });

  test('A plan left behind by a failed sign-out is dropped under B', () async {
    await NotificationService.setCurrentOwner('a');
    await remind(7, 'A secret reminder');
    sink.scheduled.clear();

    // Sign-out cleanup failed: plan store still holds A's entry.
    // B signs in; any scheduler operation must drop A's plan
    // instead of re-planning it under B.
    await NotificationService.setCurrentOwner('b');
    await scheduler.applyPreferences(
      const NotificationPreferences(
        quietStartMinute: 23 * 60,
        quietEndMinute: 6 * 60,
      ),
      'Africa/Cairo',
    );
    expect(sink.scheduled.values, isNot(contains('A secret reminder')));

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(NotificationScheduler.storageKey) ?? '';
    expect(raw, isNot(contains('A secret reminder')));
  });

  test('A -> B -> A: first A session tag is rejected, new one works', () async {
    await NotificationService.setCurrentOwner('a');
    final firstA = NotificationService.currentOwner!;
    final firstPayload = encodeOwnerPayload(firstA);

    await NotificationService.setCurrentOwner(null);
    await NotificationService.setCurrentOwner('b');
    expect(ownerPayloadAllows(firstPayload, NotificationService.currentOwner),
        isFalse);

    await NotificationService.setCurrentOwner(null);
    await NotificationService.setCurrentOwner('a');
    final secondA = NotificationService.currentOwner!;
    expect(secondA.generation, greaterThan(firstA.generation));
    expect(ownerPayloadAllows(firstPayload, secondA), isFalse);
    expect(ownerPayloadAllows(encodeOwnerPayload(secondA), secondA), isTrue);
  });

  test('generation only increases and survives owner reload', () async {
    await NotificationService.setCurrentOwner('a');
    final first = NotificationService.currentOwner!;
    await NotificationService.setCurrentOwner(null);
    await NotificationService.setCurrentOwner('a');
    final second = NotificationService.currentOwner!;
    expect(second.generation, first.generation + 1);

    // Background isolate / cold start reload sees the same owner.
    final reloaded = await NotificationService.loadCurrentOwner();
    expect(reloaded, second);
  });

  test('same account re-login without sign-out keeps generation', () async {
    await NotificationService.setCurrentOwner('a');
    final first = NotificationService.currentOwner!;
    await NotificationService.setCurrentOwner('a');
    expect(NotificationService.currentOwner, first);
  });

  test('signed out: no owner, payloads fail closed', () async {
    await NotificationService.setCurrentOwner('a');
    final payload = encodeOwnerPayload(NotificationService.currentOwner!);
    await NotificationService.setCurrentOwner(null);
    expect(NotificationService.currentOwner, isNull);
    expect(
        ownerPayloadAllows(payload, NotificationService.currentOwner), isFalse);
    expect(await NotificationService.loadCurrentOwner(), isNull);
  });
}
