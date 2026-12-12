// Instrumented synthetic probe only. Never use in production.
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

void main() { WidgetsFlutterBinding.ensureInitialized(); tz_data.initializeTimeZones(); runApp(const MaterialApp(home: Probe())); }
class Probe extends StatefulWidget { const Probe({super.key}); @override State<Probe> createState() => _ProbeState(); }
class _ProbeState extends State<Probe> {
  final plugin = FlutterLocalNotificationsPlugin();
  static const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  static const detail = NotificationDetails(android: AndroidNotificationDetails('late_probe', 'Synthetic late-operation probe', importance: Importance.high, priority: Priority.high));
  final events = <String>[];
  bool initialized = false, working = false, stopped = false;
  bool prepared = false, holding = false, started = false, heldConfirmed = false, cleaned = false, released = false, scheduleCompleted = false;
  tz.TZDateTime? deadline;
  void log(String message) { if (mounted) setState(() => events.insert(0, '${DateTime.now().toUtc().toIso8601String()} $message')); }
  Future<void> action(String label, Future<void> Function() body) async {
    if (working || stopped) return;
    setState(() => working = true);
    try { await body(); log('$label completed'); }
    catch (_) { stopped = true; log('$label ERROR; STOP; details suppressed'); }
    if (mounted) setState(() => working = false);
  }
  Future<void> init() async {
    await plugin.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
    final android = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android == null || await android.requestNotificationsPermission() != true) throw StateError('permission');
    final probe = await channel.invokeMethod<bool>('probeIsHeld');
    if (probe != false) throw StateError('unexpected held request');
    initialized = true; log('permission granted; instrumentation reachable');
  }
  Future<void> snapshot() async {
    final pending = await plugin.pendingNotificationRequests();
    log('pending count: ${pending.length}');
    try { log('active count: ${(await plugin.getActiveNotifications()).length}'); }
    catch (_) { log('active count unavailable; STOP'); throw StateError('active unavailable'); }
  }
  Future<void> schedule(int id, tz.TZDateTime at) => plugin.zonedSchedule(id, 'Synthetic probe', 'Synthetic reminder', at, detail,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle, uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
  Future<void> prepare() async {
    if (!initialized || prepared) throw StateError('bad state');
    if ((await plugin.pendingNotificationRequests()).isNotEmpty || (await plugin.getActiveNotifications()).isNotEmpty) throw StateError('not clean');
    deadline = tz.TZDateTime.now(tz.UTC).add(const Duration(minutes: 8));
    await schedule(78101, deadline!);
    await plugin.show(78103, 'Synthetic probe', 'Visible synthetic test', detail);
    prepared = true; log('deadline UTC: ${deadline!.toIso8601String()}'); await snapshot();
  }
  Future<void> hold() async {
    if (!prepared || started || holding) throw StateError('bad state');
    await channel.invokeMethod<void>('probeHoldNext'); holding = true;
  }
  Future<void> startLate() async {
    if (!prepared || started || cleaned || deadline == null) throw StateError('bad state');
    started = true;
    // Must not await here: the held MethodChannel reply completes only on release.
    unawaited(schedule(78102, deadline!).then((_) {
      scheduleCompleted = true; log('late schedule completed');
    }).catchError((Object _) { stopped = true; log('late schedule ERROR; STOP; details suppressed'); }));
  }
  Future<void> checkHeld() async {
    if (!holding || !started || scheduleCompleted) throw StateError('bad state');
    if (await channel.invokeMethod<bool>('probeIsHeld') != true) throw StateError('not held');
    heldConfirmed = true; log('native barrier reached; schedule reply pending');
  }
  Future<void> clean() async {
    if (!prepared || !started || cleaned) throw StateError('bad state');
    if (holding && (!heldConfirmed || scheduleCompleted)) throw StateError('hold not confirmed');
    if (!holding && !scheduleCompleted) throw StateError('control schedule incomplete');
    await plugin.cancelAll(); cleaned = true; await snapshot();
  }
  Future<void> release() async {
    if (!holding || !heldConfirmed || !cleaned || released || deadline == null || !tz.TZDateTime.now(tz.UTC).isBefore(deadline!)) throw StateError('bad state or deadline passed');
    await channel.invokeMethod<void>('probeRelease'); released = true; log('barrier released');
    await snapshot();
  }
  Widget button(String label, Future<void> Function() fn) => ElevatedButton(onPressed: working || stopped ? null : () => action(label, fn), child: Text(label));
  @override Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Synthetic late-operation probe')), body: SingleChildScrollView(child: Column(children: [
    const Text('Test package only. No real data. Stop on ERROR. Read protocol first. Counts are app-scoped.'),
    Wrap(spacing: 4, children: [button('Initialize', init), button('Snapshot', snapshot), button('Prepare baseline', prepare), button('Hold next', hold), button('Start late', startLate), button('Check held', checkHeld), button('Cancel all', clean), button('Release', release)]),
    SelectableText(events.join('\n')),
  ])));
}
