import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifestyle_mobile/data/notification_owner_guard.dart';
import 'package:lifestyle_mobile/data/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel =
      MethodChannel('dexterous.com/flutter/local_notifications');
  final calls = <MethodCall>[];

  setUp(() async {
    tz_data.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Africa/Cairo'));
    calls.clear();
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    await NotificationService.setCurrentOwner('account-a');
  });

  tearDown(() async {
    await NotificationService.setCurrentOwner(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('snooze reuses the already-namespaced OS id (no double namespace)',
      () async {
    final owner = NotificationService.currentOwner!;
    final osId = namespacedNotificationId(owner.account, 4242);
    await NotificationService.instance.handleNotificationAction(
      NotificationResponse(
        notificationResponseType:
            NotificationResponseType.selectedNotificationAction,
        actionId: 'snooze_alarm',
        id: osId,
        payload: encodeOwnerPayload(owner),
      ),
    );
    final scheduled = calls.where((c) => c.method == 'zonedSchedule').toList();
    expect(scheduled, hasLength(1));
    final args = scheduled.single.arguments as Map<Object?, Object?>;
    expect(args['id'], osId);
    expect(args['id'],
        isNot(namespacedNotificationId(owner.account, osId)));
  });

  test('stale-account alarm is neither cancelled nor snoozed', () async {
    const stale = NotificationOwner(account: 'account-a', generation: 999);
    await NotificationService.instance.handleNotificationAction(
      NotificationResponse(
        notificationResponseType:
            NotificationResponseType.selectedNotificationAction,
        actionId: 'snooze_alarm',
        id: 123,
        payload: encodeOwnerPayload(stale),
      ),
    );
    expect(calls, isEmpty);
  });
}
