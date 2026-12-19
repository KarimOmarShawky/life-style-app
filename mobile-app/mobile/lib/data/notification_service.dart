import 'dart:developer' as developer;
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:lifestyle_mobile/data/notification_owner_guard.dart';
import 'package:lifestyle_mobile/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

@pragma('vm:entry-point')
void notificationTapBackground(NotificationResponse response) async {
  await NotificationService.instance.handleNotificationAction(response);
}

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _notificationsPlugin =
      FlutterLocalNotificationsPlugin();

  static const String alarmChannelId = 'lifestyle_real_alarm_channel';
  static const String alarmChannelName = 'Dayshield Real Alarms';
  static const String alarmChannelDesc =
      'Continuous loud alarm for tasks, appointments, and schedules';

  static const String normalChannelId = 'lifestyle_general_channel';
  static const String normalChannelName = 'Dayshield Reminders';
  static const String normalChannelDesc =
      'General alerts and notification reminders';

  static const String calendarChannelId =
      'lifestyle_calendar_reminders_channel';
  static const String calendarChannelName = 'Dayshield Calendar Reminders';
  static const String calendarChannelDesc = 'Reminders before calendar events';

  /// Set once the exact-alarm settings page has been opened, so a user who
  /// declined is not sent there again on every save.
  static const String _exactAlarmAskedKey =
      'notifications.exact_alarm_asked.v1';

  static const String _ownerAccountKey = 'notifications.owner.account.v1';
  static const String _ownerGenerationKey = 'notifications.owner.generation.v1';

  /// The account+generation that currently owns notifications on this
  /// device, or null while signed out. Set by the auth controller on
  /// sign-in/restore and cleared on sign-out. Persisted so the
  /// background isolate (notification actions) can verify tags too.
  static NotificationOwner? _currentOwner;
  static NotificationOwner? get currentOwner => _currentOwner;

  /// Records [account] as the notification owner with a fresh,
  /// ever-increasing generation. Signing in again as the same account
  /// without an intervening sign-out keeps the generation, so its
  /// already-scheduled reminders stay valid. Pass null on sign-out.
  ///
  /// The in-memory owner is set synchronously and persistence is
  /// fire-and-forget: auth transitions must never wait on storage.
  static Future<void> setCurrentOwner(String? account) {
    if (account == null) {
      _currentOwner = null;
      _persistOwner();
      return Future<void>.value();
    }
    if (_currentOwner?.account == account) return Future<void>.value();
    final generation = (_generationFloor > (_currentOwner?.generation ?? 0)
            ? _generationFloor
            : (_currentOwner?.generation ?? 0)) +
        1;
    _generationFloor = generation;
    _currentOwner = NotificationOwner(account: account, generation: generation);
    _persistOwner();
    return Future<void>.value();
  }

  static int _generationFloor = 0;

  static void _persistOwner() {
    final owner = _currentOwner;
    () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (owner == null) {
          await prefs.remove(_ownerAccountKey);
        } else {
          await prefs.setInt(_ownerGenerationKey, owner.generation);
          await prefs.setString(_ownerAccountKey, owner.account);
        }
      } catch (_) {
        // Best-effort: the in-memory tag still guards this process,
        // and sign-out cancelAll covers the OS side.
      }
    }();
  }

  /// Reloads the persisted owner (background isolate / cold start)
  /// and seeds the generation floor so generations never repeat
  /// across restarts.
  static Future<NotificationOwner?> loadCurrentOwner() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final account = prefs.getString(_ownerAccountKey);
      final generation = prefs.getInt(_ownerGenerationKey);
      if (generation != null && generation > _generationFloor) {
        _generationFloor = generation;
      }
      _currentOwner = (account == null || generation == null)
          ? null
          : NotificationOwner(account: account, generation: generation);
    } catch (_) {
      // Keep the in-memory owner; unverifiable means fail closed.
    }
    return _currentOwner;
  }

  /// Payload stamped with the current owner, or null when signed out.
  /// Callers must fail closed (drop) when this returns null.
  String? _stampedPayload([String? data]) {
    final owner = _currentOwner;
    if (owner == null) return null;
    return encodeOwnerPayload(owner, data);
  }

  /// OS notification id namespaced by the current account.
  int _namespacedId(int id) {
    final owner = _currentOwner;
    if (owner == null) return id;
    return namespacedNotificationId(owner.account, id);
  }

  bool _isInitialized = false;

  Future<void> init() async {
    if (_isInitialized) return;

    try {
      tz.initializeTimeZones();
      try {
        tz.setLocalLocation(tz.getLocation('Africa/Cairo'));
      } catch (_) {
        tz.setLocalLocation(tz.UTC);
      }

      const androidSettings =
          AndroidInitializationSettings('@drawable/ic_notification');

      const initSettings = InitializationSettings(
        android: androidSettings,
      );

      await _notificationsPlugin.initialize(
        initSettings,
        onDidReceiveNotificationResponse: (response) {
          handleNotificationAction(response);
        },
        onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
      );

      final androidPlugin =
          _notificationsPlugin.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();

      if (androidPlugin != null) {
        // 1. Loud Continuous Alarm Channel
        await androidPlugin.createNotificationChannel(
          const AndroidNotificationChannel(
            alarmChannelId,
            alarmChannelName,
            description: alarmChannelDesc,
            importance: Importance.max,
            playSound: true,
            enableVibration: true,
            audioAttributesUsage: AudioAttributesUsage.alarm,
          ),
        );

        // 2. Normal Notifications Channel
        await androidPlugin.createNotificationChannel(
          const AndroidNotificationChannel(
            normalChannelId,
            normalChannelName,
            description: normalChannelDesc,
            importance: Importance.high,
            playSound: true,
            enableVibration: true,
          ),
        );

        // 3. Calendar reminders (scheduled when an event or its reminders are saved)
        await androidPlugin.createNotificationChannel(
          const AndroidNotificationChannel(
            calendarChannelId,
            calendarChannelName,
            description: calendarChannelDesc,
            importance: Importance.high,
            playSound: true,
            enableVibration: true,
          ),
        );
        // Permissions are requested from user actions only; see
        // requestPermissionsIfNeeded (feature guide P0-F5).
      }

      await loadCurrentOwner();
      _isInitialized = true;
    } catch (e, stack) {
      developer.log(
        'Failed to initialize NotificationService: $e',
        name: 'NotificationService',
        error: e,
        stackTrace: stack,
      );
    }
  }

  /// Asks for notification permission when the user has just done something
  /// that needs it (never at launch and never from background work). The
  /// exact-alarm request opens a system settings page, so it is made only
  /// for a time the user just set, only while that permission is missing,
  /// and at most once per install. Denial is safe: alarms and reminders then
  /// fall back to inexact delivery.
  Future<void> requestPermissionsIfNeeded({bool exactAlarms = false}) async {
    try {
      final androidPlugin =
          _notificationsPlugin.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin == null) return;
      if (await androidPlugin.areNotificationsEnabled() != true) {
        await androidPlugin.requestNotificationsPermission();
      }
      if (exactAlarms &&
          await androidPlugin.canScheduleExactNotifications() == false) {
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getBool(_exactAlarmAskedKey) != true) {
          await prefs.setBool(_exactAlarmAskedKey, true);
          await androidPlugin.requestExactAlarmsPermission();
        }
      }
    } catch (e) {
      developer.log('requestPermissionsIfNeeded failed (${e.runtimeType})',
          name: 'NotificationService');
    }
  }

  /// Copy for notification text built without a BuildContext (alarm actions
  /// and the background snooze): the device language when the app ships it,
  /// otherwise English.
  static AppLocalizations get _deviceL10n {
    try {
      final locale = WidgetsBinding.instance.platformDispatcher.locale;
      return AppLocalizations(Locale(locale.languageCode));
    } catch (_) {
      return const AppLocalizations(Locale('en'));
    }
  }

  /// Device-language copy for notifications scheduled outside a widget tree.
  static AppLocalizations get deviceL10n => _deviceL10n;

  Future<void> handleNotificationAction(NotificationResponse response) async {
    // Never log the payload: it identifies the owning account.
    developer.log(
      'Notification Action: actionId=${response.actionId}',
      name: 'NotificationService',
    );

    // Owner check BEFORE any cancel (audit C-09): a stale alarm from a
    // previous account must not be dismissed/snoozed under account B.
    // Fail closed: only the exact account+generation that scheduled the
    // alarm may act on it.
    if (response.actionId == 'dismiss_alarm' ||
        response.actionId == 'snooze_alarm') {
      final current = _currentOwner ?? await loadCurrentOwner();
      if (!ownerPayloadAllows(response.payload, current)) return;
      if (response.id == null) return;
      _notificationsPlugin.cancel(response.id!);
      if (response.actionId == 'snooze_alarm') {
        final l10n = _deviceL10n;
        // response.id is ALREADY the account-namespaced OS id. Passing it
        // through scheduleAlarm() namespaced it a second time, so the
        // snoozed alarm could never be cancelled by its original id.
        await _scheduleAlarmWithOsId(
          osId: response.id!,
          title: l10n.snoozeReminderTitle,
          body: l10n.snoozeReminderBody,
          scheduledDateTime: DateTime.now().add(const Duration(minutes: 5)),
        );
      }
      return;
    }
  }

  /// Standard instant notification used by Money, Timer, and General alerts
  Future<void> showInstantNotification({
    required int id,
    required String title,
    required String body,
    String? payload,
  }) async {
    final stamped = _stampedPayload(payload);
    if (stamped == null) return; // Signed out: fail closed.
    try {
      const androidDetails = AndroidNotificationDetails(
        normalChannelId,
        normalChannelName,
        channelDescription: normalChannelDesc,
        importance: Importance.high,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
        visibility: NotificationVisibility.private,
      );

      const details = NotificationDetails(android: androidDetails);
      await _notificationsPlugin.show(_namespacedId(id), title, body, details,
          payload: stamped);
    } catch (e) {
      developer.log('showInstantNotification failed (${e.runtimeType})');
    }
  }

  /// Persistent loud alarm (repeats until Dismiss or Snooze). Only for the
  /// "Critical" tier: a task the user chose to ring as an alarm (G2). The
  /// app does not declare USE_FULL_SCREEN_INTENT, so Android shows it as a
  /// ringing heads-up notification rather than a full-screen alarm.
  Future<void> scheduleAlarm({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledDateTime,
    String? payload,
  }) =>
      _scheduleAlarmWithOsId(
        osId: _namespacedId(id),
        title: title,
        body: body,
        scheduledDateTime: scheduledDateTime,
        payload: payload,
      );

  Future<void> _scheduleAlarmWithOsId({
    required int osId,
    required String title,
    required String body,
    required DateTime scheduledDateTime,
    String? payload,
  }) async {
    final stamped = _stampedPayload(payload);
    if (stamped == null) return; // Signed out: fail closed.
    try {
      final scheduledTz = tz.TZDateTime.from(scheduledDateTime, tz.local);
      final now = tz.TZDateTime.now(tz.local);

      if (scheduledTz.isBefore(now)) {
        developer.log('Scheduled date is in the past, skipping alarm.');
        return;
      }

      final androidDetails = AndroidNotificationDetails(
        alarmChannelId,
        alarmChannelName,
        channelDescription: alarmChannelDesc,
        importance: Importance.max,
        priority: Priority.max,
        playSound: true,
        enableVibration: true,
        audioAttributesUsage: AudioAttributesUsage.alarm,
        category: AndroidNotificationCategory.alarm,
        visibility: NotificationVisibility.private,
        fullScreenIntent: true,
        ongoing: true,
        autoCancel: false,
        additionalFlags:
            Int32List.fromList([4]), // FLAG_INSISTENT: loops continuously
        actions: [
          AndroidNotificationAction(
            'dismiss_alarm',
            _deviceL10n.alarmDismissAction,
            cancelNotification: true,
            showsUserInterface: true,
          ),
          AndroidNotificationAction(
            'snooze_alarm',
            _deviceL10n.alarmSnoozeAction,
            cancelNotification: true,
          ),
        ],
      );

      final details = NotificationDetails(android: androidDetails);

      try {
        await _notificationsPlugin.zonedSchedule(
          osId,
          title,
          body,
          scheduledTz,
          details,
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          payload: stamped,
        );
      } on PlatformException {
        // Exact alarms not permitted (Android 12+): still remind, inexactly.
        await _notificationsPlugin.zonedSchedule(
          osId,
          title,
          body,
          scheduledTz,
          details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          payload: stamped,
        );
      }
      developer.log('Persistent Alarm scheduled', name: 'NotificationService');
    } catch (e) {
      developer.log('scheduleAlarm failed (${e.runtimeType})');
    }
  }

  /// Schedules one calendar reminder notification. Times that have passed are skipped.
  /// Exact delivery needs the exact-alarm permission. When it is missing, the reminder is still
  /// scheduled, just without an exact time.
  Future<void> scheduleCalendarReminder({
    required int id,
    required String title,
    required String body,
    required DateTime when,
  }) async {
    final stamped = _stampedPayload();
    if (stamped == null) return; // Signed out: fail closed.
    try {
      final scheduled = tz.TZDateTime.from(when, tz.local);
      if (scheduled.isBefore(tz.TZDateTime.now(tz.local))) {
        return;
      }

      const androidDetails = AndroidNotificationDetails(
        calendarChannelId,
        calendarChannelName,
        channelDescription: calendarChannelDesc,
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.reminder,
        visibility: NotificationVisibility.private,
      );
      const details = NotificationDetails(android: androidDetails);

      try {
        await _notificationsPlugin.zonedSchedule(
          _namespacedId(id),
          title,
          body,
          scheduled,
          details,
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          payload: stamped,
        );
      } on PlatformException {
        await _notificationsPlugin.zonedSchedule(
          _namespacedId(id),
          title,
          body,
          scheduled,
          details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          payload: stamped,
        );
      }
    } catch (e) {
      developer.log('scheduleCalendarReminder failed (${e.runtimeType})');
    }
  }

  /// A task reminder in the "Normal" tier (feature guide G2): a regular
  /// notification, not an alarm. Callers pass a generic title (P0-F1).
  Future<void> scheduleTaskReminder({
    required int id,
    required String title,
    required String body,
    required DateTime when,
  }) async {
    try {
      const androidDetails = AndroidNotificationDetails(
        normalChannelId,
        normalChannelName,
        channelDescription: normalChannelDesc,
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.reminder,
        visibility: NotificationVisibility.private,
      );
      await _scheduleAt(
        id,
        title,
        body,
        when,
        const NotificationDetails(android: androidDetails),
      );
    } catch (e) {
      developer.log('scheduleTaskReminder failed (${e.runtimeType})');
    }
  }

  /// One summary for the reminders over the daily limit (feature guide G2).
  /// The text is generic and content-free, so it is safe on a lock screen.
  Future<void> scheduleSummary({
    required int id,
    required int count,
    required DateTime when,
  }) async {
    try {
      final l10n = _deviceL10n;
      const androidDetails = AndroidNotificationDetails(
        normalChannelId,
        normalChannelName,
        channelDescription: normalChannelDesc,
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
        category: AndroidNotificationCategory.reminder,
        visibility: NotificationVisibility.private,
      );
      await _scheduleAt(
        id,
        l10n.notificationSummaryTitle,
        l10n.notificationSummaryBody(count),
        when,
        const NotificationDetails(android: androidDetails),
      );
    } catch (e) {
      developer.log('scheduleSummary failed (${e.runtimeType})');
    }
  }

  /// Schedules at [when], inexactly when exact alarms are not permitted.
  /// Times that have passed are skipped.
  Future<void> _scheduleAt(
    int id,
    String title,
    String body,
    DateTime when,
    NotificationDetails details,
  ) async {
    final stamped = _stampedPayload();
    if (stamped == null) return; // Signed out: fail closed.
    final scheduled = tz.TZDateTime.from(when, tz.local);
    if (scheduled.isBefore(tz.TZDateTime.now(tz.local))) return;
    try {
      await _notificationsPlugin.zonedSchedule(
        _namespacedId(id),
        title,
        body,
        scheduled,
        details,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: stamped,
      );
    } on PlatformException {
      await _notificationsPlugin.zonedSchedule(
        _namespacedId(id),
        title,
        body,
        scheduled,
        details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: stamped,
      );
    }
  }

  Future<void> cancelAlarm(int id) async {
    try {
      await _notificationsPlugin.cancel(_namespacedId(id));
      // Also cancel the raw id: notifications scheduled before
      // per-account namespacing still carry it.
      if (_namespacedId(id) != id) await _notificationsPlugin.cancel(id);
    } catch (e) {
      developer.log('cancelAlarm failed (${e.runtimeType})');
    }
  }

  Future<void> cancelAll() async {
    try {
      await _notificationsPlugin.cancelAll();
    } catch (e) {
      developer.log('cancelAll failed (${e.runtimeType})');
    }
  }
}
