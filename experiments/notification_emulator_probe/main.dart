// Standalone synthetic Android probe. Never install over the production app.
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

void main() { WidgetsFlutterBinding.ensureInitialized(); tz_data.initializeTimeZones(); runApp(const MaterialApp(home: Probe())); }
class Probe extends StatefulWidget { const Probe({super.key}); @override State<Probe> createState() => _ProbeState(); }
class _ProbeState extends State<Probe> {
  final plugin = FlutterLocalNotificationsPlugin();
  final lines = <String>[];
  bool ready = false, busy = false;
  static const ids = [77101, 77102, 77103]; // Synthetic; never logged.
  static const details = NotificationDetails(android: AndroidNotificationDetails('probe_channel', 'Synthetic probe', importance: Importance.high, priority: Priority.high));
  void record(String s) { if (mounted) setState(() => lines.insert(0, '${DateTime.now().toUtc().toIso8601String()} $s')); }
  Future<void> action(String label, Future<void> Function() f) async {
    if (busy) return;
    setState(() => busy = true);
    try { await f(); record('$label completed'); } catch (_) { record('$label ERROR (details suppressed); STOP'); }
    if (mounted) setState(() => busy = false);
  }
  Future<void> init() async {
    await plugin.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
    final android = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) throw StateError('Android only');
    final allowed = await android.requestNotificationsPermission();
    record('notification permission: ${allowed == null ? 'unknown' : allowed ? 'granted' : 'denied'}');
    if (allowed == false) throw StateError('Permission denied');
    ready = true;
  }
  Future<void> snapshot() async {
    final pending = await plugin.pendingNotificationRequests();
    record('pending count: ${pending.length}');
    try { final active = await plugin.getActiveNotifications(); record('active count: ${active.length}'); }
    catch (_) { record('active count: unavailable'); }
  }
  Future<void> arm() async {
    final pending = await plugin.pendingNotificationRequests();
    final active = await plugin.getActiveNotifications();
    if (pending.isNotEmpty || active.isNotEmpty) throw StateError('Environment not clean');
    final now = tz.TZDateTime.now(tz.UTC);
    await plugin.zonedSchedule(ids[0], 'Synthetic probe', 'Control one', now.add(const Duration(minutes: 5)), details, androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle, uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
    await plugin.zonedSchedule(ids[1], 'Synthetic probe', 'Control two', now.add(const Duration(minutes: 7)), details, androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle, uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime);
    await plugin.show(ids[2], 'Synthetic probe', 'Visible test', details);
    record('armed; deadlines UTC: +5 min and +7 min from ${now.toIso8601String()}');
    await snapshot();
  }
  Future<void> cancelIds() async { for (final id in ids) { await plugin.cancel(id); } await snapshot(); }
  Future<void> cancelAll() async { await plugin.cancelAll(); await snapshot(); }
  @override Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Synthetic notification probe')), body: SingleChildScrollView(child: Column(children: [
    const Text('Dedicated emulator and package only. Stop on any ERROR. Counts are app-scoped; active unavailable is not zero.'),
    Wrap(spacing: 8, children: [
      ElevatedButton(onPressed: busy ? null : () => action('initialize', init), child: const Text('Initialize / permission')),
      ElevatedButton(onPressed: busy || !ready ? null : () => action('snapshot', snapshot), child: const Text('Snapshot')),
      ElevatedButton(onPressed: busy || !ready ? null : () => action('arm', arm), child: const Text('Arm three')),
      ElevatedButton(onPressed: busy || !ready ? null : () => action('cancel IDs', cancelIds), child: const Text('Cancel IDs')),
      ElevatedButton(onPressed: busy || !ready ? null : () => action('cancel all', cancelAll), child: const Text('Cancel all')),
    ]), SelectableText(lines.join('\n'))])));
}
